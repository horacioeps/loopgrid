import Foundation

/// Clips of one or two songs that go well together, already searched and with the reason: two to five clips,
/// one per kind (drums, bass, vocals…), with at least one from each song. Like the mashability of the
/// research papers (harmony, rhythm and spectral balance), with what the index already knows of each clip.
public enum Combos {
    public struct Piece: Sendable, Equatable {
        public var clip: SampleFeatures
        /// 0: song A, 1: song B.
        public var song: Int
        /// What LoopGrid will do to it: semitones and stretch (1 = none).
        public var shift: Int
        public var stretch: Double
    }

    public struct Combo: Sendable, Equatable, Identifiable {
        public var id: Int
        public var pieces: [Piece]
        public var score: Int
        public var why: [String]
    }

    public struct Target: Sendable, Equatable {
        public var bpm: Double
        public var key: MusicalKey?
        public init(bpm: Double, key: MusicalKey?) { self.bpm = bpm; self.key = key }
    }

    /// The columns of the resulting grid, in order.
    public static let columns: [(name: String, roles: Set<SampleRole>)] = [
        ("Drums", [.bateria]), ("Percussion", [.percusion]), ("Bass", [.bajo]), ("Guitar", [.guitarra]),
        ("Keys", [.teclas]), ("Pads", [.resto, .pad, .sinte, .instrumento]), ("Vocals", [.voz]), ("Instrumental", [.instrumental]),
    ]

    static func column(_ r: SampleRole) -> Int? { columns.firstIndex { $0.roles.contains(r) } }

    /// Tempo and key everything goes to: those of A (its most common tempo and its surest key).
    public static func target(_ a: [SampleFeatures]) -> Target {
        let bpms = a.compactMap(\.bpm).sorted()
        var votes: [String: Double] = [:]
        for c in a where c.tonal { if let k = c.key { votes[k, default: 0] += c.tonalness } }
        let key = votes.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { MusicalKey.parse($0.key) }
        return Target(bpm: bpms.isEmpty ? 120 : bpms[bpms.count / 2], key: key)
    }

    static func piece(_ c: SampleFeatures, song: Int, to t: Target) -> Piece {
        var shift = 0
        if !c.role.percussive, c.tonal, let k = c.musicalKey, let target = t.key {
            // To the same scale: a major song goes to its relative minor.
            func minor(_ k: MusicalKey) -> Int { k.mode == .minor ? k.tonic : (k.tonic + 9) % 12 }
            shift = (minor(target) - minor(k) + 18) % 12 - 6
        }
        return Piece(clip: c, song: song, shift: shift, stretch: c.bpm.map { Similarity.tempoRelation(t.bpm, $0).stretch } ?? 1)
    }

    /// Two clips at once, each thing 0-1. Measured on the library's 70-odd songs (1500 pairs from the same song against 1500
    /// mixed ones): the notes tell them apart best (a pair one semitone off is caught 60-84 % of the time), the rhythm
    /// a little (55 %) and the room nothing; that is why they weigh what they weigh.
    static func pair(_ a: Piece, _ b: Piece) -> (notes: Double?, rhythm: Double, room: Double) {
        var notes: Double?
        if let x = a.clip.fp?.chroma, let y = b.clip.fp?.chroma, x.count >= 12, y.count >= 12, a.clip.tonal, b.clip.tonal,
           !a.clip.role.percussive, !b.clip.role.percussive {
            // The mean notes of each one, as they sound after transposing.
            func at(_ d: Data, _ shift: Int) -> [Double] { (0..<12).map { Double(d[d.startIndex + ($0 - shift + 24) % 12]) } }
            if let c = Fingerprints.pearson(at(x, a.shift), at(y, b.shift)) { notes = max(0, min(1, (c + 0.3) / 0.9)) }
        }
        // Attacks in the 16 steps of the bar, against the mean of each one.
        var rhythm = 0.5
        if let x = a.clip.fp?.rhythm, let y = b.clip.fp?.rhythm, x.count == y.count, x.count >= 16 {
            func steps(_ d: Data) -> [Double] { (0..<16).map { s in (0..<(d.count / 16)).reduce(0.0) { $0 + Double(d[d.startIndex + $1 * 16 + s]) } } }
            if let c = Fingerprints.pearson(steps(x), steps(y)) { rhythm = max(0, min(1, 0.5 + c / 1.2)) }
        }
        // What one fills in the 13 bands, the other leaves free.
        var room = 0.5
        if a.clip.timbre.count == b.clip.timbre.count {
            let x = a.clip.timbre.map { pow(10, Double($0) / 20) }, y = b.clip.timbre.map { pow(10, Double($0) / 20) }
            let sx = max(1e-9, x.reduce(0, +)), sy = max(1e-9, y.reduce(0, +))
            room = 1 - x.indices.reduce(0.0) { $0 + min(x[$1] / sx, y[$1] / sy) }
        }
        return (notes, rhythm, room)
    }

