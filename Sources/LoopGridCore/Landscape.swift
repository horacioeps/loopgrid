import Combine
import Foundation
import LoopGridRemote

/// A landscape: the snapshot of what was playing (which clip on each track), with tempo and key.
public struct Landscape: Codable, Sendable, Equatable, Identifiable {
    public struct Part: Codable, Sendable, Equatable {
        /// Path in NFC: it is the clip's identity (still valid after sorting by density).
        public var path: String
        public var name: String
        /// Onsets per beat, for the energy.
        public var density: Double?

        public init(path: String, name: String, density: Double?) {
            self.path = path
            self.name = name
            self.density = density
        }
    }

    public init(id: Int, parts: [Part?], bpm: Double, key: String, fx: Int, stars: Int, favorite: Bool, first: Date, seen: Int,
                source: String) {
        self.id = id
        self.parts = parts
        self.bpm = bpm
        self.key = key
        self.fx = fx
        self.stars = stars
        self.favorite = favorite
        self.first = first
        self.seen = seen
        self.source = source
    }

    public var id: Int
    /// One per track; nil = silent.
    public var parts: [Part?]
    public var bpm: Double
    public var key: String
    /// Tracks with some effect on (8-bit mask).
    public var fx: Int
    /// AUTO stars (the last ones given; 0 = none).
    public var stars: Int
    /// Estrella puesta a mano.
    public var favorite: Bool
    public var first: Date
    /// Times it has played again.
    public var seen: Int
    /// "mano", "auto", "sugerencia", "estrellas", "generado" or "preparado": what saved it first.
    public var source: String
    /// Where it comes from, if it's a ready-made one: "Chorus", "Calm"…
    public var title: String?

    var signature: [String?] { parts.map { $0?.path } }
    /// The signature by sample (not by path): see `LandscapeRecorder.sampleKey`.
    var keySignature: [String?] { parts.map { $0.map { LandscapeRecorder.sampleKey($0.path) } } }
    public var trackCount: Int { parts.compactMap { $0 }.count }
    public var isBest: Bool { favorite || stars >= 4 }
    /// Stars for the score: a hand-given one is worth 5.
    var starValue: Double? { favorite ? 5 : stars > 0 ? Double(stars) : nil }
}

/// From which landscape to which one it went, and how many times.
public struct LandscapeMove: Codable, Sendable, Equatable {
    public var from: Int
    public var to: Int
    public var count: Int
    public var last: Date

    public init(from: Int, to: Int, count: Int, last: Date) {
        self.from = from
        self.to = to
        self.count = count
        self.last = last
    }
}

// MARK: - The score of a transition

/// Score 0-100 for going from landscape A to B, with its reasons. Mixes what is computed (key,
/// energy, how many tracks change, timbre) with memory (whether it was lived and with what stars) and,
/// if it could be measured, the audio splice (last bar of A + first of B).
public enum LandscapeScore {
    public struct Result: Sendable, Equatable {
        public var score: Int
        public var parts: [Int]
        public var facts: [Int]
    }

    /// What was measured in the splice audio.
    public struct Splice: Sendable, Equatable {
        /// Volume jump (dB) from the last bar of A to the first of B.
        public var db: Double
        /// Change in the low-end share (< 150 Hz): 0.4 = 40 % more.
        public var bass: Double
    }

    /// Weights of key, energy, tracks, timbre and history. The splice, if any, takes 15 %.
    static let weights = [0.25, 0.20, 0.20, 0.20, 0.15]
    static let spliceWeight = 0.15

    /// Energy of a landscape: each track counts 1 plus its density (on a log scale).
    public static func energy(_ s: Landscape) -> Double {
        s.parts.compactMap { $0 }.reduce(0) { $0 + 1 + log2(1 + max(0, $1.density ?? 1)) }
    }

    /// The energy in levels from 0 to 10, like Mixed In Key's "Energy Level": 8 tracks with
    /// density 1 (one onset per beat) make a 10.
    public static func level(_ s: Landscape) -> Double { min(10, energy(s) / 16 * 10) }

    public static func changed(_ a: Landscape, _ b: Landscape) -> Int {
        zip(a.parts, b.parts).filter { $0?.path != $1?.path }.count
    }

