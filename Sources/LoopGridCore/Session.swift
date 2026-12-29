import Combine
import Foundation
import LoopGridRemote

public struct SlotID: Hashable, Codable, Sendable {
    public var track: Int
    public var scene: Int
    public init(track: Int, scene: Int) {
        self.track = track
        self.scene = scene
    }
}

public enum SlotStatus: String, Codable, Sendable {
    case empty, loading, ready, failed
}

/// Another version of the same loop for the same cell: the real one and its clones (`Variants.swift`).
public struct ClipVariant: Codable, Equatable, Sendable {
    public var label: String
    public var path: String
    /// Intensity of the real loop: the column is sorted by it, whichever version is playing.
    public var intensity: Double?
    public init(label: String, path: String, intensity: Double? = nil) {
        self.label = label
        self.path = path
        self.intensity = intensity
    }
}

public struct SlotInfo: Codable, Sendable {
    public var path: String?
    /// Versions of this loop (the first, the real one); empty if there is only the one playing.
    public var variants: [ClipVariant] = []
    public var name = ""
    public var status = SlotStatus.empty
    public var error: String?
    public var analysis: SampleAnalysis?
    public var plan: WarpPlan?
    public var kindOverride: SampleKind?
    public var autoPitch = true
    /// Session scale degrees the clip is moved up (or down), on top of the automatic adjustment.
    public var degree = 0
    /// The original plays with varispeed while it is stretched in the background (first load).
    public var provisional = false
    /// Waveform for the cell: peaks of 48 segments, 0...255.
    public var wave: [UInt8]?
    /// Bumped on each load: late results from an old load are discarded.
    public var generation = 0

    public init() {}
}

public struct TrackMix: Codable, Sendable, Equatable {
    /// As saved. To show it, `title`; to guess what plays in it, this one.
    public var name: String
    public var title: String { EnglishNames.track(name) }
    public var volumeDb: Double = 0
    public var mute = false
    public var solo = false
}

public func dbToGain(_ db: Double) -> Float {
    db <= -60 ? 0 : Float(pow(10, db / 20))
}

/// Level of a meter, in whole dB (-60...0). One object per meter: when one
/// changes, only that meter is redrawn.
public final class MeterLevel: ObservableObject {
    @Published public private(set) var db = -60

    func set(_ peak: Float) {
        let v = peak > 0 ? max(-60, min(0, Int((20 * log10(Double(peak))).rounded()))) : -60
        if v != db { db = v }
    }
}

/// Volumes and effect knobs while they move. A fader sends a hundred values a second: if each one
/// were announced as a session change, the whole grid would redraw a hundred times and the knob would stutter.
/// Here they notify, at most 30 times a second, only whoever draws that knob; the session does on release.
public final class FineChanges: ObservableObject {
    static let interval = 1.0 / 30, rest = 0.2
    private var last = 0.0, waiting = false, restAt = 0.0, resting = false

    func moved(_ settled: @escaping () -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - last >= Self.interval {
            last = now
            objectWillChange.send()
        } else if !waiting {
            waiting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.interval) { [weak self] in
                guard let self else { return }
                waiting = false
                last = ProcessInfo.processInfo.systemUptime
                objectWillChange.send()
            }
        }
        restAt = now + Self.rest
        if !resting { resting = true; check(settled) }
    }

    private func check(_ settled: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, restAt - ProcessInfo.processInfo.systemUptime)) { [weak self] in
            guard let self else { return }
            if ProcessInfo.processInfo.systemUptime < restAt { return check(settled) }
            resting = false
            settled()
        }
    }
}

/// What changes many times a second is kept apart from the session, and only published
/// if it really changes: with the transport stopped nothing is redrawn.
public final class LiveState: ObservableObject {
    /// Position in sixteenths from the start.
    @Published public private(set) var sixteenth = 0
    /// Audio thread load in the worst block, in %.
    @Published public private(set) var loadPct = 0
    public let meters = (0..<Mixer.trackCount).map { _ in MeterLevel() }
    public let master = MeterLevel()
    public private(set) var beat: Double = 0

    private var tick = 0

    func update(beat: Double, peaks: [Float], master peak: Float) {
        self.beat = beat
        let s = Int((max(0, beat) * 4).rounded(.down))
        if s != sixteenth { sixteenth = s }
        // Meters at 15 Hz are enough for the eye and cost half the redraws.
        tick += 1
        guard tick % 2 == 0 else { return }
        for (m, p) in zip(meters, peaks) { m.set(p) }
        master.set(peak)
    }

    func update(load: Double) {
        let v = Int((load * 100).rounded())
        if v != loadPct { loadPct = v }
    }
}

/// The session: 8×8 grid, mix and transport. Lives on the main thread.
///
/// Loads and analyzes in the background, warps each clip to the project tempo and
/// key, sends commands to the mixer and turns its events into state (and into
/// traces). The interface only calls these methods; the test scenarios
/// too, so the same path the app uses is tested.
public final class SessionController: ObservableObject {
    public static let tracks = Mixer.trackCount
    public static let scenes = 8

    @Published public private(set) var bpm: Double = 120
    @Published public private(set) var key = MusicalKey(tonic: 9, mode: .minor)
    /// Scale along which clips move by degrees.
    @Published public private(set) var scale = ScaleKind.natural
    @Published public private(set) var quantum: Double = 4
    public private(set) var masterDb: Double = -3 { willSet { announce() } }
    @Published public private(set) var slots: [[SlotInfo]]
    public private(set) var mix: [TrackMix] { willSet { announce() } }
    /// Three effects per track (see `EffectKind`).
    public private(set) var effects: [[EffectSetting]] = Array(repeating: EffectSetting.defaults, count: SessionController.tracks) {
        willSet { announce() }
    }
    /// The pair chosen for each track's 2D surface (nil: none, it uses its first two effects).
    @Published public private(set) var fxPads = [FXPad?](repeating: nil, count: SessionController.tracks)
    /// Notifies while a volume or an effect is moving (see `FineChanges`).
    public let fine = FineChanges()
    private var isFine = false

    private func announce() {
        guard !isFine else { return }
        objectWillChange.send()
        fine.objectWillChange.send()
    }

