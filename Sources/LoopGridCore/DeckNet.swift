import Combine
import Foundation

/// Decks C and D. Each one goes in one of two ways:
///
/// - **Background**: plays underneath A and B, with its own volume, untouched by the crossfader. It's the
///   third rhythm deck for when A and B have little; with `assist` it comes and goes by itself, depending
///   on whether the songs being heard have drums or not.
/// - **In the net**: the crossfader stops being a line between A and B and becomes a net. With three
///   songs it's a triangle; with four, the fourth goes in the center: so all are joined to all
///   without any path crossing. At a corner only one plays; on a line, only its two; inside
///   a triangle, all three.
extension DeckPair {
    public final class Extra {
        public enum Role: String, Codable, CaseIterable, Sendable {
            case background, net
            public var title: String { self == .background ? "Background" : "In the net" }
        }
        public let session: SessionController
        public internal(set) var homeKey: MusicalKey
        public internal(set) var role: Role
        /// Deck volume when in the background.
        public internal(set) var levelDb = -3.0
        /// Background: comes in by itself when what is heard has no drums.
        public internal(set) var assist = false
        /// Tracks muted by “rhythm only” (nil: off).
        public internal(set) var silenced: Set<Int>?
        public var rhythmOnly: Bool { silenced != nil }
        /// 0...1: how far along the `assist` entry or exit is.
        public internal(set) var presence = 1.0

        init(session: SessionController, homeKey: MusicalKey, role: Role) {
            self.session = session
            self.homeKey = homeKey
            self.role = role
        }
    }

    public static let letters = ["A", "B", "C", "D"]

    public func extra(_ deck: Int) -> Extra? { (2..<4).contains(deck) ? extras[deck - 2] : nil }

    public func session(_ deck: Int) -> SessionController? {
        switch deck {
        case 0: return a
        case 1: return b
        default: return extra(deck)?.session
        }
    }

    /// Decks with a song, in order.
    public var loaded: [Int] { (0..<4).filter { session($0) != nil } }

    /// The ones in the net.
    public var members: [Int] { loaded.filter { extra($0)?.role != .background } }

    /// There is a net: some deck C or D is in it (and then the A ↔ B crossfader doesn't rule).
    public var netOn: Bool { extras.contains { $0?.role == .net } }

    // MARK: Load and remove