    public static func score(_ a: Landscape, _ b: Landscape, lived: Int, splice: Splice?,
                             features: (String) -> SampleFeatures?) -> Result {
        var facts = [Int](repeating: RemoteLandscapes.Fact.none, count: RemoteLandscapes.Fact.allCases.count)
        func set(_ f: RemoteLandscapes.Fact, _ v: Int) { facts[f.rawValue] = v }

        // Key. With nothing tonal in one of the two (drums only), nothing clashes.
        func tonal(_ s: Landscape) -> Bool {
            s.parts.compactMap { $0 }.contains { p in features(p.path)?.tonal ?? true }
        }
        var key = 0.9
        if tonal(a) && tonal(b) {
            switch Similarity.keyRelation(MusicalKey.parse(a.key), MusicalKey.parse(b.key)) {
            case .same, .atonal: key = 1; set(.keyRelation, 0)
            case .relative: key = 0.95; set(.keyRelation, 1)
            case .fifth: key = 0.75; set(.keyRelation, 2)
            case .other(let st):
                key = max(0.1, 0.45 - 0.06 * Double(abs(st)))
                set(.keyRelation, 3)
                set(.semitones, st)
            }
        } else {
            set(.keyRelation, 4)
        }

        // Energy: neither flat nor abrupt. The good thing is to go up or down one or two levels of 10.
        let la = level(a), lb = level(b)
        let d = abs(lb - la)
        let energyTerm: Double
        switch d {
        case ..<0.4: energyTerm = 0.6
        case ..<2.2: energyTerm = 1
        case ..<3.5: energyTerm = 1 - (d - 2.2) / 1.3 * 0.5
        default: energyTerm = max(0.1, 0.5 - (d - 3.5) * 0.15)
        }
        set(.energy, Int((la * 10).rounded()))
        set(.energyTo, Int((lb * 10).rounded()))

        // Tracks that change: one or two is smooth; many at once, a cut.
        let n = changed(a, b)
        let tracksTerm = [0.3, 0.95, 1, 0.85, 0.65, 0.45, 0.3, 0.2, 0.15][min(8, n)]
        set(.changed, n)

        // Timbre: on tracks that go from one clip to another, how similar they are; unchanged ones, continuity.
        var same = 0, both = 0, cont = 0.0
        for (pa, pb) in zip(a.parts, b.parts) {
            guard let pa, let pb else { continue }
            if pa.path == pb.path { same += 1; continue }
            guard let fa = features(pa.path), let fb = features(pb.path) else { continue }
            both += 1
            cont += max(0, 1 - Similarity.terms(fa, fb).timbre / 1.5)
        }
        let timbreTerm: Double
        if both > 0 {
            timbreTerm = (Double(same) + cont) / Double(same + both)
            set(.timbre, Int((cont / Double(both) * 100).rounded()))
        } else {
            timbreTerm = same > 0 ? 0.8 : 0.5
        }

        // History: lived and stars.
        var history = 0.5 + 0.3 * Double(lived) / Double(lived + 1)
        let stars = [a.starValue, b.starValue].compactMap { $0 }
        if !stars.isEmpty {
            let mean = stars.reduce(0, +) / Double(stars.count)
            history += 0.2 * (mean - 3) / 2
            set(.stars, Int((mean * 10).rounded()))
        }
        history = max(0, min(1, history))

        var terms = [key, energyTerm, tracksTerm, timbreTerm, history]
        var total = zip(weights, terms).reduce(0) { $0 + $1.0 * $1.1 }
        var spliceTerm = -1.0
        if let splice {
            let d = abs(splice.db)
            spliceTerm = d < 2 ? 1 : max(0.1, 1 - (d - 2) / 10)
            if abs(splice.bass) > 0.5 { spliceTerm = max(0.1, spliceTerm - 0.2) }
            total = total * (1 - spliceWeight) + spliceWeight * spliceTerm
            set(.spliceDb, Int((splice.db * 10).rounded()))
            set(.spliceBass, Int((splice.bass * 100).rounded()))
        }
        terms.append(spliceTerm)
        return Result(score: Int((total * 100).rounded()), parts: terms.map { $0 < 0 ? -1 : Int(($0 * 100).rounded()) },
                      facts: facts)
    }

    // MARK: - Audio splice

    /// One clip of the splice and its gain in the mix.
    public struct Voice: @unchecked Sendable {
        public var clip: ClipBuffer
        public var gain: Float
        public init(clip: ClipBuffer, gain: Float) {
            self.clip = clip
            self.gain = gain
        }
    }