    /// A knob in motion: the value changes now, and the session-wide notice goes out on release.
    private func finely(_ change: () -> Void) {
        isFine = true
        change()
        isFine = false
        fine.moved { [weak self] in
            self?.objectWillChange.send()
            self?.onChange?()
        }
    }
    @Published public private(set) var playingSlot = [Int?](repeating: nil, count: SessionController.tracks)
    @Published public private(set) var queuedSlot = [Int?](repeating: nil, count: SessionController.tracks)
    @Published public private(set) var transportPlaying = false
    /// On which beat what plays on each track came in (TOGETHER takes the other device to the same loop point).
    public private(set) var startBeats = [Double?](repeating: nil, count: SessionController.tracks)
    /// When what is waiting on each track was requested and on which beat it comes in.
    public private(set) var queuedBeats = [(from: Double, at: Double)?](repeating: nil, count: SessionController.tracks)
    /// Scene in stutter per track (the finger is still on the pad).
    @Published public private(set) var stutterSlot = [Int?](repeating: nil, count: SessionController.tracks)
    /// Length of the stutter slice, in beats.
    @Published public private(set) var stutterDivision: Double = 0.25
    @Published public private(set) var performMode = PerformMode.stutter
    /// Sort columns by density every time something finishes loading (saved with the session).
    @Published public private(set) var autoSort = false
    private var sortWhenIdle = false
    /// Columns going out through the headphones, and the clip auditioned on its own there.
    @Published public private(set) var phonesTracks = [Bool](repeating: false, count: SessionController.tracks)
    @Published public private(set) var phonesSlot: SlotID?
    /// Chosen filters (`GridFilter.swift`). Not saved: they are for playing, not part of the song.
    @Published public var filterWanted = GridFilter() {
        didSet {
            guard filterWanted != oldValue else { return }
            trace("ui", "filter", ["bars": filterWanted.bars ?? 0, "level": filterWanted.level.map { "\($0)" } ?? "", "part": filterWanted.part ?? ""])
        }
    }

    public let live = LiveState()
    public let mixer: Mixer
    /// PADS page (finger drumming): kits, recorded pattern, lessons.
    public private(set) lazy var drums = DrumController(session: self)
    /// SCRATCH surface: the chosen clip and the finger on the record.
    public private(set) lazy var scratch = ScratchController(session: self)
    /// AUTO: LoopGrid plays the session by itself (live auto impro).
    public private(set) lazy var auto = AutoConductor(session: self)
    /// “What next?”: two or three ways to carry on with what is playing (`Suggester`).
    public private(set) lazy var suggest = Suggester(session: self)
#if os(macOS)
    public private(set) lazy var cloner = Cloner(session: self)
#endif
    /// LANDSCAPES: snapshots of what has played and the transitions between them (`LandscapeRecorder`).
    public private(set) lazy var scapes = LandscapeRecorder(session: self)
    /// Landscapes invented with the session clips and paths between them.
    public private(set) lazy var generator = LandscapeGenerator(session: self)
    /// ARRANGE: the song put together landscape by landscape (`Arranger`).
    public private(set) lazy var arranger = Arranger(session: self)
    /// SAMPLE: the microphone, into a cell (`MicSampler`).
    public private(set) lazy var mic = MicSampler(session: self)
    /// Clip sequences per column (1-1-3-4).
    public private(set) lazy var sequences = ColumnSequencer(session: self)
    /// Crossfade between two clips of the same column.
    public private(set) lazy var clipMorph = ClipMorpher(session: self)
    /// Near duplicate clips in a column and “swap for a different one” (`NearDuplicateWatcher`).
    public private(set) lazy var dupes = NearDuplicateWatcher(session: self)
    /// In tests: loads and warps inline, so that virtual time is deterministic.
    public let synchronous: Bool
    /// Called with each mixer event (the scenarios use it for the checks).
    public var onEvent: ((MixerEvent) -> Void)?
    /// Called after each change worth saving.
    public var onChange: (() -> Void)?

    private var sources: [SlotID: StereoBuffer] = [:]
    private var sourceFrames: [SlotID: Int] = [:]
    /// Disk cache of analyses and clips. The app uses it; tests do not, to always measure the current code.
    public var useCache = false
    private var clips: [SlotID: ClipBuffer] = [:]
    /// Loads and re-warps at low priority. While playing, two at a time: with all cores at
    /// once, 56 loops put the machine at 100 % for a few seconds. When stopped, with half the
    /// cores, so the first load finishes sooner.
    private let work: OperationQueue = {
        let q = OperationQueue()
        q.name = "loopgrid.work"
        q.maxConcurrentOperationCount = SessionController.workers(playing: false)
        q.qualityOfService = .utility
        return q
    }()

    static func workers(playing: Bool) -> Int {
        playing ? 2 : max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    }
    private var rewarpItem: DispatchWorkItem?
    /// Reorders sent to the mixer and not yet confirmed, per track. Events
    /// that arrive before the confirmation carry the old cell numbers.
    private var remapsInFlight = [[SlotMap]](repeating: [], count: SessionController.tracks)
    private var lastMeterTrace = 0.0
    private var pendingJobs = 0

    public init(mixer: Mixer, synchronous: Bool = false) {
        self.mixer = mixer
        self.synchronous = synchronous
        slots = (0..<Self.tracks).map { _ in (0..<Self.scenes).map { _ in SlotInfo() } }
        mix = (0..<Self.tracks).map { TrackMix(name: "\($0 + 1)") }
        for t in 0..<Self.tracks { mixer.send(.setVolume(track: t, gain: dbToGain(0))) }
        mixer.send(.setMaster(gain: dbToGain(masterDb)))
        for t in 0..<Self.tracks {
            for (slot, fx) in effects[t].enumerated() {
                mixer.send(.setEffect(track: t, slot: slot, kind: fx.kind))
                mixer.send(.setEffectAmount(track: t, slot: slot, amount: Float(fx.effectiveAmount)))
            }
        }
        mixer.send(.setTempo(bpm))
    }

    public var isBusy: Bool { pendingJobs > 0 }

    public func slot(_ id: SlotID) -> SlotInfo { slots[id.track][id.scene] }
    func setClipVariants(_ v: [ClipVariant], for id: SlotID) { slots[id.track][id.scene].variants = v }
    public func sourceBuffer(_ id: SlotID) -> StereoBuffer? { sources[id] }
    public func clipBuffer(_ id: SlotID) -> ClipBuffer? { clips[id] }

