import Foundation

/// SELECT: one command for several grid cells at once. It goes in a single message (and in
/// a single command to the mixer) so that all start, or are released, on the same sample.
public struct GroupCommand: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable {
        /// Launch together, with the same quantized start.
        case launch
        /// Stop their tracks, on the same bar.
        case stop
        /// Variation: the chosen STUTTER mode (and its size) on all at once.
        case perform
        /// Remove the variation: they return to tempo.
        case release
        /// The same effect, with the same knob, on the tracks of all of them.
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
    /// Effect: number in `EffectCatalog`.
    public var kind: Int?
    /// Effect: knob, 0...1.
    public var amount: Double?
    /// Effect: slot (0...2) used if the track doesn't already have it.
    public var slot: Int?
    /// Effect: the group's other effect; its slot is not overwritten.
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

/// What is marked in SELECT, the same on the Mac and the iPad. One cell per track: a track
/// only plays one clip at a time, and effects and variation go per track. Marking another cell
/// of the same track moves the mark.
public struct GroupSelection: Equatable, Sendable {
    public static let tracks = 8

    /// Marked scene on each track.
    public private(set) var scenes: [Int?] = Array(repeating: nil, count: GroupSelection.tracks)
    /// HOLD: the variation carries on without the finger until removed.
    public private(set) var latched = false
    /// VARY held with the finger (or the mouse).
    public private(set) var held = false
    /// The group's two effect knobs (X and Y of the 2D pad): effect and value.
    public private(set) var fxKinds = [1, 3]
    public private(set) var fxAmounts = [0.0, 0.0]

    public init() {}

    public var cells: [GroupCommand.Cell] {
        scenes.enumerated().compactMap { t, s in s.map { GroupCommand.Cell(track: t, scene: $0) } }
    }
    public var isEmpty: Bool { scenes.allSatisfy { $0 == nil } }
    public var count: Int { scenes.compactMap { $0 }.count }
    /// The variation is playing (with the finger or held).
    public var active: Bool { latched || held }

    public func contains(track: Int, scene: Int) -> Bool {
        scenes.indices.contains(track) && scenes[track] == scene
    }

    /// Marks or unmarks. With the variation playing, the new cell joins it and the outgoing one leaves.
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

    /// Clear: marks gone, and the variation if it was playing.
    public mutating func clear() -> [GroupCommand] {
        let out = active && !isEmpty ? [GroupCommand(.release, cells)] : []
        scenes = Array(repeating: nil, count: Self.tracks)
        latched = false
        held = false
        return out
    }

    public func launch() -> [GroupCommand] { isEmpty ? [] : [GroupCommand(.launch, cells)] }

    /// Stop: tracks stop on their bar and the variation is removed at once.
    public mutating func stop() -> [GroupCommand] {
        guard !isEmpty else { return [] }
        var out = active ? [GroupCommand(.release, cells)] : []
        out.append(GroupCommand(.stop, cells))
        latched = false
        held = false
        return out
    }

    /// VARY: while held. With HOLD on, releasing doesn't remove it.
    public mutating func hold(_ on: Bool) -> [GroupCommand] {
        let wasActive = active
        held = on
        if on { return isEmpty || wasActive ? [] : [GroupCommand(.perform, cells)] }
        return latched || isEmpty ? [] : [GroupCommand(.release, cells)]
    }

    /// HOLD: the variation locked until removed.
    public mutating func setLatched(_ on: Bool) -> [GroupCommand] {
        let wasActive = active
        latched = on
        if on { return isEmpty || wasActive ? [] : [GroupCommand(.perform, cells)] }
        return held || isEmpty ? [] : [GroupCommand(.release, cells)]
    }

    /// Change a knob's effect (0 = X, 1 = Y): the previous one goes back to zero and the new one
    /// takes the knob's value.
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

    /// The X knob goes to the third slot if the track lacks that effect; the Y, to the second.
    func effect(_ i: Int, amount: Double? = nil) -> GroupCommand? {
        isEmpty ? nil : GroupCommand(.effect, cells, kind: fxKinds[i], amount: amount ?? fxAmounts[i], slot: i == 0 ? 2 : 1,
                                     avoid: fxKinds[1 - i])
    }
}
