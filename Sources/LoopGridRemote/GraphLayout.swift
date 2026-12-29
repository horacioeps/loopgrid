import Foundation

/// Where each node of the LANDSCAPES “Net” goes: just maths, no interface, so it can be computed
/// off the main thread and tested. All in “world units”: the node measures `w × h`; the
/// view then scales and pans. Deterministic: the same input always gives the same output (no
/// randomness or dependence on dictionary order).
public enum GraphLayout {
    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// An edge for the layout: node indices and its weight (more weight, stronger spring).
    public struct Spring: Sendable {
        public var a: Int
        public var b: Int
        public var weight: Double
        public init(a: Int, b: Int, weight: Double) {
            self.a = a
            self.b = b
            self.weight = weight
        }
    }

    /// Fruchterman-Reingold (repulsion between all, springs on the edges, a bit of gravity to the
    /// centre so the islands don't escape) and then a pass that separates the rectangles that
    /// still touch. Starts in a spiral by order of appearance: the first, in the centre.
    /// 150 nodes: about 25 ms in release.
    public static func force(count n: Int, springs: [Spring], w: Double, h: Double, iterations: Int = 260) -> [Point] {
        guard n > 0 else { return [] }
        if n == 1 { return [Point(x: 0, y: 0)] }
        // Ideal distance between joined nodes: a bit more than a thumbnail's width.
        let k = 1.9 * max(w, h)
        var p = (0..<n).map { i -> Point in
            let r = k * 0.9 * Double(i).squareRoot()
            let a = Double(i) * 2.399963 // golden angle
            return Point(x: r * cos(a), y: r * sin(a))
        }
        let edges = springs.filter { $0.a != $0.b && $0.a < n && $0.b < n && $0.a >= 0 && $0.b >= 0 }
        var temp = k * 2
        let cool = pow(0.02, 1 / Double(max(1, iterations)))
        var dx = [Double](repeating: 0, count: n), dy = dx
        for _ in 0..<iterations {
            for i in 0..<n { dx[i] = 0; dy[i] = 0 }
            for i in 0..<n {
                for j in (i + 1)..<n {
                    var ex = p[i].x - p[j].x, ey = p[i].y - p[j].y
                    var d2 = ex * ex + ey * ey
                    if d2 < 1e-6 { ex = 0.01 * Double(1 + i % 5); ey = 0.01 * Double(1 + j % 3); d2 = ex * ex + ey * ey }
                    // Repulsion k²/d (as a vector: k²·e/d²).
                    let f = k * k / d2
                    dx[i] += ex * f; dy[i] += ey * f
                    dx[j] -= ex * f; dy[j] -= ey * f
                }
            }
            for e in edges {
                let ex = p[e.a].x - p[e.b].x, ey = p[e.a].y - p[e.b].y
                let d = max(1e-6, (ex * ex + ey * ey).squareRoot())
                // Attraction d²/k (as a vector: d·e/k).
                let f = e.weight * d / k
                dx[e.a] -= ex * f; dy[e.a] -= ey * f
                dx[e.b] += ex * f; dy[e.b] += ey * f
            }
            for i in 0..<n {
                // Gentle gravity towards the centre.
                dx[i] -= p[i].x * 0.02
                dy[i] -= p[i].y * 0.02
                let len = (dx[i] * dx[i] + dy[i] * dy[i]).squareRoot()
                guard len > 1e-9 else { continue }
                let m = min(len, temp)
                p[i].x += dx[i] / len * m
                p[i].y += dy[i] / len * m
            }
            temp *= cool
        }
        separate(&p, w: w * 1.12, h: h * 1.15)
        return centered(p)
    }

