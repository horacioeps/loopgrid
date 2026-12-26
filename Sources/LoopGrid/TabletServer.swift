import AppKit
import CryptoKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import Network
import SwiftUI

/// La TABLETA como mando: LoopGrid sirve una página en la wifi y cualquier navegador la usa, también el
/// del iPad 2 (iOS 6): por eso la página (`TabletPage.swift`) va en JavaScript de 2012. Lanza clips, toca
/// las notas de la escala y los pads, y mezcla. No suena nada en ella ni se instala nada.
///
/// Un puerto TCP con HTTP justo para dar la página y pasar a WebSocket. Apagado de serie. Para mandar hay
/// que dar el código de 4 cifras; tras 5 fallos seguidos, medio minuto sin admitir a nadie.
final class TabletServer: ObservableObject {
    static let port: UInt16 = 47_830

    @Published private(set) var on = false
    @Published private(set) var clients = 0
    @Published private(set) var problem: String?
    @Published private(set) var code = ""
    private(set) var port: UInt16 = 0
    weak var model: AppModel?

    private var listener: NWListener?
    private var links: [ObjectIdentifier: Client] = [:]
    private var timer: Timer?
    private var fails = 0
    private var lockedUntil = Date.distantPast
    private var lastState = ""
    private var names: [String: String] = [:]
    /// Las pruebas no tocan los ajustes.
    var remember = true

    // MARK: Encender y apagar

    /// Al abrir la app: como se dejó.
    func start() { if UserDefaults.standard.bool(forKey: "tabletOn") { setOn(true) } }

    func setOn(_ v: Bool, port wanted: UInt16 = TabletServer.port) {
        guard v != on else { return }
        if remember { UserDefaults.standard.set(v, forKey: "tabletOn") }
        problem = nil
        guard v else {
            listener?.cancel()
            listener = nil
            links.values.forEach { $0.connection.cancel() }
            links = [:]
            clients = 0
            timer?.invalidate()
            on = false
            return
        }
        code = (remember ? UserDefaults.standard.string(forKey: "tabletCode") : nil) ?? ""
        if code.count != 4 { newCode() }
        do {
            let l = try NWListener(using: RemoteLink.parameters, on: wanted == 0 ? .any : NWEndpoint.Port(rawValue: wanted)!)
            l.stateUpdateHandler = { [weak self, weak l] s in
                guard let self, l === listener else { return }
                switch s {
                case .ready: port = l?.port?.rawValue ?? 0; objectWillChange.send()
                case .failed(let e):
                    trace("error", "la tableta no puede escuchar", ["error": "\(e)"])
                    setOn(false)
                    problem = "No se puede abrir el puerto \(wanted). ¿Hay otra LoopGrid abierta?"
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: .main)
            listener = l
            on = true
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer!, forMode: .common)
        } catch {
            problem = "No se puede abrir el puerto \(wanted): \(error.localizedDescription)"
        }
    }

    func newCode() {
        code = String(format: "%04d", Int.random(in: 0...9999))
        if remember { UserDefaults.standard.set(code, forKey: "tabletCode") }
        links.values.forEach { $0.connection.cancel() }
    }

    /// Para las pruebas: sin esperar el medio minuto.
    func unlock() { (fails, lockedUntil) = (0, .distantPast) }

    /// Lo que se escribe en la tableta: la dirección de este Mac en la red.
    var address: String? { Self.localIP().map { "http://\($0):\(port)" } }

