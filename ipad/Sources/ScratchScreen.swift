import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// SCRATCH on iPad and iPhone: the surface in full screen. It opens from the arrow
/// next to STUTTER, with what's playing on a track or with a clip tapped in the grid.
extension PadModel {
    /// The surface with that cell's clip.
    func openScratch(track: Int, scene: Int) {
        scratchPick = false
        stutterMode = false
        configureScratchPad()
        send(.scratch(.arm(track: track, scene: scene)))
        showScratch = true
    }

    /// The surface with what plays on the first playing track (or empty, to pick a track).
    func openScratchPlaying() {
        if let s = state, let t = s.tracks.firstIndex(where: { $0.playingSlot != nil }), let scene = s.tracks[t].playingSlot {
            openScratch(track: t, scene: scene)
        } else {
            scratchPick = false
            configureScratchPad()
            showScratch = true
        }
    }

    /// With "tap a clip" pending, a touch on the grid opens the surface instead of launching.
    func scratchTap(_ t: Int, _ s: Int) -> Bool {
        guard scratchPick else { return false }
        if state?.slots[t][s].status == "ready" { openScratch(track: t, scene: s) } else { scratchPick = false }
        return true
    }

    func closeScratch() {
        scratchPad.reset()
        send(.scratch(.disarm))
        showScratch = false
    }

    /// Meters: where the playhead is (in Remote; in Standalone it's read from the engine).
    func feedScratch(_ m: RemoteMeters) {
        guard showScratch else { return }
        let sc = state?.scratch
        let rate = sc.map { $0.playing && $0.seconds > 0 ? 1 / $0.seconds : 0 } ?? 0
        scratchPad.report(head: m.scratchHead, rate: rate)
    }

    private func configureScratchPad() {
        scratchPad.send = { [weak self] in self?.send($0) }
        // Delay with which the engine follows the finger: just enough so that network jerks aren't
        // heard (if a point arrives later, the engine lengthens the delay by itself).
        switch transport {
        case "ipad": scratchPad.delay = 0.012
        case "usb": scratchPad.delay = 0.015
        default: scratchPad.delay = 0.035
        }
        if let s = localSession {
            scratchPad.localHead = { [weak s] in s?.scratch.head ?? 0 }
        } else {
            scratchPad.localHead = nil
        }
    }
}

struct ScratchScreen: View {
    @ObservedObject var model: PadModel

    var body: some View {
        let st = model.state
        ScratchSurface(pad: model.scratchPad, info: st?.scratch, trackNames: st?.tracks.map(\.name) ?? [],
                       playingTracks: Set((st?.tracks ?? []).indices.filter { st?.tracks[$0].playingSlot != nil }),
                       bpm: st?.bpm ?? 120, compact: Device.isPhone,
                       pick: { t in
                           if let s = model.state?.tracks[t].playingSlot { model.send(.scratch(.arm(track: t, scene: s))) }
                       },
                       close: { model.closeScratch() })
            .defersSystemGestures(on: .all)
            .persistentSystemOverlays(.hidden)
            .statusBarHidden()
    }
}

/// Notice above the grid while the clip for SCRATCH is being chosen.
struct ScratchPickBanner: View {
    @ObservedObject var model: PadModel

    var body: some View {
        if model.scratchPick {
            HStack(spacing: 14) {
                Text("SCRATCH: tap a clip").font(.lg(size: Device.isPhone ? 13 : 16, weight: .bold))
                TouchButton { model.scratchPick = false } label: {
                    Text("Cancel").font(.lg(size: Device.isPhone ? 13 : 15))
                        .padding(.horizontal, 12).frame(height: 32).background(Color.black.opacity(0.25))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(PadColor.queued)
            .foregroundColor(.black)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding(.top, 4)
        }
    }
}

/// The two entries in the arrow menu next to STUTTER.
struct ScratchMenuSection: View {
    let model: PadModel

    var body: some View {
        Section("Scratch") {
            Button("Scratch what is playing") { model.openScratchPlaying() }
            Button("Scratch: tap a clip…") {
                model.stutterMode = false
                model.scratchPick = true
            }
        }
    }
}
