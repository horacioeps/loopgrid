import AppKit
import Combine
import Foundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote

/// Joins the real audio, the session, autosave and script mode.
final class AppModel: ObservableObject {
    /// To open sessions from the Finder (the app delegate doesn't see the model).
    static weak var shared: AppModel?

    let session: SessionController
    /// TWO DECKS: A is `session`; B, if there is a song on it (`MacDecks.swift`).
    let deckPair: DeckPair
    /// The deck chosen on all pages: 0 = A, 1 = B, 2 = C, 3 = D. Changed with `selectDeck` (`MacDecks.swift`).
    @Published fileprivate(set) var deck = 0 { didSet { if deck != oldValue { controller.changed() } } }
    /// The session open on deck B and the last thing that happened with the decks.
    @Published var deckBURL: URL?
    /// Deck B: its session as it is saved, and whether it has changes.
    var deckBSaved: SessionController.File?
    @Published var isDirtyB = false
    /// Those of decks C and D, and which one is loaded into from the deck list.
    @Published var extraURLs: [URL?] = [nil, nil]
    @Published var loadTarget = 1
    @Published var deckMessage: String?
    let host: AudioHost?
    let audioError: String?
    /// Open session (nil: untitled).
    @Published private(set) var currentURL: URL?
    /// There are changes with respect to what is saved in `currentURL`.
    @Published private(set) var isDirty = false
    /// Sessions in the sessions folder, for the menu.
    @Published private(set) var savedSessions: [URL] = []
    private var pumpTimer: Timer?
    private var saveItem: DispatchWorkItem?
    /// What was last saved, to know if there are unsaved changes. Compared as a
    /// structure, not as bytes: an "í" can come precomposed (NFC, Python) or
    /// decomposed (NFD, macOS paths) and be the same text.
    private var baseline: SessionController.File?
    /// Tests (--quit) don't touch the automatic session or the remembered session.
    private(set) var persist = true
    /// Speakers and headphones (`OutputsPanel.swift`). nil: no sound card.
    private(set) var outputs: OutputRouter?
    /// Connection with LoopGrid Pad.
    private(set) var remote: RemoteBridge?
    /// Novation Launch Control XL 3: whom it controls (this Mac or the iPad), and TOGETHER, both with
    /// the same song (`MacLink.swift`).
    let controller: LaunchControlHub
    let mirror = SessionMirror(side: .mac)
    /// Who it goes with in TOGETHER (there can be an iPad and an iPhone).
    var mirrorPeer: ObjectIdentifier?

    enum ScapesChange { case open, fresh, rename }

