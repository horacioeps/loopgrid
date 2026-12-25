import Foundation

/// SEGUIR: lleva el transporte de LoopGrid al tempo (y a la fase) de la música de fuera, como un DJ.
///
/// Vive en el hilo principal y se llama unas 30 veces por segundo con lo último del detector
/// (`LiveBeatTracker.State`). Todo se calcula en horas de la salida de audio:
/// - El detector da los golpes en horas del micro. Un golpe de fuera que el micro marca en `t`
///   sonó en la sala a la vez que lo que el mezclador sacó en `t − idaYVuelta` (lo que tarda lo
///   nuestro en ir del mezclador al altavoz y volver al micro). Así se compensan las latencias de
///   entrada y salida sin saber cuánto vale cada una por separado.
/// - El transporte publica su tiempo musical con la hora del bloque (`Mixer.clock`).
///
/// Tempo: si el de fuera se aleja más de 0,5 BPM del de la sesión durante 2 s, se cambia el de la
/// sesión (re-warp sin cambiar el tono); lo que falte se hace con el empujón (`setNudge`), que es un
/// varispeed muy pequeño. Fase: un control proporcional-integral sobre el error de fase (en
/// tiempos, de −0,5 a 0,5) que empuja como mucho un 3 % (medio semitono durante un momento, como
/// el plato de un DJ). Lanzar con el transporte parado lo arranca de forma que lo lanzado caiga en
/// el siguiente «uno» de fuera; sonando, la rejilla de lanzar se corre para que los compases de
/// LoopGrid caigan en los de fuera.
public final class BeatFollower {
    public enum Mode: Int, Sendable { case off, tempo, phase }

    public struct Status: Sendable, Equatable {
        public var mode: Mode = .off
        public var bpm: Double = 0
        public var confidence: Double = 0
        public var lost = true
        /// Enganchado: confianza alta y (en tempo y fase) error de fase pequeño.
        public var locked = false
        /// Error de fase (ms; positivo = LoopGrid va adelantado).
        public var phaseErrorMs: Double = 0
        public var nudge: Double = 1
        /// Fase del golpe de fuera ahora (0…1; 0 = golpe), para el punto que late.
        public var beatPhase: Double = 0
        /// Posición en el compás de fuera (0…4).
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

    /// Confianza para actuar.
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
    /// Tempo que se mantiene al perderse.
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

    /// 0,5, 1 o 2: lo que lleva `bpm` a la octava más cercana a `base`.
    public static func octave(_ bpm: Double, toward base: Double) -> Double {
        [0.5, 1, 2].min { abs(log2(bpm * $0 / base)) < abs(log2(bpm * $1 / base)) }!
    }

    private func send(nudge raw: Double) {
        // Como mucho un 6 % (un semitono): lo demás lo hace el tempo de la sesión.
        let k = min(1.06, max(0.94, raw))
        guard abs(k - sentNudge) > 1e-5 else { return }
        sentNudge = k
        mixer.send(.setNudge(k))
    }

    /// Hora de la salida en que cae el golpe de fuera número `n` (con decimales).
    private func extBeat(_ s: LiveBeatTracker.State, at t: Double) -> Double {
        s.beatPosition(at: t + s.roundTrip)
    }

    /// `now`: hora de la máquina (s). Devuelve el estado para la interfaz.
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
            // Para el punto: el golpe tal como se oye en la sala (hora del micro).
            let p = s.beatPosition(at: now)
            status.beatPhase = p - p.rounded(.down)
            status.barPosition = s.barPosition(at: now)
        }
        guard mode != .off else { return status }

        let clock = mixer.clock.snapshot()
        let base = sessionBpm()
        let good = s.tracking && s.confidence >= actOn && s.bpm > 0

        guard good else {
            // Perdido o dudoso: se queda el último tempo bueno, sin empujar la fase.
            status.locked = false
            integral = 0
            if let h = heldBpm { send(nudge: h / base) } else { send(nudge: 1) }
            return status
        }

        // Doble o mitad: se sigue en la octava más cercana a la sesión (un DJ no pasa un tema de
        // 128 a 64). `octave` = cuántos tiempos nuestros por cada tiempo de fuera.
        let octave = Self.octave(s.bpm, toward: base)
        let ext = s.bpm * octave
        heldBpm = ext
        // El tempo de la sesión, si se aleja de verdad (re-warp: no a cada vaivén). Si la
        // diferencia es grande (otra canción), en el momento: el empujón no da para tanto.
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

        // Error de fase en tiempos: lo nuestro menos lo de fuera, en la misma hora de salida.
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

        // Compases: el «uno» de fuera cae en el tiempo nuestro ≡ offset (mód. 4).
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

    /// Con el transporte parado y la música de fuera enganchada: arranca el transporte para que lo
    /// que se lance a continuación entre en el siguiente «uno» de fuera. Devuelve si lo hizo.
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
        // Un poco por delante: la orden se aplica en el bloque siguiente.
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