    /// Pass that pushes apart overlapping rectangles, along the axis needing the least movement.
    public static func separate(_ p: inout [Point], w: Double, h: Double, passes: Int = 80) {
        let n = p.count
        guard n > 1 else { return }
        for _ in 0..<passes {
            var moved = false
            // In x order: only those that can touch are compared.
            let order = (0..<n).sorted { p[$0].x != p[$1].x ? p[$0].x < p[$1].x : $0 < $1 }
            for oi in 0..<n {
                let i = order[oi]
                var oj = oi + 1
                while oj < n {
                    let j = order[oj]
                    let ox = w - abs(p[j].x - p[i].x)
                    if ox <= 0 { break }
                    let oy = h - abs(p[j].y - p[i].y)
                    if oy > 0 {
                        moved = true
                        if ox / w < oy / h {
                            let s = (p[j].x >= p[i].x ? 1.0 : -1.0) * (ox / 2 + 0.5)
                            p[i].x -= s; p[j].x += s
                        } else {
                            let s = (p[j].y > p[i].y || (p[j].y == p[i].y && j > i) ? 1.0 : -1.0) * (oy / 2 + 0.5)
                            p[i].y -= s; p[j].y += s
                        }
                    }
                    oj += 1
                }
            }
            if !moved { break }
        }
    }

    public static func bounds(_ p: [Point]) -> (minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        guard let f = p.first else { return nil }
        return p.reduce((f.x, f.y, f.x, f.y)) { (min($0.0, $1.x), min($0.1, $1.y), max($0.2, $1.x), max($0.3, $1.y)) }
    }

    static func centered(_ p: [Point]) -> [Point] {
        guard let b = bounds(p) else { return p }
        let cx = (b.minX + b.maxX) / 2, cy = (b.minY + b.maxY) / 2
        return p.map { Point(x: $0.x - cx, y: $0.y - cy) }
    }

    /// How many pairs of `w × h` rectangles overlap (for the tests).
    public static func overlaps(_ p: [Point], w: Double, h: Double) -> Int {
        var n = 0
        for i in p.indices {
            for j in (i + 1)..<p.count where abs(p[i].x - p[j].x) < w - 1e-6 && abs(p[i].y - p[j].y) < h - 1e-6 { n += 1 }
        }
        return n
    }

    /// Hue (0-1, for `Color(hue:)`) of a node by its order of appearance, like PyMOL's
    /// `spectrum`: blue for the first (0.67) and red for the last (0), via cyan, green and yellow.
    public static func spectrumHue(order: Int, count: Int) -> Double {
        guard count > 1 else { return 0.62 }
        return 0.667 * (1 - Double(max(0, min(count - 1, order))) / Double(count - 1))
    }
}

public extension RemoteLandscapes {
    /// The edges of the “Net”: for each landscape, only its `perNode` best (by score; on equal
    /// score, the lived ones), and just one per pair (the best-scored; “lived” if it was lived in either
    /// direction). With 150 landscapes there are at most 150 × `perNode` lines instead of thousands: readable.
    func netLinks(perNode k: Int = 3) -> [Link] {
        let known = Set(scapes.map(\.id))
        // One per pair.
        var pair: [String: Link] = [:]
        var lived: Set<String> = []
        for l in links where l.a != l.b && known.contains(l.a) && known.contains(l.b) {
            let key = "\(min(l.a, l.b))-\(max(l.a, l.b))"
            if l.lived > 0 { lived.insert(key) }
            if let old = pair[key], (old.score, old.lived, -old.a) >= (l.score, l.lived, -l.a) { continue }
            pair[key] = l
        }
        let unique = pair.keys.sorted().map { key -> Link in
            var l = pair[key]!
            if lived.contains(key) { l.lived = max(1, l.lived) }
            return l
        }
        // The best of each node.
        var byNode: [Int: [Int]] = [:]
        for (i, l) in unique.enumerated() {
            byNode[l.a, default: []].append(i)
            byNode[l.b, default: []].append(i)
        }
        var keep = Set<Int>()
        for (_, idx) in byNode {
            let best = idx.sorted { (unique[$0].score, unique[$0].lived > 0 ? 1 : 0, -$0) > (unique[$1].score, unique[$1].lived > 0 ? 1 : 0, -$1) }
            keep.formUnion(best.prefix(k))
        }
        return keep.sorted().map { unique[$0] }
    }
}
