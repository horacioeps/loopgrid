import Foundation

// Which hand and which finger on each pad of a lesson (drawn on top of the pads).
extension DrumCatalog {
    public struct Finger: Codable, Sendable, Equatable {
        public enum Hand: String, Codable, Sendable { case left, right }
        public var hand: Hand
        /// 1 thumb, 2 index, 3 middle, 4 ring, 5 little.
        public var finger: Int
        /// In fast rolls, alternate with this finger.
        public var alt: Int?

        public init(_ hand: Hand, _ finger: Int, alt: Int? = nil) {
            self.hand = hand
            self.finger = finger
            self.alt = alt
        }

        static let names = ["", "thumb", "index", "middle", "ring", "little"]
        static let short = ["", "thu", "ind", "mid", "rin", "lit"]

        /// “left index”, “right index and middle”.
        public var title: String {
            let h = hand == .left ? "left" : "right"
            let f = Self.names[max(1, min(5, finger))]
            if let a = alt { return "\(h) \(f) and \(Self.names[max(1, min(5, a))])" }
            return "\(h) \(f)"
        }

        /// “L ind”, “R ind+mid” (iPhone).
        public var shortTitle: String {
            let h = hand == .left ? "L" : "R"
            let f = Self.short[max(1, min(5, finger))]
            if let a = alt { return "\(h) \(f)+\(Self.short[max(1, min(5, a))])" }
            return "\(h) \(f)"
        }
    }

    /// Finger assignment: cymbals and hats with the right; kick with the left; snare and claps
    /// with the left if the right has the hat (otherwise, with the right); toms and percussion
    /// by the pad's side. In each hand, the fingers follow the pad order (the right,
    /// index on the leftmost one; the left, index on the rightmost).
    /// A pad repeating faster than `fastSeconds` at `bpm` alternates two fingers.
    public static func fingering(_ lesson: Lesson, names: [String], bpm: Double? = nil,
                                 fastSeconds: Double = 0.16) -> [Int: Finger] {
        let notes = lesson.notes
        guard !notes.isEmpty else { return [:] }
        // Slices of a clip: they go one at a time, so one finger per column is enough (index and
        // middle of each hand) and the hand moves up or down the column.
        if !lesson.padNotes.isEmpty {
            let byColumn = [Finger(.left, 3), Finger(.left, 2), Finger(.right, 2), Finger(.right, 3)]
            return Dictionary(notes.map { n in let p = n.pad(names: names); return (p, byColumn[p % 4]) }, uniquingKeysWith: { a, _ in a })
        }
        var roleOf: [Int: Role] = [:]
        var beatsOf: [Int: [Double]] = [:]
        for n in notes {
            let p = n.pad(names: names)
            if roleOf[p] == nil, let r = n.role { roleOf[p] = r }
            beatsOf[p, default: []].append(n.beat)
        }
        let cymbals: Set<Role> = [.hatClosed, .hatOpen, .ride]
        let hasCymbal = notes.contains { $0.role.map(cymbals.contains) ?? false }
        var fixed: [Int: Finger] = [:]
        for (role, f) in lesson.fingers {
            for (p, r) in roleOf where r == role { fixed[p] = f }
        }
        func hand(_ pad: Int) -> Finger.Hand {
            let col = pad % 4
            guard let r = roleOf[pad] else { return col <= 1 ? .left : .right }
            switch r {
            case .kick: return .left
            case .hatClosed, .hatOpen, .ride, .crash: return .right
            case .snare, .clap, .rim: return hasCymbal ? .left : .right
            case .tomLow, .tomHigh, .perc: return col <= 1 ? .left : .right
            }
        }
        var out = fixed
        for h in [Finger.Hand.left, .right] {
            let pads = beatsOf.keys.filter { fixed[$0] == nil && hand($0) == h }.sorted { a, b in
                let ca = a % 4, cb = b % 4
                if ca != cb { return h == .right ? ca < cb : ca > cb }
                return a < b
            }
            let taken = Set(fixed.values.filter { $0.hand == h }.map(\.finger))
            let order = [2, 3, 4, 5, 1].filter { !taken.contains($0) }
            for (i, p) in pads.enumerated() {
                out[p] = Finger(h, order.isEmpty ? 2 : order[i % order.count])
            }
        }
        // Rolls: two consecutive notes on the same pad closer than `fastSeconds`.
        let tempo = bpm ?? lesson.bpm
        for (p, beats) in beatsOf {
            guard var f = out[p], f.alt == nil, tempo > 0 else { continue }
            let s = beats.sorted()
            var gaps = zip(s.dropFirst(), s).map { $0 - $1 }
            if let first = s.first, let last = s.last { gaps.append(first + lesson.beats - last) }
            guard let minGap = gaps.min(), minGap * 60 / tempo < fastSeconds else { continue }
            f.alt = f.finger == 2 ? 3 : (f.finger == 1 ? 2 : f.finger - 1)
            out[p] = f
        }
        return out
    }
}
