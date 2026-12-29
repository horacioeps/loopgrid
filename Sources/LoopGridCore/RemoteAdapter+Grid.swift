import Foundation
import LoopGridRemote

extension RemoteAdapter {
    /// Filters, parts, sequences and clip clocks, for the iPad.
    static func grid(_ s: SessionController) -> RemoteGrid {
        let f = s.filter, pass = s.filterPass(), tracks = 0..<SessionController.tracks
        func remote(_ q: ColumnSequence) -> RemoteGrid.Sequence { .init(label: q.label, bars: q.bars) }
        return RemoteGrid(
            bars: f.bars, level: f.level?.rawValue, part: f.part,
            barsChoices: s.barsCounts.sorted { $0.key < $1.key }.map { .init(bars: $0.key, clips: $0.value) },
            parts: s.songSections,
            pass: pass.map { p in tracks.map { t in (0..<SessionController.scenes).reduce(0) { p.contains(SlotID(track: t, scene: $1)) ? $0 | 1 << $1 : $0 } } },
            favorites: tracks.map { s.sequences.favorites[$0].map(remote) },
            suggested: tracks.map { t in s.sequences.suggestions(t).filter { !s.sequences.favorites[t].contains($0) }.map(remote) },
            running: tracks.map { t in s.sequences.running[t].map { .init(sequence: remote($0.sequence), step: $0.step) } },
            clocks: tracks.map { t in
                let id = s.playingSlot[t].map { SlotID(track: t, scene: $0) }, wait = s.queuedSlot[t] == nil ? nil : s.queuedBeats[t]
                return .init(start: id == nil ? nil : s.startBeats[t], length: id.flatMap { s.lengthBeats($0) },
                             loops: id.map { s.slot($0).plan?.kind == .loop } ?? true, waitFrom: wait?.from, waitAt: wait?.at)
            })
    }

    /// `param("filter/bars")` (0: all), `param("filter/level")` (-1: any), `param("filter/part/<nombre>")`
    /// (no name: all) and `param("filter/clear")`.
    static func applyFilter(_ p: [String], value: Double, to s: SessionController) {
        switch p.first ?? "" {
        case "bars": s.filterWanted.bars = value >= 1 ? Int(value) : nil
        case "level": s.filterWanted.level = value >= 0 ? GridFilter.Level(rawValue: Int(value)) : nil
        case "part": s.filterWanted.part = p.count > 1 ? p[1] : nil
        case "clear": s.filterWanted = GridFilter()
        default: trace("remote", "unknown filter", ["target": p.joined(separator: "/")])
        }
    }
}
