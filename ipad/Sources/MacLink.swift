import Foundation
import LoopGridCore
import LoopGridRemote
import SwiftUI

/// The iPad in Standalone, connected to the Mac while playing on its own (over the cable if
/// there is one; else over Wi-Fi): who the Launch Control drives (`LaunchControlHub`) and TOGETHER,
/// both on the same song (`SessionMirror`). In Remote, the link is the remote one (`RemoteEngine`).
extension PadModel {
    func setUpLink() {
        controller.session = { [weak self] d in
            guard let self, mode == .standalone, let e = localEngine, !e.decks[0].title.isEmpty else { return nil }
            switch d {
            case .visible: return e.session
            case .a: return e.deckA
            case .b: return e.pair.b ?? e.deckA
            }
        }
        controller.title = { [weak self] in self?.localEngine?.decks[0].title ?? "LoopGrid" }
        controller.hasB = { [weak self] in self?.localEngine?.pair.b != nil }
        mirror.session = { [weak self] in
            guard let e = self?.localEngine, !e.decks[0].title.isEmpty else { return nil }
            return e.deckA
        }
        mirror.title = { [weak self] in self?.localEngine?.decks[0].title ?? "" }
        mirror.send = { [weak self] in self?.macLink?.send(.mirror($0)) }
        mirror.setSilent = { [weak self] in self?.localEngine?.setSilent($0) }
        mirror.onChange = { [weak self] in
            guard let self else { return }
            controller.together = mirror.isOn ? mirror.sounds : nil
            // FOLLOW and TOGETHER both pull the tempo: the silent one follows the other device.
            if mirror.isOn, !mirror.soundsHere { localEngine?.stopFollow() }
        }
        mirror.locate = { PadSamples.path($0) }
        mirror.open = { [weak self] start, done in
            guard let self, mode == .standalone else { done(.failure(.init("set the iPad to Standalone"))); return }
            guard let raw = try? JSONDecoder().decode(SessionController.File.self, from: Data(start.json.utf8)) else {
                done(.failure(.init("the iPad does not understand the Mac’s song")))
                return
            }
            PadSamples.refresh()
            var file = raw
            var missing: [String] = []
            file.slots = raw.slots.compactMap { e in
                guard let path = PadSamples.path(e.path) else {
                    missing.append((e.path as NSString).lastPathComponent)
                    return nil
                }
                var e = e
                e.path = path
                return e
            }
            guard !file.slots.isEmpty || raw.slots.isEmpty else {
                done(.failure(.init("the iPad does not have the samples of “\(start.title)”: open it once on the iPad first, from SONGS")))
                return
            }
            if let e = localEngine {
                // As when opening another session: anything unsaved gets saved (with its _vN).
                if e.dirty(0) { e.save(0) }
                page = 0
                e.setVisible(0)
                e.adopt(file, title: start.title)
                done(.success(missing))
            } else {
                playLocal(start.title, file: file) { ok in
                    done(ok ? .success(missing) : .failure(.init("there is no audio output on the iPad")))
                }
            }
        }
        // No cable: the last Mac (or the only one), over Wi-Fi. Every 5 s, in case it dropped.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.linkByWifi() }
        controller.start()
    }

    /// In Standalone without cable: connected to the Mac over Wi-Fi, without taking anyone's sound.
    func linkByWifi() {
        guard mode == .standalone, macLink == nil, let (endpoint, name) = macEndpoint else { return }
        adoptMac(RemoteLink.connect(to: endpoint), usb: false, name: name)
    }

    /// A link with the Mac while the iPad plays on its own.
    func adoptMac(_ link: RemoteLink, usb: Bool, name: String) {
        dropMac()
        macLink = link
        macLinkUSB = usb
        let id = ObjectIdentifier(link)
        link.onState = { [weak self, weak link] st in
            guard let self, let link, macLink === link else { return }
            switch st {
            case .ready:
                link.send(.hello(Device.hello(mode: "standalone")))
                controller.peerUp(id, transport: { [weak link] in usb ? "usb" : link?.transport ?? "wifi" }, send: { [weak link] in link?.send($0) })
                if usb { usbAvailable = true }
                trace("remote", "link with the Mac in Standalone", ["name": name, "transport": usb ? "usb" : link.transport])
            case .failed, .cancelled, .waiting:
                dropMac()
            default: break
            }
        }
        link.onMessage = { [weak self, weak link] msg in
            guard let self, let link, macLink === link else { return }
            switch msg {
            case .ping(let t): link.send(.pong(t))
            case .launchControl(let m): controller.receive(m, from: id)
            case .mirror(let m): mirror.receive(m)
            default: break
            }
        }
        link.start()
    }

    func dropMac() {
        guard let link = macLink else { return }
        macLink = nil
        macLinkUSB = false
        usbAvailable = false
        mirror.stop("the connection with the Mac was lost", tell: false)
        controller.peerDown(ObjectIdentifier(link))
        link.cancel()
    }
}

/// The iPad's samples by the hash in their name (that of their path on the Mac).
enum PadSamples {
    private static var byID: [String: String] = [:]

