import Combine
import Foundation
import LoopGridCore
import LoopGridRemote
import Network

/// LoopGrid sin ventana para probar el iPad (o un iPad falso) contra él.
final class HeadlessHost: RemoteHost {
    let session: SessionController
    let host: AudioHost?
    var name: String
    var remoteTitle: String { name }
    var remoteDirty: Bool { false }
    var remoteSessions: [String] { [] }
    /// El fichero que se sirve: lo que un iPad en modo Autónomo se puede copiar.
    var sessionURL: URL?
    var remoteSessionFiles: [URL] { sessionURL.map { [$0] } ?? [] }
    var remoteChanges: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
    private var pump: Timer?

    init(file: SessionController.File, name: String, silent: Bool) {
        host = try? AudioHost()
        if silent { host?.setSilent(true) }
        session = SessionController(mixer: host?.mixer ?? Mixer(sampleRate: 48000))
        session.useCache = true
        self.name = name
        session.restore(file)
        session.scapes.open(name)
        pump = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.session.pump() }
    }

    func remoteOpen(_ name: String) {}
    func remoteSave() {}
}

enum RemoteCLI {
    /// Socket TCP conectado a "host:puerto", como el que devuelve usbmuxd.
    static func rawSocket(_ target: String) -> Int32? {
        let parts = target.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]) else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, String(parts[0]), &addr.sin_addr)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if ok != 0 { close(fd); return nil }
        return fd
    }

    /// `serve SESION.json [--port N] [--seconds S] [--silent] [--advertise]`
    static func serve(_ rest: [String]) throws -> Int32 {
        guard let path = CLI.positional(rest).first else { throw CLI.usage }
        let url = URL(fileURLWithPath: path)
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        // Servidor de prueba: AUTO guarda estrellas y registros en una carpeta temporal.
        ImproMemory.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-serve-impro", isDirectory: true)
        // Y los PAISAJES, también en una temporal (empiezan de cero en cada prueba).
        // (`--scapes-dir DIR`: los de esa carpeta, para probar el mando de paisajes con paisajes ya hechos.)
        LandscapeRecorder.directory = CLI.option(rest, "--scapes-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-serve-paisajes-\(CLI.stamp())", isDirectory: true)
        let host = HeadlessHost(file: file, name: url.deletingPathExtension().lastPathComponent,
                                silent: rest.contains("--silent"))
        host.sessionURL = url
        let port = UInt16(CLI.option(rest, "--port") ?? "") ?? RemoteProtocol.defaultPort
        let bridge = RemoteBridge(host: host, port: port,
                                  advertise: rest.contains("--advertise") ? "LoopGrid (prueba)" : nil,
                                  usb: rest.contains("--usb"),
                                  scapePort: CLI.option(rest, "--scapes-port").flatMap { UInt16($0) },
                                  scapeName: rest.contains("--advertise-scapes") ? "LoopGrid (prueba)" : nil)
        // Hace de usbmuxd en las pruebas: el Mac abre el canal hasta el puerto del cable del iPad.
        if let target = CLI.option(rest, "--connect-to"), let fd = rawSocket(target) {
            bridge.server.adopt(RemoteLink(socket: fd, description: "prueba \(target)"))
        }
        let seconds = Double(CLI.option(rest, "--seconds") ?? "0") ?? 0
        print("sirviendo «\(host.name)» en el puerto \(port)\(seconds > 0 ? " durante \(Int(seconds)) s" : "")")
        let end = seconds > 0 ? Date().addingTimeInterval(seconds) : Date.distantFuture
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        _ = bridge
        return 0
    }

    /// Un iPad falso: se conecta, pulsa de todo y comprueba que el estado responde.
    static func test(_ rest: [String]) throws -> Int32 {
        let port = UInt16(CLI.option(rest, "--port") ?? "") ?? RemoteProtocol.defaultPort
        // --raw-socket: el mismo camino que el cable USB (un descriptor ya conectado).
        let link: RemoteLink
        if rest.contains("--raw-socket"), let fd = rawSocket("127.0.0.1:\(port)") {
            link = RemoteLink(socket: fd, description: "socket crudo")
        } else {
            link = RemoteLink.connect(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        }
        var state: RemoteState?
        var meters: [RemoteMeters] = []
        var rtts: [Double] = []
        var ready = false
        var manifest: SyncManifest?
        var chunks: [FileChunk] = []
        link.onState = { s in if case .ready = s { ready = true } }
        link.onMessage = { msg in
            switch msg {
            case .state(let s): state = s
            case .meters(let m): meters.append(m)
            case .pong(let t): rtts.append((Date().timeIntervalSince1970 - t) * 1000)
            case .syncManifest(let m): manifest = m
            case .fileChunk(let c): chunks.append(c)
            default: break
            }
        }
        link.start()

        var checks: [CheckResult] = []
        func wait(_ seconds: Double, until cond: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if cond() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return cond()
        }
        func expect(_ name: String, within: Double = 2, _ detail: @autoclosure () -> String = "", _ cond: () -> Bool) {
            let t0 = Date()
            let ok = wait(within, until: cond)
            let ms = Date().timeIntervalSince(t0) * 1000
            checks.append(CheckResult(name, pass: ok, value: ms, limit: "< \(Int(within * 1000)) ms", ok ? "\(Int(ms)) ms" : "no llegó: \(detail())"))
        }
        func send(_ c: RemoteCommand) { link.send(.command(c)) }

        expect("conexión", within: 5) { ready }
        link.send(.hello(RemoteHello(role: "pad", name: "iPad falso")))
        expect("estado inicial", within: 5) { state != nil }
        expect("todo cargado", within: 120, "\(state?.slots.flatMap { $0 }.filter { $0.status == "loading" }.count ?? -1) cargando") {
            state.map { !$0.slots.flatMap { $0 }.contains { $0.status == "loading" } } ?? false
        }
        guard let first = state else { CLI.printChecks(checks); return 1 }
        let filled = (0..<8).flatMap { t in (0..<8).map { (t, $0) } }.filter { first.slots[$0.0][$0.1].status == "ready" }
        let scene = filled.map(\.1).min() ?? 0

        for _ in 0..<20 {
            link.send(.ping(Date().timeIntervalSince1970))
            _ = wait(0.05) { false }
        }
        _ = wait(1) { rtts.count >= 20 }
        let sorted = rtts.sorted()
        let median = sorted.isEmpty ? .nan : sorted[sorted.count / 2]
        checks.append(CheckResult("latencia ida y vuelta", pass: median < 15, value: median, limit: "< 15 ms",
                                  "mediana de \(rtts.count) pings, máx \(String(format: "%.1f", sorted.last ?? .nan)) ms"))

        send(.setVolume(track: 0, db: -12))
        expect("volumen") { state?.tracks[0].volumeDb == -12 }
        send(.setMute(track: 1, on: true))
        expect("mute") { state?.tracks[1].mute == true }
        send(.setMute(track: 1, on: false))
        expect("quitar mute") { state?.tracks[1].mute == false }
        send(.setSolo(track: 2, on: true))
        expect("solo") { state?.tracks[2].solo == true }
        send(.setSolo(track: 2, on: false))
        expect("quitar solo") { state?.tracks[2].solo == false }
        send(.setMaster(db: -2))
        expect("master") { state?.masterDb == -2 }
        send(.setQuantum(2))
        expect("cuantización") { state?.quantum == 2 }
        send(.setQuantum(4))
        let bpm = (first.bpm + 3).rounded()
        send(.setBpm(bpm))
        expect("tempo") { state?.bpm == bpm }
        send(.setKey(tonic: (first.keyTonic + 2) % 12, minor: !first.keyMinor))
        expect("tonalidad") { state?.keyTonic == (first.keyTonic + 2) % 12 && state?.keyMinor == !first.keyMinor }
        // De vuelta a como estaba, para no hacer trabajar de más al re-warp.
        send(.setKey(tonic: first.keyTonic, minor: first.keyMinor))
        send(.setBpm(first.bpm))
        expect("vuelta a tempo y tonalidad") { state?.bpm == first.bpm && state?.keyTonic == first.keyTonic }

        send(.launchScene(scene: scene))
        let inScene = filled.filter { $0.1 == scene }.map(\.0)
        expect("lanzar escena \(scene + 1)", within: 6, "\(state?.tracks.map { $0.playingSlot ?? -9 } ?? [])") {
            state?.playing == true && inScene.allSatisfy { state?.tracks[$0].playingSlot == scene }
        }
        meters.removeAll()
        _ = wait(1.0) { false }
        let sixteenths = Set(meters.map(\.sixteenth))
        checks.append(CheckResult("medidores mientras suena", pass: meters.count >= 10 && sixteenths.count >= 4,
                                  value: Double(meters.count), limit: "≥ 10/s", "\(meters.count) mensajes, \(sixteenths.count) posiciones distintas"))
        if let other = filled.first(where: { $0.1 != scene }) {
            send(.launch(track: other.0, scene: other.1))
            expect("lanzar casilla \(other.0 + 1),\(other.1 + 1) (en cola)", within: 1) {
                state?.tracks[other.0].queuedSlot == other.1 || state?.tracks[other.0].playingSlot == other.1
            }
            expect("y arranca en su compás", within: 6) { state?.tracks[other.0].playingSlot == other.1 }
            send(.stopTrack(track: other.0))
            expect("parar pista", within: 6) { state?.tracks[other.0].playingSlot == nil }
        }
        groupTest(filled, send: send, state: { state }) { name, within, cond in expect(name, within: within, "", cond) }
        // SCRATCH: elegir lo que suena en una pista, forma de onda fina, cabezal en los medidores,
        // un gesto con marcas de tiempo y salir.
        if let t = state?.tracks.firstIndex(where: { $0.playingSlot != nil }), let sc = state?.tracks[t].playingSlot {
            send(.scratch(.arm(track: t, scene: sc)))
            expect("scratch: clip elegido con su forma de onda", within: 2,
                   "\(state?.scratch.map { "pista \($0.track), \($0.waveBytes.count) picos, suena \($0.playing)" } ?? "sin clip")") {
                state?.scratch?.track == t && state?.scratch?.waveBytes.count == ScratchWave.points && state?.scratch?.playing == true
            }
            meters.removeAll()
            _ = wait(0.5) { false }
            let heads = meters.compactMap(\.scratchHead)
            checks.append(CheckResult("scratch: el cabezal llega en los medidores", pass: heads.count >= 5 && Set(heads).count >= 3,
                                      value: Double(heads.count), limit: "≥ 5 en 0,5 s", "\(Set(heads).count) posiciones distintas"))
            let t0 = Date().timeIntervalSince1970
            send(.scratch(.grab(t: t0, fader: 1, delay: 0.03)))
            for k in 1...30 {
                send(.scratch(.move(t: t0 + Double(k) / 120, d: -0.002 * Double(k), fader: 1)))
                _ = wait(1.0 / 120) { false }
            }
            send(.scratch(.release(t: t0 + 0.26)))
            send(.scratch(.disarm))
            expect("scratch: al salir ya no hay clip elegido", within: 2) { state != nil && state?.scratch == nil }
        }
        send(.param(target: "track/0/efecto/futuro", value: 0.5))
        send(.stopAll)
        expect("parar todo", within: 2) { state?.playing == false }

        // AUTO por el protocolo (lo mismo que hace el iPad).
        send(.param(target: "auto/on", value: 1))
        expect("AUTO: encender arranca", within: 3) { state?.auto?.on == true && state?.playing == true }
        send(.param(target: "auto/nudge", value: 1))
        expect("AUTO: más intensidad") { (state?.auto?.bias ?? 0) > 0 }
        send(.param(target: "auto/hold", value: 1))
        expect("AUTO: quieto") { state?.auto?.hold == true }
        send(.param(target: "auto/rate", value: 4))
        expect("AUTO: 4 estrellas") { state?.auto?.stars == 4 }
        send(.param(target: "auto/on", value: 0))
        expect("AUTO: apagar no para la música") { state?.auto?.on == false && state?.playing == true }
        send(.stopAll)
        expect("parar todo tras AUTO", within: 2) { state?.playing == false }
        // «¿Y ahora?»: llegan en el estado, se piden otras y un toque aplica una.
        expect("sugerencias en el estado", within: 3) { (state?.suggestions?.cards.count ?? 0) >= 2 }
        if let before = state?.suggestions?.cards.map(\.id) {
            send(RemoteSuggestions.more)
            expect("«¿y ahora?» trae otras", within: 3) { Set(state?.suggestions?.cards.map(\.id) ?? []) != Set(before) }
        }
        if let c = state?.suggestions?.cards.first {
            send(RemoteSuggestions.apply(c.id))
            expect("aplicar una sugerencia: \(c.title)", within: 6) {
                guard let t = state?.tracks[c.track] else { return false }
                return c.kind == "quita" ? t.playingSlot == nil : (t.playingSlot != nil || (t.queuedSlot ?? -1) >= 0)
            }
            send(.stopAll)
            expect("parar tras la sugerencia", within: 3) { state?.playing == false }
        }

        // PAISAJES: llegan en el estado; aplicar una sugerencia guarda lo de antes y lo que sale;
        // lanzar uno deja sonando justo sus clips; estrella a mano.
        expect("paisajes en el estado", within: 3) { state?.landscapes != nil }
        expect("sugerencias con su porqué (dos partes)", within: 3) {
            (state?.suggestions?.cards ?? []).contains { !$0.reason.isEmpty && !($0.detail ?? []).isEmpty }
        }
        let scapesBefore = state?.landscapes?.scapes.count ?? 0
        send(.launchScene(scene: scene))
        expect("paisajes: suena la escena", within: 6) { inScene.allSatisfy { state?.tracks[$0].playingSlot == scene } }
        _ = wait(2.2) { false } // más de un compás sonando
        if let c = state?.suggestions?.cards.first {
            send(RemoteSuggestions.apply(c.id))
            expect("paisajes: al aplicar «\(c.title)» se guardan lo de antes y lo que sale", within: 8,
                   "\(state?.landscapes?.scapes.count ?? -1) paisajes") {
                (state?.landscapes?.scapes.count ?? 0) >= scapesBefore + 2 && state?.landscapes?.sounding == true
            }
        }
        if let l = state?.landscapes, let first = l.scapes.first, l.scapes.count >= 2 {
            expect("paisajes: transición vivida con nota y porqué", within: 2) {
                state?.landscapes?.links.contains { $0.lived > 0 && (0...100).contains($0.score) && !$0.reason.isEmpty } ?? false
            }
            send(RemoteLandscapes.launch(first.id))
            expect("paisajes: lanzar el primero deja sonando justo sus clips", within: 6,
                   "\(state?.tracks.map { $0.playingSlot ?? -1 } ?? []) frente a \(first.scenes)") {
                guard let s = state else { return false }
                return s.landscapes?.current == first.id && (0..<8).allSatisfy { t in
                    s.tracks[t].playingSlot == (first.scenes[t] >= 0 ? first.scenes[t] : nil) }
            }
            send(RemoteLandscapes.star(first.id))
            expect("paisajes: estrella a mano") { state?.landscapes?.scape(first.id)?.isFavorite == true }
            let bytes = (try? JSONEncoder().encode(state?.landscapes)).map(\.count) ?? 0
            checks.append(CheckResult("paisajes: tamaño en el estado", pass: bytes < 4000, value: Double(bytes), limit: "< 4000 B",
                                      "\(bytes) B con \(state?.landscapes?.scapes.count ?? 0) paisajes y \(state?.landscapes?.links.count ?? 0) transiciones"))
        }
        send(.stopAll)
        expect("parar tras los paisajes", within: 3) { state?.playing == false }

        // Modo Autónomo: lista de lo que se puede copiar, y un sample entero, trozo a trozo.
        send(.syncRequest)
        expect("lista para el modo Autónomo", within: 3) { manifest != nil }
        if let file = manifest?.files.max(by: { $0.size < $1.size }) {
            var copy = Data()
            let t0 = Date()
            while copy.count < file.size {
                chunks.removeAll()
                send(.fetchFile(path: file.path, offset: copy.count))
                guard wait(3, until: { !chunks.isEmpty }), let c = chunks.first, c.offset == copy.count, !c.data.isEmpty else { break }
                copy.append(c.data)
            }
            let secs = Date().timeIntervalSince(t0)
            let same = copy == (try? Data(contentsOf: URL(fileURLWithPath: file.path)))
            checks.append(CheckResult("copiar el sample más grande", pass: same, value: Double(copy.count) / 1e6 / max(secs, 1e-3),
                                      limit: "idéntico", String(format: "%.1f MB en %.2f s; %d sesiones y %d ficheros en la lista",
                                                                 Double(copy.count) / 1e6, secs, manifest?.sessions.count ?? 0,
                                                                 manifest?.files.count ?? 0)))
        }
        chunks.removeAll()
        send(.fetchFile(path: "/etc/passwd", offset: 0))
        _ = wait(0.5) { !chunks.isEmpty }
        checks.append(CheckResult("no da ficheros fuera de la lista", pass: chunks.isEmpty, "/etc/passwd"))

        link.cancel()
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
