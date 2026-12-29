import Foundation

/// FOLLOW: brings the LoopGrid transport to the tempo (and phase) of the outside music, like a DJ.
///
/// Lives on the main thread and is called about 30 times per second with the latest from the detector
/// (`LiveBeatTracker.State`). Everything is computed in audio output times:
/// - The detector gives beats in mic times. An outside beat that the mic marks at `t`
///   sounded in the room at the same time as what the mixer output at `t − idaYVuelta` (the time our
///   sound takes to go from the mixer to the speaker and back to the mic). This compensates input
///   and output latencies without knowing what each one is separately.
/// - The transport publishes its musical time with the block time (`Mixer.clock`).
///
/// Tempo: if the outside one drifts more than 0.5 BPM from the session's for 2 s, the session's
/// is changed (re-warp without changing pitch); the rest is done with the nudge (`setNudge`), a
/// very small varispeed. Phase: a proportional-integral control on the phase error (in
/// beats, from −0.5 to 0.5) that pushes at most 3 % (half a semitone for a moment, like
/// a DJ's deck). Launching with the transport stopped starts it so that what is launched lands on
/// the next outside "one"; while playing, the launch grid shifts so that LoopGrid's
/// bars land on the outside ones.
public final class BeatFollower {
    public enum Mode: Int, Sendable { case off, tempo, phase }

    public struct Status: Sendable, Equatable {
        public var mode: Mode = .off
        public var bpm: Double = 0
        public var confidence: Double = 0
        public var lost = true
        /// Locked: high confidence and (in tempo and phase) small phase error.
        public var locked = false
        /// Phase error (ms; positive = LoopGrid is ahead).
        public var phaseErrorMs: Double = 0
        public var nudge: Double = 1
        /// Phase of the outside beat now (0…1; 0 = beat), for the pulsing dot.
        public var beatPhase: Double = 0
        /// Position in the outside bar (0…4).
        public var barPosition: Double = 0
        public var roundTripMs: Double = 0
        public var echoMeasured = false
        public var externalShare: Double = 1

        public init() {}
    }

    public var mode: Mode = .off {
        didSet {
            guard mode != oldValue else { return }
            integral = 0
            if mode == .off { release() }
            status.mode = mode
        }
    }
    public private(set) var status = Status()

    /// Confidence needed to act.
    public var actOn = 0.5
    public var kp = 0.35
    public var ki = 0.04
    public var maxNudge = 0.03

    private let mixer: Mixer
    private let sessionBpm: () -> Double
    private let setSessionBpm: (Double) -> Void
    private var integral = 0.0
    private var lastTick = 0.0
    private var farSince: Double?
    private var sentNudge = 1.0
    private var sentOffset = 0.0
    /// Tempo kept when it gets lost.
    private var heldBpm: Double?

    public init(mixer: Mixer, sessionBpm: @escaping () -> Double, setSessionBpm: @escaping (Double) -> Void) {
        self.mixer = mixer
        self.sessionBpm = sessionBpm
        self.setSessionBpm = setSessionBpm
    }

    private func release() {
        send(nudge: 1)
        if sentOffset != 0 { mixer.send(.setQuantumOffset(0)); sentOffset = 0 }
        heldBpm = nil
        status.locked = false
    }

    /// 0.5, 1 or 2: what takes `bpm` to the octave nearest `base`.
    public static func octave(_ bpm: Double, toward base: Double) -> Double {
        [0.5, 1, 2].min { abs(log2(bpm * $0 / base)) < abs(log2(bpm * $1 / base)) }!
    }

    private func send(nudge raw: Double) {
        // At most 6 % (one semitone): the rest is done by the session tempo.
        let k = min(1.06, max(0.94, raw))
        guard abs(k - sentNudge) > 1e-5 else { return }
        sentNudge = k
        mixer.send(.setNudge(k))
    }

    /// Output time at which outside beat number `n` (with decimals) falls.
    private func extBeat(_ s: LiveBeatTracker.State, at t: Double) -> Double {
        s.beatPosition(at: t + s.roundTrip)
    }