    static func refresh() {
        let files = (try? FileManager.default.contentsOfDirectory(at: LocalStore.samplesDir, includingPropertiesForKeys: nil)) ?? []
        byID = Dictionary(files.map { (SampleIdentity.id($0.path), $0.path) }, uniquingKeysWith: { a, _ in a })
    }

    static func path(_ foreign: String) -> String? {
        if FileManager.default.fileExists(atPath: foreign) { return foreign }
        let id = SampleIdentity.id(foreign)
        if byID[id] == nil { refresh() }
        return byID[id]
    }
}

// MARK: - On screen

/// “Mac and Launch Control”: who the controller drives, which deck, and TOGETHER.
struct LinkSheet: View {
    @ObservedObject var model: PadModel
    @ObservedObject var hub: LaunchControlHub
    @ObservedObject var mirror: SessionMirror
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let peer = hub.bestPeer, mac = peer?.status
        NavigationStack {
            Form {
                Section {
                    if let mac, let peer {
                        Label("\(mac.name), \(peer.cabled ? "by cable" : "over Wi-Fi")" + (mac.title.isEmpty ? "" : ": “\(mac.title)”"),
                              systemImage: peer.cabled ? "cable.connector" : "wifi")
                    } else {
                        Label("No connection with the Mac. Open LoopGrid on the Mac, with the cable or on the same Wi-Fi.", systemImage: "desktopcomputer")
                    }
                }
                Section {
                    Picker("Controls", selection: Binding(get: { hub.shownTarget }, set: { hub.choose(target: $0) })) {
                        Text("Automatic").tag(LCTarget.auto)
                        Text("The Mac").tag(LCTarget.mac)
                        Text("This \(Device.name)").tag(LCTarget.pad)
                    }
                    .pickerStyle(.segmented)
                    Picker("Deck", selection: Binding(get: { hub.shownDeck }, set: { hub.choose(deck: $0) })) {
                        ForEach(LCDeck.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("The Launch Control controls")
                } footer: {
                    Text(hub.summary + ". It works plugged into the Mac or into the \(Device.name). On the device: Shift + Mute/Select switches between the two; Shift + Track ‹ ›, deck A or B.")
                }
                .disabled(hub.deviceSide == nil)
                Section {
                    if mirror.phase == .off {
                        Button("With the \(Device.name)’s song") { mirror.startWithMine() }
                            .disabled(peer == nil || mirror.session() == nil)
                        Button("With the Mac’s song") { mirror.startWithTheirs() }
                            .disabled(peer == nil || model.mode != .standalone)
                    } else {
                        Picker("Sound", selection: Binding(get: { mirror.sounds }, set: { mirror.setSounds($0) })) {
                            Text("Sound on the \(Device.name)").tag(LinkSide.pad)
                            Text("Sound on the Mac").tag(LinkSide.mac)
                        }
                        .pickerStyle(.segmented)
                        .disabled(!mirror.isOn)
                        Button("Stop playing together", role: .destructive) { mirror.stop("Together ended from the \(Device.name)") }
                    }
                } header: {
                    Text("Together: the same song on both")
                } footer: {
                    Text(mirror.message ?? (mirror.isOn ? "What you do on one happens on both."
                                            : "Open the same song on the Mac and on the \(Device.name): one makes the sound and you play from either."))
                }
            }
            .navigationTitle("Mac and Launch Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct LinkSheetHost: ViewModifier {
    @ObservedObject var model: PadModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: $model.showLink) { LinkSheet(model: model, hub: model.controller, mirror: model.mirror) }
    }
}

/// On the deck strip: who the Launch Control drives, or TOGETHER. Opens the panel.
struct LinkPill: View {
    @ObservedObject var model: PadModel
    @ObservedObject var hub: LaunchControlHub
    @ObservedObject var mirror: SessionMirror

    var body: some View {
        Button { model.showLink = true } label: {
            HStack(spacing: 5) {
                Image(systemName: mirror.phase != .off ? "link" : hub.bestPeer == nil ? "desktopcomputer" : hub.bestPeer!.cabled ? "cable.connector" : "wifi")
                    .font(.system(size: 11, weight: .bold))
                Text(title)
            }
            .fixedSize()
            .padding(.horizontal, 10).frame(height: 22)
            .background(mirror.isOn ? PadColor.queued : PadColor.panel)
            .foregroundColor(mirror.isOn ? .black : PadColor.text)
            .clipShape(Capsule())
        }
        .accessibilityLabel("Mac and Launch Control")
    }

    private var title: String {
        if mirror.isOn { return "TOGETHER · sound on the \(mirror.soundsHere ? Device.name : "Mac")" }
        if mirror.phase == .waiting { return "TOGETHER…" }
        if hub.deviceSide != nil { return hub.controlled == .pad ? "Controller → \(Device.name)" : hub.controlled == .mac ? "Controller → Mac" : "Controller → nothing" }
        return hub.bestPeer == nil ? "Mac: not connected" : "Mac"
    }
}

/// Audio load, on the deck strip (previously, on the top bar).
struct StripCPU: View {
    @ObservedObject var meters: MetersModel
    var body: some View {
        Text("CPU \(meters.meters.load)%").font(.system(size: 11).monospacedDigit()).foregroundColor(PadColor.secondary).fixedSize()
    }
}