    // MARK: - Loading and warp

    /// `variants`: the real one and its clones, if `url` is one of them. `keeping`: the cell stays as
    /// it is (playing, if it is) until the new one is ready, then crossfades at the same point.
    public func load(_ url: URL, into id: SlotID, kindOverride: SampleKind? = nil, autoPitch: Bool = true, degree: Int = 0,
                     variants: [ClipVariant] = [], keeping: Bool = false) {
        var info = SlotInfo()
        info.path = url.path
        // «x.wav.flac» (FLAC copy from the hub on the iPad) is named «x», like the original.
        let bare = url.deletingPathExtension()
        info.name = (url.pathExtension.lowercased() == "flac" && !bare.pathExtension.isEmpty ? bare.deletingPathExtension() : bare).lastPathComponent
        info.status = .loading
        info.kindOverride = kindOverride
        info.autoPitch = autoPitch
        info.degree = degree
        info.variants = variants
        if keeping {
            let old = slots[id.track][id.scene]
            (info.status, info.analysis, info.plan, info.wave) = (old.status, old.analysis, old.plan, old.wave)
            // The previous original no longer counts: a tempo change midway cannot stretch it again.
            sources[id] = nil
            sourceFrames[id] = nil
        }
        info.generation = slots[id.track][id.scene].generation + 1
        slots[id.track][id.scene] = info
        let generation = info.generation
        let bpm = self.bpm, key = self.key, sr = mixer.sampleRate
        let shift = scale.semitones(degree: degree, key: key)
        trace("load", "loading", ["slot": "\(id.track),\(id.scene)", "path": url.path])

        let useCache = self.useCache
        run { [self] in
            do {
                let fileKey = useCache ? ClipCache.fileKey(url, sampleRate: sr) : nil
                var source: StereoBuffer?
                var readMs = 0.0
                let analysis: SampleAnalysis
                let frames: Int
                var cached: [String] = []
                if let k = fileKey, let hit = ClipCache.analysis(k, kind: kindOverride) {
                    (analysis, frames) = hit
                    cached.append("analysis")
                } else {
                    let (buffer, ms) = try measureMs { try AudioIO.load(url: url, targetRate: sr) }
                    source = buffer
                    readMs = ms
                    analysis = Analyzer.analyze(buffer, name: url.lastPathComponent, forcedKind: kindOverride)
                    frames = buffer.frames
                    if let k = fileKey { ClipCache.storeAnalysis(k, kind: kindOverride, analysis: analysis, frames: frames) }
                }
                let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: frames, sampleRate: sr,
                                            targetBpm: bpm, targetKey: key, autoPitch: autoPitch, shift: shift)
                let label = info.name
                if let k = fileKey, let warped = ClipCache.clip(k, plan: plan, sampleRate: sr) {
                    cached.append("clip")
                    trace("load", "ready", ["slot": "\(id.track),\(id.scene)", "name": label, "readMs": readMs,
                                            "frames": frames, "plan": plan, "cache": cached])
                    return finish(id, generation, source: source, frames: frames, analysis: analysis, plan: plan,
                                  clip: Self.clipBuffer(warped, plan: plan, label: label))
                }
                if source == nil { source = try AudioIO.load(url: url, targetRate: sr) }
                let original = source!

                // Without cache, stretching a loop costs ~1 s. Meanwhile, the original plays with the
                // mixer's varispeed (in tempo, not transposed) and is stretched in the background.
                if !synchronous, plan.kind == .loop, !plan.isIdentity, let srcBpm = plan.sourceBpm {
                    let quick = ClipBuffer(original.slice(0..<plan.sourceFrames), isLoop: true, beats: plan.beats,
                                           renderedBpm: srcBpm, label: label)
                    trace("load", "provisional", ["slot": "\(id.track),\(id.scene)", "name": label, "readMs": readMs,
                                                  "sourceBpm": srcBpm, "targetBpm": plan.targetBpm])
                    let installQuick = finish(id, generation, source: original, frames: frames, analysis: analysis,
                                              plan: plan, clip: quick, provisional: true)
                    return { [self] in
                        installQuick()
                        guard slots[id.track][id.scene].generation == generation else { return }
                        run(urgent: isAudible(id)) { [self] in
                            do {
                                let (clip, warpMs) = try measureMs { try warpedClip(original, plan: plan, fileKey: fileKey, label: label) }
                                trace("load", "ready", ["slot": "\(id.track),\(id.scene)", "name": label, "warpMs": warpMs,
                                                        "frames": frames, "plan": plan, "cache": cached])
                                return finish(id, generation, source: original, frames: frames, analysis: analysis,
                                              plan: plan, clip: clip)
                            } catch {
                                trace("error", "warp failed; keeping the provisional one", ["slot": "\(id.track),\(id.scene)", "error": "\(error)"])
                                return {}
                            }
                        }
                    }
                }

                let (clip, warpMs) = try measureMs { try warpedClip(original, plan: plan, fileKey: fileKey, label: label) }
                trace("load", "ready", [
                    "slot": "\(id.track),\(id.scene)", "name": label, "readMs": readMs, "warpMs": warpMs,
                    "frames": frames, "plan": plan, "cache": cached,
                ])
                return finish(id, generation, source: original, frames: frames, analysis: analysis, plan: plan, clip: clip)
            } catch {
                trace("error", "load failed", ["slot": "\(id.track),\(id.scene)", "path": url.path, "error": "\(error)"])
                return { [self] in
                    guard slots[id.track][id.scene].generation == generation else { return }
                    slots[id.track][id.scene].status = .failed
                    slots[id.track][id.scene].error = "\(error)"
                }
            }
        }
    }

    /// Peaks per segment, square-rooted so quiet parts show, relative to the clip peak.
    static func waveform(_ clip: ClipBuffer, points: Int = 48) -> [UInt8] {
        let n = clip.frames
        var peaks = [Float](repeating: 0, count: points)
        for p in 0..<points {
            let a = p * n / points, b = max(a + 1, (p + 1) * n / points)
            var m: Float = 0
            var i = a
            while i < min(b, n) {
                m = max(m, abs(clip.left[i]), abs(clip.right[i]))
                i += 4 // one in four is enough
            }
            peaks[p] = m
        }
        let top = max(peaks.max() ?? 0, 1e-6)
        return peaks.map { UInt8(min(255, (sqrt($0 / top) * 255).rounded())) }
    }

    private func warpedClip(_ source: StereoBuffer, plan: WarpPlan, fileKey: String?, label: String) throws -> ClipBuffer {
        let warped = try Warper.render(source: source, plan: plan)
        if let k = fileKey { ClipCache.storeClip(k, plan: plan, buffer: warped) }
        return Self.clipBuffer(warped, plan: plan, label: label)
    }

    /// What is applied on the main thread when a load ends (or its provisional version).
    private func finish(_ id: SlotID, _ generation: Int, source: StereoBuffer?, frames: Int, analysis: SampleAnalysis,
                        plan: WarpPlan, clip: ClipBuffer, provisional: Bool = false) -> () -> Void {
        let wave = Self.waveform(clip)
        return { [self] in
            guard slots[id.track][id.scene].generation == generation else { return }
            sources[id] = source
            sourceFrames[id] = frames
            clips[id] = clip
            slots[id.track][id.scene].analysis = analysis
            slots[id.track][id.scene].plan = plan
            slots[id.track][id.scene].status = .ready
            slots[id.track][id.scene].provisional = provisional
            slots[id.track][id.scene].wave = wave
            if let i = slots[id.track][id.scene].variantIndex, i == 0 { slots[id.track][id.scene].variants[0].intensity = analysis.intensity }
            mixer.send(.replaceClip(track: id.track, slot: id.scene, clip: clip))
            // If tempo or key changed while loading, it is redone.
            if !provisional, plan.targetBpm != self.bpm || plan.targetKey != self.key || (plan.shift ?? 0) != degreeShift(id) { scheduleRewarp() }
            onChange?()
        }
    }

    static func clipBuffer(_ warped: StereoBuffer, plan: WarpPlan, label: String) -> ClipBuffer {
        ClipBuffer(warped, isLoop: plan.kind == .loop, beats: plan.beats, renderedBpm: plan.targetBpm, label: label)
    }


    /// Background job that returns what has to be applied on the main thread.
    private func run(urgent: Bool = false, _ job: @escaping () -> (() -> Void)) {
        pendingJobs += 1
        if synchronous {
            job()()
            pendingJobs -= 1
            if pendingJobs == 0 { becameIdle() }
            return
        }
        let op = BlockOperation {
            let apply = job()
            DispatchQueue.main.async {
                apply()
                self.pendingJobs -= 1
                if self.pendingJobs == 0 { self.becameIdle() }
            }
        }
        // What is playing or queued to play goes first.
        op.queuePriority = urgent ? .veryHigh : .normal
        if urgent { op.qualityOfService = .userInitiated }
        work.addOperation(op)
    }

    private func isAudible(_ id: SlotID) -> Bool {
        playingSlot[id.track] == id.scene || queuedSlot[id.track] == id.scene || phonesSlot == id
    }

    public func clear(_ id: SlotID) {
        let gen = slots[id.track][id.scene].generation + 1
        slots[id.track][id.scene] = SlotInfo()
        slots[id.track][id.scene].generation = gen
        sources[id] = nil
        sourceFrames[id] = nil
        clips[id] = nil
        if phonesSlot == id { listen(nil) }
        if playingSlot[id.track] == id.scene { stopTrack(id.track) }
        trace("load", "cell emptied", ["slot": "\(id.track),\(id.scene)"])
        if !isBusy { dupes.refresh() }
        onChange?()
    }

    public func setKindOverride(_ kind: SampleKind?, for id: SlotID) {
        guard let path = slots[id.track][id.scene].path else { return }
        load(URL(fileURLWithPath: path), into: id, kindOverride: kind, autoPitch: slots[id.track][id.scene].autoPitch,
             degree: slots[id.track][id.scene].degree, variants: slots[id.track][id.scene].variants)
    }

    public func setAutoPitch(_ on: Bool, for id: SlotID) {
        slots[id.track][id.scene].autoPitch = on
        rewarp(only: [id])
        onChange?()
    }

    /// Moves the clip up or down by session scale degrees (0: as the automatic adjustment leaves it).
    public func setDegree(_ degree: Int, for id: SlotID) {
        let r = scale.range(for: key), d = min(r.upperBound, max(r.lowerBound, degree))
        guard slots[id.track][id.scene].path != nil, d != slots[id.track][id.scene].degree else { return }
        slots[id.track][id.scene].degree = d
        trace("ui", "clip degree", ["slot": "\(id.track),\(id.scene)", "degree": d, "scale": scale.rawValue, "semitones": degreeShift(id)])
        rewarp(only: [id])
        onChange?()
    }

    public func setScale(_ s: ScaleKind) {
        guard s != scale else { return }
        scale = s
        // A scale with fewer notes (pentatonic) has fewer degrees: the extra ones are clipped.
        let r = s.range(for: key)
        for t in 0..<Self.tracks {
            for c in 0..<Self.scenes where slots[t][c].degree != 0 { slots[t][c].degree = min(r.upperBound, max(r.lowerBound, slots[t][c].degree)) }
        }
        trace("ui", "scale", ["scale": s.rawValue])
        scheduleRewarp()
        onChange?()
    }

    /// Warps again to the current tempo and key. Debounced: a tempo slider
    /// sends dozens of changes per second.
    private func scheduleRewarp() {
        rewarpItem?.cancel()
        if synchronous {
            rewarp(only: nil)
            return
        }
        let item = DispatchWorkItem { [weak self] in self?.rewarp(only: nil) }
        rewarpItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    private func rewarp(only ids: [SlotID]?) {
        let bpm = self.bpm, key = self.key, sr = mixer.sampleRate
        let targets = ids ?? Array(sourceFrames.keys)
        let useCache = self.useCache
        for id in targets {
            let info = slots[id.track][id.scene]
            guard info.status == .ready, let analysis = info.analysis, let frames = sourceFrames[id],
                  let path = info.path else { continue }
            let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: frames, sampleRate: sr,
                                        targetBpm: bpm, targetKey: key, autoPitch: info.autoPitch, shift: degreeShift(id))
            if plan == info.plan { continue }
            let generation = info.generation
            var source = sources[id]
            let url = URL(fileURLWithPath: path)
            run(urgent: isAudible(id)) {
                do {
                    let fileKey = useCache ? ClipCache.fileKey(url, sampleRate: sr) : nil
                    var fromCache = false
                    let (clip, ms) = try measureMs { () throws -> ClipBuffer in
                        if let k = fileKey, let warped = ClipCache.clip(k, plan: plan, sampleRate: sr) {
                            fromCache = true
                            return Self.clipBuffer(warped, plan: plan, label: info.name)
                        }
                        // With the cache, the original is not read at startup: it is read here if needed.
                        if source == nil { source = try AudioIO.load(url: url, targetRate: sr) }
                        let warped = try Warper.render(source: source!, plan: plan)
                        if let k = fileKey { ClipCache.storeClip(k, plan: plan, buffer: warped) }
                        return Self.clipBuffer(warped, plan: plan, label: info.name)
                    }
                    trace("warp", "re-warp", ["slot": "\(id.track),\(id.scene)", "ms": ms, "plan": plan, "cache": fromCache])
                    let loadedSource = source
                    return { [self] in
                        guard slots[id.track][id.scene].generation == generation else { return }
                        // If another change arrived in the meantime, this render is no longer valid.
                        guard plan.targetBpm == self.bpm, plan.targetKey == self.key,
                              slots[id.track][id.scene].autoPitch == info.autoPitch, (plan.shift ?? 0) == degreeShift(id) else { return }
                        if sources[id] == nil { sources[id] = loadedSource }
                        clips[id] = clip
                        slots[id.track][id.scene].plan = plan
                        mixer.send(.replaceClip(track: id.track, slot: id.scene, clip: clip))
                    }
                } catch {
                    trace("error", "re-warp failed", ["slot": "\(id.track),\(id.scene)", "error": "\(error)"])
                    return {}
                }
            }
        }
    }

    // MARK: - Transport and launching

    public func launch(_ id: SlotID) {
        guard let clip = clips[id], slots[id.track][id.scene].status == .ready else {
            trace("ui", "launch cell with no clip", ["slot": "\(id.track),\(id.scene)"])
            return
        }
        trace("ui", "launch clip", ["slot": "\(id.track),\(id.scene)", "name": clip.label])
        mixer.send(.launch(track: id.track, slot: id.scene, clip: clip))
    }

    public func launchScene(_ scene: Int) {
        let pass = filterPass()
        let entries = (0..<Self.tracks).map { t -> SceneBatch.Entry in
            let s = Self.nearest(scene, track: t, in: pass)
            let ready = s.map { slots[t][$0].status == .ready } ?? false
            return SceneBatch.Entry(track: t, slot: s ?? scene, clip: ready ? s.flatMap { clips[SlotID(track: t, scene: $0)] } : nil)
        }
        trace("ui", "launch scene", ["scene": scene, "clips": entries.filter { $0.clip != nil }.count])
        mixer.send(.launchScene(SceneBatch(scene: scene, entries: entries)))
    }

    public func stopTrack(_ t: Int) {
        trace("ui", "stop track", ["track": t])
        mixer.send(.stopTrack(track: t))
    }

    public func stopAll() {
        trace("ui", "stop everything")
        lastStopAll = Date()
        mixer.send(.stopAll)
    }

    /// When everything was stopped: until the audio confirms it, `playingSlot` still says the old state.
    private var lastStopAll = Date.distantPast

    /// That clip is already playing and will go on: launching it again would not be needed.
    func keepsPlaying(_ t: Int, _ scene: Int) -> Bool {
        playingSlot[t] == scene && queuedSlot[t] == nil && Date().timeIntervalSince(lastStopAll) > 0.5
    }

    public func play() {
        trace("ui", "play")
        mixer.send(.play)
    }

    public func setBpm(_ value: Double) {
        let v = (min(220, max(40, value)) * 100).rounded() / 100
        guard v != bpm else { return }
        bpm = v
        trace("ui", "tempo", ["bpm": v])
        mixer.send(.setTempo(v))
        scheduleRewarp()
        onChange?()
    }

    public func setKey(_ k: MusicalKey) {
        guard k != key else { return }
        key = k
        trace("ui", "key", ["key": k.short])
        scheduleRewarp()
        onChange?()
    }

    /// TOGETHER: what plays on the track now counts from that beat.
    public func alignStart(_ t: Int, to beat: Double) {
        startBeats[t] = beat
        mixer.send(.setStart(track: t, beat: beat))
    }

    public func setQuantum(_ beats: Double) {
        quantum = beats
        mixer.send(.setQuantum(beats))
        onChange?()
    }

    public func setVolume(_ t: Int, db: Double) {
        mixer.send(.setVolume(track: t, gain: dbToGain(db)))
        finely { mix[t].volumeDb = db }
    }

    public func setMute(_ t: Int, _ on: Bool) {
        mix[t].mute = on
        trace("ui", "mute", ["track": t, "on": on])
        mixer.send(.setMute(track: t, on: on))
        onChange?()
    }

    // MARK: Headphones (`PhonesRing.swift`)

    /// The column goes out through headphones instead of speakers. Not saved with the session.
    public func setPhones(_ t: Int, _ on: Bool) {
        guard phonesTracks[t] != on else { return }
        phonesTracks[t] = on
        trace("ui", "column to the headphones", ["track": t, "on": on])
        mixer.send(.setPhones(track: t, on: on))
    }

    /// That clip, only in the headphones and in time: what plays in its column stays the same. nil: stop.
    public func listen(_ id: SlotID?) {
        guard let id, let clip = clips[id], slots[id.track][id.scene].status == .ready else {
            if phonesSlot != nil { mixer.send(.phonesClip(track: 0, slot: 0, clip: nil)) }
            phonesSlot = nil
            return
        }
        phonesSlot = id
        trace("ui", "clip in the headphones", ["slot": "\(id.track),\(id.scene)", "name": clip.label])
        mixer.send(.phonesClip(track: id.track, slot: id.scene, clip: clip))
    }

    public func toggleListen(_ id: SlotID) { listen(phonesSlot == id ? nil : id) }

    public func setSolo(_ t: Int, _ on: Bool) {
        mix[t].solo = on
        trace("ui", "solo", ["track": t, "on": on])
        mixer.send(.setSolo(track: t, on: on))
        onChange?()
    }

    public func setMaster(db: Double) {
        mixer.send(.setMaster(gain: dbToGain(db)))
        finely { masterDb = db }
    }

    public func setEffect(_ t: Int, slot: Int, kind: EffectKind) {
        guard (0..<Self.tracks).contains(t), (0..<Mixer.effectSlots).contains(slot), effects[t][slot].kind != kind else { return }
        effects[t][slot].kind = kind
        trace("ui", "effect", ["track": t, "slot": slot, "kind": kind.title])
        mixer.send(.setEffect(track: t, slot: slot, kind: kind))
        onChange?()
    }

    public func setEffectAmount(_ t: Int, slot: Int, amount: Double) {
        guard (0..<Self.tracks).contains(t), (0..<Mixer.effectSlots).contains(slot) else { return }
        let a = min(1, max(0, amount))
        guard a != effects[t][slot].amount else { return }
        finely { effects[t][slot].amount = a }
        mixer.send(.setEffectAmount(track: t, slot: slot, amount: Float(effects[t][slot].effectiveAmount)))
    }

    /// Turn a slot on or off without losing its knob.
    public func setEffectOn(_ t: Int, slot: Int, on: Bool) {
        guard (0..<Self.tracks).contains(t), (0..<Mixer.effectSlots).contains(slot), effects[t][slot].on != on else { return }
        effects[t][slot].on = on
        trace("ui", "effect on", ["track": t, "slot": slot, "on": on])
        mixer.send(.setEffectAmount(track: t, slot: slot, amount: Float(effects[t][slot].effectiveAmount)))
        onChange?()
    }

    /// The two effects of the track's 2D surface (nil: back to its first two).
    public func setFXPad(_ t: Int, _ pad: FXPad?) {
        guard (0..<Self.tracks).contains(t), fxPads[t] != pad, pad?.isValid(tracks: Self.tracks, slots: Mixer.effectSlots) != false else { return }
        fxPads[t] = pad
        onChange?()
    }

    // MARK: - Stutter

    /// With the finger on a pad: the track repeats the current slice of that clip until release.
    public func stutter(_ id: SlotID, on: Bool) {
        guard (0..<Self.tracks).contains(id.track) else { return }
        if on {
            guard let clip = clips[id] else { return }
            stutterSlot[id.track] = id.scene
            mixer.send(.perform(track: id.track, clip: clip))
        } else if stutterSlot[id.track] == id.scene {
            // If another finger took the track later, releasing the first does not stop it.
            stutterSlot[id.track] = nil
            mixer.send(.performOff(track: id.track))
        }
    }

    public func setStutterDivision(_ beats: Double) {
        let d = max(1.0 / 32, min(4, beats))
        guard d != stutterDivision else { return }
        stutterDivision = d
        mixer.send(.setPerformDivision(d))
    }

    /// What a held pad does with STUTTER: repeat, reverse, brake, reorder…
    public func setPerformMode(_ m: PerformMode) {
        guard m != performMode else { return }
        performMode = m
        trace("ui", "performance mode", ["mode": "\(m)"])
        mixer.send(.setPerformMode(m))
    }

    public func setAutoSort(_ on: Bool) {
        guard on != autoSort else { return }
        autoSort = on
        // Turning it off also cancels the sort that was waiting for loading to finish.
        if on { sortByDensity() } else { sortWhenIdle = false }
        onChange?()
    }

    /// When no jobs are left: the order requested while loading, or the automatic one.
    private func becameIdle() {
        dupes.refresh()
        guard sortWhenIdle || autoSort else { return }
        sortWhenIdle = false
        sortByDensity()
    }

    public func renameTrack(_ t: Int, _ name: String) {
        mix[t].name = name
        onChange?()
    }

    // MARK: - Mixer events

    /// Drains the audio event queue. The app calls it ~30 times a second;
    /// the offline scenarios, after each block.
    public func pump() {
        while let raw = mixer.events.pop() {
            let e = renumbered(raw)
            onEvent?(e)
            auto.handle(e)
            sequences.handle(e)
            switch e {
            case .drumHit:
                drums.handle(e)
            case .transportStarted(let frame):
                drums.handle(e)
                transportPlaying = true
                work.maxConcurrentOperationCount = Self.workers(playing: true)
                trace("audio", "transport running", ["frame": frame])
            case .transportStopped(let frame, let beat):
                drums.handle(e)
                transportPlaying = false
                work.maxConcurrentOperationCount = Self.workers(playing: false)
                playingSlot = playingSlot.map { _ in nil }
                queuedSlot = queuedSlot.map { _ in nil }
                trace("audio", "transport stopped", ["frame": frame, "beat": beat])
            case .launchQueued(let t, let slot, let at, let now):
                queuedSlot[t] = slot
                queuedBeats[t] = (now, at)
                trace("audio", "launch queued", ["track": t, "slot": slot, "atBeat": at, "nowBeat": now,
                                                       "waitBeats": at - now])
            case .stopQueued(let t, let at, let now):
                queuedSlot[t] = -1
                queuedBeats[t] = (now, at)
                trace("audio", "stop queued", ["track": t, "atBeat": at, "nowBeat": now])
            case .clipStarted(let t, let slot, let beat, let frame):
                playingSlot[t] = slot
                startBeats[t] = beat
                if queuedSlot[t] == slot { queuedSlot[t] = nil }
                trace("audio", "clip starts", ["track": t, "slot": slot, "beat": beat, "frame": frame])
            case .clipStopped(let t, let slot, let beat, let frame, let reason):
                if playingSlot[t] == slot { playingSlot[t] = nil }
                if reason == .stopped, queuedSlot[t] == -1 { queuedSlot[t] = nil }
                trace("audio", "clip stops", ["track": t, "slot": slot, "beat": beat, "frame": frame,
                                             "reason": "\(reason)"])
            case .clipSwapped(let t, let slot, let beat, let frame):
                trace("audio", "clip re-warped live", ["track": t, "slot": slot, "beat": beat, "frame": frame])
            case .loopWrapped(let t, let slot, let beat, let frame):
                trace("audio", "loop wraps", ["track": t, "slot": slot, "beat": beat, "frame": frame])
            case .tempoChanged(let bpm, let beat, let frame):
                trace("audio", "tempo applied", ["bpm": bpm, "beat": beat, "frame": frame])
            case .slotsRemapped(let t):
                if !remapsInFlight[t].isEmpty { remapsInFlight[t].removeFirst() }
            case .queueCleared(let t):
                queuedSlot[t] = nil
            case .phonesEnded: phonesSlot = nil
            case .morphMoved(let id, _, _, _), .morphEnded(let id, _):
                // Crossfades between clips have a negative id; LANDSCAPES ones, positive.
                if id < 0 { clipMorph.handle(e) } else { scapes.travel.morphEvent(e) }
            case .meters(let beat, _, let peaks, let master):
                live.update(beat: beat, peaks: peaks.array, master: master)
                let now = Date().timeIntervalSince1970
                if now - lastMeterTrace > 1, transportPlaying {
                    lastMeterTrace = now
                    trace("meter", "levels", ["beat": beat, "peaks": peaks.array.map { Double($0) },
                                               "master": Double(master)])
                }
            case .stats(let s):
                live.update(load: s.maxLoad)
                trace("stats", "audio thread", [
                    "renders": s.renders, "maxLoad": s.maxLoad, "avgLoad": s.avgLoad, "eventDrops": s.eventDrops,
                    "retireDrops": s.retireDrops, "clippedSamples": s.clippedSamples, "maxBlock": s.maxBlock,
                ])
                // Load is measured in wall-clock time: if macOS parks the thread, it counts as slow
                // even with no work. It is only a problem if something is playing.
                let sounding = transportPlaying || playingSlot.contains { $0 != nil }
                if s.maxLoad > 0.7 {
                    trace(sounding ? "error" : "warn", sounding ? "audio thread at its limit" : "audio thread late (not playing)",
                          ["maxLoad": s.maxLoad])
                }
                if s.clippedSamples > 0 { trace("warn", "master limiter working", ["samples": s.clippedSamples]) }
            }
        }
        drums.tick(now: live.beat, playing: transportPlaying)
        auto.tick(now: live.beat, playing: transportPlaying)
        scapes.tick(now: live.beat, playing: transportPlaying)
        sequences.tick(now: live.beat, playing: transportPlaying)
        arranger.tick(now: live.beat, playing: transportPlaying)
        mic.tick()
        mixer.drainRetired()
    }

    /// Converts to current cell numbers an event emitted before its track was reordered.
    private func renumbered(_ e: MixerEvent) -> MixerEvent {
        func fix(_ t: Int, _ s: Int) -> Int { remapsInFlight[t].reduce(s) { $1[$0] } }
        switch e {
        case .launchQueued(let t, let s, let at, let now) where !remapsInFlight[t].isEmpty:
            return .launchQueued(track: t, slot: fix(t, s), atBeat: at, nowBeat: now)
        case .clipStarted(let t, let s, let b, let f) where !remapsInFlight[t].isEmpty:
            return .clipStarted(track: t, slot: fix(t, s), beat: b, frame: f)
        case .clipStopped(let t, let s, let b, let f, let r) where !remapsInFlight[t].isEmpty:
            return .clipStopped(track: t, slot: fix(t, s), beat: b, frame: f, reason: r)
        case .clipSwapped(let t, let s, let b, let f) where !remapsInFlight[t].isEmpty:
            return .clipSwapped(track: t, slot: fix(t, s), beat: b, frame: f)
        case .loopWrapped(let t, let s, let b, let f) where !remapsInFlight[t].isEmpty:
            return .loopWrapped(track: t, slot: fix(t, s), beat: b, frame: f)
        default:
            return e
        }
    }

    // MARK: - Sorting

    /// Sorts each column by intensity (`SampleAnalysis.intensity`): softest clip on top,
    /// then those with no measure (one-shot hits, failures) and last the empty cells.
    /// What is playing keeps playing in its new place. Returns how many cells moved,
    /// or nil if there are loads or re-warps halfway (they hold their target cell).
    @discardableResult
    public func sortByDensity(tracks only: [Int]? = nil) -> Int? {
        guard !isBusy else {
            // Sorted as soon as the loads finish.
            sortWhenIdle = true
            trace("ui", "sort by intensity: when loading finishes")
            return nil
        }
        var moved = 0
        for t in only ?? Array(0..<Self.tracks) {
            let column = slots[t]
            func rank(_ s: Int) -> (Int, Double, Int) {
                if column[s].status == .empty { return (2, 0, s) }
                if let d = column[s].variants.first?.intensity ?? column[s].analysis?.intensity { return (0, d, s) }
                return (1, 0, s)
            }
            let order = (0..<Self.scenes).sorted { rank($0) < rank($1) } // order[new] = old
            guard order != Array(0..<Self.scenes) else { continue }
            var map = SlotMap()
            for (new, old) in order.enumerated() { map[old] = new }

            slots[t] = order.map { column[$0] }
            var newSources: [SlotID: StereoBuffer] = [:], newFrames: [SlotID: Int] = [:], newClips: [SlotID: ClipBuffer] = [:]
            for (new, old) in order.enumerated() {
                let from = SlotID(track: t, scene: old), to = SlotID(track: t, scene: new)
                newSources[to] = sources.removeValue(forKey: from)
                newFrames[to] = sourceFrames.removeValue(forKey: from)
                newClips[to] = clips.removeValue(forKey: from)
            }
            sources.merge(newSources) { $1 }
            sourceFrames.merge(newFrames) { $1 }
            clips.merge(newClips) { $1 }
            if let p = playingSlot[t] { playingSlot[t] = map[p] }
            if let q = queuedSlot[t], q >= 0 { queuedSlot[t] = map[q] }
            remapsInFlight[t].append(map)
            sequences.remap(t, map)
            if let p = phonesSlot, p.track == t { phonesSlot = SlotID(track: t, scene: map[p.scene]) }
            clipMorph.remap(t, map)
            mixer.send(.remapSlots(track: t, map: map))

            let n = order.enumerated().filter { $0.offset != $0.element && column[$0.element].status != .empty }.count
            moved += n
            trace("ui", "column sorted by intensity", [
                "track": t, "moved": n,
                "order": slots[t].map { $0.status == .empty ? "-" : "\($0.name) \(String(format: "%.2f", $0.analysis?.intensity ?? 0))" },
            ])
        }
        if moved > 0 { dupes.refresh(); onChange?() }
        return moved
    }

    // MARK: - Save and open

    public struct File: Codable, Equatable {
        public var bpm: Double
        public var key: String
        public var quantum: Double
        public var masterDb: Double
        public var tracks: [TrackMix]
        public var slots: [SlotEntry]
        /// Effects per track; older sessions lack them (they open with the default ones).
        public var effects: [[EffectSetting]]? = nil
        /// Columns always sorted by intensity (the sessions made from songs).
        public var autoSort: Bool? = nil
        /// PADS page: kit and recorded pattern. Without a pattern it is not saved.
        public var drums: DrumFile? = nil
        /// Degree scale (nil: the key's natural one).
        public var scale: ScaleKind? = nil
        /// Favorite sequences of each column (nil: none).
        public var sequences: [[ColumnSequence]]? = nil
        /// The pair of each track's 2D surface (nil: none chosen).
        public var fxPads: [FXPad?]? = nil

        /// Same content, same order: cells by track and scene, and the adjustment type explicit.
        public func normalized() -> File {
            var f = self
            f.slots = slots.map { var e = $0; e.autoPitch = e.autoPitch ?? true
                // Intensity is measured on load: it is not a change made by the player.
                e.variants = e.variants.map { $0.map { ClipVariant(label: $0.label, path: $0.path) } }
                return e }
                .sorted { ($0.track, $0.scene) < ($1.track, $1.scene) }
            if let k = MusicalKey.parse(key) { f.key = k.short }
            if f.effects == nil { f.effects = Array(repeating: EffectSetting.defaults, count: SessionController.tracks) }
            if f.drums?.isEmpty == true { f.drums = nil }
            if f.scale == .natural { f.scale = nil }
            if f.sequences?.allSatisfy(\.isEmpty) == true { f.sequences = nil }
            if f.fxPads?.allSatisfy({ $0 == nil }) == true { f.fxPads = nil }
            return f
        }

        /// To know whether there are unsaved changes (not for saving).
        public func comparable() -> File {
            var f = normalized()
            // With self-sorted columns, a clip's row is not a change: otherwise opening the session “edits” it.
            if autoSort == true {
                var row: [Int: Int] = [:]
                f.slots.sort { ($0.track, $0.path, $0.scene) < ($1.track, $1.path, $1.scene) }
                for i in f.slots.indices { f.slots[i].scene = row[f.slots[i].track, default: 0]; row[f.slots[i].track, default: 0] += 1 }
            }
            return f
        }

        /// The same session with every path changed: the sound of each cell and its clones.
        public func mapPaths(_ change: (String) -> String) -> File {
            var f = self
            for i in f.slots.indices {
                f.slots[i].path = change(f.slots[i].path)
                f.slots[i].variants = f.slots[i].variants?.map { v in
                    var v = v
                    v.path = change(v.path)
                    return v
                }
            }
            return f
        }

        /// Every audio file the session uses; the clones, after the sounds of the cells.
        public var allPaths: [String] { slots.map(\.path) + slots.flatMap { ($0.variants ?? []).map(\.path) } }

        public struct SlotEntry: Codable, Equatable {
            public var track: Int
            public var scene: Int
            public var path: String
            public var kind: SampleKind?
            public var autoPitch: Bool?
            /// Scale degrees (nil: 0).
            public var degree: Int? = nil
            /// The real loop and its clones; `path` is the one playing (nil: there is only one).
            public var variants: [ClipVariant]? = nil
        }
    }

    /// Restores and writes the file again: it must come out the same (the selftest uses it).
    public static func roundTrip(_ file: File, sampleRate: Double = 48000) -> File {
        let s = SessionController(mixer: Mixer(sampleRate: sampleRate), synchronous: true)
        s.restore(file)
        return s.snapshot()
    }

    public func snapshot() -> File {
        var entries: [File.SlotEntry] = []
        for t in 0..<Self.tracks {
            for s in 0..<Self.scenes {
                if let p = slots[t][s].path {
                    entries.append(.init(track: t, scene: s, path: p, kind: slots[t][s].kindOverride,
                                         autoPitch: slots[t][s].autoPitch, degree: slots[t][s].degree == 0 ? nil : slots[t][s].degree,
                                         variants: slots[t][s].variants.isEmpty ? nil : slots[t][s].variants))
                }
            }
        }
        let d = drums.fileState()
        // With a lesson running, the tempo is the lesson's: the session's one is saved.
        return File(bpm: drums.sessionBpm ?? bpm, key: key.short, quantum: quantum, masterDb: masterDb, tracks: mix, slots: entries,
                    effects: effects, autoSort: autoSort ? true : nil, drums: d.isEmpty ? nil : d,
                    scale: scale == .natural ? nil : scale, sequences: sequences.file,
                    fxPads: fxPads.allSatisfy { $0 == nil } ? nil : fxPads)
    }

    public func restore(_ file: File) {
        auto.stop(reason: "turned off when another session opened")
        listen(nil)
        for t in 0..<Self.tracks { setPhones(t, false) }
        setAutoSort(file.autoSort ?? false)
        setBpm(file.bpm)
        if let k = MusicalKey.parse(file.key) { setKey(k) }
        setScale(file.scale ?? .natural)
        sequences.restore(file.sequences)
        setQuantum(file.quantum)
        setMaster(db: file.masterDb)
        for (t, m) in file.tracks.prefix(Self.tracks).enumerated() {
            renameTrack(t, m.name)
            setVolume(t, db: m.volumeDb)
            setMute(t, m.mute)
            setSolo(t, m.solo)
        }
        let fx = file.effects ?? Array(repeating: EffectSetting.defaults, count: Self.tracks)
        for (t, row) in fx.prefix(Self.tracks).enumerated() {
            for (slot, e) in row.prefix(Mixer.effectSlots).enumerated() {
                setEffect(t, slot: slot, kind: e.kind)
                setEffectAmount(t, slot: slot, amount: e.amount)
                setEffectOn(t, slot: slot, on: e.on)
            }
        }
        for t in 0..<Self.tracks { setFXPad(t, file.fxPads.flatMap { t < $0.count ? $0[t] : nil }) }
        for e in file.slots where e.track < Self.tracks && e.scene < Self.scenes {
            let url = URL(fileURLWithPath: e.path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                trace("error", "session file not found", ["path": e.path])
                continue
            }
            load(url, into: SlotID(track: e.track, scene: e.scene), kindOverride: e.kind, autoPitch: e.autoPitch ?? true,
                 degree: e.degree ?? 0, variants: e.variants ?? [])
        }
        drums.restore(file.drums)
    }
}
