import Foundation

/// The “Next” view of LANDSCAPES, as maths (no interface, to test it): the centre
/// landscape, its best next ones with a word on why, the trail of the last ones
/// passed through and where each thing goes. With 5 or 150 landscapes there are always at most 5 next ones.
public extension RemoteLandscapes {
    /// A landscape to go to from the centre one.
    struct Next: Sendable, Equatable {
        public var scape: Int
        public var link: Link
        /// The reason in two or three words (“same key”, “energy rises”…).
        public var word: String
    }

    /// The centre one: the current one or, if none, the last saved.
    var center: Int? {
        if let c = current, scape(c) != nil { return c }
        return scapes.last?.id
    }

    /// The `limit` best next ones of `id`, from best to worst score: the lived transitions
    /// leaving it and the possible ones in either direction (one per destination, the best-scored).
    func nexts(from id: Int, limit: Int = 5) -> [Next] {
        var best: [Int: Link] = [:]
        for l in links {
            let other: Int
            if l.a == id { other = l.b } else if l.b == id && l.lived == 0 { other = l.a } else { continue }
            guard other != id, scape(other) != nil else { continue }
            if let old = best[other], (old.score, old.lived) >= (l.score, l.lived) { continue }
            best[other] = l
        }
        return best.sorted { ($0.value.score, $0.value.lived, -$0.key) > ($1.value.score, $1.value.lived, -$1.key) }
            .prefix(limit)
            .map { Next(scape: $0.key, link: $0.value, word: word($0.value, from: id, to: $0.key)) }
    }

    /// The part weighing most in the score, in few words (the whole sentence is `Link.reason`).
    func word(_ l: Link, from a: Int, to b: Int) -> String {
        // The key is usually the same in all: only mentioned if it clashes.
        if let k = l.part(.key), k < 50 { return l.fact(.keyRelation) == 3 ? "distant key" : "keys clash" }
        let parts: [Part] = [.energy, .timbre, .splice, .history, .tracks]
        guard let top = parts.compactMap({ p in l.part(p).map { (p, $0) } }).max(by: { $0.1 < $1.1 })?.0 else {
            return l.part(.key) != nil ? "key fits" : l.lived > 0 ? "already played" : "possible"
        }
        switch top {
        case .key: return "key fits"
        case .energy:
            guard let ea = scape(a)?.energy, let eb = scape(b)?.energy else { return "steady energy" }
            return eb - ea >= 4 ? "energy rises" : eb - ea <= -4 ? "energy drops" : "same energy"
        case .tracks:
            let c = l.fact(.changed) ?? 1
            return c <= 1 ? "1 track changes" : "\(c) tracks change"
        case .timbre: return "same timbre"
        case .history: return "already played"
        case .splice: return "clean splice"
        }
    }

    /// How `id` was reached (from oldest to most recent), for when the view hasn't
    /// seen it happen: backwards through the lived transitions, taking the most recent landscape.
    func trail(to id: Int, limit: Int = 4) -> [Int] {
        var out: [Int] = [], seen: Set<Int> = [id], at = id
        let number = Dictionary(scapes.map { ($0.id, $0.number) }, uniquingKeysWith: { a, _ in a })
        while out.count < limit,
              let prev = links.filter({ $0.b == at && $0.lived > 0 && !seen.contains($0.a) && number[$0.a] != nil })
                  .max(by: { number[$0.a, default: 0] < number[$1.a, default: 0] })?.a {
            out.insert(prev, at: 0)
            seen.insert(prev)
            at = prev
        }
        return out
    }
}

/// Where each thing goes in “Next”: the centre one on the left and the next ones in a
/// column on the right, from best (top) to worst, slightly fanned out. Lines go from the centre
/// to each one and don't cross (vertical order is kept); no box overlaps another.
public enum NextLayout {
    public struct Box: Sendable, Equatable {
        public var x: Double, y: Double, w: Double, h: Double
        public init(x: Double, y: Double, w: Double, h: Double) {
            self.x = x
            self.y = y
            self.w = w
            self.h = h
        }

        public var midY: Double { y + h / 2 }
        public var maxX: Double { x + w }
        public var maxY: Double { y + h }

        public func overlaps(_ o: Box) -> Bool { x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY }
    }

    public struct Frames: Sendable, Equatable {
        /// The centre one: thumbnail of width `center.w` and height `center.w * aspect`, with its caption above.
        public var center: Box
        public var nexts: [Box]
    }

    /// Height of the caption above the centre thumbnail.
    public static let label = 30.0
    public static let gap = 12.0

    /// `aspect`: height/width of a thumbnail.
    public static func frames(nexts n: Int, width W: Double, height H: Double, aspect: Double = 0.78) -> Frames {
        let narrow = W < 640
        let nextsW = n == 0 ? 0 : narrow ? W * 0.5 : min(W * 0.42, 440)
        let linkW = n == 0 ? 0 : narrow ? max(24, W * 0.07) : max(60, W * 0.1)
        let centerSpace = max(40, W - nextsW - linkW)
        // The centre one: the largest that fits (and no more than half the width).
        let cw = max(40, min(centerSpace, W * 0.4, (H - label) / aspect))
        let ch = cw * aspect + label
        let center = Box(x: n == 0 ? (W - cw) / 2 : max(0, (centerSpace - cw) / 2), y: max(0, (H - ch) / 2), w: cw, h: ch)
        guard n > 0 else { return Frames(center: center, nexts: []) }
        // The next ones: each an equal space, at most a third of the height (with 1 or 2 they don't get huge).
        let slot = min((H - gap * Double(n - 1)) / Double(n), H * 0.34)
        let total = slot * Double(n) + gap * Double(n - 1)
        let top = (H - total) / 2
        let fan = min(36, linkW * 0.45)
        let x0 = W - nextsW
        let nexts = (0..<n).map { i -> Box in
            // Fanned: those at the ends, a little closer to the centre.
            let rel = n == 1 ? 0 : Double(i) / Double(n - 1) * 2 - 1
            let dx = fan * rel * rel
            return Box(x: x0 - dx, y: top + Double(i) * (slot + gap), w: nextsW, h: slot)
        }
        return Frames(center: center, nexts: nexts)
    }
}
