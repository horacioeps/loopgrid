import Foundation
import LoopGridRemote

/// SELEC en el mezclador: la variación de varias pistas, en una sola orden. `clip` nil = soltar.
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

/// SELEC: varias casillas de la parrilla a la vez. La selección vive en cada pantalla (Mac o
/// iPad); aquí llega la lista de casillas con lo que hay que hacer.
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

    /// Casillas válidas, una por pista (si llegan dos de la misma pista, vale la última).
    static func groupIDs(_ cells: [GroupCommand.Cell]) -> [SlotID] {
        var byTrack: [Int: Int] = [:]
        for c in cells where (0..<tracks).contains(c.track) && (0..<scenes).contains(c.scene) { byTrack[c.track] = c.scene }
        return byTrack.keys.sorted().map { SlotID(track: $0, scene: byTrack[$0]!) }
    }

    /// Lanzar juntas: una sola orden, así caen todas en el mismo arranque cuantizado. Las demás
    /// pistas siguen como estaban.
    public func launchGroup(_ ids: [SlotID]) {
        let entries = ids.compactMap { id -> SceneBatch.Entry? in
            guard slot(id).status == .ready, let clip = clipBuffer(id) else { return nil }
            return SceneBatch.Entry(track: id.track, slot: id.scene, clip: clip)
        }
        guard !entries.isEmpty else { return }
        trace("ui", "SELEC: lanzar juntas", ["slots": ids.map { "\($0.track),\($0.scene)" }])
        mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries)))
    }

    /// Parar juntas, en el mismo compás.
    public func stopGroup(_ tracks: [Int]) {
        let entries = tracks.map { SceneBatch.Entry(track: $0, slot: -1, clip: nil) }
        // Con el transporte parado no hay nada que parar (y la orden de escena lo arrancaría).
        guard !entries.isEmpty, transportPlaying else { return }
        trace("ui", "SELEC: parar juntas", ["tracks": tracks])
        mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries)))
    }

    /// La variación (el modo y el tamaño de STUTTER) en todas a la vez, sobre el clip de cada
    /// casilla. Al soltar, cada pista vuelve a tempo; las que tienen un dedo encima (STUTTER) siguen.
    public func performGroup(_ ids: [SlotID], on: Bool) {
        let entries = ids.compactMap { id -> PerformBatch.Entry? in
            if on {
                guard slot(id).status == .ready, let clip = clipBuffer(id) else { return nil }
                return PerformBatch.Entry(track: id.track, clip: clip)
            }
            return stutterSlot[id.track] == nil ? PerformBatch.Entry(track: id.track, clip: nil) : nil
        }
        guard !entries.isEmpty else { return }
        trace("ui", on ? "SELEC: variación" : "SELEC: quitar variación",
              ["tracks": entries.map(\.track), "mode": "\(performMode)", "division": stutterDivision])
        mixer.send(.performBatch(PerformBatch(entries)))
    }

    /// El mismo efecto con el mismo mando en varias pistas. En cada una, el hueco que ya lo tiene;
    /// si no, uno vacío; si no, `slot` (o el siguiente que no tenga `avoid`, el otro efecto del grupo).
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
