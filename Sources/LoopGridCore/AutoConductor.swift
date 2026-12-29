import Combine
import Foundation
import LoopGridRemote

/// AUTO live: drives the `Improviser` with the real transport. Lives in the session
/// (`session.auto`), so it works the same on the Mac and in iPad Standalone; the session passes
/// it every mixer event and winds it up on each `pump()`.
///
/// - Turning on with everything stopped: the first phrase starts the transport at beat 0.
/// - Turning on with something playing: AUTO adopts what plays and starts on the next bar
///   (in build or peak if many tracks already play, not in intro).
/// - While on, quantization goes to 1 bar (phrases count on it);
///   turning off restores the previous one. Off stops nothing: what plays goes on, now in your hands.
/// - Stopping the transport turns AUTO off.
/// - If the player launches or stops a clip by hand, that track stays in their hands until the end of
///   the phrase (or of the next, if fewer than 4 bars remained); AUTO carries on with the rest.
///   It notices through mixer events, wherever the command comes from (Mac, iPad, Launch Control).
/// - Stars are saved at once in what is learned (`ImproMemory`), and each impro leaves
///   its phrase-by-phrase log in Application Support/LoopGrid/Impro/Registros.
public final class AutoConductor: ObservableObject {
    @Published public private(set) var on = false
    @Published public private(set) var section = Improviser.Section.intro
    @Published public private(set) var intensity = 0.0
    @Published public private(set) var bias = 0.0
    /// Mixer beat at which the current phrase starts playing.
    @Published public private(set) var phraseStartBeat = 0.0
    @Published public private(set) var hold = false
    /// Stars given to the phrase playing (0 = none).
    @Published public private(set) var stars = 0
    /// Tracks in the player's hands right now.
    @Published public private(set) var manual = [Bool](repeating: false, count: SessionController.tracks)
    @Published public private(set) var message: String?

    @Published public private(set) var barsPerPhrase = 8
    /// TRY: transitions with the best rated clips.
    @Published public private(set) var exploring = false
    /// Session name, for the log (set by the app).
    public var title: () -> String = { "" }
    /// Tests: fixed seed. Otherwise, a different one each time (stays in the log).
    public var seed: UInt64?
    /// Use and save what is learned. Tests turn it off or change `ImproMemory.directory`.
    public var learning = true
    public private(set) var improviser: Improviser?

    private unowned let session: SessionController
    private var subscription: AnyCancellable?
    /// Mixer beat that is the improviser's beat 0, and the next one due.
    private var origin = 0.0
    private var nextBeat = 0
    /// The transport is running (if AUTO started it, from when its event arrives).
    private var started = false
    private var savedQuantum: Double?
    private var log: ImproLog?
    private var logURL: URL?
    private var lastPhrase = -1

    init(session: SessionController) {
        self.session = session
        // What changes here is also seen by those watching the session (iPad state, Launch Control).
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
    }

    // MARK: - Turning on and off

    public func setOn(_ value: Bool) { value ? start() : stop() }

    public func start() {
        guard !on else { return }
        let memory = learning ? ImproMemory.load() : ImproMemory()
        let seed = self.seed ?? UInt64.random(in: 1...UInt64.max >> 1)
        let impro = Improviser(session: session, seed: seed, memory: memory)
        guard !impro.tracksWithClips.isEmpty else {
            message = "AUTO: no loops ready"
            trace("auto", "no loops")
            return
        }
        message = nil
        if session.quantum != 4 {
            savedQuantum = session.quantum
            session.setQuantum(4)
        }
        let playing = session.transportPlaying
        if playing {
            // What plays (or is queued) belongs to AUTO from now; starts on the coming bar.
            let current = (0..<SessionController.tracks).map { t -> Int? in
                if let q = session.queuedSlot[t] { return q >= 0 ? q : nil }
                return session.playingSlot[t]
            }
            impro.adopt(current)
            origin = ((session.live.beat + 0.15) / 4).rounded(.up) * 4
        } else {
            origin = 0
        }
        impro.setPace(barsPerPhrase)
        impro.setExploring(exploring)
        improviser = impro
        started = playing
        on = true
        lastPhrase = -1
        log = ImproLog(session: title(), started: Date(), seed: seed, bpm: session.bpm, key: session.key.short)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let name = title().isEmpty ? "session" : title()
        logURL = ImproMemory.logsDirectory.appendingPathComponent("\(stamp) \(name).json".replacingOccurrences(of: "/", with: "-"))
        trace("auto", "on", ["seed": seed, "origin": origin, "playing": playing])
        // First phrase now: with the transport stopped, starts it at beat 0; otherwise, lands on `origin`.
        impro.tick(beat: 0)
        nextBeat = 1
        publish()
    }

    public func stop(reason: String = "off") {
        guard on else { return }
        improviser?.release()
        if let q = savedQuantum, session.quantum == 4 { session.setQuantum(q) }
        savedQuantum = nil
        saveLog()
        improviser = nil
        on = false
        hold = false
        stars = 0
        manual = manual.map { _ in false }
        trace("auto", reason)
    }

    // MARK: - Meta-buttons

    /// +1 more intensity, -1 less.
    public func nudge(_ direction: Int) { command(direction > 0 ? "+" : "−") { $0.nudge(direction) } }
    public func holdToggle() { command("hold still") { $0.hold() } }
    public func changeNow() { command("change now") { $0.changeNow() } }
    public func drop() { command("drop") { $0.drop() } }
    public func breakdown() { command("break") { $0.breakdown() } }

