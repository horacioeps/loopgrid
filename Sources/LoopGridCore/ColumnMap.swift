import Foundation
import LoopGridRemote

/// Nota 0-100 de pasar de un clip a otro en la misma pista, con su porqué. Es la versión por
/// clip de la nota de PAISAJES (`LandscapeScore`): tonalidad, energía, timbre, nivel y tempo.
public enum ClipTransition {
    public static let partNames = ["Tonalidad", "Energía", "Timbre", "Nivel", "Tempo"]
    static let weights = [0.25, 0.25, 0.30, 0.10, 0.10]

    /// Energía 0-10 de un clip: densidad (ataques por tiempo) y nivel.
    public static func energy(_ f: SampleFeatures) -> Double {
        let d = log2(1 + max(0, f.density ?? 1)) * 2.5
        let l = (f.rmsDb + 30) / 3
        return min(10, max(0, d + l))
    }

    static func num(_ v: Double) -> String { String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",") }

    public static func score(_ a: SampleFeatures, _ b: SampleFeatures) -> (score: Int, parts: [Int], reason: String) {
        var why: [String] = []
        // Tonalidad (como en PAISAJES).
        var key = 0.9
        switch Similarity.keyRelation(a.tonal ? a.musicalKey : nil, b.tonal ? b.musicalKey : nil) {
        case .atonal: key = 0.9; why.append("sin tonalidad que choque")
        case .same: key = 1; why.append("misma tonalidad (\(b.key ?? "?"))")
        case .relative: key = 0.95; why.append("tonalidad relativa (\(a.key ?? "?") → \(b.key ?? "?"))")
        case .fifth: key = 0.75; why.append("tonalidad vecina (\(a.key ?? "?") → \(b.key ?? "?"))")
        case .other(let st): key = max(0.1, 0.45 - 0.06 * Double(abs(st))); why.append("tonalidades lejanas (\(st > 0 ? "+" : "")\(st) st)")
        }
        // Energía: lo bueno, un cambio suave.
        let ea = energy(a), eb = energy(b), d = abs(eb - ea)
        let energyTerm: Double
        switch d {
        case ..<0.5: energyTerm = 0.9; why.append("misma energía (\(num(eb)))")
        case ..<2.5: energyTerm = 1; why.append("la energía \(eb > ea ? "sube" : "baja") un poco (\(num(ea)) → \(num(eb)))")
        case ..<4: energyTerm = 1 - (d - 2.5) / 1.5 * 0.5; why.append("la energía \(eb > ea ? "sube" : "baja") bastante (\(num(ea)) → \(num(eb)))")
        default: energyTerm = max(0.1, 0.5 - (d - 4) * 0.15); why.append("salto brusco de energía (\(num(ea)) → \(num(eb)))")
        }
        // Timbre.
        let t = Similarity.terms(a, b)
        let timbre = max(0, 1 - t.timbre / 1.5)
        let tp = Int((timbre * 100).rounded())
        why.append(timbre > 0.75 ? "timbre muy parecido (\(tp) %)" : timbre > 0.5 ? "timbre parecido (\(tp) %)" : "timbre distinto (\(tp) %)")
        // Nivel.
        let db = b.rmsDb - a.rmsDb
        let level = max(0, 1 - abs(db) / 9)
        if abs(db) >= 3 { why.append("\(db > 0 ? "sube" : "baja") \(Int(abs(db).rounded())) dB") }
        // Tempo original (los dos se estiran a la sesión; cuanto menos, mejor).
        var tempo = 0.7
        if let x = a.bpm, let y = b.bpm {
            let c = Similarity.tempoRelation(x, y).cost
            tempo = max(0, 1 - c / 3)
            if c > 1 { why.append("tempos de origen distintos (\(Int(x.rounded())) y \(Int(y.rounded())))") }
        }
        let parts = [key, energyTerm, timbre, level, tempo]
        let total = zip(weights, parts).reduce(0) { $0 + $1.0 * $1.1 }
        var reason = why.joined(separator: ", ")
        reason = reason.prefix(1).uppercased() + reason.dropFirst()
        return (Int((total * 100).rounded()), parts.map { Int(($0 * 100).rounded()) }, reason)
    }
}

/// Mapa de red de una columna: sus clips, los mejores del mismo instrumento que no están en
/// ella (de la librería local y de la del hub, si la hay) y la nota de cada transición.
public enum ColumnMap {
    public struct ColumnClip {
        public var scene: Int
        public var features: SampleFeatures
        public var playing: Bool
        public var wave: [UInt8]?
        public init(scene: Int, features: SampleFeatures, playing: Bool, wave: [UInt8]? = nil) {
            self.scene = scene
            self.features = features
            self.playing = playing
            self.wave = wave
        }
    }

    static func detail(_ f: SampleFeatures) -> String {
        var p = [f.role.title]
        if let b = f.bpm { p.append("\(Int(b.rounded())) BPM") }
        p.append(f.tonal ? (f.key ?? "–") : "sin tono")
        if let d = f.density { p.append("\(ClipTransition.num(d)) at/t") }
        return p.joined(separator: " · ")
    }

