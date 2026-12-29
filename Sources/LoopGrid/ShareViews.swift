import AppKit
import LoopGridCore
import SwiftUI

/// Share a slice of what has just played. Opening the panel saves the last minute: whatever
/// plays while you choose does not change it.
final class ShareModel: ObservableObject {
    static let choices = [15.0, 30, 60]
    @Published var seconds = 30.0
    @Published var shape = ShareClip.Shape.square
    /// The track's name in the video image.
    @Published var showTitle = true
    @Published private(set) var taken: StereoBuffer?
    @Published private(set) var working = false
    @Published private(set) var message = ""
    /// The live links, latest first. They are saved so they can be withdrawn another day.
    @Published private(set) var links: [SharedLink] = ShareModel.savedLinks()
    var title: () -> String = { "" }
    var bpm: () -> String = { "" }

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Compartidos", isDirectory: true)
    }

    private static let linksKey = "sharedLinks"
    private static func savedLinks() -> [SharedLink] {
        let all = UserDefaults.standard.data(forKey: linksKey).flatMap { try? JSONDecoder().decode([SharedLink].self, from: $0) } ?? []
        return all.filter { $0.expires > Date() }
    }
    private func saveLinks() { UserDefaults.standard.set(try? JSONEncoder().encode(links), forKey: Self.linksKey) }

    /// Makes the slice, uploads it and copies the link.
    func makeLink(video: Bool) {
        guard let config = HubShare.Config.load() else { message = "The hub token is missing: LOOPGRID_HUB_TOKEN"; return }
        let name = showTitle ? title() : ""
        make(video: video) { [self] file in
            guard let file else { return }
            working = true
            message = "Uploading…"
            Task { @MainActor in
                do {
                    let link = try await HubShare.upload(file, title: name, config: config)
                    links.insert(link, at: 0)
                    saveLinks()
                    copy(link)
                    trace("ui", "link to share", ["video": video])
                } catch { message = "Could not create the link: \(Self.explain(error))" }
                working = false
            }
        }
    }

    func copy(_ link: SharedLink) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
        message = "Link copied: paste it wherever you want"
    }

    func removeLink() {
        guard !working, let link = links.first else { return }
        guard let config = HubShare.Config.load() else { message = "The hub token is missing: LOOPGRID_HUB_TOKEN"; return }
        working = true
        message = "Removing the link…"
        Task { @MainActor in
            do {
                try await HubShare.remove(link.id, config: config)
                links.removeAll { $0.id == link.id }
                saveLinks()
                message = "Link removed: it can no longer be seen"
            } catch { message = "Could not remove it: \(Self.explain(error))" }
            working = false
        }
    }

    private static func explain(_ e: Error) -> String { (e as? HubShare.Failure)?.description ?? e.localizedDescription }

    func capture(_ recent: RecentAudio?) {
        taken = recent?.last(RecentAudio.seconds)
        message = ""
    }

    /// The chosen slice: the last few seconds, without the silence at the ends.
    func piece() -> StereoBuffer? {
        guard let t = taken else { return nil }
        return t.slice(max(0, t.frames - Int(seconds * t.sampleRate))..<t.frames).readyToShare()
    }

    /// Writes the file and reports `done` on the main thread. nil: nothing has played.
    func make(video: Bool, done: @escaping (URL?) -> Void) {
        guard !working else { return }
        guard let b = piece() else { message = "Nothing has played in the last \(Int(seconds)) seconds"; done(nil); return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = title().replacingOccurrences(of: "/", with: "-"), stamp = f.string(from: Date())
        let url = Self.directory.appendingPathComponent("\(showTitle ? name : "LoopGrid") \(stamp).\(video ? "mp4" : "m4a")")
        let shown = showTitle ? name : "", sub = bpm(), shape = shape
        working = true
        message = video ? "Making the video…" : "Saving the audio…"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result {
                try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                if video { try ShareClip.writeVideo(b, title: shown, subtitle: sub, shape: shape, to: url) } else { try ShareClip.writeAudio(b, to: url) }
            }
            DispatchQueue.main.async { [self] in
                working = false
                switch r {
                case .success:
                    message = "Saved in Music › LoopGrid › Compartidos"
                    trace("ui", "recording to share", ["video": video, "seconds": Double(b.frames) / b.sampleRate])
                    done(url)
                case .failure(let e):
                    message = "Could not save it: \(e)"
                    done(nil)
                }
            }
        }
    }
}

