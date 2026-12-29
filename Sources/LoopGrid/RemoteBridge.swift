import Combine
import Foundation
import LoopGridCore
import LoopGridRemote

/// What the bridge needs from its host: the app or the windowless `serve` mode.
protocol RemoteHost: AnyObject {
    var session: SessionController { get }
    var remoteTitle: String { get }
    var remoteDirty: Bool { get }
    var remoteSessions: [String] { get }
    /// Host's own changes (title, saved sessions) that the iPad must see.
    var remoteChanges: AnyPublisher<Void, Never> { get }
    /// Session files that the iPad in Standalone mode can copy.
    var remoteSessionFiles: [URL] { get }
    func remoteOpen(_ name: String)
    func remoteSave()
}

/// Translates iPad commands into the same actions as the mouse and returns the state.
final class RemoteBridge {
    let server = RemoteServer()
    /// LANDSCAPES remote of the iPad 2 (`ScapeRemote.swift`): another port and Bonjour service.
    let scapes = ScapeHost()
    private let usb = USBMuxConnector()
    private weak var host: RemoteHost?
    private var lastState: RemoteState?
    private var lastMeters: RemoteMeters?
    private var lastMetersSent = Date.distantPast
    private var pending = false
    private var subscriptions: [AnyCancellable] = []
    private var meterTimer: Timer?
    private var pingTimer: Timer?
    private var rtts: [String: [Double]] = [:]
    /// One way (half round trip) of each link, smoothed: pad hits are recorded that much earlier.
    private var oneWayMs: [ObjectIdentifier: Double] = [:]

    /// Everything connected: the remotes and, separately, the landscape ones (CONNECTIONS).
    var controls: [RemoteLink] { server.links }
    var scapeControls: [RemoteLink] { scapes.server.links }

