import Foundation

/// REAL ↔ CLONE in the same cell: a loop can carry its clones (made by
/// `scripts/imitate_loops.py`) and you switch from one to another without moving anything else. If playing, the
/// new one crossfades in over 6 ms at the same point of the loop: they are compared in time.
extension SlotInfo {
    /// Which version is the current one (0: the real one); nil if there is only one.
    public var variantIndex: Int? {
        guard variants.count > 1, let path else { return nil }
        let p = path.precomposedStringWithCanonicalMapping
        return variants.firstIndex { $0.path.precomposedStringWithCanonicalMapping == p }
    }

    /// The real loop of the cell, whichever version is playing: landscapes, song
    /// parts and similarity know it by that one.
    public var homePath: String? { variants.count > 1 ? variants[0].path : path }
}

extension SessionController {
    /// The versions in the session, by name and in order (empty: no cell has clones).
    public var variantLabels: [String] {
        var out: [String] = []
        for row in slots { for s in row { for v in s.variants where s.variants.count > 1 && !out.contains(v.label) { out.append(v.label) } } }
        return out
    }

    /// The version shared by all the cells that have several; nil if they are mixed.
    public var commonVariant: String? {
        var seen: String?
        for row in slots {
            for s in row {
                guard let i = s.variantIndex else { continue }
                if let seen, seen != s.variants[i].label { return nil }
                seen = s.variants[i].label
            }
        }
        return seen
    }

    public func setVariant(_ index: Int, for id: SlotID) {
        let info = slot(id)
        guard info.variants.indices.contains(index), info.variantIndex != index else { return }
        let v = info.variants[index]
        guard FileManager.default.fileExists(atPath: v.path) else {
            trace("error", "the version of the loop is missing", ["slot": "\(id.track),\(id.scene)", "path": v.path])
            return
        }
        trace("ui", "version of the loop", ["slot": "\(id.track),\(id.scene)", "label": v.label])
        load(URL(fileURLWithPath: v.path), into: id, kindOverride: info.kindOverride, autoPitch: info.autoPitch,
             degree: info.degree, variants: info.variants, keeping: info.status == .ready)
        onChange?()
    }

    /// The next version (after the last one, the real one).
    public func cycleVariant(_ id: SlotID) {
        let info = slot(id)
        guard let i = info.variantIndex else { return }
        setVariant((i + 1) % info.variants.count, for: id)
    }

    /// All cells that have it (or just those of one track), to that version. What is playing, first.
    public func setVariants(_ label: String, track: Int? = nil) {
        var ids: [SlotID] = []
        for t in 0..<Self.tracks where track == nil || track == t {
            for s in 0..<Self.scenes { ids.append(SlotID(track: t, scene: s)) }
        }
        for id in ids.filter({ playingSlot[$0.track] == $0.scene }) + ids.filter({ playingSlot[$0.track] != $0.scene }) {
            if let i = slot(id).variants.firstIndex(where: { $0.label == label }) { setVariant(i, for: id) }
        }
    }

    public func cycleVariants() {
        let all = variantLabels
        guard !all.isEmpty else { return }
        let now = commonVariant.flatMap { all.firstIndex(of: $0) } ?? -1
        setVariants(all[(now + 1) % all.count])
    }
}