    /// Slower: phrases of 8, 16 or 32 bars. Remembered when turning off and on.
    public func slower() {
        guard on else { return }
        command("slower") { $0.slower() }
        barsPerPhrase = improviser?.barsPerPhrase ?? 8
    }

    public func exploreToggle() {
        guard on else { return }
        exploring.toggle()
        command("explore") { $0.setExploring(exploring) }
        if exploring, let impro = improviser {
            let n = impro.allCandidates.joined().filter { impro.memory.isTop($0.key) }.count
            message = n < 2 ? "EXPLORE: no clips with 4 stars or more yet; trying them all" : nil
        } else {
            message = nil
        }
    }

    /// Stars (1-5) for what plays: saved at once.
    public func rate(_ value: Int) {
        guard on, let impro = improviser else { return }
        let v = max(1, min(5, value))
        impro.rate(v)
        if learning { impro.memory.save() }
        stars = v
        session.scapes.rated(v)
        if var l = log, !l.phrases.isEmpty {
            l.phrases[l.phrases.count - 1].stars.append(v)
            log = l
            saveLog()
        }
    }

    private func command(_ name: String, _ action: (Improviser) -> Void) {
        guard on, let impro = improviser else { return }
        action(impro)
        if var l = log, !l.phrases.isEmpty {
            l.phrases[l.phrases.count - 1].commands.append(name)
            log = l
        }
        publish()
    }

    // MARK: - What the session calls

    /// Each mixer event: anything launched or stopped that AUTO didn't ask for is the player's.
    func handle(_ e: MixerEvent) {
        guard on, let impro = improviser else { return }
        switch e {
        case .launchQueued(let t, let slot, _, let now):
            if impro.active[t] != slot { takeOver(t, slot, now) }
        case .stopQueued(let t, _, let now):
            if impro.active[t] != nil { takeOver(t, nil, now) }
        case .transportStopped:
            if started { stop(reason: "turned off when the transport stopped") }
        case .slotsRemapped:
            // Sorting by density moves the scenes: what plays goes on, with its new number.
            impro.resync((0..<SessionController.tracks).map { session.playingSlot[$0] ?? session.queuedSlot[$0].flatMap { $0 >= 0 ? $0 : nil } })
        default:
            break
        }
    }

    private func takeOver(_ t: Int, _ scene: Int?, _ now: Double) {
        guard let impro = improviser else { return }
        impro.takeOver(track: t, scene: scene, beat: Int((now - origin).rounded(.down)))
        if var l = log, !l.phrases.isEmpty {
            let name = scene.map { s in impro.allCandidates[t].first { $0.scene == s }?.name ?? "\(s + 1)" } ?? "stopped"
            l.phrases[l.phrases.count - 1].commands.append("by hand: \(session.mix[t].title) \(name)")
            log = l
        }
        publish()
    }

    /// Each `pump()`: one tick per beat elapsed since the previous one.
    func tick(now: Double, playing: Bool) {
        guard on, let impro = improviser else { return }
        if playing { started = true }
        guard started, playing else { return }
        // Far behind (the app was stalled): jumps to the current beat instead of dumping everything at once.
        if now - (origin + Double(nextBeat)) > 8 { nextBeat = Int((now - origin).rounded(.down)) }
        var ticked = false
        while now >= origin + Double(nextBeat) {
            impro.tick(beat: nextBeat)
            nextBeat += 1
            ticked = true
        }
        if ticked { publish() }
    }

    // MARK: - State

    private func publish() {
        guard let impro = improviser else { return }
        // A new phrase is decided one bar before playing: counts from when it plays.
        let sounding = impro.currentBar >= impro.phraseBar
        if impro.phrase != lastPhrase && sounding {
            lastPhrase = impro.phrase
            stars = 0
            log?.phrases.append(.init(bar: impro.phraseBar, section: impro.section.rawValue,
                                      intensity: (impro.intensity * 100).rounded() / 100, clips: clips(impro)))
            saveLog()
        } else if var l = log, !l.phrases.isEmpty, l.phrases[l.phrases.count - 1].clips != clips(impro) {
            // Variation or manual change within the phrase: the last thing that played is noted.
            l.phrases[l.phrases.count - 1].clips = clips(impro)
            log = l
        }
        if impro.phrase == lastPhrase {
            set(\.section, impro.section)
            set(\.intensity, (impro.intensity * 100).rounded() / 100)
            set(\.phraseStartBeat, origin + Double(impro.phraseBar * 4))
        }
        set(\.bias, impro.intensityBias)
        set(\.hold, impro.holdNext)
        set(\.manual, (0..<SessionController.tracks).map { impro.isLocked($0, bar: impro.currentBar) })
    }

    /// Only publishes if it changes: each publication redraws the session and sends the state to the iPad.
    private func set<T: Equatable>(_ key: ReferenceWritableKeyPath<AutoConductor, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    private func clips(_ impro: Improviser) -> [ImproLog.Clip] {
        impro.sounding.enumerated().compactMap { t, s in
            s.map { s in ImproLog.Clip(track: t, scene: s, name: impro.allCandidates[t].first { $0.scene == s }?.name ?? "\(s + 1)",
                                      manual: impro.isLocked(t, bar: impro.currentBar) ? true : nil) }
        }
    }

    private func saveLog() {
        guard learning, let log, let logURL, !log.phrases.isEmpty else { return }
        ImproMemory.saveLog(log, to: logURL)
    }

    /// The log of the impro in progress (tests and report).
    public var currentLog: ImproLog? { log }
    public var currentLogURL: URL? { logURL }
}
