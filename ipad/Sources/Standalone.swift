import Combine
import CryptoKit
import Foundation
import LoopGridCore
import LoopGridRemote

/// Standalone mode: what's copied from the Mac lives in Autónomo/, in iCloud Drive ("LoopGrid"
/// folder) if the account allows it, and otherwise in the iPad's Documents.
///
/// - Sesiones/<nombre>.json: the Mac's sessions with paths changed to the iPad's.
/// - Samples/<nombre> [<huella>].<ext>: one file per sample, with a fixed name per Mac path.
/// - copiados.json: Mac path → size and date of the copy, so as not to re-download what is there.
///
/// In iCloud, iOS may remove unused samples from the iPad when space runs short; on opening
/// a session they are downloaded again (`download`). While it plays everything is in memory.
enum LocalStore {
    static let containerID = "iCloud.io.github.horacioeps.loopgrid.pad"

    static var localRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Autónomo", isDirectory: true)
    }
    /// Switches to the iCloud folder when `setUp` finds it.
    private(set) static var root = localRoot
    private(set) static var inCloud = false
    private(set) static var isReady = false
    private static var waiting: [() -> Void] = []

    static var sessionsDir: URL { root.appendingPathComponent("Sesiones", isDirectory: true) }
    static var samplesDir: URL { root.appendingPathComponent("Samples", isDirectory: true) }
    /// PADS page kits, copied from the Mac as they are: Kits/<banco>/kit.json and its samples.
    static var kitsDir: URL { root.appendingPathComponent("Kits", isDirectory: true) }

    /// Where a Mac file goes on the iPad: those of a kit, to its kit folder (the
    /// kit.json refers to them by name); the rest, to Samples with their hash.
    static func destination(forMacPath macPath: String) -> URL {
        if let r = macPath.range(of: "/LoopGrid/Kits/") {
            return kitsDir.appendingPathComponent(String(macPath[r.upperBound...]))
        }
        return localURL(forMacPath: macPath)
    }
    static var indexURL: URL { root.appendingPathComponent("copiados.json") }

    /// Looks for iCloud off the main thread (the first time it can be slow), moves there whatever
    /// was in Documents and notifies on the main one.
    static func setUp(_ done: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let cloud = FileManager.default.url(forUbiquityContainerIdentifier: containerID)?
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent("Autónomo", isDirectory: true)
            if let cloud { migrate(to: cloud) }
            DispatchQueue.main.async {
                if let cloud { root = cloud; inCloud = true }
                DrumKits.directory = kitsDir
                trace("store", "storage for Standalone mode", ["root": root.path, "icloud": inCloud])
                prepare()
                isReady = true
                waiting.forEach { $0() }
                waiting = []
                done()
            }
        }
    }

    /// Whatever is asked of the store waits until `setUp` has decided where it is.
    static func whenReady(_ block: @escaping () -> Void) {
        if isReady { block() } else { waiting.append(block) }
    }

    /// Documents/Autónomo → iCloud, moving (not copying) file by file. What is already
    /// in iCloud with the same name stays and the local copy is deleted.
    private static func migrate(to cloud: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: localRoot.path) else { return }
        guard let walker = fm.enumerator(at: localRoot, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var moved = 0, failed = 0
        let base = localRoot.standardizedFileURL.path
        for case let url as URL in walker {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            if url.pathExtension == "parcial" { try? fm.removeItem(at: url); continue }
            let rel = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
            let dest = cloud.appendingPathComponent(rel)
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if isPresent(dest) {
                try? fm.removeItem(at: url)
                continue
            }
            do {
                try fm.setUbiquitous(true, itemAt: url, destinationURL: dest)
                moved += 1
            } catch {
                failed += 1
                trace("error", "could not move to iCloud", ["file": rel, "error": "\(error)"])
            }
        }
        if failed == 0 { try? fm.removeItem(at: localRoot) }
        trace("store", "Standalone moved to iCloud", ["moved": moved, "failed": failed])
    }

    struct Copied: Codable, Equatable {
        var size: Int
        var modified: Double
    }

    static func index() -> [String: Copied] {
        (try? JSONDecoder().decode([String: Copied].self, from: Data(contentsOf: indexURL))) ?? [:]
    }

    static func saveIndex(_ index: [String: Copied]) {
        try? JSONEncoder().encode(index).write(to: indexURL)
    }

    /// Where on the iPad the sample at `macPath` on the Mac goes.
    static func localURL(forMacPath macPath: String) -> URL {
        let digest = SHA256.hash(data: Data(macPath.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let name = URL(fileURLWithPath: macPath).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: macPath).pathExtension
        // The original name first: the analysis reads BPM and key from the name.
        return samplesDir.appendingPathComponent("\(name) [\(digest)]").appendingPathExtension(ext)
    }

    /// The iCloud placeholder that iOS leaves when it removes a file from the iPad (old systems).
    static func placeholder(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// It exists, on the iPad or only in iCloud.
    static func isPresent(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: placeholder(url).path)
    }

    /// It's in iCloud but not on the iPad: it must be downloaded before reading it.
    static func needsDownload(_ url: URL) -> Bool {
        guard inCloud else { return false }
        if FileManager.default.fileExists(atPath: placeholder(url).path) { return true }
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return false }
        return v.ubiquitousItemDownloadingStatus != .current
    }

    /// A session saved with another folder (Documents, or iCloud in another install): each
    /// sample is looked up by name in the current samples folder.
    static func relocate(_ file: SessionController.File) -> SessionController.File {
        file.mapPaths { path in
            let here = samplesDir.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            return path != here.path && isPresent(here) ? here.path : path
        }
    }

    /// Asks iCloud for what's missing and waits, counting files. Fails if nothing downloads in 30 s.
    static func download(_ urls: [URL], progress: @escaping (Int, Int) -> Void, done: @escaping (Bool) -> Void) {
        var pending = urls.filter(needsDownload)
        let total = pending.count
        guard total > 0 else { done(true); return }
        for url in pending { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        progress(0, total)
        var stalled = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            let before = pending.count
            pending = pending.filter(needsDownload)
            stalled = pending.count < before ? 0 : stalled + 1
            progress(total - pending.count, total)
            if pending.isEmpty { timer.invalidate(); done(true) }
            else if stalled >= 60 { timer.invalidate(); done(false) }
        }
    }

    static var sessionNames: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ?? []
        let names = files.compactMap { url -> String? in
            if url.pathExtension == "json" { return url.deletingPathExtension().lastPathComponent }
            // «.Nombre.json.icloud»: session that iOS has left only in iCloud.
            let n = url.lastPathComponent
            if n.hasPrefix("."), n.hasSuffix(".json.icloud") { return String(n.dropFirst().dropLast(".json.icloud".count)) }
            return nil
        }
        return Set(names).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func sessionURL(_ name: String) -> URL { sessionsDir.appendingPathComponent(name).appendingPathExtension("json") }

    static func prepare() {
        for dir in [sessionsDir, samplesDir, kitsDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// Copy from Mac to iPad: asks for the list, downloads in chunks what is missing or changed and
/// writes the sessions with iPad paths. With the Mac off, what was copied still works.
final class SyncClient {
    struct Progress: Equatable {
        var done = 0
        var total = 0
        var file = ""
        var files = 0
        var filesTotal = 0
    }

    var onProgress: ((Progress) -> Void)?
    var onFinish: ((Result<Int, Error>) -> Void)?
    private let link: RemoteLink
    private var manifest: SyncManifest?
    private var queue: [SyncManifest.File] = []
    private var current: (file: SyncManifest.File, handle: FileHandle, partial: URL, written: Int)?
    private var index = LocalStore.index()
    private var progress = Progress()
    private var timeout: Timer?

    struct SyncError: LocalizedError {
        var errorDescription: String?
    }

    init(link: RemoteLink) {
        self.link = link
    }

    /// The link is already open (the Remote mode one or the cable one).
    func start() {
        LocalStore.prepare()
        // The link may also carry Launch Control and TOGETHER: they still reach whoever awaits them.
        let before = link.onMessage
        link.onMessage = { [weak self] msg in
            before?(msg)
            DispatchQueue.main.async { self?.handle(msg) }
        }
        link.send(.command(.syncRequest))
        armTimeout()
    }

    private func armTimeout() {
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            self?.fail("the Mac does not answer")
        }
    }

    private func handle(_ msg: RemoteMessage) {
        switch msg {
        case .syncManifest(let m):
            manifest = m
            queue = m.files.filter { f in
                // Date with leeway: what comes from the hub has the Mac's, read by Python.
                guard let c = index[f.path], c.size == f.size, abs(c.modified - f.modified) < 0.01 else { return true }
                return !LocalStore.isPresent(LocalStore.destination(forMacPath: f.path))
            }
            progress = Progress(done: 0, total: queue.reduce(0) { $0 + $1.size }, files: 0, filesTotal: queue.count)
            onProgress?(progress)
            nextFile()
        case .fileChunk(let c):
            guard let cur = current, c.path == cur.file.path, c.offset == cur.written else { return }
            armTimeout()
            cur.handle.write(c.data)
            current?.written += c.data.count
            progress.done += c.data.count
            onProgress?(progress)
            if c.data.isEmpty || current!.written >= c.total {
                try? cur.handle.close()
                let dest = LocalStore.destination(forMacPath: cur.file.path)
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: dest)
                try? FileManager.default.removeItem(at: LocalStore.placeholder(dest))
                try? FileManager.default.moveItem(at: cur.partial, to: dest)
                index[cur.file.path] = .init(size: cur.file.size, modified: cur.file.modified)
                LocalStore.saveIndex(index)
                current = nil
                progress.files += 1
                nextFile()
            } else {
                link.send(.command(.fetchFile(path: cur.file.path, offset: current!.written)))
            }
        default:
            break
        }
    }

    private func nextFile() {
        guard !queue.isEmpty else { finish(); return }
        let f = queue.removeFirst()
        let url = LocalStore.destination(forMacPath: f.path)
        // Written aside and moved at the end: a half-way cut doesn't leave a broken sample, nor
        // upload a partial one to iCloud.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("parciales", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let partial = tmp.appendingPathComponent(url.lastPathComponent).appendingPathExtension("parcial")
        try? FileManager.default.removeItem(at: partial)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: partial.path) else { fail("cannot write \(url.lastPathComponent)"); return }
        current = (f, handle, partial, 0)
        progress.file = URL(fileURLWithPath: f.path).lastPathComponent
        link.send(.command(.fetchFile(path: f.path, offset: 0)))
    }

    private func finish() {
        timeout?.invalidate()
        var written = 0
        for s in manifest?.sessions ?? [] {
            guard let raw = try? JSONDecoder().decode(SessionController.File.self, from: Data(s.json.utf8)) else { continue }
            let file = raw.mapPaths { LocalStore.localURL(forMacPath: $0).path }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(file), (try? data.write(to: LocalStore.sessionURL(s.name))) != nil { written += 1 }
        }
        // The kits: their kit.json already names the samples by name inside the folder.
        for k in manifest?.kits ?? [] {
            let dir = LocalStore.kitsDir.appendingPathComponent(k.name, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data(k.json.utf8).write(to: dir.appendingPathComponent("kit.json"))
        }
        onFinish?(.success(written))
    }

    private func fail(_ why: String) {
        timeout?.invalidate()
        try? current?.handle.close()
        current = nil
        onFinish?(.failure(SyncError(errorDescription: why)))
    }

    func cancel() {
        timeout?.invalidate()
        try? current?.handle.close()
        link.cancel()
    }
}

