import AppKit
import LoopGridCore
import SwiftUI

/// Compartir un trozo de lo que acaba de sonar. Al abrir el panel se guarda el último minuto: lo que
/// suene mientras se elige no lo cambia.
final class ShareModel: ObservableObject {
    static let choices = [15.0, 30, 60]
    @Published var seconds = 30.0
    @Published var shape = ShareClip.Shape.square
    /// El nombre del tema en la imagen del vídeo.
    @Published var showTitle = true
    @Published private(set) var taken: StereoBuffer?
    @Published private(set) var working = false
    @Published private(set) var message = ""
    /// Los enlaces vivos, el último primero. Se guardan para poder retirarlos otro día.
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

    /// Hace el trozo, lo sube y copia el enlace.
    func makeLink(video: Bool) {
        guard let config = HubShare.Config.load() else { message = "Falta el token del hub: LOOPGRID_HUB_TOKEN"; return }
        let name = showTitle ? title() : ""
        make(video: video) { [self] file in
            guard let file else { return }
            working = true
            message = "Subiendo…"
            Task { @MainActor in
                do {
                    let link = try await HubShare.upload(file, title: name, config: config)
                    links.insert(link, at: 0)
                    saveLinks()
                    copy(link)
                    trace("ui", "enlace para compartir", ["video": video])
                } catch { message = "No se pudo crear el enlace: \(Self.explain(error))" }
                working = false
            }
        }
    }

    func copy(_ link: SharedLink) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
        message = "Enlace copiado: pégalo donde quieras"
    }

    func removeLink() {
        guard !working, let link = links.first else { return }
        guard let config = HubShare.Config.load() else { message = "Falta el token del hub: LOOPGRID_HUB_TOKEN"; return }
        working = true
        message = "Retirando el enlace…"
        Task { @MainActor in
            do {
                try await HubShare.remove(link.id, config: config)
                links.removeAll { $0.id == link.id }
                saveLinks()
                message = "Enlace retirado: ya no se ve"
            } catch { message = "No se pudo retirar: \(Self.explain(error))" }
            working = false
        }
    }

    private static func explain(_ e: Error) -> String { (e as? HubShare.Failure)?.description ?? e.localizedDescription }

    func capture(_ recent: RecentAudio?) {
        taken = recent?.last(RecentAudio.seconds)
        message = ""
    }

    /// El trozo elegido: los últimos segundos, sin el silencio de los extremos.
    func piece() -> StereoBuffer? {
        guard let t = taken else { return nil }
        return t.slice(max(0, t.frames - Int(seconds * t.sampleRate))..<t.frames).readyToShare()
    }

    /// Escribe el fichero y lo da por `done` en el hilo principal. nil: no ha sonado nada.
    func make(video: Bool, done: @escaping (URL?) -> Void) {
        guard !working else { return }
        guard let b = piece() else { message = "No ha sonado nada en los últimos \(Int(seconds)) segundos"; done(nil); return }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = title().replacingOccurrences(of: "/", with: "-"), stamp = f.string(from: Date())
        let url = Self.directory.appendingPathComponent("\(showTitle ? name : "LoopGrid") \(stamp).\(video ? "mp4" : "m4a")")
        let shown = showTitle ? name : "", sub = bpm(), shape = shape
        working = true
        message = video ? "Haciendo el vídeo…" : "Guardando el audio…"
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Result {
                try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                if video { try ShareClip.writeVideo(b, title: shown, subtitle: sub, shape: shape, to: url) } else { try ShareClip.writeAudio(b, to: url) }
            }
            DispatchQueue.main.async { [self] in
                working = false
                switch r {
                case .success:
                    message = "Guardado en Música › LoopGrid › Compartidos"
                    trace("ui", "trozo para compartir", ["video": video, "seconds": Double(b.frames) / b.sampleRate])
                    done(url)
                case .failure(let e):
                    message = "No se pudo guardar: \(e)"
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
            .accessibilityLabel("Compartir un trozo")
            .lgHelp("Comparte lo que acaba de sonar, aunque no estuvieras grabando: vídeo, audio o un enlace web.")
    }
}

struct SharePanel: View {
    let model: AppModel
    @ObservedObject var share: ShareModel

    var body: some View {
        let have = share.taken.map { Double($0.frames) / $0.sampleRate } ?? 0
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Compartir lo que acaba de sonar")
            row("Últimos") {
                ForEach(Array(ShareModel.choices.enumerated()), id: \.offset) { i, s in option("share.sec.\(i)", "\(Int(s)) s", on: share.seconds == s) }
            }
            row("Vídeo") {
                option("share.square", "Cuadrado", on: share.shape == .square)
                option("share.vertical", "Vertical", on: share.shape == .vertical)
                option("share.title", "Con el nombre del tema", on: share.showTitle)
            }
            row("Fichero") {
                option("share.video", "Vídeo", on: false)
                option("share.audio", "Solo audio", on: false)
                option("share.folder", "Ver carpeta", on: false)
            }
            .disabled(share.working)
            row("Enlace") {
                option("share.link.video", "Vídeo", on: false)
                option("share.link.audio", "Solo audio", on: false)
            }
            .disabled(share.working)
            Text("El enlace sube el trozo a tu servidor: lo ve quien lo tenga, durante 30 días. No sale en buscadores.")
                .font(.lg(size: 10)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            if let l = share.links.first {
                let day = l.expires.formatted(.dateTime.day().month(.twoDigits).locale(Locale(identifier: "es_ES")))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Último enlace: \(l.title.isEmpty ? "sin nombre" : l.title) · hasta el \(day)" + (share.links.count > 1 ? " · \(share.links.count) en total" : ""))
                        .font(.lg(size: 11)).lineLimit(1)
                    HStack(spacing: 6) {
                        option("share.link.copy", "Copiar", on: false)
                        option("share.link.open", "Abrir", on: false)
                        option("share.link.remove", "Retirar", on: false)
                    }
                    .disabled(share.working)
                }
            }
            Text(share.message.isEmpty ? (have < 1 ? "Aún no ha sonado nada" : "Hay \(Int(have)) s guardados") : share.message)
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
                // El menú de compartir del Mac: AirDrop, Mensajes, Correo…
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
