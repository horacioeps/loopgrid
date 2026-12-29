import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// SAMPLE (⌃P): the microphone into a cell, cut to the bar.
struct SampleButton: View {
    let model: AppModel
    @ObservedObject var mic: MicSampler
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        Button { keys.toggle(.sample, model: model) } label: {
            Image(systemName: "waveform.badge.mic").font(.lg(size: 12)).foregroundColor(mic.phase == .idle ? nil : .red)
        }
        .buttonStyle(BarButtonStyle(on: keys.panel == .sample))
        .keyHintBelow(.ui("sample"))
        .lgAnchor("sample")
        .accessibilityLabel("Sample the microphone")
        .lgHelp("Sample: records the microphone while the music plays and puts it in a cell as a loop.")
    }
}

struct SamplePanel: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var mic: MicSampler
    @ObservedObject var songs: SongProcessor
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Sample the microphone")
            HStack(spacing: 4) {
                ForEach(Array(MicSampler.barChoices.enumerated()), id: \.offset) { i, b in
                    chip("mic.bars.\(i)", b == 0 ? "Free" : b == 1 ? "1 bar" : "\(b) bars", on: mic.bars == b)
                }
            }
            HStack(spacing: 6) {
                Text("Goes to").foregroundColor(Palette.secondary)
                chip("mic.track", mic.track.map { session.mix[$0].title } ?? "The first with room")
                chip("mic.launch", mic.launches ? "Plays when ready" : "Waits for you", on: mic.launches)
            }
            HStack(spacing: 10) {
                Button { keys.perform(.ui("mic.rec"), model: model) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: lgs(10), height: lgs(10))
                        Text(button)
                        KeyHint(.ui("mic.rec"))
                    }
                    .font(.lg(size: 13, weight: .semibold)).padding(.horizontal, 12).frame(height: lgs(32))
                    .background(RoundedRectangle(cornerRadius: 5).fill(mic.phase == .idle ? Palette.panel : Palette.clip)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).lgHelp(ControlHelp.text("mic.rec"))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.panel)
                        Capsule().fill(mic.level > 0.9 ? Color.red : Palette.playing).frame(width: g.size.width * CGFloat(min(1, mic.level.squareRoot())))
                    }
                }
                .frame(height: lgs(8)).lgHelp("What comes in through the microphone. If it reaches red, move away or turn it down.")
            }
            Text(status).font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            if SongProcessor.available {
                Divider()
                HStack(spacing: 6) {
                    chip("mic.song", songs.working == nil ? "Process the last recording as a song" : "Processing…").opacity(mic.last == nil || songs.working != nil ? 0.4 : 1)
                }
                if !songs.message.isEmpty { Text(songs.message).font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Text("Use headphones: with speakers, the microphone also picks up the music.").font(.lg(size: 11)).foregroundColor(Palette.secondary)
        }
        .font(.lg(size: 12))
        .padding(14)
        .frame(width: lgs(460))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private var button: String {
        switch mic.phase {
        case .idle: return "Record"
        case .waiting: return "Cancel"
        case .recording: return mic.free ? "Stop" : "Cancel"
        }
    }

    private var status: String {
        switch mic.phase {
        case .waiting: return "Get ready: it starts on the next bar."
        case .recording: return mic.bars == 0 || !session.transportPlaying ? "Recording: \(Int(mic.progress)) s" : "Recording: bar \(min(mic.bars, Int(mic.progress * Double(mic.bars)) + 1)) of \(mic.bars)"
        case .idle:
            if !mic.message.isEmpty { return mic.message }
            return session.transportPlaying && mic.bars > 0 ? "It starts by itself on the next bar and stops by itself." : "With the music stopped, or with “Free”, it records until you press Stop."
        }
    }

    private func chip(_ id: String, _ title: String, on: Bool = false) -> some View {
        Button { keys.perform(.ui(id), model: model) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip(on: on) }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }
}

extension AppModel {
    func performSample(_ id: String) {
        let mic = visibleSession.mic
        if let i = KeyboardMap.index(id, "mic.bars."), mic.phase == .idle { mic.bars = MicSampler.barChoices[i]; return }
        switch id {
        case "mic.rec": mic.toggle()
        case "mic.track": if mic.phase == .idle { mic.track = KeyboardMap.cycle([nil] + (0..<SessionController.tracks).map(Optional.some), current: { $0 == mic.track }) ?? nil }
        case "mic.launch": mic.launches.toggle()
        case "mic.song":
            guard let u = mic.last else { return }
            // What the microphone records stays on this Mac.
            songs.process(u, label: SongProcessor.label(u.deletingPathExtension().lastPathComponent), origin: ["source": "Recorded with the microphone in LoopGrid"])
        default: break
        }
    }
}
