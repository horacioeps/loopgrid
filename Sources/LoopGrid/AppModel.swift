import AppKit
import Combine
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote

/// Une el audio real, la sesión, el guardado automático y el modo guion.
final class AppModel: ObservableObject {
    /// Para abrir sesiones desde el Finder (el delegado de la app no ve el modelo).
    static weak var shared: AppModel?

    let session: SessionController
    /// DOS PLATOS: el A es `session`; el B, si hay tema en él (`MacDecks.swift`).
    let deckPair: DeckPair
    /// El plato elegido en todas las páginas: 0 = A, 1 = B, 2 = C, 3 = D. Se cambia con `selectDeck` (`MacDecks.swift`).
    @Published fileprivate(set) var deck = 0 { didSet { if deck != oldValue { controller.changed() } } }
    /// La sesión abierta en el plato B y lo último que pasó con los platos.
    @Published var deckBURL: URL?
    /// Las de los platos C y D, y en cuál se carga desde la lista de platos.
    @Published var extraURLs: [URL?] = [nil, nil]
    @Published var loadTarget = 1
    @Published var deckMessage: String?
    let host: AudioHost?
    let audioError: String?
    /// Sesión abierta (nil: sin título).
    @Published private(set) var currentURL: URL?
    /// Hay cambios respecto a lo guardado en `currentURL`.
    @Published private(set) var isDirty = false
    /// Sesiones de la carpeta de sesiones, para el menú.
    @Published private(set) var savedSessions: [URL] = []
    private var pumpTimer: Timer?
    private var saveItem: DispatchWorkItem?
    /// Lo guardado por última vez, para saber si hay cambios sin guardar. Se compara como
    /// estructura, no como bytes: una "í" puede venir precompuesta (NFC, Python) o
    /// descompuesta (NFD, rutas de macOS) y ser el mismo texto.
    private var baseline: SessionController.File?
    /// Las pruebas (--quit) no tocan la sesión automática ni la sesión recordada.
    private(set) var persist = true
    /// Altavoces y auriculares (`OutputsPanel.swift`). nil: sin tarjeta de sonido.
    private(set) var outputs: OutputRouter?
    /// Conexión con LoopGrid Pad.
    private(set) var remote: RemoteBridge?
    /// Novation Launch Control XL 3: a quién maneja (este Mac o el iPad), y JUNTOS, los dos con el
    /// mismo tema (`MacLink.swift`).
    let controller: LaunchControlHub
    let mirror = SessionMirror(side: .mac)
    /// Con quién va en JUNTOS (puede haber un iPad y un iPhone).
    var mirrorPeer: ObjectIdentifier?

    enum ScapesChange { case open, fresh, rename }