/// The LoopGrid engine running on the iPad. It talks to the interface just like the Mac in
/// Remote mode: full state when it changes and meters 15 times a second.
///
/// Two decks (`Decks.swift`, `DeckEngine.swift`): A is the usual session; B, another song
/// playing at the same time at A's tempo and bar. The interface sees and drives the visible deck
/// (`visible`): `session`, `onState` and the commands are that deck's.
final class LocalEngine: PadEngine {
    var onState: ((RemoteState) -> Void)?
    var onMeters: ((RemoteMeters) -> Void)?
    var onStatus: ((PadModel.Status) -> Void)?
    var onLatency: ((Double) -> Void)?
    /// State of the deck not in view (nil: B is empty), for the other grid.
    var onOtherState: ((RemoteState?) -> Void)?
    /// What belongs to both decks: songs, crossfader, key, loading of B.
    var onDecks: ((DecksInfo) -> Void)?

    let host: AudioHost?
    /// Silent test (`-open`, autotest).
    private let muted: Bool
    let pair: DeckPair
    /// Deck A: it rules tempo, phase and transport.
    var deckA: SessionController { pair.a }
    /// 0 = A, 1 = B (only if B has a song).
    private(set) var visible = 0
    /// The visible deck's session: the interface's commands go to it.
    var session: SessionController { visible == 1 ? (pair.b ?? pair.a) : pair.a }
    func deckSession(_ d: Int) -> SessionController? { d == 1 ? pair.b : pair.a }

