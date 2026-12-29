import Foundation
import LoopGridRemote

/// SELECT in the mixer: the variation of several tracks, in a single command. `clip` nil = release.
public final class PerformBatch: @unchecked Sendable {
    public struct Entry: Sendable {
        public var track: Int
        public var clip: ClipBuffer?
        public init(track: Int, clip: ClipBuffer?) {
            self.track = track
            self.clip = clip
        }
    }

    public let entries: [Entry]
    public init(_ entries: [Entry]) { self.entries = entries }
}

/// SELECT: several grid cells at once. The selection lives on each screen (Mac or
/// iPad); here arrives the list of cells with what has to be done.
extension SessionController {
    public func applyGroup(_ g: GroupCommand) {
        let ids = Self.groupIDs(g.cells)
        guard !ids.isEmpty else { return }
        switch g.action {
        case .launch: launchGroup(ids)
        case .stop: stopGroup(ids.map(\.track))
        case .perform: performGroup(ids, on: true)
        case .release: performGroup(ids, on: false)
        case .effect:
            guard let k = g.kind.flatMap(EffectKind.init(rawValue:)), k != .none else { return }
            groupEffect(ids.map(\.track), kind: k, amount: g.amount ?? 0, slot: g.slot ?? 2,
                        avoid: g.avoid.flatMap(EffectKind.init(rawValue:)))
        }
    }

    /// Valid cells, one per track (if two of the same track arrive, the last one wins).
    static func groupIDs(_ cells: [GroupCommand.Cell]) -> [SlotID] {
        var byTrack: [Int: Int] = [:]
        for c in cells where (0..<tracks).contains(c.track) && (0..<scenes).contains(c.scene) { byTrack[c.track] = c.scene }
        return byTrack.keys.sorted().map { SlotID(track: $0, scene: byTrack[$0]!) }
    }

    /// Launch together: a single command, so all land on the same quantized start. The other
    /// tracks stay as they were.
    public func launchGroup(_ ids: [SlotID]) {
        let entries = ids.compactMap { id -> SceneBatch.Entry? in
            guard slot(id).status == .ready, let clip = clipBuffer(id) else { return nil }
            return SceneBatch.Entry(track: id.track, slot: id.scene, clip: clip)
        }
        guard !entries.isEmpty else { return }
        trace("ui", "SELECT: launch together", ["slots": ids.map { "\($0.track),\($0.scene)" }])
        mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries)))
    }

    /// Stop together, on the same bar.
    public func stopGroup(_ tracks: [Int]) {
        let entries = tracks.map { SceneBatch.Entry(track: $0, slot: -1, clip: nil) }
        // With the transport stopped there's nothing to stop (and the scene command would start it).
        guard !entries.isEmpty, transportPlaying else { return }
        trace("ui", "SELECT: stop together", ["tracks": tracks])
        mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries)))
    }

    /// The variation (STUTTER's mode and size) on all of them at once, over each cell's
    /// clip. On release, each track returns to tempo; those with a finger on them (STUTTER) carry on.
    public func performGroup(_ ids: [SlotID], on: Bool) {
        let entries = ids.compactMap { id -> PerformBatch.Entry? in
            if on {
                guard slot(id).status == .ready, let clip = clipBuffer(id) else { return nil }
                return PerformBatch.Entry(track: id.track, clip: clip)
            }
            return stutterSlot[id.track] == nil ? PerformBatch.Entry(track: id.track, clip: nil) : nil
        }
        guard !entries.isEmpty else { return }
        trace("ui", on ? "SELECT: variation" : "SELECT: remove variation",
              ["tracks": entries.map(\.track), "mode": "\(performMode)", "division": stutterDivision])
        mixer.send(.performBatch(PerformBatch(entries)))
    }

    /// The same effect with the same knob on several tracks. On each, the slot that already has it;
    /// otherwise, an empty one; otherwise, `slot` (or the next without `avoid`, the group's other effect).
    public func groupEffect(_ tracks: [Int], kind: EffectKind, amount: Double, slot: Int, avoid: EffectKind? = nil) {
        for t in tracks where (0..<Self.tracks).contains(t) {
            let s = groupEffectSlot(t, kind: kind, slot: slot, avoid: avoid)
            setEffect(t, slot: s, kind: kind)
            setEffectOn(t, slot: s, on: true)
            setEffectAmount(t, slot: s, amount: amount)
        }
    }

    func groupEffectSlot(_ t: Int, kind: EffectKind, slot: Int, avoid: EffectKind?) -> Int {
        let row = effects[t]
        if let i = row.firstIndex(where: { $0.kind == kind }) { return i }
        if let i = row.firstIndex(where: { $0.kind == .none }) { return i }
        let hint = (0..<Mixer.effectSlots).contains(slot) ? slot : Mixer.effectSlots - 1
        let order = [hint] + (0..<Mixer.effectSlots).reversed().filter { $0 != hint }
        return order.first { row[$0].kind != avoid } ?? hint
    }
}
