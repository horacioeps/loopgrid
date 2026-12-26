import Combine
import Foundation

/// GENERAR: paisajes inventados con los clips de la sesión (por tipo y con nota mínima) y los mejores
/// caminos entre paisajes, listos para tocarse con morphing. No guarda nada solo: los que gustan se
/// guardan a mano, o solos si suenan cuatro compases, como cualquier otro.
public final class LandscapeGenerator: ObservableObject {
    public enum Kind: String, CaseIterable, Sendable {
        case all, calm, groove, melodic, voice, full

        public var title: String {
            switch self {
            case .all: return "Todos"
            case .calm: return "Calma"
            case .groove: return "Groove"
            case .melodic: return "Melódico"
            case .voice: return "Con voz"
            case .full: return "Lleno"
            }
        }

        public var help: String {
            switch self {
            case .all: return "De todos los tipos"
            case .calm: return "Dos o tres pistas poco densas, sin batería"
            case .groove: return "Batería y bajo, con una o dos pistas más"
            case .melodic: return "Sin batería: armonía y melodía"
            case .voice: return "La voz delante, con poco debajo"
            case .full: return "Casi todas las pistas"
            }
        }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public var scape: Landscape
        public var kind: Kind
        /// Lo bien que casan sus clips entre sí, 0-100.
        public var score: Int
        public var why: String
        public var id: Int { scape.id }
    }

    /// Un camino: paisajes en orden y la nota de cada paso.
    public struct Route: Identifiable, Equatable, Sendable {
        public var id: Int
        public var title: String
        public var path: [Landscape]
        /// `scores[i]`: de `path[i]` a `path[i+1]`.
        public var scores: [Int]
        public var worst: Int { scores.min() ?? 0 }
    }

    @Published public private(set) var items: [Item] = []
    @Published public private(set) var routes: [Route] = []
    @Published public private(set) var kind = Kind.all
    /// Solo se enseñan los de esta nota o más.
    @Published public var minScore = 60

    public var visible: [Item] { items.filter { $0.score >= minScore } }

    private unowned let session: SessionController
    private var subscription: AnyCancellable?
    private var nextID = -200_000
    /// Pruebas: semilla fija.
    public var seed: UInt64?

    static let wanted = 12

    init(session: SessionController) {
        self.session = session
        subscription = objectWillChange.sink { [unowned session] _ in session.objectWillChange.send() }
    }

    // MARK: - Un clip, visto por el generador

    struct Clip {
        var track: Int
        var part: Landscape.Part
        var role: Improviser.Role
        var density: Double
        /// Parte de su energía en graves.
        var bass: Double
        /// 0-1: cuánto cae en la escala de la sesión, tal como suena ahora. nil: sin notas (percusión).
        var fit: Double?
        var key: String
    }

    private func clips() -> [[Clip]] {
        let roles = Improviser(session: session, seed: 1)
        return (0..<SessionController.tracks).map { t in
            (0..<SessionController.scenes).compactMap { s in
                let id = SlotID(track: t, scene: s), info = session.slot(id)
                guard info.status == .ready, info.plan?.kind == .loop, let p = info.homePath else { return nil }
                let path = p.precomposedStringWithCanonicalMapping
                let f = session.suggest.features(path)
                let d = info.analysis?.onsetsPerBeat ?? f?.density ?? 1
                return Clip(track: t, part: .init(path: path, name: SlotInfo.displayName(info.name), density: d), role: roles.role(t),
                            density: d, bass: f?.bass ?? 0, fit: session.degreeFit(id, degree: info.degree).map { Double($0) / 100 },
                            key: ImproMemory.key(info.name))
            }
        }
    }

    // MARK: - Nota

