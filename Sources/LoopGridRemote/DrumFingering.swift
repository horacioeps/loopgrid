import Foundation

// Qué mano y qué dedo en cada pad de una lección (se pinta encima de los pads).
extension DrumCatalog {
    public struct Finger: Codable, Sendable, Equatable {
        public enum Hand: String, Codable, Sendable { case left, right }
        public var hand: Hand
        /// 1 pulgar, 2 índice, 3 medio, 4 anular, 5 meñique.
        public var finger: Int
        /// En redobles rápidos, alternar con este dedo.
        public var alt: Int?

        public init(_ hand: Hand, _ finger: Int, alt: Int? = nil) {
            self.hand = hand
            self.finger = finger
            self.alt = alt
        }

        static let names = ["", "pulgar", "índice", "medio", "anular", "meñique"]
        static let short = ["", "pul", "índ", "med", "anu", "meñ"]

        /// «izq. índice», «der. índice y medio».
        public var title: String {
            let h = hand == .left ? "izq." : "der."
            let f = Self.names[max(1, min(5, finger))]
            if let a = alt { return "\(h) \(f) y \(Self.names[max(1, min(5, a))])" }
            return "\(h) \(f)"
        }

        /// «iz índ», «de índ+med» (iPhone).
        public var shortTitle: String {
            let h = hand == .left ? "iz" : "de"
            let f = Self.short[max(1, min(5, finger))]
            if let a = alt { return "\(h) \(f)+\(Self.short[max(1, min(5, a))])" }
            return "\(h) \(f)"
        }
    }

    /// Reparto de dedos: platos y charles con la derecha; bombo con la izquierda; caja y palmas
    /// con la izquierda si la derecha lleva el charles (si no, con la derecha); toms y percusión
    /// por el lado del pad. En cada mano, los dedos van en el orden de los pads (la derecha,
    /// índice en el de más a la izquierda; la izquierda, índice en el de más a la derecha).
    /// Un pad que repite más rápido que `fastSeconds` a `bpm` alterna dos dedos.
    public static func fingering(_ lesson: Lesson, names: [String], bpm: Double? = nil,
                                 fastSeconds: Double = 0.16) -> [Int: Finger] {
        let notes = lesson.notes
        guard !notes.isEmpty else { return [:] }
        // Trozos de un clip: van de uno en uno, así que basta un dedo por columna (índice y
        // medio de cada mano) y la mano sube o baja por la columna.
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
        // Redobles: dos notas seguidas del mismo pad más juntas que `fastSeconds`.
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
