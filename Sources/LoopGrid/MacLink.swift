import AppKit
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// The Mac and the iPad in Standalone, connected (cable or wifi): whom the Launch Control controls
/// (`LaunchControlHub`) and TOGETHER, both with the same song (`SessionMirror`).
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
            // The iPad left or closed the song: the Mac leaves TOGETHER.
            guard let self, mirror.phase != .off else { return }
            if !controller.peers.contains(where: { $0.id == self.mirrorPeer }) { mirror.stop("the connection with the iPad was lost", tell: false) }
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
                done(.failure(.init("the Mac doesn't understand the iPad's song")))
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
                done(.failure(.init("the Mac doesn't have the samples of “\(start.title)”")))
                return
            }
            // Unsaved changes on the Mac: asks before removing what is there.
            guard confirmDiscard() else { done(.failure(.init("canceled on the Mac"))); return }
            adopt(file, title: start.title)
            done(.success(missing))
        }
    }

    /// What an iPad sends: if already going with one, another's doesn't count.
    func receiveMirror(_ m: MirrorMessage, from link: RemoteLink) {
        let id = ObjectIdentifier(link)
        if mirror.phase == .off { mirrorPeer = id }
        guard id == mirrorPeer else {
            switch m {
            case .start, .ask: link.send(.mirror(.refused("the Mac is already playing together with another device")))
            default: break
            }
            return
        }
        mirror.receive(m)
    }

    /// Key or button of the “Mac + iPad” panel.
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
        case "link.stop": mirror.stop("Together ended from the Mac")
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

/// Where each iPad sample is on the Mac: by its path hash, looking at those of all the
/// saved sessions.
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
        // The same Mac (or a path that exists as is here).
        if FileManager.default.fileExists(atPath: foreign) { return foreign }
        let id = SampleIdentity.id(foreign)
        if byID[id] == nil { refresh() }
        return byID[id].flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }
}

// MARK: - On screen

/// “Mac + iPad” button of the DECKS bar: what the Launch Control controls, and if they are together.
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
        .lgHelp("Choose whether the Launch Control controls this Mac or the iPad, and set both to play the same song.")
    }

    private var title: String {
        if mirror.isOn { return "TOGETHER · sound from the \(mirror.sounds == .mac ? "Mac" : "iPad")" }
        if mirror.phase == .waiting { return "TOGETHER…" }
        if hub.deviceSide == nil { return "Mac + iPad" }
        return hub.controlled == .pad ? "Controller → iPad" : hub.controlled == .mac ? "Controller → Mac" : "Controller → nobody"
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
            section("THE LAUNCH CONTROL CONTROLS")
            HStack(spacing: 6) {
                chip("link.auto", "Automatic", on: hub.shownTarget == .auto)
                chip("link.mac", "This Mac", on: hub.shownTarget == .mac)
                chip("link.pad", "The iPad", on: hub.shownTarget == .pad)
            }
            Text(hub.summary + (hub.shownTarget == .auto ? ". Automatic: the iPad, if it is connected by cable with a song open and the Mac isn't playing." : "."))
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                chip("link.visible", "The deck in view", on: hub.shownDeck == .visible)
                chip("link.a", "Deck A", on: hub.shownDeck == .a)
                chip("link.b", "Deck B", on: hub.shownDeck == .b)
            }
            Text("On the device: Shift + Mute/Select switches between Mac and iPad; Shift + Track ‹ ›, deck A or B.")
                .font(.lg(size: 10)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            section("TOGETHER: THE SAME SONG ON BOTH")
            if mirror.phase == .off {
                HStack(spacing: 6) {
                    chip("link.theirs", "With the iPad's song", on: false)
                    chip("link.mine", "With the Mac's song", on: false)
                }
            } else {
                HStack(spacing: 6) {
                    Text("Sound from").font(.lg(size: 12))
                    chip("link.soundPad", "The iPad", on: mirror.isOn && mirror.sounds == .pad)
                    chip("link.soundMac", "The Mac", on: mirror.isOn && mirror.sounds == .mac)
                    Spacer(minLength: 8)
                    chip("link.stop", "Stop playing together", on: false)
                }
            }
            Text(mirror.message ?? (mirror.isOn ? "What you play on one happens on both." + (mirror.errorMs.map { String(format: " Offset: %.0f ms.", abs($0)) } ?? "")
                                    : "Opens the same song on both: one makes the sound and you play from either."))
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: lgs(460))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private var padLine: String {
        guard let p = hub.bestPeer, let s = p.status else {
            return "iPad: not connected. Open it in Standalone, by cable or on the same Wi-Fi."
        }
        let way = p.cabled ? "by cable" : "by Wi-Fi"
        return s.ready ? "\(s.name), \(way): “\(s.title)”" : "\(s.name), \(way): in Standalone with no song open, or in Remote (then it controls this Mac)."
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