    /// Cuánto casan los clips: todos en la escala, un solo grave que mande, la densidad que pide el
    /// tipo y las estrellas de sus parejas.
    static func rate(_ set: [Clip], kind: Kind, memory: ImproMemory) -> (score: Int, why: String) {
        var why: [String] = []
        let fits = set.compactMap(\.fit)
        let tonal = fits.isEmpty ? 0.9 : max(0, min(1, (fits.reduce(0, +) / Double(fits.count) - 0.5) / 0.45))
        why.append(fits.isEmpty ? "sin notas que choquen" : "\(Int((fits.reduce(0, +) / Double(fits.count) * 100).rounded())) % en la escala")
        let heavy = set.filter { $0.bass > 0.5 }.count
        let low = heavy <= 1 ? 1.0 : heavy == 2 ? 0.55 : 0.2
        if heavy > 1 { why.append("\(heavy) clips con muchos graves") }
        let mean = set.map { log2(1 + max(0, $0.density)) }.reduce(0, +) / Double(max(1, set.count))
        let target: Double
        switch kind {
        case .calm: target = 0.7
        case .melodic, .voice: target = 1.1
        case .groove, .all: target = 1.5
        case .full: target = 1.7
        }
        let dens = max(0, 1 - abs(mean - target) / 1.6)
        why.append(mean < 1 ? "poco denso" : mean < 1.8 ? "densidad media" : "denso")
        var w = 1.0, rated = 0
        for (i, a) in set.enumerated() {
            for b in set[(i + 1)...] {
                let v = memory.pairWeight(a.key, b.key)
                if v != 1 { rated += 1 }
                w *= v
            }
        }
        let taste = max(0, min(1, 0.6 + 0.4 * log2(max(0.1, w)) / 1.5))
        if rated > 0 { why.append(w > 1 ? "parejas con buenas estrellas" : "parejas con pocas estrellas") }
        let total = 0.40 * tonal + 0.25 * low + 0.20 * dens + 0.15 * taste
        return (Int((total * 100).rounded()), why.joined(separator: " · "))
    }

    // MARK: - Generar

    public func generate(_ k: Kind) {
        kind = k
        let all = clips(), memory = session.auto.learning ? ImproMemory.load() : ImproMemory()
        var rng = seed ?? UInt64.random(in: 1...UInt64.max >> 1)
        func random() -> Double {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return Double(rng >> 11) / Double(1 << 53)
        }
        let kinds = k == .all ? Kind.allCases.filter { $0 != .all } : [k]
        let quota = (Self.wanted + kinds.count - 1) / kinds.count
        var out: [Item] = [], used = Set<String>()
        for kd in kinds {
            var found: [String: (set: [Clip], score: Int, why: String)] = [:]
            for _ in 0..<1500 {
                guard let set = Self.draw(kd, all, random) else { break }
                let sig = set.map(\.part.path).joined(separator: "|")
                // El mismo conjunto puede salir en dos tipos: se queda en el primero.
                if found[sig] == nil, !used.contains(sig) { let r = Self.rate(set, kind: kd, memory: memory); found[sig] = (set, r.score, r.why) }
            }
            // De mejor a peor, y que no sean casi el mismo: al menos dos clips distintos.
            var chosen: [(set: [Clip], score: Int, why: String)] = []
            for f in found.sorted(by: { ($1.value.score, $0.key) < ($0.value.score, $1.key) }).map(\.value) {
                let mine = Set(f.set.map(\.part.path))
                let other = chosen.allSatisfy { mine.symmetricDifference($0.set.map(\.part.path)).count >= min(3, f.set.count) }
                if other { chosen.append(f) }
                if chosen.count == quota { break }
            }
            for c in chosen {
                used.insert(c.set.map(\.part.path).joined(separator: "|"))
                var parts = [Landscape.Part?](repeating: nil, count: SessionController.tracks)
                for x in c.set { parts[x.track] = x.part }
                nextID -= 1
                out.append(Item(scape: Landscape(id: nextID, parts: parts, bpm: session.bpm, key: session.key.short, fx: 0, stars: 0,
                                                 favorite: false, first: Date(), seen: 0, source: "generado"),
                                kind: kd, score: c.score, why: c.why))
            }
        }
        items = Array(out.sorted { ($1.score, $0.id) < ($0.score, $1.id) }.prefix(Self.wanted))
        trace("scapes", "paisajes generados", ["kind": k.rawValue, "count": items.count, "best": items.first?.score ?? -1])
        findRoutes()
    }

    /// Una combinación al azar de ese tipo; nil si la sesión no tiene con qué.
    private static func draw(_ kind: Kind, _ all: [[Clip]], _ random: () -> Double) -> [Clip]? {
        let tracks = all.indices.filter { !all[$0].isEmpty }
        func of(_ r: Improviser.Role) -> [Int] { tracks.filter { all[$0][0].role == r } }
        func some(_ from: [Int], _ n: Int) -> [Int] {
            var pool = from, out: [Int] = []
            while out.count < n, !pool.isEmpty { out.append(pool.remove(at: min(pool.count - 1, Int(random() * Double(pool.count))))) }
            return out
        }
        let drums = of(.drums), bass = of(.bass), voice = of(.voice), mel = of(.melodic)
        var chosen: [Int]
        switch kind {
        case .calm:
            chosen = some(mel + bass + voice, random() < 0.5 ? 2 : 3)
        case .groove:
            guard !drums.isEmpty else { return nil }
            chosen = some(drums, 1) + some(bass, 1) + some(mel + voice, random() < 0.5 ? 1 : 2)
        case .melodic:
            chosen = some(mel, random() < 0.5 ? 2 : 3) + some(bass, random() < 0.6 ? 1 : 0)
        case .voice:
            guard !voice.isEmpty else { return nil }
            chosen = some(voice, 1) + some(mel + bass + drums, random() < 0.5 ? 1 : 2)
        case .full, .all:
            chosen = some(tracks, max(2, tracks.count - (random() < 0.5 ? 1 : 0)))
        }
        chosen = Array(Set(chosen)).sorted()
        guard chosen.count >= 2 else { return nil }
        return chosen.map { t in
            var c = all[t]
            // La calma tira a los clips menos densos de cada pista.
            if kind == .calm { c = Array(c.sorted { $0.density < $1.density }.prefix(max(1, (c.count + 1) / 2))) }
            return c[min(c.count - 1, Int(random() * Double(c.count)))]
        }
    }