    struct Deck {
        var title = ""
        var savedFile: SessionController.File?
        /// Cells whose sample is still downloading from the hub: they count when saving.
        var hubPending: [SessionController.File.SlotEntry] = []
    }
    var decks = [Deck(), Deck()]
    /// Song being opened in B, and what is going on meanwhile (shown in B's grid).
    var loadingB: String?
    var deckMessage: String?
    private var timers: [Timer] = []
    private var subscriptions: [AnyCancellable] = []
    private var bSubscription: AnyCancellable?
    private var pendingState = [false, false]
    private var pendingDecks = false
    /// Preview for search and the column map (`LibraryViews.swift`).
    private var previewStore: ClipPreview?
    var preview: ClipPreview? {
        if previewStore == nil, let host { previewStore = ClipPreview(engine: host.engine) }
        return previewStore
    }
    /// FOLLOW: mic and feedback, if on (`FollowViews.swift`).
    var followRig: FollowRig?

    init(sessionName: String, silent: Bool = false, file: SessionController.File? = nil, then: ((Bool) -> Void)? = nil) {
        DrumKits.directory = LocalStore.kitsDir
        host = try? AudioHost()
        muted = silent
        if silent { host?.setSilent(true) }
        let mixer = host?.mixer ?? Mixer(sampleRate: 48000)
        let a = SessionController(mixer: mixer)
        a.useCache = true
        pair = DeckPair(bus: host?.bus ?? DeckBus(a: mixer), a: a)
        subscriptions.append(a.objectWillChange.merge(with: a.fine.objectWillChange).sink { [weak self] _ in self?.scheduleState(0) })
        subscriptions.append(pair.objectWillChange.merge(with: pair.auto.objectWillChange).sink { [weak self] _ in self?.scheduleDecks() })
        applyPhones()
        subscriptions.append(pair.$b.sink { [weak self] b in
            self?.bSubscription = b.map { b in b.objectWillChange.merge(with: b.fine.objectWillChange).sink { [weak self] _ in self?.scheduleState(1) } }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.pair.pump() })
        // ● REC (`Recordings.swift`): records the common output (both decks), with deck A's name.
        Recorder.shared.attach(host) { [weak self] in self?.decks[0].title ?? "" }
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            onMeters?(RemoteAdapter.meters(session))
        })
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if host == nil { onStatus?(.failed("there is no audio output")); then?(false); return }
            LocalStore.whenReady { [weak self] in
                if let file { self?.adopt(file, title: sessionName); then?(true) } else { self?.open(sessionName, deck: 0, then: then) }
            }
        }
    }

    /// Opens `name` on deck `deck`. `then(true)` runs once the session is in place (its
    /// clips may still be loading or downloading); `then(false)`, if it couldn't be opened.
    func open(_ name: String, deck d: Int, then: ((Bool) -> Void)? = nil) {
        if d == 1 { loadingB = name; deckMessage = nil; scheduleDecks() }
        trace("open", "open", ["name": name, "deck": d, "fromHub": HubLocal.load().sessions[name] != nil, "hubBusy": HubSync.shared.running])
        // From the hub: the session opens as soon as it is up to date (a few KB) and its missing samples
        // download afterwards, scene 1's first; each clip loads as soon as it arrives.
        guard HubLocal.load().sessions[name] != nil, HubConfig.api() != nil else { return openNow(name, deck: d, then: then) }
        // Already on the device with all its samples: opens at once, without waiting for the hub
        // (before, it waited for the running sync to finish and to ask about it: 20 s
        // with nothing happening on screen). The normal pass updates it if it changes on the hub.
        if Self.completeHere(name) { return openNow(name, deck: d, then: then) }
        status(d, .connecting("\(Device.name) — asking the hub for “\(name)”"))
        var opened = false
        Task { [weak self] in
            let r = await HubSync.shared.fetch(name, onSessionReady: {
                trace("open", "hub: session ready", ["name": name])
                DispatchQueue.main.async { opened = true; self?.openNow(name, deck: d, then: then) }
            }, onFile: { path in
                DispatchQueue.main.async { self?.hubFileArrived(path, session: name, deck: d) }
            })
            trace("open", "hub: end", ["name": name, "opened": opened, "error": r.error ?? "", "sessions": r.sessions])
            await MainActor.run {
                if !opened { self?.openNow(name, deck: d, then: then) }   // no network: with what there is
            }
        }
    }

    /// The session is in `Sesiones/` and all its samples are on the device.
    static func completeHere(_ name: String) -> Bool {
        guard let data = try? Data(contentsOf: LocalStore.sessionURL(name)),
              let raw = try? JSONDecoder().decode(SessionController.File.self, from: data) else { return false }
        let file = LocalStore.relocate(raw)
        return !file.slots.isEmpty && file.slots.allSatisfy { FileManager.default.fileExists(atPath: $0.path) && !LocalStore.needsDownload(URL(fileURLWithPath: $0.path)) }
    }

    /// The connection status is deck A's; B's shows in its grid.
    private func status(_ d: Int, _ st: PadModel.Status) {
        if d == 0 { onStatus?(st); return }
        switch st {
        case .connecting(let m): deckMessage = m.replacingOccurrences(of: "\(Device.name) — ", with: "")
        case .failed(let m): deckMessage = m; loadingB = nil
        default: deckMessage = nil
        }
        scheduleDecks()
    }

    private func hubFileArrived(_ path: String, session name: String, deck d: Int) {
        guard decks[d].title == name else { return }
        loadArrived(deck: d)
    }

    /// Loads pending hub clips whose sample is already on the device. It checks the disk and not
    /// just the arrival notice: a notice that arrives before the session opens is lost.
    private func loadArrived(deck d: Int) {
        guard let s = deckSession(d) else { return }
        let arrived = decks[d].hubPending.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !arrived.isEmpty else { return }
        decks[d].hubPending.removeAll { FileManager.default.fileExists(atPath: $0.path) }
        if decks[d].hubPending.isEmpty { s.scapes.prepares = true }
        for e in arrived {
            // With "sort by density", the column is reordered while its clips arrive and its
            // cell may already be taken: then it goes to the first free slot in the column.
            // If `restore` already loaded it (arrived between noting pending and restoring), no duplicate.
            let std = URL(fileURLWithPath: e.path).standardizedFileURL.path
            if (0..<SessionController.scenes).contains(where: {
                s.slot(SlotID(track: e.track, scene: $0)).path.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == std
            }) { continue }
            let scenes = [e.scene] + (0..<SessionController.scenes).filter { $0 != e.scene }
            guard let sc = scenes.first(where: { s.slot(SlotID(track: e.track, scene: $0)).status == .empty }) else {
                trace("hub", "column full: an arriving clip does not fit", ["path": e.path])
                continue
            }
            s.load(URL(fileURLWithPath: e.path), into: SlotID(track: e.track, scene: sc), kindOverride: e.kind, autoPitch: e.autoPitch ?? true)
        }
        scheduleState(d)
    }

    /// What is in the deck's grid plus what is still downloading from the hub.
    func fullSnapshot(_ d: Int) -> SessionController.File? {
        guard var file = deckSession(d)?.snapshot() else { return nil }
        let taken = Set(file.slots.map { SlotID(track: $0.track, scene: $0.scene) })
        file.slots += decks[d].hubPending.filter { !taken.contains(SlotID(track: $0.track, scene: $0.scene)) }
        // B plays at A's tempo and key: its session is saved with its own.
        if d == 1, let saved = decks[1].savedFile { file.bpm = saved.bpm; file.key = saved.key }
        return file
    }

    private func openNow(_ name: String, deck d: Int, then: ((Bool) -> Void)? = nil) {
        let url = LocalStore.sessionURL(name)
        // First the session and then its samples: what iOS left only in iCloud is downloaded.
        LocalStore.download([url], progress: { _, _ in }) { [weak self] ok in
            guard let self else { return }
            guard ok, let data = try? Data(contentsOf: url),
                  let raw = try? JSONDecoder().decode(SessionController.File.self, from: data) else {
                trace("error", "cannot open", ["name": name, "ok": ok, "exists": FileManager.default.fileExists(atPath: url.path),
                                                     "decode": (try? Data(contentsOf: url)).map { d in (try? JSONDecoder().decode(SessionController.File.self, from: d)) != nil } ?? false])
                status(d, .failed(ok ? "cannot open “\(name)”" : "“\(name)” is in iCloud and does not download: is there an internet connection?"))
                then?(false)
                return
            }
            let file = LocalStore.relocate(raw)
            let samples = Array(Set(file.slots.map { URL(fileURLWithPath: $0.path) }))
            LocalStore.download(samples, progress: { [weak self] got, total in
                self?.status(d, .connecting("\(Device.name) — downloading from iCloud \(got)/\(total) samples"))
            }) { [weak self] ok in
                guard let self else { return }
                if !ok {
                    let missing = samples.filter(LocalStore.needsDownload).count
                    status(d, .failed("\(missing) samples of “\(name)” are missing on the \(Device.name) and do not download from iCloud: is there an internet connection?"))
                    then?(false)
                    return
                }
                // What's missing is noted BEFORE restoring: a sample the hub finishes downloading
                // while restoring isn't loaded by `restore` nor reaches "pending" (a clip was lost).
                decks[d].hubPending = file.slots.filter { !FileManager.default.fileExists(atPath: $0.path) }
                trace("open", "restore", ["name": name, "slots": file.slots.count, "pending": decks[d].hubPending.count])
                restore(file, name: name, deck: d)
                loadArrived(deck: d)
                if let s = deckSession(d) {
                    // B uses the same library as A (indexing it twice is pointless).
                    if d == 1, let lib = deckA.suggest.library { s.suggest.library = lib } else { SuggestLocal.attach(s) }
                }
                status(d, .connected(Device.name))
                if d == 1 { loadingB = nil; scheduleDecks() }
                then?(true)
            }
        }
    }

    /// TOGETHER: the Mac's song as it has it now (its samples are already here).
    func adopt(_ file: SessionController.File, title: String) {
        decks[0].hubPending = []
        restore(file, name: title, deck: 0)
        // What's saved is the iPad's: if the Mac has it changed, it shows as edited.
        if let data = try? Data(contentsOf: LocalStore.sessionURL(title)),
           let saved = try? JSONDecoder().decode(SessionController.File.self, from: data) {
            decks[0].savedFile = LocalStore.relocate(saved).normalized()
        }
        SuggestLocal.attach(deckA)
        status(0, .connected(Device.name))
        trace("juntos", "Mac’s song opened", ["title": title, "slots": file.slots.count])
    }

    /// TOGETHER: silent while the Mac plays (in tests, always).
    func setSilent(_ on: Bool) { host?.setSilent(on || muted) }

    private func restore(_ file: SessionController.File, name: String, deck d: Int) {
        let s: SessionController
        if d == 1 {
            s = pair.loadB(file)
        } else {
            s = deckA
            s.stopAll()
            for t in 0..<SessionController.tracks {
                for sc in 0..<SessionController.scenes where s.slot(SlotID(track: t, scene: sc)).status != .empty {
                    s.clear(SlotID(track: t, scene: sc))
                }
            }
            s.restore(file)
            pair.setHomeKeyA(MusicalKey.parse(file.key) ?? s.key)
        }
        // LANDSCAPES of this session, saved on the iPad (Application Support/LoopGrid/Paisajes).
        // A song without landscapes gets its ready-made ones, once every clip has arrived from the hub.
        s.scapes.prepares = decks[d].hubPending.isEmpty
        s.scapes.open(name)
        decks[d].title = name
        decks[d].savedFile = file.normalized()
        scheduleState(d)
        scheduleDecks()
    }

    func dirty(_ d: Int) -> Bool {
        guard let saved = decks[d].savedFile, let now = fullSnapshot(d) else { return false }
        return now.normalized() != saved
    }

    func scheduleState(_ d: Int) {
        guard !pendingState[d] else { return }
        pendingState[d] = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pendingState[d] = false
            emitState(d)
        }
    }

    private func state(_ d: Int) -> RemoteState? {
        guard let s = deckSession(d), d == 0 || !decks[1].title.isEmpty else { return nil }
        return RemoteAdapter.state(s, title: decks[d].title, dirty: dirty(d), sessions: LocalStore.sessionNames)
    }

    private func emitState(_ d: Int) {
        if d == visible {
            if let st = state(d) { onState?(st) }
        } else {
            onOtherState?(state(d))
        }
    }

    func scheduleDecks() {
        guard !pendingDecks else { return }
        pendingDecks = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pendingDecks = false
            onDecks?(decksInfo)
        }
    }

    /// Changes the visible deck: both states go out right away, so the interface doesn't flicker.
    func setVisible(_ d: Int) {
        let v = d == 1 && pair.b != nil && !decks[1].title.isEmpty ? 1 : 0
        guard v != visible else { return }
        visible = v
        trace("ui", "deck in view", ["deck": v == 0 ? "A" : "B"])
        emitState(0)
        emitState(1)
        onMeters?(RemoteAdapter.meters(session))
        onDecks?(decksInfo)
    }

    func send(_ command: RemoteCommand) { send(command, deck: visible) }

    /// A command from the interface for deck `d`. What belongs to both (start, stop, tempo)
    /// goes through A, which rules.
    func send(_ command: RemoteCommand, deck d: Int) {
        guard let s = deckSession(d) else { return }
        switch command {
        case .stopAll:
            pair.stopBoth()
            return
        case .setBpm where d == 1:
            RemoteAdapter.apply(command, to: deckA)
            return
        case .launch, .launchScene, .play:
            // With everything stopped, a launch on B starts the common transport (`DeckBus`).
            followBeforeLaunch(command)
        default:
            break
        }
        guard !RemoteAdapter.apply(command, to: s) else { return }
        switch command {
        case .openSession(let name):
            if dirty(d) { save(d) }
            open(name, deck: d)
        case .saveSession:
            save(d)
        default:
            break
        }
    }

    /// Saved on the iPad without overwriting: with the next _vN (`HubLocal.saveName`), and uploaded to the
    /// hub as soon as possible (`ipad/sesiones/`, or `mashups/` if it's a mashup).
    @discardableResult
    func save(_ d: Int) -> String? {
        guard let file = fullSnapshot(d) else { return nil }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(file) else { return nil }
        let name = HubLocal.saveName(for: decks[d].title)
        guard (try? data.write(to: LocalStore.sessionURL(name))) != nil else { return nil }
        HubLocal.markMade(name)
        MashupColumns.carryOver(from: decks[d].title, to: name)   // a saved mashup keeps going to mashups/
        decks[d].title = name
        decks[d].savedFile = file.normalized()
        scheduleState(d)
        scheduleDecks()
        HubSync.shared.uploadSoon()
        return name
    }

    func stop() {
        Recorder.shared.detach(host)   // what was recorded is saved before turning off the audio
        previewStore?.stop()
        stopFollow()
        deckA.scapes.flush()
        pair.b?.scapes.flush()
        timers.forEach { $0.invalidate() }
        pair.stopBoth()
        host?.engine.stop()
    }
}
