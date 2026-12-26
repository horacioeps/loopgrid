import Foundation

/// Lo que se le pide a los clips para tenerlos a mano. Lo que está a nil no filtra; lo demás se suma.
public struct GridFilter: Equatable, Sendable {
    /// Suave, media y fuerte: tercios de cada columna, no de la canción entera. Así todas las pistas tienen de las tres.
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

/// Filtros de la parrilla: compases, intensidad y parte de la canción.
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

    /// Suave, media o fuerte dentro de su columna, por la misma medida con la que se ordena. Escena → nivel.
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

    /// El filtro que manda ahora. Lo que en esta canción no tiene ningún clip no cuenta.
    public var filter: GridFilter {
        var f = filterWanted
        if let b = f.bars, barsCounts[b] == nil { f.bars = nil }
        if let p = f.part, !songSections.contains(p) { f.part = nil }
        return f
    }

    /// Las casillas que pasan el filtro. nil: no hay filtro.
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

    /// Todos → el largo menor → … → el mayor → todos. Los otros dos, igual.
    public func cycleBarsFilter() { filterWanted.bars = Self.next(filter.bars, barsCounts.keys.sorted()) }
    public func cycleLevelFilter() { filterWanted.level = Self.next(filter.level, GridFilter.Level.allCases) }
    public func cyclePartFilter() { filterWanted.part = Self.next(filter.part, songSections) }

    private static func next<T: Equatable>(_ now: T?, _ all: [T]) -> T? {
        guard let now, let i = all.firstIndex(of: now) else { return all.first }
        return i + 1 < all.count ? all[i + 1] : nil
    }

    /// Con filtro, la fila que toca en cada columna: la de la escena si pasa; si no, la más cercana que pase
    /// (las columnas van por intensidad: la de al lado es la más parecida en fuerza). nil: ninguna pasa.
    static func nearest(_ scene: Int, track t: Int, in pass: Set<SlotID>?) -> Int? {
        guard let pass else { return scene }
        return (0..<scenes).filter { pass.contains(SlotID(track: t, scene: $0)) }.min { (abs($0 - scene), $0) < (abs($1 - scene), $1) }
    }
}
