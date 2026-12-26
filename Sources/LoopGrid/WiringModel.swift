import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import Network

extension AppModel.Page {
    /// Páginas que no son de la canción: sin barra de platos ni sus teclas.
    var isInfo: Bool { self == .news || self == .wiring || self == .manual }
}

/// CONEXIONES: qué hay conectado a este Mac. Los datos salen de lo que ya está en marcha (el enlace del iPad, la
/// tableta, el MIDI, la salida de audio); solo se mira con la página abierta.
final class WiringModel: ObservableObject {
    enum Way: String, Codable { case usb, wired, wifi, bluetooth, network, local, internet, builtIn }

    struct Node: Identifiable, Equatable, Codable {
        var id: String
        var symbol: String
        var name: String
        /// Qué hace: «Manda en este Mac», «Suena por su cuenta».
        var role: String
        /// Versión de su programa; nil si no la dice.
        var software: String?
        var system: String?
        var way: Way
        /// «Cable USB», «Wifi»…
        var wayText: String
        var protocolText: String
        /// Ida y vuelta medida, en ms.
        var roundTrip: Double?
        var worst: Double?
        /// Solo ida, calculada y no medida.
        var estimate: Double?
        var live = true
        /// Un golpe dado ahí llega al altavoz: cuenta para «del dedo al sonido».
        var plays = false
        var note: String?
        var seen: Date?

        /// Lo que tarda en llegar al Mac.
        var oneWay: Double? { roundTrip.map { $0 / 2 } ?? estimate }
    }

    struct Map: Equatable {
        var inputs: [Node] = []
        var outputs: [Node] = []
        var audioMs: Double?
    }

    @Published private(set) var map = Map()
    weak var model: AppModel?
    private var timer: Timer?
    private var fake = false
    private var hub: (ms: Double?, date: Date, busy: Bool) = (nil, .distantPast, false)
    private lazy var hubHost: URL? = HubShare.Config.load()?.url
    private static let key = "wiringSeen"
    /// Los que estuvieron alguna vez: salen apagados, con la última versión que dijeron.
    private lazy var seen: [String: Node] = {
        guard model?.persist == true, let d = UserDefaults.standard.data(forKey: Self.key) else { return [:] }
        return (try? JSONDecoder().decode([String: Node].self, from: d)) ?? [:]
    }()

