import Combine
import Foundation

/// Dos platos por la misma salida: el mezclador A (el de siempre) y, si hay, el B.
///
/// El B es un `Mixer` entero (8 pistas, efectos, PADS…) cuyo transporte es el del A: al empezar
/// cada bloque copia su tiempo, su tempo y su rejilla (`Mixer.leader`). Los dos se calculan
/// bloque a bloque en el mismo hilo de audio, primero el A, así que el B cae en la misma
/// muestra que el A sin deriva. La suma, con el crossfader, sale por un único nodo
/// (`AudioHost.source`): lo que se grabe de la salida lleva los dos platos.
///
/// Sin plato B, `render` es exactamente el del A (ni una muestra distinta).
public final class DeckBus: @unchecked Sendable {
    public let a: Mixer

    enum Command {
        case attach(Mixer)
        case detach
        case gains(Float, Float)
    }

    private let commands = SPSCRing<Command>(capacity: 256)
    /// Platos B ya desconectados, para soltarlos en el hilo principal.
    let retired = SPSCRing<AnyObject>(capacity: 64)

    // Hilo de audio.
    private var b: Mixer?
    private var detaching = false
    private var targetA: Float = 1, targetB: Float = 0
    private var gainA: Float = 1, gainB: Float = 0
    private let bl: UnsafeMutablePointer<Float>
    private let br: UnsafeMutablePointer<Float>
    private let smoothing: Float

    public init(a: Mixer) {
        self.a = a
        bl = .allocate(capacity: a.maxBlock)
        br = .allocate(capacity: a.maxBlock)
        bl.initialize(repeating: 0, count: a.maxBlock)
        br.initialize(repeating: 0, count: a.maxBlock)
        // 10 ms, como el volumen de las pistas: mover el crossfader no hace clics.
        smoothing = 1 - expf(Float(-1.0 / (0.01 * a.sampleRate)))
    }

    deinit {
        bl.deallocate()
        br.deallocate()
    }

    // MARK: Hilo principal

    /// Conecta `b` como plato B: desde el siguiente bloque sigue el transporte del A.
    public func attachB(_ b: Mixer) {
        b.leader = a
        push(.attach(b))
    }

    /// El B se funde a cero (10 ms) y se desconecta.
    public func detachB() { push(.detach) }

    /// Ganancia de cada plato (la da el crossfader, `DeckPair.gains`).
    public func setGains(a ga: Float, b gb: Float) { push(.gains(ga, gb)) }

    public func drainRetired() { while retired.pop() != nil {} }

    private func push(_ c: Command) {
        if !commands.push(c) { trace("error", "cola de los platos llena; orden descartada", ["command": "\(c)"]) }
    }

    // MARK: Hilo de audio

    private func applyCommands() {
        while let c = commands.pop() {
            switch c {
            case .attach(let m):
                if let old = b { _ = retired.push(old) }
                b = m
                detaching = false
                gainB = 0
            case .detach:
                detaching = b != nil
            case .gains(let ga, let gb):
                targetA = ga
                targetB = gb
            }
        }
    }

    /// `hostTime`: hora de la máquina (ticks) de la primera muestra; 0 = ahora.
    public func render(frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       hostTime: UInt64 = 0) {
        applyCommands()
        guard b != nil || gainA != 1 || targetA != 1 else {
            a.render(frames: n, left: left, right: right, hostTime: hostTime)
            return
        }
        var done = 0
        while done < n {
            // Bloques que el A calcula de una vez: el B copia el transporte de ese mismo bloque.
            let c = min(a.maxBlock, n - done)
            let h = hostTime == 0 ? 0 : hostTime + HostTime.ticks(Double(done) / a.sampleRate)
            let l = left + done, r = right + done
            a.render(frames: c, left: l, right: r, hostTime: h)
            if let b {
                b.render(frames: c, left: bl, right: br, hostTime: h)
                // Lanzar en el B con todo parado arranca el A en el bloque siguiente; lo del B,
                // en cola para el tiempo 0, entra en esa misma muestra.
                if b.wantsStart {
                    b.wantsStart = false
                    a.startRequested = true
                }
            } else {
                bl.update(repeating: 0, count: c)
                br.update(repeating: 0, count: c)
            }
            let tb: Float = detaching ? 0 : targetB
            let ta: Float = b == nil ? 1 : targetA
            var ga = gainA, gb = gainB
            for i in 0..<c {
                ga += (ta - ga) * smoothing
                gb += (tb - gb) * smoothing
                l[i] = Mixer.softClip(l[i] * ga + bl[i] * gb)
                r[i] = Mixer.softClip(r[i] * ga + br[i] * gb)
            }
            if abs(ga - ta) < 1e-6 { ga = ta }
            if abs(gb - tb) < 1e-6 { gb = tb }
            gainA = ga
            gainB = gb
            if detaching, gb == 0, let old = b {
                _ = retired.push(old)
                b = nil
                detaching = false
            }
            done += c
        }
    }
}