    /// Página de la ventana: la parrilla (CLIPS), los pads de batería (PADS), el disco (SCRATCH)
    /// o lo que ha sonado (PAISAJES).
    enum Page { case clips, pads, scratch, scapes, news, wiring, manual }
    @Published var page = Page.clips {
        didSet {
            if page != .pads { player.releaseAll() }
            // El panel de efectos cuelga del mezclador: fuera de CLIPS se cierra.
            if page != .clips, KeyboardMap.shared.fxTrack != nil { KeyboardMap.shared.panel = nil }
        }
    }
    /// Página PADS: lo que es de la pantalla (modo, REPEAT…) y lo que cambia muy a menudo.
    let player = DrumPlayer()
    let padsLive = PadsLive()
    /// SELEC: casillas marcadas con ⌘-clic (ver `SelectionBar.swift`).
    @Published var selection = GroupSelection()
    /// SCRATCH: el disco de la pantalla (lo mueven el ratón y el teclado).
    let scratchPad = ScratchPad()
    /// PAISAJES: la vista, el foco, el panel de TRAVESÍA y el marcado con el teclado.
    let scapesUI = LandscapesUI()
    /// PAISAJES › Generar, órdenes por voz, compartir un trozo y NOVEDADES.
    let generateUI = GenerateUI()
    let voice = VoiceListener()
    let share = ShareModel()
    /// La tableta como mando, por el navegador (`TabletServer.swift`).
    let tablet = TabletServer()
    /// CONEXIONES: qué hay enchufado a este Mac y cómo (`WiringPage.swift`).
    let wiring = WiringModel()
    /// MANUAL: el libro del programa (`Manual.swift`).
    let manual = ManualUI()
    let news = NewsStore(ReleaseNotes.mac + ReleaseNotes.pad.map { ReleaseNotes.Entry(id: "iPad \($0.id)", mac: $0.mac, date: $0.date, items: $0.items) })
    private var padsSubscriptions: [AnyCancellable] = []
    private weak var padsSession: SessionController?
    private var keyMonitor: Any?

    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LoopGrid", isDirectory: true)
    }
    static var autosaveURL: URL { supportDir.appendingPathComponent("session.json") }
    static var sessionsDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Sesiones", isDirectory: true)
    }
    private static let currentKey = "currentSessionPath"

    var title: String {
        let name = currentURL?.deletingPathExtension().lastPathComponent ?? "Sin título"
        return isDirty ? "\(name) — editada" : name
    }

    /// Las pruebas abren el puerto del iPad sin anunciarlo ni tocar el cable.
    func openRemoteForTests(ready: @escaping (UInt16) -> Void) {
        remote = RemoteBridge(host: self, port: 0, advertise: nil, usb: false)
        remote?.server.onPort = ready
    }

    init(options: LaunchOptions) {
        Trace.shared.open(tag: "app")
        trace("app", "arranque", ["args": CommandLine.arguments, "version": AppInfo.version])
        var host: AudioHost?
        var failure: String?
        do { host = try AudioHost() } catch {
            failure = "\(error)"
            trace("error", "sin audio", ["error": "\(error)"])
        }
        self.host = host
        audioError = failure
        // Sin tarjeta de sonido la app abre igual: el mezclador existe, solo que nadie lo escucha.
        session = SessionController(mixer: host?.mixer ?? Mixer(sampleRate: 48000))
        session.useCache = true
        deckPair = DeckPair(bus: host?.bus ?? DeckBus(a: session.mixer), a: session)
        controller = LaunchControlHub(side: .mac, name: Host.current().localizedName ?? "Mac",
                                      defaults: options.quit || options.offscreen ? nil : .standard)
        DispatchQueue.global(qos: .background).async { ClipCache.prune() }
        AppModel.shared = self
        setUpPads()
        setUpLink()
        setUpVoiceAndShare()
        tablet.model = self
        wiring.model = self
        HoverHelp.shared.manualTitle = { ManualBook.shared.section($0)?.title }
        HoverHelp.shared.openManual = { [weak self] in self?.openManual($0) }
        // Pruebas (--quit) y capturas (--offscreen): ni sesión automática ni sesión recordada.
        persist = !options.quit && !options.offscreen
        outputs = host.map { OutputRouter(host: $0, defaults: persist ? .standard : nil) }
        session.scapes.persist = persist
        session.scapes.prepares = persist
        // AUTO: el registro de cada impro lleva el nombre de la sesión.
        session.auto.title = { [weak self] in self?.currentURL?.deletingPathExtension().lastPathComponent ?? "Sin título" }

        // 30 veces por segundo: eventos del audio → estado y trazas.
        pumpTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            // Los dos platos (sin B, solo el A).
            self?.deckPair.pump()
        }
        RunLoop.main.add(pumpTimer!, forMode: .common)
        refreshSessions()
        watchSessionsDir()

        if options.silent { host?.setSilent(true) }
        if let scenario = options.scenario {
            ScenarioPlayer.start(scenario: scenario, options: options, model: self)
        } else if let walk = options.walkSession {
            // Recorre las escenas de una sesión guardada (prueba de extremo a extremo con loops reales).
            if let data = try? Data(contentsOf: walk), let file = try? JSONDecoder().decode(SessionController.File.self, from: data) {
                ScenarioPlayer.run(Scenario.walkthrough(of: file, secondsPerScene: options.secondsPerScene), options: options, model: self)
            }
        } else {
            if let url = options.open {
                load(url)
            } else {
                restoreAutosave()
            }
            session.onChange = { [weak self] in self?.changed() }
            // El iPad (LoopGrid Pad) nos encuentra por Bonjour; el puerto da igual.
            if !options.quit && !options.offscreen {
                // El Launch Control XL 3, si está enchufado (y cuando se enchufe).
                controller.start()
                remote = RemoteBridge(host: self, port: 0, advertise: "LoopGrid · \(Host.current().localizedName ?? "Mac")", scapePort: 0,
                                      controller: controller, mirror: { [weak self] in self?.receiveMirror($0, from: $1) })
                // Para que Claude (`LoopGrid mcp`) sepa dónde encontrarla.
                remote?.server.onPort = { ClaudeServer.publish(port: $0) }
                SuggestSetup.attach(session)
                tablet.start()
            }
            if options.quit {
                // Prueba de abrir: cuando todo está cargado, captura y salida.
                whenIdle { [self] in
                    if let target = options.saveAs { _ = write(to: target) }
                    if let shot = options.snapshot { Snapshot.window(to: shot) }
                    trace("app", "sesión comprobada", ["title": title, "slots": session.snapshot().slots.count])
                    Trace.shared.flush()
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func whenIdle(_ body: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            session.isBusy ? whenIdle(body) : body()
        }
    }

    // MARK: - Sesiones

    static func encode(_ file: SessionController.File) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(file.normalized())
    }

    static func read(_ url: URL) -> SessionController.File? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SessionController.File.self, from: data)
    }

    private func restoreAutosave() {
        if let path = UserDefaults.standard.string(forKey: Self.currentKey), FileManager.default.fileExists(atPath: path) {
            currentURL = URL(fileURLWithPath: path)
            baseline = Self.read(currentURL!)?.comparable()
        }
        session.scapes.open(currentURL?.deletingPathExtension().lastPathComponent ?? "Sin título")
        guard let file = Self.read(Self.autosaveURL) else { return }
        trace("app", "sesión restaurada", ["path": Self.autosaveURL.path, "slots": file.slots.count,
                                          "current": currentURL?.path ?? "-"])
        session.restore(file)
        isDirty = checkDirty()
    }

    /// Cada cambio: guardado automático (para no perder nada al cerrar) y marca de "editada".
    private func changed() {
        isDirty = checkDirty()
        guard persist else { return }
        saveItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let data = Self.encode(session.snapshot()) else { return }
            try? FileManager.default.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
            try? data.write(to: Self.autosaveURL)
        }
        saveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    func refreshSessions() {
        try? FileManager.default.createDirectory(at: Self.sessionsDir, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.sessionsDir, includingPropertiesForKeys: nil)) ?? []
        let list = files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        // Solo si cambia: cada aviso manda el estado entero al iPad.
        if list != savedSessions { savedSessions = list }
    }

    /// Vigila la carpeta de sesiones: lo que deja ahí `song_grid.py` (o el Finder) sale en el
    /// menú y en el iPad/iPhone sin reiniciar LoopGrid.
    private var sessionsWatcher: DispatchSourceFileSystemObject?

    private func watchSessionsDir() {
        let fd = Darwin.open(Self.sessionsDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            // Python escribe el JSON en varios pasos: se mira un momento después.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.refreshSessions() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        sessionsWatcher = source
        trace("app", "vigilando la carpeta de sesiones", ["path": Self.sessionsDir.path])
    }

    /// `scapes`: qué hacer con los PAISAJES (van por sesión en Application Support/LoopGrid/Paisajes):
    /// leer los de la sesión abierta, empezar de cero (sesión nueva) o seguir con los mismos con el
    /// nombre nuevo (guardar como).
    private func setCurrent(_ url: URL?, saved file: SessionController.File?, scapes: ScapesChange = .open) {
        let name = url?.deletingPathExtension().lastPathComponent ?? "Sin título"
        claimScapes(name)
        switch scapes {
        case .open: session.scapes.open(name)
        case .fresh: session.scapes.open(name, fresh: true)
        case .rename: session.scapes.rename(name)
        }
        currentURL = url
        baseline = file?.comparable()
        if persist { UserDefaults.standard.set(url?.path, forKey: Self.currentKey) }
        isDirty = checkDirty()
    }

    /// ¿Difiere la sesión de lo guardado? Al pasar a "editada", lo deja en la traza.
    private func checkDirty() -> Bool {
        let now = session.snapshot().comparable()
        let dirty = now != baseline
        if dirty && !isDirty {
            let before: Int = baseline?.slots.count ?? -1
            let fields: [String: Any] = ["bpm": now.bpm, "key": now.key, "slots": now.slots.count, "baselineSlots": before]
            trace("app", "sesión con cambios", fields)
        }
        return dirty
    }

    /// Si hay cambios sin guardar, pregunta. Devuelve false si el usuario cancela.
    func confirmDiscard() -> Bool {
        guard isDirty, !session.snapshot().slots.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "¿Guardar los cambios de «\(currentURL?.deletingPathExtension().lastPathComponent ?? "Sin título")»?"
        alert.informativeText = "Si no los guardas, se pierden."
        alert.addButton(withTitle: "Guardar")
        alert.addButton(withTitle: "No guardar")
        alert.addButton(withTitle: "Cancelar")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func newSession() {
        guard confirmDiscard() else { return }
        mirror.stop("el Mac ha abierto otro tema")
        session.stopAll()
        clearAll()
        session.setBpm(120)
        session.setKey(MusicalKey(tonic: 9, mode: .minor))
        setCurrent(nil, saved: nil, scapes: .fresh)
        trace("app", "sesión nueva")
    }

    private func clearAll() {
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes where session.slot(SlotID(track: t, scene: s)).status != .empty {
                session.clear(SlotID(track: t, scene: s))
            }
            session.renameTrack(t, "\(t + 1)")
            session.setVolume(t, db: 0)
            session.setMute(t, false)
            session.setSolo(t, false)
        }
        session.drums.restore(nil)
    }

    /// JUNTOS: el tema del iPad, tal como lo tiene ahora. Si aquí hay una sesión con ese nombre, es
    /// esa (con sus cambios, si los tiene).
    func adopt(_ file: SessionController.File, title: String) {
        session.stopAll()
        clearAll()
        session.restore(file)
        let url = Self.sessionsDir.appendingPathComponent(title + ".json")
        if let saved = Self.read(url) { setCurrent(url, saved: saved) } else { setCurrent(nil, saved: nil) }
        trace("juntos", "tema del iPad abierto", ["title": title, "slots": file.slots.count])
    }

    func open(_ url: URL, prompting: Bool = true) {
        if prompting { guard confirmDiscard() else { return } }
        load(url)
    }

    private func load(_ url: URL) {
        guard let file = Self.read(url) else {
            trace("error", "sesión ilegible", ["path": url.path])
            let alert = NSAlert()
            alert.messageText = "No se puede abrir «\(url.lastPathComponent)»"
            alert.informativeText = "No es una sesión de LoopGrid o está dañada."
            alert.runModal()
            return
        }
        mirror.stop("el Mac ha abierto otro tema")
        session.stopAll()
        clearAll()
        session.restore(file)
        setCurrent(url, saved: file)
        trace("app", "sesión abierta", ["path": url.path, "slots": file.slots.count])
    }

    func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = Self.sessionsDir
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// Guarda en la sesión abierta; si no tiene nombre, pregunta dónde.
    @discardableResult
    func save() -> Bool {
        guard let url = currentURL else { return saveAs() }
        return write(to: url)
    }

    @discardableResult
    func saveAs() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = Self.sessionsDir
        panel.nameFieldStringValue = currentURL?.lastPathComponent ?? "Sesión \(Self.dateStamp()).json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(to: url)
    }

    func writeSession(to url: URL) -> Bool { write(to: url) }

    private func write(to url: URL) -> Bool {
        let file = session.snapshot()
        guard let data = Self.encode(file) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            trace("error", "no se pudo guardar la sesión", ["path": url.path, "error": "\(error)"])
            return false
        }
        setCurrent(url, saved: file, scapes: .rename)
        refreshSessions()
        trace("app", "sesión guardada", ["path": url.path])
        return true
    }

    // MARK: - Exportar a Live

    @Published private(set) var exporting = false

    /// Escribe un Live Set con la vista Session igual que en LoopGrid y ofrece abrirlo.
    /// Lo que vale para los dos platos (la escala).
    func eachDeck(_ work: (SessionController) -> Void) {
        work(session)
        if let b = deckPair.b { work(b) }
        deckPair.extras.forEach { if let e = $0 { work(e.session) } }
    }

    private func setUpVoiceAndShare() {
        voice.state = { [weak self] in self.map { RemoteAdapter.state($0.visibleSession, title: $0.title, dirty: $0.isDirty, sessions: []) } }
        voice.send = { [weak self] c in
            guard let self else { return }
            // Play y parar, para los dos platos, como el teclado.
            if case .stopAll = c { deckPair.stopBoth() } else { RemoteAdapter.apply(c, to: visibleSession) }
        }
        share.title = { [weak self] in self?.currentURL?.deletingPathExtension().lastPathComponent ?? "LoopGrid" }
        share.bpm = { [weak self] in self.map { "\(Int($0.session.bpm.rounded())) BPM · \($0.session.key.short)" } ?? "" }
    }

    /// `onlySounding`: solo los clips que suenan ahora, en la primera escena.
    func exportToLive(onlySounding: Bool = false) {
        let name = currentURL?.deletingPathExtension().lastPathComponent ?? "LoopGrid \(Self.dateStamp())"
        let spec: AlsExport.Spec
        do {
            // Lo que suena, en el plato a la vista; la sesión entera, siempre la del A.
            spec = try AlsExport.spec(from: onlySounding ? visibleSession : session, name: onlySounding ? name + " - lo que suena" : name, onlySounding: onlySounding)
        } catch {
            showAlert("No se puede exportar todavía", "\(error)")
            return
        }
        guard !spec.clips.isEmpty else {
            showAlert("No hay nada que exportar", "La parrilla está vacía.")
            return
        }
        exporting = true
        trace("ui", "exportar a Live", ["name": name, "clips": spec.clips.count])
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AlsExport.run(spec) }
            DispatchQueue.main.async { [self] in
                exporting = false
                switch result {
                case .failure(let error):
                    showAlert("La exportación ha fallado", "\(error)")
                case .success(let r):
                    let alert = NSAlert()
                    alert.messageText = "Exportado «\(URL(fileURLWithPath: r.als).lastPathComponent)»"
                    alert.informativeText = "\(r.clips) clips en la vista Session y \(r.samples) samples originales "
                        + "copiados al proyecto. El ajuste de tempo y tono lo hace Live (warp y Transpose)."
                    alert.addButton(withTitle: "Abrir en Live")
                    alert.addButton(withTitle: "Mostrar en el Finder")
                    alert.addButton(withTitle: "Cerrar")
                    switch alert.runModal() {
                    case .alertFirstButtonReturn: NSWorkspace.shared.open(URL(fileURLWithPath: r.als))
                    case .alertSecondButtonReturn: NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.als)])
                    default: break
                    }
                }
            }
        }
    }

    private func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    static func dateStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm"
        return f.string(from: Date())
    }

    func chooseAudio(for id: SlotID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        panel.message = "Uno o varios samples: se colocan hacia abajo desde esta casilla"
        guard panel.runModal() == .OK else { return }
        place(panel.urls, from: id)
    }

    /// Varios ficheros: uno por escena, de la casilla hacia abajo.
    func place(_ urls: [URL], from id: SlotID) {
        // En el plato a la vista (el B, si se está viendo el B).
        let s = visibleSession
        for (i, url) in urls.enumerated() where id.scene + i < SessionController.scenes {
            s.load(url, into: SlotID(track: id.track, scene: id.scene + i))
        }
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// «25-12-2026 12:40»: cuándo se compiló. Lo apunta `scripts/build-app.sh`; sin empaquetar, la fecha del ejecutable.
    static let built: String? = {
        if let s = Bundle.main.object(forInfoDictionaryKey: "LGBuildDate") as? String { return s }
        guard let exe = Bundle.main.executableURL,
              let d = try? FileManager.default.attributesOfItem(atPath: exe.path)[.modificationDate] as? Date else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "dd-MM-yyyy HH:mm"
        return f.string(from: d)
    }()
}

