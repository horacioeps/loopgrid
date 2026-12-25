import Foundation

/// La vista «Siguientes» de PAISAJES, en cuentas (sin interfaz, para probarla): el paisaje del
/// centro, sus mejores siguientes con una palabra del porqué, el rastro de los últimos por los que
/// se pasó y dónde va cada cosa. Con 5 o con 150 paisajes se ven siempre como mucho 5 siguientes.
public extension RemoteLandscapes {
    /// Un paisaje al que ir desde el del centro.
    struct Next: Sendable, Equatable {
        public var scape: Int
        public var link: Link
        /// El porqué en dos o tres palabras («misma tonalidad», «sube la energía»…).
        public var word: String
    }

    /// El del centro: el actual o, si no hay, el último guardado.
    var center: Int? {
        if let c = current, scape(c) != nil { return c }
        return scapes.last?.id
    }

    /// Los `limit` mejores siguientes de `id`, de mejor a peor nota: las transiciones vividas que
    /// salen de él y las posibles en cualquier sentido (una por destino, la de mejor nota).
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

    /// La parte que más pesa en la nota, en pocas palabras (la frase entera es `Link.reason`).
    func word(_ l: Link, from a: Int, to b: Int) -> String {
        // La tonalidad suele ser la misma en todos: solo se dice si choca.
        if let k = l.part(.key), k < 50 { return l.fact(.keyRelation) == 3 ? "tono lejano" : "choca el tono" }
        let parts: [Part] = [.energy, .timbre, .splice, .history, .tracks]
        guard let top = parts.compactMap({ p in l.part(p).map { (p, $0) } }).max(by: { $0.1 < $1.1 })?.0 else {
            return l.part(.key) != nil ? "encaja el tono" : l.lived > 0 ? "ya la tocaste" : "posible"
        }
        switch top {
        case .key: return "encaja el tono"
        case .energy:
            guard let ea = scape(a)?.energy, let eb = scape(b)?.energy else { return "energía pareja" }
            return eb - ea >= 4 ? "sube la energía" : eb - ea <= -4 ? "baja la energía" : "misma energía"
        case .tracks:
            let c = l.fact(.changed) ?? 1
            return c <= 1 ? "cambia 1 pista" : "cambian \(c) pistas"
        case .timbre: return "timbre continuo"
        case .history: return "ya la tocaste"
        case .splice: return "empalme limpio"
        }
    }

    /// Por dónde se llegó a `id` (del más antiguo al más reciente), para cuando la vista no lo ha
    /// visto pasar: hacia atrás por las transiciones vividas, cogiendo el paisaje más reciente.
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

/// Dónde va cada cosa en «Siguientes»: el del centro a la izquierda y los siguientes en una
/// columna a la derecha, de mejor (arriba) a peor, un poco en abanico. Las líneas van del centro
/// a cada uno y no se cruzan (el orden vertical se mantiene); ninguna caja pisa a otra.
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
        /// El del centro: miniatura de ancho `center.w` y alto `center.w * aspect`, con su rótulo encima.
        public var center: Box
        public var nexts: [Box]
    }

    /// Alto del rótulo encima de la miniatura del centro.
    public static let label = 30.0
    public static let gap = 12.0

    /// `aspect`: alto/ancho de una miniatura.
    public static func frames(nexts n: Int, width W: Double, height H: Double, aspect: Double = 0.78) -> Frames {
        let narrow = W < 640
        let nextsW = n == 0 ? 0 : narrow ? W * 0.5 : min(W * 0.42, 440)
        let linkW = n == 0 ? 0 : narrow ? max(24, W * 0.07) : max(60, W * 0.1)
        let centerSpace = max(40, W - nextsW - linkW)
        // El del centro: lo más grande que quepa (y no más de la mitad del ancho).
        let cw = max(40, min(centerSpace, W * 0.4, (H - label) / aspect))
        let ch = cw * aspect + label
        let center = Box(x: n == 0 ? (W - cw) / 2 : max(0, (centerSpace - cw) / 2), y: max(0, (H - ch) / 2), w: cw, h: ch)
        guard n > 0 else { return Frames(center: center, nexts: []) }
        // Los siguientes: cada uno un hueco igual, sin pasar de un tercio del alto (con 1 o 2 no se hacen enormes).
        let slot = min((H - gap * Double(n - 1)) / Double(n), H * 0.34)
        let total = slot * Double(n) + gap * Double(n - 1)
        let top = (H - total) / 2
        let fan = min(36, linkW * 0.45)
        let x0 = W - nextsW
        let nexts = (0..<n).map { i -> Box in
            // En abanico: los de los extremos, un poco más cerca del centro.
            let rel = n == 1 ? 0 : Double(i) / Double(n - 1) * 2 - 1
            let dx = fan * rel * rel
            return Box(x: x0 - dx, y: top + Double(i) * (slot + gap), w: nextsW, h: slot)
        }
        return Frames(center: center, nexts: nexts)
    }
}
