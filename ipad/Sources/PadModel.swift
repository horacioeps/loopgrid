import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import Network
import SwiftUI

/// Modos del iPad.
/// - Mando: el iPad maneja el LoopGrid del Mac, que es el que suena.
/// - Autónomo: el iPad copia sesiones y samples del Mac y suena por su cuenta, también con
///   el Mac apagado (`LocalEngine`, el núcleo de LoopGrid corriendo en el iPad).
enum PadMode: String, CaseIterable, Identifiable {
    case control, standalone
    var id: String { rawValue }
    var title: String { self == .control ? "Mando" : "Autónomo" }
    var detail: String {
        self == .control ? "El \(Device.name) maneja LoopGrid del Mac; suena el Mac."
                         : "Copia sesiones y samples del Mac y suena en el \(Device.name), con el Mac apagado."
    }
}

/// Lo que hay detrás de los pads: el Mac por la red (modo Mando) o el propio motor de
/// LoopGrid en el iPad (modo Autónomo). La interfaz solo habla con esto.
protocol PadEngine: AnyObject {
    var onState: ((RemoteState) -> Void)? { get set }
    var onMeters: ((RemoteMeters) -> Void)? { get set }
    var onStatus: ((PadModel.Status) -> Void)? { get set }
    var onLatency: ((Double) -> Void)? { get set }
    func send(_ command: RemoteCommand)
    func stop()
}

/// Modo mando: LoopGrid del Mac por TCP, encontrado por Bonjour.
final class RemoteEngine: PadEngine {
    var onState: ((RemoteState) -> Void)?
    var onMeters: ((RemoteMeters) -> Void)?
    var onStatus: ((PadModel.Status) -> Void)?
    var onLatency: ((Double) -> Void)?
    var onTransport: ((String) -> Void)?
    /// El enlace ya abierto, y sus mensajes de Launch Control (`MacLink.swift`).
    var onReady: ((RemoteLink) -> Void)?
    var onPeerMessage: ((RemoteMessage, RemoteLink) -> Void)?
    let link: RemoteLink
    private var pingTimer: Timer?

    let transport: String

    convenience init(endpoint: NWEndpoint, name: String) {
        self.init(link: RemoteLink.connect(to: endpoint), name: name)
    }

    /// Con un enlace ya abierto: el que llega por el cable USB lo abre el Mac.
    init(link: RemoteLink, name: String) {
        self.link = link
        transport = link.transport
        link.onState = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                onTransport?(link.transport)
                onStatus?(.connected(name))
                link.send(.hello(RemoteHello(role: "pad", name: UIDevice.current.name)))
                onReady?(link)
            case .failed(let e): onStatus?(.failed("\(e)"))
            case .waiting(let e): onStatus?(.connecting("\(name) — \(e.localizedDescription)"))
            case .cancelled: onStatus?(.disconnected)
            default: break
            }
        }
        link.onMessage = { [weak self] msg in
            switch msg {
            case .state(let s): self?.onState?(s)
            case .meters(let m): self?.onMeters?(m)
            case .pong(let t): self?.onLatency?((Date().timeIntervalSince1970 - t) * 1000)
            case .ping(let t): self?.link.send(.pong(t)) // el Mac también mide
            case .launchControl, .mirror: if let self { onPeerMessage?(msg, self.link) }
            default: break
            }
        }
        onStatus?(.connecting(name))
        link.start()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.link.send(.ping(Date().timeIntervalSince1970))
        }
    }

    func send(_ command: RemoteCommand) { link.send(.command(command)) }

    var onStopped: (() -> Void)?

    func stop() {
        onStopped?()
        pingTimer?.invalidate()
        link.cancel()
    }
}

/// Medidores aparte: cambian 15 veces por segundo y no deben redibujar la parrilla.
final class MetersModel: ObservableObject {
    @Published var meters = RemoteMeters(sixteenth: 0, peaksDb: Array(repeating: -60, count: 8), masterDb: -60, load: 0)
}

final class PadModel: ObservableObject {
    enum Status: Equatable {
        case searching, connecting(String), connected(String), failed(String), disconnected
    }