    /// `usb`: open a channel over the cable to plugged-in iPads. Only the real app: a
    /// test instance would “steal” the iPad from the session that is playing.
    /// `scapePort`: port of the landscape remote (0 any, nil without it); advertised with
    /// `scapeName` (or `name`) if there is one.
    init(host: RemoteHost, port: UInt16 = RemoteProtocol.defaultPort, advertise name: String?, usb useUSB: Bool = true,
         scapePort: UInt16? = nil, scapeName: String? = nil, controller: LaunchControlHub? = nil, mirror: ((MirrorMessage, RemoteLink) -> Void)? = nil) {
        self.host = host
        // The iPad in Standalone: whom the Launch Control controls, and TOGETHER.
        server.onHello = { [weak controller] h, link in
            guard h.role != "claude" else { return }
            controller?.peerUp(ObjectIdentifier(link), transport: { [weak link] in link?.transport ?? "wifi" },
                               send: { [weak link] in link?.send($0) })
        }
        server.onDisconnect = { [weak controller] link in controller?.peerDown(ObjectIdentifier(link)) }
        server.onPeerMessage = { [weak controller] msg, link in
            switch msg {
            case .launchControl(let m): controller?.receive(m, from: ObjectIdentifier(link))
            case .mirror(let m): mirror?(m, link)
            default: break
            }
        }
        if let scapePort {
            scapes.onLog = { msg, fields in trace("remote", "landscapes: \(msg)", fields) }
            scapes.onCommand = { [weak self] c in
                guard let self, let host = self.host else { return }
                trace("remote", "command from the landscapes controller", ["command": "\(c)"])
                _ = RemoteAdapter.apply(c, to: host.session)
            }
            scapes.current = { [weak self] in self?.buildState() }
            do {
                let shown = scapeName ?? name
                try scapes.start(name: shown ?? "LoopGrid", port: scapePort, advertise: shown != nil)
            } catch {
                trace("error", "could not open the landscapes controller port", ["port": Int(scapePort), "error": "\(error)"])
            }
        }
        server.onLog = { msg, fields in trace("remote", msg, fields) }
        server.onConnect = { [weak self] link in
            guard let self else { return }
            link.send(.hello(RemoteHello(role: "mac", name: Host.current().localizedName ?? "Mac")))
            if let s = buildState() { link.send(.state(s)) }
        }
        server.onCommand = { [weak self] command, link in self?.apply(command, from: link) }
        do {
            try server.start(port: port, advertise: name)
        } catch {
            trace("error", "could not open the iPad port", ["port": Int(port), "error": "\(error)"])
        }

        // Over the cable: the Mac opens the channel to the iPad app as soon as it is plugged in.
        usb.onLog = { msg, fields in trace("remote", msg, fields) }
        usb.onLink = { [weak self] link in self?.server.adopt(link) }
        if useUSB { usb.start() }

        host.session.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        host.session.fine.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        host.remoteChanges.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        // Latency measured from here: one ping per link each second; every 20, summary in the traces.
        server.onLatency = { [weak self] link, ms in
            guard let self else { return }
            let id = ObjectIdentifier(link)
            // Half a round trip, without letting an isolated spike blow it up.
            let half = min(ms / 2, 60)
            oneWayMs[id] = oneWayMs[id].map { $0 * 0.8 + half * 0.2 } ?? half
            rtts[link.transport, default: []].append(ms)
            if rtts[link.transport]!.count >= 20 {
                let v = rtts[link.transport]!.sorted()
                trace("remote", "latency", ["transport": link.transport, "medianMs": v[v.count / 2], "minMs": v[0],
                                             "p90Ms": v[Int(Double(v.count) * 0.9)], "maxMs": v.last!])
                rtts[link.transport] = []
            }
        }
        pingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            (server.links + scapes.server.links).forEach { $0.send(.ping(Date().timeIntervalSince1970)) }
        }
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.sendMeters() }
        RunLoop.main.add(meterTimer!, forMode: .common)
    }

    /// Changes arrive in bursts (objectWillChange comes before the change): all of this
    /// turn of the loop is gathered and sent once, already with the new values.
    private func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending = false
            guard !server.links.isEmpty || scapes.clients > 0, let s = buildState(), s != lastState else { return }
            lastState = s
            server.broadcast(.state(s))
            scapes.update(s)
        }
    }

    func buildState() -> RemoteState? {
        guard let host else { return nil }
        return RemoteAdapter.state(host.session, title: host.remoteTitle, dirty: host.remoteDirty, sessions: host.remoteSessions)
    }

    private func sendMeters() {
        guard let host, !server.links.isEmpty || scapes.clients > 0 else { return }
        let m = RemoteAdapter.meters(host.session)
        scapes.meters(m)
        // If nothing changes, one per second is enough to know the connection is still alive.
        if m == lastMeters && Date().timeIntervalSince(lastMetersSent) < 1 { return }
        lastMeters = m
        lastMetersSent = Date()
        server.broadcast(.meters(m))
    }

    private func apply(_ command: RemoteCommand, from link: RemoteLink) {
        guard let host else { return }
        if case .drumHit(let pad, let velocity, let semis) = command {
            // No trace per hit (there can be tens per second) and with net delay deducted on recording.
            host.session.drums.hit(pad: pad, velocity: velocity, semis: semis, latencyMs: oneWayMs[ObjectIdentifier(link)] ?? 0)
            return
        }
        // The SCRATCH finger sends ~100 points per second: no trace per point.
        if case .scratch(let c) = command, case .move = c { RemoteAdapter.apply(command, to: host.session); return }
        if case .fetchFile = command {} else { trace("remote", "command", ["command": "\(command)"]) }
        guard !RemoteAdapter.apply(command, to: host.session) else { return }
        switch command {
        case .openSession(let name): host.remoteOpen(name)
        case .saveSession: host.remoteSave()
        case .syncRequest: link.send(.syncManifest(makeManifest()))
        case .fetchFile(let path, let offset): sendChunk(path, offset: offset, to: link)
        default: break
        }
    }

    // MARK: - Standalone mode: copy sessions and samples to the iPad

    /// Files the iPad can request: only those in the last list sent to it.
    private var offered: Set<String> = []

    private func makeManifest() -> SyncManifest {
        guard let host else { return SyncManifest(sessions: [], files: []) }
        var sessions: [SyncManifest.Session] = []
        var paths: [String] = []
        for url in host.remoteSessionFiles {
            guard let data = try? Data(contentsOf: url),
                  let file = try? JSONDecoder().decode(SessionController.File.self, from: data) else { continue }
            sessions.append(.init(name: url.deletingPathExtension().lastPathComponent, json: String(decoding: data, as: UTF8.self)))
            paths += file.allPaths
        }
        var files: [SyncManifest.File] = []
        for path in Set(paths).sorted() {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
            files.append(.init(path: path, size: (attrs[.size] as? NSNumber)?.intValue ?? 0,
                               modified: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0))
        }
        // Kits of the PADS page: the kit.json as is (relative paths) and its samples.
        var kits: [SyncManifest.Session] = []
        for name in DrumKits.names() where name != DrumKits.synthName {
            let folder = DrumKits.kitURL(name)
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("kit.json")),
                  let kit = try? JSONDecoder().decode(DrumKitFile.self, from: data) else { continue }
            kits.append(.init(name: name, json: String(decoding: data, as: UTF8.self)))
            for file in Set(kit.pads.compactMap { $0?.file }).sorted() {
                let path = folder.appendingPathComponent(file).path
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
                files.append(.init(path: path, size: (attrs[.size] as? NSNumber)?.intValue ?? 0,
                                   modified: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0))
            }
        }
        offered = Set(files.map(\.path))
        trace("remote", "list for the iPad", ["sessions": sessions.count, "files": files.count, "kits": kits.count,
                                               "bytes": files.reduce(0) { $0 + $1.size }])
        return SyncManifest(sessions: sessions, files: files, kits: kits)
    }

    private func sendChunk(_ path: String, offset: Int, to link: RemoteLink) {
        guard offered.contains(path), let handle = FileHandle(forReadingAtPath: path) else {
            trace("warn", "the iPad is asking for a file that is not on the list", ["path": path])
            return
        }
        defer { try? handle.close() }
        let total = (try? handle.seekToEnd()).map(Int.init) ?? 0
        try? handle.seek(toOffset: UInt64(max(0, min(offset, total))))
        let data = (try? handle.read(upToCount: FileChunk.size)) ?? Data()
        link.send(.fileChunk(FileChunk(path: path, offset: offset, total: total, data: data)))
    }
}