/// Los dos platos en el hilo principal: la sesión A (la de siempre) y la B, con el tempo y la
/// tonalidad del A, el crossfader y el transporte compartido.
public final class DeckPair: ObservableObject {
    /// Qué tonalidad suena: la del tema A, la del B o una intermedia (cada plato se transpone).
    public enum KeyChoice: String, Codable, CaseIterable, Sendable {
        case a, b, middle
        public var title: String {
            switch self {
            case .a: return "Tono de A"
            case .b: return "Tono de B"
            case .middle: return "Intermedio"
            }
        }
    }

    /// Curva del crossfader: potencia constante (en el centro, −3 dB cada uno) o corte (los dos
    /// enteros hasta cerca del borde, como en un mezclador de scratch).
    public enum Curve: String, Codable, CaseIterable, Sendable {
        case power, cut
        public var title: String { self == .power ? "Suave" : "Corte" }
    }

    public let bus: DeckBus
    public let a: SessionController
    @Published public private(set) var b: SessionController?
    /// 0 = solo A, 1 = solo B.
    @Published public private(set) var crossfader = 0.5
    @Published public private(set) var curve = Curve.power
    @Published public private(set) var keyChoice = KeyChoice.a
    /// La tonalidad de cada tema en su sesión: de ahí salen «tono de A / de B / intermedio».
    @Published public private(set) var homeKeyA: MusicalKey
    @Published public private(set) var homeKeyB: MusicalKey?
    private var subscriptions: Set<AnyCancellable> = []
    private var bSubscriptions: Set<AnyCancellable> = []
    /// Platos B desconectados que el audio aún no ha soltado.
    private var leaving: [SessionController] = []

    public init(bus: DeckBus, a: SessionController) {
        self.bus = bus
        self.a = a
        homeKeyA = a.key
        // A manda: su tempo (también el de SEGUIR y el de un tema nuevo) pasa al B, que se re-warpea.
        a.$bpm.dropFirst().sink { [weak self] v in self?.b?.setBpm(v) }.store(in: &subscriptions)
        a.$key.dropFirst().sink { [weak self] k in
            guard let self, keyChoice == .a else { return }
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
            // Entero hasta la mitad; de ahí a cero con un cuarto de coseno.
            let ga = x <= 0.5 ? 1 : cos((x - 0.5) * .pi)
            let gb = x >= 0.5 ? 1 : cos((0.5 - x) * .pi)
            return (Float(ga), Float(gb))
        }
    }

    // MARK: Plato B

    /// Crea el plato B vacío, ya sonando en compás con el A (aún sin clips: no suena nada).
    @discardableResult
    public func makeB(synchronous: Bool = false) -> SessionController {
        if let b { return b }
        let m = Mixer(sampleRate: a.mixer.sampleRate, bpm: a.bpm)
        bus.attachB(m)
        let s = SessionController(mixer: m, synchronous: synchronous)
        s.useCache = a.useCache
        s.setBpm(a.bpm)
        b = s
        s.$key.dropFirst().sink { [weak self] k in
            guard let self, keyChoice == .b else { return }
            homeKeyB = k
            a.setKey(keys(choice: .b, homeA: homeKeyA, homeB: k).a)
        }.store(in: &bSubscriptions)
        applyGains()
        trace("platos", "plato B creado", ["bpm": a.bpm])
        return s
    }

    /// El fichero de una sesión tal como se abre en el B: al tempo del A y en la tonalidad elegida.
    /// Así se estira una sola vez, directamente a lo que va a sonar.
    public func adjustedForB(_ file: SessionController.File) -> SessionController.File {
        var f = file
        let home = MusicalKey.parse(file.key) ?? a.key
        homeKeyB = home
        f.bpm = a.bpm
        f.key = keys(choice: keyChoice, homeA: homeKeyA, homeB: home).b.short
        return f
    }

