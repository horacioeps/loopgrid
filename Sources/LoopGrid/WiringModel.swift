import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import Network

extension AppModel.Page {
    /// Pages that do not belong to the song: no deck bar or its keys.
    var isInfo: Bool { self == .news || self == .wiring || self == .manual || self == .library }
}

/// CONNECTIONS: what is connected to this Mac. The data comes from what is already running (the iPad link, the
/// tablet, MIDI, the audio output); only looked at with the page open.
final class WiringModel: ObservableObject {
    enum Way: String, Codable { case usb, wired, wifi, bluetooth, network, local, internet, builtIn }

    struct Node: Identifiable, Equatable, Codable {
        var id: String
        var symbol: String
        var name: String
        /// What it does: "Controls this Mac", "Plays on its own".
        var role: String
        /// Version of its program; nil if it doesn't say.
        var software: String?
        var system: String?
        var way: Way
        /// "USB cable", "Wifi"…
        var wayText: String
        var protocolText: String
        /// Measured round trip, in ms.
        var roundTrip: Double?
        var worst: Double?
        /// One way only, computed and not measured.
        var estimate: Double?
        var live = true
        /// A hit made there reaches the speaker: counts for "finger to sound".
        var plays = false
        var note: String?
        var seen: Date?

        /// How long it takes to reach the Mac.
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
    /// Those that were connected once: shown dimmed, with the last version they reported.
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
        case "usb": return (.usb, "USB cable")
        case "cable": return (.wired, "Wired network")
        case "wifi": return (.wifi, "Wi-Fi")
        case "local": return (.local, "On this Mac")
        default: return (.network, "Network")
        }
    }

    /// "iPad · iOS 6.1.3", "Mac · Safari"…, from what the browser reports.
    static func browser(_ agent: String) -> (name: String, system: String?, app: String) {
        let device = agent.contains("iPad") ? "iPad" : agent.contains("iPhone") ? "iPhone" : agent.contains("Android") ? "Tablet (Android)"
            : agent.contains("Macintosh") ? "Mac" : agent.contains("Windows") ? "Windows PC" : "Browser"
        var system: String?
        if let r = agent.range(of: #"OS \d+[_\d]*"#, options: .regularExpression), device.hasPrefix("iP") {
            system = "iOS " + agent[r].dropFirst(3).replacingOccurrences(of: "_", with: ".")
        } else if let r = agent.range(of: #"Android [\d.]+"#, options: .regularExpression) { system = String(agent[r]) }
        let app = agent.contains("Firefox") ? "Firefox" : agent.contains("Edg") ? "Edge" : agent.contains("Chrome") || agent.contains("CriOS") ? "Chrome" : agent.contains("Safari") ? "Safari" : "browser"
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
                    m.inputs[i].note = "Several sessions connected"
                    continue
                }
                m.inputs.append(Node(id: "claude", symbol: "sparkles", name: "Claude", role: "Controls this Mac", software: h?.app ?? "LoopGrid mcp",
                                     way: .local, wayText: "On this Mac", protocolText: "MCP, TCP with JSON", roundTrip: Self.median(l.rtts)))
                continue
            }
            let (w, t) = local ? (.local, "On this Mac") : Self.way(l.transport)
            let phone = (h?.app ?? h?.name ?? "").contains("Phone"), status = hubPeers.first { $0.id == ObjectIdentifier(l) }?.status
            var note: String?
            if status?.device == true { note = "Has the Launch Control plugged in" }
            if model.mirror.isOn, model.mirrorPeer == ObjectIdentifier(l) { note = "TOGETHER: the same song on both" }
            // No greeting yet, so who it is isn't known.
            guard let h else { continue }
            m.inputs.append(Node(id: "pad-\(h.name)-\(phone)", symbol: phone ? "iphone" : "ipad.landscape", name: h.name,
                                 role: l.standalone ? "Standalone: plays on its own" : "Remote: this Mac plays", software: h.app,
                                 system: h.system.map { s in h.model.map { "\(s) · \($0)" } ?? s }, way: w, wayText: t,
                                 protocolText: l.transport == "usb" ? "TCP with JSON, usbmux" : "TCP with JSON, Bonjour",
                                 roundTrip: Self.median(l.rtts), worst: Self.p90(l.rtts), plays: !l.standalone, note: note))
        }
        for l in model.remote?.scapeControls ?? [] {
            let (w, t) = l.isLocal ? (.local, "On this Mac") : Self.way(l.transport), h = l.hello
            m.inputs.append(Node(id: "scapes-\(h?.name ?? "")", symbol: "ipad", name: h?.name ?? "Landscapes controller", role: "LANDSCAPES controller", software: h?.app ?? "Landscapes",
                                 system: h?.system, way: w, wayText: t, protocolText: "TCP with JSON, Bonjour", roundTrip: Self.median(l.rtts), worst: Self.p90(l.rtts)))
        }
        var counts: [String: Int] = [:]
        for b in model.tablet.browsers {
            let (w, t) = Self.way(b.transport), a = Self.browser(b.agent), base = "web-\(a.name)-\(a.system ?? "")"
            counts[base, default: 0] += 1
            m.inputs.append(Node(id: counts[base]! > 1 ? "\(base)-\(counts[base]!)" : base, symbol: a.name == "iPhone" ? "iphone" : a.name.hasPrefix("iPad") || a.name.hasPrefix("Tab") ? "ipad" : "globe",
                                 name: a.name, role: "Tablet as controller: this Mac plays", software: "LoopGrid page \(MacAboutView.version) in \(a.app)", system: a.system,
                                 way: w, wayText: t, protocolText: "HTTP, WebSocket", roundTrip: Self.median(b.rtts), worst: Self.p90(b.rtts), plays: true))
        }
        for d in SystemWiring.midi() {
            let lc = d.name.contains("LCXL3") || d.name.contains("Launch Control XL 3")
            m.inputs.append(Node(id: "midi-\(d.name)", symbol: lc ? "slider.vertical.3" : "pianokeys", name: lc ? "Launch Control XL 3" : d.name,
                                 role: lc ? model.controller.summary : "Plugged in; LoopGrid doesn't use it", software: nil, system: d.maker.isEmpty ? nil : d.maker,
                                 way: d.bluetooth ? .bluetooth : .usb, wayText: d.bluetooth ? "Bluetooth" : "USB cable", protocolText: "MIDI",
                                 estimate: d.bluetooth ? 10 : 1, live: lc && model.controller.hasDevice))
        }
        if let r = model.outputs, r.separate, let o = SystemWiring.output(r.phonesDevice) {
            m.outputs.append(Node(id: "phones", symbol: "headphones", name: o.name, role: "Headphones: what only you hear", system: "\(Int(o.sampleRate)) Hz · buffer of \(o.bufferFrames) samples",
                                  way: o.bluetooth ? .bluetooth : o.way.contains("cable") ? .usb : o.way.contains("wifi") ? .wifi : .builtIn,
                                  wayText: o.way.prefix(1).uppercased() + o.way.dropFirst(), protocolText: "Core Audio", estimate: o.latencyMs,
                                  note: r.waitMs.main > 0 ? "The speakers wait \(r.waitMs.main) ms for them" : nil))
        }
        if let o = SystemWiring.output(model.outputs?.mainDevice) {
            m.audioMs = o.latencyMs
            m.outputs.append(Node(id: "audio", symbol: o.bluetooth ? "headphones" : "hifispeaker.2", name: o.name, role: "The sound comes out here",
                                  system: "\(Int(o.sampleRate)) Hz · buffer of \(o.bufferFrames) samples", way: o.bluetooth ? .bluetooth : o.way.contains("cable") ? .usb : o.way.contains("wifi") ? .wifi : .builtIn,
                                  wayText: o.way.prefix(1).uppercased() + o.way.dropFirst(), protocolText: "Core Audio", estimate: o.latencyMs,
                                  note: o.bluetooth ? "Plays late: for playing live, better a cable" : nil))
        }
        if let u = hubHost {
            measureHub(u)
            m.outputs.append(Node(id: "hub", symbol: "server.rack", name: u.host ?? "Server", role: "Links to share and iPad songs", way: .internet, wayText: "Internet",
                                  protocolText: "HTTPS", roundTrip: hub.ms, live: hub.ms != nil, note: hub.ms == nil && hub.date > .distantPast ? "Not responding" : nil))
        }
        // Those that were there and are not now.
        var changed = false
        for n in m.inputs where n.live && n.id != "claude" {
            var k = n
            (k.live, k.roundTrip, k.worst, k.note) = (false, nil, nil, nil)
            // The time, minute by minute: no need to write the settings every second.
            k.seen = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
            if seen[n.id] != k { seen[n.id] = k; changed = true }
        }
        if changed { save() }
        let ids = Set(m.inputs.map(\.id))
        m.inputs += seen.values.filter { !ids.contains($0.id) }.sorted { ($0.seen ?? .distantPast) > ($1.seen ?? .distantPast) }.prefix(4)
        if m != map { map = m }
    }

    /// How long it takes to open a connection to the server: one every 15 seconds.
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
            // Not counting the name lookup: only the connection handshake, one round trip.
            case .ready:
                c.requestEstablishmentReport(queue: .main) { r in end(r.map { $0.handshakes.first?.handshakeRTT ?? $0.duration }.map { $0 * 1000 }) }
            case .failed, .waiting: end(nil)
            default: break
            }
        }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { end(nil) }
    }
    /// The test captures also measure the server.
    static var probe = false

    /// Invented devices, to see the page full (`ui-snapshot --wiring demo`).
    func demo() {
        fake = true
        var m = Map(audioMs: 14)
        m.inputs = [
            Node(id: "a", symbol: "ipad.landscape", name: "iPad Pro", role: "Remote: this Mac plays", software: "LoopGrid Pad 0.9.6 (25)", system: "iPadOS 26.1 · iPad13,4", way: .usb, wayText: "USB cable",
                 protocolText: "TCP with JSON, usbmux", roundTrip: 2.1, worst: 3.4, plays: true, note: "Has the Launch Control plugged in"),
            Node(id: "b", symbol: "ipad", name: "iPad", role: "Tablet as controller: this Mac plays", software: "LoopGrid page v51 in Safari", system: "iOS 6.1.3", way: .wifi, wayText: "Wi-Fi",
                 protocolText: "HTTP, WebSocket", roundTrip: 38, worst: 92, plays: true),
            Node(id: "c", symbol: "iphone", name: "iPhone", role: "Standalone: plays on its own", system: nil, way: .wifi, wayText: "Wi-Fi", protocolText: "TCP with JSON, Bonjour", roundTrip: 24, worst: 41),
            Node(id: "d", symbol: "pianokeys", name: "BT keyboard", role: "Plugged in; LoopGrid doesn't use it", way: .bluetooth, wayText: "Bluetooth", protocolText: "MIDI", estimate: 10, live: false),
            Node(id: "claude", symbol: "sparkles", name: "Claude", role: "Controls this Mac", software: "LoopGrid mcp v51", way: .local, wayText: "On this Mac", protocolText: "MCP, TCP with JSON", roundTrip: 0.4),
        ]
        m.outputs = [
            Node(id: "audio", symbol: "headphones", name: "Headphones", role: "The sound comes out here", system: "48000 Hz · buffer of 512 samples", way: .bluetooth, wayText: "Bluetooth", protocolText: "Core Audio", estimate: 160,
                 note: "Plays late: for playing live, better a cable"),
            Node(id: "hub", symbol: "server.rack", name: "server", role: "Links to share and iPad songs", way: .internet, wayText: "Internet", protocolText: "HTTPS", roundTrip: 41),
        ]
        map = m
    }
}