struct ShareButton: View {
    @ObservedObject private var keys = KeyboardMap.shared
    let model: AppModel

    var body: some View {
        Button { keys.toggle(.share, model: model) } label: { Image(systemName: "square.and.arrow.up").font(.lg(size: 12)) }
            .buttonStyle(BarButtonStyle(on: keys.panel == .share))
            .lgAnchor("share")
            .keyHintBelow(.ui("share"))
            .accessibilityLabel("Share a recording")
            .lgHelp("Share what has just played, even if you weren't recording: video, audio or a web link.")
    }
}

struct SharePanel: View {
    let model: AppModel
    @ObservedObject var share: ShareModel

    var body: some View {
        let have = share.taken.map { Double($0.frames) / $0.sampleRate } ?? 0
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Share what has just played")
            row("Last") {
                ForEach(Array(ShareModel.choices.enumerated()), id: \.offset) { i, s in option("share.sec.\(i)", "\(Int(s)) s", on: share.seconds == s) }
            }
            row("Video") {
                option("share.square", "Square", on: share.shape == .square)
                option("share.vertical", "Vertical", on: share.shape == .vertical)
                option("share.title", "With the song's name", on: share.showTitle)
            }
            row("File") {
                option("share.video", "Video", on: false)
                option("share.audio", "Audio only", on: false)
                option("share.folder", "View folder", on: false)
            }
            .disabled(share.working)
            row("Link") {
                option("share.link.video", "Video", on: false)
                option("share.link.audio", "Audio only", on: false)
            }
            .disabled(share.working)
            Text("The link uploads the recording to your server: whoever has it can see it, for 30 days. It doesn't appear in search engines.")
                .font(.lg(size: 10)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            if let l = share.links.first {
                let day = l.expires.formatted(.dateTime.day().month(.twoDigits).locale(Locale(identifier: "en_US")))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Last link: \(l.title.isEmpty ? "untitled" : l.title) · until \(day)" + (share.links.count > 1 ? " · \(share.links.count) in total" : ""))
                        .font(.lg(size: 11)).lineLimit(1)
                    HStack(spacing: 6) {
                        option("share.link.copy", "Copy", on: false)
                        option("share.link.open", "Open", on: false)
                        option("share.link.remove", "Remove", on: false)
                    }
                    .disabled(share.working)
                }
            }
            Text(share.message.isEmpty ? (have < 1 ? "Nothing has played yet" : "\(Int(have)) s saved") : share.message)
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: lgs(430), alignment: .leading)
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private func row<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.lg(size: 11)).foregroundColor(Palette.secondary).frame(width: lgs(52), alignment: .leading)
            content()
        }
    }

    private func option(_ id: String, _ title: String, on: Bool) -> some View {
        Button { model.performShare(id) } label: {
            HStack(spacing: 4) {
                Text(title)
                KeyHint(.ui(id))
            }
            .barChip(on: on)
        }
        .buttonStyle(.plain)
        .lgHelp(ControlHelp.text(id))
    }
}

extension AppModel {
    func performShare(_ id: String) {
        if let i = KeyboardMap.index(id, "share.sec."), ShareModel.choices.indices.contains(i) { share.seconds = ShareModel.choices[i]; return }
        switch id {
        case "share.square": share.shape = .square
        case "share.vertical": share.shape = .vertical
        case "share.title": share.showTitle.toggle()
        case "share.video", "share.audio":
            share.make(video: id == "share.video") { url in
                guard let url, let view = NSApp.keyWindow?.contentView else { return }
                KeyboardMap.shared.panel = nil
                // The Mac's share menu: AirDrop, Messages, Mail…
                NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(x: view.bounds.midX, y: view.isFlipped ? 40 : view.bounds.maxY - 40, width: 1, height: 1),
                                                          of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
            }
        case "share.link.video", "share.link.audio": share.makeLink(video: id == "share.link.video")
        case "share.link.copy": if let l = share.links.first { share.copy(l) }
        case "share.link.open": if let l = share.links.first { NSWorkspace.shared.open(l.url) }
        case "share.link.remove": share.removeLink()
        case "share.folder":
            try? FileManager.default.createDirectory(at: ShareModel.directory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(ShareModel.directory)
        default: break
        }
    }
}
