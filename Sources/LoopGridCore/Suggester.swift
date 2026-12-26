import Combine
import Foundation
import LoopGridRemote

/// Un camino para seguir: qué hacer, en qué pista y por qué.
public struct Suggestion: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case start = "arranca", enter = "entra", swap = "cambia", bring = "trae", drop = "quita"
    }

    public enum Action: Sendable, Equatable {
        /// Lanzar una casilla (cuantizado, como un clic).
        case launch(SlotID)
        /// Cargar un sample de la librería en una casilla vacía y lanzarlo en cuanto esté.
        case load(path: String, into: SlotID, autoPitch: Bool)
        case stop(track: Int)
    }

    public var id: Int
    public var kind: Kind
    public var track: Int
    public var title: String
    public var reason: String
    public var action: Action
    /// Identidad estable (no cambia entre refrescos): para no repetir lo ya visto.
    public var key: String
    public var score: Double
    /// El resto del porqué en trozos cortos (energía, densidad, tonalidad, tiempo, parecido, estrellas).
    public var detail: [String] = []
}

/// «LoopGrid meets Jenni.ai»: con lo que suena propone dos o tres caminos concretos (que entre
/// una pista callada, cambiar un clip por otro parecido más o menos denso, traer un sample
/// parecido de la librería a una casilla vacía, quitar una pista para respirar). Se refresca
/// al cambiar lo que suena y en cada frase de 8 compases; «¿Y ahora?» pide otros.
///
/// Todo en el hilo principal: puntuar es barato (unos miles de distancias). Lo caro (medir los
/// clips que no están en el índice, el propio índice) va en segundo plano.
public final class Suggester: ObservableObject {
    public static let maxCards = 3
    /// Una frase: 8 compases de 4 tiempos.
    public static let phraseBeats = 32.0

    @Published public private(set) var cards: [Suggestion] = []
    /// Índice de parecidos. Sin él solo se sugiere con lo que ya hay en la sesión.
    public var library: SampleLibrary? {
        didSet {
            if library !== oldValue { library?.observe { [weak self] in self?.schedule() } }
            schedule()
        }
    }

    private unowned let session: SessionController
    private var subscriptions: [AnyCancellable] = []
    private var seen: Set<String> = []
    private var nextID = 1
    /// Tarjetas de las últimas rondas: un toque sobre una que acaba de cambiar sigue valiendo.
    private var recent: [Int: Suggestion] = [:]
    private var lastPlaying: [Int?]
    /// Tiempo (en tiempos de compás) en que cambió por última vez lo que suena en cada pista.
    private var changedAt: [Double]
    private var pendingLaunch: [(track: Int, path: String, generation: Int)] = []
    private var scheduled = false
    private var lastPhrase = -1
    /// Medidas de clips de la sesión cuando no hay librería, y los que se están midiendo.
    private var local: [String: SampleFeatures] = [:]
    private var measuring: Set<String> = []
    /// Lo aprendido de las estrellas de AUTO (para decir si un clip gustó).
    private var memory: ImproMemory?
    private var memoryRead = Date.distantPast

    init(session: SessionController) {
        self.session = session
        lastPlaying = Array(repeating: nil, count: SessionController.tracks)
        changedAt = Array(repeating: 0, count: SessionController.tracks)
        subscriptions.append(session.$playingSlot.sink { [weak self] _ in self?.schedule() })
        subscriptions.append(session.$queuedSlot.sink { [weak self] _ in self?.schedule() })
        subscriptions.append(session.$slots.sink { [weak self] _ in
            DispatchQueue.main.async { self?.checkPendingLaunches() }
            self?.schedule()
        })
        subscriptions.append(session.live.$sixteenth.sink { [weak self] s in self?.tick(s) })
    }

    /// Lo que viaja al iPad.
    public var remote: RemoteSuggestions {
        RemoteSuggestions(cards: cards.map { .init(id: $0.id, kind: $0.kind.rawValue, title: $0.title, reason: $0.reason, track: $0.track,
                                                  detail: $0.detail.isEmpty ? nil : $0.detail) },
                          note: note)
    }

    public var note: String {
        guard let library else { return "solo con lo que hay en la sesión" }
        return library.entries.isEmpty ? library.status : "librería: \(library.status)"
    }

