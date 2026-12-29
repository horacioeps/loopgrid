import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import Network
import SwiftUI

/// iPad modes.
/// - Remote: the iPad drives the Mac's LoopGrid, which is the one that plays.
/// - Standalone: the iPad copies sessions and samples from the Mac and plays on its own, also with
///   the Mac off (`LocalEngine`, the LoopGrid core running on the iPad).
enum PadMode: String, CaseIterable, Identifiable {
    case control, standalone
    var id: String { rawValue }
    var title: String { self == .control ? "Remote" : "Standalone" }
    var detail: String {
        self == .control ? "The \(Device.name) controls LoopGrid on the Mac; the sound comes from the Mac."
                         : "Copies sessions and samples from the Mac and plays on the \(Device.name), with the Mac turned off."
    }
}

/// What is behind the pads: the Mac over the network (Remote mode) or LoopGrid's own
/// engine on the iPad (Standalone mode). The interface only talks to this.
protocol PadEngine: AnyObject {
    var onState: ((RemoteState) -> Void)? { get set }
    var onMeters: ((RemoteMeters) -> Void)? { get set }
    var onStatus: ((PadModel.Status) -> Void)? { get set }
    var onLatency: ((Double) -> Void)? { get set }
    func send(_ command: RemoteCommand)
    func stop()
}

/// Remote mode: the Mac's LoopGrid over TCP, found via Bonjour.
final class RemoteEngine: PadEngine {
    var onState: ((RemoteState) -> Void)?
    var onMeters: ((RemoteMeters) -> Void)?
    var onStatus: ((PadModel.Status) -> Void)?
    var onLatency: ((Double) -> Void)?
    var onTransport: ((String) -> Void)?
    /// The already open link, and its Launch Control messages (`MacLink.swift`).
    var onReady: ((RemoteLink) -> Void)?
    var onPeerMessage: ((RemoteMessage, RemoteLink) -> Void)?
    let link: RemoteLink
    private var pingTimer: Timer?

    let transport: String

    convenience init(endpoint: NWEndpoint, name: String) {
        self.init(link: RemoteLink.connect(to: endpoint), name: name)
    }

