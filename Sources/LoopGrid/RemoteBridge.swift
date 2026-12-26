import Combine
import Foundation
import LoopGridCore
import LoopGridRemote

/// Lo que el puente necesita de quien lo aloja: la app o el modo `serve` sin ventana.
protocol RemoteHost: AnyObject {
    var session: SessionController { get }
    var remoteTitle: String { get }
    var remoteDirty: Bool { get }
    var remoteSessions: [String] { get }
    /// Cambios propios del anfitrión (título, sesiones guardadas) que el iPad debe ver.
    var remoteChanges: AnyPublisher<Void, Never> { get }
    /// Ficheros de sesión que el iPad en modo Autónomo se puede copiar.
    var remoteSessionFiles: [URL] { get }
    func remoteOpen(_ name: String)
    func remoteSave()
}

/// Traduce órdenes del iPad a las mismas acciones que el ratón y le devuelve el estado.
final class RemoteBridge {
    let server = RemoteServer()
    /// Mando de PAISAJES del iPad 2 (`ScapeRemote.swift`): otro puerto y otro servicio Bonjour.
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
    /// Ida (media vuelta) de cada enlace, suavizada: los golpes de pad se graban adelantados eso.
    private var oneWayMs: [ObjectIdentifier: Double] = [:]

    /// Todo lo conectado: los mandos y, aparte, los de paisajes (CONEXIONES).
    var controls: [RemoteLink] { server.links }
    var scapeControls: [RemoteLink] { scapes.server.links }

    /// `usb`: abrir canal por el cable a los iPads enchufados. Solo la app de verdad: una
    /// instancia de prueba le "robaría" el iPad a la sesión que está sonando.
    /// `scapePort`: puerto del mando de paisajes (0 cualquiera, nil sin él); se anuncia con
    /// `scapeName` (o `name`) si hay alguno.
    init(host: RemoteHost, port: UInt16 = RemoteProtocol.defaultPort, advertise name: String?, usb useUSB: Bool = true,
         scapePort: UInt16? = nil, scapeName: String? = nil, controller: LaunchControlHub? = nil, mirror: ((MirrorMessage, RemoteLink) -> Void)? = nil) {
        self.host = host
        // El iPad en Autónomo: a quién maneja el Launch Control, y JUNTOS.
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
            scapes.onLog = { msg, fields in trace("remote", "paisajes: \(msg)", fields) }
            scapes.onCommand = { [weak self] c in
                guard let self, let host = self.host else { return }
                trace("remote", "orden del mando de paisajes", ["command": "\(c)"])
                _ = RemoteAdapter.apply(c, to: host.session)
            }
            scapes.current = { [weak self] in self?.buildState() }
            do {
                let shown = scapeName ?? name
                try scapes.start(name: shown ?? "LoopGrid", port: scapePort, advertise: shown != nil)
            } catch {
                trace("error", "no se pudo abrir el puerto del mando de paisajes", ["port": Int(scapePort), "error": "\(error)"])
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
            trace("error", "no se pudo abrir el puerto del iPad", ["port": Int(port), "error": "\(error)"])
        }

        // Por el cable: el Mac abre el canal hacia la app del iPad en cuanto se enchufa.
        usb.onLog = { msg, fields in trace("remote", msg, fields) }
        usb.onLink = { [weak self] link in self?.server.adopt(link) }
        if useUSB { usb.start() }

        host.session.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        host.remoteChanges.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
        // Latencia medida desde aquí: un ping por enlace cada segundo; cada 20, resumen en las trazas.
        server.onLatency = { [weak self] link, ms in
            guard let self else { return }
            let id = ObjectIdentifier(link)
            // Media vuelta, sin dejar que un pico aislado la dispare.
            let half = min(ms / 2, 60)
            oneWayMs[id] = oneWayMs[id].map { $0 * 0.8 + half * 0.2 } ?? half
            rtts[link.transport, default: []].append(ms)
            if rtts[link.transport]!.count >= 20 {
                let v = rtts[link.transport]!.sorted()
                trace("remote", "latencia", ["transport": link.transport, "medianMs": v[v.count / 2], "minMs": v[0],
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

    /// Los cambios llegan a ráfagas (objectWillChange va antes del cambio): se junta todo
    /// lo de esta vuelta del bucle y se manda una vez, ya con los valores nuevos.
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
        // Si nada cambia, uno por segundo basta para saber que la conexión sigue viva.
        if m == lastMeters && Date().timeIntervalSince(lastMetersSent) < 1 { return }
        lastMeters = m
        lastMetersSent = Date()
        server.broadcast(.meters(m))
    }

    private func apply(_ command: RemoteCommand, from link: RemoteLink) {
        guard let host else { return }
        if case .drumHit(let pad, let velocity, let semis) = command {
            // Sin traza por golpe (pueden ser decenas por segundo) y con el retraso de la red descontado al grabar.
            host.session.drums.hit(pad: pad, velocity: velocity, semis: semis, latencyMs: oneWayMs[ObjectIdentifier(link)] ?? 0)
            return
        }
        // El dedo del SCRATCH manda ~100 puntos por segundo: sin traza por punto.
        if case .scratch(let c) = command, case .move = c { RemoteAdapter.apply(command, to: host.session); return }
        if case .fetchFile = command {} else { trace("remote", "orden", ["command": "\(command)"]) }
        guard !RemoteAdapter.apply(command, to: host.session) else { return }
        switch command {
        case .openSession(let name): host.remoteOpen(name)
        case .saveSession: host.remoteSave()
        case .syncRequest: link.send(.syncManifest(makeManifest()))
        case .fetchFile(let path, let offset): sendChunk(path, offset: offset, to: link)
        default: break
        }
    }

    // MARK: - Modo Autónomo: copiar sesiones y samples al iPad

    /// Ficheros que el iPad puede pedir: solo los de la última lista que se le mandó.
    private var offered: Set<String> = []

    private func makeManifest() -> SyncManifest {
        guard let host else { return SyncManifest(sessions: [], files: []) }
        var sessions: [SyncManifest.Session] = []
        var paths: [String] = []
        for url in host.remoteSessionFiles {
            guard let data = try? Data(contentsOf: url),
                  let file = try? JSONDecoder().decode(SessionController.File.self, from: data) else { continue }
            sessions.append(.init(name: url.deletingPathExtension().lastPathComponent, json: String(decoding: data, as: UTF8.self)))
            paths += file.slots.map(\.path)
        }
        var files: [SyncManifest.File] = []
        for path in Set(paths).sorted() {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
            files.append(.init(path: path, size: (attrs[.size] as? NSNumber)?.intValue ?? 0,
                               modified: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0))
        }
        // Bancos de la página PADS: el kit.json tal cual (rutas relativas) y sus samples.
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
        trace("remote", "lista para el iPad", ["sessions": sessions.count, "files": files.count, "kits": kits.count,
                                               "bytes": files.reduce(0) { $0 + $1.size }])
        return SyncManifest(sessions: sessions, files: files, kits: kits)
    }

    private func sendChunk(_ path: String, offset: Int, to link: RemoteLink) {
        guard offered.contains(path), let handle = FileHandle(forReadingAtPath: path) else {
            trace("warn", "el iPad pide un fichero que no está en la lista", ["path": path])
            return
        }
        defer { try? handle.close() }
        let total = (try? handle.seekToEnd()).map(Int.init) ?? 0
        try? handle.seek(toOffset: UInt64(max(0, min(offset, total))))
        let data = (try? handle.read(upToCount: FileChunk.size)) ?? Data()
        link.send(.fileChunk(FileChunk(path: path, offset: offset, total: total, data: data)))
    }
}
