import Combine
import Foundation

/// Varios platos por la misma salida: el mezclador A (el de siempre) y, si los hay, B, C y D.
///
/// Cada uno de los otros es un `Mixer` entero (8 pistas, efectos, PADS…) cuyo transporte es el del A:
/// al empezar cada bloque copia su tiempo, su tempo y su rejilla (`Mixer.leader`). Todos se calculan
/// bloque a bloque en el mismo hilo de audio, primero el A, así que caen en la misma muestra que el A
/// sin deriva. La suma, con la ganancia de cada plato, sale por un único nodo (`AudioHost.source`): lo
/// que se grabe de la salida los lleva todos.
///
/// Sin más platos que el A, `render` es exactamente el del A (ni una muestra distinta).
public final class DeckBus: @unchecked Sendable {
    /// Platos que caben: A, B, C y D.
    public static let decks = 4
    /// Ganancia de cada plato: A, B, C, D.
    public typealias Gains = SIMD4<Float>
    public let a: Mixer

    enum Command {
        case attach(Int, Mixer)
        case detach(Int)
        case gains(Gains)
        /// Ganancias que entran justo en ese tiempo del compás (los cortes del crossfader solo).
        case cue(Double, Gains)
        case cancelCue
    }

    private let commands = SPSCRing<Command>(capacity: 256)
    /// Platos ya desconectados, para soltarlos en el hilo principal.
    let retired = SPSCRing<AnyObject>(capacity: 64)