    /// How well these clips go together, 0-100, and why.
    public static func rate(_ set: [Piece]) -> (score: Int, why: [String]) {
        guard set.count >= 2 else { return (0, []) }
        let tonal = set.filter { !$0.clip.role.percussive }
        // How many semitones each one has to move: one or two are not noticed.
        var moving = 1.0, moved = 0
        for p in tonal {
            moving -= (p.clip.tonal ? Double(max(0, abs(p.shift) - 1)) * 0.14 : 0.18) / Double(max(1, tonal.count))
            if p.shift != 0 { moved += 1 }
        }
        // Tempo: up to 4 % is not noticed; past 25 % it is a lot.
        let stretch = set.map { abs($0.stretch - 1) }.max() ?? 0
        let tempo = max(0, 1 - max(0, stretch - 0.04) / 0.22)
        let heavy = set.filter { $0.clip.bass > 0.5 }.count
        let low = heavy == 1 ? 1.0 : heavy == 0 ? 0.75 : heavy == 2 ? 0.5 : 0.15
        var pairs: [(notes: Double?, rhythm: Double, room: Double)] = []
        for i in set.indices { for j in (i + 1)..<set.count { pairs.append(pair(set[i], set[j])) } }
        let n = Double(pairs.count), known = pairs.compactMap(\.notes)
        let notes = known.isEmpty ? 0.7 : known.reduce(0, +) / Double(known.count)
        let rhythm = pairs.map(\.rhythm).reduce(0, +) / n, room = pairs.map(\.room).reduce(0, +) / n
        let total = 0.30 * notes + 0.14 * max(0, moving) + 0.24 * tempo + 0.18 * low + 0.10 * rhythm + 0.04 * min(1, room * 1.5)

        var why: [String] = []
        why.append(known.isEmpty ? "no notes to clash" : notes > 0.75 ? "they share almost all their notes" : notes > 0.45 ? "they share many notes" : "they share few notes")
        if !tonal.isEmpty { why.append(moved == 0 ? "no transposing" : "\(moved) transposed, \(tonal.map { abs($0.shift) }.max() ?? 0) st at most") }
        why.append(stretch < 0.015 ? "same tempo" : "stretched \(Int((stretch * 100).rounded()))% at most")
        why.append(heavy == 1 ? "a single low end" : heavy == 0 ? "no bass" : "\(heavy) clips with a lot of bass")
        if rhythm > 0.75 { why.append("the attacks coincide") } else if rhythm < 0.4 { why.append("the attacks alternate") }
        return (Int((max(0, min(1, total)) * 100).rounded()), why)
    }

