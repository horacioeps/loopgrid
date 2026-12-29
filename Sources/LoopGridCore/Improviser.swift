import Foundation

/// Auto impro: LoopGrid plays a session by itself.
///
/// It goes in 8-bar phrases. Each phrase has a target intensity (0...1) taken from
/// a curve intro → build → peak → break → build → peak… with some randomness. The intensity
/// decides how many tracks play and which clips: when low, few tracks and sparse clips;
/// when high, all of them and the densest. Drums and bass are the base: they enter on the build and drop
/// out on the break. Mid-phrase one clip changes (variation) and, at the end of some phrases,
/// it does a STUTTER, reverse or tape stop on the drums to announce the change.
///
/// It can be steered live (`nudge`, `hold`, `changeNow`, `drop`, `breakdown`) and what plays
/// can be rated (`rate`): stars are saved per clip and per pair (`ImproMemory`) and
/// weigh in the choice. It doesn't combine two clips with heavy low end (kick + bass): it swaps one for
/// a lighter one from its track or, if there is none, leaves it out that phrase.
/// Everything depends on `seed` and on what's learned: same session, same seed and same stars,
/// same impro.
public final class Improviser {
    public enum Role: String, Codable, Sendable { case drums, bass, voice, melodic }

    public struct Candidate: Codable, Sendable {
        public var track: Int
        public var scene: Int
        public var name: String
        /// 0...1 within its track: onsets per beat relative to the track's other clips.
        public var density: Double
        /// Key for what's learned (`ImproMemory.key`).
        public var key: String
        /// Share of energy below 200 Hz (the same measure as in the `ImproRender` score).
        public var low: Double
        /// Average energy of the clip (RMS²), to estimate the mix's low end.
        public var energy: Double
    }

    public enum Section: String, Codable, Sendable { case intro, build, peak, breakdown, outro }

    /// One decision, for the report and to learn from the stars.
    public struct Event: Codable, Sendable {
        public var bar: Int
        public var kind: String
        public var detail: String
        public var section: String
        public var intensity: Double
    }

    /// Bars per phrase: 8, and with "Slower" 16 or 32 (changes come half or a quarter as often).
    public private(set) var barsPerPhrase = 8
    /// TRY: only the best-rated clips, and first the changes between them not yet rated.
    public private(set) var exploring = false
    private var lastMoves: [(from: String, to: String)] = []
    private var previousMoves: [(from: String, to: String)] = []
    public private(set) var section = Section.intro
    public private(set) var intensity = 0.25
    public private(set) var events: [Event] = []
    /// What's playing now: scene per track (nil = silent).
    public private(set) var active: [Int?]
    /// Phrases started (0 = the first) and bar where the current one starts playing.
    public private(set) var phrase = -1
    public private(set) var phraseBar = 0
    /// Section of the first phrase. If AUTO comes in with music playing, it doesn't start at intro.
    public var firstSection = Section.intro
    /// Learned stars (earlier ones and those from this impro).
    public private(set) var memory: ImproMemory
    /// Tracks in the player's hands: AUTO leaves them alone until this bar (see `takeOver`).
    public private(set) var lockedUntil = [Int](repeating: 0, count: SessionController.tracks)
    /// Don't combine two clips with heavy low end.
    public var avoidLowClash = true
    /// A clip with more than this share of its energy below 200 Hz is "heavy".
    public var heavyLow = 0.55
    /// Mix with more low end than this (estimated): a heavy clip is removed or swapped.
    public var maxMixLow = 0.6
    /// The next phrase repeats the current combination.
    public private(set) var holdNext = false
    /// Bar of the last `tick`.
    public private(set) var currentBar = 0
    /// What played before the last change and the bar where the change comes in: stars
    /// given before that bar are for what was before.
    private var previous: [Int?] = []
    private var changeBar = 0