struct LaunchOptions {
    var scenario: URL?
    var record: URL?
    var snapshot: URL?
    var report: URL?
    var quit = false
    /// Captura de la interfaz sin ventana visible (ui-snapshot): sin iPad ni guardado.
    var offscreen = false
    var silent = false
    var walkSession: URL?
    var open: URL?
    var saveAs: URL?
    var secondsPerScene = 4.0

    init(_ args: [String]) {
        func value(_ name: String) -> URL? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath)
        }
        scenario = value("--scenario")
        record = value("--record")
        snapshot = value("--snapshot")
        report = value("--report")
        quit = args.contains("--quit")
        offscreen = args.contains("--offscreen")
        silent = args.contains("--silent")
        walkSession = value("--walk-session")
        open = value("--open")
        saveAs = value("--save-as")
        if let i = args.firstIndex(of: "--seconds"), i + 1 < args.count, let v = Double(args[i + 1]) { secondsPerScene = v }
    }
}

/// Escenario con el reloj real dentro de la app: carga, espera a que todo esté
/// analizado, graba, pulsa los botones a su hora, hace captura de la ventana,
/// escribe un informe y sale. Es la prueba de extremo a extremo sin manos.
enum ScenarioPlayer {
    static func start(scenario url: URL, options: LaunchOptions, model: AppModel) {
        do { run(try Scenario.load(url), options: options, model: model) } catch {
            trace("error", "escenario ilegible", ["path": url.path, "error": "\(error)"])
            if options.quit { NSApp.terminate(nil) }
        }
    }