    /// The best ones between two songs (or inside one, if `b` is empty), different from each other.
    public static func find(_ a: [SampleFeatures], _ b: [SampleFeatures], count: Int = 12, to target: Target? = nil) -> [Combo] {
        let t = target ?? Self.target(a), both = !b.isEmpty
        var pool = [[Piece]](repeating: [], count: columns.count)
        for (song, list) in [a, b].enumerated() {
            for c in list where c.kind == .loop && c.rmsDb > -50 {
                if let k = column(c.role) { pool[k].append(piece(c, song: song, to: t)) }
            }
        }
        // Beam: column by column, each combination goes on without it or with one of its clips.
        var beam: [(set: [Piece], score: Double)] = [([], 0)]
        for k in columns.indices {
            var next = beam
            for x in beam where x.set.count < 5 {
                // The whole instrumental already carries the bass, the guitar and the rest.
                if columns[k].name == "Instrumental", x.set.contains(where: { !$0.clip.role.percussive && $0.clip.role != .voz }) { continue }
                for p in pool[k] {
                    let s = x.set + [p]
                    next.append((s, Double(rate(s).score)))
                }
            }
            func value(_ x: (set: [Piece], score: Double)) -> Double { x.set.count < 2 ? 70 : x.score + Double(min(4, x.set.count)) * 2 }
            // The ones with a single clip are the seeds of the later columns: none is dropped.
            let seeds = next.filter { $0.set.count < 2 }
            var kept: [(set: [Piece], score: Double)] = [], perKind: [String: Int] = [:], alone = 0
            for x in next.filter({ $0.set.count >= 2 }).sorted(by: { value($0) != value($1) ? value($0) > value($1) : key($0.set) < key($1.set) }) {
                // Not all the places for the same kinds of clip from the same songs.
                let kind = x.set.map { "\($0.clip.role.rawValue)\($0.song)" }.joined()
                guard perKind[kind, default: 0] < 12 else { continue }
                // Those of a single song match better by nature: they do not push out the mixed ones.
                if both, Set(x.set.map(\.song)).count == 1 {
                    guard alone < 40 else { continue }
                    alone += 1
                }
                perKind[kind, default: 0] += 1
                kept.append(x)
                if kept.count == 160 { break }
            }
            beam = seeds + kept
        }
        let good = beam.filter { x in x.set.count >= 2 && (!both || Set(x.set.map(\.song)).count == 2) }
            .sorted { a, b in
                let x = a.score + Double(min(4, a.set.count)) * 2, y = b.score + Double(min(4, b.set.count)) * 2
                return x != y ? x > y : key(a.set) < key(b.set)
            }
        var out: [Combo] = [], used: [String: Int] = [:]
        for g in good {
            let names = Set(g.set.map(\.clip.path))
            // Different: at least two clips changed, and none in more than four.
            guard out.allSatisfy({ names.symmetricDifference($0.pieces.map(\.clip.path)).count >= 3 }), names.allSatisfy({ used[$0, default: 0] < 4 }) else { continue }
            names.forEach { used[$0, default: 0] += 1 }
            let r = rate(g.set)
            out.append(Combo(id: out.count, pieces: g.set, score: r.score, why: r.why))
            if out.count == count { break }
        }
        return out.sorted { ($1.score, $0.id) < ($0.score, $1.id) }
    }

    private static func key(_ s: [Piece]) -> String { s.map(\.clip.path).joined(separator: "|") }

    /// A session with one combination per scene: launching scene 1 plays the first one.
    public static func session(_ combos: [Combo], to t: Target) -> SessionController.File {
        var slots: [SessionController.File.SlotEntry] = []
        for (s, c) in combos.prefix(SessionController.scenes).enumerated() {
            for p in c.pieces {
                guard let k = column(p.clip.role) else { continue }
                slots.append(.init(track: k, scene: s, path: p.clip.path, kind: .loop, autoPitch: !p.clip.role.percussive))
            }
        }
        return .init(bpm: (t.bpm * 100).rounded() / 100, key: t.key?.short ?? "Am", quantum: 4, masterDb: -3,
                     tracks: columns.map { TrackMix(name: $0.name, volumeDb: -3) }, slots: slots)
    }
}
