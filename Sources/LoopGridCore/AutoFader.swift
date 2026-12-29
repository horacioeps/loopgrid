import Combine
import Foundation

/// The A ↔ B crossfader that moves by itself, in time. Five ways: back and forth, take turns, random,
/// cuts and "Listen", which decides by what is playing in each song (rules: low end, drums,
/// key and energy; it is not an AI model).
///
/// Lives in `DeckPair` and runs on its `pump()`. Manual moves rule until the next group of
/// bars. Cuts are not made by eye from here: they are sent to the audio with their beat (`DeckBus`) and
/// land on the sample of the hit.
public final class AutoFader: ObservableObject {
    public enum Mode: String, CaseIterable, Sendable {
        case wave, turns, random, cuts, listen
        public var title: String {
            switch self {
            case .wave: return "Sway"
            case .turns: return "Turns"
            case .random: return "Random"
            case .cuts: return "Cuts"
            case .listen: return "Listen"
            }
        }
        public var help: String {
            switch self {
            case .wave: return "Sway: drifts slowly from one song to the other and back, without stopping."
            case .turns: return "Turns: plays one whole song and, in the last bar, moves to the other."
            case .random: return "Random: every few bars it goes to any point, sometimes fast and sometimes slow."
            case .cuts: return "Cuts: jumps straight between the two, in time, like a DJ. The pattern of jumps changes by itself."
            case .listen: return "Listen: looks at what is playing in each song and decides. If both have bass, it alternates them; if one has no drums, it brings them together."
            }
        }
    }

    /// What plays in a song, to decide.
    public struct Side: Equatable, Sendable {
        public var tracks = 0
        /// Clips with lots of low end (bass, kick).
        public var bass = false
        public var drums = false
        /// Energy: each clip, 1 plus its density on a log scale.
        public var energy = 0.0
        public init(tracks: Int = 0, bass: Bool = false, drums: Bool = false, energy: Double = 0) {
            self.tracks = tracks
            self.bass = bass
            self.drums = drums
            self.energy = energy
        }
    }

    public static let barChoices = [1, 2, 4, 8, 16]

