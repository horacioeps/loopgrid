import Foundation

/// Distancia entre dos samples, pensada para LoopGrid: como todo se estira y se transpone al
/// tempo y la tonalidad de la sesión, el tempo a la mitad o al doble no cuenta, y la
/// tonalidad pesa poco si es la misma escala (relativa) o una vecina (quinta o cuarta).
public enum Similarity {
    public struct Weights: Sendable {
        public var timbre = 1.0
        public var brightness = 0.5
        public var bass = 0.6
        public var density = 0.6
        public var level = 0.2
        public var tonalness = 0.5
        public var flatness = 0.5
        public var tempo = 0.3
        public var key = 0.5
        public var role = 1.5
        public var length = 0.15
        public init() {}
    }

    public static var weights = Weights()

    /// Cada término vale ~1 cuando la diferencia ya se nota.
    public struct Terms: Sendable {
        public var timbre = 0.0, brightness = 0.0, bass = 0.0, density = 0.0, level = 0.0, tonalness = 0.0, flatness = 0.0
        public var tempo = 0.0, key = 0.0, role = 0.0, length = 0.0

        public func total(_ w: Weights, audioOnly: Bool) -> Double {
            var d = w.timbre * timbre + w.brightness * brightness + w.bass * bass + w.density * density + w.level * level
                + w.tonalness * tonalness + w.flatness * flatness
            if !audioOnly { d += w.tempo * tempo + w.key * key + w.role * role + w.length * length }
            return d
        }
    }

    // MARK: - Tonalidad y tempo

    public enum KeyRelation: Equatable, Sendable {
        /// Uno de los dos no tiene tonalidad fiable (batería, ruido): da igual.
        case atonal
        case same
        /// La misma escala: C y Am.
        case relative
        /// Vecinas en el círculo de quintas (también la cuarta), o la relativa de una vecina.
        case fifth
        /// Otra: LoopGrid la transpone esos semitonos.
        case other(Int)

        public var penalty: Double {
            switch self {
            case .atonal, .same, .relative: return 0
            case .fifth: return 0.3
            case .other(let st): return 0.6 + 0.4 * Double(abs(st)) / 6
            }
        }

        public var compatible: Bool { penalty < 0.5 }
    }

    public static func keyRelation(_ a: MusicalKey?, _ b: MusicalKey?) -> KeyRelation {
        guard let a, let b else { return .atonal }
        if a == b { return .same }
        // Tónica mayor equivalente: Am → C.
        let ma = a.mode == .minor ? (a.tonic + 3) % 12 : a.tonic
        let mb = b.mode == .minor ? (b.tonic + 3) % 12 : b.tonic
        if ma == mb { return .relative }
        let d = ((mb - ma) % 12 + 12) % 12
        if d == 5 || d == 7 { return .fifth }
        return .other(shortestShift(mb - ma))
    }

    static func keyRelation(_ a: SampleFeatures, _ b: SampleFeatures) -> KeyRelation {
        guard a.tonal, b.tonal else { return .atonal }
        return keyRelation(a.musicalKey, b.musicalKey)
    }

    /// `factor` 1, 2 o 0,5 (doble o mitad) y lo que queda por estirar después (`stretch`, 1 = nada).
    public struct TempoRelation: Sendable {
        public var factor: Double
        public var stretch: Double
        public var cost: Double { abs(log2(stretch)) / log2(1.15) }
    }

    /// Cómo cuadra el tempo `b` con el `a`.
    public static func tempoRelation(_ a: Double, _ b: Double) -> TempoRelation {
        var best = TempoRelation(factor: 1, stretch: b / a)
        for k in [2.0, 0.5] {
            let s = b * k / a
            if abs(log2(s)) < abs(log2(best.stretch)) - 1e-9 { best = TempoRelation(factor: k, stretch: s) }
        }
        return best
    }

    // MARK: - Distancia

    static func logRatio(_ a: Double, _ b: Double, floor: Double) -> Double { abs(log2((a + floor) / (b + floor))) }

