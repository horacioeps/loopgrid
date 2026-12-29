import Combine
import Foundation

/// Several decks through the same output: mixer A (the usual one) and, if any, B, C and D.
///
/// Each of the others is a whole `Mixer` (8 tracks, effects, PADS…) whose transport is A's:
/// at the start of each block it copies its time, tempo and grid (`Mixer.leader`). All are computed
/// block by block on the same audio thread, A first, so they land on the same sample as A
/// with no drift. The sum, with each deck's gain, goes out through a single node (`AudioHost.source`): whatever
/// gets recorded from the output carries them all.
///
/// With no decks other than A, `render` is exactly A's (not one sample different).
public final class DeckBus: @unchecked Sendable {
    /// Decks that fit: A, B, C and D.
    public static let decks = 4
    /// Gain of each deck: A, B, C, D.
    public typealias Gains = SIMD4<Float>
    public let a: Mixer

    enum Command {
        case attach(Int, Mixer)
        case detach(Int)
        case gains(Gains)
        /// Gains that come in right at that time of the bar (the cuts of the automatic crossfader).
        case cue(Double, Gains)
        case cancelCue
    }

    private let commands = SPSCRing<Command>(capacity: 256)
    /// Decks already disconnected, to release them on the main thread.
    let retired = SPSCRing<AnyObject>(capacity: 64)

    // Audio thread.
    private final class Lane {
        var mixer: Mixer?
        var detaching = false
        var gain: Float = 0
    }
    private let lanes = (1..<DeckBus.decks).map { _ in Lane() }
    private var target = Gains(1, 0, 0, 0)
    /// For the tests: the last cut and how many samples it was off.
    private(set) var lastCue = (beat: 0.0, error: Double.infinity)
    private var cue: (beat: Double, gains: Gains)?
    private var gainA: Float = 1
    private let bl: UnsafeMutablePointer<Float>
    private let br: UnsafeMutablePointer<Float>
    /// The highest a deck reaches on its own in each sample.
    private let pl: UnsafeMutablePointer<Float>
    private let pr: UnsafeMutablePointer<Float>
    private let smoothing: Float

    public init(a: Mixer) {
        self.a = a
        bl = .allocate(capacity: a.maxBlock)
        br = .allocate(capacity: a.maxBlock)
        bl.initialize(repeating: 0, count: a.maxBlock)
        br.initialize(repeating: 0, count: a.maxBlock)
        pl = .allocate(capacity: a.maxBlock)
        pr = .allocate(capacity: a.maxBlock)
        pl.initialize(repeating: 0, count: a.maxBlock)
        pr.initialize(repeating: 0, count: a.maxBlock)
        // 10 ms, like the track volume: moving the crossfader makes no clicks.
        smoothing = 1 - expf(Float(-1.0 / (0.01 * a.sampleRate)))
    }

    deinit {
        bl.deallocate()
        br.deallocate()
        pl.deallocate()
        pr.deallocate()
    }

    // MARK: Main thread

    /// Connects `m` as deck `deck` (1 = B, 2 = C, 3 = D): from the next block it follows A's transport.
    func attach(_ m: Mixer, deck: Int) {
        m.leader = a
        push(.attach(deck, m))
    }

    /// That deck fades to zero (10 ms) and disconnects.
    func detach(deck: Int) { push(.detach(deck)) }

    /// Gain of each deck (given by `DeckPair.mix`).
    func setGains(_ g: Gains) { push(.gains(g)) }

    func cue(_ g: Gains, at beat: Double) { push(.cue(beat, g)) }
    func cancelCue() { push(.cancelCue) }

    public func drainRetired() { while retired.pop() != nil {} }

    private func push(_ c: Command) {
        if !commands.push(c) { trace("error", "deck command queue full; command dropped", ["command": "\(c)"]) }
    }

    // MARK: Audio thread

    private func applyCommands() {
        while let c = commands.pop() {
            switch c {
            case .attach(let d, let m):
                let lane = lanes[d - 1]
                if let old = lane.mixer { _ = retired.push(old) }
                lane.mixer = m
                lane.detaching = false
                lane.gain = 0
            case .detach(let d):
                lanes[d - 1].detaching = lanes[d - 1].mixer != nil
            case .gains(let g): target = g
            case .cue(let beat, let g): cue = (beat, g)
            case .cancelCue: cue = nil
            }
        }
    }

