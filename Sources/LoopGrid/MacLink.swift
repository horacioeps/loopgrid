import AppKit
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// El Mac y el iPad en Autónomo, conectados (cable o wifi): a quién maneja el Launch Control
/// (`LaunchControlHub`) y JUNTOS, los dos con el mismo tema (`SessionMirror`).
extension AppModel {
    func setUpLink() {
        let pair = deckPair
        controller.session = { [weak self] d in
            guard let self else { return nil }
            switch d {
            case .visible: return visibleSession
            case .a: return session
            case .b: return pair.b ?? session
            }
        }
        controller.title = { [weak self] in self?.deckATitle ?? "LoopGrid" }
        controller.hasB = { pair.b != nil }
        controller.onPeersChanged = { [weak self] in
            // El iPad se fue o cerró el tema: el Mac deja JUNTOS.
            guard let self, mirror.phase != .off else { return }
            if !controller.peers.contains(where: { $0.id == self.mirrorPeer }) { mirror.stop("se ha perdido la conexión con el iPad", tell: false) }
        }
        mirror.session = { [weak self] in self?.session }
        mirror.title = { [weak self] in self?.deckATitle ?? "" }
        mirror.send = { [weak self] m in self?.controller.peers.first { $0.id == self?.mirrorPeer }?.send(.mirror(m)) }
        mirror.setSilent = { [weak self] in self?.host?.setSilent($0) }
        mirror.onChange = { [weak self] in
            guard let self else { return }
            controller.together = mirror.isOn ? mirror.sounds : nil
        }
        mirror.locate = { SampleIndexByID.shared.path($0) }
        mirror.open = { [weak self] start, done in
            guard let self, let raw = try? JSONDecoder().decode(SessionController.File.self, from: Data(start.json.utf8)) else {
                done(.failure(.init("el Mac no entiende el tema del iPad")))
                return
            }
            SampleIndexByID.shared.refresh()
            var file = raw
            var missing: [String] = []
            file.slots = raw.slots.compactMap { e in
                guard let path = SampleIndexByID.shared.path(e.path) else {
                    missing.append((e.path as NSString).lastPathComponent)
                    return nil
                }
                var e = e
                e.path = path
                return e
            }
            guard !file.slots.isEmpty || raw.slots.isEmpty else {
                done(.failure(.init("el Mac no tiene los samples de «\(start.title)»")))
                return
            }
            // Cambios sin guardar en el Mac: pregunta antes de quitar lo que hay.
            guard confirmDiscard() else { done(.failure(.init("cancelado en el Mac"))); return }
            adopt(file, title: start.title)
            done(.success(missing))
        }
    }

    /// Lo que manda un iPad: si ya se va con uno, lo de otro no cuenta.
    func receiveMirror(_ m: MirrorMessage, from link: RemoteLink) {
        let id = ObjectIdentifier(link)
        if mirror.phase == .off { mirrorPeer = id }
        guard id == mirrorPeer else {
            switch m {
            case .start, .ask: link.send(.mirror(.refused("el Mac ya va junto con otro aparato")))
            default: break
            }
            return
        }
        mirror.receive(m)
    }

    /// Tecla o botón del panel «Mac + iPad».
    func performLink(_ id: String) {
        if mirror.phase == .off, id == "link.theirs" || id == "link.mine" { mirrorPeer = controller.bestPeer?.id }
        switch id {
        case "link.auto": controller.choose(target: .auto)
        case "link.mac": controller.choose(target: .mac)
        case "link.pad": controller.choose(target: .pad)
        case "link.visible": controller.choose(deck: .visible)
        case "link.a": controller.choose(deck: .a)
        case "link.b": controller.choose(deck: .b)
        case "link.theirs": mirror.startWithTheirs()
        case "link.mine": mirror.startWithMine()
        case "link.stop": mirror.stop("Juntos terminado desde el Mac")
        case "link.soundPad": mirror.setSounds(.pad)
        case "link.soundMac": mirror.setSounds(.mac)
        default: break
        }
    }

    func canLink(_ id: String) -> Bool {
        let pad = controller.bestPeer?.status?.ready == true
        switch id {
        case "link.b": return true
        case "link.theirs": return mirror.phase == .off && pad
        case "link.mine": return mirror.phase == .off && controller.bestPeer != nil && !session.snapshot().slots.isEmpty
        case "link.stop": return mirror.phase != .off
        case "link.soundPad", "link.soundMac": return mirror.isOn
        default: return true
        }
    }
}

/// Dónde está en el Mac cada sample del iPad: por la huella de su ruta, mirando los de todas las
/// sesiones guardadas.
final class SampleIndexByID {
    static let shared = SampleIndexByID()
    private var byID: [String: String] = [:]
    private var read: [URL: Date] = [:]

    func refresh(_ dir: URL = AppModel.sessionsDir) {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files where url.pathExtension == "json" {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard read[url] != date, let f = AppModel.read(url) else { continue }
            read[url] = date
            for e in f.slots { byID[SampleIdentity.id(e.path)] = e.path }
        }
    }

