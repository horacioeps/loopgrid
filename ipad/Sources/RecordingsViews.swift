import AVFoundation
import SwiftUI

/// ● REC in the top bar (Standalone mode). Fixed width: recording or not, the bar doesn't move.
struct RecordButton: View {
    @ObservedObject var rec = Recorder.shared
    var width: CGFloat = 72
    var height: CGFloat = 40

    var body: some View {
        TouchButton { rec.toggle() } label: {
            if let t0 = rec.startedAt {
                // Twice a second: the dot blinks and the time runs.
                TimelineView(.periodic(from: t0, by: 0.5)) { ctx in
                    let elapsed = max(0, ctx.date.timeIntervalSince(t0))
                    HStack(spacing: 4) {
                        Circle().fill(Color.red).frame(width: 10, height: 10)
                            .opacity(Int(elapsed * 2) % 2 == 0 ? 1 : 0.2)
                        Text(Recorder.clock(elapsed))
                            .font(.system(size: 14, weight: .bold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .frame(width: width, height: height)
                    .background(Color.red.opacity(0.22))
                    .foregroundColor(.red)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.red, lineWidth: 1.5))
                }
            } else {
                HStack(spacing: 4) {
                    Circle().fill(Color.red).frame(width: 10, height: 10)
                    Text("REC").font(.system(size: 13, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(width: width, height: height)
                .background(PadColor.panel)
                .foregroundColor(PadColor.text)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .accessibilityLabel(rec.isRecording ? "Stop recording" : "Record")
    }
}

/// Session menu entries: the list and, on the iPhone (no room in the bar), record.
struct RecordMenuItems: View {
    @ObservedObject var rec = Recorder.shared
    var withRecord = false

    var body: some View {
        if withRecord {
            Button(rec.isRecording ? "Stop recording" : "Record what is playing", systemImage: rec.isRecording ? "stop.circle" : "record.circle") {
                rec.toggle()
            }
        }
        Button("Recordings…", systemImage: "waveform") { rec.showList = true }
    }
}

/// The list hangs from the root, like the hub sheet; so does the notice when recording ends.
struct RecordingsSheetHost: ViewModifier {
    @ObservedObject var rec = Recorder.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $rec.showList) { RecordingsSheet() }
            .overlay(alignment: .top) {
                if let msg = rec.message, !rec.showList {
                    Text(msg).font(.callout).lineLimit(2)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(PadColor.panel).foregroundColor(PadColor.text)
                        .clipShape(Capsule())
                        .padding(.top, 52)
                        .onTapGesture { rec.message = nil }
                        .task(id: msg) {
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                            if rec.message == msg { rec.message = nil }
                        }
                }
            }
    }
}

/// Preview of a recording (one AVAudioPlayer; it plays over whatever is on).
final class RecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?

    func toggle(_ item: Recordings.Item) {
        if playing == item.name { stop(); return }
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: item.url) else { return }
        p.delegate = self
        p.play()
        player = p
        playing = item.name
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            if self?.player === player { self?.stop() }
        }
    }
}

struct RecordingsSheet: View {
    @ObservedObject var rec = Recorder.shared
    @ObservedObject var hub = HubSync.shared
    @StateObject private var player = RecordingPlayer()
    @Environment(\.dismiss) private var dismiss
    @State private var items: [Recordings.Item] = []
    @State private var toDelete: Recordings.Item?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if items.isEmpty {
                        Text("No recordings yet. Tap ● REC in the top bar (Standalone mode) to record what is playing; tap it again to stop.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(items) { item in row(item) }
                } footer: {
                    Text(footer)
                }
            }
            .navigationTitle("Recordings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if hub.hasToken, items.contains(where: { $0.uploadedAs == nil }) {
                    ToolbarItem(placement: .primaryAction) {
                        Button(hub.running ? "Uploading…" : "Upload now") { hub.start() }.disabled(hub.running)
                    }
                }
            }
            .confirmationDialog(toDelete.map { "Delete “\($0.name)” from the \(Device.name)?" } ?? "",
                                isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                                titleVisibility: .visible, presenting: toDelete) { item in
                Button("Delete from the \(Device.name)", role: .destructive) {
                    if player.playing == item.name { player.stop() }
                    Recordings.delete(item.name)
                    reload()
                }
            } message: { item in
                Text(item.uploadedAs != nil ? "The copy on the hub stays (\(item.uploadedAs!))." : "It has not been uploaded to the hub yet: it will be lost.")
            }
        }
        .onAppear(perform: reload)
        .onChange(of: rec.revision) { _, _ in reload() }
        .onDisappear { player.stop() }
    }

    private var footer: String {
        let place = LocalStore.inCloud ? "iCloud Drive › LoopGrid › Autónomo › Grabaciones" : "Files › On My \(Device.name) › \(Device.appName) › Autónomo › Grabaciones"
        let hubText = hub.hasToken ? "They upload by themselves to the hub (\(HubConfig.host)), in grabaciones/\(Device.name)/; ✓ uploaded, ↑ pending (uploads on the next sync)." : "Without a hub token they stay only on the \(Device.name)."
        return "24-bit WAV, just as it sounds through the master. In \(place). " + hubText + " Delete removes only the copy on the \(Device.name)."
    }

    private func reload() { items = Recordings.list() }

    private func row(_ item: Recordings.Item) -> some View {
        HStack(spacing: 12) {
            Button { player.toggle(item) } label: {
                Image(systemName: player.playing == item.name ? "stop.circle.fill" : "play.circle.fill").font(.system(size: 30))
            }
            .buttonStyle(.borderless)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body).lineLimit(1).truncationMode(.middle)
                Text("\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(Recorder.clock(item.seconds)) · \(String(format: "%.1f", Double(item.bytes) / 1_000_000)) MB")
                    .font(.footnote.monospacedDigit()).foregroundColor(.secondary)
            }
            Spacer()
            Group {
                if item.uploadedAs != nil {
                    Label("On the hub", systemImage: "checkmark.circle.fill").foregroundColor(PadColor.playing)
                } else {
                    Label(hub.hasToken ? "Not uploaded yet" : "Only here", systemImage: "arrow.up.circle").foregroundColor(PadColor.queued)
                }
            }
            .font(.footnote).labelStyle(.titleAndIcon)
            ShareLink(item: item.url) { Image(systemName: "square.and.arrow.up").font(.system(size: 20)) }
                .buttonStyle(.borderless)
            Button(role: .destructive) { toDelete = item } label: { Image(systemName: "trash").font(.system(size: 18)) }
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}
