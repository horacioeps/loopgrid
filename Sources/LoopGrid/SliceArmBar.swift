import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Mac bar: ARM (the next click on a clip arms it; also ⌥click) and SLICE ▸ PADS
/// (the trigger key, ⌘T): the armed clip's slices go to the pads and PADS opens.
struct SliceArmBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController

    init(model: AppModel) {
        self.model = model
        session = model.visibleSession
    }

    var body: some View {
        SliceArmControls(player: model.player, slices: session.drums.remoteSlices, height: barHeight, font: 11) {
            model.page = .pads
        }
        // Ñ arms, ´ slices (and ⌘T, as before).
        .barItem {
            KeyHint(.arm)
            if session.drums.remoteSlices?.armedName != nil { KeyHint(.slice) }
        }
        .background {
            Button("") {
                if session.drums.sliceArmed() { model.page = .pads }
            }
            .keyboardShortcut("t")
            .hidden()
        }
    }
}