    // Hilo de audio.
    private final class Lane {
        var mixer: Mixer?
        var detaching = false
        var gain: Float = 0
    }
    private let lanes = (1..<DeckBus.decks).map { _ in Lane() }
    private var target = Gains(1, 0, 0, 0)
    /// Para las pruebas: el último corte y cuántas muestras se desvió.
    private(set) var lastCue = (beat: 0.0, error: Double.infinity)
    private var cue: (beat: Double, gains: Gains)?
    private var gainA: Float = 1
    private let bl: UnsafeMutablePointer<Float>
    private let br: UnsafeMutablePointer<Float>
    /// Lo más alto que llega un plato él solo en cada muestra.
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
        // 10 ms, como el volumen de las pistas: mover el crossfader no hace clics.
        smoothing = 1 - expf(Float(-1.0 / (0.01 * a.sampleRate)))
    }

    deinit {
        bl.deallocate()
        br.deallocate()
        pl.deallocate()
        pr.deallocate()
    }

    // MARK: Hilo principal

    /// Conecta `m` como plato `deck` (1 = B, 2 = C, 3 = D): desde el siguiente bloque sigue el transporte del A.
    func attach(_ m: Mixer, deck: Int) {
        m.leader = a
        push(.attach(deck, m))
    }

    /// Ese plato se funde a cero (10 ms) y se desconecta.
    func detach(deck: Int) { push(.detach(deck)) }

    /// Ganancia de cada plato (la da `DeckPair.mix`).
    func setGains(_ g: Gains) { push(.gains(g)) }

    func cue(_ g: Gains, at beat: Double) { push(.cue(beat, g)) }
    func cancelCue() { push(.cancelCue) }

    public func drainRetired() { while retired.pop() != nil {} }

    private func push(_ c: Command) {
        if !commands.push(c) { trace("error", "cola de los platos llena; orden descartada", ["command": "\(c)"]) }
    }

    // MARK: Hilo de audio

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

    /// El tope de la suma. Cada plato ya sale limitado: uno solo pasa tal cual (sin redondear sus picos
    /// dos veces) y entre varios se redondea lo que la suma añade.
    @inline(__always) private static func limit(_ x: Float, alone: Float) -> Float {
        let y = max(abs(Mixer.softClip(x)), min(abs(x), alone))
        return x < 0 ? -y : y
    }

    /// `hostTime`: hora de la máquina (ticks) de la primera muestra; 0 = ahora.
    /// `phones`: ahí se suma lo de los auriculares de todos los platos, antes del crossfader (se oye el B
    /// aunque el crossfader esté en A). nil: sale con lo de su plato.
    public func render(frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                       phones: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>)? = nil, hostTime: UInt64 = 0) {
        applyCommands()
        guard lanes.contains(where: { $0.mixer != nil }) || gainA != 1 || target[0] != 1 else {
            a.render(frames: n, left: left, right: right, phones: phones, hostTime: hostTime)
            return
        }
        var done = 0
        while done < n {
            // Bloques que el A calcula de una vez: los demás copian el transporte de ese mismo bloque.
            let c = min(a.maxBlock, n - done)
            let h = hostTime == 0 ? 0 : hostTime + HostTime.ticks(Double(done) / a.sampleRate)
            let l = left + done, r = right + done
            let ph = phones.map { ($0.0 + done, $0.1 + done) }
            a.render(frames: c, left: l, right: r, phones: ph, hostTime: h)
            // Un corte pendiente que cae en este bloque, en su muestra.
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
                // Lanzar en otro plato con todo parado arranca el A en el bloque siguiente; lo de ese
                // plato, en cola para el tiempo 0, entra en esa misma muestra.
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
    /// El crossfader que se mueve solo.
    public private(set) lazy var auto = AutoFader(pair: self)
    /// Platos C y D (`DeckNet.swift`): de fondo, o en la red con A y B.
    @Published public internal(set) var extras: [Extra?] = [nil, nil]
    /// Cuánto suena cada plato de la red (A, B, C, D; suman 1). Solo cuenta con algún extra en ella.
    @Published public internal(set) var net: [Double] = [1, 0, 0, 0]
    var extraSubscriptions: [Set<AnyCancellable>] = [[], []]
    /// Tiempo del último paso de la entrada automática de los fondos.
    var assistBeat: Double?
    private var subscriptions: Set<AnyCancellable> = []
    private var bSubscriptions: Set<AnyCancellable> = []
    /// Platos B desconectados que el audio aún no ha soltado.
    var leaving: [SessionController] = []

    public init(bus: DeckBus, a: SessionController) {
        self.bus = bus
        self.a = a
        homeKeyA = a.key
        // A manda: su tempo (también el de SEGUIR y el de un tema nuevo) pasa al B, que se re-warpea.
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
        // El tempo es de los dos: si se cambia desde el B (una lección de PADS, la voz), el A lo sigue.
        // Un momento después, cuando el B ya tiene el suyo puesto.
        s.$bpm.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak s] _ in
            guard let self, let s, b === s, abs(s.bpm - a.bpm) > 0.001 else { return }
            a.setBpm(s.bpm)
        }.store(in: &bSubscriptions)
        membersChanged()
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
        if !netOn { auto.setOn(false) }
        s.stopAll()
        s.auto.stop(reason: "plato B quitado")
        bus.detach(deck: 1)
        leaving.append(s)
        bSubscriptions = []
        b = nil
        homeKeyB = nil
        if keyChoice != .a { a.setKey(homeKeyA) }
        membersChanged()
        trace("platos", "plato B quitado")
    }

    // MARK: Mezcla

    /// A mano (ratón, teclas, mando): manda sobre el que se mueve solo hasta su próximo cambio.
    public func setCrossfader(_ x: Double) {
        auto.touched()
        autoSet(x)
    }

    /// Un corte que entra en ese tiempo exacto (`AutoFader`).
    func cue(_ x: Double, at beat: Double) {
        guard b != nil else { return }
        let g = Self.gains(x, curve: curve)
        var all = mix
        (all[0], all[1]) = (g.a, g.b)
        bus.cue(all, at: beat)
    }

    /// El crossfader A ↔ B, sin que cuente como movido a mano.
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

    /// Parar en cualquiera de los platos los para todos.
    public func stopBoth() {
        a.stopAll()
        b?.stopAll()
        extras.forEach { $0?.session.stopAll() }
    }

    /// Eventos de los dos mezcladores (unas 30 veces por segundo, o tras cada bloque en pruebas).
    public func pump() {
        a.pump()
        b?.pump()
        extras.forEach { $0?.session.pump() }
        tickExtras(now: a.live.beat, playing: a.transportPlaying)
        auto.tick(now: a.live.beat, playing: a.transportPlaying)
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
    /// Platos C y D, si los había, y el punto de la red. El iPad, que aún no los tiene, abre A y B.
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
