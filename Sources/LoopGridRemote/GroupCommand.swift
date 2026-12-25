import Foundation

/// SELEC: una orden para varias casillas de la parrilla a la vez. Va en un solo mensaje (y en
/// una sola orden al mezclador) para que todas arranquen, o se suelten, en la misma muestra.
public struct GroupCommand: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable {
        /// Lanzar juntas, con el mismo arranque cuantizado.
        case launch
        /// Parar sus pistas, en el mismo compás.
        case stop
        /// Variación: el modo de STUTTER elegido (y su tamaño) en todas a la vez.
        case perform
        /// Quitar la variación: vuelven a tempo.
        case release
        /// El mismo efecto, con el mismo mando, en las pistas de todas.
        case effect
    }

    public struct Cell: Codable, Sendable, Equatable, Hashable {
        public var track: Int
        public var scene: Int
        public init(track: Int, scene: Int) {
            self.track = track
            self.scene = scene
        }
    }

    public var action: Action
    public var cells: [Cell]
    /// Efecto: número de `EffectCatalog`.
    public var kind: Int?
    /// Efecto: mando, 0...1.
    public var amount: Double?
    /// Efecto: hueco (0...2) que se usa si la pista no lo tiene ya puesto.
    public var slot: Int?
    /// Efecto: el otro efecto del grupo; su hueco no se pisa.
    public var avoid: Int?

    public init(_ action: Action, _ cells: [Cell], kind: Int? = nil, amount: Double? = nil, slot: Int? = nil, avoid: Int? = nil) {
        self.action = action
        self.cells = cells
        self.kind = kind
        self.amount = amount
        self.slot = slot
        self.avoid = avoid
    }
}

/// Lo que hay marcado en SELEC, igual en el Mac y en el iPad. Una casilla por pista: una pista
/// solo suena un clip a la vez, y los efectos y la variación van por pista. Marcar otra casilla
/// de la misma pista mueve la marca.
public struct GroupSelection: Equatable, Sendable {
    public static let tracks = 8

    /// Escena marcada en cada pista.
    public private(set) var scenes: [Int?] = Array(repeating: nil, count: GroupSelection.tracks)
    /// FIJO: la variación sigue sin el dedo hasta quitarla.
    public private(set) var latched = false
    /// VARIAR mantenido con el dedo (o el ratón).
    public private(set) var held = false
    /// Los dos mandos de efecto del grupo (X e Y del Pad 2D): efecto y valor.
    public private(set) var fxKinds = [1, 3]
    public private(set) var fxAmounts = [0.0, 0.0]

    public init() {}

    public var cells: [GroupCommand.Cell] {
        scenes.enumerated().compactMap { t, s in s.map { GroupCommand.Cell(track: t, scene: $0) } }
    }
    public var isEmpty: Bool { scenes.allSatisfy { $0 == nil } }
    public var count: Int { scenes.compactMap { $0 }.count }
    /// La variación está sonando (con el dedo o fija).
    public var active: Bool { latched || held }

    public func contains(track: Int, scene: Int) -> Bool {
        scenes.indices.contains(track) && scenes[track] == scene
    }

    /// Marca o desmarca. Con la variación sonando, la casilla nueva entra en ella y la que sale la deja.
    public mutating func toggle(track: Int, scene: Int) -> [GroupCommand] {
        guard scenes.indices.contains(track) else { return [] }
        let cell = GroupCommand.Cell(track: track, scene: scene)
        if scenes[track] == scene {
            scenes[track] = nil
            return active ? [GroupCommand(.release, [cell])] : []
        }
        scenes[track] = scene
        return active ? [GroupCommand(.perform, [cell])] : []
    }

    /// Limpiar: fuera las marcas, y la variación si sonaba.
    public mutating func clear() -> [GroupCommand] {
        let out = active && !isEmpty ? [GroupCommand(.release, cells)] : []
        scenes = Array(repeating: nil, count: Self.tracks)
        latched = false
        held = false
        return out
    }

    public func launch() -> [GroupCommand] { isEmpty ? [] : [GroupCommand(.launch, cells)] }

    /// Parar: las pistas paran en su compás y la variación se quita ya.
    public mutating func stop() -> [GroupCommand] {
        guard !isEmpty else { return [] }
        var out = active ? [GroupCommand(.release, cells)] : []
        out.append(GroupCommand(.stop, cells))
        latched = false
        held = false
        return out
    }

    /// VARIAR: mientras se mantiene. Con FIJO puesto, soltar no la quita.
    public mutating func hold(_ on: Bool) -> [GroupCommand] {
        let wasActive = active
        held = on
        if on { return isEmpty || wasActive ? [] : [GroupCommand(.perform, cells)] }
        return latched || isEmpty ? [] : [GroupCommand(.release, cells)]
    }

    /// FIJO: la variación enganchada hasta quitarla.
    public mutating func setLatched(_ on: Bool) -> [GroupCommand] {
        let wasActive = active
        latched = on
        if on { return isEmpty || wasActive ? [] : [GroupCommand(.perform, cells)] }
        return held || isEmpty ? [] : [GroupCommand(.release, cells)]
    }

    /// Cambiar el efecto de un mando (0 = X, 1 = Y): el de antes vuelve a cero y el nuevo
    /// toma el valor del mando.
    public mutating func setEffect(_ i: Int, kind: Int) -> [GroupCommand] {
        guard fxKinds.indices.contains(i), kind != fxKinds[i], kind != fxKinds[1 - i] else { return [] }
        var out: [GroupCommand] = []
        if fxAmounts[i] > 0, let c = effect(i, amount: 0) { out.append(c) }
        fxKinds[i] = kind
        if let c = effect(i) { out.append(c) }
        return out
    }

    public mutating func setAmount(_ i: Int, _ value: Double) -> [GroupCommand] {
        guard fxAmounts.indices.contains(i) else { return [] }
        fxAmounts[i] = min(1, max(0, value))
        return effect(i).map { [$0] } ?? []
    }

    /// El mando X va al tercer hueco si la pista no tiene ese efecto; el Y, al segundo.
    func effect(_ i: Int, amount: Double? = nil) -> GroupCommand? {
        isEmpty ? nil : GroupCommand(.effect, cells, kind: fxKinds[i], amount: amount ?? fxAmounts[i], slot: i == 0 ? 2 : 1,
                                     avoid: fxKinds[1 - i])
    }
}
