import Foundation
import LoopGridRemote

extension RemoteCLI {
    /// `remote-test`: SELEC por la red. Hasta tres casillas de pistas distintas, juntas en una orden.
    static func groupTest(_ filled: [(Int, Int)], send: (RemoteCommand) -> Void, state: @escaping () -> RemoteState?,
                          expect: (String, Double, () -> Bool) -> Void) {
        var picked: [GroupCommand.Cell] = []
        for (t, s) in filled where picked.count < 3 && !picked.contains(where: { $0.track == t }) {
            picked.append(.init(track: t, scene: s))
        }
        guard picked.count >= 2 else { return }
        send(.group(GroupCommand(.launch, picked)))
        expect("SELEC: lanzar \(picked.count) juntas", 6) { picked.allSatisfy { state()?.tracks[$0.track].playingSlot == $0.scene } }
        send(.group(GroupCommand(.perform, picked)))
        send(.group(GroupCommand(.release, picked)))
        send(.group(GroupCommand(.effect, picked, kind: 7, amount: 0.4, slot: 2, avoid: 1)))
        expect("SELEC: efecto en sus pistas", 2) {
            picked.allSatisfy { c in state()?.effects?[c.track].contains { $0.kind == 7 && abs($0.amount - 0.4) < 1e-9 } == true }
        }
        send(.group(GroupCommand(.effect, picked, kind: 7, amount: 0, slot: 2, avoid: 1)))
        send(.group(GroupCommand(.stop, picked)))
        expect("SELEC: parar juntas", 6) { picked.allSatisfy { state()?.tracks[$0.track].playingSlot == nil } }
    }
}