    @Published var state: RemoteState?
    @Published var status: Status = .searching
    /// Dos platos (Autónomo, `DeckViews.swift`): el estado del plato que no está a la vista (nil
    /// si el B está vacío), lo de los dos, y la página de la parrilla (0 = A, 1 = B).
    @Published var otherState: RemoteState?
    @Published var decks = DecksInfo()
    @Published var page = 0
    @Published var showDeckMix = false
    @Published var showPlatos = false
    @Published var platosMessage: String?
    /// Capturas: la parrilla a medio deslizar hacia el B.
    @Published var deckPeek = false
    @Published var found: [RemoteBrowser.Found] = []
    @Published var latencyMs: Double?
    @Published var mode: PadMode = PadMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .control {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
            disconnect()
            startScapeHost()
            // El enlace de Autónomo se suelta; con cable, el Mac vuelve a abrirlo en 2 s, ya como mando.
            dropMac()
            controller.changed()
            if mode == .standalone { linkByWifi() }
            if mode == .control, let mac = found.first(where: { $0.name == lastMac }) ?? (found.count == 1 ? found.first : nil) {
                connect(mac.endpoint, name: mac.name)
            }
        }
    }
    /// STUTTER encendido: los pads se mantienen pulsados y repiten el trozo en curso.
    @Published var stutterMode = false
    /// SELEC: tocar casillas las marca (una por pista) y el panel de abajo actúa sobre todas (`SelectionViews.swift`).
    @Published var selectMode = false
    @Published var selection = GroupSelection()
    /// Huecos de efecto elegidos para el Pad 2D (como mucho dos: X e Y).
    @Published var xySelection: [FXRef] = []
    @Published var showXY = false
    /// SCRATCH: la superficie abierta, o esperando a que se toque un clip (`ScratchScreen.swift`).
    @Published var showScratch = false
    @Published var scratchPick = false
    let scratchPad = ScratchPad()
    /// iPad: la página PADS (finger drumming) en lugar de la parrilla y el mezclador.
    @Published var drumsPage = ProcessInfo.processInfo.arguments.contains("-pads") {
        didSet {
            if !drumsPage { player.releaseAll() }
            if drumsPage && scapesPage { scapesPage = false }
        }
    }
    /// iPad: la página PAISAJES (lo que ha sonado, en miniaturas) en lugar de la parrilla y el mezclador.
    @Published var scapesPage = ProcessInfo.processInfo.arguments.contains("-scapes") {
        didSet { if scapesPage && drumsPage { drumsPage = false } }
    }
    /// La parrilla a la vista (ni PADS ni PAISAJES).
    var gridPage: Bool { !drumsPage && !scapesPage }
    /// Página PADS: estado de la pantalla y luces de los pads.
    let player = DrumPlayer()
    let padsLive = PadsLive()

    /// Los medidores llevan también la posición y los pads que han sonado.
    func receive(_ m: RemoteMeters) {
        metersModel.meters = m
        if mode == .standalone { scapeHost.meters(m) }
        if padsLive.sixteenth != m.sixteenth { padsLive.sixteenth = m.sixteenth }
        padsLive.flash(mask: m.drumHits ?? 0)
        feedScratch(m)
    }

    func receive(_ s: RemoteState) {
        state = s
        if mode == .standalone { scapeHost.update(s) }
        if padsLive.playing != s.playing { padsLive.playing = s.playing }
    }

    struct FXRef: Equatable {
        var track: Int
        var slot: Int
    }

    /// Elegir o soltar un hueco para el Pad 2D. Con dos, el pad sale solo.
    func toggleXY(_ ref: FXRef) {
        if let i = xySelection.firstIndex(of: ref) {
            xySelection.remove(at: i)
            return
        }
        if xySelection.count == 2 { xySelection.removeFirst() }
        xySelection.append(ref)
        if xySelection.count == 2 {
            // Primero se cierra el panel de efectos (popover en el iPad, pantalla completa en el
            // iPhone, que tarda más en irse); luego sale el pad.
            DispatchQueue.main.asyncAfter(deadline: .now() + (Device.isPhone ? 0.6 : 0.35)) { [weak self] in
                if self?.xySelection.count == 2 { self?.showXY = true }
            }
        }
    }

    func closeXY() {
        showXY = false
        xySelection = []
    }

    /// Modo Autónomo: sesiones copiadas, copia en marcha y cable enchufado (para copiar).
    @Published var localSessions: [String] = LocalStore.sessionNames
    @Published var syncProgress: SyncClient.Progress?
    /// Sesiones y samples en iCloud Drive (si no, en Documentos del iPad).
    @Published var storeInCloud = false
    @Published var syncMessage: String?
    @Published var usbAvailable = false
    private var syncClient: SyncClient?
    /// En Autónomo: el enlace con el Mac (cable o wifi), a quién maneja el Launch Control y JUNTOS
    /// (`MacLink.swift`).
    var macLink: RemoteLink?
    var macLinkUSB = false
    let controller = LaunchControlHub(side: .pad, name: UIDevice.current.name)
    let mirror = SessionMirror(side: .pad)
    @Published var showLink = ProcessInfo.processInfo.arguments.contains("-showlink")
    /// El Mac al que conectarse: el de las pruebas, el de la última vez o el único.
    var macEndpoint: (NWEndpoint, String)? {
        if let host = fixedHost, fixedPort > 0 {
            return (.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(fixedPort))), host)
        }
        return (found.first { $0.name == lastMac } ?? (found.count == 1 ? found.first : nil)).map { ($0.endpoint, $0.name) }
    }
    /// "wifi" o "usb"
    @Published var transport = "wifi"
    private var usbListener: NWListener?
    let metersModel = MetersModel()
    /// SEGUIR (solo en Autónomo): `FollowViews.swift`.
    let follow = FollowModel()

    private let browser = RemoteBrowser()
    private var engine: PadEngine?
    @AppStorage("lastMac") private var lastMac = ""
    /// Direcciones fijas para pruebas: `-host 127.0.0.1 -port 47901`.
    private let fixedHost = UserDefaults.standard.string(forKey: "host")
    private let fixedPort = UserDefaults.standard.integer(forKey: "port")

    func start() {
        player.send = { [weak self] c in self?.send(c) }
        setUpLink()
        startUSBListener()
        startScapeHost()
        // La caché de clips: fuera lo de builds anteriores y tope de 1 GB.
        DispatchQueue.global(qos: .background).async { ClipCache.prune() }
        LocalStore.setUp { [weak self] in
            self?.localSessions = LocalStore.sessionNames
            self?.storeInCloud = LocalStore.inCloud
        }
        // HUB del VPS (`HubClient.swift`): en Autónomo y con token, una pasada al arrancar.
        HubSync.shared.onSessionsChanged = { [weak self] in self?.localSessions = LocalStore.sessionNames }
        // `-hub-free-space`: al arrancar, borrar los samples bajados del hub (siguen en el hub).
        if ProcessInfo.processInfo.arguments.contains("-hub-free-space") {
            LocalStore.whenReady {
                let r = HubSync.freeSpace(keeping: [])
                HubSync.shared.message = "Espacio liberado: \(r.files) samples del hub (\(r.bytes / 1_000_000) MB). Bajan otra vez al abrir su sesión."
            }
        }
        HubSync.shared.keepPaths = { [weak self] in
            Set(self?.localSession?.snapshot().slots.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path } ?? [])
        }
        if mode == .standalone, !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-autotest") }) {
            HubSync.shared.start()
        }
        // Capturas de prueba: `-stutter` enciende STUTTER; `-showxy` abre el Pad 2D con la pista 1.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-stutter") { stutterMode = true }
        if args.contains("-showxy") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.toggleXY(FXRef(track: 0, slot: 0))
                self?.toggleXY(FXRef(track: 0, slot: 1))
            }
        }
        if let host = fixedHost, fixedPort > 0, mode == .control {
            connect(.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(fixedPort))),
                    name: "\(host):\(fixedPort)")
            return
        }
        // Pruebas: sin buscar por la red, para no acabar mandando órdenes al LoopGrid de verdad.
        if ProcessInfo.processInfo.arguments.contains("-nobrowse") { return }
        browser.onChange = { [weak self] found in
            guard let self else { return }
            self.found = found
            linkByWifi()
            // Solo hay un Mac, o está el de la última vez: conexión directa (en modo Mando).
            if mode == .control, case .searching = status, let pick = found.first(where: { $0.name == self.lastMac }) ?? (found.count == 1 ? found.first : nil) {
                connect(pick.endpoint, name: pick.name)
            }
        }
        browser.start()
    }

    func connect(_ endpoint: NWEndpoint, name: String) {
        guard transport != "usb" else { return } // con cable no se cambia a la wifi
        engine?.stop()
        lastMac = name
        use(RemoteEngine(endpoint: endpoint, name: name), name: name)
    }

    /// Mando de PAISAJES del iPad 2 (`ScapeRemote.swift`, app «Paisajes mini»): solo en Autónomo,
    /// que es cuando suena aquí. En Mando, el iPad 2 se conecta directamente al Mac.
    private let scapeHost = ScapeHost()
    private var scapeHostOn = false

    private func startScapeHost() {
        // En las pruebas no: el iPad 2 lo vería en la red y se conectaría a un simulador.
        let args = ProcessInfo.processInfo.arguments
        let want = mode == .standalone && !args.contains("-nobrowse") && !args.contains(where: { $0.hasPrefix("-autotest") })
        guard want != scapeHostOn else { return }
        scapeHostOn = want
        guard want else { scapeHost.stop(); return }
        scapeHost.current = { [weak self] in self?.state }
        scapeHost.onCommand = { [weak self] c in self?.send(c) }
        do {
            try scapeHost.start(name: "LoopGrid · \(UIDevice.current.name)")
        } catch {
            scapeHostOn = false
            print("mando de paisajes: no se pudo abrir el puerto: \(error)")
        }
    }

    /// El cable USB: el Mac abre el canal hasta aquí. Manda sobre la wifi mientras dure.
    private func startUSBListener() {
        let params = RemoteLink.parameters
        guard let listener = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: RemoteProtocol.usbPort)!) else { return }
        listener.newConnectionHandler = { [weak self] conn in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // En Autónomo, el cable no toma el mando: lleva el Launch Control, JUNTOS y la copia.
                if self.mode == .standalone {
                    // JUNTOS ya en marcha por la wifi: no se corta a mitad; el cable, para luego.
                    if self.macLink != nil, self.mirror.phase != .off { conn.cancel(); return }
                    self.adoptMac(RemoteLink(connection: conn), usb: true, name: "el Mac")
                    return
                }
                self.engine?.stop()
                let link = RemoteLink(connection: conn)
                self.use(RemoteEngine(link: link, name: "Mac por cable"), name: "Mac por cable", transport: "usb")
            }
        }
        listener.start(queue: .main)
        usbListener = listener
    }

    // MARK: - Modo Autónomo

    /// Abre una sesión copiada y la toca el iPad.
    /// `file`: en vez de la guardada, esta (JUNTOS, el tema del Mac); `then`, cuando ya está puesta.
    func playLocal(_ name: String, silent: Bool = false, file: SessionController.File? = nil, then: ((Bool) -> Void)? = nil) {
        if file == nil { mirror.stop("el \(Device.name) ha abierto otro tema") }
        engine?.stop()
        let e = LocalEngine(sessionName: name, silent: silent, file: file, then: then)
        follow.detach()
        follow.engine = e
        page = 0
        otherState = nil
        decks = DecksInfo()
        e.onState = { [weak self] s in self?.receive(s) }
        e.onOtherState = { [weak self] s in self?.otherState = s }
        e.onDecks = { [weak self] d in if self?.decks != d { self?.decks = d } }
        e.onMeters = { [weak self] m in self?.receive(m) }
        e.onStatus = { [weak self, weak e] st in
            guard let self, let e, engine === e else { return }
            status = st
            controller.changed()
            UIApplication.shared.isIdleTimerDisabled = { if case .connected = st { return true }; return false }()
        }
        engine = e
        transport = "ipad"
        latencyMs = nil
        status = .connecting(Device.name)
    }

    /// Copia del Mac: por la wifi (`endpoint`) o por el cable si no se da ninguno.
    func sync(from endpoint: NWEndpoint?, name: String) {
        guard syncClient == nil else { return }
        let link: RemoteLink
        // Por el cable, el enlace es el de siempre (`macLink`): ya está abierto y sigue después.
        var shared = false
        if let endpoint {
            link = RemoteLink.connect(to: endpoint)
        } else if let l = macLink, macLinkUSB {
            link = l
            shared = true
        } else { return }
        let before = link.onMessage
        syncMessage = "Conectando con \(name)…"
        syncProgress = nil
        let client = SyncClient(link: link)
        syncClient = client
        client.onProgress = { [weak self] p in
            self?.syncProgress = p
            self?.syncMessage = nil
        }
        client.onFinish = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let n):
                let p = syncProgress
                syncMessage = "Copiadas \(n) sesiones de \(name)" + (p.map { $0.filesTotal > 0 ? ", \($0.filesTotal) samples nuevos (\($0.total / 1_000_000) MB)" : ", samples al día" } ?? "")
            case .failure(let e):
                syncMessage = "No se pudo copiar: \(e.localizedDescription)"
            }
            syncProgress = nil
            syncClient = nil
            if shared { link.onMessage = before } else { link.cancel() }
            localSessions = LocalStore.sessionNames
        }
        if shared {
            LocalStore.whenReady { client.start() }
            return
        }
        var started = false
        link.onState = { [weak self] st in
            switch st {
            case .ready where !started:
                started = true
                LocalStore.whenReady { client.start() }
            case .failed(let e):
                self?.syncClient = nil
                self?.syncMessage = "No se pudo conectar: \(e)"
            default: break
            }
        }
        link.start()
    }

    private func use(_ e: RemoteEngine, name: String, transport: String = "wifi") {
        follow.detach()
        e.onState = { [weak self] s in self?.receive(s) }
        e.onMeters = { [weak self] m in self?.receive(m) }
        e.onLatency = { [weak self] ms in self?.latencyMs = ms }
        // En Mando también: un Launch Control enchufado al iPad maneja el Mac.
        e.onReady = { [weak self] link in
            self?.controller.peerUp(ObjectIdentifier(link), transport: { [weak link] in transport == "usb" ? "usb" : link?.transport ?? "wifi" },
                                    send: { [weak link] in link?.send($0) })
        }
        let linkID = ObjectIdentifier(e.link)
        e.onStopped = { [weak self] in self?.controller.peerDown(linkID) }
        e.onPeerMessage = { [weak self] msg, link in
            if case .launchControl(let m) = msg { self?.controller.receive(m, from: ObjectIdentifier(link)) }
            if case .mirror(.start) = msg { link.send(.mirror(.refused("el \(Device.name) está en Mando: ya manejan el mismo tema, el del Mac"))) }
            if case .mirror(.ask) = msg { link.send(.mirror(.refused("el \(Device.name) está en Mando: ponlo en Autónomo"))) }
        }
        // El canal de usbmuxd llega por la interfaz local: su etiqueta es "usb", no la de la ruta.
        e.onTransport = { [weak self] t in if transport != "usb" { self?.transport = t } }
        e.onStatus = { [weak self, weak e] st in
            guard let self, let e, engine === e else { return }
            status = st
            if case .failed = st { controller.peerDown(ObjectIdentifier(e.link)) }
            if case .disconnected = st { controller.peerDown(ObjectIdentifier(e.link)) }
            if case .failed = st { state = nil }
            if case .disconnected = st { state = nil }
            // Se acabó el cable: de vuelta a la wifi, al Mac de la última vez.
            if transport == "usb", st == .disconnected || { if case .failed = st { return true }; return false }() {
                self.transport = "wifi"
                status = .searching
                if let mac = found.first(where: { $0.name == self.lastMac }) ?? found.first {
                    connect(mac.endpoint, name: mac.name)
                }
            }
            UIApplication.shared.isIdleTimerDisabled = { if case .connected = st { return true }; return false }()
        }
        status = .connecting(name)
        engine = e
        self.transport = transport
    }

    func disconnect() {
        mirror.stop("el \(Device.name) ha cerrado el tema")
        follow.detach()
        engine?.stop()
        engine = nil
        controller.changed()
        state = nil
        otherState = nil
        page = 0
        status = .searching
    }

    func send(_ command: RemoteCommand) {
        if mirror.phase != .off, localEngine?.visible == 0 {
            if case .openSession = command { mirror.stop("el \(Device.name) ha abierto otro tema") }
            mirror.forward(command)
        }
        engine?.send(command)
    }

    /// Modo Autónomo: la sesión que suena en el iPad.
    var localSession: SessionController? { (engine as? LocalEngine)?.session }
    var localEngine: LocalEngine? { engine as? LocalEngine }
    /// Modo Autónomo: la preescucha de la librería.
    var localPreview: ClipPreview? { (engine as? LocalEngine)?.preview }

    var connected: Bool {
        if case .connected = status { return state != nil }
        return false
    }
}
