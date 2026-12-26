import Foundation

/// Filtro de la parrilla por compases: «2» deja a mano solo los loops de dos compases.
/// Las casillas no se mueven (cada una conserva su tecla): las demás se ven apagadas y ni las escenas, ni las partes,
/// ni AUTO las eligen. Un clic en una apagada la lanza igual.
extension SessionController {
    /// Compases de un loop. nil: golpe suelto, vacía o un largo que no son compases enteros.
    public func bars(_ id: SlotID) -> Int? {
        let info = slot(id)
        guard info.status == .ready, let plan = info.plan, plan.kind == .loop else { return nil }
        let b = plan.beats / 4
        return b >= 1 && b == b.rounded() ? Int(b) : nil
    }

    /// Los largos que hay en la parrilla y cuántos clips tiene cada uno.
    public var barsCounts: [Int: Int] {
        var n: [Int: Int] = [:]
        for t in 0..<Self.tracks { for s in 0..<Self.scenes { if let b = bars(SlotID(track: t, scene: s)) { n[b, default: 0] += 1 } } }
        return n
    }

    /// El filtro que manda ahora. Si en esta canción no hay clips de ese largo, ninguno.
    public var barsFilter: Int? { barsWanted.flatMap { barsCounts[$0] == nil ? nil : $0 } }

    public func passesFilter(_ id: SlotID) -> Bool {
        guard let f = barsFilter else { return true }
        return bars(id) == f
    }

    /// Todos → el largo menor → … → el mayor → todos.
    public func cycleBarsFilter() {
        let all = barsCounts.keys.sorted()
        setBarsFilter(barsFilter.map { f in all.first { $0 > f } } ?? (barsFilter == nil ? all.first : nil))
    }

    /// Con filtro, la fila que toca en cada columna: la de la escena si pasa; si no, la más cercana que pase
    /// (las columnas van por intensidad: la de al lado es la más parecida en fuerza). nil: ninguna pasa.
    func filteredScene(_ scene: Int, track t: Int) -> Int? {
        guard let f = barsFilter else { return scene }
        return (0..<Self.scenes).filter { bars(SlotID(track: t, scene: $0)) == f }.min { (abs($0 - scene), $0) < (abs($1 - scene), $1) }
    }
}