    private let session: SessionController
    private var rng: UInt64
    private var roles: [Role] = []
    private var candidates: [[Candidate]] = []
    private var plan: [Section] = []
    private var forceChange = false
    private var bias = 0.0
    private var performing: SlotID?
    /// Session master at the start: with more tracks playing, it's lowered from here. If the player
    /// moves the master, that value becomes the base.
    private var baseMasterDb: Double
    private var lastMasterSet: Double?
    /// Measured low end of each clip (by `ClipBuffer.id`): not measured again.
    private var lowCache: [Int: (low: Double, energy: Double)] = [:]

    public init(session: SessionController, seed: UInt64, memory: ImproMemory = ImproMemory()) {
        self.session = session
        self.memory = memory
        rng = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        active = [Int?](repeating: nil, count: SessionController.tracks)
        baseMasterDb = session.masterDb
        scan()
    }

    // MARK: - What's in the session

    /// Role of each track (by its name or its clips) and ready clips with their relative density.
    public func scan() {
        roles = (0..<SessionController.tracks).map { t in
            let name = session.mix[t].name.lowercased()
            if ["bater", "drum", "perc", "kick", "top"].contains(where: name.contains) { return .drums }
            if ["bajo", "bass", "sub"].contains(where: name.contains) { return .bass }
            if ["voz", "voc", "voice", "vox"].contains(where: name.contains) { return .voice }
            let percussive = (0..<SessionController.scenes).compactMap { session.slot(SlotID(track: t, scene: $0)).analysis }
                .filter { $0.percussiveByName }.count
            return percussive >= 2 ? .drums : .melodic
        }
        let pass = session.filterPass()
        candidates = (0..<SessionController.tracks).map { t in
            let ready = (0..<SessionController.scenes).compactMap { s -> (Int, SlotInfo, Double)? in
                let info = session.slot(SlotID(track: t, scene: s))
                guard info.status == .ready, info.plan?.kind == .loop, pass?.contains(SlotID(track: t, scene: s)) ?? true else { return nil }
                return (s, info, info.analysis?.onsetsPerBeat ?? 1)
            }
            let sorted = ready.map(\.2).sorted()
            return ready.map { s, info, d in
                let rank = sorted.count > 1 ? Double(sorted.firstIndex(of: d) ?? 0) / Double(sorted.count - 1) : 0.5
                let lows = measureLow(SlotID(track: t, scene: s))
                return Candidate(track: t, scene: s, name: SlotInfo.displayName(info.name), density: rank,
                                 key: ImproMemory.key(info.name), low: lows.low, energy: lows.energy)
            }
        }
    }

    public var tracksWithClips: [Int] { (0..<SessionController.tracks).filter { !candidates[$0].isEmpty } }
    public var allCandidates: [[Candidate]] { candidates }
    public func role(_ t: Int) -> Role { roles[t] }

    /// Low end of the clip as it sounds (already stretched): one-pole filter at 200 Hz, as in the score.
    private func measureLow(_ id: SlotID) -> (low: Double, energy: Double) {
        guard let clip = session.clipBuffer(id) else { return (0, 0) }
        if let v = lowCache[clip.id] { return v }
        let a = Float(1 - exp(-2 * Double.pi * 200 / session.mixer.sampleRate))
        var lp: Float = 0, sum = 0.0, low = 0.0
        for i in 0..<clip.frames {
            let m = (clip.left[i] + clip.right[i]) / 2
            lp += a * (m - lp)
            sum += Double(m * m)
            low += Double(lp * lp)
        }
        let v = (low: sum > 1e-12 ? min(1, low / sum) : 0, energy: sum / Double(max(1, clip.frames)))
        lowCache[clip.id] = v
        return v
    }

    // MARK: - Live controller

    /// More (+1) or less (-1) intensity for the coming phrases.
    public func nudge(_ direction: Int) {
        bias = max(-0.5, min(0.5, bias + 0.15 * Double(direction)))
        log("control", direction > 0 ? "+ intensity" : "- intensity")
    }

    /// Slower: phrases of 8 → 16 → 32 bars, and back to 8.
    public func slower() { setPace(barsPerPhrase >= 32 ? 8 : barsPerPhrase * 2) }

