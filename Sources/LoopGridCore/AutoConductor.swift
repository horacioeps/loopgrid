import Combine
import Foundation
import LoopGridRemote

/// AUTO en directo: lleva el `Improviser` con el transporte de verdad. Vive en la sesión
/// (`session.auto`), así que vale igual en el Mac y en el iPad Autónomo; la sesión le pasa
/// cada evento del mezclador y le da cuerda en cada `pump()`.
///
/// - Encender con todo parado: la primera frase arranca el transporte en el tiempo 0.
/// - Encender con algo sonando: AUTO adopta lo que suena y empieza en el compás siguiente
///   (en subida o en pico si ya suenan muchas pistas, no en intro).
/// - Mientras está encendido, la cuantización va a 1 compás (las frases cuentan con ella);
///   al apagar vuelve la de antes. Apagar no para nada: lo que suena sigue, ya en tus manos.
/// - Parar el transporte apaga AUTO.
/// - Si quien toca lanza o para un clip a mano, esa pista queda en sus manos hasta el final de
///   la frase (o de la siguiente, si quedaban menos de 4 compases); AUTO sigue con las demás.
///   Lo nota por los eventos del mezclador, venga de donde venga la orden (Mac, iPad, Launch Control).
/// - Las estrellas se guardan al momento en lo aprendido (`ImproMemory`), y cada impro deja
///   su registro frase a frase en Application Support/LoopGrid/Impro/Registros.
public final class AutoConductor: ObservableObject {
    @Published public private(set) var on = false
    @Published public private(set) var section = Improviser.Section.intro
    @Published public private(set) var intensity = 0.0
    @Published public private(set) var bias = 0.0
    /// Tiempo del mezclador en que empieza a sonar la frase actual.
    @Published public private(set) var phraseStartBeat = 0.0
    @Published public private(set) var hold = false
    /// Estrellas puestas a la frase que suena (0 = ninguna).
    @Published public private(set) var stars = 0
    /// Pistas en manos de quien toca ahora mismo.
    @Published public private(set) var manual = [Bool](repeating: false, count: SessionController.tracks)
    @Published public private(set) var message: String?

    @Published public private(set) var barsPerPhrase = 8
    /// PROBAR: transiciones con los clips mejor puntuados.
    @Published public private(set) var exploring = false
    /// Nombre de la sesión, para el registro (lo pone la app).
    public var title: () -> String = { "" }
    /// Pruebas: semilla fija. Si no, una distinta cada vez (queda en el registro).
    public var seed: UInt64?
    /// Usar y guardar lo aprendido. Las pruebas lo apagan o cambian `ImproMemory.directory`.
    public var learning = true
    public private(set) var improviser: Improviser?

    private unowned let session: SessionController
    private var subscription: AnyCancellable?
    /// Tiempo del mezclador que es el tiempo 0 del improvisador, y el siguiente que toca.
    private var origin = 0.0
    private var nextBeat = 0
    /// El transporte ya va (si AUTO lo arrancó, desde que llega su evento).
    private var started = false
    private var savedQuantum: Double?
    private var log: ImproLog?
    private var logURL: URL?
    private var lastPhrase = -1

    init(session: SessionController) {
        self.session = session
        // Lo que cambia aquí lo ven también quienes miran la sesión (estado del iPad, Launch Control).
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
    }

    // MARK: - Encender y apagar

    public func setOn(_ value: Bool) { value ? start() : stop() }