    static func run(_ sc: Scenario, options: LaunchOptions, model: AppModel) {
        let session = model.session
        trace("scenario", "inicio (tiempo real)", ["name": sc.name ?? "escenario"])
        var events: [LoggedEvent] = []
        session.onEvent = { e in if let l = ScenarioRunner.loggedEvent(e) { events.append(l) } }
        session.setBpm(sc.bpm)
        if let k = MusicalKey.parse(sc.key) { session.setKey(k) }
        if let q = sc.quantum { session.setQuantum(q) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-scenario")
        guard let slots = try? ScenarioRunner.materialize(sc, dir: dir, sampleRate: session.mixer.sampleRate) else { return }
        for (slot, file) in slots {
            session.load(file, into: SlotID(track: slot.track, scene: slot.scene), kindOverride: slot.kind,
                         autoPitch: slot.autoPitch ?? true)
        }

        func whenIdle(_ body: @escaping () -> Void) {
            if session.isBusy {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenIdle(body) }
            } else {
                body()
            }
        }
        whenIdle {
            if let rec = options.record { try? model.host?.startRecording(to: rec) }
            let t0 = DispatchTime.now()
            for a in sc.actions {
                DispatchQueue.main.asyncAfter(deadline: t0 + a.t) { ScenarioRunner.apply(a, to: session) }
            }
            DispatchQueue.main.asyncAfter(deadline: t0 + sc.seconds) {
                model.host?.stopRecording()
                if let shot = options.snapshot { Snapshot.window(to: shot) }
                var checks = ScenarioRunner.eventChecks(events, quantum: sc.quantum ?? 4)
                if let rec = options.record, let b = try? AudioIO.load(url: rec, targetRate: session.mixer.sampleRate) {
                    checks += ScenarioRunner.mixChecks(b)
                }
                let report = ScenarioReport(name: sc.name ?? "escenario", mode: "realtime", wav: options.record?.path,
                                            trace: Trace.shared.fileURL?.path, seconds: sc.seconds, renderMs: 0,
                                            checks: checks, events: events)
                let out = options.report ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Caches/LoopGrid/realtime-report.json")
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try? enc.encode(report).write(to: out)
                trace("scenario", "fin (tiempo real)", ["report": out.path, "pass": report.pass])
                Trace.shared.flush()
                if options.quit { NSApp.terminate(nil) }
            }
        }
    }
}