    public static func terms(_ a: SampleFeatures, _ b: SampleFeatures) -> Terms {
        var t = Terms()
        if a.timbre.count == b.timbre.count, !a.timbre.isEmpty {
            var s = 0.0
            for i in 0..<a.timbre.count { let d = Double(a.timbre[i] - b.timbre[i]); s += d * d }
            t.timbre = (s / Double(a.timbre.count)).squareRoot() / 6
        } else {
            t.timbre = 1
        }
        t.brightness = logRatio(a.centroid, b.centroid, floor: 50) / 0.5
        t.bass = abs(a.bass - b.bass) / 0.2
        switch (a.density, b.density) {
        case let (x?, y?): t.density = logRatio(x, y, floor: 0.25)
        case (nil, nil): t.density = 0
        default: t.density = 1
        }
        t.level = abs(a.rmsDb - b.rmsDb) / 12
        t.tonalness = abs(a.tonalness - b.tonalness) / 0.25
        t.flatness = logRatio(a.flatness, b.flatness, floor: 0.01) / 1
        switch (a.bpm, b.bpm) {
        case let (x?, y?): t.tempo = min(3, tempoRelation(x, y).cost)
        case (nil, nil): t.tempo = 0
        default: t.tempo = 1
        }
        t.key = keyRelation(a, b).penalty
        t.role = a.role.distance(to: b.role)
        switch (a.beats, b.beats) {
        case let (x?, y?) where x > 0 && y > 0: t.length = abs(log2(x / y))
        case (nil, nil): t.length = 0
        default: t.length = 1
        }
        return t
    }

    public static func distance(_ a: SampleFeatures, _ b: SampleFeatures, audioOnly: Bool = false) -> Double {
        terms(a, b).total(weights, audioOnly: audioOnly)
    }

    // MARK: - Por qué se parecen

    static func num(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }

    /// Frases cortas: primero lo que más se parece, luego lo que cambia.
    public static func reasons(_ q: SampleFeatures, _ m: SampleFeatures) -> [String] {
        let t = terms(q, m)
        var same: [String] = []
        var diff: [String] = []
        if q.role == m.role, q.role != .otro { same.append("también \(m.role.title.lowercased())") }
        if t.timbre < 0.35 { same.append("timbre casi igual") } else if t.timbre < 0.7 { same.append("timbre parecido") }
        switch keyRelation(q, m) {
        case .same: same.append("misma tonalidad (\(m.key ?? "?"))")
        case .relative: same.append("tonalidad relativa (\(q.key ?? "?") ↔ \(m.key ?? "?"))")
        case .fifth: same.append("tonalidad vecina (\(q.key ?? "?") → \(m.key ?? "?"))")
        case .other(let st): diff.append("se transpone \(st > 0 ? "+" : "")\(st) st (\(m.key ?? "?"))")
        case .atonal: break
        }
        if let a = q.bpm, let b = m.bpm {
            let r = tempoRelation(a, b)
            let pct = (r.stretch - 1) * 100
            if r.factor != 1 {
                same.append("tempo \(r.factor > 1 ? "a la mitad" : "al doble") (\(Int(b.rounded())) ↔ \(Int(a.rounded())))")
            } else if abs(pct) < 3 {
                same.append("mismo tempo")
            } else {
                diff.append("se estira \(pct > 0 ? "+" : "")\(Int(pct.rounded())) %")
            }
        }
        if let a = q.density, let b = m.density {
            if t.density < 0.25 { same.append("densidad parecida (\(num(b)) ataques por tiempo)") }
            else { diff.append("\(b > a ? "más" : "menos") densa (\(num(b)) frente a \(num(a)))") }
        }
        if t.brightness > 0.8 { diff.append(m.centroid > q.centroid ? "más brillante" : "más oscura") }
        if t.bass > 0.8 { diff.append(m.bass > q.bass ? "con más graves" : "con menos graves") }
        return same + diff
    }

    // MARK: - Vecinos

    public struct Match: Sendable {
        public var entry: SampleFeatures
        public var distance: Double
        public var reasons: [String]
    }

    /// Los `count` más cercanos a `query` entre `entries` que pasan el filtro.
    public static func nearest(to query: SampleFeatures, in entries: [SampleFeatures], count: Int, audioOnly: Bool = false,
                               where keep: (SampleFeatures) -> Bool = { _ in true }) -> [Match] {
        var scored: [(Double, Int)] = []
        scored.reserveCapacity(entries.count)
        for (i, e) in entries.enumerated() where keep(e) {
            scored.append((distance(query, e, audioOnly: audioOnly), i))
        }
        scored.sort { $0.0 < $1.0 || $0.0 == $1.0 && $0.1 < $1.1 }
        return scored.prefix(count).map { Match(entry: entries[$0.1], distance: $0.0, reasons: reasons(query, entries[$0.1])) }
    }
}