    /// With a link already open: the one over the USB cable is opened by the Mac.
    init(link: RemoteLink, name: String) {
        self.link = link
        transport = link.transport
        link.onState = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                onTransport?(link.transport)
                onStatus?(.connected(name))
                link.send(.hello(Device.hello()))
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
            case .ping(let t): self?.link.send(.pong(t)) // the Mac also measures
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

/// Meters kept apart: they change 15 times a second and must not redraw the grid.
final class MetersModel: ObservableObject {
    @Published var meters = RemoteMeters(sixteenth: 0, peaksDb: Array(repeating: -60, count: 8), masterDb: -60, load: 0)
}

final class PadModel: ObservableObject {
    enum Status: Equatable {
        case searching, connecting(String), connected(String), failed(String), disconnected
    }

    @Published var state: RemoteState?
    @Published var status: Status = .searching
    /// Two decks (Standalone, `DeckViews.swift`): the state of the deck that isn't visible (nil
    /// if B is empty), what belongs to both, and the grid page (0 = A, 1 = B).
    @Published var otherState: RemoteState?
    @Published var decks = DecksInfo()
    @Published var showPhones = false
    @Published var page = 0
    @Published var showDeckMix = false
    @Published var showPlatos = false
    @Published var platosMessage: String?
    /// Screenshots: the grid slid halfway towards B.
    @Published var deckPeek = false
    @Published var found: [RemoteBrowser.Found] = []
    @Published var latencyMs: Double?
    @Published var mode: PadMode = PadMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .control {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
            disconnect()
            startScapeHost()
            // The Standalone link is released; with a cable, the Mac reopens it within 2 s, now as remote.
            dropMac()
            controller.changed()
            if mode == .standalone { linkByWifi() }
            if mode == .control, let mac = found.first(where: { $0.name == lastMac }) ?? (found.count == 1 ? found.first : nil) {
                connect(mac.endpoint, name: mac.name)
            }
        }
    }
    /// STUTTER on: pads are held down and repeat the current slice.
    @Published var stutterMode = false
    /// SELECT: tapping cells marks them (one per track) and the panel below acts on all (`SelectionViews.swift`).
    @Published var selectMode = false
    @Published var selection = GroupSelection()
    /// The 2D surface: open, and of which track.
    @Published var showXY = false
    @Published var xyTrack = 0
    @Published private var oldMacPads: (title: String?, pads: [Int: FXPad]) = (nil, [:])
    /// SCRATCH: the surface open, or waiting for a clip to be tapped (`ScratchScreen.swift`).
    @Published var showScratch = false
    @Published var scratchPick = false
    let scratchPad = ScratchPad()
    /// iPad: the PADS page (finger drumming) instead of the grid and the mixer.
    @Published var drumsPage = ProcessInfo.processInfo.arguments.contains("-pads") {
        didSet {
            if !drumsPage { player.releaseAll() }
            if drumsPage && scapesPage { scapesPage = false }
        }
    }
    /// iPad: the LANDSCAPES page (what has played, as thumbnails) instead of the grid and the mixer.
    @Published var scapesPage = ProcessInfo.processInfo.arguments.contains("-scapes") {
        didSet { if scapesPage && drumsPage { drumsPage = false } }
    }
    /// The grid is showing (neither PADS nor LANDSCAPES).
    var gridPage: Bool { !drumsPage && !scapesPage }
    /// PADS page: screen state and pad lights.
    let player = DrumPlayer()
    let padsLive = PadsLive()

    /// The meters also carry the position and the pads that have played.
    func receive(_ m: RemoteMeters) {
        beatClock.sync(m.beat)
        metersModel.meters = m
        if mode == .standalone { scapeHost.meters(m) }
        if padsLive.sixteenth != m.sixteenth { padsLive.sixteenth = m.sixteenth }
        padsLive.flash(mask: m.drumHits ?? 0)
        feedScratch(m)
    }

    func receive(_ s: RemoteState) {
        state = s
        beatClock.bpm = s.bpm
        beatClock.playing = s.playing
        if mode == .standalone { scapeHost.update(s) }
        if padsLive.playing != s.playing { padsLive.playing = s.playing }
    }

    // MARK: - 2D surface

    /// What the surface of a track moves; nil if it does not have two effects to move.
    func fxPad(_ t: Int) -> FXPad? {
        FXPad.resolve(track: t, chosen: chosenPad(t), kinds: state?.effects?.map { $0.map(\.kind) } ?? [])
    }

    private func chosenPad(_ t: Int) -> FXPad? {
        guard let pads = state?.fxPads else { return oldMacPads.title == state?.title ? oldMacPads.pads[t] : nil }
        return pads.indices.contains(t) ? pads[t] : nil
    }

    /// Goes with the session. A Mac before v60 does not know about pairs: they stay here while it is open.
    func setFXPad(_ t: Int, _ pad: FXPad) {
        if state?.fxPads == nil {
            if oldMacPads.title != state?.title { oldMacPads = (state?.title, [:]) }
            oldMacPads.pads[t] = pad
        } else {
            send(.param(target: "fx/\(t)/xy", value: pad.code))
        }
    }

    /// FX: straight to the surface if there are two effects to move. If not, false: the panel, to choose them.
    func openXY(_ t: Int) -> Bool {
        guard fxPad(t) != nil else { return false }
        xyTrack = t
        showXY = true
        return true
    }

    /// Standalone mode: copied sessions, copy in progress and cable plugged in (for copying).
    @Published var localSessions: [String] = LocalStore.sessionNames
    @Published var syncProgress: SyncClient.Progress?
    /// Sessions and samples in iCloud Drive (otherwise, in the iPad's Documents).
    @Published var storeInCloud = false
    @Published var syncMessage: String?
    @Published var usbAvailable = false
    private var syncClient: SyncClient?
    /// In Standalone: the link to the Mac (cable or wifi), who the Launch Control drives and TOGETHER
    /// (`MacLink.swift`).
    var macLink: RemoteLink?
    var macLinkUSB = false
    let controller = LaunchControlHub(side: .pad, name: UIDevice.current.name)
    let mirror = SessionMirror(side: .pad)
    @Published var showLink = ProcessInfo.processInfo.arguments.contains("-showlink")
    /// The Mac to connect to: the test one, last time's or the only one.
    var macEndpoint: (NWEndpoint, String)? {
        if let host = fixedHost, fixedPort > 0 {
            return (.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(fixedPort))), host)
        }
        return (found.first { $0.name == lastMac } ?? (found.count == 1 ? found.first : nil)).map { ($0.endpoint, $0.name) }
    }
    /// "wifi" or "usb"
    @Published var transport = "wifi"
    private var usbListener: NWListener?
    let metersModel = MetersModel()
    /// The beat of the music between one meter and the next (`GridTools.swift`).
    let beatClock = BeatFollow()
    /// FOLLOW (Standalone only): `FollowViews.swift`.
    let follow = FollowModel()

    private let browser = RemoteBrowser()
    private var engine: PadEngine?
    @AppStorage("lastMac") private var lastMac = ""
    /// Fixed addresses for tests: `-host 127.0.0.1 -port 47901`.
    private let fixedHost = UserDefaults.standard.string(forKey: "host")
    private let fixedPort = UserDefaults.standard.integer(forKey: "port")

    func start() {
        player.send = { [weak self] c in self?.send(c) }
        setUpLink()
        startUSBListener()
        startScapeHost()
        // The clip cache: drop what is from earlier builds, with a 1 GB cap.
        DispatchQueue.global(qos: .background).async { ClipCache.prune() }
        LocalStore.setUp { [weak self] in
            self?.localSessions = LocalStore.sessionNames
            self?.storeInCloud = LocalStore.inCloud
        }
        // VPS HUB (`HubClient.swift`): in Standalone and with a token, one pass at startup.
        HubSync.shared.onSessionsChanged = { [weak self] in self?.localSessions = LocalStore.sessionNames }
        // `-hub-free-space`: at startup, delete samples downloaded from the hub (they stay on the hub).
        if ProcessInfo.processInfo.arguments.contains("-hub-free-space") {
            LocalStore.whenReady {
                let r = HubSync.freeSpace(keeping: [])
                HubSync.shared.message = "Space freed: \(r.files) hub samples (\(r.bytes / 1_000_000) MB). They download again when you open their session."
            }
        }
        HubSync.shared.keepPaths = { [weak self] in
            Set(self?.localSession?.snapshot().allPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path } ?? [])
        }
        if mode == .standalone, !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-autotest") }) {
            HubSync.shared.start()
        }
        // Test screenshots: `-stutter` turns STUTTER on; `-showxy` opens the 2D Pad with track 1.
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-stutter") { stutterMode = true }
        // `-params "filter/bars=1;section/intro=1"`: those commands, after 3 s.
        if let list = UserDefaults.standard.string(forKey: "params") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                for p in list.split(separator: ";") {
                    let kv = p.split(separator: "=")
                    if kv.count == 2, let v = Double(kv[1]) { self?.send(.param(target: String(kv[0]), value: v)) }
                }
            }
        }
        // `-showphones`: the Headphones sheet. `-select`: SELECT on, with the first drum clip marked.
        if args.contains("-showphones") { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.showPhones = true } }
        if args.contains("-select") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.selectMode = true
                _ = self?.selection.toggle(track: 0, scene: 0)
            }
        }
        if args.contains("-showxy") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                _ = self?.openXY(0)
            }
        }
        if let host = fixedHost, fixedPort > 0, mode == .control {
            connect(.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(fixedPort))),
                    name: "\(host):\(fixedPort)")
            return
        }
        // Tests: no network search, so as not to end up sending commands to the real LoopGrid.
        if ProcessInfo.processInfo.arguments.contains("-nobrowse") { return }
        browser.onChange = { [weak self] found in
            guard let self else { return }
            self.found = found
            linkByWifi()
            // There is only one Mac, or last time's is there: direct connection (in Remote mode).
            if mode == .control, case .searching = status, let pick = found.first(where: { $0.name == self.lastMac }) ?? (found.count == 1 ? found.first : nil) {
                connect(pick.endpoint, name: pick.name)
            }
        }
        browser.start()
    }

    func connect(_ endpoint: NWEndpoint, name: String) {
        guard transport != "usb" else { return } // with a cable there is no switching to wifi
        engine?.stop()
        lastMac = name
        use(RemoteEngine(endpoint: endpoint, name: name), name: name)
    }

    /// The iPad 2's LANDSCAPES remote (`ScapeRemote.swift`, app "Paisajes mini"): Standalone only,
    /// which is when the sound plays here. In Remote, the iPad 2 connects directly to the Mac.
    private let scapeHost = ScapeHost()
    private var scapeHostOn = false

    private func startScapeHost() {
        // Not in tests: the iPad 2 would see it on the network and connect to a simulator.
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
            print("landscape remote: could not open the port: \(error)")
        }
    }

    /// The USB cable: the Mac opens the channel to here. It overrides wifi while it lasts.
    private func startUSBListener() {
        let params = RemoteLink.parameters
        guard let listener = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: RemoteProtocol.usbPort)!) else { return }
        listener.newConnectionHandler = { [weak self] conn in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // In Standalone, the cable doesn't take control: it carries Launch Control, TOGETHER and copying.
                if self.mode == .standalone {
                    // TOGETHER already running over wifi: not cut midway; the cable, afterwards.
                    if self.macLink != nil, self.mirror.phase != .off { conn.cancel(); return }
                    self.adoptMac(RemoteLink(connection: conn), usb: true, name: "the Mac")
                    return
                }
                self.engine?.stop()
                let link = RemoteLink(connection: conn)
                self.use(RemoteEngine(link: link, name: "Mac by cable"), name: "Mac by cable", transport: "usb")
            }
        }
        listener.start(queue: .main)
        usbListener = listener
    }

    // MARK: - Standalone mode

    /// Opens a copied session and the iPad plays it.
    /// `file`: instead of the saved one, this one (TOGETHER, the Mac's song); `then`, once it's loaded.
    func playLocal(_ name: String, silent: Bool = false, file: SessionController.File? = nil, then: ((Bool) -> Void)? = nil) {
        if file == nil { mirror.stop("the \(Device.name) has opened another song") }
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

    /// Copy from the Mac: over wifi (`endpoint`) or over the cable if none is given.
    func sync(from endpoint: NWEndpoint?, name: String) {
        guard syncClient == nil else { return }
        let link: RemoteLink
        // Over the cable, the link is the usual one (`macLink`): it's already open and carries on after.
        var shared = false
        if let endpoint {
            link = RemoteLink.connect(to: endpoint)
        } else if let l = macLink, macLinkUSB {
            link = l
            shared = true
        } else { return }
        let before = link.onMessage
        syncMessage = "Connecting to \(name)…"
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
                syncMessage = "Copied \(n) sessions from \(name)" + (p.map { $0.filesTotal > 0 ? ", \($0.filesTotal) new samples (\($0.total / 1_000_000) MB)" : ", samples up to date" } ?? "")
            case .failure(let e):
                syncMessage = "Could not copy: \(e.localizedDescription)"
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
                self?.syncMessage = "Could not connect: \(e)"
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
        // In Remote too: a Launch Control plugged into the iPad drives the Mac.
        e.onReady = { [weak self] link in
            self?.controller.peerUp(ObjectIdentifier(link), transport: { [weak link] in transport == "usb" ? "usb" : link?.transport ?? "wifi" },
                                    send: { [weak link] in link?.send($0) })
        }
        let linkID = ObjectIdentifier(e.link)
        e.onStopped = { [weak self] in self?.controller.peerDown(linkID) }
        e.onPeerMessage = { [weak self] msg, link in
            if case .launchControl(let m) = msg { self?.controller.receive(m, from: ObjectIdentifier(link)) }
            if case .mirror(.start) = msg { link.send(.mirror(.refused("the \(Device.name) is in Remote: both already control the same song, the Mac’s"))) }
            if case .mirror(.ask) = msg { link.send(.mirror(.refused("the \(Device.name) is in Remote: set it to Standalone"))) }
        }
        // The usbmuxd channel arrives on the local interface: its label is "usb", not the route's.
        e.onTransport = { [weak self] t in if transport != "usb" { self?.transport = t } }
        e.onStatus = { [weak self, weak e] st in
            guard let self, let e, engine === e else { return }
            status = st
            if case .failed = st { controller.peerDown(ObjectIdentifier(e.link)) }
            if case .disconnected = st { controller.peerDown(ObjectIdentifier(e.link)) }
            if case .failed = st { state = nil }
            if case .disconnected = st { state = nil }
            // The cable is gone: back to wifi, to last time's Mac.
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
        mirror.stop("the \(Device.name) has closed the song")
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
            if case .openSession = command { mirror.stop("the \(Device.name) has opened another song") }
            mirror.forward(command)
        }
        engine?.send(command)
    }

    /// Standalone mode: the session playing on the iPad.
    var localSession: SessionController? { (engine as? LocalEngine)?.session }
    var localEngine: LocalEngine? { engine as? LocalEngine }
    /// Standalone mode: the library preview.
    var localPreview: ClipPreview? { (engine as? LocalEngine)?.preview }

    var connected: Bool {
        if case .connected = status { return state != nil }
        return false
    }
}