    /// `now`: machine time (s). Returns the state for the interface.
    @discardableResult
    public func tick(_ s: LiveBeatTracker.State, now: Double) -> Status {
        let dt = lastTick > 0 ? min(0.2, max(0, now - lastTick)) : 0
        lastTick = now
        status.bpm = s.bpm
        status.confidence = s.confidence
        status.lost = s.lost
        status.roundTripMs = s.roundTrip * 1000
        status.echoMeasured = s.echoMeasured
        status.externalShare = s.externalShare
        if s.bpm > 0 {
            // For the dot: the beat as heard in the room (mic time).
            let p = s.beatPosition(at: now)
            status.beatPhase = p - p.rounded(.down)
            status.barPosition = s.barPosition(at: now)
        }
        guard mode != .off else { return status }

        let clock = mixer.clock.snapshot()
        let base = sessionBpm()
        let good = s.tracking && s.confidence >= actOn && s.bpm > 0

        guard good else {
            // Lost or doubtful: the last good tempo is kept, without pushing the phase.
            status.locked = false
            integral = 0
            if let h = heldBpm { send(nudge: h / base) } else { send(nudge: 1) }
            return status
        }

        // Double or half: follow in the octave nearest the session (a DJ doesn't take a track from
        // 128 to 64). `octave` = how many beats of ours per outside beat.
        let octave = Self.octave(s.bpm, toward: base)
        let ext = s.bpm * octave
        heldBpm = ext
        // The session tempo, if it really drifts (re-warp: not at every wobble). If the
        // difference is large (another song), at once: the nudge can't handle that much.
        if abs(ext - base) > 0.5 {
            if farSince == nil { farSince = now }
            if now - farSince! > 2 || !clock.playing || abs(ext / base - 1) > 0.02 {
                setSessionBpm((ext * 10).rounded() / 10)
                farSince = nil
            }
        } else {
            farSince = nil
        }
        let newBase = sessionBpm()

        guard mode == .phase, clock.playing else {
            send(nudge: ext / newBase)
            status.locked = mode == .tempo
            status.phaseErrorMs = 0
            return status
        }

        // Phase error in beats: ours minus theirs, at the same output time.
        let ours = clock.beat(at: now)
        let theirs = extBeat(s, at: now) * octave
        var e = (ours - theirs).truncatingRemainder(dividingBy: 1)
        if e >= 0.5 { e -= 1 }
        if e < -0.5 { e += 1 }
        integral = max(-0.5, min(0.5, integral + e * dt))
        let push = max(-maxNudge, min(maxNudge, kp * e + ki * integral))
        send(nudge: ext * (1 - push) / newBase)
        status.nudge = sentNudge
        status.phaseErrorMs = e * 60 / ext * 1000
        status.locked = abs(status.phaseErrorMs) < 25

        // Bars: the outside "one" falls on our beat ≡ offset (mod 4).
        if status.locked, s.downbeatConfidence > 0.15 {
            let bar = s.barPosition(at: now + s.roundTrip) * octave
            var off = (ours - bar).rounded().truncatingRemainder(dividingBy: 4)
            if off < 0 { off += 4 }
            if off != sentOffset {
                sentOffset = off
                mixer.send(.setQuantumOffset(off))
            }
        }
        return status
    }

    /// With the transport stopped and the outside music locked: starts the transport so that what
    /// is launched next comes in on the next outside "one". Returns whether it did.
    @discardableResult
    public func startAligned(_ s: LiveBeatTracker.State, now: Double) -> Bool {
        guard mode == .phase, s.tracking, s.confidence >= actOn, s.bpm > 0 else { return false }
        let clock = mixer.clock.snapshot()
        guard !clock.playing else { return false }
        let base = sessionBpm()
        let octave = Self.octave(s.bpm, toward: base)
        let ext = s.bpm * octave
        if abs(ext - base) > 0.5 { setSessionBpm((ext * 10).rounded() / 10) }
        let newBase = sessionBpm()
        send(nudge: ext / newBase)
        heldBpm = ext
        // A little ahead: the command is applied in the next block.
        let at = now + 0.05
        let bar = (s.barPosition(at: at + s.roundTrip) * octave).truncatingRemainder(dividingBy: 4)
        var toOne = 4 - bar
        if toOne < 0.25 { toOne += 4 }
        if sentOffset != 0 { mixer.send(.setQuantumOffset(0)); sentOffset = 0 }
        mixer.send(.startAligned(beat: -toOne, hostTime: HostTime.ticks(at)))
        integral = 0
        return true
    }
}