    /// The ceiling of the sum. Each deck already comes out limited: a lone one passes as is (without
    /// rounding its peaks twice) and among several, what the sum adds gets rounded.
    @inline(__always) private static func limit(_ x: Float, alone: Float) -> Float {
        let y = max(abs(Mixer.softClip(x)), min(abs(x), alone))
        return x < 0 ? -y : y
    }

    /// `hostTime`: machine time (ticks) of the first sample; 0 = now.
    /// `phones`: the headphone feed of all decks is summed there, before the crossfader (B is heard
    /// even if the crossfader is at A). nil: it goes out with its deck's share.
    public func render(frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       phones: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>)? = nil, hostTime: UInt64 = 0) {
        applyCommands()
        guard lanes.contains(where: { $0.mixer != nil }) || gainA != 1 || target[0] != 1 else {
            a.render(frames: n, left: left, right: right, phones: phones, hostTime: hostTime)
            return
        }
        var done = 0
        while done < n {
            // Blocks that A computes at once: the others copy the transport of that same block.
            let c = min(a.maxBlock, n - done)
            let h = hostTime == 0 ? 0 : hostTime + HostTime.ticks(Double(done) / a.sampleRate)
            let l = left + done, r = right + done
            let ph = phones.map { ($0.0 + done, $0.1 + done) }
            a.render(frames: c, left: l, right: r, phones: ph, hostTime: h)
            // A pending cut that falls in this block, on its sample.
            let before = target
            var cueAt = Int.max
            if let q = cue, a.lastChunk.playing {
                let off = (q.beat - a.lastChunk.beat) * 60 / a.lastChunk.bpm * a.sampleRate
                if off < Double(c) {
                    cueAt = max(0, Int(off.rounded()))
                    lastCue = (q.beat, Double(cueAt) - off)
                    target = q.gains
                    cue = nil
                }
            }
            let alone = !lanes.contains { $0.mixer != nil }
            let ta0: Float = alone ? 1 : before[0], ta1: Float = alone ? 1 : target[0]
            var ga = gainA
            for i in 0..<c {
                ga += ((i < cueAt ? ta0 : ta1) - ga) * smoothing
                l[i] *= ga
                r[i] *= ga
                pl[i] = abs(l[i])
                pr[i] = abs(r[i])
            }
            if abs(ga - ta1) < 1e-6 { ga = ta1 }
            gainA = ga
            for (k, lane) in lanes.enumerated() {
                guard let m = lane.mixer else { continue }
                m.render(frames: c, left: bl, right: br, phones: ph, hostTime: h)
                // Launching on another deck with all stopped starts A on the next block; that
                // deck's stuff, queued for beat 0, comes in on that same sample.
                if m.wantsStart {
                    m.wantsStart = false
                    a.startRequested = true
                }
                let t0: Float = lane.detaching ? 0 : before[k + 1], t1: Float = lane.detaching ? 0 : target[k + 1]
                var g = lane.gain
                for i in 0..<c {
                    g += ((i < cueAt ? t0 : t1) - g) * smoothing
                    let x = bl[i] * g, y = br[i] * g
                    l[i] += x
                    r[i] += y
                    pl[i] = max(pl[i], abs(x))
                    pr[i] = max(pr[i], abs(y))
                }
                if abs(g - t1) < 1e-6 { g = t1 }
                lane.gain = g
                if lane.detaching, g == 0 {
                    _ = retired.push(m)
                    lane.mixer = nil
                    lane.detaching = false
                }
            }
            for i in 0..<c {
                l[i] = Self.limit(l[i], alone: pl[i])
                r[i] = Self.limit(r[i], alone: pr[i])
            }
            done += c
        }
    }
}

/// The two decks on the main thread: session A (the usual one) and B, with A's tempo and
/// key, the crossfader and the shared transport.
public final class DeckPair: ObservableObject {
    /// Which key plays: song A's, B's or an intermediate one (each deck gets transposed).
    public enum KeyChoice: String, Codable, CaseIterable, Sendable {
        case a, b, middle
        public var title: String {
            switch self {
            case .a: return "Key of A"
            case .b: return "Key of B"
            case .middle: return "In between"
            }
        }
    }

    /// Crossfader curve: constant power (at the center, −3 dB each) or cut (both
    /// full until near the edge, like on a scratch mixer).
    public enum Curve: String, Codable, CaseIterable, Sendable {
        case power, cut
        public var title: String { self == .power ? "Smooth" : "Cut" }
    }