    public func start() {
        guard !on else { return }
        let memory = learning ? ImproMemory.load() : ImproMemory()
        let seed = self.seed ?? UInt64.random(in: 1...UInt64.max >> 1)
        let impro = Improviser(session: session, seed: seed, memory: memory)
        guard !impro.tracksWithClips.isEmpty else {
            message = "AUTO: no hay loops listos"
            trace("auto", "sin loops")
            return
        }
        message = nil
        if session.quantum != 4 {
            savedQuantum = session.quantum
            session.setQuantum(4)
        }
        let playing = session.transportPlaying
        if playing {
            // Lo que suena (o está en cola) es de AUTO desde ya; empieza en el compás que viene.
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
        let name = title().isEmpty ? "sesión" : title()
        logURL = ImproMemory.logsDirectory.appendingPathComponent("\(stamp) \(name).json".replacingOccurrences(of: "/", with: "-"))
        trace("auto", "encendido", ["seed": seed, "origin": origin, "playing": playing])
        // Primera frase ya: con el transporte parado, lo arranca en el tiempo 0; si no, cae en `origin`.
        impro.tick(beat: 0)
        nextBeat = 1
        publish()
    }

    public func stop(reason: String = "apagado") {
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

    // MARK: - Meta-botones

    /// +1 más intensidad, -1 menos.
    public func nudge(_ direction: Int) { command(direction > 0 ? "+" : "−") { $0.nudge(direction) } }
    public func holdToggle() { command("quieto") { $0.hold() } }
    public func changeNow() { command("cambia ya") { $0.changeNow() } }
    public func drop() { command("drop") { $0.drop() } }
    public func breakdown() { command("break") { $0.breakdown() } }

    /// Más despacio: frases de 8, 16 o 32 compases. Se recuerda al apagar y encender.
    public func slower() {
        guard on else { return }
        command("más despacio") { $0.slower() }
        barsPerPhrase = improviser?.barsPerPhrase ?? 8
    }

    public func exploreToggle() {
        guard on else { return }
        exploring.toggle()
        command("probar") { $0.setExploring(exploring) }
        if exploring, let impro = improviser {
            let n = impro.allCandidates.joined().filter { impro.memory.isTop($0.key) }.count
            message = n < 2 ? "PROBAR: aún no hay clips con 4 estrellas o más; prueba con todos" : nil
        } else {
            message = nil
        }
    }

    /// Estrellas (1-5) para lo que suena: se guardan al momento.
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

    // MARK: - Lo que llama la sesión

    /// Cada evento del mezclador: lo lanzado o parado que no pidió AUTO es de quien toca.
    func handle(_ e: MixerEvent) {
        guard on, let impro = improviser else { return }
        switch e {
        case .launchQueued(let t, let slot, _, let now):
            if impro.active[t] != slot { takeOver(t, slot, now) }
        case .stopQueued(let t, _, let now):
            if impro.active[t] != nil { takeOver(t, nil, now) }
        case .transportStopped:
            if started { stop(reason: "apagado al parar el transporte") }
        case .slotsRemapped:
            // Ordenar por densidad mueve las escenas: lo que suena sigue, con su número nuevo.
            impro.resync((0..<SessionController.tracks).map { session.playingSlot[$0] ?? session.queuedSlot[$0].flatMap { $0 >= 0 ? $0 : nil } })
        default:
            break
        }
    }

    private func takeOver(_ t: Int, _ scene: Int?, _ now: Double) {
        guard let impro = improviser else { return }
        impro.takeOver(track: t, scene: scene, beat: Int((now - origin).rounded(.down)))
        if var l = log, !l.phrases.isEmpty {
            let name = scene.map { s in impro.allCandidates[t].first { $0.scene == s }?.name ?? "\(s + 1)" } ?? "parada"
            l.phrases[l.phrases.count - 1].commands.append("a mano: \(session.mix[t].name) \(name)")
            log = l
        }
        publish()
    }

    /// Cada `pump()`: un tick por tiempo que haya pasado desde el anterior.
    func tick(now: Double, playing: Bool) {
        guard on, let impro = improviser else { return }
        if playing { started = true }
        guard started, playing else { return }
        // Muy atrás (la app estuvo parada): se salta al tiempo actual en vez de soltar todo de golpe.
        if now - (origin + Double(nextBeat)) > 8 { nextBeat = Int((now - origin).rounded(.down)) }
        var ticked = false
        while now >= origin + Double(nextBeat) {
            impro.tick(beat: nextBeat)
            nextBeat += 1
            ticked = true
        }
        if ticked { publish() }
    }

    // MARK: - Estado

    private func publish() {
        guard let impro = improviser else { return }
        // Una frase nueva se decide un compás antes de sonar: cuenta desde que suena.
        let sounding = impro.currentBar >= impro.phraseBar
        if impro.phrase != lastPhrase && sounding {
            lastPhrase = impro.phrase
            stars = 0
            log?.phrases.append(.init(bar: impro.phraseBar, section: impro.section.rawValue,
                                      intensity: (impro.intensity * 100).rounded() / 100, clips: clips(impro)))
            saveLog()
        } else if var l = log, !l.phrases.isEmpty, l.phrases[l.phrases.count - 1].clips != clips(impro) {
            // Variación o cambio a mano dentro de la frase: se apunta lo último que sonó.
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

    /// Solo publica si cambia: cada publicación redibuja la sesión y manda el estado al iPad.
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

    /// El registro de la impro en curso (pruebas e informe).
    public var currentLog: ImproLog? { log }
    public var currentLogURL: URL? { logURL }
}
