import Combine
import Foundation
import LoopGridRemote

/// Un paisaje: la foto de lo que sonaba (qué clip en cada pista), con el tempo y la tonalidad.
public struct Landscape: Codable, Sendable, Equatable, Identifiable {
    public struct Part: Codable, Sendable, Equatable {
        /// Ruta en NFC: es la identidad del clip (sigue valiendo tras ordenar por densidad).
        public var path: String
        public var name: String
        /// Ataques por tiempo, para la energía.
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
    /// Una por pista; nil = callada.
    public var parts: [Part?]
    public var bpm: Double
    public var key: String
    /// Pistas con algún efecto encendido (máscara de 8 bits).
    public var fx: Int
    /// Estrellas de AUTO (la última puesta; 0 = ninguna).
    public var stars: Int
    /// Estrella puesta a mano.
    public var favorite: Bool
    public var first: Date
    /// Veces que ha vuelto a sonar.
    public var seen: Int
    /// "mano", "auto", "sugerencia", "estrellas", "generado" o "preparado": qué lo guardó la primera vez.
    public var source: String
    /// De dónde sale, si es de los preparados: «Estribillo», «Calma»…
    public var title: String?

    var signature: [String?] { parts.map { $0?.path } }
    /// La firma por sample (no por ruta): ver `LandscapeRecorder.sampleKey`.
    var keySignature: [String?] { parts.map { $0.map { LandscapeRecorder.sampleKey($0.path) } } }
    public var trackCount: Int { parts.compactMap { $0 }.count }
    public var isBest: Bool { favorite || stars >= 4 }
    /// Estrellas para la nota: la de mano vale 5.
    var starValue: Double? { favorite ? 5 : stars > 0 ? Double(stars) : nil }
}

/// De qué paisaje a cuál se pasó, y cuántas veces.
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

// MARK: - La nota de una transición

/// Nota 0-100 de pasar del paisaje A al B, con su porqué. Mezcla lo que se calcula (tonalidad,
/// energía, cuántas pistas cambian, timbre) con la memoria (si se vivió y con qué estrellas) y,
/// si se pudo medir, el empalme de audio (último compás de A + primero de B).
public enum LandscapeScore {
    public struct Result: Sendable, Equatable {
        public var score: Int
        public var parts: [Int]
        public var facts: [Int]
    }

    /// Lo medido en el audio del empalme.
    public struct Splice: Sendable, Equatable {
        /// Salto de volumen (dB) del último compás de A al primero de B.
        public var db: Double
        /// Cambio de la parte de graves (< 150 Hz): 0,4 = un 40 % más.
        public var bass: Double
    }

    /// Pesos de tonalidad, energía, pistas, timbre e historia. El empalme, si lo hay, se lleva el 15 %.
    static let weights = [0.25, 0.20, 0.20, 0.20, 0.15]
    static let spliceWeight = 0.15

    /// Energía de un paisaje: cada pista cuenta 1 más su densidad (en escala log).
    public static func energy(_ s: Landscape) -> Double {
        s.parts.compactMap { $0 }.reduce(0) { $0 + 1 + log2(1 + max(0, $1.density ?? 1)) }
    }

    /// La energía en niveles de 0 a 10, como el «Energy Level» de Mixed In Key: 8 pistas con
    /// densidad 1 (un ataque por tiempo) son un 10.
    public static func level(_ s: Landscape) -> Double { min(10, energy(s) / 16 * 10) }

    public static func changed(_ a: Landscape, _ b: Landscape) -> Int {
        zip(a.parts, b.parts).filter { $0?.path != $1?.path }.count
    }