enum Snapshot {
    /// Captura de la ventana sin permisos de grabación de pantalla: la vista se pinta a sí misma.
    static func window(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible }), let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            trace("error", "captura sin ventana")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        trace("app", "captura de ventana", ["path": url.path, "size": "\(Int(view.bounds.width))x\(Int(view.bounds.height))"])
    }
}

// MARK: - LoopGrid Pad

extension AppModel: RemoteHost {
    var remoteTitle: String { title }
    var remoteDirty: Bool { isDirty }
    var remoteSessions: [String] { savedSessions.map { $0.deletingPathExtension().lastPathComponent } }
    var remoteSessionFiles: [URL] { savedSessions }
    var remoteChanges: AnyPublisher<Void, Never> { objectWillChange.map { _ in () }.eraseToAnyPublisher() }

    /// Desde el iPad no se puede contestar un diálogo en el Mac: si hay cambios sin guardar,
    /// se guardan antes (en su fichero, o en uno nuevo si la sesión no tenía nombre).
    func remoteOpen(_ name: String) {
        guard let url = savedSessions.first(where: { $0.deletingPathExtension().lastPathComponent == name }) else {
            trace("warn", "sesión pedida desde el iPad que no existe", ["name": name])
            return
        }
        if isDirty { remoteSave() }
        open(url, prompting: false)
    }

