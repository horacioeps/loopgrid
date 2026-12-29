import Foundation

/// What is asked of clips to keep them at hand. What is nil doesn't filter; the rest adds up.
public struct GridFilter: Equatable, Sendable {
    /// Soft, medium and strong: thirds of each column, not of the whole song. So all tracks have all three.
    public enum Level: Int, CaseIterable, Sendable { case soft, medium, loud }

    public var bars: Int?
    public var level: Level?
    /// «estrofa», «estribillo»… (`SongStructure`).
    public var part: String?

    public init(bars: Int? = nil, level: Level? = nil, part: String? = nil) {
        self.bars = bars
        self.level = level
        self.part = part
    }

    public var isEmpty: Bool { self == GridFilter() }
}

/// Grid filters: bars, intensity and song part.
/// Cells don't move (each keeps its key): the others look dimmed and neither scenes, nor parts,
/// nor AUTO choose them. A click on a dimmed one launches it anyway.
extension SessionController {
    /// Bars of a loop. nil: single hit, empty or a length that isn't whole bars.
    public func bars(_ id: SlotID) -> Int? {
        let info = slot(id)
        guard info.status == .ready, let plan = info.plan, plan.kind == .loop else { return nil }
        let b = plan.beats / 4
        return b >= 1 && b == b.rounded() ? Int(b) : nil
    }

    /// The lengths there are in the grid and how many clips each one has.
    public var barsCounts: [Int: Int] {
        var n: [Int: Int] = [:]
        for t in 0..<Self.tracks { for s in 0..<Self.scenes { if let b = bars(SlotID(track: t, scene: s)) { n[b, default: 0] += 1 } } }
        return n
    }

    /// Soft, medium or strong within its column, by the same measure used to sort. Scene → level.
    public func levels(track t: Int) -> [Int: GridFilter.Level] {
        let all = (0..<Self.scenes).compactMap { s -> (Double, Int)? in
            let info = slot(SlotID(track: t, scene: s))
            guard info.status == .ready, let v = info.variants.first?.intensity ?? info.analysis?.intensity else { return nil }
            return (v, s)
        }.sorted { $0 < $1 }
        return Dictionary(uniqueKeysWithValues: all.enumerated().map { i, e in (e.1, GridFilter.Level(rawValue: i * 3 / all.count)!) })
    }

    public func part(_ id: SlotID) -> String? {
        let info = slot(id)
        return info.status == .ready ? info.homePath.flatMap { SongStructure.section(path: $0) } : nil
    }

    /// The filter in charge now. What has no clip in this song doesn't count.
    public var filter: GridFilter {
        var f = filterWanted
        if let b = f.bars, barsCounts[b] == nil { f.bars = nil }
        if let p = f.part, !songSections.contains(p) { f.part = nil }
        return f
    }

    /// The cells that pass the filter. nil: no filter.
    public func filterPass(_ only: GridFilter? = nil) -> Set<SlotID>? {
        let f = only ?? filter
        guard !f.isEmpty else { return nil }
        var out = Set<SlotID>()
        for t in 0..<Self.tracks {
            let level = f.level == nil ? [:] : levels(track: t)
            for s in 0..<Self.scenes {
                let id = SlotID(track: t, scene: s)
                if slot(id).status == .ready, f.bars == nil || bars(id) == f.bars, f.level == nil || level[s] == f.level, f.part == nil || part(id) == f.part { out.insert(id) }
            }
        }
        return out
    }

    /// All → the shortest length → … → the longest → all. The other two, the same.
    public func cycleBarsFilter() { filterWanted.bars = Self.next(filter.bars, barsCounts.keys.sorted()) }
    public func cycleLevelFilter() { filterWanted.level = Self.next(filter.level, GridFilter.Level.allCases) }
    public func cyclePartFilter() { filterWanted.part = Self.next(filter.part, songSections) }

    private static func next<T: Equatable>(_ now: T?, _ all: [T]) -> T? {
        guard let now, let i = all.firstIndex(of: now) else { return all.first }
        return i + 1 < all.count ? all[i + 1] : nil
    }

    /// With a filter, the row for each column: the scene's if it passes; if not, the closest that does
    /// (columns are ordered by intensity: the adjacent one is the closest in strength). nil: none passes.
    static func nearest(_ scene: Int, track t: Int, in pass: Set<SlotID>?) -> Int? {
        guard let pass else { return scene }
        return (0..<scenes).filter { pass.contains(SlotID(track: t, scene: $0)) }.min { (abs($0 - scene), $0) < (abs($1 - scene), $1) }
    }
}