    public func setPace(_ bars: Int) {
        guard [8, 16, 32].contains(bars), bars != barsPerPhrase else { return }
        barsPerPhrase = bars
        log("control", "\(bars)-bar phrases")
    }

    public func setExploring(_ on: Bool) {
        guard on != exploring else { return }
        exploring = on
        log("control", on ? "explore transitions" : "explore off")
    }

    /// How far the intensity has been pushed (-0.5...0.5).
    public var intensityBias: Double { bias }

    /// The next phrase repeats the current combination (pressing again undoes it).
    public func hold() { holdNext.toggle(); log("control", holdNext ? "hold still" : "hold still off") }

    /// Changes on the next bar, without waiting for the phrase to end.
    public func changeNow() { forceChange = true; log("control", "change now") }

    /// Everything at once on the next bar.
    public func drop() { plan.insert(.peak, at: 0); forceChange = true; bias = max(bias, 0.2); log("control", "drop") }

    /// Only the base remains on the next bar.
    public func breakdown() { plan.insert(.breakdown, at: 0); forceChange = true; log("control", "break") }

    /// Stars (1-5) for what's playing: each clip and each pair gain or lose weight.
    /// Returns the rated keys.
    @discardableResult
    public func rate(_ stars: Int) -> [String] {
        let keys = soundingKeys()
        memory.rate(stars, keys: keys)
        memory.rate(stars, moves: currentBar < changeBar ? previousMoves : lastMoves)
        let names = sounding.enumerated().compactMap { t, s in s.map { s in candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)" } }
        log("stars", "\(stars)★ " + names.joined(separator: " + "))
        return keys
    }

    /// Keys of what's playing, in track order.
    public func soundingKeys() -> [String] {
        sounding.enumerated().compactMap { t, s in s.flatMap { s in candidates[t].first { $0.scene == s }?.key } }
    }

    /// What is heard now: `active` is what was requested, which comes in on the change bar.
    public var sounding: [Int?] { currentBar < changeBar && !previous.isEmpty ? previous : active }

    /// the player launched (or stopped, with `scene` nil) a clip by hand at beat `beat`: that track
    /// stays in their hands until the end of the phrase (or of the next one, if fewer than
    /// 4 bars remained). Then AUTO takes it back, starting from whatever is playing.
    public func takeOver(track t: Int, scene: Int?, beat: Int) {
        let bar = max(0, beat) / 4
        var end = (bar / barsPerPhrase + 1) * barsPerPhrase
        if end - bar < barsPerPhrase / 2 { end += barsPerPhrase }
        lockedUntil[t] = end
        active[t] = scene
        if performing?.track == t { performing = nil }
        log("by hand", "\(session.mix[t].title): \(scene.map { s in candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)" } ?? "stopped") until bar \(end + 1)", bar: bar)
    }

    public func isLocked(_ t: Int, bar: Int) -> Bool { lockedUntil[t] > bar }

    /// What's already playing when AUTO turns on (and where to start the first phrase).
    public func adopt(_ playing: [Int?]) {
        active = playing
        let n = playing.compactMap { $0 }.count, total = max(1, tracksWithClips.count)
        let f = Double(n) / Double(total)
        firstSection = f >= 0.6 ? .peak : (f >= 0.3 ? .build : .intro)
    }

    /// A track was reordered (sort by density): the scenes change number.
    public func resync(_ playing: [Int?]) {
        scan()
        active = playing
    }

    /// When AUTO turns off: releases the announcing effect and restores the master. What plays goes on.
    public func release() {
        if let id = performing { session.stutter(id, on: false); performing = nil }
        if let last = lastMasterSet, abs(session.masterDb - last) < 0.05 { session.setMaster(db: baseMasterDb) }
        lastMasterSet = nil
    }

    // MARK: - The clock