    /// Mixes to mono the last bar of A and the first of B (at session tempo) and compares
    /// volume and low end. Off the main thread: it's a few million additions.
    public static func measureSplice(a: [Voice], b: [Voice], bpm: Double, sampleRate sr: Double) -> Splice? {
        let bar = Int((4 * 60 / bpm * sr).rounded())
        guard bar > 0, !a.isEmpty, !b.isEmpty else { return nil }
        func mix(_ voices: [Voice], last: Bool) -> [Float] {
            var out = [Float](repeating: 0, count: bar)
            for v in voices {
                let c = v.clip
                // How many clip samples per output sample (varispeed if rendered at another tempo).
                let perBeat = c.isLoop && c.beats > 0 ? Double(c.frames) / c.beats : 60 / max(1, c.renderedBpm) * sr
                let rate = perBeat / (60 / bpm * sr)
                let span = Double(bar) * rate
                var pos = last ? Double(c.frames) - span : 0
                if c.isLoop { while pos < 0 { pos += Double(c.frames) } } else if last { pos = max(0, pos) }
                for i in 0..<bar {
                    var p = Int(pos)
                    if p >= c.frames {
                        guard c.isLoop else { break }
                        p %= c.frames
                    }
                    out[i] += (c.left[p] + c.right[p]) * 0.5 * v.gain
                    pos += rate
                }
            }
            return out
        }
        func measure(_ x: [Float]) -> (rms: Double, bass: Double) {
            // One-pole low-pass at 150 Hz for the low end.
            let k = Float(1 - exp(-2 * Double.pi * 150 / sr))
            var lp: Float = 0, sum = 0.0, low = 0.0
            for s in x {
                lp += k * (s - lp)
                sum += Double(s * s)
                low += Double(lp * lp)
            }
            return ((sum / Double(x.count)).squareRoot(), sum > 0 ? low / sum : 0)
        }
        let ma = measure(mix(a, last: true)), mb = measure(mix(b, last: false))
        guard ma.rms > 1e-5, mb.rms > 1e-5 else { return nil }
        // Low end: share of energy below 150 Hz, relative (with a floor: none in A, a bass coming in counts a lot).
        return Splice(db: 20 * log10(mb.rms / ma.rms), bass: (mb.bass - ma.bass) / max(ma.bass, 0.05))
    }
}

// MARK: - What saves the landscapes

/// LANDSCAPES: as you compose, saves a snapshot of what plays when it changes and holds for
/// `holdBars` bars (without duplicating an existing one), and always when applying a suggestion and
/// when giving stars. It also notes from which one to which it went.
///
/// Lives in the session (`session.scapes`): works the same on the Mac and on the Standalone iPad. Saved
/// per session in Application Support/LoopGrid/Paisajes/<sesión>.json, not next to the session: that
/// folder is watched (every .json shows up in the menu) and the iPad copies and overwrites it.
public final class LandscapeRecorder: ObservableObject {
    /// Bars something has to play unchanged to be saved.
    public static let holdBars = 4
    public static let maxScapes = 150
    /// Possible transitions (not yet lived) shown per landscape.
    static let possiblePerScape = 2

    @Published public private(set) var scapes: [Landscape] = []
    @Published public private(set) var moves: [LandscapeMove] = []
    /// The current one: the last that played or the one just launched.
    @Published public private(set) var current: Int?
    /// What's playing is exactly the current landscape.
    @Published public private(set) var sounding = false
    /// Session of the landscapes (nil: don't save to disk).
    public private(set) var name: String?
    /// Tests and screenshots write nothing.
    public var persist = true { didSet { session.arranger.persist = persist } }
    /// A song with no landscapes gets ready-made ones (`LandscapePrep.swift`), once its clips are ready.
    public var prepares = false
    /// With this many landscapes or more, the song already has its own.
    static let enoughScapes = 4
    /// They were already prepared once: if deleted, they don't come back.
    private var prepared = false
    private var prepWait = 0
    private var prepDeadline: Date?

    /// Landscapes folder. Tests change it to a temporary one.
    nonisolated(unsafe) public static var directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LoopGrid/Paisajes", isDirectory: true)

    private unowned let session: SessionController
    /// JOURNEY: the path from one landscape to another, and who plays it.
    public private(set) lazy var travel = Traveler(session: session, recorder: self)
    private var subscription: AnyCancellable?
    private var nextID = 1
    /// What's playing now (paths as is) and since which beat.
    private var lastSig: [String?] = Array(repeating: nil, count: SessionController.tracks)
    private var since = 0.0
    private var savedThisSig = false
    /// The last one that really played (for transitions). Cut off when the transport stops.
    private var committed: Int?
    /// After applying a suggestion, launching a landscape or giving stars: the next thing that plays
    /// (different from `forceFrom`) is saved without waiting.
    private var forceFrom: [String?]?
    private var forceUntil = 0.0
    private var forceSource = "sugerencia"
    private var links: [RemoteLandscapes.Link]?
    private var linksFeatures = -1
    private var splices: [String: LandscapeScore.Splice] = [:]
    private var measuring: Set<String> = []
    private var saveItem: DispatchWorkItem?
    private static let queue = DispatchQueue(label: "loopgrid.landscapes", qos: .utility)

    init(session: SessionController) {
        self.session = session
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
    }

    // MARK: - Session