    /// Opens `file` on deck C (2) or D (3), at A's tempo and key.
    @discardableResult
    public func loadExtra(_ deck: Int, _ file: SessionController.File, role: Extra.Role? = nil, synchronous: Bool = false) -> SessionController {
        precondition((2..<4).contains(deck))
        let home = MusicalKey.parse(file.key) ?? a.key
        var f = file
        f.bpm = a.bpm
        f.key = Self.key(like: home, at: a.key).short
        let e: Extra
        if let old = extras[deck - 2] {
            e = old
            e.homeKey = home
            setRhythmOnly(deck, false)
            e.session.stopAll()
            for t in 0..<SessionController.tracks {
                for sc in 0..<SessionController.scenes where e.session.slot(SlotID(track: t, scene: sc)).status != .empty {
                    e.session.clear(SlotID(track: t, scene: sc))
                }
            }
        } else {
            let m = Mixer(sampleRate: a.mixer.sampleRate, bpm: a.bpm)
            bus.attach(m, deck: deck)
            let s = SessionController(mixer: m, synchronous: synchronous)
            s.useCache = a.useCache
            e = Extra(session: s, homeKey: home, role: .background)
            // Tempo is shared by all, as with B.
            s.$bpm.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak s] _ in
                guard let self, let s, extras[deck - 2]?.session === s, abs(s.bpm - a.bpm) > 0.001 else { return }
                a.setBpm(s.bpm)
            }.store(in: &extraSubscriptions[deck - 2])
        }
        let was = netOn
        if let role { e.role = role }
        e.session.restore(f)
        extras[deck - 2] = e
        startNet(was)
        membersChanged()
        trace("platos", "song on deck \(Self.letters[deck])", ["clips": f.slots.count, "role": e.role.rawValue, "key": f.key])
        return e.session
    }

    public func removeExtra(_ deck: Int) {
        guard let e = extra(deck) else { return }
        e.session.stopAll()
        e.session.auto.stop(reason: "deck removed")
        bus.detach(deck: deck)
        leaving.append(e.session)
        extraSubscriptions[deck - 2] = []
        extras[deck - 2] = nil
        membersChanged()
        if !netOn, b == nil { auto.setOn(false) }
        trace("platos", "deck \(Self.letters[deck]) removed")
    }

    /// Decks C and D always go in the key A is playing in.
    func followKey(_ k: MusicalKey) {
        for e in extras.compactMap({ $0 }) { e.session.setKey(Self.key(like: e.homeKey, at: k)) }
    }

    /// The key of a song (major or minor, as it is) that fits `k`.
    static func key(like home: MusicalKey, at k: MusicalKey) -> MusicalKey {
        let pc = majorPc(k)
        return MusicalKey(tonic: ((home.mode == .minor ? pc - 3 : pc) % 12 + 12) % 12, mode: home.mode)
    }

    // MARK: Background

    public func setRole(_ deck: Int, _ role: Extra.Role) {
        guard let e = extra(deck), e.role != role else { return }
        let was = netOn
        objectWillChange.send()
        e.role = role
        e.presence = 1
        startNet(was)
        membersChanged()
        auto.changedRoute()
        trace("platos", "role of deck \(Self.letters[deck])", ["role": role.rawValue])
    }

    /// When the net debuts, it starts where the crossfader was: nothing changes abruptly.
    private func startNet(_ was: Bool) {
        if !was, netOn { net = [1 - (b == nil ? 0 : crossfader), b == nil ? 0 : crossfader, 0, 0] }
    }

    public func setLevel(_ deck: Int, db: Double) {
        guard let e = extra(deck) else { return }
        objectWillChange.send()
        e.levelDb = min(6, max(-40, db))
        applyGains()
    }

    public func setAssist(_ deck: Int, _ on: Bool) {
        guard let e = extra(deck), e.assist != on else { return }
        objectWillChange.send()
        e.assist = on
        if !on { e.presence = 1 }
        applyGains()
    }

    /// Rhythm tracks of a deck: by their name or, if it doesn't say, by what their clips are.
    static func rhythmTracks(_ s: SessionController) -> [Int] {
        (0..<SessionController.tracks).filter { t in
            let name = s.mix[t].name.folding(options: .diacriticInsensitive, locale: nil).lowercased()
            if ["bater", "drum", "percu", "ritmo", "rhythm", "beat"].contains(where: name.contains) { return true }
            if ["bajo", "bass", "voz", "vocal", "guitar", "tecla", "key", "synth", "resto", "other", "pad", "instrumental"].contains(where: name.contains) { return false }
            let roles = (0..<SessionController.scenes).compactMap { s.slot(SlotID(track: t, scene: $0)).homePath.flatMap { s.suggest.features($0)?.role } }
            return !roles.isEmpty && roles.filter(\.percussive).count * 2 > roles.count
        }
    }

    /// Rhythm only: mutes what isn't drums or percussion. On turning off, what it muted returns (nothing else).
    @discardableResult
    public func setRhythmOnly(_ deck: Int, _ on: Bool) -> Bool {
        guard let e = extra(deck), e.rhythmOnly != on else { return true }
        let s = e.session
        if on {
            let keep = Self.rhythmTracks(s)
            guard !keep.isEmpty else { return false }
            let quiet = Set((0..<SessionController.tracks).filter { !keep.contains($0) && !s.mix[$0].mute })
            objectWillChange.send()
            quiet.forEach { s.setMute($0, true) }
            e.silenced = quiet
        } else {
            objectWillChange.send()
            e.silenced?.forEach { s.setMute($0, false) }
            e.silenced = nil
        }
        return true
    }

    /// Launches that deck's next rhythm loop. Returns false if it has none.
    @discardableResult
    public func nextRhythm(_ deck: Int) -> Bool {
        guard let s = session(deck) else { return false }
        for t in Self.rhythmTracks(s) {
            let ready = (0..<SessionController.scenes).filter { s.slot(SlotID(track: t, scene: $0)).status == .ready }
            guard !ready.isEmpty else { continue }
            let now = s.queuedSlot[t].flatMap { $0 >= 0 ? $0 : nil } ?? s.playingSlot[t]
            let at = now.flatMap { ready.firstIndex(of: $0) }.map { ($0 + 1) % ready.count } ?? 0
            s.launch(SlotID(track: t, scene: ready[at]))
            return true
        }
        return false
    }

    /// One of the songs being heard (not counting background ones) has drums.
    var drumsHeard: Bool {
        let g = mix
        return members.contains { d in g[d] > 0.3 && (session(d).map { Self.listen($0).drums } ?? false) }
    }

    /// The `assist` entry and exit: a one-bar fade.
    func tickExtras(now: Double, playing: Bool) {
        guard extras.contains(where: { $0?.role == .background && $0?.assist == true }) else { assistBeat = nil; return }
        let step = min(1, max(0, now - (assistBeat ?? now)) / 4)
        assistBeat = now
        guard playing, step > 0 else { return }
        let goal = drumsHeard ? 0.0 : 1.0
        var moved = false
        for e in extras.compactMap({ $0 }) where e.role == .background && e.assist && e.presence != goal {
            e.presence = goal > e.presence ? min(goal, e.presence + step) : max(goal, e.presence - step)
            moved = true
            if e.presence == goal { objectWillChange.send() }
        }
        if moved { applyGains() }
    }

    // MARK: The net

    /// Where each deck of the net is, in a 1 × 1 square (y pointing down).
    public static func layout(_ members: [Int]) -> [Int: SIMD2<Double>] {
        let spots: [SIMD2<Double>]
        switch members.count {
        case 0, 1: spots = [SIMD2(0.5, 0.5)]
        case 2: spots = [SIMD2(0, 0.5), SIMD2(1, 0.5)]
        case 3: spots = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0.5, 1)]
        default: spots = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0.5, 1), SIMD2(0.5, 0.36)]
        }
        return Dictionary(uniqueKeysWithValues: zip(members, spots))
    }

    /// The paths: all to all.
    public static func edges(_ members: [Int]) -> [(Int, Int)] {
        members.enumerated().flatMap { i, m in members.dropFirst(i + 1).map { (m, $0) } }
    }

    /// How loud each deck plays with the point at `p`: with a magnet at corners and lines.
    public static func weights(at p: SIMD2<Double>, members: [Int]) -> [Double] {
        var out = [0.0, 0, 0, 0]
        let spot = layout(members)
        guard members.count > 1 else { out[members.first ?? 0] = 1; return out }
        if members.count == 2 {
            let x = min(1, max(0, p.x))
            (out[members[0]], out[members[1]]) = (1 - x, x)
            return snapped(out)
        }
        // The triangle that contains it (or the least distant one), in barycentric coordinates.
        let faces: [[Int]] = members.count == 3 ? [members]
            : [[members[0], members[1], members[3]], [members[1], members[2], members[3]], [members[0], members[2], members[3]]]
        var best: (out: Double, w: [Double], f: [Int])?
        for f in faces {
            let a = spot[f[0]]!, b = spot[f[1]]!, c = spot[f[2]]!
            let det = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
            let u = ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / det
            let v = ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / det
            let w = [u, v, 1 - u - v]
            let off = -min(0, w.min()!)
            if best == nil || off < best!.out { best = (off, w, f) }
        }
        for (d, w) in zip(best!.f, best!.w) { out[d] = max(0, w) }
        return snapped(out)
    }

    /// What barely sounds, out; and make them add up to 1.
    static func snapped(_ w: [Double]) -> [Double] {
        if let i = w.firstIndex(where: { $0 > 0.94 * w.reduce(0, +) }) { return w.indices.map { $0 == i ? 1 : 0 } }
        let kept = w.map { $0 < 0.05 ? 0 : $0 }, sum = kept.reduce(0, +)
        return sum > 0 ? kept.map { $0 / sum } : [1, 0, 0, 0]
    }

    /// Where to draw the point.
    public var netPoint: SIMD2<Double> {
        let spot = Self.layout(members)
        return members.reduce(SIMD2(0, 0)) { $0 + (spot[$1] ?? SIMD2(0.5, 0.5)) * net[$1] }
    }

    /// By hand: overrides the one that moves by itself until its next change.
    public func setNet(_ w: [Double]) {
        auto.touched()
        autoNet(w)
    }

    public func setNet(point p: SIMD2<Double>) { setNet(Self.weights(at: p, members: members)) }

    func autoNet(_ w: [Double]) {
        guard w != net else { return }
        net = w
        applyGains()
    }

    static func only(_ d: Int) -> [Double] { (0..<4).map { $0 == d ? 1 : 0 } }

    /// With the keyboard: a step along the path to the next song (or previous), and so through the whole net.
    public func walkNet(_ step: Double) {
        let m = members
        guard m.count > 1 else { return }
        // Which path between two consecutive ones it is on: “i + fraction”.
        var pos = 0.0, best = -1.0
        for i in m.indices {
            let j = (i + 1) % m.count, sum = net[m[i]] + net[m[j]]
            if sum > best + 1e-9 { best = sum; pos = Double(i) + net[m[j]] / max(sum, 1e-9) }
        }
        let n = Double(m.count)
        var p = (((pos + step) * 20).rounded() / 20).truncatingRemainder(dividingBy: n)
        if p < 0 { p += n }
        let i = Int(p) % m.count, f = p - p.rounded(.down)
        var w = [0.0, 0, 0, 0]
        w[m[i]] += 1 - f
        w[m[(i + 1) % m.count]] += f
        setNet(w)
    }

    /// All at once.
    public func centerNet() {
        let m = members
        setNet((0..<4).map { m.contains($0) ? 1 / Double(max(1, m.count)) : 0 })
    }

    /// A song came in or left, or changed role: the split, only among those remaining.
    func membersChanged() {
        let m = members
        var w = (0..<4).map { m.contains($0) ? net[$0] : 0 }
        let sum = w.reduce(0, +)
        w = sum > 0.01 ? w.map { $0 / sum } : Self.only(m.first ?? 0)
        if w != net { net = w }
        applyGains()
    }

    // MARK: Gains

    /// Gain of each deck with the crossfader, the net and the backgrounds as they are.
    var mix: DeckBus.Gains { gains(net: net) }

    func gains(net w: [Double]) -> DeckBus.Gains {
        var g = DeckBus.Gains(1, 0, 0, 0)
        if netOn {
            for d in 0..<4 {
                // Constant power, or full until it's time to go (cut).
                g[d] = !members.contains(d) ? 0 : curve == .power ? Float(w[d].squareRoot()) : Float(min(1, w[d] * 2))
            }
        } else if b != nil {
            let x = Self.gains(crossfader, curve: curve)
            (g[0], g[1]) = (x.a, x.b)
        }
        for d in 2..<4 {
            if let e = extra(d), e.role == .background { g[d] = dbToGain(e.levelDb) * Float(sin(e.presence * .pi / 2)) }
        }
        return g
    }

    /// A net cut at that exact time.
    func cueNet(_ w: [Double], at beat: Double) { bus.cue(gains(net: w), at: beat) }
}
