import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Página SCRATCH del Mac (⌘3): la superficie compartida con el iPad, con el ratón o el
/// trackpad. El motor está aquí mismo: las órdenes van directas y el cabezal se lee del audio.
struct ScratchPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var scratch: ScratchController
    /// Del modelo (no de la vista): el teclado agarra el disco y corta con él.
    @ObservedObject var pad: ScratchPad

    init(model: AppModel) {
        self.model = model
        session = model.session
        scratch = model.session.scratch
        pad = model.scratchPad
    }

    var body: some View {
        ScratchSurface(pad: pad, info: scratch.remoteState(), trackNames: session.mix.map(\.name),
                       playingTracks: Set((0..<SessionController.tracks).filter { session.playingSlot[$0] != nil }),
                       bpm: session.bpm,
                       pick: { scratch.armPlaying($0) },
                       close: { model.page = .clips })
            .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            .onAppear {
                let s = session
                pad.send = { RemoteAdapter.apply($0, to: s); model.mirror.forward($0) }
                pad.localHead = { [weak s] in s?.scratch.head ?? 0 }
                pad.delay = 0.012
                // Sin clip elegido: el de la primera pista que suene.
                if scratch.armed == nil, let t = (0..<SessionController.tracks).first(where: { session.playingSlot[$0] != nil }) {
                    scratch.armPlaying(t)
                }
            }
            .onDisappear {
                pad.reset()
                scratch.disarm()
            }
    }
}

extension AppModel {
    /// Clic derecho en una casilla → «Scratch»: la página SCRATCH con ese clip.
    func openScratch(_ id: SlotID) {
        // SCRATCH es del plato A.
        guard deck == 0 else { return }
        session.scratch.arm(id)
        page = .scratch
    }
}