    @Published public private(set) var on = false
    @Published public private(set) var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "autoFaderMode") ?? "") ?? .listen
    /// Every how many bars it decides.
    @Published public private(set) var bars = barChoices.first { $0 == UserDefaults.standard.integer(forKey: "autoFaderBars") } ?? 4
    /// What it is doing, in one sentence.
    @Published public private(set) var why = ""

    /// 0..<1. Tests set a fixed one.
    public var random: () -> Double = { Double.random(in: 0..<1) }
    /// Tests do not touch the settings.
    public var remember = true

    private unowned let pair: DeckPair
    /// A movement: from `from` to `to` between two beats.
    private struct Move { var start, end, from, to: Double }
    private var move: Move?
    private var next: Double?
    private var last = 0.0
    /// The last side it went to (0 A, 1 B).
    private var side = 0.0
    private var pattern: [Double] = []
    private var cued = -1.0
    /// On the Net: the movement is from one mix to another, and it remembers how long since each song was visited.
    private struct NetMove { var start, end: Double; var from, to: [Double] }
    private var netMove: NetMove?
    private var netPattern: [Int] = []
    private var visited = [0.0, 0, 0, 0]

    init(pair: DeckPair) { self.pair = pair }

    // MARK: Knobs

    public func setOn(_ v: Bool) {
        guard v != on else { return }
        on = v
        restart()
        trace("platos", "automatic crossfader", ["on": v, "mode": mode.rawValue, "bars": bars])
    }

    public func setMode(_ m: Mode) {
        mode = m
        if remember { UserDefaults.standard.set(m.rawValue, forKey: "autoFaderMode") }
        restart()
    }

    public func setBars(_ b: Int) {
        bars = b
        if remember { UserDefaults.standard.set(b, forKey: "autoFaderBars") }
        restart()
    }

    private func restart() {
        move = nil
        next = nil
        cued = -1
        pattern = []
        netMove = nil
        netPattern = []
        visited = [0, 0, 0, 0]
        pair.bus.cancelCue()
        why = on ? "starts on the next bar" : ""
    }

    /// Switched from crossfader to Net, or the reverse.
    func changedRoute() { if on { restart() } }

    /// Moved by hand: stays there until it is time to decide again.
    func touched() {
        guard on else { return }
        move = nil
        pattern = []
        netMove = nil
        netPattern = []
        pair.bus.cancelCue()
        let p = Double(bars * 4)
        next = ((last / p).rounded(.down) + 1) * p
        why = "by hand until the next change"
    }

    // MARK: Running

    func tick(now: Double, playing: Bool) {
        guard on, pair.b != nil || pair.netOn else { return }
        guard playing else {
            if next != nil { restart() }
            last = 0
            return
        }
        // The transport started over.
        if now < last - 1 { restart() }
        last = now
        let p = Double(bars * 4)
        guard let n = next else {
            // Comes in over one bar.
            next = now < 0.25 ? 0 : (now / 4).rounded(.up) * 4
            return tickPlan(now, p)
        }
        // A screen stall: go to whatever is due now.
        if now > n + p { next = (now / 4).rounded(.up) * 4 }
        tickPlan(now, p)
    }

    private func tickPlan(_ now: Double, _ p: Double) {
        if pair.netOn { return tickNet(now, p) }
        if mode == .cuts { return tickCuts(now, p) }
        if let n = next, now >= n {
            plan(at: n, period: p)
            // To the group grid, even if it started in the middle of one.
            next = ((n / p).rounded(.down) + 1) * p
        }
        guard let m = move, now >= m.start else { return }
        let k = m.end > m.start ? min(1, (now - m.start) / (m.end - m.start)) : 1
        pair.autoSet(m.from + (m.to - m.from) * (0.5 - 0.5 * cos(k * .pi)))
        if k >= 1 { move = nil }
    }

    private func plan(at n: Double, period p: Double) {
        let x = pair.crossfader
        let end = ((n / p).rounded(.down) + 1) * p
        func go(_ to: Double, _ start: Double, _ stop: Double) {
            move = Move(start: start, end: stop, from: x, to: to)
            if to != 0.5 { side = to }
        }
        let other = x < 0.5 ? 1.0 : x > 0.5 ? 0.0 : 1 - side
        switch mode {
        case .wave:
            go(other, n, end)
            why = other == 1 ? "heading to B" : "heading to A"
        case .turns:
            // First, fully to one side; then, the change in the last bar of the group.
            if x > 0.001, x < 0.999 {
                go(x < 0.5 ? 0 : 1, n, min(end, n + 4))
                why = "settling on \(x < 0.5 ? "A" : "B")"
            } else {
                go(other, max(n, end - min(4, p / 2)), end)
                why = "playing \(other == 1 ? "A" : "B"); then \(other == 1 ? "B" : "A")"
            }
        case .random:
            let spots = [0, 0.25, 0.5, 0.75, 1].filter { abs($0 - x) > 0.1 }
            let to = spots[min(spots.count - 1, Int(random() * Double(spots.count)))]
            let lengths = [1, 4, p / 2, p].map { min($0, end - n) }
            let len = lengths[min(3, Int(random() * 4))]
            go(to, n, n + len)
            why = "going to \(Self.spot(to)) in \(len < 4 ? "one beat" : len == 4 ? "1 bar" : "\(Int(len / 4)) bars")"
        case .listen:
            let d = Self.decide(a: pair.listenA(), b: pair.listenB(), at: x, side: side, sameKey: pair.keysMatch)
            go(d.to, n, min(end, n + max(4, p / 2)))
            why = d.why
        case .cuts: break
        }
    }

    private static func spot(_ x: Double) -> String {
        x <= 0.01 ? "A" : x >= 0.99 ? "B" : x == 0.5 ? "the middle" : x < 0.5 ? "near A" : "near B"
    }

    /// An 8-hit pattern that repeats; changes every `bars` bars. The next cut is sent
    /// to the audio half a beat ahead, with its exact beat.
    private func tickCuts(_ now: Double, _ p: Double) {
        guard let n = next else { return }
        let ahead = (now + 0.5).rounded(.down)
        guard ahead >= n else { return }
        if ahead > cued {
            cued = ahead
            let at = Int(ahead) % 8
            if pattern.isEmpty || ahead.truncatingRemainder(dividingBy: p) == 0 { pattern = newPattern() }
            let to = pattern[at]
            pair.cue(to, at: ahead)
            move = Move(start: ahead, end: ahead, from: to, to: to)
            why = "cuts: " + pattern.map { $0 == 0 ? "A" : "B" }.joined()
        }
        if let m = move, now >= m.start {
            pair.autoSet(m.to)
            side = m.to
            move = nil
        }
        // What comes after a manual touch: `next` has already passed, so it doesn't brake again.
        if now >= n { next = now }
    }

    private func newPattern() -> [Double] {
        // Starts on one song, with one to four hits of the other in the second half of each group of 4.
        let base = random() < 0.5 ? 0.0 : 1.0
        var out = Array(repeating: base, count: 8)
        for i in [2, 3, 5, 6, 7] where random() < 0.5 { out[i] = 1 - base }
        if !out.contains(1 - base) { out[7] = 1 - base }
        return out
    }

    // MARK: The Net

    private func tickNet(_ now: Double, _ p: Double) {
        guard pair.members.count > 1 else { why = "there is only one song in the net"; return }
        if mode == .cuts { return tickNetCuts(now, p) }
        if let n = next, now >= n {
            planNet(at: n, period: p)
            next = ((n / p).rounded(.down) + 1) * p
        }
        guard let m = netMove, now >= m.start else { return }
        let k = m.end > m.start ? min(1, (now - m.start) / (m.end - m.start)) : 1
        let s = 0.5 - 0.5 * cos(k * .pi)
        pair.autoNet(k >= 1 ? m.to : zip(m.from, m.to).map { $0 + ($1 - $0) * s })
        if k >= 1 { netMove = nil }
    }

    private func planNet(at n: Double, period p: Double) {
        let m = pair.members, w = pair.net, L = DeckPair.letters
        let end = ((n / p).rounded(.down) + 1) * p
        // The one sounding most now.
        let here = m.max { w[$0] < w[$1] } ?? m[0]
        visited[here] = n + 1
        func go(_ to: [Double], _ start: Double, _ stop: Double) { netMove = NetMove(start: start, end: stop, from: w, to: to) }
        func pick(_ list: [Int]) -> Int { list[min(list.count - 1, Int(random() * Double(list.count)))] }
        let after = m[((m.firstIndex(of: here) ?? 0) + 1) % m.count]
        let alone = w[here] > 0.999
        switch mode {
        case .wave:
            go(DeckPair.only(after), n, end)
            why = "heading to \(L[after])"
        case .turns:
            if alone {
                go(DeckPair.only(after), max(n, end - min(4, p / 2)), end)
                why = "playing \(L[here]); then \(L[after])"
            } else {
                go(DeckPair.only(here), n, min(end, n + 4))
                why = "settling on \(L[here])"
            }
        case .random:
            // To one song or, one time in three, halfway between two.
            let to = pick(m.filter { $0 != here })
            let half = random() < 0.34
            let len = min([1, 4, p / 2, p][min(3, Int(random() * 4))], end - n)
            go(half ? (0..<4).map { $0 == here || $0 == to ? 0.5 : 0 } : DeckPair.only(to), n, n + len)
            why = half ? "between \(L[here]) and \(L[to])" : "going to \(L[to])"
        case .listen:
            let side = { (d: Int) in self.pair.session(d).map(DeckPair.listen) ?? Side() }
            // With whom: the one already half in; otherwise, the longest unheard, among those with something on.
            let partner = m.filter { $0 != here && w[$0] > 0.2 }.max { w[$0] < w[$1] }
            let others = m.filter { $0 != here && side($0).tracks > 0 }
            guard let to = partner ?? others.min(by: { visited[$0] < visited[$1] }) else {
                go(DeckPair.only(here), n, min(end, n + 4))
                why = "nothing is playing in the others: \(L[here])"
                return
            }
            let same = DeckPair.majorPc(pair.session(here)!.key) == DeckPair.majorPc(pair.session(to)!.key)
            let d = Self.decide(a: side(here), b: side(to), at: partner == nil ? 0 : 0.5, side: 0, sameKey: same, names: (L[here], L[to]))
            var goal = [0.0, 0, 0, 0]
            goal[here] = 1 - d.to
            goal[to] = d.to
            go(goal, n, min(end, n + max(4, p / 2)))
            why = d.why
        case .cuts: break
        }
    }

    private func tickNetCuts(_ now: Double, _ p: Double) {
        guard let n = next else { return }
        let m = pair.members
        let ahead = (now + 0.5).rounded(.down)
        guard ahead >= n else { return }
        if ahead > cued {
            cued = ahead
            if netPattern.isEmpty || ahead.truncatingRemainder(dividingBy: p) == 0 || !netPattern.allSatisfy(m.contains) {
                // One as the base and the others sprinkled, without touching the strong beats.
                let base = m[min(m.count - 1, Int(random() * Double(m.count)))], rest = m.filter { $0 != base }
                netPattern = (0..<8).map { [0, 1, 4].contains($0) || random() < 0.5 ? base : rest[min(rest.count - 1, Int(random() * Double(rest.count)))] }
                if !netPattern.contains(where: { $0 != base }) { netPattern[7] = rest[0] }
            }
            let to = DeckPair.only(netPattern[Int(ahead) % 8])
            pair.cueNet(to, at: ahead)
            netMove = NetMove(start: ahead, end: ahead, from: to, to: to)
            why = "cuts: " + netPattern.map { DeckPair.letters[$0] }.joined()
        }
        if let mv = netMove, now >= mv.start {
            pair.autoNet(mv.to)
            netMove = nil
        }
        if now >= n { next = now }
    }

    // MARK: Listen

    /// Where to put the crossfader given what plays. `side`: the last full side it was on.
    public static func decide(a: Side, b: Side, at x: Double, side: Double, sameKey: Bool,
                              names: (a: String, b: String) = ("A", "B")) -> (to: Double, why: String) {
        if a.tracks == 0 && b.tracks == 0 { return (x, "nothing is playing in either") }
        if b.tracks == 0 { return (0, "nothing is playing in \(names.b): \(names.a)") }
        if a.tracks == 0 { return (1, "nothing is playing in \(names.a): \(names.b)") }
        let turn = x < 0.35 ? 1.0 : x > 0.65 ? 0.0 : 1 - side
        let name = turn == 1 ? names.b : names.a
        if a.bass && b.bass { return (turn, "\(names.a) and \(names.b) both have bass: one at a time, now \(name)") }
        if !sameKey { return (turn, "they are in different keys: one at a time, now \(name)") }
        // If they are already together, let it breathe: the strongest one, alone for a while.
        if x > 0.35 && x < 0.65 {
            let strong = a.energy == b.energy ? turn : a.energy > b.energy ? 0.0 : 1.0
            return (strong, "now the stronger one alone: \(strong == 1 ? names.b : names.a)")
        }
        if a.drums != b.drums { return (0.5, "together: the drums of \(a.drums ? names.a : names.b) hold up the other") }
        if a.tracks + b.tracks <= 6 { return (0.5, "together: few tracks are playing and they fit") }
        return (turn, "a lot is playing: one at a time, now \(name)")
    }
}

