import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Between AUTO and the grid: the song's parts (intro, verse, chorus…), launched
/// whole, and on the right what you do with the clips.
struct SongBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController

    var body: some View {
        let parts = session.songSections
        HStack(spacing: 6) {
            Text("Parts").foregroundColor(Palette.secondary)
                .lgHelp("The parts of the song (intro, verse, chorus…). Click one: its clips come in.")
            if parts.isEmpty {
                Text("this session's song parts haven't been measured").foregroundColor(Palette.secondary).lineLimit(1)
            }
            ForEach(Array(parts.enumerated()), id: \.element) { i, n in
                Button { session.launchSection(n) } label: {
                    HStack(spacing: 4) {
                        Text(EnglishNames.part(n).prefix(1).uppercased() + EnglishNames.part(n).dropFirst())
                        KeyHint(.ui("song.\(i)"))
                    }
                    .barChip()
                }
                .buttonStyle(.plain)
                .lgHelp("Launches a clip from this part on each track. Again: another combination of the same part")
            }
            VariantBar(session: session).padding(.leading, 8).lgManual("clones")
            Spacer(minLength: 0)
            Button { model.exportToLive(onlySounding: true) } label: {
                HStack(spacing: 4) {
                    Text(model.exporting ? "Exporting…" : "To Ableton")
                    KeyHint(.ui("export.sounding"))
                }
                .barChip()
            }
            .buttonStyle(.plain)
            .disabled(model.exporting)
            .lgHelp("Exports only the clips playing now to an Ableton Live project")
            .lgManual("ableton")
            GridKeysButtons().lgManual("selec")
        }
        .contentShape(Rectangle())
        .lgHelpArea("The parts of the song (intro, verse…), the selector for real or cloned sound and what you do with the clips.")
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

// MARK: - Voice

struct VoiceButton: View {
    @ObservedObject var voice: VoiceListener

    var body: some View {
        Button { voice.toggle() } label: { Image(systemName: voice.on ? "mic.fill" : "mic").font(.lg(size: 12)) }
            .buttonStyle(BarButtonStyle(on: voice.on))
            .keyHintBelow(.ui("voice"))
            .accessibilityLabel("Voice commands")
            .lgHelp("Voice commands (⇧P). For example:\n" + VoiceCommands.examples.map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
    }
}

/// What it hears and what it has done, bottom center, while listening (or if it could not).
struct VoiceStrip: View {
    @ObservedObject var voice: VoiceListener

    var body: some View {
        if voice.on || voice.failed {
            HStack(spacing: 8) {
                Image(systemName: voice.on ? "mic.fill" : "mic.slash").foregroundColor(voice.on ? Palette.playing : Palette.failed)
                if voice.on { Text(voice.heard.isEmpty ? "Listening…" : voice.heard).foregroundColor(Palette.secondary) }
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
