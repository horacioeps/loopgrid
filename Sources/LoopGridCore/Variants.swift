import Foundation

/// REAL ↔ IMITADO en la misma casilla: un loop puede llevar sus imitaciones (las hace
/// `scripts/imitate_loops.py`) y se cambia de una a otra sin mover nada más. Si está sonando, la nueva
/// entra fundida en 6 ms y en el mismo punto del loop: se comparan a tiempo.
extension SlotInfo {
    /// Cuál de las versiones es la de ahora (0: el real); nil si solo hay una.
    public var variantIndex: Int? {
        guard variants.count > 1, let path else { return nil }
        let p = path.precomposedStringWithCanonicalMapping
        return variants.firstIndex { $0.path.precomposedStringWithCanonicalMapping == p }
    }

    /// El loop real de la casilla, suene la versión que suene: por él la conocen los paisajes, las
    /// partes de la canción y los parecidos.
    public var homePath: String? { variants.count > 1 ? variants[0].path : path }
}

extension SessionController {
    /// Las versiones que hay en la sesión, por su nombre y en orden (vacío: ninguna casilla lleva imitaciones).
    public var variantLabels: [String] {
        var out: [String] = []
        for row in slots { for s in row { for v in s.variants where s.variants.count > 1 && !out.contains(v.label) { out.append(v.label) } } }
        return out
    }

    /// La versión que llevan todas las casillas que tienen varias; nil si van mezcladas.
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
            trace("error", "falta la versión del loop", ["slot": "\(id.track),\(id.scene)", "path": v.path])
            return
        }
        trace("ui", "versión del loop", ["slot": "\(id.track),\(id.scene)", "label": v.label])
        load(URL(fileURLWithPath: v.path), into: id, kindOverride: info.kindOverride, autoPitch: info.autoPitch,
             degree: info.degree, variants: info.variants, keeping: info.status == .ready)
        onChange?()
    }

    /// La siguiente versión (después de la última, el real).
    public func cycleVariant(_ id: SlotID) {
        let info = slot(id)
        guard let i = info.variantIndex else { return }
        setVariant((i + 1) % info.variants.count, for: id)
    }

    /// Todas las casillas que la tengan (o solo las de una pista), a esa versión. Lo que suena, primero.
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