    /// Window page: the grid (CLIPS), the drum pads (PADS), the record (SCRATCH)
    /// or what has played (LANDSCAPES).
    enum Page { case clips, pads, scratch, scapes, library, news, wiring, manual }
    @Published var page = Page.clips {
        didSet {
            if page != .pads { player.releaseAll() }
            // The effects panel hangs from the mixer: outside CLIPS it closes.
            if page != .clips, KeyboardMap.shared.fxTrack != nil { KeyboardMap.shared.panel = nil }
        }
    }
    /// PADS page: what belongs to the screen (mode, REPEAT…) and what changes very often.
    let player = DrumPlayer()
    let padsLive = PadsLive()
    /// SELECT: cells marked with ⌘-click (see `SelectionBar.swift`).
    @Published var selection = GroupSelection()
    /// SCRATCH: the on-screen record (moved by the mouse and keyboard).
    let scratchPad = ScratchPad()
    /// LANDSCAPES: the view, the focus, the JOURNEY panel and marking with the keyboard.
    let scapesUI = LandscapesUI()
    /// LANDSCAPES › Generate, voice commands, sharing a slice and WHAT'S NEW.
    let generateUI = GenerateUI()
    /// LANDSCAPES › Arrange, LIBRARY and processing songs from here.
    let arrangeUI = ArrangeUI()
    let library = LibraryModel()
    let songs = SongProcessor()
    let voice = VoiceListener()
    let share = ShareModel()
    /// The tablet as remote, through the browser (`TabletServer.swift`).
    let tablet = TabletServer()
    /// CONNECTIONS: what is plugged into this Mac and how (`WiringPage.swift`).
    let wiring = WiringModel()
    /// MANUAL: the program's book (`Manual.swift`).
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
        let name = currentURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        return isDirty ? "\(name) — edited" : name
    }

    /// Tests open the iPad port without advertising it or touching the cable.
    func openRemoteForTests(ready: @escaping (UInt16) -> Void) {
        remote = RemoteBridge(host: self, port: 0, advertise: nil, usb: false)
        remote?.server.onPort = ready
    }

    init(options: LaunchOptions) {
        Trace.shared.open(tag: "app")
        trace("app", "launch", ["args": CommandLine.arguments, "version": AppInfo.version])
        var host: AudioHost?
        var failure: String?
        do { host = try AudioHost() } catch {
            failure = "\(error)"
            trace("error", "no audio", ["error": "\(error)"])
        }
        self.host = host
        audioError = failure
        // Without a sound card the app opens anyway: the mixer exists, only nobody hears it.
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
        // Tests (--quit) and screenshots (--offscreen): no automatic or remembered session.
        persist = !options.quit && !options.offscreen
        outputs = host.map { OutputRouter(host: $0, defaults: persist ? .standard : nil) }
        session.scapes.persist = persist
        session.scapes.prepares = persist
        // AUTO: the log of each improv carries the session name.
        session.auto.title = { [weak self] in self?.currentURL?.deletingPathExtension().lastPathComponent ?? "Untitled" }

        // 30 times per second: audio events → state and traces.
        pumpTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            // The two decks (without B, only A).
            self?.deckPair.pump()
        }
        RunLoop.main.add(pumpTimer!, forMode: .common)
        refreshSessions()
        watchSessionsDir()

        if options.silent { host?.setSilent(true) }
        if let scenario = options.scenario {
            ScenarioPlayer.start(scenario: scenario, options: options, model: self)
        } else if let walk = options.walkSession {
            // Goes through the scenes of a saved session (end-to-end test with real loops).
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
            // The iPad (LoopGrid Pad) finds us by Bonjour; the port doesn't matter.
            if !options.quit && !options.offscreen {
                // The Launch Control XL 3, if plugged in (and when it gets plugged in).
                controller.start()
                remote = RemoteBridge(host: self, port: 0, advertise: "LoopGrid · \(Host.current().localizedName ?? "Mac")", scapePort: 0,
                                      controller: controller, mirror: { [weak self] in self?.receiveMirror($0, from: $1) })
                // So that Claude (`LoopGrid mcp`) knows where to find it.
                remote?.server.onPort = { ClaudeServer.publish(port: $0) }
                SuggestSetup.attach(session)
                tablet.start()
            }
            if options.quit {
                // Opening test: when everything is loaded, screenshot and exit.
                whenIdle { [self] in
                    if let target = options.saveAs { _ = write(to: target) }
                    if let shot = options.snapshot { Snapshot.window(to: shot) }
                    trace("app", "session check", ["title": title, "slots": session.snapshot().slots.count])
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

    // MARK: - Sessions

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
        session.scapes.open(currentURL?.deletingPathExtension().lastPathComponent ?? "Untitled")
        guard let file = Self.read(Self.autosaveURL) else { return }
        trace("app", "session restored", ["path": Self.autosaveURL.path, "slots": file.slots.count,
                                          "current": currentURL?.path ?? "-"])
        session.restore(file)
        isDirty = checkDirty()
    }

    /// Each change: autosave (so nothing is lost on closing) and "edited" mark.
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
        // Only if it changes: each notice sends the whole state to the iPad.
        guard list != savedSessions else { return }
        let first = savedSessions.isEmpty
        savedSessions = list
        // A new song: the similarity index (and with it, the LIBRARY) catches up by itself.
        if persist, !first { indexSoon() }
    }

    private var indexItem: DispatchWorkItem?

    /// Half a minute later: the song's clips are still being written.
    private func indexSoon() {
        indexItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.session.suggest.library?.start(workers: 1) }
        indexItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: item)
    }

    /// Watches the sessions folder: what `song_grid.py` (or the Finder) leaves there shows up in
    /// the menu and on the iPad/iPhone without restarting LoopGrid.
    private var sessionsWatcher: DispatchSourceFileSystemObject?

    private func watchSessionsDir() {
        let fd = Darwin.open(Self.sessionsDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            // Python writes the JSON in several steps: it is checked a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.refreshSessions() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        sessionsWatcher = source
        trace("app", "watching the sessions folder", ["path": Self.sessionsDir.path])
    }

    /// `scapes`: what to do with the LANDSCAPES (per session in Application Support/LoopGrid/Paisajes):
    /// read those of the open session, start from zero (new session) or keep the same ones with the
    /// new name (save as).
    private func setCurrent(_ url: URL?, saved file: SessionController.File?, scapes: ScapesChange = .open) {
        let name = url?.deletingPathExtension().lastPathComponent ?? "Untitled"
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

    /// Does the session differ from what is saved? On becoming "edited", it goes to the trace.
    private func checkDirty() -> Bool {
        let now = session.snapshot().comparable()
        let dirty = now != baseline
        if dirty && !isDirty {
            let before: Int = baseline?.slots.count ?? -1
            let fields: [String: Any] = ["bpm": now.bpm, "key": now.key, "slots": now.slots.count, "baselineSlots": before]
            trace("app", "session with changes", fields)
        }
        return dirty
    }

    /// If there are unsaved changes, asks. Returns false if the user cancels.
    func confirmDiscard() -> Bool {
        guard isDirty, !session.snapshot().slots.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the changes to “\(currentURL?.deletingPathExtension().lastPathComponent ?? "Untitled")”?"
        alert.informativeText = "If you don't save them, they will be lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    /// The same question for the song on deck B.
    func confirmDiscardB() -> Bool {
        guard hasB, isDirtyB, let title = deckBTitle else { return true }
        let alert = NSAlert()
        alert.messageText = "Save the changes to “\(title)” (deck B)?"
        alert.informativeText = "If you don't save them, they will be lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveB()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func newSession() {
        guard confirmDiscard() else { return }
        mirror.stop("the Mac has opened another song")
        session.stopAll()
        clearAll()
        session.setBpm(120)
        session.setKey(MusicalKey(tonic: 9, mode: .minor))
        setCurrent(nil, saved: nil, scapes: .fresh)
        trace("app", "new session")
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

    /// TOGETHER: the iPad's song, as it has it now. If there is a session with that name here, it is
    /// that one (with its changes, if it has them).
    func adopt(_ file: SessionController.File, title: String) {
        session.stopAll()
        clearAll()
        session.restore(file)
        let url = Self.sessionsDir.appendingPathComponent(title + ".json")
        if let saved = Self.read(url) { setCurrent(url, saved: saved) } else { setCurrent(nil, saved: nil) }
        trace("juntos", "iPad song opened", ["title": title, "slots": file.slots.count])
    }

    func open(_ url: URL, prompting: Bool = true) {
        if prompting { guard confirmDiscard() else { return } }
        load(url)
    }

    private func load(_ url: URL) {
        guard let file = Self.read(url) else {
            trace("error", "unreadable session", ["path": url.path])
            let alert = NSAlert()
            alert.messageText = "Can't open “\(url.lastPathComponent)”"
            alert.informativeText = "It isn't a LoopGrid session, or it is damaged."
            alert.runModal()
            return
        }
        mirror.stop("the Mac has opened another song")
        session.stopAll()
        clearAll()
        session.restore(file)
        setCurrent(url, saved: file)
        trace("app", "session opened", ["path": url.path, "slots": file.slots.count])
    }

    func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.directoryURL = Self.sessionsDir
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// Saves to the open session; if it has no name, asks where.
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
        panel.nameFieldStringValue = currentURL?.lastPathComponent ?? "Session \(Self.dateStamp()).json"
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
            trace("error", "could not save the session", ["path": url.path, "error": "\(error)"])
            return false
        }
        setCurrent(url, saved: file, scapes: .rename)
        refreshSessions()
        trace("app", "session saved", ["path": url.path])
        return true
    }

    // MARK: - Export to Live

    @Published private(set) var exporting = false

    /// Writes a Live Set with the Session view as in LoopGrid and offers to open it.
    /// What applies to both decks (the scale).
    func eachDeck(_ work: (SessionController) -> Void) {
        work(session)
        if let b = deckPair.b { work(b) }
        deckPair.extras.forEach { if let e = $0 { work(e.session) } }
    }

    private func setUpVoiceAndShare() {
        voice.state = { [weak self] in self.map { RemoteAdapter.state($0.visibleSession, title: $0.title, dirty: $0.isDirty, sessions: []) } }
        voice.send = { [weak self] c in
            guard let self else { return }
            // Play and stop, for both decks, like the keyboard.
            if case .stopAll = c { deckPair.stopBoth() } else { RemoteAdapter.apply(c, to: visibleSession) }
        }
        share.title = { [weak self] in self?.currentURL?.deletingPathExtension().lastPathComponent ?? "LoopGrid" }
        share.bpm = { [weak self] in self.map { "\(Int($0.session.bpm.rounded())) BPM · \($0.session.key.short)" } ?? "" }
    }

    /// `onlySounding`: only the clips playing now, in the first scene.
    func exportToLive(onlySounding: Bool = false) {
        let name = currentURL?.deletingPathExtension().lastPathComponent ?? "LoopGrid \(Self.dateStamp())"
        let spec: AlsExport.Spec
        do {
            // What is playing, on the deck in view; the whole session, always A's.
            spec = try AlsExport.spec(from: onlySounding ? visibleSession : session, name: onlySounding ? name + " - now playing" : name, onlySounding: onlySounding)
        } catch {
            showAlert("Can't export yet", "\(error)")
            return
        }
        guard !spec.clips.isEmpty else {
            showAlert("Nothing to export", "The grid is empty.")
            return
        }
        exporting = true
        trace("ui", "export to Live", ["name": name, "clips": spec.clips.count])
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try AlsExport.run(spec) }
            DispatchQueue.main.async { [self] in
                exporting = false
                switch result {
                case .failure(let error):
                    showAlert("The export failed", "\(error)")
                case .success(let r):
                    let alert = NSAlert()
                    alert.messageText = "Exported “\(URL(fileURLWithPath: r.als).lastPathComponent)”"
                    alert.informativeText = "\(r.clips) clips in Session view and \(r.samples) original samples "
                        + "copied to the project. Live does the tempo and pitch matching (warp and Transpose)."
                    alert.addButton(withTitle: "Open in Live")
                    alert.addButton(withTitle: "Show in Finder")
                    alert.addButton(withTitle: "Close")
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
        panel.message = "One or more samples: they are placed downward from this cell"
        guard panel.runModal() == .OK else { return }
        place(panel.urls, from: id)
    }

    /// Several files: one per scene, from the cell downwards.
    func place(_ urls: [URL], from id: SlotID) {
        // On the deck in view (B, if B is being viewed).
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

    /// “25-12-2026 12:40”: when it was built. Set by `scripts/build-app.sh`; unpackaged, the executable's date.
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
    /// Screenshot of the interface with no visible window (ui-snapshot): no iPad or saving.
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

/// Scenario with the real clock inside the app: loads, waits until everything is
/// analyzed, records, presses the buttons on time, screenshots the window,
/// writes a report and quits. It is the hands-free end-to-end test.
enum ScenarioPlayer {
    static func start(scenario url: URL, options: LaunchOptions, model: AppModel) {
        do { run(try Scenario.load(url), options: options, model: model) } catch {
            trace("error", "unreadable scenario", ["path": url.path, "error": "\(error)"])
            if options.quit { NSApp.terminate(nil) }
        }
    }

    static func run(_ sc: Scenario, options: LaunchOptions, model: AppModel) {
        let session = model.session
        trace("scenario", "start (real time)", ["name": sc.name ?? "scenario"])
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
                let report = ScenarioReport(name: sc.name ?? "scenario", mode: "realtime", wav: options.record?.path,
                                            trace: Trace.shared.fileURL?.path, seconds: sc.seconds, renderMs: 0,
                                            checks: checks, events: events)
                let out = options.report ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Caches/LoopGrid/realtime-report.json")
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try? enc.encode(report).write(to: out)
                trace("scenario", "end (real time)", ["report": out.path, "pass": report.pass])
                Trace.shared.flush()
                if options.quit { NSApp.terminate(nil) }
            }
        }
    }
}

enum Snapshot {
    /// Window screenshot without screen recording permissions: the view paints itself.
    static func window(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible }), let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            trace("error", "snapshot without a window")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        trace("app", "window snapshot", ["path": url.path, "size": "\(Int(view.bounds.width))x\(Int(view.bounds.height))"])
    }
}