    /// Abre `file` en el plato B (creándolo si hace falta). Las rutas tienen que existir ya.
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
        trace("platos", "tema en el plato B", ["clips": file.slots.count, "bpm": a.bpm, "key": s.key.short])
        return s
    }

    /// Quita el plato B (se funde en 10 ms).
    public func removeB() {
        guard let s = b else { return }
        s.stopAll()
        s.auto.stop(reason: "plato B quitado")
        bus.setGains(a: 1, b: 0)
        bus.detachB()
        leaving.append(s)
        bSubscriptions = []
        b = nil
        homeKeyB = nil
        if keyChoice != .a { a.setKey(homeKeyA) }
        trace("platos", "plato B quitado")
    }

    // MARK: Mezcla

    public func setCrossfader(_ x: Double) {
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

    private func applyGains() {
        guard b != nil else { return }
        let g = Self.gains(crossfader, curve: curve)
        bus.setGains(a: g.a, b: g.b)
    }

    // MARK: Tonalidad

    public func setKeyChoice(_ c: KeyChoice) {
        guard c != keyChoice else { return }
        keyChoice = c
        trace("platos", "tonalidad", ["choice": c.rawValue])
        applyKeys()
    }

    /// La tonalidad de partida del A (al abrir otro tema en el A).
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

    /// Tónica de la relativa mayor (la transposición se mide así: Am y C no se mueven).
    public static func majorPc(_ k: MusicalKey) -> Int { k.mode == .minor ? (k.tonic + 3) % 12 : k.tonic }

    /// La tonalidad de cada plato para una elección. Intermedio: los dos se mueven hacia el
    /// otro por el camino corto, cada uno en su modo (A sube lo que B baja, ±1 semitono).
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

    // MARK: Transporte compartido

    /// Parar en cualquiera de los dos para los dos.
    public func stopBoth() {
        a.stopAll()
        b?.stopAll()
    }

    /// Eventos de los dos mezcladores (unas 30 veces por segundo, o tras cada bloque en pruebas).
    public func pump() {
        a.pump()
        b?.pump()
        for s in leaving { s.pump() }
        bus.drainRetired()
        if !leaving.isEmpty, !leaving.contains(where: { $0.isBusy }) {
            // Suelto cuando el audio ya no lo usa: lo que quede en la cola de retirados lo libera el hilo principal.
            leaving.removeAll()
        }
    }
}

/// `mashups/<nombre>.json` con `"kind": "platos"`: dos temas sonando a la vez, cada uno en su
/// plato, con lo que hacía falta para volver a oírlo igual.
public struct PlatosMashup: Codable, Equatable, Sendable {
    public struct SessionRef: Codable, Equatable, Sendable {
        /// Ruta en el hub (`sesiones/X.json`, `ipad/sesiones/X_v2.json`) y su huella.
        public var hub: String
        public var sha256: String
        /// Nombre de la sesión (el del fichero, sin .json).
        public var name: String
        public init(hub: String, sha256: String, name: String) {
            self.hub = hub
            self.sha256 = sha256
            self.name = name
        }
    }

    public struct Deck: Codable, Equatable, Sendable {
        public var session: SessionRef
        /// Tonalidad del tema en su sesión y la que sonaba.
        public var homeKey: String
        public var key: String
        public var quantum: Double
        public var masterDb: Double
        public var tracks: [TrackMix]
        public var effects: [[EffectSetting]]
        /// Casillas que sonaban (pista, escena).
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
    /// Tempo común (el del A).
    public var bpm: Double
    public var keyChoice: DeckPair.KeyChoice
    public var crossfader: Double
    public var curve: DeckPair.Curve
    public var a: Deck
    public var b: Deck
    public var created: String?
    public var device: String?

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

    /// Solo lo mira por encima: ¿es un mashup de platos? (los de columnas son `"kind": "columnas"`).
    public static func isPlatos(_ json: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: json)) as? [String: Any])?["kind"] as? String == "platos"
    }

    public func encoded() -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(self)) ?? Data()
    }

    /// Lo que hay que guardar de un plato.
    public static func deck(_ s: SessionController, ref: SessionRef, homeKey: MusicalKey) -> Deck {
        let playing = (0..<SessionController.tracks).compactMap { t in s.playingSlot[t].map { SlotID(track: t, scene: $0) } }
        return Deck(session: ref, homeKey: homeKey.short, key: s.key.short, quantum: s.quantum, masterDb: s.masterDb,
                    tracks: s.mix, effects: s.effects, playing: playing)
    }

    /// La mezcla guardada encima de una sesión ya abierta en su plato (volúmenes, mutes, efectos…).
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