    public let bus: DeckBus
    public let a: SessionController
    @Published public private(set) var b: SessionController?
    /// 0 = only A, 1 = only B.
    @Published public private(set) var crossfader = 0.5
    @Published public private(set) var curve = Curve.power
    @Published public private(set) var keyChoice = KeyChoice.a
    /// The key of each song in its session: “A's key / B's / intermediate” come from there.
    @Published public private(set) var homeKeyA: MusicalKey
    @Published public private(set) var homeKeyB: MusicalKey?
    /// The crossfader that moves by itself.
    public private(set) lazy var auto = AutoFader(pair: self)
    /// Decks C and D (`DeckNet.swift`): background, or in the net with A and B.
    @Published public internal(set) var extras: [Extra?] = [nil, nil]
    /// How loud each deck of the net plays (A, B, C, D; sum to 1). Only counts with an extra in it.
    @Published public internal(set) var net: [Double] = [1, 0, 0, 0]
    var extraSubscriptions: [Set<AnyCancellable>] = [[], []]
    /// Time of the last step of the backgrounds' automatic entry.
    var assistBeat: Double?
    private var subscriptions: Set<AnyCancellable> = []
    private var bSubscriptions: Set<AnyCancellable> = []
    /// Disconnected B decks that the audio hasn't released yet.
    var leaving: [SessionController] = []

    public init(bus: DeckBus, a: SessionController) {
        self.bus = bus
        self.a = a
        homeKeyA = a.key
        // A rules: its tempo (also FOLLOW's and a new song's) passes to B, which gets re-warped.
        a.$bpm.dropFirst().sink { [weak self] v in
            self?.b?.setBpm(v)
            self?.extras.forEach { $0?.session.setBpm(v) }
        }.store(in: &subscriptions)
        a.$key.dropFirst().sink { [weak self] k in
            guard let self else { return }
            followKey(k)
            guard keyChoice == .a else { return }
            homeKeyA = k
            if let b, let hb = homeKeyB { b.setKey(keys(choice: .a, homeA: k, homeB: hb).b) }
        }.store(in: &subscriptions)
    }

    public static func gains(_ x: Double, curve: Curve) -> (a: Float, b: Float) {
        let x = min(1, max(0, x))
        switch curve {
        case .power:
            return (Float(cos(x * .pi / 2)), Float(sin(x * .pi / 2)))
        case .cut:
            // Full up to the middle; from there to zero with a quarter cosine.
            let ga = x <= 0.5 ? 1 : cos((x - 0.5) * .pi)
            let gb = x >= 0.5 ? 1 : cos((0.5 - x) * .pi)
            return (Float(ga), Float(gb))
        }
    }

    // MARK: Deck B