    // MARK: - Caminos

    /// Los mejores caminos de cuatro paisajes entre los generados que se ven y los guardados mejores:
    /// uno que sube de energía, uno que sube y baja y uno que baja. Manda la peor transición.
    public func findRoutes(steps: Int = 4) {
        let saved = session.scapes.scapes.filter { !session.scapes.scenes($0).contains(-2) }
            .sorted { ($0.isBest ? 0 : 1, -$0.id) < ($1.isBest ? 0 : 1, -$1.id) }.prefix(10)
        var pool = Array(saved), seen = Set(saved.map(\.signature))
        for i in visible where seen.insert(i.scape.signature).inserted { pool.append(i.scape) }
        let n = pool.count
        guard n >= 3 else { routes = []; return }
        let score = session.scapes.scorer(also: pool)
        var s = Array(repeating: Array(repeating: 0, count: n), count: n)
        for i in 0..<n { for j in 0..<n where i != j { s[i][j] = score(pool[i], pool[j]) } }
        let level = pool.map { LandscapeScore.level($0) }
        let shapes: [(String, (Int, Double, Double) -> Bool)] = [
            ("Subida", { _, a, b in b > a + 0.1 }),
            ("Arco", { i, a, b in i <= steps / 2 ? b > a + 0.1 : b < a - 0.1 }),
            ("Bajada", { _, a, b in b < a - 0.1 }),
        ]
        var out: [Route] = []
        for (title, ok) in shapes {
            // Haz de 60 caminos a medias: con 22 paisajes y 4 pasos, de sobra.
            var beam = (0..<n).map { (path: [$0], scores: [Int]()) }
            for i in 1..<min(steps, n) {
                var next: [(path: [Int], scores: [Int])] = []
                for b in beam {
                    let u = b.path[b.path.count - 1]
                    for v in 0..<n where !b.path.contains(v) && ok(i, level[u], level[v]) { next.append((b.path + [v], b.scores + [s[u][v]])) }
                }
                guard !next.isEmpty else { break }
                func value(_ x: (path: [Int], scores: [Int])) -> Double {
                    Double(x.scores.min() ?? 0) + Double(x.scores.reduce(0, +)) / Double(max(1, x.scores.count)) / 4
                }
                beam = Array(next.sorted { value($0) != value($1) ? value($0) > value($1) : $0.path.lexicographicallyPrecedes($1.path) }.prefix(60))
            }
            guard let best = beam.first, best.path.count >= 3 else { continue }
            out.append(Route(id: out.count, title: title, path: best.path.map { pool[$0] }, scores: best.scores))
        }
        routes = out
    }

    // MARK: - Tocar y guardar

    @discardableResult
    public func launch(_ item: Item) -> Bool { session.scapes.launch(item.scape) }

    @discardableResult
    public func save(_ item: Item) -> Int {
        let id = session.scapes.adopt(item.scape)
        items.removeAll { $0.id == item.id }
        return id
    }

    /// Compases por paso al tocar un camino.
    @Published public var routeBars = 8

    /// El camino entero con morphing: cada paisaje se funde con el siguiente.
    @discardableResult
    public func play(_ r: Route) -> Bool {
        let barrier = (r.scores.firstIndex(of: r.worst) ?? 0) + 1
        return session.scapes.travel.morph(result: .init(path: r.path, scores: [-1] + r.scores, direct: r.worst, barrier: barrier, nodes: r.path.count), bars: routeBars)
    }

    /// `param("scape/generate")`: el número de tipo.
    func handle(_ value: Double) {
        let i = Int(value)
        if Kind.allCases.indices.contains(i) { generate(Kind.allCases[i]) }
    }

    /// Otra sesión: lo generado con la anterior ya no vale.
    public func reset() {
        items = []
        routes = []
    }
}