    /// Call once per beat, just after it starts (whole `beat` from the beginning).
    /// Commands go out now and the mixer fits them to the next bar.
    public func tick(beat: Int) {
        let bar = beat / 4, inBar = beat % 4
        let inPhrase = bar % barsPerPhrase
        currentBar = bar
        // End of phrase: announcing effect on the last beat, released when the next one starts.
        if inBar == 0, let id = performing {
            session.stutter(id, on: false)
            performing = nil
        }
        if inBar == 3, inPhrase == barsPerPhrase - 1 || forceChange { announce(bar: bar) }
        guard inBar == 0 else { return }
        if bar == 0 { startPhrase(bar: 0); return }
        if forceChange {
            forceChange = false
            startPhrase(bar: bar)
        } else if inPhrase == barsPerPhrase - 1 {
            startPhrase(bar: bar + 1)
        } else if inPhrase == barsPerPhrase / 2 - 1 {
            vary(bar: bar + 1)
        }
    }

    // MARK: - Phrases

    private func nextSection() -> Section {
        if plan.isEmpty {
            // Arc of about 8 phrases (64 bars, ~2 min at 120 BPM); then another, different one.
            plan = [.build, .peak, .peak, .breakdown, .build, .peak, .breakdown]
            if random() < 0.4 { plan.insert(.build, at: 4) }
            if random() < 0.3 { plan.append(.outro) }
        }
        return plan.removeFirst()
    }

    private func startPhrase(bar: Int) {
        phrase += 1
        phraseBar = bar
        // Clips that have just loaded or have moved.
        if phrase > 0 { scan() }
        if holdNext {
            holdNext = false
            log("phrase", "repeats", bar: bar)
            return
        }
        section = phrase == 0 ? firstSection : nextSection()
        let base: Double
        switch section {
        case .intro: base = 0.2
        case .build: base = 0.5
        case .peak: base = 0.92
        case .breakdown: base = 0.35
        case .outro: base = 0.25
        }
        intensity = max(0.05, min(1, base + bias + (random() - 0.5) * 0.15))
        var target = chooseSet(bar: bar)
        let fixed = fixLows(&target, bar: bar)
        apply(target: target, bar: bar, kind: "phrase", note: fixed)
    }

    /// Mid-phrase variation: another clip on a track that's already playing.
    private func vary(bar: Int) {
        let playing = active.enumerated().compactMap { t, s in s == nil ? nil : t }
            .filter { candidates[$0].count > 1 && !isLocked($0, bar: bar) }
        guard !playing.isEmpty, exploring || random() < 0.7 else { return }
        let t = playing[Int(random() * Double(playing.count)) % playing.count]
        var target = active
        target[t] = pick(t, avoid: active[t], with: keys(of: target, except: t))
        let fixed = fixLows(&target, bar: bar)
        apply(target: target, bar: bar, kind: "variation", note: fixed)
    }

    /// How many tracks and which: intensity rules; the base enters on the build and leaves on the break.
    /// Tracks in the player's hands stay as they are and count as playing.
    private func chooseSet(bar: Int) -> [Int?] {
        let locked = (0..<SessionController.tracks).filter { isLocked($0, bar: bar) }
        let tracks = tracksWithClips.filter { !locked.contains($0) }
        var target = [Int?](repeating: nil, count: SessionController.tracks)
        for t in locked { target[t] = active[t] }
        guard !tracks.isEmpty else { return target }
        let all = tracksWithClips.count
        let busy = locked.filter { active[$0] != nil }.count
        let n = max(0, min(tracks.count, Int((1 + intensity * Double(max(0, all - 1))).rounded()) - busy))
        func priority(_ t: Int) -> Double {
            let r = roles[t]
            var p = random() * 0.6
            switch section {
            case .intro, .outro: p += r == .drums ? -1 : (r == .bass ? -0.5 : 0.5)
            case .breakdown: p += r == .drums ? -0.8 : (r == .voice ? 0.6 : 0.3)
            case .build: p += r == .drums || r == .bass ? 0.8 : 0
            case .peak: p += r == .drums || r == .bass ? 1 : 0.2
            }
            if active[t] != nil { p += 0.25 } // continuity
            return p
        }
        // Priority has randomness: computed once per track, in order, so it repeats identically.
        let p = Dictionary(uniqueKeysWithValues: tracks.map { ($0, priority($0)) })
        let chosen = tracks.sorted { p[$0]! > p[$1]! }.prefix(n).sorted()
        var toPick: [Int] = []
        for t in chosen {
            // If it's already playing and fits the intensity, it stays (not everything changes at once); what
            // has few stars stays less.
            if let s = active[t], let c = candidates[t].first(where: { $0.scene == s }),
               abs(c.density - intensity) < 0.35, random() < min(0.9, 0.6 * memory.clipWeight(c.key)) {
                target[t] = s
            } else {
                toPick.append(t)
            }
        }
        for t in toPick { target[t] = pick(t, avoid: active[t], with: keys(of: target, except: t)) }
        return target
    }