    func appear() {
        refresh()
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func disappear() { timer?.invalidate(); timer = nil }

    func forget(_ id: String) {
        seen[id] = nil
        save()
        refresh()
    }

    private func save() {
        guard model?.persist == true, let d = try? JSONEncoder().encode(seen) else { return }
        UserDefaults.standard.set(d, forKey: Self.key)
    }

    static func median(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.sorted()[v.count / 2] }
    static func p90(_ v: [Double]) -> Double? { v.count < 5 ? nil : v.sorted()[Int(Double(v.count) * 0.9)] }

    static func way(_ transport: String) -> (Way, String) {
        switch transport {
        case "usb": return (.usb, "Cable USB")
        case "cable": return (.wired, "Red por cable")
        case "wifi": return (.wifi, "Wifi")
        case "local": return (.local, "En este Mac")
        default: return (.network, "Red")
        }
    }

    /// «iPad · iOS 6.1.3», «Mac · Safari»…, de lo que cuenta el navegador.
    static func browser(_ agent: String) -> (name: String, system: String?, app: String) {
        let device = agent.contains("iPad") ? "iPad" : agent.contains("iPhone") ? "iPhone" : agent.contains("Android") ? "Tableta Android"
            : agent.contains("Macintosh") ? "Mac" : agent.contains("Windows") ? "PC con Windows" : "Navegador"
        var system: String?
        if let r = agent.range(of: #"OS \d+[_\d]*"#, options: .regularExpression), device.hasPrefix("iP") {
            system = "iOS " + agent[r].dropFirst(3).replacingOccurrences(of: "_", with: ".")
        } else if let r = agent.range(of: #"Android [\d.]+"#, options: .regularExpression) { system = String(agent[r]) }
        let app = agent.contains("Firefox") ? "Firefox" : agent.contains("Edg") ? "Edge" : agent.contains("Chrome") || agent.contains("CriOS") ? "Chrome" : agent.contains("Safari") ? "Safari" : "navegador"
        return (device, system, app)
    }

    func refresh() {
        guard !fake, let model else { return }
        var m = Map()
        let hubPeers = model.controller.peers
        for l in model.remote?.controls ?? [] {
            let h = l.hello, local = l.isLocal
            if h?.role == "claude" || (local && h == nil) {
                if let i = m.inputs.firstIndex(where: { $0.id == "claude" }) {
                    m.inputs[i].note = "Varias sesiones conectadas"
                    continue
                }
                m.inputs.append(Node(id: "claude", symbol: "sparkles", name: "Claude", role: "Manda en este Mac", software: h?.app ?? "LoopGrid mcp",
                                     way: .local, wayText: "En este Mac", protocolText: "MCP, TCP con JSON", roundTrip: Self.median(l.rtts)))
                continue
            }
            let (w, t) = local ? (.local, "En este Mac") : Self.way(l.transport)
            let phone = (h?.app ?? h?.name ?? "").contains("Phone"), status = hubPeers.first { $0.id == ObjectIdentifier(l) }?.status
            var note: String?
            if status?.device == true { note = "Tiene enchufado el Launch Control" }
            if model.mirror.isOn, model.mirrorPeer == ObjectIdentifier(l) { note = "JUNTOS: el mismo tema en los dos" }
            // Sin saludo aún, todavía no se sabe quién es.
            guard let h else { continue }
            m.inputs.append(Node(id: "pad-\(h.name)-\(phone)", symbol: phone ? "iphone" : "ipad.landscape", name: h.name,
                                 role: l.standalone ? "Autónomo: suena por su cuenta" : "Mando: suena este Mac", software: h.app,
                                 system: h.system.map { s in h.model.map { "\(s) · \($0)" } ?? s }, way: w, wayText: t,
                                 protocolText: l.transport == "usb" ? "TCP con JSON, usbmux" : "TCP con JSON, Bonjour",
                                 roundTrip: Self.median(l.rtts), worst: Self.p90(l.rtts), plays: !l.standalone, note: note))
        }
        for l in model.remote?.scapeControls ?? [] {
            let (w, t) = l.isLocal ? (.local, "En este Mac") : Self.way(l.transport), h = l.hello
            m.inputs.append(Node(id: "scapes-\(h?.name ?? "")", symbol: "ipad", name: h?.name ?? "Mando de paisajes", role: "Mando de PAISAJES", software: h?.app ?? "Paisajes",
                                 system: h?.system, way: w, wayText: t, protocolText: "TCP con JSON, Bonjour", roundTrip: Self.median(l.rtts), worst: Self.p90(l.rtts)))
        }
        var counts: [String: Int] = [:]
        for b in model.tablet.browsers {
            let (w, t) = Self.way(b.transport), a = Self.browser(b.agent), base = "web-\(a.name)-\(a.system ?? "")"
            counts[base, default: 0] += 1
            m.inputs.append(Node(id: counts[base]! > 1 ? "\(base)-\(counts[base]!)" : base, symbol: a.name == "iPhone" ? "iphone" : a.name.hasPrefix("iPad") || a.name.hasPrefix("Tab") ? "ipad" : "globe",
                                 name: a.name, role: "Tableta como mando: suena este Mac", software: "Página de LoopGrid \(MacAboutView.version) en \(a.app)", system: a.system,
                                 way: w, wayText: t, protocolText: "HTTP, WebSocket", roundTrip: Self.median(b.rtts), worst: Self.p90(b.rtts), plays: true))
        }
        for d in SystemWiring.midi() {
            let lc = d.name.contains("LCXL3") || d.name.contains("Launch Control XL 3")
            m.inputs.append(Node(id: "midi-\(d.name)", symbol: lc ? "slider.vertical.3" : "pianokeys", name: lc ? "Launch Control XL 3" : d.name,
                                 role: lc ? model.controller.summary : "Enchufado; LoopGrid no lo usa", software: nil, system: d.maker.isEmpty ? nil : d.maker,
                                 way: d.bluetooth ? .bluetooth : .usb, wayText: d.bluetooth ? "Bluetooth" : "Cable USB", protocolText: "MIDI",
                                 estimate: d.bluetooth ? 10 : 1, live: lc && model.controller.hasDevice))
        }
        if let r = model.outputs, r.separate, let o = SystemWiring.output(r.phonesDevice) {
            m.outputs.append(Node(id: "phones", symbol: "headphones", name: o.name, role: "Auriculares: lo que solo oyes tú", system: "\(Int(o.sampleRate)) Hz · búfer de \(o.bufferFrames) muestras",
                                  way: o.bluetooth ? .bluetooth : o.way.contains("cable") ? .usb : o.way.contains("wifi") ? .wifi : .builtIn,
                                  wayText: o.way.prefix(1).uppercased() + o.way.dropFirst(), protocolText: "Core Audio", estimate: o.latencyMs,
                                  note: r.waitMs.main > 0 ? "Los altavoces lo esperan \(r.waitMs.main) ms" : nil))
        }
        if let o = SystemWiring.output(model.outputs?.mainDevice) {
            m.audioMs = o.latencyMs
            m.outputs.append(Node(id: "audio", symbol: o.bluetooth ? "headphones" : "hifispeaker.2", name: o.name, role: "Por aquí sale el sonido",
                                  system: "\(Int(o.sampleRate)) Hz · búfer de \(o.bufferFrames) muestras", way: o.bluetooth ? .bluetooth : o.way.contains("cable") ? .usb : o.way.contains("wifi") ? .wifi : .builtIn,
                                  wayText: o.way.prefix(1).uppercased() + o.way.dropFirst(), protocolText: "Core Audio", estimate: o.latencyMs,
                                  note: o.bluetooth ? "Suena tarde: para tocar, mejor cable" : nil))
        }
        if let u = hubHost {
            measureHub(u)
            m.outputs.append(Node(id: "hub", symbol: "server.rack", name: u.host ?? "Servidor", role: "Enlaces para compartir y canciones del iPad", way: .internet, wayText: "Internet",
                                  protocolText: "HTTPS", roundTrip: hub.ms, live: hub.ms != nil, note: hub.ms == nil && hub.date > .distantPast ? "No contesta" : nil))
        }
        // Los que estuvieron y ahora no están.
        var changed = false
        for n in m.inputs where n.live && n.id != "claude" {
            var k = n
            (k.live, k.roundTrip, k.worst, k.note) = (false, nil, nil, nil)
            // La hora, de minuto en minuto: no hace falta escribir los ajustes cada segundo.
            k.seen = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
            if seen[n.id] != k { seen[n.id] = k; changed = true }
        }
        if changed { save() }
        let ids = Set(m.inputs.map(\.id))
        m.inputs += seen.values.filter { !ids.contains($0.id) }.sorted { ($0.seen ?? .distantPast) > ($1.seen ?? .distantPast) }.prefix(4)
        if m != map { map = m }
    }

    /// Lo que tarda en abrirse una conexión con el servidor: una cada 15 segundos.
    private func measureHub(_ u: URL) {
        guard !hub.busy, Date().timeIntervalSince(hub.date) > 15, let host = u.host, model?.persist == true || Self.probe else { return }
        hub.busy = true
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(u.port ?? 443))!, using: .tcp)
        var done = false
        func end(_ ms: Double?) {
            guard !done else { return }
            done = true
            hub = (ms, Date(), false)
            c.cancel()
        }
        c.stateUpdateHandler = { s in
            switch s {
            // Sin contar la búsqueda del nombre: solo el saludo de la conexión, una ida y vuelta.
            case .ready:
                c.requestEstablishmentReport(queue: .main) { r in end(r.map { $0.handshakes.first?.handshakeRTT ?? $0.duration }.map { $0 * 1000 }) }
            case .failed, .waiting: end(nil)
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { end(nil) }
    }
    /// Las capturas de prueba también miden el servidor.
    static var probe = false

    /// Aparatos inventados, para ver la página llena (`ui-snapshot --wiring demo`).
    func demo() {
        fake = true
        var m = Map(audioMs: 14)
        m.inputs = [
            Node(id: "a", symbol: "ipad.landscape", name: "iPad Pro", role: "Mando: suena este Mac", software: "LoopGrid Pad 0.9.6 (25)", system: "iPadOS 26.1 · iPad13,4", way: .usb, wayText: "Cable USB",
                 protocolText: "TCP con JSON, usbmux", roundTrip: 2.1, worst: 3.4, plays: true, note: "Tiene enchufado el Launch Control"),
            Node(id: "b", symbol: "ipad", name: "iPad", role: "Tableta como mando: suena este Mac", software: "Página de LoopGrid v51 en Safari", system: "iOS 6.1.3", way: .wifi, wayText: "Wifi",
                 protocolText: "HTTP, WebSocket", roundTrip: 38, worst: 92, plays: true),
            Node(id: "c", symbol: "iphone", name: "iPhone", role: "Autónomo: suena por su cuenta", system: nil, way: .wifi, wayText: "Wifi", protocolText: "TCP con JSON, Bonjour", roundTrip: 24, worst: 41),
            Node(id: "d", symbol: "pianokeys", name: "Teclado BT", role: "Enchufado; LoopGrid no lo usa", way: .bluetooth, wayText: "Bluetooth", protocolText: "MIDI", estimate: 10, live: false),
            Node(id: "claude", symbol: "sparkles", name: "Claude", role: "Manda en este Mac", software: "LoopGrid mcp v51", way: .local, wayText: "En este Mac", protocolText: "MCP, TCP con JSON", roundTrip: 0.4),
        ]
        m.outputs = [
            Node(id: "audio", symbol: "headphones", name: "Auriculares", role: "Por aquí sale el sonido", system: "48000 Hz · búfer de 512 muestras", way: .bluetooth, wayText: "Bluetooth", protocolText: "Core Audio", estimate: 160,
                 note: "Suena tarde: para tocar, mejor cable"),
            Node(id: "hub", symbol: "server.rack", name: "servidor", role: "Enlaces para compartir y canciones del iPad", way: .internet, wayText: "Internet", protocolText: "HTTPS", roundTrip: 41),
        ]
        map = m
    }
}
