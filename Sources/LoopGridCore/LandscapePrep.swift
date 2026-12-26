import Foundation

/// PAISAJES ya hechos la primera vez que se abre una canción: por cada parte (estrofa, estribillo…) uno
/// lleno y otro suave con los mismos clips, enlazados en el orden de la canción, y alguno más por tipo
/// (calma, groove…) unido al que mejor le va. Sin partes medidas, solo por tipos, de menos a más energía.
extension LandscapeGenerator {
    public struct Prepared: Sendable {
        /// Con números provisionales, 1…n, en el orden en que se enseñan.
        public var scapes: [Landscape] = []
        /// Pasos preparados, por esos números.
        public var steps: [(from: Int, to: Int)] = []
    }

    /// Cuántos clips listos y pistas hacen falta para prepararlos.
    static let prepClips = 8, prepTracks = 3
    /// Pistas de cada parte, contando como mucho.
    private static let sizes = ["intro": 3, "estrofa": 4, "estribillo": 6, "puente": 4, "parte": 4, "final": 3]

    public func prepared(seed: UInt64 = 0x9E37_79B9) -> Prepared {
        // «Instrumental» es la mezcla entera sin voz: encima de sus propias pistas, todo sonaría doble.
        let everything = clips()
        let own = everything.map { $0.filter { SampleRole.guess(track: session.mix[$0.track].name, path: $0.part.path) != .instrumental } }
        let all = own.filter { !$0.isEmpty }.count >= Self.prepTracks ? own : everything
        guard all.filter({ !$0.isEmpty }).count >= Self.prepTracks, all.reduce(0, { $0 + $1.count }) >= Self.prepClips else { return Prepared() }

        let memory = session.auto.learning ? ImproMemory.load() : ImproMemory()
        var rng = seed | 1
        func random() -> Double {
            rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
            return Double(rng >> 11) / Double(1 << 53)
        }
        let score = session.scapes.scorer(also: all.flatMap { $0 }.map { scape(0, [$0], nil) })
        var out = Prepared(), chain: [Int] = []

        func add(_ set: [Clip], _ title: String) -> Int? {
            let s = scape(out.scapes.count + 1, set, title)
            guard set.count >= 2, !out.scapes.contains(where: { $0.keySignature == s.keySignature }) else { return nil }
            out.scapes.append(s)
            return s.id
        }

        // Las partes de la canción, en orden.
        for name in session.songSections {
            let pool = all.map { $0.filter { SongStructure.section(path: $0.part.path) == name } }
            let tracks = pool.indices.filter { !pool[$0].isEmpty }
            guard tracks.count >= 2 else { continue }
            let size = min(Self.sizes[name] ?? 4, tracks.count)
            var found: [String: (set: [Clip], score: Int)] = [:]
            for _ in 0..<800 {
                var from = tracks, set: [Clip] = [], voices = 0
                while set.count < size, !from.isEmpty {
                    let t = from.remove(at: min(from.count - 1, Int(random() * Double(from.count))))
                    let c = pool[t][min(pool[t].count - 1, Int(random() * Double(pool[t].count)))]
                    // Una sola voz a la vez.
                    if c.role == .voice { voices += 1; if voices > 1 { continue } }
                    set.append(c)
                }
                guard set.count >= 2 else { continue }
                set.sort { $0.track < $1.track }
                let sig = set.map(\.part.path).joined(separator: "|")
                if found[sig] == nil { found[sig] = (set, Self.rate(set, kind: name == "estribillo" ? .full : .groove, memory: memory).score) }
            }
            // De los que mejor casan, el que mejor sigue al anterior.
            let before = out.scapes.last
            func value(_ f: (set: [Clip], score: Int)) -> Double {
                Double(f.score) + Double(f.set.count) * 2 + (before.map { Double(score($0, scape(0, f.set, nil))) * 0.6 } ?? 0)
            }
            let top = found.sorted { ($1.value.score, $0.key) < ($0.value.score, $1.key) }.prefix(30).map { ($0.value.set, value($0.value)) }
            guard let best = top.max(by: { $0.1 < $1.1 })?.0 else { continue }
            let title = name.prefix(1).uppercased() + name.dropFirst()
            // La versión suave: los mismos clips sin la batería (y sin el más denso si aún son muchos).
            var soft = best.filter { $0.role != .drums }
            if soft.count == best.count || soft.count > 3 { soft = Array(soft.sorted { $0.density < $1.density }.prefix(max(2, soft.count - 1))).sorted { $0.track < $1.track } }
            if best.count >= 3, let id = add(soft, title + " suave") { chain.append(id) }
            if let id = add(best, title) { chain.append(id) }
        }
        out.steps = zip(chain, chain.dropFirst()).map { ($0, $1) }

        // Por tipos: uno de cada con partes; sin ellas, dos.
        let bySections = chain.count >= 3
        var byKind: [Int] = []
        for kind in Kind.allCases where kind != .all && !(bySections && kind == .full) {
            var found: [String: (set: [Clip], score: Int)] = [:]
            for _ in 0..<600 {
                guard let set = Self.draw(kind, all, random) else { break }
                if set.filter({ $0.role == .voice }).count > 1 { continue }
                let sig = set.map(\.part.path).joined(separator: "|")
                if found[sig] == nil { found[sig] = (set, Self.rate(set, kind: kind, memory: memory).score) }
            }
            var taken = 0
            for f in found.sorted(by: { ($1.value.score, $0.key) < ($0.value.score, $1.key) }).map(\.value) where f.score >= 55 {
                let mine = Set(f.set.map(\.part.path))
                let close = out.scapes.contains { mine.symmetricDifference($0.parts.compactMap { $0?.path }).count < 2 }
                if !close, let id = add(f.set, taken == 0 ? kind.title : "\(kind.title) \(taken + 1)") { byKind.append(id); taken += 1 }
                if taken == (bySections ? 1 : 2) { break }
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: out.scapes.map { ($0.id, $0) })
        if bySections {
            // Cada uno, con la entrada y la salida que mejor le van en la canción.
            for id in byKind {
                guard let me = byID[id] else { continue }
                if let a = chain.max(by: { score(byID[$0]!, me) < score(byID[$1]!, me) }) { out.steps.append((a, id)) }
                if let b = chain.max(by: { score(me, byID[$0]!) < score(me, byID[$1]!) }) { out.steps.append((id, b)) }
            }
        } else {
            let line = chain + byKind.sorted { LandscapeScore.level(byID[$0]!) < LandscapeScore.level(byID[$1]!) }
            out.steps = zip(line, line.dropFirst()).map { ($0, $1) }
        }
        return out
    }

    private func scape(_ id: Int, _ set: [Clip], _ title: String?) -> Landscape {
        var parts = [Landscape.Part?](repeating: nil, count: SessionController.tracks)
        for c in set { parts[c.track] = c.part }
        var s = Landscape(id: id, parts: parts, bpm: session.bpm, key: session.key.short, fx: 0, stars: 0, favorite: false,
                          first: Date(), seen: 0, source: "preparado")
        s.title = title
        return s
    }
}