    /// Creates the empty deck B, already playing in time with A (no clips yet: nothing sounds).
    @discardableResult
    public func makeB(synchronous: Bool = false) -> SessionController {
        if let b { return b }
        let m = Mixer(sampleRate: a.mixer.sampleRate, bpm: a.bpm)
        bus.attach(m, deck: 1)
        let s = SessionController(mixer: m, synchronous: synchronous)
        s.useCache = a.useCache
        s.setBpm(a.bpm)
        b = s
        s.$key.dropFirst().sink { [weak self] k in
            guard let self, keyChoice == .b else { return }
            homeKeyB = k
            a.setKey(keys(choice: .b, homeA: homeKeyA, homeB: k).a)
        }.store(in: &bSubscriptions)
        // Tempo belongs to both: if changed from B (a PADS lesson, voice), A follows it.
        // A moment later, when B already has its own set.
        s.$bpm.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak s] _ in
            guard let self, let s, b === s, abs(s.bpm - a.bpm) > 0.001 else { return }
            a.setBpm(s.bpm)
        }.store(in: &bSubscriptions)
        membersChanged()
        trace("platos", "deck B created", ["bpm": a.bpm])
        return s
    }

    /// A session file as it opens on B: at A's tempo and in the chosen key.
    /// That way it is stretched only once, straight to what is going to play.
    public func adjustedForB(_ file: SessionController.File) -> SessionController.File {
        var f = file
        let home = MusicalKey.parse(file.key) ?? a.key
        homeKeyB = home
        f.bpm = a.bpm
        f.key = keys(choice: keyChoice, homeA: homeKeyA, homeB: home).b.short
        return f
    }

    /// Opens `file` on deck B (creating it if needed). The paths must already exist.
    @discardableResult
    public func loadB(_ file: SessionController.File, synchronous: Bool = false) -> SessionController {
        let s = makeB(synchronous: synchronous)
        s.stopAll()
        for t in 0..<SessionController.tracks {
            for sc in 0..<SessionController.scenes where s.slot(SlotID(track: t, scene: sc)).status != .empty {
                s.clear(SlotID(track: t, scene: sc))
            }
        }
        s.restore(adjustedForB(file))
        applyKeys()
        trace("platos", "song on deck B", ["clips": file.slots.count, "bpm": a.bpm, "key": s.key.short])
        return s
    }

    /// Removes deck B (fades out in 10 ms).
    public func removeB() {
        guard let s = b else { return }
        if !netOn { auto.setOn(false) }
        s.stopAll()
        s.auto.stop(reason: "deck B removed")
        bus.detach(deck: 1)
        leaving.append(s)
        bSubscriptions = []
        b = nil
        homeKeyB = nil
        if keyChoice != .a { a.setKey(homeKeyA) }
        membersChanged()
        trace("platos", "deck B removed")
    }

    // MARK: Mix

    /// By hand (mouse, keys, controller): overrides the self-moving one until its next change.
    public func setCrossfader(_ x: Double) {
        auto.touched()
        autoSet(x)
    }

    /// A cut that comes in at that exact time (`AutoFader`).
    func cue(_ x: Double, at beat: Double) {
        guard b != nil else { return }
        let g = Self.gains(x, curve: curve)
        var all = mix
        (all[0], all[1]) = (g.a, g.b)
        bus.cue(all, at: beat)
    }

    /// The A ↔ B crossfader, without counting as moved by hand.
    func autoSet(_ x: Double) {
        let v = min(1, max(0, x))
        guard v != crossfader else { return }
        crossfader = v
        applyGains()
    }

    public func setCurve(_ c: Curve) {
        guard c != curve else { return }
        curve = c
        applyGains()
    }

    func applyGains() { bus.setGains(mix) }

    // MARK: Key

    public func setKeyChoice(_ c: KeyChoice) {
        guard c != keyChoice else { return }
        keyChoice = c
        trace("platos", "key", ["choice": c.rawValue])
        applyKeys()
    }

    /// A's starting key (when opening another song on A).
    public func setHomeKeyA(_ k: MusicalKey) {
        homeKeyA = k
        applyKeys()
    }

    private func applyKeys() {
        guard let hb = homeKeyB, let b else { return }
        let k = keys(choice: keyChoice, homeA: homeKeyA, homeB: hb)
        a.setKey(k.a)
        b.setKey(k.b)
    }

    /// Tonic of the relative major (transposition is measured this way: Am and C don't move).
    public static func majorPc(_ k: MusicalKey) -> Int { k.mode == .minor ? (k.tonic + 3) % 12 : k.tonic }

    /// Each deck's key for a choice. Intermediate: both move toward the
    /// other the short way, each in its mode (A goes up what B goes down, ±1 semitone).
    public func keys(choice: KeyChoice, homeA: MusicalKey, homeB: MusicalKey) -> (a: MusicalKey, b: MusicalKey) {
        func inMode(_ pc: Int, _ like: MusicalKey) -> MusicalKey {
            MusicalKey(tonic: like.mode == .minor ? pc - 3 : pc, mode: like.mode)
        }
        let pa = Self.majorPc(homeA), pb = Self.majorPc(homeB)
        switch choice {
        case .a: return (homeA, inMode(pa, homeB))
        case .b: return (inMode(pb, homeA), homeB)
        case .middle:
            var d = ((pb - pa) % 12 + 12) % 12
            if d > 6 { d -= 12 }
            let mid = pa + d / 2
            return (inMode(mid, homeA), inMode(mid, homeB))
        }
    }

    // MARK: Shared transport

    /// Stopping on either deck stops them all.
    public func stopBoth() {
        a.stopAll()
        b?.stopAll()
        extras.forEach { $0?.session.stopAll() }
    }

    /// Events of both mixers (about 30 times per second, or after each block in tests).
    public func pump() {
        a.pump()
        b?.pump()
        extras.forEach { $0?.session.pump() }
        tickExtras(now: a.live.beat, playing: a.transportPlaying)
        auto.tick(now: a.live.beat, playing: a.transportPlaying)
        for s in leaving { s.pump() }
        bus.drainRetired()
        if !leaving.isEmpty, !leaving.contains(where: { $0.isBusy }) {
            // Released when the audio no longer uses it: what's left in the retired queue is freed by main thread.
            leaving.removeAll()
        }
    }
}

