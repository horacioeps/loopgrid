import Foundation
import LoopGridCore
import LoopGridRemote
import SwiftUI

/// El iPad en Autónomo, conectado con el Mac a la vez que suena por su cuenta (por el cable si lo
/// hay; si no, por la wifi): a quién maneja el Launch Control (`LaunchControlHub`) y JUNTOS, los dos
/// con el mismo tema (`SessionMirror`). En Mando, el enlace es el del mando (`RemoteEngine`).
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
            // SEGUIR y JUNTOS tiran los dos del tempo: el que va en silencio sigue al otro aparato.
            if mirror.isOn, !mirror.soundsHere { localEngine?.stopFollow() }
        }
        mirror.locate = { PadSamples.path($0) }
        mirror.open = { [weak self] start, done in
            guard let self, mode == .standalone else { done(.failure(.init("pon el iPad en Autónomo"))); return }
            guard let raw = try? JSONDecoder().decode(SessionController.File.self, from: Data(start.json.utf8)) else {
                done(.failure(.init("el iPad no entiende el tema del Mac")))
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
                done(.failure(.init("el iPad no tiene los samples de «\(start.title)»: ábrelo antes una vez en el iPad, desde TEMAS")))
                return
            }
            if let e = localEngine {
                // Como al abrir otra sesión: lo que hubiera sin guardar se guarda (con su _vN).
                if e.dirty(0) { e.save(0) }
                page = 0
                e.setVisible(0)
                e.adopt(file, title: start.title)
                done(.success(missing))
            } else {
                playLocal(start.title, file: file) { ok in
                    done(ok ? .success(missing) : .failure(.init("no hay salida de audio en el iPad")))
                }
            }
        }
        // Sin cable: el Mac de la última vez (o el único), por la wifi. Cada 5 s, por si se cayó.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.linkByWifi() }
        controller.start()
    }

    /// En Autónomo y sin cable: conectado al Mac por la wifi, sin quitarle el sonido a nadie.
    func linkByWifi() {
        guard mode == .standalone, macLink == nil, let (endpoint, name) = macEndpoint else { return }
        adoptMac(RemoteLink.connect(to: endpoint), usb: false, name: name)
    }

    /// Un enlace con el Mac mientras el iPad suena por su cuenta.
    func adoptMac(_ link: RemoteLink, usb: Bool, name: String) {
        dropMac()
        macLink = link
        macLinkUSB = usb
        let id = ObjectIdentifier(link)
        link.onState = { [weak self, weak link] st in
            guard let self, let link, macLink === link else { return }
            switch st {
            case .ready:
                link.send(.hello(RemoteHello(role: "pad", name: UIDevice.current.name, mode: "standalone")))
                controller.peerUp(id, transport: { [weak link] in usb ? "usb" : link?.transport ?? "wifi" }, send: { [weak link] in link?.send($0) })
                if usb { usbAvailable = true }
                trace("remote", "enlace con el Mac en Autónomo", ["name": name, "transport": usb ? "usb" : link.transport])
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
        mirror.stop("se ha perdido la conexión con el Mac", tell: false)
        controller.peerDown(ObjectIdentifier(link))
        link.cancel()
    }
}

/// Los samples del iPad por la huella que llevan en el nombre (la de su ruta en el Mac).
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

// MARK: - En pantalla

/// «Mac y Launch Control»: a quién maneja el mando, qué plato, y JUNTOS.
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
                        Label("\(mac.name), \(peer.cabled ? "por cable" : "por wifi")" + (mac.title.isEmpty ? "" : ": «\(mac.title)»"),
                              systemImage: peer.cabled ? "cable.connector" : "wifi")
                    } else {
                        Label("Sin conexión con el Mac. Abre LoopGrid en el Mac, con el cable o en la misma wifi.", systemImage: "desktopcomputer")
                    }
                }
                Section {
                    Picker("Maneja", selection: Binding(get: { hub.shownTarget }, set: { hub.choose(target: $0) })) {
                        Text("Automático").tag(LCTarget.auto)
                        Text("El Mac").tag(LCTarget.mac)
                        Text("Este \(Device.name)").tag(LCTarget.pad)
                    }
                    .pickerStyle(.segmented)
                    Picker("Plato", selection: Binding(get: { hub.shownDeck }, set: { hub.choose(deck: $0) })) {
                        ForEach(LCDeck.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("El Launch Control maneja")
                } footer: {
                    Text(hub.summary + ". Vale enchufado al Mac o al \(Device.name). En el aparato: Shift + Mute/Select cambia entre los dos; Shift + Track ‹ ›, plato A o B.")
                }
                .disabled(hub.deviceSide == nil)
                Section {
                    if mirror.phase == .off {
                        Button("Con el tema del \(Device.name)") { mirror.startWithMine() }
                            .disabled(peer == nil || mirror.session() == nil)
                        Button("Con el tema del Mac") { mirror.startWithTheirs() }
                            .disabled(peer == nil || model.mode != .standalone)
                    } else {
                        Picker("Suena", selection: Binding(get: { mirror.sounds }, set: { mirror.setSounds($0) })) {
                            Text("Suena el \(Device.name)").tag(LinkSide.pad)
                            Text("Suena el Mac").tag(LinkSide.mac)
                        }
                        .pickerStyle(.segmented)
                        .disabled(!mirror.isOn)
                        Button("Dejar de ir juntos", role: .destructive) { mirror.stop("Juntos terminado desde el \(Device.name)") }
                    }
                } header: {
                    Text("Juntos: el mismo tema en los dos")
                } footer: {
                    Text(mirror.message ?? (mirror.isOn ? "Lo que tocas en uno pasa en los dos."
                                            : "Abre el mismo tema en el Mac y en el \(Device.name): suena uno y se toca desde cualquiera."))
                }
            }
            .navigationTitle("Mac y Launch Control")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } } }
        }
    }
}

struct LinkSheetHost: ViewModifier {
    @ObservedObject var model: PadModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: $model.showLink) { LinkSheet(model: model, hub: model.controller, mirror: model.mirror) }
    }
}

/// En la tira de los platos: a quién maneja el Launch Control, o JUNTOS. Abre el panel.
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
        .accessibilityLabel("Mac y Launch Control")
    }

    private var title: String {
        if mirror.isOn { return "JUNTOS · suena el \(mirror.soundsHere ? Device.name : "Mac")" }
        if mirror.phase == .waiting { return "JUNTOS…" }
        if hub.deviceSide != nil { return hub.controlled == .pad ? "Mando → \(Device.name)" : hub.controlled == .mac ? "Mando → Mac" : "Mando → nadie" }
        return hub.bestPeer == nil ? "Mac: sin conexión" : "Mac"
    }
}

/// Carga del audio, en la tira de los platos (antes, en la barra de arriba).
struct StripCPU: View {
    @ObservedObject var meters: MetersModel
    var body: some View {
        Text("CPU \(meters.meters.load)%").font(.system(size: 11).monospacedDigit()).foregroundColor(PadColor.secondary).fixedSize()
    }
}
