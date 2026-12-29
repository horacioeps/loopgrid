import Foundation

/// The songs in the library and how alike their clips are: which clip of another song sounds like this
/// one, and which songs share the most. Computed from the similarity index, so it is up to date as soon as
/// the index is; ten thousand clips take a few seconds, off the main thread.
public struct SongMap: Sendable {
    public struct Song: Identifiable, Sendable, Equatable {
        /// Folded name: «Song A» and «night-drive-b_v2» are the same song.
        public var id: String
        public var name: String
        /// Indices in `entries`.
        public var clips: [Int]
        /// Place on the map, 0-1.
        public var x = 0.5, y = 0.5
        /// The most alike songs, best first: index in `songs` and likeness 0-100.
        public var near: [Link] = []
    }

    public struct Link: Sendable, Equatable {
        public var song: Int
        public var score: Int
    }

    public struct Match: Sendable, Identifiable {
        public var entry: SampleFeatures
        public var song: String
        /// 0-100.
        public var score: Int
        public var reasons: [String]
        public var id: String { entry.path }
    }

    public private(set) var entries: [SampleFeatures] = []
    public private(set) var songs: [Song] = []
    private var songOf: [String: Int] = [:]

    public init() {}

    public static func fold(_ name: String) -> String {
        // «x-imitada»: the clones of a song belong to it.
        name.replacingOccurrences(of: #"-imitada$"#, with: "", options: .regularExpression).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Only what comes from a song: the folders `song_grid.py` writes, and the recordings.
    static func isSong(_ e: SampleFeatures) -> Bool {
        e.kind == .loop && SampleIndex.songName(URL(fileURLWithPath: e.path)) != nil
    }

    public static func score(_ distance: Double) -> Int { Int((100 * exp(-distance / 4)).rounded()) }

    /// Numbers ready to compare: the same terms as `Similarity`, without optionals or text.
    private struct Point {
        var timbre: SIMD16<Float> = .zero
        /// Brightness, lows, density, level, tonality, flatness, length: already multiplied by their weight.
        var rest: SIMD8<Float> = .zero
        var tempo: Float = -1
        var family: Int8 = 0
        var role: Int8 = 0
    }

    private static func point(_ e: SampleFeatures) -> Point {
        let w = Similarity.weights
        var p = Point()
        for i in 0..<min(16, e.timbre.count) { p.timbre[i] = e.timbre[i] }
        p.rest = [Float(w.brightness * log2(e.centroid + 50) / 0.5), Float(w.bass * e.bass / 0.2),
                  Float(w.density * log2((e.density ?? 1) + 0.25)), Float(w.level * e.rmsDb / 12), Float(w.tonalness * e.tonalness / 0.25),
                  Float(w.flatness * log2(e.flatness + 0.01)), Float(w.length * log2(max(0.25, e.beats ?? 4))), 0]
        p.tempo = e.bpm.map { Float(log2($0)) } ?? -1
        p.family = Int8(e.role.family)
        p.role = Int8(SampleRole.allCases.firstIndex(of: e.role) ?? 0)
        return p
    }

    private static func distance(_ a: Point, _ b: Point) -> Float {
        let d = a.timbre - b.timbre
        var out = ((d * d).sum() / 13).squareRoot() / 6 * Float(Similarity.weights.timbre)
        let r = a.rest - b.rest
        out += r.replacing(with: -r, where: r .< 0).sum()
        if a.tempo > 0, b.tempo > 0 {
            var t = abs(a.tempo - b.tempo)
            t = abs(t - t.rounded())    // double and half are the same tempo
            out += min(3, t / 0.2016) * Float(Similarity.weights.tempo)
        }
        if a.role != b.role { out += 0.5 * Float(Similarity.weights.role) }
        return out
    }

    /// Only the clips of each song's last version: with all of them, a song made five times has five times more
    /// chances of being the nearest one. By its name as written: «x-imitada_v3» does not compete with «x_v5».
    static func latest(_ all: [SampleFeatures]) -> [SampleFeatures] {
        let made = all.map { e -> (String, Int) in
            let path = URL(fileURLWithPath: e.path), folder = path.pathComponents.last { $0.range(of: #"_v\d+$"#, options: .regularExpression) != nil }
            return (SampleIndex.songName(path) ?? "", folder.flatMap { Int($0.components(separatedBy: "_v").last ?? "") } ?? 0)
        }
        let top = Dictionary(made, uniquingKeysWith: max)
        return zip(all, made).filter { top[$1.0] == $1.1 }.map(\.0)
    }

    /// The whole map. Heavy: call it off the main thread.
    public static func build(_ all: [SampleFeatures]) -> SongMap {
        var map = SongMap()
        map.entries = latest(all.filter(isSong))
        var order: [String] = [], clips: [String: [Int]] = [:], names: [String: String] = [:]
        for (i, e) in map.entries.enumerated() {
            let name = SampleIndex.songName(URL(fileURLWithPath: e.path)) ?? e.group, k = fold(name)
            if clips[k] == nil { order.append(k); names[k] = name }
            clips[k, default: []].append(i)
        }
        map.songs = order.sorted().filter { clips[$0]!.count >= 2 }.map { Song(id: $0, name: names[$0]!, clips: clips[$0]!) }
        map.songOf = Dictionary(uniqueKeysWithValues: map.songs.enumerated().map { ($1.id, $0) })
        let n = map.songs.count
        guard n > 1 else { return map }

        let points = map.entries.map(point)
        var songIndex = [Int](repeating: -1, count: points.count)
        for (s, song) in map.songs.enumerated() { for c in song.clips { songIndex[c] = s } }
        let families = (0..<6).map { f in points.indices.filter { Int(points[$0].family) == f && songIndex[$0] >= 0 } }
        // For each clip, its nearest one in each of the other songs; for each pair of songs, the mean of that.
        nonisolated(unsafe) let sums = UnsafeMutablePointer<Float>.allocate(capacity: n * n)
        sums.initialize(repeating: 0, count: n * n)
        defer { sums.deallocate() }
        let songs = map.songs
        DispatchQueue.concurrentPerform(iterations: n) { a in
            var best = [Float](repeating: .infinity, count: n)
            for c in songs[a].clips {
                for i in 0..<n { best[i] = .infinity }
                for d in families[Int(points[c].family)] where songIndex[d] != a {
                    let v = distance(points[c], points[d])
                    if v < best[songIndex[d]] { best[songIndex[d]] = v }
                }
                for b in 0..<n where b != a { sums[a * n + b] += best[b].isFinite ? Float(exp(-Double(best[b]) / 4)) : 0 }
            }
            for b in 0..<n { sums[a * n + b] /= Float(max(1, songs[a].clips.count)) }
        }
        var like = [[Double]](repeating: [Double](repeating: 1, count: n), count: n)
        for a in 0..<n { for b in 0..<n where a != b { like[a][b] = Double(sums[a * n + b] + sums[b * n + a]) / 2 } }
        for a in 0..<n {
            map.songs[a].near = (0..<n).filter { $0 != a }.sorted { (like[a][$1], $0) < (like[a][$0], $1) }.prefix(8)
                .map { Link(song: $0, score: Int((like[a][$0] * 100).rounded())) }
        }
        let at = layout(like)
        for a in 0..<n { map.songs[a].x = at[a].x; map.songs[a].y = at[a].y }
        return map
    }

    /// Places the songs so that the alike ones fall close: classical scaling (always the same drawing for the same
    /// library) and then a little push so that no two are on top of each other.
    static func layout(_ like: [[Double]]) -> [SIMD2<Double>] {
        let n = like.count
        let flat = (0..<n).flatMap { a in (0..<n).filter { $0 != a }.map { like[a][$0] } }
        let lo = flat.min() ?? 0, hi = flat.max() ?? 1
        var b = like.enumerated().map { a, row in row.enumerated().map { c, v -> Double in
            guard a != c else { return 0 }
            let d = 0.15 + 1 - (v - lo) / max(1e-9, hi - lo)
            return -0.5 * d * d
        } }
        let rows = b.map { $0.reduce(0, +) / Double(n) }, mean = rows.reduce(0, +) / Double(n)
        for i in 0..<n { for j in 0..<n { b[i][j] += mean - rows[i] - rows[j] } }
        var axes: [[Double]] = []
        for k in 0..<2 {
            var v = (0..<n).map { sin(Double($0 * (k + 3) + 1)) }
            for _ in 0..<200 {
                for a in axes { let d = zip(a, v).reduce(0) { $0 + $1.0 * $1.1 }; for i in 0..<n { v[i] -= d * a[i] } }
                var w = b.map { zip($0, v).reduce(0) { $0 + $1.0 * $1.1 } }
                let len = w.reduce(0) { $0 + $1 * $1 }.squareRoot()
                guard len > 1e-12 else { break }
                for i in 0..<n { w[i] /= len }
                v = w
            }
            axes.append(v)
        }
        // By rank halfway: outliers do not squeeze the rest into a corner.
        func spread(_ v: [Double]) -> [Double] {
            let lo = v.min() ?? 0, hi = v.max() ?? 1
            var rank = [Double](repeating: 0, count: n)
            for (r, i) in v.indices.sorted(by: { (v[$0], $0) < (v[$1], $1) }).enumerated() { rank[i] = Double(r) / Double(max(1, n - 1)) }
            return v.indices.map { 0.35 * (v[$0] - lo) / max(1e-12, hi - lo) + 0.65 * rank[$0] }
        }
        let xs = spread(axes[0]), ys = spread(axes[1])
        var p = (0..<n).map { SIMD2(xs[$0], ys[$0]) }
        // Each name takes a box this size in a window of the usual width: the ones that touch are pushed apart
        // along the side where they overlap least.
        let box = SIMD2(0.134, 0.034)
        for _ in 0..<400 {
            var moved = false
            for i in 0..<n { for j in (i + 1)..<n {
                let d = p[j] - p[i], over = SIMD2(box.x - abs(d.x), box.y - abs(d.y))
                guard over.x > 0, over.y > 0 else { continue }
                moved = true
                if over.x / box.x < over.y / box.y {
                    let push = (d.x < 0 ? -1 : 1) * over.x * 0.3
                    p[i].x -= push; p[j].x += push
                } else {
                    let push = (d.y < 0 ? -1 : 1) * over.y * 0.3
                    p[i].y -= push; p[j].y += push
                }
            } }
            for i in 0..<n { p[i] = simd_clamp01(p[i]) }
            if !moved { break }
        }
        return p
    }

    private static func simd_clamp01(_ v: SIMD2<Double>) -> SIMD2<Double> { v.clamped(lowerBound: .zero, upperBound: .one) }

    // MARK: - Asking

    public func song(named name: String) -> Song? { songOf[Self.fold(name)].map { songs[$0] } }

    /// The song of an open session: the name without « (v3)», or the folder most of its clips come from.
    public func song(session title: String?, paths: [String]) -> Song? {
        if let title, let s = song(named: title.replacingOccurrences(of: #" \(v\d+\)$"#, with: "", options: .regularExpression)) { return s }
        var count: [String: Int] = [:]
        for p in paths { if let n = SampleIndex.songName(URL(fileURLWithPath: p)) { count[Self.fold(n), default: 0] += 1 } }
        return count.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { songOf[$0.key] }.map { songs[$0] }
    }

    /// The clips of a song: those of its latest version only (an old one repeats the same sounds).
    public func clips(_ s: Song) -> [SampleFeatures] {
        func version(_ e: SampleFeatures) -> Int {
            let folder = URL(fileURLWithPath: e.path).deletingLastPathComponent().lastPathComponent
            return Int(folder.split(separator: "v").last ?? "") ?? 0
        }
        let all = s.clips.map { entries[$0] }, last = all.map(version).max() ?? 0
        return all.filter { version($0) == last }
            .sorted { ($0.role.family, $0.role.rawValue, $0.name) < ($1.role.family, $1.role.rawValue, $1.name) }
    }

    /// The clips of other songs that sound most like this one, at most one per song.
    public func nearest(to e: SampleFeatures, count: Int = 8) -> [Match] {
        let mine = SampleIndex.songName(URL(fileURLWithPath: e.path)).map(Self.fold)
        let list = Similarity.nearest(to: e, in: entries, count: count * 12) {
            $0.role.family == e.role.family && SampleIndex.songName(URL(fileURLWithPath: $0.path)).map(Self.fold) != mine
        }
        var seen = Set<String>(), out: [Match] = []
        for m in list {
            let name = SampleIndex.songName(URL(fileURLWithPath: m.entry.path)) ?? m.entry.group
            guard seen.insert(Self.fold(name)).inserted else { continue }
            out.append(Match(entry: m.entry, song: name, score: Self.score(m.distance), reasons: m.reasons))
            if out.count == count { break }
        }
        return out
    }
}