    /// The track's clip whose density is closest to the intensity, with randomness and with what's
    /// learned: stars of the clip and of each pair with what is going to play.
    private func pick(_ t: Int, avoid: Int?, with others: [String], among: [Candidate]? = nil) -> Int? {
        var pool = among ?? candidates[t]
        let from = candidate(t, avoid ?? active[t])?.key
        if exploring {
            // With two or more well rated on the track, only those (what's playing counts as origin, not target).
            let top = pool.filter { memory.isTop($0.key) }
            if top.contains(where: { $0.scene != avoid }) { pool = top }
        }
        let options = pool.filter { $0.scene != avoid || pool.count == 1 }
        guard !options.isEmpty else { return nil }
        let scored = options.map { c -> (Int, Double) in
            let fit = 1 - abs(c.density - intensity)
            var w = memory.clipWeight(c.key)
            for o in others { w *= memory.pairWeight(c.key, o) }
            if let from, from != c.key {
                w *= memory.moveWeight(from, c.key)
                if exploring, !memory.tried(from, c.key) { w *= 2 }
            }
            return (c.scene, (0.3 + fit) * w * (0.6 + 0.8 * random()))
        }
        return scored.max { $0.1 < $1.1 }?.0
    }

    private func keys(of target: [Int?], except: Int) -> [String] {
        target.enumerated().compactMap { t, s in
            guard t != except, let s else { return nil }
            return candidates[t].first { $0.scene == s }?.key
        }
    }

    private func candidate(_ t: Int, _ s: Int?) -> Candidate? {
        guard let s else { return nil }
        return candidates[t].first { $0.scene == s }
    }

    /// Track gain as heard (fader, mute and solo), squared.
    private func audibleGain(_ t: Int) -> Double {
        let m = session.mix[t]
        let anySolo = session.mix.contains { $0.solo }
        if m.mute || (anySolo && !m.solo) { return 0 }
        let g = pow(10, m.volumeDb / 20)
        return g * g
    }

    /// Estimated low-end share of the mix: sum of each clip's low energy over the total.
    public func mixLow(_ target: [Int?]) -> Double {
        var low = 0.0, all = 0.0
        for t in 0..<target.count {
            guard let c = candidate(t, target[t]) else { continue }
            let e = c.energy * audibleGain(t)
            low += c.low * e
            all += e
        }
        return all > 0 ? low / all : 0
    }

