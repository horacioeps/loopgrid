import Foundation

/// One effect slot of one track.
public struct FXSlotRef: Codable, Hashable, Sendable {
    public var track: Int
    public var slot: Int
    public init(track: Int, slot: Int) {
        self.track = track
        self.slot = slot
    }
}

/// The two effects of a track's 2D surface: X with the finger across, Y with the finger up and down.
/// They usually belong to the track itself, but either can be from another one.
public struct FXPad: Codable, Hashable, Sendable {
    public var x: FXSlotRef
    public var y: FXSlotRef
    public init(x: FXSlotRef, y: FXSlotRef) {
        self.x = x
        self.y = y
    }

    /// As a number, for `param("fx/<track>/xy")`: two digits (track, slot) for X and two for Y.
    public var code: Double { Double((x.track * 10 + x.slot) * 100 + y.track * 10 + y.slot) }

    /// nil if the number is not a pair of two different slots that exist.
    public init?(code: Double, tracks: Int = 8, slots: Int = 3) {
        guard code >= 0, code < 10_000 else { return nil }
        let c = Int(code)
        func ref(_ n: Int) -> FXSlotRef { FXSlotRef(track: n / 10, slot: n % 10) }
        self.init(x: ref(c / 100), y: ref(c % 100))
        guard isValid(tracks: tracks, slots: slots) else { return nil }
    }

    public func isValid(tracks: Int = 8, slots: Int = 3) -> Bool {
        x != y && [x, y].allSatisfy { (0..<tracks).contains($0.track) && (0..<slots).contains($0.slot) }
    }

    /// The same pair with `ref` on one axis. If it was on the other one, they swap.
    public func setting(_ ref: FXSlotRef, onX: Bool) -> FXPad {
        if onX { return FXPad(x: ref, y: ref == y ? x : y) }
        return FXPad(x: ref == x ? y : x, y: ref)
    }

    /// What the surface of `track` moves: the chosen pair or, if none was chosen, the first two slots
    /// with an effect. nil if there are not two effects to move (then FX opens the panel).
    /// `kinds`: the effect in each slot of each track (0, none).
    public static func resolve(track: Int, chosen: FXPad?, kinds: [[Int]]) -> FXPad? {
        func used(_ r: FXSlotRef) -> Bool {
            kinds.indices.contains(r.track) && kinds[r.track].indices.contains(r.slot) && kinds[r.track][r.slot] != 0
        }
        if let chosen { return used(chosen.x) && used(chosen.y) ? chosen : nil }
        guard kinds.indices.contains(track) else { return nil }
        let slots = kinds[track].indices.filter { kinds[track][$0] != 0 }
        guard slots.count >= 2 else { return nil }
        return FXPad(x: .init(track: track, slot: slots[0]), y: .init(track: track, slot: slots[1]))
    }
}