    /// Landscapes of another session: saves those of the previous one and reads this one's (`fresh`: reading
    /// nothing, for a new session).
    public func open(_ name: String?, fresh: Bool = false) {
        flush()
        travel.reset()
        session.generator.reset()
        session.arranger.open(name, fresh: fresh)
        self.name = name
        let book = fresh ? nil : name.flatMap { Self.read(Self.url($0)) ?? ($0 == "Untitled" ? Self.read(Self.url("Sin título")) : nil) }
        scapes = book?.scapes ?? []
        moves = book?.moves ?? []
        // A new session is filled by hand: nothing is invented. With one or two of yours, they're added after.
        prepared = fresh || book?.prepared == true || scapes.count >= Self.enoughScapes
        prepDeadline = nil
        nextID = max(book?.nextID ?? 1, (scapes.map(\.id).max() ?? 0) + 1)
        current = nil
        committed = nil
        forceFrom = nil
        savedThisSig = false
        lastSig = Array(repeating: nil, count: SessionController.tracks)
        sounding = false
        splices = [:]
        measuring = []
        invalidate()
        trace("scapes", "landscapes of the session", ["name": name ?? "-", "scapes": scapes.count, "moves": moves.count])
    }

    /// The same session under another name (save as): the same landscapes carry on.
    public func rename(_ newName: String) {
        guard newName != name else { return }
        if name == nil { open(newName); return }
        name = newName
        session.arranger.rename(newName)
        scheduleSave()
    }

    // MARK: - When it saves

    /// Every `pump()` of the session.
    func tick(now: Double, playing: Bool) {
        travel.tick(now: now, transport: playing)
        if prepares, !prepared { prepareIfReady() }
        guard playing else {
            if committed != nil || lastSig.contains(where: { $0 != nil }) {
                committed = nil
                lastSig = Array(repeating: nil, count: SessionController.tracks)
                savedThisSig = false
                updateSounding()
            }
            return
        }
        let sig = signatureNow()
        if sig != lastSig {
            lastSig = sig
            since = now
            savedThisSig = false
            updateSounding()
        }
        guard sig.contains(where: { $0 != nil }) else { return }
        // During a journey the steps aren't saved: they're just passing.
        if travel.playing || session.arranger.playing { savedThisSig = true; return }
        if let from = forceFrom {
            if now > forceUntil { forceFrom = nil } else if sig != from {
                forceFrom = nil
                save(sig, source: forceSource)
                return
            }
        }
        if !savedThisSig && now - since >= Double(Self.holdBars * 4) {
            save(sig, source: session.auto.on ? "auto" : "mano")
        }
    }

    /// Waits for the clips to load and be measured (8 s at most: unmeasured is fine too).
    private func prepareIfReady() {
        prepWait += 1
        guard prepWait % 10 == 0, !session.isBusy, name != nil, name != "Untitled" else { return }
        let ready = (0..<SessionController.tracks).flatMap { t in (0..<SessionController.scenes).map { session.slot(SlotID(track: t, scene: $0)) } }
            .filter { $0.status == .ready }
        guard ready.count >= LandscapeGenerator.prepClips else { return }
        if prepDeadline == nil {
            prepDeadline = Date().addingTimeInterval(8)
            session.suggest.measureMissing()
        }
        guard Date() > prepDeadline! || ready.allSatisfy({ $0.homePath.map { features($0) != nil } ?? true }) else { return }
        prepareNow()
    }