    // MARK: - Cuándo se refresca

    private func schedule() {
        guard !session.synchronous, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.scheduled = false
            self?.refresh()
        }
    }

    private func tick(_ sixteenth: Int) {
        let phrase = sixteenth / Int(Self.phraseBeats * 4)
        guard phrase != lastPhrase else { return }
        lastPhrase = phrase
        if phrase > 0 { schedule() }
    }

    /// `param("suggest/…")` desde el iPad.
    public func handle(_ path: [String], value: Double) {
        switch path.first ?? "" {
        case "apply": apply(id: Int(value))
        case "more": more()
        default: trace("remote", "parámetro de sugerencias sin destino", ["target": path.joined(separator: "/")])
        }
    }

    /// «¿Y ahora?»: lo que se ve pasa a visto y salen otras.
    public func more() {
        seen.formUnion(cards.map(\.key))
        trace("suggest", "¿y ahora?", ["seen": seen.count])
        refresh()
    }

    // MARK: - Aplicar

    @discardableResult
    public func apply(id: Int) -> Bool {
        guard let s = recent[id] else {
            trace("warn", "sugerencia que ya no existe", ["id": id])
            return false
        }
        trace("suggest", "aplicar", ["id": id, "title": s.title, "kind": s.kind.rawValue])
        session.scapes.suggestionApplied()
        switch s.action {
        case .launch(let slot):
            guard session.slot(slot).status == .ready else { return false }
            session.launch(slot)
        case .stop(let t):
            session.stopTrack(t)
        case .load(let path, let slot, let autoPitch):
            // Solo en una casilla que siga vacía: nunca se pisa nada.
            guard session.slot(slot).status == .empty else { return false }
            // Antes de cargar: si la carga acaba enseguida y la columna se ordena, la casilla ya es otra.
            let url = URL(fileURLWithPath: path)
            pendingLaunch.append((slot.track, url.path, session.slot(slot).generation + 1))
            session.load(url, into: slot, autoPitch: autoPitch)
            checkPendingLaunches()
        }
        seen.insert(s.key)
        if session.synchronous { refresh() } else { schedule() }
        return true
    }

    /// Lo traído de la librería entra en cuanto se puede tocar (cuantizado, como un clic). Se
    /// busca por ruta en su pista: con «ordenar siempre por densidad» cambia de casilla al cargar.
    private func checkPendingLaunches() {
        pendingLaunch = pendingLaunch.filter { p in
            let scene = (0..<SessionController.scenes).first { sc in
                let i = session.slot(SlotID(track: p.track, scene: sc))
                return i.path == p.path && i.generation == p.generation
            }
            guard let scene else { return false }
            switch session.slot(SlotID(track: p.track, scene: scene)).status {
            case .ready:
                session.launch(SlotID(track: p.track, scene: scene))
                return false
            case .loading: return true
            default: return false
            }
        }
    }

    // MARK: - Calcular

    public func refresh() {
        checkPendingLaunches()
        let now = session.live.beat
        let playing = effectivePlaying()
        if playing != lastPlaying {
            for t in 0..<playing.count where playing[t] != lastPlaying[t] { changedAt[t] = now }
            // Otra situación: lo visto antes vuelve a valer.
            if Set(playing.indices.filter { playing[$0] != nil }) != Set(lastPlaying.indices.filter { lastPlaying[$0] != nil }) {
                seen.removeAll()
            }
            lastPlaying = playing
        }
        measureMissing()
        let chosen = choose(candidates(playing: playing, now: now))
        var out: [Suggestion] = []
        for var s in chosen {
            if let old = cards.first(where: { $0.key == s.key }) { s.id = old.id } else { s.id = nextID; nextID += 1 }
            out.append(s)
        }
        for s in out { recent[s.id] = s }
        recent = recent.filter { $0.key >= nextID - 40 }
        guard out.map(\.id) != cards.map(\.id) || out.map(\.reason) != cards.map(\.reason) || out.map(\.detail) != cards.map(\.detail) else { return }
        cards = out
        trace("suggest", "sugerencias", ["cards": out.map { "\($0.kind.rawValue): \($0.title) — \($0.reason) [\($0.detail.joined(separator: " · "))]" }])
        // El iPad y la ventana miran la sesión: así se enteran.
        session.objectWillChange.send()
    }

    /// Lo que va a sonar: lo que está en cola manda sobre lo que suena.
    private func effectivePlaying() -> [Int?] {
        (0..<SessionController.tracks).map { t in
            if let q = session.queuedSlot[t] { return q >= 0 ? q : nil }
            return session.playingSlot[t]
        }
    }

    func features(_ path: String) -> SampleFeatures? {
        library?.entry(path) ?? local[path.precomposedStringWithCanonicalMapping]
    }

    /// Los clips de la sesión que no están en el índice se miden aparte (en segundo plano).
    public func measureMissing() {
        var todo: [SampleSource] = []
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes {
                let info = session.slot(SlotID(track: t, scene: s))
                guard info.status == .ready, let p = info.homePath, features(p) == nil else { continue }
                let src = SampleSource(path: p, track: session.mix[t].name)
                guard !measuring.contains(src.path) else { continue }
                measuring.insert(src.path)
                todo.append(src)
            }
        }
        guard !todo.isEmpty else { return }
        let store: ([SampleFeatures]) -> Void = { [weak self] list in
            guard let self else { return }
            for f in list {
                local[f.path] = f
                library?.remember(f)
            }
        }
        if session.synchronous {
            store(todo.compactMap { try? FeatureExtractor.extract($0) })
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = todo.compactMap { try? FeatureExtractor.extract($0) }
            DispatchQueue.main.async {
                store(list)
                self?.schedule()
                self?.session.objectWillChange.send()
            }
        }
    }

    // MARK: - Candidatos

    struct Clip {
        var scene: Int
        var name: String
        var path: String
        var density: Double?
        var features: SampleFeatures?
    }

    func trackName(_ t: Int) -> String {
        let n = session.mix[t].name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty || Int(n) != nil ? "la pista \(t + 1)" : n
    }

    func role(_ t: Int, clips: [Clip]) -> SampleRole {
        if let r = SampleRole.from(text: session.mix[t].name) { return r }
        var count: [SampleRole: Int] = [:]
        for c in clips { count[c.features?.role ?? SampleRole.guess(track: nil, path: c.path), default: 0] += 1 }
        return count.filter { $0.key != .otro }.max { $0.value < $1.value }?.key ?? .otro
    }

    static func num(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }

    static func logRatio(_ a: Double, _ b: Double) -> Double { abs(log2((a + 0.25) / (b + 0.25))) }

    /// Cuánto hace falta una pista de este tipo con lo que suena, y por qué.
    static func need(_ r: SampleRole, playing: [SampleRole]) -> (Double, String) {
        let set = Set(playing)
        let rhythm = !set.isDisjoint(with: [.bateria, .percusion, .instrumental])
        let melodic = !set.isDisjoint(with: [.teclas, .guitarra, .sinte, .pad, .resto, .instrumento, .instrumental])
        if playing.isEmpty {
            switch r {
            case .bateria: return (1.0, "Para empezar, el ritmo")
            case .instrumental: return (0.6, "Para empezar, la base entera")
            case .bajo: return (0.55, "Para empezar, el bajo solo")
            default: return (0.4, "Para empezar con algo suave")
            }
        }
        var v: (Double, String)
        switch r {
        case .bateria:
            v = rhythm ? (0.3, "Otra batería para engordar el ritmo") : (0.95, "Falta ritmo: no suena ninguna batería")
        case .percusion:
            v = rhythm ? (0.5, "Percusión encima del ritmo") : (0.6, "Falta ritmo")
        case .bajo:
            v = set.contains(.bajo) ? (0.25, "Otro bajo") : rhythm ? (0.9, "Falta el bajo y el ritmo ya está") : (0.6, "Falta el bajo")
        case .voz:
            v = set.contains(.voz) ? (0.3, "Otra voz encima")
                : playing.count >= 2 ? (0.75, "La base ya está montada: es el momento de la voz") : (0.4, "Una voz encima")
        case .teclas, .guitarra, .sinte, .pad, .resto, .instrumento:
            v = melodic ? (0.45, "Otra capa melódica") : (0.65, "Falta armonía: no suena nada melódico")
        case .instrumental:
            v = (0.3, "La base entera de la canción")
        case .otro:
            v = (0.35, "Esta pista está callada")
        }
        if playing.count >= 5 { v.0 -= 0.3 }
        return v
    }

    // MARK: - El porqué, en llano

    /// Estrellas medias de un clip en las impros (lo aprendido de AUTO). Se relee como mucho cada 10 s.
    func clipStars(_ name: String) -> Double? {
        if memory == nil || Date().timeIntervalSince(memoryRead) > 10 {
            memory = ImproMemory.load()
            memoryRead = Date()
        }
        guard let s = memory?.clips[ImproMemory.key(name)], s.count > 0 else { return nil }
        return s.mean
    }

    static func starsText(_ v: Double) -> String {
        let n = num(v)
        return v >= 3.5 ? "tiene \(n)★ en tus impros" : v <= 2.5 ? "solo \(n)★ en tus impros: no te gustó mucho" : "\(n)★ en tus impros"
    }

    /// «Energía: de 3 a 4 pistas, sube».
    static func energyText(_ from: Int, _ to: Int) -> String {
        if from == 0 { return "Energía: arranca de cero" }
        let word = to > from ? (to - from == 1 ? "sube un poco" : "sube") : to < from ? "baja" : "igual"
        return "Energía: de \(from) a \(to) pista\(to == 1 ? "" : "s"), \(word)"
    }

    /// Tonalidad de un clip de la sesión tal como sonará: en la de la sesión o transpuesto.
    func keyText(_ t: Int, scene: Int) -> String? {
        let info = session.slot(SlotID(track: t, scene: scene))
        guard let plan = info.plan, plan.kind == .loop, info.autoPitch, let k = info.analysis?.key, k.confidence != "baja" else { return nil }
        if plan.semitones == 0 { return "en \(session.key.short), la tonalidad de la sesión" }
        return "de \(k.key.short), transpuesto \(plan.semitones > 0 ? "+" : "")\(plan.semitones) a \(session.key.short)"
    }

    /// Parecido con lo que suena (sin contar su propia pista).
    func likeness(_ f: SampleFeatures?, track: Int, playing: [(Int, Clip)]) -> String? {
        guard let f else { return nil }
        let near = playing.filter { $0.0 != track }.compactMap { p -> (Double, String)? in
            p.1.features.map { (Similarity.terms(f, $0).timbre, p.1.name) }
        }.min { $0.0 < $1.0 }
        guard let near else { return nil }
        if near.0 < 0.5 { return "timbre muy cercano a «\(near.1)»: empasta" }
        if near.0 > 1.2 { return "otro color: contrasta con lo que suena" }
        return nil
    }

    func candidates(playing: [Int?], now: Double) -> [Suggestion] {
        var out: [Suggestion] = []
        let tracks = SessionController.tracks
        var columns: [[Clip]] = []
        var empties: [[Int]] = []
        var inSession = Set<String>()
        for t in 0..<tracks {
            var col: [Clip] = []
            var empty: [Int] = []
            for s in 0..<SessionController.scenes {
                let info = session.slot(SlotID(track: t, scene: s))
                for p in [info.path, info.homePath] { if let p { inSession.insert(p.precomposedStringWithCanonicalMapping) } }
                if info.status == .empty { empty.append(s) }
                guard info.status == .ready, let p = info.homePath else { continue }
                let f = features(p)
                col.append(Clip(scene: s, name: SlotInfo.displayName(info.name), path: p,
                                density: f?.density ?? info.analysis?.onsetsPerBeat, features: f))
            }
            columns.append(col)
            empties.append(empty)
        }
        let roles = (0..<tracks).map { role($0, clips: columns[$0]) }
        let playingTracks = (0..<tracks).filter { playing[$0] != nil }
        let playingRoles = playingTracks.map { roles[$0] }
        let count = playingTracks.count
        func current(_ t: Int) -> Clip? { playing[t].flatMap { s in columns[t].first { $0.scene == s } } }
        let sounding = playingTracks.compactMap { t in current(t).map { (t, $0) } }
        let densities = playingTracks.compactMap { current($0)?.density }.sorted()
        let median = densities.isEmpty ? nil : densities[densities.count / 2]
        func phrases(_ t: Int) -> Double { max(0, now - changedAt[t]) / Self.phraseBeats }
        // Cuánto lleva lo que suena sin ningún cambio, en compases.
        let stillBars = count == 0 ? 0 : Int(max(0, now - (playingTracks.map { changedAt[$0] }.max() ?? now)) / 4)
        let stillText: String? = stillBars >= 8 ? "lo que suena lleva \(stillBars) compases sin cambiar" : nil
        func starsBonus(_ name: String) -> (Double, String?) {
            guard let v = clipStars(name) else { return (0, nil) }
            return (0.05 * (v - 3), Self.starsText(v))
        }

        // Que entre una pista callada (o arrancar, si no suena nada).
        for t in 0..<tracks where playing[t] == nil && !columns[t].isEmpty {
            let (need, why) = Self.need(roles[t], playing: playingRoles)
            let clip: Clip
            var detail: [String] = [Self.energyText(count, count + 1)]
            if let median {
                clip = columns[t].min { a, b in
                    Self.logRatio(a.density ?? median, median) < Self.logRatio(b.density ?? median, median)
                }!
                if let d = clip.density {
                    let r = d / max(median, 0.05)
                    detail.append(r > 1.4 ? "más denso que lo que suena (\(Self.num(d)) ataques por tiempo, la media \(Self.num(median))): empuja"
                                  : r < 0.7 ? "menos denso que lo que suena (\(Self.num(d)) ataques por tiempo): entra sin estorbar"
                                  : "va a la par de lo que suena (\(Self.num(d)) ataques por tiempo)")
                }
            } else {
                clip = columns[t].min { ($0.density ?? 99) < ($1.density ?? 99) }!
                if let d = clip.density { detail.append("es el menos denso de la pista (\(Self.num(d)) ataques por tiempo): entra suave") }
            }
            if let k = keyText(t, scene: clip.scene) { detail.append(k) }
            if let l = likeness(clip.features, track: t, playing: sounding) { detail.append(l) }
            if count > 0, phrases(t) >= 1 { detail.append("\(trackName(t)) lleva \(Int(phrases(t))) frase\(Int(phrases(t)) == 1 ? "" : "s") callada") }
            if let s = stillText { detail.append(s) }
            let (bonus, starsWhy) = starsBonus(clip.name)
            if let starsWhy { detail.append(starsWhy) }
            let score = need + min(0.3, 0.1 * (count == 0 ? 0 : phrases(t))) + bonus
            let kind: Suggestion.Kind = count == 0 ? .start : .enter
            let title = count == 0 ? "Arranca con «\(clip.name)» en \(trackName(t))" : "Entra «\(clip.name)» en \(trackName(t))"
            out.append(Suggestion(id: 0, kind: kind, track: t, title: title, reason: why + ".",
                                  action: .launch(SlotID(track: t, scene: clip.scene)),
                                  key: "entra:\(t):\(clip.scene)", score: score, detail: detail))
        }

        // Cambiar lo que suena por otro clip de la pista: parecido, pero más o menos denso.
        for t in playingTracks {
            guard let cur = current(t), let dc = cur.density else { continue }
            let others = columns[t].filter { $0.scene != cur.scene && $0.density != nil }
            func dist(_ c: Clip) -> Double {
                if let a = cur.features, let b = c.features { return Similarity.distance(a, b) }
                return 1 + Self.logRatio(c.density!, dc)
            }
            let stale = phrases(t)
            for denser in [true, false] {
                let pool = others.filter { denser ? $0.density! > dc * 1.2 + 0.05 : $0.density! < dc / 1.2 - 0.05 }
                guard let best = pool.min(by: { dist($0) < dist($1) }) else { continue }
                let d = dist(best)
                var score = 0.45 + min(0.35, 0.12 * stale) - 0.08 * min(d, 3)
                if denser && count <= 2 { score += 0.1 }
                if !denser && count >= 5 { score += 0.1 }
                let reason: String
                if stale >= 2 {
                    reason = "«\(cur.name)» lleva \(Int(stale)) frases igual: \(denser ? "un clip más denso" : "uno más calmado") de la misma pista la refresca sin tocar lo demás."
                } else if denser {
                    reason = count <= 2 ? "Suena poco: la misma pista, más densa, empuja sin meter otra." : "Para subir un punto sin cambiar de color: la misma pista, más densa."
                } else {
                    reason = count >= 5 ? "Suenan \(count) pistas: la misma, más calmada, deja sitio." : "Para aflojar sin quitar nada: la misma pista, más calmada."
                }
                var detail = ["\(denser ? "Más" : "Menos") densa que la que suena (\(Self.num(best.density!)) frente a \(Self.num(dc)) ataques por tiempo); la energía \(denser ? "sube" : "baja") un poco"]
                if let a = cur.features, let b = best.features {
                    let tt = Similarity.terms(a, b)
                    if tt.timbre < 0.35 { detail.append("timbre casi igual al de «\(cur.name)»") }
                    else if tt.timbre < 0.7 { detail.append("timbre parecido al de «\(cur.name)»") }
                    else { detail.append("cambia el color de la pista") }
                }
                if let k = keyText(t, scene: best.scene) { detail.append(k) }
                if let s = stillText { detail.append(s) }
                let (bonus, starsWhy) = starsBonus(best.name)
                if let starsWhy { detail.append(starsWhy) }
                score += bonus
                out.append(Suggestion(id: 0, kind: .swap, track: t, title: "Cambia \(trackName(t)) por «\(best.name)»",
                                      reason: reason, action: .launch(SlotID(track: t, scene: best.scene)),
                                      key: "cambia:\(t):\(best.scene)", score: score, detail: detail))
            }
        }

        // Traer de la librería un sample parecido a una casilla vacía.
        if let library, !library.entries.isEmpty {
            let key = session.key, bpm = session.bpm
            for t in 0..<tracks where roles[t] != .otro {
                guard let target = empties[t].first else { continue }
                let reference = current(t)?.features ?? columns[t].first { $0.features != nil }?.features
                let role = roles[t]
                var pool: [(Double, SampleFeatures)] = []
                // Primero lo que casi no hay que estirar ni transponer; si no hay nada, se abre la
                // mano (LoopGrid lo transpone igual) pagando la diferencia.
                for strict in [true, false] where pool.isEmpty {
                    for e in library.entries where e.role == role && e.kind == .loop && !inSession.contains(e.path) {
                        var cost = strict ? 0.0 : 0.5
                        if let b = e.bpm {
                            let r = Similarity.tempoRelation(bpm, b)
                            guard strict ? r.stretch > 0.8 && r.stretch < 1.25 : r.stretch > 0.7 && r.stretch < 1.43 else { continue }
                            cost += r.cost * 0.3
                        }
                        if e.tonal {
                            let rel = Similarity.keyRelation(key, e.musicalKey)
                            guard rel.compatible || !strict else { continue }
                            cost += rel.penalty
                        }
                        pool.append(((reference.map { Similarity.distance($0, e) } ?? 0) + cost, e))
                    }
                }
                pool.sort { $0.0 < $1.0 }
                var offered = 0
                for (d, e) in pool where offered < 3 {
                    guard SampleIndex.isLocal(e.path) else { continue }
                    offered += 1
                    var why: [String] = []
                    if let reference { why = Array(Similarity.reasons(reference, e).filter { !$0.hasPrefix("también") }.prefix(3)) }
                    else {
                        if e.tonal, let k = e.key {
                            why.append(Similarity.keyRelation(key, e.musicalKey).compatible
                                       ? "en \(k), que casa con \(key.short)" : "en \(k), se transpone a \(key.short)")
                        }
                        if let b = e.bpm { why.append("a \(Int(b.rounded())) BPM") }
                    }
                    let n = columns[t].count
                    let reason = n <= 2 ? "En \(trackName(t)) hay \(n == 0 ? "nada" : n == 1 ? "un solo clip" : "solo dos clips"): uno nuevo de la librería da donde elegir."
                        : reference == nil ? "Algo nuevo para \(trackName(t)), de la librería." : "Un sample nuevo de la librería, parecido al de \(trackName(t))."
                    var detail = ["De «\(e.group)»" + (why.isEmpty ? "" : ": " + why.joined(separator: ", "))]
                    if playing[t] != nil { detail.append("entra en lugar del que suena; la energía casi no cambia") }
                    else { detail.append(Self.energyText(count, count + 1)) }
                    if let s = stillText { detail.append(s) }
                    detail.append("va a la casilla \(target + 1), que está vacía")
                    var score = 0.5 + (playing[t] != nil ? 0.1 : 0) - 0.06 * min(d, 4) - 0.05 * Double(offered - 1)
                    if columns[t].count <= 2 { score += 0.1 }
                    out.append(Suggestion(id: 0, kind: .bring, track: t,
                                          title: "Trae «\(SlotInfo.displayName(e.name))» a \(trackName(t))", reason: reason,
                                          action: .load(path: e.path, into: SlotID(track: t, scene: target), autoPitch: !role.percussive),
                                          key: "trae:\(t):\(e.path)", score: score, detail: detail))
                }
            }
        }

        // Quitar una pista: la mezcla respira.
        if count >= 4 {
            let densest = playingTracks.max { (current($0)?.density ?? 0) < (current($1)?.density ?? 0) }
            let bassiest = playingTracks.max { (current($0)?.features?.bass ?? 0) < (current($1)?.features?.bass ?? 0) }
            for t in playingTracks {
                let stale = phrases(t)
                var score = 0.25 + 0.06 * Double(count) + min(0.25, 0.08 * stale)
                let reason: String
                if roles[t] == .bateria {
                    score += 0.1
                    reason = "Suenan \(count) pistas: un break sin batería y vuelve con más fuerza."
                } else if stale >= 1 {
                    reason = "Suenan \(count) pistas y esta lleva \(Int(stale)) frase\(Int(stale) == 1 ? "" : "s") igual: deja respirar."
                } else {
                    reason = "Suenan \(count) pistas: deja respirar la mezcla."
                }
                var detail = [Self.energyText(count, count - 1)]
                if t == densest, let d = current(t)?.density { detail.append("es la más densa de lo que suena (\(Self.num(d)) ataques por tiempo)") }
                if t == bassiest, (current(t)?.features?.bass ?? 0) > 0.3 { detail.append("es la que más graves mete: limpia el fondo") }
                if let s = stillText { detail.append(s) }
                if let name = current(t)?.name, let v = clipStars(name) {
                    detail.append(Self.starsText(v))
                    score -= 0.05 * (v - 3)
                }
                out.append(Suggestion(id: 0, kind: .drop, track: t, title: "Quita \(trackName(t)) un rato", reason: reason,
                                      action: .stop(track: t), key: "quita:\(t)", score: score, detail: detail))
            }
        }
        return out
    }

    /// Las mejores, de tipos y pistas distintas mientras se pueda, sin repetir lo ya visto.
    func choose(_ all: [Suggestion]) -> [Suggestion] {
        let sorted = all.sorted { $0.score > $1.score || $0.score == $1.score && $0.key < $1.key }
        func pick(_ pool: [Suggestion]) -> [Suggestion] {
            var out: [Suggestion] = []
            var kinds = Set<String>(), tracks = Set<Int>()
            for pass in 0..<3 {
                for s in pool where out.count < Self.maxCards && !out.contains(where: { $0.key == s.key }) {
                    if pass == 0 && (kinds.contains(s.kind.rawValue) || tracks.contains(s.track)) { continue }
                    if pass == 1 && tracks.contains(s.track) { continue }
                    out.append(s)
                    kinds.insert(s.kind.rawValue)
                    tracks.insert(s.track)
                }
            }
            return out.sorted { $0.score > $1.score }
        }
        let need = min(2, sorted.count)
        var out = pick(sorted.filter { !seen.contains($0.key) })
        if out.count < need {
            // Ya se ha visto casi todo: nueva vuelta. Se completa primero con lo que no está a la
            // vista ahora y, si no queda otra, con lo de ahora.
            seen.removeAll()
            let current = Set(cards.map(\.key))
            let rest = sorted.filter { s in !out.contains { $0.key == s.key } }
            for s in rest.filter({ !current.contains($0.key) }) + rest.filter({ current.contains($0.key) }) where out.count < Self.maxCards {
                out.append(s)
            }
        }
        return out
    }
}