    func remoteSave() {
        let url = currentURL ?? Self.sessionsDir.appendingPathComponent("Sesión \(Self.dateStamp()).json")
        _ = writeSession(to: url)
    }
}

// MARK: - Página PADS

extension AppModel {
    /// El Mac aplica las órdenes de los pads a su propia sesión, igual que si llegaran del iPad.
    fileprivate func setUpPads() {
        player.send = { [weak self] c in
            self?.applyVisible(c)
        }
        wirePads()
        // Teclado. Si se está escribiendo en un campo (el BPM, renombrar), las teclas son del campo.
        // En PADS: Z X C V / A S D F / Q W E R / 1 2 3 4 tocan los pads (sin modificadores).
        // Lo demás: una tecla por control, pintada encima (`KeyboardMap`).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if NSApp.keyWindow?.firstResponder is NSTextView { return event }
            // Abrir un sample, guardar como, avisos: las teclas son de ese diálogo.
            if NSApp.modalWindow != nil || NSApp.keyWindow is NSSavePanel { return event }
            return handleKey(event) ? nil : event
        }
    }

    /// Las luces y el compás de PADS, del plato elegido.
    func wirePads() {
        let s = visibleSession
        guard padsSession !== s else { return }
        padsSession = s
        padsSubscriptions = []
        let live = padsLive
        s.live.$sixteenth.sink { live.sixteenth = $0 }.store(in: &padsSubscriptions)
        s.$transportPlaying.sink { live.playing = $0 }.store(in: &padsSubscriptions)
        for (i, f) in s.drums.flashes.enumerated() {
            f.$count.dropFirst().sink { _ in live.lights[i].count &+= 1 }.store(in: &padsSubscriptions)
        }
    }

    /// Solo para `selectDeck`.
    func setDeck(_ d: Int) { deck = d }

    /// Una tecla de la ventana (también la usa `keys-test`). true si era nuestra.
    func handleKey(_ event: NSEvent) -> Bool {
        // Con un panel abierto (tono, cuantizar, sesión), las teclas son suyas también en PADS.
        if page == .pads, KeyboardMap.shared.panel == nil, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let pad = DrumCatalog.keyCodes[event.keyCode] {
            if event.type == .keyDown && event.isARepeat { return true }
            let s = visibleSession
            player.press(pad, isDown: event.type == .keyDown, drums: RemoteAdapter.drums(s), tonic: s.key.tonic,
                         minor: s.key.mode == .minor)
            return true
        }
        // En PADS, el resto del bloque no lanza clips (la parrilla no se ve): `isOnScreen`.
        return KeyboardMap.shared.handle(event, model: self)
    }
}