    func path(_ foreign: String) -> String? {
        // El mismo Mac (o una ruta que aquí existe tal cual).
        if FileManager.default.fileExists(atPath: foreign) { return foreign }
        let id = SampleIdentity.id(foreign)
        if byID[id] == nil { refresh() }
        return byID[id].flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }
}

// MARK: - En pantalla

/// Botón «Mac + iPad» de la barra de PLATOS: qué maneja el Launch Control, y si van juntos.
struct LinkButton: View {
    @ObservedObject var hub: LaunchControlHub
    @ObservedObject var mirror: SessionMirror
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        Button { keys.toggle(.link) } label: {
            HStack(spacing: 4) {
                Image(systemName: mirror.phase == .off ? "dial.medium" : "link").font(.lg(size: 10))
                Text(title).lineLimit(1)
                KeyHint(.ui("link"))
            }
            .font(.lg(size: 11, weight: .semibold))
            .padding(.horizontal, 8).frame(height: lgs(20))
            .background(mirror.isOn ? Palette.queued : Palette.panel)
            .foregroundColor(mirror.isOn ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .panelAnchor(.link)
        .lgHelp("Elige si el Launch Control maneja este Mac o el iPad, y pon los dos a tocar el mismo tema.")
    }

    private var title: String {
        if mirror.isOn { return "JUNTOS · suena el \(mirror.sounds == .mac ? "Mac" : "iPad")" }
        if mirror.phase == .waiting { return "JUNTOS…" }
        if hub.deviceSide == nil { return "Mac + iPad" }
        return hub.controlled == .pad ? "Mando → iPad" : hub.controlled == .mac ? "Mando → Mac" : "Mando → nadie"
    }
}

struct LinkPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var hub: LaunchControlHub
    @ObservedObject var mirror: SessionMirror

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Mac + iPad")
            Text(padLine).font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            section("EL LAUNCH CONTROL MANEJA")
            HStack(spacing: 6) {
                chip("link.auto", "Automático", on: hub.shownTarget == .auto)
                chip("link.mac", "Este Mac", on: hub.shownTarget == .mac)
                chip("link.pad", "El iPad", on: hub.shownTarget == .pad)
            }
            Text(hub.summary + (hub.shownTarget == .auto ? ". Automático: el iPad, si llega por cable con un tema abierto y el Mac no está sonando." : "."))
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                chip("link.visible", "El plato que se ve", on: hub.shownDeck == .visible)
                chip("link.a", "Plato A", on: hub.shownDeck == .a)
                chip("link.b", "Plato B", on: hub.shownDeck == .b)
            }
            Text("En el aparato: Shift + Mute/Select cambia entre Mac e iPad; Shift + Track ‹ ›, plato A o B.")
                .font(.lg(size: 10)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            section("JUNTOS: EL MISMO TEMA EN LOS DOS")
            if mirror.phase == .off {
                HStack(spacing: 6) {
                    chip("link.theirs", "Con el tema del iPad", on: false)
                    chip("link.mine", "Con el tema del Mac", on: false)
                }
            } else {
                HStack(spacing: 6) {
                    Text("Suena").font(.lg(size: 12))
                    chip("link.soundPad", "El iPad", on: mirror.isOn && mirror.sounds == .pad)
                    chip("link.soundMac", "El Mac", on: mirror.isOn && mirror.sounds == .mac)
                    Spacer(minLength: 8)
                    chip("link.stop", "Dejar de ir juntos", on: false)
                }
            }
            Text(mirror.message ?? (mirror.isOn ? "Lo que tocas en uno pasa en los dos." + (mirror.errorMs.map { String(format: " Desfase: %.0f ms.", abs($0)) } ?? "")
                                    : "Abre el mismo tema en los dos: suena uno y se toca desde cualquiera."))
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: lgs(460))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private var padLine: String {
        guard let p = hub.bestPeer, let s = p.status else {
            return "iPad: sin conexión. Ábrelo en Autónomo, por cable o en la misma wifi."
        }
        let way = p.cabled ? "por cable" : "por wifi"
        return s.ready ? "\(s.name), \(way): «\(s.title)»" : "\(s.name), \(way): en Autónomo sin tema abierto, o en Mando (entonces maneja este Mac)."
    }

    private func section(_ t: String) -> some View {
        Text(t).font(.lg(size: 10, weight: .heavy)).foregroundColor(Palette.secondary)
    }

    private func chip(_ id: String, _ title: String, on: Bool) -> some View {
        let can = model.canLink(id)
        return Button { model.performLink(id) } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                KeyHint(.ui(id))
            }
            .font(.lg(size: 12, weight: on ? .semibold : .regular))
            .padding(.horizontal, 8).frame(height: lgs(24))
            .background(on ? Palette.queued : Palette.panel)
            .foregroundColor(on ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!can)
        .opacity(can ? 1 : 0.45)
        .lgHelp(ControlHelp.text(id))
    }
}
