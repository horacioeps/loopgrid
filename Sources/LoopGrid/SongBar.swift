import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Entre AUTO y la parrilla: las partes de la canción (intro, estrofa, estribillo…), que se lanzan
/// enteras, y a la derecha lo que se hace con los clips.
struct SongBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController

    var body: some View {
        let parts = session.songSections
        HStack(spacing: 6) {
            Text("Partes").foregroundColor(Palette.secondary)
                .lgHelp("Las partes de la canción (intro, estrofa, estribillo…). Clic en una: entran sus clips.")
            if parts.isEmpty {
                Text("esta sesión no tiene medidas las partes de la canción").foregroundColor(Palette.secondary).lineLimit(1)
            }
            ForEach(Array(parts.enumerated()), id: \.element) { i, n in
                Button { session.launchSection(n) } label: {
                    HStack(spacing: 4) {
                        Text(n.prefix(1).uppercased() + n.dropFirst())
                        KeyHint(.ui("song.\(i)"))
                    }
                    .barChip()
                }
                .buttonStyle(.plain)
                .lgHelp("Lanza un clip de esta parte en cada pista. Otra vez: otra combinación de la misma parte")
            }
            VariantBar(session: session).padding(.leading, 8).lgManual("clones")
            BarsBar(session: session).padding(.leading, 8).lgManual("filtro")
            Spacer(minLength: 0)
            Button { model.exportToLive(onlySounding: true) } label: {
                HStack(spacing: 4) {
                    Text(model.exporting ? "Exportando…" : "A Ableton")
                    KeyHint(.ui("export.sounding"))
                }
                .barChip()
            }
            .buttonStyle(.plain)
            .disabled(model.exporting)
            .lgHelp("Exporta a un proyecto de Ableton Live solo los clips que suenan ahora")
            .lgManual("ableton")
            GridKeysButtons().lgManual("selec")
        }
        .contentShape(Rectangle())
        .lgHelpArea("Las partes de la canción (intro, estrofa…), el selector de sonido real o clonado, el filtro por compases y lo que se hace con los clips.")
        .lgManual("partes")
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(22))
    }
}

extension View {
    func barChip(on: Bool = false) -> some View {
        font(.lg(size: 11, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(height: lgs(20))
            .background(on ? Palette.queued : Palette.panel)
            .foregroundColor(on ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .contentShape(Rectangle())
    }
}

// MARK: - Voz

struct VoiceButton: View {
    @ObservedObject var voice: VoiceListener

    var body: some View {
        Button { voice.toggle() } label: { Image(systemName: voice.on ? "mic.fill" : "mic").font(.lg(size: 12)) }
            .buttonStyle(BarButtonStyle(on: voice.on))
            .keyHintBelow(.ui("voice"))
            .accessibilityLabel("Órdenes por voz")
            .lgHelp("Órdenes por voz (⇧P). Por ejemplo:\n" + VoiceCommands.examples.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
    }
}

/// Lo que oye y lo que ha hecho, abajo en el centro, mientras escucha (o si no ha podido).
struct VoiceStrip: View {
    @ObservedObject var voice: VoiceListener

    var body: some View {
        if voice.on || voice.failed {
            HStack(spacing: 8) {
                Image(systemName: voice.on ? "mic.fill" : "mic.slash").foregroundColor(voice.on ? Palette.playing : Palette.failed)
                if voice.on { Text(voice.heard.isEmpty ? "Te escucho…" : voice.heard).foregroundColor(Palette.secondary) }
                if !voice.said.isEmpty { Text(voice.said).fontWeight(.semibold).foregroundColor(voice.failed ? Palette.queued : Palette.text) }
            }
            .font(.lg(size: 12)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.background.opacity(0.95)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.clip, lineWidth: 1))
            .padding(.bottom, 8)
            .allowsHitTesting(false)
        }
    }
}