// MARK: - LoopGrid Pad

extension AppModel: RemoteHost {
    var remoteTitle: String { title }
    var remoteDirty: Bool { isDirty }
    var remoteSessions: [String] { savedSessions.map { $0.deletingPathExtension().lastPathComponent } }
    var remoteSessionFiles: [URL] { savedSessions }
    var remoteChanges: AnyPublisher<Void, Never> { objectWillChange.map { _ in () }.eraseToAnyPublisher() }

    /// From the iPad you can't answer a dialog on the Mac: if there are unsaved changes,
    /// they are saved first (in their file, or a new one if the session had no name).
    func remoteOpen(_ name: String) {
        guard let url = savedSessions.first(where: { $0.deletingPathExtension().lastPathComponent == name }) else {
            trace("warn", "session requested from the iPad does not exist", ["name": name])
            return
        }
        if isDirty { remoteSave() }
        open(url, prompting: false)
    }

    func remoteSave() {
        let url = currentURL ?? Self.sessionsDir.appendingPathComponent("Session \(Self.dateStamp()).json")
        _ = writeSession(to: url)
    }
}

// MARK: - PADS page

extension AppModel {
    /// The Mac applies the pad commands to its own session, just as if they came from the iPad.
    fileprivate func setUpPads() {
        player.send = { [weak self] c in
            self?.applyVisible(c)
        }
        wirePads()
        // Keyboard. If typing in a field (BPM, rename), the keys belong to the field.
        // In PADS: Z X C V / A S D F / Q W E R / 1 2 3 4 play the pads (no modifiers).
        // The rest: one key per control, painted on it (`KeyboardMap`).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            if NSApp.keyWindow?.firstResponder is NSTextView { return event }
            // Opening a sample, save as, alerts: the keys belong to that dialog.
            if NSApp.modalWindow != nil || NSApp.keyWindow is NSSavePanel { return event }
            return handleKey(event) ? nil : event
        }
    }

    /// The PADS lights and bar, of the chosen deck.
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

    /// Only for `selectDeck`.
    func setDeck(_ d: Int) { deck = d }

    /// A key in the window (`keys-test` uses it too). true if it was ours.
    func handleKey(_ event: NSEvent) -> Bool {
        // With a panel open (key, quantize, session), the keys are its own in PADS too.
        if page == .pads, KeyboardMap.shared.panel == nil, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let pad = DrumCatalog.keyCodes[event.keyCode] {
            if event.type == .keyDown && event.isARepeat { return true }
            let s = visibleSession
            player.press(pad, isDown: event.type == .keyDown, drums: RemoteAdapter.drums(s), tonic: s.key.tonic,
                         minor: s.key.mode == .minor)
            return true
        }
        // In PADS, the rest of the block doesn't launch clips (the grid isn't visible): `isOnScreen`.
        return KeyboardMap.shared.handle(event, model: self)
    }
}
