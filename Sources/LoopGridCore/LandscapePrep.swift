import Foundation
import LoopGridRemote

/// Ready-made LANDSCAPES the first time a song is opened: for each part (verse, chorus…) a
/// full one and a soft one with the same clips, linked in song order, and a few more by type
/// (calm, groove…) joined to the one that fits best. With no measured parts, by type only, low to high energy.
extension LandscapeGenerator {
    public struct Prepared: Sendable {
        /// With provisional numbers, 1…n, in the order they are shown.
        public var scapes: [Landscape] = []
        /// Prepared steps, by those numbers.
        public var steps: [(from: Int, to: Int)] = []
    }

    /// How many ready clips and tracks are needed to prepare them.
    static let prepClips = 8, prepTracks = 3
    /// Tracks of each part, counting at most.
    private static let sizes = ["intro": 3, "estrofa": 4, "estribillo": 6, "puente": 4, "parte": 4, "final": 3]

    public func prepared(seed: UInt64 = 0x9E37_79B9) -> Prepared {
        // "Instrumental" is the whole mix without vocals: on top of its own tracks, all would sound doubled.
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

        // The song's parts, in order.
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
                    // Only one voice at a time.
                    if c.role == .voice { voices += 1; if voices > 1 { continue } }
                    set.append(c)
                }
                guard set.count >= 2 else { continue }
                set.sort { $0.track < $1.track }
                let sig = set.map(\.part.path).joined(separator: "|")
                if found[sig] == nil { found[sig] = (set, Self.rate(set, kind: name == "estribillo" ? .full : .groove, memory: memory).score) }
            }
            // Of the best matching ones, the one that best follows the previous.
            let before = out.scapes.last
            func value(_ f: (set: [Clip], score: Int)) -> Double {
                Double(f.score) + Double(f.set.count) * 2 + (before.map { Double(score($0, scape(0, f.set, nil))) * 0.6 } ?? 0)
            }
            let top = found.sorted { ($1.value.score, $0.key) < ($0.value.score, $1.key) }.prefix(30).map { ($0.value.set, value($0.value)) }
            guard let best = top.max(by: { $0.1 < $1.1 })?.0 else { continue }
            let title = EnglishNames.part(name).prefix(1).uppercased() + EnglishNames.part(name).dropFirst()
            // The soft version: the same clips without the drums (and without the densest if still many).
            var soft = best.filter { $0.role != .drums }
            if soft.count == best.count || soft.count > 3 { soft = Array(soft.sorted { $0.density < $1.density }.prefix(max(2, soft.count - 1))).sorted { $0.track < $1.track } }
            if best.count >= 3, let id = add(soft, title + " soft") { chain.append(id) }
            if let id = add(best, title) { chain.append(id) }
        }
        out.steps = zip(chain, chain.dropFirst()).map { ($0, $1) }

        // By type: one of each when there are parts; without them, two.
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
            // Each one, with the entry and exit that suit it best in the song.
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
