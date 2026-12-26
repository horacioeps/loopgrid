import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Barra del Mac: ARMAR (el siguiente clic en un clip lo arma; también ⌥clic) y TROCEAR ▸ PADS
/// (la tecla de activación, ⌘T): los trozos del clip armado pasan a los pads y se abre PADS.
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
        // Ñ arma, ´ trocea (y ⌘T, como antes).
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