    /// Don't combine two clips with heavy low end (a drum loop's kick with the bass): if the
    /// mix exceeds `maxMixLow`, the surplus heavy clip is swapped for the lightest on its track
    /// that isn't heavy; if there is none, it stays out. The bass and what's in the player's
    /// hands are respected first. Returns what it did, for the log.
    private func fixLows(_ target: inout [Int?], bar: Int) -> String? {
        guard avoidLowClash else { return nil }
        var notes: [String] = []
        for _ in 0..<SessionController.tracks {
            let heavy = (0..<target.count).filter { (candidate($0, target[$0])?.low ?? 0) >= heavyLow && audibleGain($0) > 0 }
            guard heavy.count >= 2, mixLow(target) > maxMixLow else { break }
            // The one that matters most stays: in the player's hands, then the bass, then the most low end.
            func importance(_ t: Int) -> (Int, Double) {
                let c = candidate(t, target[t])!
                return ((isLocked(t, bar: bar) ? 2 : 0) + (roles[t] == .bass ? 1 : 0), c.low * c.energy * audibleGain(t))
            }
            let keep = heavy.max { importance($0) < importance($1) }!
            let movable = heavy.filter { $0 != keep && !isLocked($0, bar: bar) }
            guard let t = movable.max(by: { candidate($0, target[$0])!.low < candidate($1, target[$1])!.low }) else { break }
            let lighter = candidates[t].filter { $0.low < heavyLow }
            if lighter.isEmpty {
                target[t] = nil
                notes.append("\(session.mix[t].title) out (bass)")
            } else {
                target[t] = pick(t, avoid: nil, with: keys(of: target, except: t), among: lighter)
                notes.append("\(session.mix[t].title) lighter (bass)")
            }
        }
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
    }

    private func apply(target: [Int?], bar: Int, kind: String, note: String? = nil) {
        var changes: [String] = []
        previous = active
        previousMoves = lastMoves
        lastMoves = []
        changeBar = bar
        for t in 0..<SessionController.tracks where target[t] != active[t] && !isLocked(t, bar: bar) {
            if let s = target[t] {
                if let a = candidate(t, active[t]), let b = candidate(t, s) { lastMoves.append((a.key, b.key)) }
                session.launch(SlotID(track: t, scene: s))
                changes.append("+\(session.mix[t].title): \(candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)")")
            } else {
                session.stopTrack(t)
                changes.append("−\(session.mix[t].title)")
            }
            active[t] = target[t]
        }
        // If the player moved the master, that value is the new base.
        if let last = lastMasterSet, abs(session.masterDb - last) > 0.05 {
            baseMasterDb = session.masterDb + (baseMasterDb - last)
        }
        // Headroom: n unrelated tracks add 10·log10(n) dB; from 2 up, the master is lowered by that.
        let n = Double(active.compactMap { $0 }.count)
        let db = baseMasterDb - max(0, 10 * log10(n / 2))
        session.setMaster(db: db)
        lastMasterSet = session.masterDb
        var detail = changes.isEmpty ? "no changes" : changes.joined(separator: ", ")
        if let note { detail += " [\(note)]" }
        log(kind, detail, bar: bar)
    }

    /// Last beat before the change: stutter, reverse or tape stop on the drums (or on what plays).
    private func announce(bar: Int) {
        guard performing == nil, random() < 0.55 else { return }
        let drums = active.enumerated().compactMap { t, s in s == nil || isLocked(t, bar: bar) ? nil : t }
            .sorted { roles[$0] == .drums && roles[$1] != .drums }
        guard let t = drums.first, let s = active[t] else { return }
        let next = plan.first ?? .build
        let mode: PerformMode = next == .breakdown ? .tapeStop : (random() < 0.6 ? .stutter : .reverse)
        session.setPerformMode(mode)
        session.setStutterDivision(mode == .tapeStop ? 0.25 : (random() < 0.5 ? 0.25 : 0.125))
        let id = SlotID(track: t, scene: s)
        session.stutter(id, on: true)
        performing = id
        log("effect", "\(mode) on \(session.mix[t].title)", bar: bar)
    }

    // MARK: - Utilities

    public func clipName(_ t: Int) -> String {
        guard let s = active[t] else { return "" }
        return candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)"
    }

    private func log(_ kind: String, _ detail: String, bar: Int? = nil) {
        events.append(Event(bar: bar ?? -1, kind: kind, detail: detail, section: section.rawValue,
                            intensity: (intensity * 100).rounded() / 100))
        trace("impro", kind, ["bar": bar ?? -1, "detail": detail, "section": section.rawValue, "intensity": intensity])
    }

    /// 0..<1, xorshift: fast and repeatable with the same seed.
    private func random() -> Double {
        rng ^= rng << 13
        rng ^= rng >> 7
        rng ^= rng << 17
        return Double(rng >> 11) / Double(1 << 53)
    }
}