    /// Prepares the song's landscapes and their steps, and saves them. Returns how many.
    @discardableResult
    public func prepareNow() -> Int {
        prepared = true
        let t0 = Date(), p = session.generator.prepared()
        var number: [Int: Int] = [:]
        for s in p.scapes {
            if let same = scapes.first(where: { $0.keySignature == s.keySignature }) { number[s.id] = same.id; continue }
            var new = s
            new.id = nextID
            nextID += 1
            number[s.id] = new.id
            scapes.append(new)
        }
        // `count` 0: a prepared step, not yet played.
        for m in p.steps {
            guard let a = number[m.from], let b = number[m.to], a != b, !moves.contains(where: { $0.from == a && $0.to == b }) else { continue }
            moves.append(LandscapeMove(from: a, to: b, count: 0, last: Date()))
        }
        trace("scapes", "landscapes prepared", ["name": name ?? "-", "scapes": p.scapes.count, "steps": p.steps.count, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        changed()
        return p.scapes.count
    }

    /// When applying a suggestion: saves what was before (if it played at least a bar) and what
    /// comes out of it as soon as it plays.
    func suggestionApplied() {
        let now = session.live.beat
        if session.transportPlaying, lastSig.contains(where: { $0 != nil }), !savedThisSig, now - since >= 4 {
            save(lastSig, source: "sugerencia")
        }
        forceFrom = lastSig
        forceUntil = now + 32
        forceSource = "sugerencia"
    }

    /// AUTO stars for what's playing: saved right away and noted on it.
    public func rated(_ stars: Int) {
        guard lastSig.contains(where: { $0 != nil }) else { return }
        if !savedThisSig { save(lastSig, source: "estrellas") }
        guard let id = committed, let i = scapes.firstIndex(where: { $0.id == id }) else { return }
        scapes[i].stars = max(1, min(5, stars))
        changed()
    }

    private func signatureNow() -> [String?] {
        (0..<SessionController.tracks).map { t in session.playingSlot[t].flatMap { session.slot(SlotID(track: t, scene: $0)).homePath } }
    }

    private static func nfc(_ sig: [String?]) -> [String?] { sig.map { $0?.precomposedStringWithCanonicalMapping } }
    private static func keys(_ sig: [String?]) -> [String?] { sig.map { $0.map(sampleKey) } }

    /// Saves what's playing (or counts the existing one once more) and the transition from the previous one.
    private func save(_ sig: [String?], source: String) {
        savedThisSig = true
        let key = Self.nfc(sig)
        let id: Int
        if let i = scapes.firstIndex(where: { $0.keySignature == Self.keys(key) }) {
            scapes[i].seen += 1
            id = scapes[i].id
        } else {
            var parts: [Landscape.Part?] = []
            for t in 0..<SessionController.tracks {
                guard let p = key[t], let scene = session.playingSlot[t] else { parts.append(nil); continue }
                let info = session.slot(SlotID(track: t, scene: scene))
                parts.append(.init(path: p, name: SlotInfo.displayName(info.name),
                                   density: info.analysis?.onsetsPerBeat ?? session.suggest.features(p)?.density))
            }
            var fx = 0
            for t in 0..<SessionController.tracks where session.effects[t].contains(where: { $0.kind != .none && $0.on && $0.amount > 0.05 }) {
                fx |= 1 << t
            }
            let s = Landscape(id: nextID, parts: parts, bpm: session.bpm, key: session.key.short, fx: fx, stars: 0,
                              favorite: false, first: Date(), seen: 1, source: source)
            nextID += 1
            scapes.append(s)
            id = s.id
            prune()
            trace("scapes", "new landscape", ["id": id, "source": source, "tracks": s.trackCount,
                                              "clips": parts.compactMap { $0?.name }])
        }
        if let from = committed, from != id { addMove(from, id) }
        committed = id
        current = id
        updateSounding()
        changed()
    }

    private func addMove(_ from: Int, _ to: Int) {
        if let i = moves.firstIndex(where: { $0.from == from && $0.to == to }) {
            moves[i].count += 1
            moves[i].last = Date()
        } else {
            moves.append(LandscapeMove(from: from, to: to, count: 1, last: Date()))
        }
        trace("scapes", "transition", ["from": from, "to": to])
    }

    /// Above the cap the oldest ones that aren't among the best are forgotten.
    private func prune() {
        while scapes.count > Self.maxScapes {
            guard let i = scapes.firstIndex(where: { !$0.isBest && $0.id != current }) else { break }
            let gone = scapes.remove(at: i).id
            moves.removeAll { $0.from == gone || $0.to == gone }
        }
    }

    private func updateSounding() {
        let now = current.flatMap { id in scapes.first { $0.id == id } }.map { $0.keySignature == Self.keys(lastSig) } ?? false
        if now != sounding { sounding = now }
    }

    // MARK: - Commands

    /// `param("scape/…")`.
    public func handle(_ path: [String], value: Double) {
        let id = Int(value)
        switch path.first ?? "" {
        case "launch": launch(id)
        case "morph": morph(id)
        case "star": toggleStar(id)
        case "forget": forget(id)
        case "travel": travel.handle(path.count > 1 ? path[1] : "", value: value)
        default: trace("remote", "landscape parameter with no target", ["target": path.joined(separator: "/")])
        }
    }

    /// The same sample even if it changes folder or comes from the hub as FLAC: «x.wav», «…/Hub/…/x.wav»
    /// and «x.wav.flac» are the same. Landscapes saved before the change keep working.
    public static func sampleKey(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        let bare = (name as NSString).deletingPathExtension
        if (name as NSString).pathExtension.lowercased() == "flac", !(bare as NSString).pathExtension.isEmpty { name = bare }
        return name.lowercased()
    }

    /// Scene of each track where the landscape's clip is now: -1 silent, -2 it's gone.
    public func scenes(_ s: Landscape) -> [Int] {
        (0..<SessionController.tracks).map { t in
            guard let p = s.parts[t]?.path else { return -1 }
            let key = Self.sampleKey(p)
            let here = (0..<SessionController.scenes).filter { session.slot(SlotID(track: t, scene: $0)).status != .empty }
            return here.first { session.slot(SlotID(track: t, scene: $0)).homePath?.precomposedStringWithCanonicalMapping == p }
                ?? here.first { session.slot(SlotID(track: t, scene: $0)).homePath.map(Self.sampleKey) == key }
                ?? -2
        }
    }

    /// Launches the landscape quantized, like a scene: its clips and stop the other tracks, in one command.
    @discardableResult
    public func launch(_ id: Int) -> Bool {
        guard let s = scapes.first(where: { $0.id == id }) else { return false }
        return launch(s)
    }

    /// The same with one not yet saved (generated ones have a negative id).
    @discardableResult
    func launch(_ s: Landscape) -> Bool {
        let id = s.id
        // Launching by hand cuts off the journey (or morphing) that was playing.
        if travel.playing { travel.stop() }
        let at = scenes(s)
        var entries: [SceneBatch.Entry] = []
        for t in 0..<SessionController.tracks {
            let sc = at[t]
            if sc >= 0, session.slot(SlotID(track: t, scene: sc)).status == .ready, let clip = session.clipBuffer(SlotID(track: t, scene: sc)) {
                // What already plays the same carries on without a cut.
                if session.keepsPlaying(t, sc) { continue }
                entries.append(.init(track: t, slot: sc, clip: clip))
            } else if session.playingSlot[t] != nil || (session.queuedSlot[t] ?? -1) >= 0 {
                entries.append(.init(track: t, slot: -1, clip: nil))
            }
        }
        guard at.contains(where: { $0 >= 0 }) else {
            trace("warn", "landscape with no clips in the session", ["id": id])
            return false
        }
        trace("ui", "launch landscape", ["id": id, "entries": entries.count])
        // On the song's bar: at the earliest, on the next bar (4 beats).
        if !entries.isEmpty { session.mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries, minQuantum: 4))) }
        forceFrom = lastSig
        forceUntil = session.live.beat + 32
        forceSource = "mano"
        current = id >= 0 ? id : nil
        updateSounding()
        return true
    }

    /// Saves a generated one that hasn't played. Returns its number (the one it had, if an equal exists).
    @discardableResult
    public func adopt(_ s: Landscape) -> Int {
        if let i = scapes.first(where: { $0.keySignature == s.keySignature }) { return i.id }
        var new = s
        new.id = nextID
        new.seen = 0
        new.source = "generado"
        nextID += 1
        scapes.append(new)
        prune()
        trace("scapes", "generated landscape saved", ["id": new.id, "tracks": new.trackCount])
        changed()
        return new.id
    }

    /// MORPHING: to the landscape with a crossfade. If it resembles what plays (2 tracks or fewer
    /// change and the step score is 75 or more), a single crossfade; if not, a JOURNEY with
    /// in-betweens and a crossfade at each step (`Traveler.morphBars` bars per step). Stopped,
    /// with nothing playing or with clips that are gone: same as launching it.
    @discardableResult
    public func morph(_ id: Int) -> Bool {
        guard let b = scapes.first(where: { $0.id == id }) else { return false }
        let sb = scenes(b)
        guard session.transportPlaying, signatureNow().contains(where: { $0 != nil }), !sb.contains(-2) else { return launch(id) }
        let a = soundingScape()
        let sa = scenes(a)
        let changed = (0..<SessionController.tracks).filter { sa[$0] != sb[$0] }.count
        if changed == 0 && !travel.playing {
            current = id
            updateSounding()
            return true
        }
        let score = scorer()
        let direct = score(a, b)
        let result: TravelSearch.Result
        if changed <= Self.morphNearTracks && direct >= Self.morphNearScore {
            result = TravelSearch.Result(path: [a, b], scores: [-1, direct], direct: direct, barrier: 1, nodes: 2)
        } else {
            result = TravelSearch.find(from: a, to: b, among: scapes.filter { !scenes($0).contains(-2) }, intensity: 0, score: score)
        }
        trace("scapes", "morphing", ["from": a.id, "to": id, "changed": changed, "direct": direct, "steps": result.path.count,
                                     "barrier": result.barrierScore])
        guard travel.morph(result: result) else { return launch(id) }
        current = id
        forceFrom = nil
        updateSounding()
        return true
    }

    /// MORPHING: "resembles" if at most this many tracks change and the step score reaches this.
    public static let morphNearTracks = 2
    public static let morphNearScore = 75

    /// What plays now as a landscape: the current one if it plays as is; if not (halfway through a morph,
    /// or something not yet saved), a temporary one with a negative id.
    private func soundingScape() -> Landscape {
        if sounding, !travel.playing, let c = current, let s = scapes.first(where: { $0.id == c }) { return s }
        var parts: [Landscape.Part?] = []
        for t in 0..<SessionController.tracks {
            guard let scene = session.playingSlot[t], let p = session.slot(SlotID(track: t, scene: scene)).homePath else { parts.append(nil); continue }
            let info = session.slot(SlotID(track: t, scene: scene))
            let path = p.precomposedStringWithCanonicalMapping
            parts.append(.init(path: path, name: SlotInfo.displayName(info.name),
                               density: info.analysis?.onsetsPerBeat ?? session.suggest.features(path)?.density))
        }
        return Landscape(id: -100_000, parts: parts, bpm: session.bpm, key: session.key.short, fx: 0, stars: 0, favorite: false,
                         first: Date(), seen: 0, source: "morphing")
    }

    public func toggleStar(_ id: Int) {
        guard let i = scapes.firstIndex(where: { $0.id == id }) else { return }
        scapes[i].favorite.toggle()
        trace("scapes", "starred by hand", ["id": id, "on": scapes[i].favorite])
        changed()
    }

    public func forget(_ id: Int) {
        guard let i = scapes.firstIndex(where: { $0.id == id }) else { return }
        scapes.remove(at: i)
        moves.removeAll { $0.from == id || $0.to == id }
        if current == id { current = nil }
        if committed == id { committed = nil }
        changed()
    }

    /// For tests and screenshots: these landscapes and transitions instead of the existing ones.
    public func replaceForTesting(scapes list: [Landscape], moves m: [LandscapeMove]) {
        scapes = list
        moves = m
        nextID = (list.map(\.id).max() ?? 0) + 1
        current = nil
        committed = nil
        invalidate()
        travel.scapesChanged()
    }

    /// For tests and screenshots: saves what's playing right away.
    public func captureNow(source: String = "mano") {
        let sig = signatureNow()
        guard sig.contains(where: { $0 != nil }) else { return }
        lastSig = sig
        save(sig, source: source)
    }

    private func changed() {
        invalidate()
        scheduleSave()
        travel.scapesChanged()
    }

    /// End of a journey: the destination becomes the current one, without noting a lived transition.
    func arrived(at reached: Int?) {
        // Generated ones not yet saved have a negative id.
        let id = reached.flatMap { $0 >= 0 ? $0 : nil }
        current = id
        committed = id
        forceFrom = nil
        lastSig = signatureNow()
        savedThisSig = true
        updateSounding()
    }

    /// The score for going from one landscape to another with all that's known (lived, measured splices),
    /// with the sample data copied: it can be used off the main thread.
    /// `also`: landscapes not yet saved (the generated ones).
    public func scorer(also: [Landscape] = []) -> @Sendable (Landscape, Landscape) -> Int {
        var feats: [String: SampleFeatures] = [:]
        for s in scapes + also {
            for p in s.parts.compactMap({ $0 }) where feats[p.path] == nil { feats[p.path] = features(p.path) }
        }
        var lived: [String: Int] = [:]
        for m in moves { lived["\(m.from)>\(m.to)"] = m.count }
        let splices = splices
        let f = feats, livedCount = lived
        return { a, b in
            let key = "\(a.id)>\(b.id)"
            return LandscapeScore.score(a, b, lived: a.id >= 0 && b.id >= 0 ? livedCount[key] ?? 0 : 0,
                                        splice: a.id >= 0 && b.id >= 0 ? splices[key] : nil, features: { f[$0] }).score
        }
    }

    private func invalidate() { links = nil }

    // MARK: - What travels to the iPad

    public var remote: RemoteLandscapes {
        let list = scapes.map { s in
            RemoteLandscapes.Scape(id: s.id, number: s.id, scenes: scenes(s), stars: s.stars, favorite: s.favorite ? true : nil,
                                   bpm: s.bpm, key: s.key, fx: s.fx == 0 ? nil : s.fx,
                                   energy: Int((LandscapeScore.level(s) * 10).rounded()), title: s.title.map(EnglishNames.track))
        }
        return RemoteLandscapes(scapes: list, links: currentLinks(), current: current, sounding: sounding, travel: travel.remote,
                                canMorph: true)
    }

    func features(_ path: String) -> SampleFeatures? { session.suggest.features(path) }

    /// The transitions with their score: the lived ones and, per landscape, the two best possible with
    /// another nearby (changing 4 tracks or fewer). Recomputed only if something changes.
    public func currentLinks() -> [RemoteLandscapes.Link] {
        let known = scapes.reduce(0) { n, s in n + s.parts.compactMap { $0 }.filter { features($0.path) != nil }.count }
        if let links, known == linksFeatures { return links }
        linksFeatures = known
        let byID = Dictionary(uniqueKeysWithValues: scapes.map { ($0.id, $0) })
        var out: [RemoteLandscapes.Link] = []
        var paired = Set<String>()
        func link(_ a: Landscape, _ b: Landscape, lived: Int) -> RemoteLandscapes.Link {
            let r = LandscapeScore.score(a, b, lived: lived, splice: splices["\(a.id)>\(b.id)"], features: features)
            return .init(a: a.id, b: b.id, score: r.score, lived: lived, parts: r.parts, facts: r.facts)
        }
        for m in moves {
            guard let a = byID[m.from], let b = byID[m.to] else { continue }
            out.append(link(a, b, lived: m.count))
            paired.insert("\(min(m.from, m.to))-\(max(m.from, m.to))")
        }
        var possible: [String: RemoteLandscapes.Link] = [:]
        for (i, a) in scapes.enumerated() {
            var best: [RemoteLandscapes.Link] = []
            for (j, b) in scapes.enumerated() where j != i {
                let pair = "\(min(a.id, b.id))-\(max(a.id, b.id))"
                guard !paired.contains(pair), LandscapeScore.changed(a, b) <= 4 else { continue }
                // In the order they came out.
                best.append(i < j ? link(a, b, lived: 0) : link(b, a, lived: 0))
            }
            for l in best.sorted(by: { $0.score > $1.score }).prefix(Self.possiblePerScape) {
                possible["\(min(l.a, l.b))-\(max(l.a, l.b))"] = l
            }
        }
        out += possible.values.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
        links = out
        // In tests it's measured inline: the list already comes with the splice.
        if measureSplices(out) { return currentLinks() }
        return out
    }

    /// Each transition's audio splice, in the background (or inline in tests: then
    /// it returns true if it measured something).
    @discardableResult
    private func measureSplices(_ list: [RemoteLandscapes.Link]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: scapes.map { ($0.id, $0) })
        var jobs: [(String, [LandscapeScore.Voice], [LandscapeScore.Voice])] = []
        for l in list {
            let key = "\(l.a)>\(l.b)"
            guard splices[key] == nil, !measuring.contains(key), let a = byID[l.a], let b = byID[l.b] else { continue }
            let va = voices(a), vb = voices(b)
            guard va.count == a.trackCount, vb.count == b.trackCount, !va.isEmpty, !vb.isEmpty else { continue }
            measuring.insert(key)
            jobs.append((key, va, vb))
        }
        guard !jobs.isEmpty else { return false }
        let bpm = session.bpm, sr = session.mixer.sampleRate
        let work = { jobs.map { ($0.0, LandscapeScore.measureSplice(a: $0.1, b: $0.2, bpm: bpm, sampleRate: sr)) } }
        let store: ([(String, LandscapeScore.Splice?)]) -> Void = { [weak self] results in
            guard let self else { return }
            // What's measured stays in `measuring`: with no audio to measure (muted), it isn't retried.
            for (k, s) in results { if let s { splices[k] = s } }
            links = nil
            objectWillChange.send()
        }
        if session.synchronous {
            store(work())
            return true
        }
        Self.queue.async {
            let r = work()
            DispatchQueue.main.async { store(r) }
        }
        return false
    }

    private func voices(_ s: Landscape) -> [LandscapeScore.Voice] {
        let sc = scenes(s)
        return (0..<SessionController.tracks).compactMap { t in
            guard sc[t] >= 0, let clip = session.clipBuffer(SlotID(track: t, scene: sc[t])) else { return nil }
            let m = session.mix[t]
            return .init(clip: clip, gain: m.mute ? 0 : dbToGain(m.volumeDb))
        }
    }

    // MARK: - Disk

    struct Book: Codable {
        var version = 1
        var session: String
        var nextID: Int
        var scapes: [Landscape]
        var moves: [LandscapeMove]
        var prepared: Bool?
    }

    static func url(_ name: String) -> URL {
        directory.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".json")
    }

    static func read(_ url: URL) -> Book? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: url)).flatMap { try? dec.decode(Book.self, from: $0) }
    }

    private func scheduleSave() {
        guard persist, name != nil else { return }
        saveItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flush() }
        saveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    /// Writes what's pending now (off the main thread).
    public func flush() {
        saveItem?.cancel()
        saveItem = nil
        guard persist, let name else { return }
        let book = Book(session: name, nextID: nextID, scapes: scapes, moves: moves, prepared: prepared ? true : nil)
        let url = Self.url(name)
        Self.queue.async {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            guard let data = try? enc.encode(book) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// For tests: waits for the writes to finish.
    public static func waitWrites() { queue.sync {} }
}
