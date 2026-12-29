import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// SCRATCH page on the Mac (⌘3): the surface shared with the iPad, with the mouse or the
/// trackpad. The engine is right here: commands go direct and the playhead is read from the audio.
struct ScratchPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var scratch: ScratchController
    /// From the model (not the view): the keyboard grabs the record and cuts with it.
    @ObservedObject var pad: ScratchPad

    init(model: AppModel) {
        self.model = model
        session = model.visibleSession
        scratch = model.visibleSession.scratch
        pad = model.scratchPad
    }

    var body: some View {
        ScratchSurface(pad: pad, info: scratch.remoteState(), trackNames: session.mix.map(\.title),
                       playingTracks: Set((0..<SessionController.tracks).filter { session.playingSlot[$0] != nil }),
                       bpm: session.bpm,
                       pick: { scratch.armPlaying($0) },
                       close: { model.page = .clips })
            .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            .onAppear {
                let s = session
                pad.send = { [weak model] in model?.applyVisible($0) }
                pad.localHead = { [weak s] in s?.scratch.head ?? 0 }
                pad.delay = 0.012
                // No clip chosen: the one on the first track that is playing.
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
    /// Right-click on a cell → "Scratch": the SCRATCH page with that clip.
    func openScratch(_ id: SlotID) {
        visibleSession.scratch.arm(id)
        page = .scratch
    }
}