    public static func score(_ a: Landscape, _ b: Landscape, lived: Int, splice: Splice?,
                             features: (String) -> SampleFeatures?) -> Result {
        var facts = [Int](repeating: RemoteLandscapes.Fact.none, count: RemoteLandscapes.Fact.allCases.count)
        func set(_ f: RemoteLandscapes.Fact, _ v: Int) { facts[f.rawValue] = v }

        // Tonalidad. Sin nada tonal en uno de los dos (solo batería), no choca nada.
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

        // Energía: ni plano ni brusco. Lo bueno, subir o bajar uno o dos niveles de 10.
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

        // Pistas que cambian: una o dos, lo suave; muchas a la vez, un corte.
        let n = changed(a, b)
        let tracksTerm = [0.3, 0.95, 1, 0.85, 0.65, 0.45, 0.3, 0.2, 0.15][min(8, n)]
        set(.changed, n)

        // Timbre: en las pistas que cambian de un clip a otro, cuánto se parecen; las que siguen igual, continuidad.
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

        // Historia: vivida y estrellas.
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

    // MARK: - Empalme de audio

    /// Un clip del empalme y su ganancia en la mezcla.
    public struct Voice: @unchecked Sendable {
        public var clip: ClipBuffer
        public var gain: Float
        public init(clip: ClipBuffer, gain: Float) {
            self.clip = clip
            self.gain = gain
        }
    }

    /// Mezcla en mono el último compás de A y el primero de B (al tempo de la sesión) y compara
    /// volumen y graves. Fuera del hilo principal: son unos pocos millones de sumas.
    public static func measureSplice(a: [Voice], b: [Voice], bpm: Double, sampleRate sr: Double) -> Splice? {
        let bar = Int((4 * 60 / bpm * sr).rounded())
        guard bar > 0, !a.isEmpty, !b.isEmpty else { return nil }
        func mix(_ voices: [Voice], last: Bool) -> [Float] {
            var out = [Float](repeating: 0, count: bar)
            for v in voices {
                let c = v.clip
                // Cuántas muestras del clip por muestra de salida (varispeed si se renderizó a otro tempo).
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
            // Paso bajo de un polo a 150 Hz para los graves.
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
        // Graves: parte de la energía bajo 150 Hz, relativa (con suelo: sin graves en A, entrar un bajo cuenta mucho).
        return Splice(db: 20 * log10(mb.rms / ma.rms), bass: (mb.bass - ma.bass) / max(ma.bass, 0.05))
    }
}

// MARK: - Lo que guarda los paisajes

/// PAISAJES: conforme se compone, guarda una foto de lo que suena cuando cambia y se mantiene
/// `holdBars` compases (sin duplicar uno que ya existe), y siempre al aplicar una sugerencia y
/// al poner estrellas. Apunta también de cuál a cuál se pasó.
///
/// Vive en la sesión (`session.scapes`): vale igual en el Mac y en el iPad Autónomo. Se guarda
/// por sesión en Application Support/LoopGrid/Paisajes/<sesión>.json, no junto a la sesión: esa
/// carpeta se vigila (todo .json sale en el menú) y el iPad la copia y la pisa.
public final class LandscapeRecorder: ObservableObject {
    /// Compases que tiene que sonar algo igual para guardarlo.
    public static let holdBars = 4
    public static let maxScapes = 150
    /// Transiciones posibles (sin vivir) que se enseñan por paisaje.
    static let possiblePerScape = 2

    @Published public private(set) var scapes: [Landscape] = []
    @Published public private(set) var moves: [LandscapeMove] = []
    /// El actual: el último que sonó o el que se acaba de lanzar.
    @Published public private(set) var current: Int?
    /// Lo que suena es justo el paisaje actual.
    @Published public private(set) var sounding = false
    /// Sesión de los paisajes (nil: sin guardar en disco).
    public private(set) var name: String?
    /// Las pruebas y las capturas no escriben nada.
    public var persist = true
    /// Una canción sin paisajes los estrena hechos (`LandscapePrep.swift`), en cuanto sus clips están listos.
    public var prepares = false
    /// Con estos paisajes o más, la canción ya tiene los suyos.
    static let enoughScapes = 4
    /// Ya se prepararon una vez: si se borran, no vuelven.
    private var prepared = false
    private var prepWait = 0
    private var prepDeadline: Date?

    /// Carpeta de los paisajes. Las pruebas la cambian a una temporal.
    nonisolated(unsafe) public static var directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LoopGrid/Paisajes", isDirectory: true)

    private unowned let session: SessionController
    /// TRAVESÍA: el camino de un paisaje a otro, y quien lo toca.
    public private(set) lazy var travel = Traveler(session: session, recorder: self)
    private var subscription: AnyCancellable?
    private var nextID = 1
    /// Lo que suena ahora (rutas tal cual) y desde qué tiempo.
    private var lastSig: [String?] = Array(repeating: nil, count: SessionController.tracks)
    private var since = 0.0
    private var savedThisSig = false
    /// El último que sonó de verdad (para las transiciones). Se corta al parar el transporte.
    private var committed: Int?
    /// Tras aplicar una sugerencia, lanzar un paisaje o poner estrellas: lo siguiente que suene
    /// (distinto de `forceFrom`) se guarda sin esperar.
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

    // MARK: - Sesión

    /// Paisajes de otra sesión: guarda los de la que había y lee los de esta (`fresh`: sin leer
    /// nada, para una sesión nueva).
    public func open(_ name: String?, fresh: Bool = false) {
        flush()
        travel.reset()
        session.generator.reset()
        self.name = name
        let book = fresh ? nil : name.flatMap { Self.read(Self.url($0)) }
        scapes = book?.scapes ?? []
        moves = book?.moves ?? []
        // Una sesión nueva se llena a mano: no se le inventa nada. Con uno o dos tuyos, se añaden detrás.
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
        trace("scapes", "paisajes de la sesión", ["name": name ?? "-", "scapes": scapes.count, "moves": moves.count])
    }

    /// La misma sesión con otro nombre (guardar como): siguen los mismos paisajes.
    public func rename(_ newName: String) {
        guard newName != name else { return }
        if name == nil { open(newName); return }
        name = newName
        scheduleSave()
    }

    // MARK: - Cuándo se guarda

    /// Cada `pump()` de la sesión.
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
        // Durante una travesía no se guardan los pasos: son de paso.
        if travel.playing { savedThisSig = true; return }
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

    /// Espera a que carguen los clips y a que estén medidos (como mucho 8 s: sin medir también vale).
    private func prepareIfReady() {
        prepWait += 1
        guard prepWait % 10 == 0, !session.isBusy, name != nil, name != "Sin título" else { return }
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

    /// Prepara los paisajes de la canción y sus pasos, y los guarda. Devuelve cuántos.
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
        // `count` 0: un paso preparado, que aún no se ha tocado.
        for m in p.steps {
            guard let a = number[m.from], let b = number[m.to], a != b, !moves.contains(where: { $0.from == a && $0.to == b }) else { continue }
            moves.append(LandscapeMove(from: a, to: b, count: 0, last: Date()))
        }
        trace("scapes", "paisajes preparados", ["name": name ?? "-", "scapes": p.scapes.count, "steps": p.steps.count, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        changed()
        return p.scapes.count
    }

    /// Al aplicar una sugerencia: se guarda lo de antes (si ha sonado al menos un compás) y lo
    /// que salga de ella en cuanto suene.
    func suggestionApplied() {
        let now = session.live.beat
        if session.transportPlaying, lastSig.contains(where: { $0 != nil }), !savedThisSig, now - since >= 4 {
            save(lastSig, source: "sugerencia")
        }
        forceFrom = lastSig
        forceUntil = now + 32
        forceSource = "sugerencia"
    }

    /// Estrellas de AUTO para lo que suena: se guarda ya y se le apuntan.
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

    /// Guarda lo que suena (o cuenta una vez más el que ya existía) y la transición desde el anterior.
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
            trace("scapes", "paisaje nuevo", ["id": id, "source": source, "tracks": s.trackCount,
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
        trace("scapes", "transición", ["from": from, "to": to])
    }

    /// Por encima del tope se olvidan los más viejos que no son de los mejores.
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

    // MARK: - Órdenes

    /// `param("scape/…")`.
    public func handle(_ path: [String], value: Double) {
        let id = Int(value)
        switch path.first ?? "" {
        case "launch": launch(id)
        case "morph": morph(id)
        case "star": toggleStar(id)
        case "forget": forget(id)
        case "travel": travel.handle(path.count > 1 ? path[1] : "", value: value)
        default: trace("remote", "parámetro de paisajes sin destino", ["target": path.joined(separator: "/")])
        }
    }

    /// El mismo sample aunque cambie de carpeta o llegue del hub en FLAC: «x.wav», «…/Hub/…/x.wav»
    /// y «x.wav.flac» son el mismo. Los paisajes guardados antes del cambio siguen sirviendo.
    public static func sampleKey(_ path: String) -> String {
        var name = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        let bare = (name as NSString).deletingPathExtension
        if (name as NSString).pathExtension.lowercased() == "flac", !(bare as NSString).pathExtension.isEmpty { name = bare }
        return name.lowercased()
    }

    /// Escena de cada pista donde está ahora el clip del paisaje: -1 callada, -2 ya no está.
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

    /// Lanza el paisaje cuantizado, como una escena: sus clips y parar las demás pistas, en una sola orden.
    @discardableResult
    public func launch(_ id: Int) -> Bool {
        guard let s = scapes.first(where: { $0.id == id }) else { return false }
        return launch(s)
    }

    /// Lo mismo con uno que aún no está guardado (los generados llevan id negativo).
    @discardableResult
    func launch(_ s: Landscape) -> Bool {
        let id = s.id
        // Lanzar a mano corta la travesía (o el morphing) que estuviera sonando.
        if travel.playing { travel.stop() }
        let at = scenes(s)
        var entries: [SceneBatch.Entry] = []
        for t in 0..<SessionController.tracks {
            let sc = at[t]
            if sc >= 0, session.slot(SlotID(track: t, scene: sc)).status == .ready, let clip = session.clipBuffer(SlotID(track: t, scene: sc)) {
                // Lo que ya suena igual sigue sin cortarse.
                if session.keepsPlaying(t, sc) { continue }
                entries.append(.init(track: t, slot: sc, clip: clip))
            } else if session.playingSlot[t] != nil || (session.queuedSlot[t] ?? -1) >= 0 {
                entries.append(.init(track: t, slot: -1, clip: nil))
            }
        }
        guard at.contains(where: { $0 >= 0 }) else {
            trace("warn", "paisaje sin clips en la sesión", ["id": id])
            return false
        }
        trace("ui", "lanzar paisaje", ["id": id, "entries": entries.count])
        // Al compás de la canción: como mínimo, en el compás siguiente (4 tiempos).
        if !entries.isEmpty { session.mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries, minQuantum: 4))) }
        forceFrom = lastSig
        forceUntil = session.live.beat + 32
        forceSource = "mano"
        current = id >= 0 ? id : nil
        updateSounding()
        return true
    }

    /// Guarda uno generado, sin que haya sonado. Devuelve su número (el que ya tenía, si existe igual).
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
        trace("scapes", "paisaje generado guardado", ["id": new.id, "tracks": new.trackCount])
        changed()
        return new.id
    }

    /// MORPHING: hasta el paisaje con fundido cruzado. Si se parece a lo que suena (cambian 2 pistas
    /// o menos y la nota del paso es 75 o más), un solo fundido cruzado; si no, una TRAVESÍA con
    /// intermedios y fundido cruzado en cada paso (`Traveler.morphBars` compases por paso). Parado,
    /// sin nada sonando o con clips que ya no están: como lanzarlo.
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

    /// MORPHING: «se parece» si cambian como mucho estas pistas y la nota del paso llega a esta.
    public static let morphNearTracks = 2
    public static let morphNearScore = 75

    /// Lo que suena ahora como paisaje: el actual si suena tal cual; si no (a medias de un morphing,
    /// o algo que aún no se ha guardado), uno de paso con id negativo.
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
        trace("scapes", "estrella a mano", ["id": id, "on": scapes[i].favorite])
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

    /// Para las pruebas y las capturas: estos paisajes y transiciones en lugar de los que hay.
    public func replaceForTesting(scapes list: [Landscape], moves m: [LandscapeMove]) {
        scapes = list
        moves = m
        nextID = (list.map(\.id).max() ?? 0) + 1
        current = nil
        committed = nil
        invalidate()
        travel.scapesChanged()
    }

    /// Para las pruebas y las capturas: guarda ya lo que suena.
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

    /// Fin de una travesía: el destino pasa a ser el actual, sin apuntar una transición vivida.
    func arrived(at reached: Int?) {
        // Los generados que aún no se han guardado llevan id negativo.
        let id = reached.flatMap { $0 >= 0 ? $0 : nil }
        current = id
        committed = id
        forceFrom = nil
        lastSig = signatureNow()
        savedThisSig = true
        updateSounding()
    }

    /// La nota de pasar de un paisaje a otro con todo lo que se sabe (vividas, empalmes medidos),
    /// con los datos de los samples copiados: se puede usar fuera del hilo principal.
    /// `also`: paisajes que aún no están guardados (los generados).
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

    // MARK: - Lo que viaja al iPad

    public var remote: RemoteLandscapes {
        let list = scapes.map { s in
            RemoteLandscapes.Scape(id: s.id, number: s.id, scenes: scenes(s), stars: s.stars, favorite: s.favorite ? true : nil,
                                   bpm: s.bpm, key: s.key, fx: s.fx == 0 ? nil : s.fx,
                                   energy: Int((LandscapeScore.level(s) * 10).rounded()), title: s.title)
        }
        return RemoteLandscapes(scapes: list, links: currentLinks(), current: current, sounding: sounding, travel: travel.remote,
                                canMorph: true)
    }

    func features(_ path: String) -> SampleFeatures? { session.suggest.features(path) }

    /// Las transiciones con su nota: las vividas y, por cada paisaje, las dos mejores posibles con
    /// otro cercano (que cambien 4 pistas o menos). Se recalculan solo si algo cambia.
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
                // En el orden en que salieron.
                best.append(i < j ? link(a, b, lived: 0) : link(b, a, lived: 0))
            }
            for l in best.sorted(by: { $0.score > $1.score }).prefix(Self.possiblePerScape) {
                possible["\(min(l.a, l.b))-\(max(l.a, l.b))"] = l
            }
        }
        out += possible.values.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
        links = out
        // En las pruebas se mide en línea: la lista ya sale con el empalme.
        if measureSplices(out) { return currentLinks() }
        return out
    }

    /// El empalme de audio de cada transición, en segundo plano (o en línea en las pruebas: entonces
    /// devuelve true si ha medido algo).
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
            // Lo medido se queda en `measuring`: sin audio que medir (mudo), no se vuelve a intentar.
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

    // MARK: - Disco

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

    /// Escribe ya lo pendiente (fuera del hilo principal).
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

    /// Para las pruebas: espera a que acaben las escrituras.
    public static func waitWrites() { queue.sync {} }
}