    /// Lo bien que va un candidato con la columna (menos es mejor).
    static func fitPenalty(_ e: SampleFeatures, column: [SampleFeatures], bpm: Double?, key: MusicalKey?) -> Double {
        var pen = 0.0
        if !column.isEmpty {
            pen += column.reduce(0) { $0 + Similarity.distance($1, e) } / Double(column.count)
        }
        if let key, e.tonal, let k = e.musicalKey { pen += 0.6 * Similarity.keyRelation(key, k).penalty }
        if let bpm, let b = e.bpm { pen += 0.3 * min(3, Similarity.tempoRelation(bpm, b).cost) }
        return pen
    }

    public static func build(title: String, column: [ColumnClip], role: SampleRole, items: [LibraryClip], bpm: Double?,
                             key: MusicalKey?, exclude: Set<String>, localCount: Int = 8, remoteCount: Int = 4,
                             edgesPerNode: Int = 3) -> ClipGraph {
        let colFeatures = column.map(\.features)
        let colPaths = Set(colFeatures.map(\.path))
        var local: [(Double, LibraryClip)] = []
        var remote: [(Double, LibraryClip)] = []
        var seenNames = Set(colFeatures.map(\.name))
        for it in items {
            let e = it.features
            guard e.kind == .loop, !colPaths.contains(e.path), !exclude.contains(e.path) else { continue }
            if role != .otro { guard e.role == role else { continue } }
            let pen = fitPenalty(e, column: colFeatures, bpm: bpm, key: key)
            if it.isLocal { local.append((pen, it)) } else { remote.append((pen, it)) }
        }
        local.sort { $0.0 < $1.0 }
        remote.sort { $0.0 < $1.0 }
        var picked: [(Double, LibraryClip)] = []
        for (list, n) in [(local, localCount), (remote, remoteCount)] {
            // Variedad: como mucho dos de la misma canción o pack.
            var k = 0
            var perGroup: [String: Int] = [:]
            for c in list where k < n {
                let g = c.1.features.group
                guard perGroup[g, default: 0] < 2, seenNames.insert(c.1.features.name).inserted else { continue }
                perGroup[g, default: 0] += 1
                picked.append(c)
                k += 1
            }
        }

        var nodes: [ClipGraph.Node] = column.map { c in
            ClipGraph.Node(id: c.features.path, label: c.features.name, group: .column, scene: c.scene, playing: c.playing,
                           level: ClipTransition.energy(c.features), detail: detail(c.features), wave: c.wave)
        }
        var feats: [String: SampleFeatures] = Dictionary(colFeatures.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for (pen, it) in picked {
            let id: String
            if case .remote(_, let key) = it.origin { id = key } else { id = it.path }
            feats[id] = it.features
            nodes.append(ClipGraph.Node(id: id, label: it.features.name, group: it.isLocal ? .library : .remote,
                                        level: ClipTransition.energy(it.features),
                                        detail: detail(it.features) + (it.whereText.map { " · \($0)" } ?? ""),
                                        fit: Int((100 * exp(-pen / 6)).rounded())))
        }

        // Todas las parejas; se queda cada nodo con sus mejores y cada candidato con su mejor entrada a la columna.
        var all: [ClipGraph.Edge] = []
        for i in 0..<nodes.count {
            for j in (i + 1)..<max(i + 1, nodes.count) {
                guard let fa = feats[nodes[i].id], let fb = feats[nodes[j].id] else { continue }
                // La flecha va hacia donde sube la energía.
                let (a, b, x, y) = nodes[i].level <= nodes[j].level ? (nodes[i].id, nodes[j].id, fa, fb) : (nodes[j].id, nodes[i].id, fb, fa)
                let s = ClipTransition.score(x, y)
                all.append(ClipGraph.Edge(a: a, b: b, score: s.score, reason: s.reason, parts: s.parts))
            }
        }
        var keep = Set<String>()
        let group = Dictionary(nodes.map { ($0.id, $0.group) }, uniquingKeysWith: { a, _ in a })
        for n in nodes {
            let mine = all.filter { $0.a == n.id || $0.b == n.id }.sorted { $0.score > $1.score }
            for e in mine.prefix(edgesPerNode) { keep.insert(e.id) }
            if n.group != .column, !column.isEmpty,
               let best = mine.first(where: { group[$0.a == n.id ? $0.b : $0.a] == .column }) { keep.insert(best.id) }
        }
        let edges = all.filter { keep.contains($0.id) }.sorted { $0.score > $1.score }
        return ClipGraph(title: title, nodes: nodes, edges: edges, parts: ClipTransition.partNames)
    }
}

public extension SessionController {
    /// Lo que hace falta del hilo principal para el mapa de una columna. El cálculo
    /// (`ColumnMap.build`) puede ir en otro hilo.
    func columnMapInput(track t: Int) -> (title: String, column: [ColumnMap.ColumnClip], missing: [(Int, String)], role: SampleRole,
                                           bpm: Double, key: MusicalKey, exclude: Set<String>) {
        var column: [ColumnMap.ColumnClip] = []
        var missing: [(Int, String)] = []
        var exclude = Set<String>()
        for tt in 0..<Self.tracks {
            for s in 0..<Self.scenes { if let p = slots[tt][s].path { exclude.insert(p.precomposedStringWithCanonicalMapping) } }
        }
        for s in 0..<Self.scenes {
            guard let p = slots[t][s].path, slots[t][s].status != .empty else { continue }
            if let f = suggest.features(p) {
                column.append(.init(scene: s, features: f, playing: playingSlot[t] == s, wave: slots[t][s].wave))
            } else {
                missing.append((s, p))
            }
        }
        return (mix[t].name, column, missing, trackRole(t), bpm, key, exclude)
    }
}
