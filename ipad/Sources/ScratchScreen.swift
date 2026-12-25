import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// SCRATCH en el iPad y el iPhone: la superficie a pantalla completa. Se abre desde la flecha
/// junto a STUTTER, con lo que suena en una pista o con un clip tocado en la parrilla.
extension PadModel {
    /// La superficie con el clip de esa casilla.
    func openScratch(track: Int, scene: Int) {
        scratchPick = false
        stutterMode = false
        configureScratchPad()
        send(.scratch(.arm(track: track, scene: scene)))
        showScratch = true
    }

    /// La superficie con lo que suena en la primera pista que suene (o vacía, para elegir pista).
    func openScratchPlaying() {
        if let s = state, let t = s.tracks.firstIndex(where: { $0.playingSlot != nil }), let scene = s.tracks[t].playingSlot {
            openScratch(track: t, scene: scene)
        } else {
            scratchPick = false
            configureScratchPad()
            showScratch = true
        }
    }

    /// Con «toca un clip» pendiente, el toque en la parrilla abre la superficie en vez de lanzar.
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

    /// Medidores: dónde va el cabezal (en Mando; en Autónomo se lee del motor).
    func feedScratch(_ m: RemoteMeters) {
        guard showScratch else { return }
        let sc = state?.scratch
        let rate = sc.map { $0.playing && $0.seconds > 0 ? 1 / $0.seconds : 0 } ?? 0
        scratchPad.report(head: m.scratchHead, rate: rate)
    }

    private func configureScratchPad() {
        scratchPad.send = { [weak self] in self?.send($0) }
        // Retraso con que el motor sigue al dedo: lo justo para que los tirones de la red no se
        // oigan (si un punto llega más tarde, el motor alarga el retraso él solo).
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

/// Aviso encima de la parrilla mientras se elige el clip para el SCRATCH.
struct ScratchPickBanner: View {
    @ObservedObject var model: PadModel

    var body: some View {
        if model.scratchPick {
            HStack(spacing: 14) {
                Text("SCRATCH: toca un clip").font(.lg(size: Device.isPhone ? 13 : 16, weight: .bold))
                TouchButton { model.scratchPick = false } label: {
                    Text("Cancelar").font(.lg(size: Device.isPhone ? 13 : 15))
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

/// Las dos entradas del menú de la flecha junto a STUTTER.
struct ScratchMenuSection: View {
    let model: PadModel

    var body: some View {
        Section("Scratch") {
            Button("Scratch con lo que suena") { model.openScratchPlaying() }
            Button("Scratch: toca un clip…") {
                model.stutterMode = false
                model.scratchPick = true
            }
        }
    }
}