/// `mashups/<nombre>.json` with `"kind": "platos"`: two songs playing at once, each on its
/// deck, with what was needed to hear it the same again.
public struct PlatosMashup: Codable, Equatable, Sendable {
    public struct SessionRef: Codable, Equatable, Sendable {
        /// Path in the hub (`sesiones/X.json`, `ipad/sesiones/X_v2.json`) and its hash.
        public var hub: String
        public var sha256: String
        /// Session name (the file's, without .json).
        public var name: String
        public init(hub: String, sha256: String, name: String) {
            self.hub = hub
            self.sha256 = sha256
            self.name = name
        }
    }

    public struct Deck: Codable, Equatable, Sendable {
        public var session: SessionRef
        /// Key of the song in its session and the one that was playing.
        public var homeKey: String
        public var key: String
        public var quantum: Double
        public var masterDb: Double
        public var tracks: [TrackMix]
        public var effects: [[EffectSetting]]
        /// Cells that were playing (track, scene).
        public var playing: [SlotID]
        public init(session: SessionRef, homeKey: String, key: String, quantum: Double, masterDb: Double,
                    tracks: [TrackMix], effects: [[EffectSetting]], playing: [SlotID]) {
            self.session = session
            self.homeKey = homeKey
            self.key = key
            self.quantum = quantum
            self.masterDb = masterDb
            self.tracks = tracks
            self.effects = effects
            self.playing = playing
        }
    }

    public var kind = "platos"
    public var version = 1
    public var name: String
    /// Common tempo (A's).
    public var bpm: Double
    public var keyChoice: DeckPair.KeyChoice
    public var crossfader: Double
    public var curve: DeckPair.Curve
    public var a: Deck
    public var b: Deck
    public var created: String?
    public var device: String?
    /// Decks C and D, if any, and the net point. The iPad, which lacks them yet, opens A and B.
    public var extras: [ExtraDeck]? = nil
    public var net: [Double]? = nil

    public struct ExtraDeck: Codable, Equatable, Sendable {
        /// 2 = C, 3 = D.
        public var index: Int
        public var deck: Deck
        public var role: DeckPair.Extra.Role
        public var levelDb: Double
        public var assist: Bool
        public init(index: Int, deck: Deck, role: DeckPair.Extra.Role, levelDb: Double, assist: Bool) {
            self.index = index
            self.deck = deck
            self.role = role
            self.levelDb = levelDb
            self.assist = assist
        }
    }

    public init(name: String, bpm: Double, keyChoice: DeckPair.KeyChoice, crossfader: Double, curve: DeckPair.Curve,
                a: Deck, b: Deck, created: String? = nil, device: String? = nil) {
        self.name = name
        self.bpm = bpm
        self.keyChoice = keyChoice
        self.crossfader = crossfader
        self.curve = curve
        self.a = a
        self.b = b
        self.created = created
        self.device = device
    }

    /// Just takes a glance: is it a deck mashup? (column ones are `"kind": "columnas"`).
    public static func isPlatos(_ json: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any])?["kind"] as? String == "platos"
    }

    public func encoded() -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(self)) ?? Data()
    }

    /// What has to be saved of a deck.
    public static func deck(_ s: SessionController, ref: SessionRef, homeKey: MusicalKey) -> Deck {
        let playing = (0..<SessionController.tracks).compactMap { t in s.playingSlot[t].map { SlotID(track: t, scene: $0) } }
        return Deck(session: ref, homeKey: homeKey.short, key: s.key.short, quantum: s.quantum, masterDb: s.masterDb,
                    tracks: s.mix, effects: s.effects, playing: playing)
    }

    /// The saved mix on top of a session already open on its deck (volumes, mutes, effects…).
    public static func apply(_ d: Deck, to s: SessionController) {
        s.setQuantum(d.quantum)
        s.setMaster(db: d.masterDb)
        for (t, m) in d.tracks.prefix(SessionController.tracks).enumerated() {
            s.renameTrack(t, m.name)
            s.setVolume(t, db: m.volumeDb)
            s.setMute(t, m.mute)
            s.setSolo(t, m.solo)
        }
        for (t, row) in d.effects.prefix(SessionController.tracks).enumerated() {
            for (slot, e) in row.prefix(Mixer.effectSlots).enumerated() {
                s.setEffect(t, slot: slot, kind: e.kind)
                s.setEffectAmount(t, slot: slot, amount: e.amount)
                s.setEffectOn(t, slot: slot, on: e.on)
            }
        }
    }
}