    /// La IPv4 de la wifi o del cable (en0, en1…), no la de una VPN.
    static func localIP() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [(String, String)] = []
        var p = list
        while let i = p {
            defer { p = i.pointee.ifa_next }
            let name = String(cString: i.pointee.ifa_name)
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), name.hasPrefix("en"),
                  i.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if !ip.hasPrefix("169.254.") { found.append((name, ip)) }
        }
        return found.sorted { $0.0 < $1.0 }.first?.1
    }

    // MARK: Conexiones

    private final class Client {
        let connection: NWConnection
        var buffer = Data()
        var socket = false
        /// Ya dio el código.
        var trusted = false
        /// Para CONEXIONES: el navegador, desde dónde y las últimas idas y vueltas en ms.
        var agent = "", rtts: [Double] = [], pinged: Date?
        init(_ c: NWConnection) { connection = c }
    }

    private func accept(_ c: NWConnection) {
        guard links.count < 24 else { c.cancel(); return }
        let k = Client(c), id = ObjectIdentifier(k)
        links[id] = k
        c.stateUpdateHandler = { [weak self] s in
            switch s {
            case .failed, .cancelled: self?.drop(id)
            default: break
            }
        }
        c.start(queue: .main)
        read(k)
        // Quien abre el puerto y no pide nada, fuera.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak k] in if let k, !k.socket { k.connection.cancel() } }
    }

    private func drop(_ id: ObjectIdentifier) {
        links[id] = nil
        countClients()
    }

    private func countClients() {
        let n = links.values.filter(\.trusted).count
        if n != clients { clients = n }
    }

    private func read(_ k: Client) {
        k.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 14) { [weak self, weak k] data, _, done, error in
            guard let self, let k else { return }
            if let data { k.buffer.append(data) }
            k.socket ? frames(k) : request(k)
            if done || error != nil || k.buffer.count > 1 << 16 { k.connection.cancel(); return }
            read(k)
        }
    }

    private func request(_ k: Client) {
        guard let end = k.buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
        let lines = String(decoding: k.buffer[k.buffer.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        k.buffer = Data(k.buffer[end.upperBound...])
        var head: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":") else { continue }
            head[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        let first = lines[0].split(separator: " ").map(String.init)
        guard first.count == 3, first[0] == "GET" else { return reply(k, "405 Method Not Allowed", "") }
        let path = first[1].split(separator: "?").first.map(String.init) ?? "/"
        if path == "/ws", let key = head["sec-websocket-key"] {
            // Solo desde nuestra propia página: otra web abierta en ese navegador no puede entrar.
            guard let host = head["host"], head["origin"] == "http://" + host else { return reply(k, "403 Forbidden", "") }
            let sum = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            k.socket = true
            k.agent = head["user-agent"] ?? ""
            raw(k, Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(sum)\r\n\r\n".utf8))
            frames(k)
            return
        }
        path == "/" ? reply(k, "200 OK", TabletPage.html) : reply(k, "404 Not Found", "")
    }

    private func reply(_ k: Client, _ status: String, _ body: String) {
        let b = Data(body.utf8)
        let h = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(b.count)\r\nCache-Control: no-store\r\n"
            + "X-Frame-Options: DENY\r\nConnection: close\r\n\r\n"
        k.connection.send(content: Data(h.utf8) + b, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak k] _ in
            k?.connection.cancel()
        })
    }

    private func raw(_ k: Client, _ d: Data) { k.connection.send(content: d, completion: .contentProcessed { _ in }) }

    static func frame(_ payload: Data, opcode: UInt8 = 1) -> Data {
        var d = Data([0x80 | opcode])
        if payload.count < 126 { d.append(UInt8(payload.count)) } else if payload.count < 65536 {
            d.append(contentsOf: [126, UInt8(payload.count >> 8), UInt8(payload.count & 255)])
        } else {
            d.append(127)
            for i in (0..<8).reversed() { d.append(UInt8((payload.count >> (8 * i)) & 255)) }
        }
        return d + payload
    }

    private func frames(_ k: Client) {
        while true {
            let b = [UInt8](k.buffer)
            guard b.count >= 2 else { return }
            let op = b[0] & 15, masked = b[1] & 128 != 0
            var n = Int(b[1] & 127), at = 2
            if n == 126 {
                guard b.count >= 4 else { return }
                n = Int(b[2]) << 8 | Int(b[3])
                at = 4
            }
            // El navegador siempre enmascara, y ninguna orden pasa de unos bytes.
            guard masked, b[0] & 128 != 0, n <= 4096 else { k.connection.cancel(); return }
            guard b.count >= at + 4 + n else { return }
            let mask = b[at..<(at + 4)].map { $0 }
            let payload = Data((0..<n).map { b[at + 4 + $0] ^ mask[$0 & 3] })
            k.buffer = Data(b[(at + 4 + n)...])
            switch op {
            case 1: message(k, payload)
            case 8: k.connection.cancel(); return
            case 9: raw(k, Self.frame(payload, opcode: 10))
            case 10: if let p = k.pinged { k.rtts = k.rtts.suffix(29) + [Date().timeIntervalSince(p) * 1000]; k.pinged = nil }
            default: break
            }
        }
    }

    private func send(_ k: Client, _ text: String) { raw(k, Self.frame(Data(text.utf8))) }

    // MARK: Órdenes

    private func message(_ k: Client, _ data: Data) {
        guard let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let c = m["c"] as? String else { return }
        guard k.trusted else {
            guard c == "code" else { return }
            guard Date() >= lockedUntil else { send(k, #"{"t":"no","wait":1}"#); return }
            guard (m["v"] as? String) == code else {
                fails += 1
                if fails >= 5 { lockedUntil = Date().addingTimeInterval(30); fails = 0 }
                trace("warn", "tableta: código incorrecto")
                send(k, #"{"t":"no"}"#)
                return
            }
            fails = 0
            k.trusted = true
            countClients()
            trace("remote", "tableta conectada")
            lastState = state()
            send(k, lastState)
            return
        }
        perform(c, m, k)
    }

    private func perform(_ c: String, _ m: [String: Any], _ k: Client) {
        guard let model else { return }
        func int(_ key: String, _ r: Range<Int>) -> Int? { (m[key] as? NSNumber).flatMap { $0.doubleValue.isFinite ? $0.intValue : nil }.flatMap { r.contains($0) ? $0 : nil } }
        func num(_ key: String) -> Double? { (m[key] as? NSNumber)?.doubleValue }
        let s = model.visibleSession, pair = model.deckPair, T = 0..<SessionController.tracks, S = 0..<SessionController.scenes
        switch c {
        case "launch": if let t = int("t", T), let sc = int("s", S), s.slot(SlotID(track: t, scene: sc)).status == .ready { s.launch(SlotID(track: t, scene: sc)) }
        case "scene": if let sc = int("s", S) { s.launchScene(sc) }
        case "stop": if let t = int("t", T) { s.stopTrack(t) }
        case "mute": if let t = int("t", T) { s.setMute(t, !s.mix[t].mute) }
        case "solo": if let t = int("t", T) { s.setSolo(t, !s.mix[t].solo) }
        case "vol": if let t = int("t", T), let v = num("v") { s.setVolume(t, db: min(6, max(-60, v))) }
        case "play": model.session.play()
        case "stopAll": pair.stopBoth()
        case "deck": if let d = int("d", 0..<4), pair.session(d) != nil { model.showDeck(d) }
        case "xf": if let x = num("x"), !pair.netOn { pair.setCrossfader(min(1, max(0, x))) }
        case "net": if let x = num("x"), let y = num("y"), pair.netOn { pair.setNet(point: SIMD2(min(2, max(-1, x)), min(2, max(-1, y)))) }
        case "auto": if model.canMix { pair.auto.setOn(!pair.auto.on) }
        case "variant": s.cycleVariants()
        case "open": s.drums.ensureKit(); s.drums.openTones()
        case "hit": if let p = int("p", 0..<16) { s.drums.hit(pad: p) }
        case "tone": if let i = int("i", 0..<Tones.names.count), let n = int("n", 0..<128) { s.drums.tone(i, midi: n) }
        case "note":
            if let p = int("p", 0..<16), let n = int("n", 0..<128) {
                let pitch = s.drums.padPitches[p]
                s.drums.hit(pad: p, semis: DrumCatalog.semis(toMidi: n, samplePitch: pitch, tonic: s.key.tonic))
            }
        case "ping": send(k, #"{"t":"pong"}"#)
        default: break
        }
    }

    // MARK: Lo que ve

    private var lastBeat = -1
    private var lastPing = Date.distantPast

    /// Los navegadores conectados: id estable mientras dure, navegador, medio y latencias.
    var browsers: [(id: String, agent: String, transport: String, rtts: [Double])] {
        links.filter(\.value.trusted).map { id, k in
            let p = k.connection.currentPath
            var host = ""
            if case .hostPort(let h, _)? = p?.remoteEndpoint ?? k.connection.endpoint { host = "\(h)" }
            let way = host.hasPrefix("127.") || host.hasPrefix("::1") ? "local" : p?.usesInterfaceType(.wiredEthernet) == true ? "cable" : p?.usesInterfaceType(.wifi) == true ? "wifi" : "red"
            return ("tablet-\(id.hashValue)", k.agent, way, k.rtts)
        }.sorted { $0.0 < $1.0 }
    }

    private func tick() {
        guard clients > 0, let model else { return }
        let ready = links.values.filter(\.trusted)
        if Date().timeIntervalSince(lastPing) >= 2 {
            lastPing = Date()
            // El navegador contesta solo a los pings de WebSocket, sin tocar la página.
            for k in ready where k.pinged.map({ Date().timeIntervalSince($0) > 6 }) ?? true { k.pinged = Date(); raw(k, Self.frame(Data("t".utf8), opcode: 9)) }
        }
        let s = state()
        if s != lastState {
            lastState = s
            ready.forEach { send($0, s) }
        }
        let live = model.session.live, beat = model.session.transportPlaying ? live.sixteenth / 4 : -1
        if beat != lastBeat {
            lastBeat = beat
            ready.forEach { send($0, #"{"t":"b","b":\#(beat)}"#) }
        }
    }

    /// El nombre del loop sin el de la canción delante, que en casillas tan pequeñas solo estorba.
    private func name(_ raw: String, song: String) -> String {
        let key = song + "/" + raw
        if let n = names[key] { return n }
        if names.count > 4000 { names = [:] }
        let n = SlotInfo.shortName(raw, title: song)
        names[key] = n
        return n
    }

    /// Todo lo que pinta la tableta, en unos 5 KB.
    func state() -> String {
        guard let model else { return "{}" }
        let s = model.visibleSession, pair = model.deckPair, d = s.drums
        let title = model.deckTitle(model.deck) ?? "", song = title.components(separatedBy: " (v")[0]
        let slots: [[Any]] = (0..<SessionController.tracks).map { t in
            (0..<SessionController.scenes).map { sc -> Any in
                let i = s.slot(SlotID(track: t, scene: sc))
                guard i.status != .empty else { return 0 }
                var o: [String: Any] = ["n": name(i.name, song: song)]
                if i.status != .ready { o["x"] = 1 }
                if let v = i.variantIndex { o["v"] = v }
                return o
            }
        }
        let layout = DeckPair.layout(pair.members), at = pair.netPoint
        let o: [String: Any] = [
            "t": "s", "title": title, "bpm": s.bpm, "key": s.key.short, "playing": model.session.transportPlaying,
            "deck": model.deck, "decks": (0..<4).map { model.deckTitle($0) ?? "" as Any },
            "tracks": (0..<SessionController.tracks).map { t -> [String: Any] in
                ["n": s.mix[t].name, "m": s.mix[t].mute, "s": s.mix[t].solo, "v": (s.mix[t].volumeDb * 10).rounded() / 10,
                 "p": s.playingSlot[t] ?? -1, "q": s.queuedSlot[t] ?? -2]
            },
            "slots": slots, "variant": s.variantLabels.isEmpty ? "" : (s.commonVariant ?? "Mezclado"),
            "xf": model.hasB && !pair.netOn ? (pair.crossfader * 1000).rounded() / 1000 : -1, "auto": pair.auto.on,
            "net": pair.netOn ? ["x": (at.x * 1000).rounded() / 1000, "y": (at.y * 1000).rounded() / 1000,
                                 "nodes": pair.members.map { [$0, layout[$0]!.x, layout[$0]!.y] as [Any] }] as Any : 0,
            "tones": Tones.names, "pads": d.padNames, "pitch": d.padPitches.map { $0.map { ($0 * 10).rounded() / 10 } ?? -1 },
            "tonic": s.key.tonic, "scale": s.scale.intervals(for: s.key), "scaleName": s.scale.title,
        ]
        guard let j = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: j, as: UTF8.self)
    }
}

// MARK: - En la ventana del Mac

struct TabletButton: View {
    @ObservedObject var tablet: TabletServer

    var body: some View {
        Button { if let m = tablet.model { KeyboardMap.shared.toggle(.tablet, model: m) } } label: {
            HStack(spacing: 5) {
                Image(systemName: tablet.on ? "ipad.landscape.badge.play" : "ipad.landscape").font(.lg(size: 12))
                if tablet.clients > 0 { Text("\(tablet.clients)").font(.lg(size: 11, weight: .semibold)) }
            }
        }
        .buttonStyle(BarButtonStyle(on: tablet.on))
        .keyHintBelow(.ui("tablet"))
        .lgAnchor("tablet")
        .accessibilityLabel("Tableta como mando")
        .lgHelp("Tableta como mando: abre LoopGrid en el navegador del iPad 2 (o de cualquier tableta o móvil) para lanzar clips, tocar notas y mezclar. El sonido sale por el Mac.")
    }
}

struct TabletPanel: View {
    let model: AppModel
    @ObservedObject var tablet: TabletServer
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Tableta como mando")
            HStack(spacing: 8) {
                button("tablet.on", tablet.on ? "Encendido" : "Apagado", on: tablet.on)
                if tablet.on { Text(tablet.clients == 0 ? "nadie conectado" : tablet.clients == 1 ? "1 conectada" : "\(tablet.clients) conectadas").foregroundColor(Palette.secondary) }
            }
            if let p = tablet.problem { Text(p).foregroundColor(Palette.failed) }
            if tablet.on {
                Text("1. En la tableta, con la misma wifi, abre Safari y escribe:").foregroundColor(Palette.secondary)
                HStack(spacing: 10) {
                    Text(tablet.address ?? "este Mac no está en ninguna red").font(.lg(size: 20, weight: .bold).monospacedDigit()).textSelection(.enabled)
                    button("tablet.copy", "Copiar", on: false)
                }
                Text("2. Escribe este código (solo la primera vez):").foregroundColor(Palette.secondary)
                HStack(spacing: 10) {
                    Text(tablet.code).font(.lg(size: 28, weight: .heavy).monospacedDigit())
                    button("tablet.code", "Otro código", on: false)
                }
                Text("3. Para verlo a pantalla completa: en Safari, compartir › Añadir a pantalla de inicio.").foregroundColor(Palette.secondary)
            } else {
                Text("Sirve el iPad 2 y cualquier tableta o móvil con navegador. No se instala nada: el sonido sale por el Mac.").foregroundColor(Palette.secondary)
            }
        }
        .font(.lg(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .frame(width: lgs(460), alignment: .leading)
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private func button(_ id: String, _ title: String, on: Bool) -> some View {
        Button { keys.perform(.ui(id), model: model) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip(on: on) }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }
}

extension AppModel {
    func performTablet(_ id: String) {
        switch id {
        case "tablet.on": tablet.setOn(!tablet.on)
        case "tablet.copy":
            guard let a = tablet.address else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(a, forType: .string)
        case "tablet.code": if tablet.on { tablet.newCode() }
        default: break
        }
    }
}
