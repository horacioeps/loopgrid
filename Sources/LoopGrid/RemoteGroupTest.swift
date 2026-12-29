import Foundation
import LoopGridRemote

extension RemoteCLI {
    /// `remote-test`: SELECT over the network. Up to three cells on different tracks, together in one command.
    static func groupTest(_ filled: [(Int, Int)], send: (RemoteCommand) -> Void, state: @escaping () -> RemoteState?,
                          expect: (String, Double, () -> Bool) -> Void) {
        var picked: [GroupCommand.Cell] = []
        for (t, s) in filled where picked.count < 3 && !picked.contains(where: { $0.track == t }) {
            picked.append(.init(track: t, scene: s))
        }
        guard picked.count >= 2 else { return }
        send(.group(GroupCommand(.launch, picked)))
        expect("SELECT: launch \(picked.count) together", 6) { picked.allSatisfy { state()?.tracks[$0.track].playingSlot == $0.scene } }
        send(.group(GroupCommand(.perform, picked)))
        send(.group(GroupCommand(.release, picked)))
        send(.group(GroupCommand(.effect, picked, kind: 7, amount: 0.4, slot: 2, avoid: 1)))
        expect("SELECT: effect on their tracks", 2) {
            picked.allSatisfy { c in state()?.effects?[c.track].contains { $0.kind == 7 && abs($0.amount - 0.4) < 1e-9 } == true }
        }
        send(.group(GroupCommand(.effect, picked, kind: 7, amount: 0, slot: 2, avoid: 1)))
        send(.group(GroupCommand(.stop, picked)))
        expect("SELECT: stop together", 6) { picked.allSatisfy { state()?.tracks[$0.track].playingSlot == nil } }
    }
}