extension DeckPair {
    func listenA() -> AutoFader.Side { Self.listen(a) }
    func listenB() -> AutoFader.Side { b.map(Self.listen) ?? .init() }

    /// Same or relative key as they sound now (already transposed).
    var keysMatch: Bool { b.map { Self.majorPc(a.key) == Self.majorPc($0.key) } ?? true }

    static func listen(_ s: SessionController) -> AutoFader.Side {
        var out = AutoFader.Side()
        let solo = s.mix.contains { $0.solo }
        for t in 0..<SessionController.tracks {
            guard let sc = s.playingSlot[t], sc >= 0, !s.mix[t].mute, !solo || s.mix[t].solo, s.mix[t].volumeDb > -40 else { continue }
            let info = s.slot(SlotID(track: t, scene: sc))
            guard let path = info.homePath else { continue }
            let f = s.suggest.features(path)
            let name = s.mix[t].name.folding(options: .diacriticInsensitive, locale: nil).lowercased()
            out.tracks += 1
            if f?.role == .bateria || f?.role == .percusion || name.contains("bater") || name.contains("drum") { out.drums = true }
            if f?.role == .bajo || (f?.bass ?? 0) > 0.45 || name.contains("bajo") || name.contains("bass") { out.bass = true }
            out.energy += 1 + log2(1 + max(0, info.analysis?.onsetsPerBeat ?? f?.density ?? 1))
        }
        return out
    }
}
