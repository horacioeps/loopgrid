import Combine
import CryptoKit
import Foundation
import LoopGridCore
import LoopGridRemote

/// Modo Autónomo: lo copiado del Mac vive en Autónomo/, en iCloud Drive (carpeta «LoopGrid»)
/// si la cuenta lo permite, y si no en Documentos del iPad.
///
/// - Sesiones/<nombre>.json: las sesiones del Mac con las rutas cambiadas a las del iPad.
/// - Samples/<nombre> [<huella>].<ext>: un fichero por sample, con nombre fijo por ruta del Mac.
/// - copiados.json: ruta del Mac → tamaño y fecha de la copia, para no volver a bajar lo que ya está.
///
/// En iCloud, iOS puede quitar del iPad los samples que no se usan cuando falta sitio; al abrir
/// una sesión se bajan otra vez (`download`). Mientras suena todo está en memoria.
enum LocalStore {
    static let containerID = "iCloud.io.github.horacioeps.loopgrid.pad"

    static var localRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Autónomo", isDirectory: true)
    }
    /// Cambia a la carpeta de iCloud cuando `setUp` la encuentra.
    private(set) static var root = localRoot
    private(set) static var inCloud = false
    private(set) static var isReady = false
    private static var waiting: [() -> Void] = []

    static var sessionsDir: URL { root.appendingPathComponent("Sesiones", isDirectory: true) }
    static var samplesDir: URL { root.appendingPathComponent("Samples", isDirectory: true) }
    /// Bancos de la página PADS, copiados del Mac tal cual: Kits/<banco>/kit.json y sus samples.
    static var kitsDir: URL { root.appendingPathComponent("Kits", isDirectory: true) }

    /// Dónde va en el iPad un fichero del Mac: los de un banco, a su carpeta del banco (el
    /// kit.json los nombra por su nombre); los demás, a Samples con su huella.
    static func destination(forMacPath macPath: String) -> URL {
        if let r = macPath.range(of: "/LoopGrid/Kits/") {
            return kitsDir.appendingPathComponent(String(macPath[r.upperBound...]))
        }
        return localURL(forMacPath: macPath)
    }
    static var indexURL: URL { root.appendingPathComponent("copiados.json") }

    /// Busca iCloud fuera del hilo principal (la primera vez puede tardar), pasa allí lo que
    /// hubiera en Documentos y avisa en el principal.
    static func setUp(_ done: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let cloud = FileManager.default.url(forUbiquityContainerIdentifier: containerID)?
                .appendingPathComponent("Documents", isDirectory: true)
                .appendingPathComponent("Autónomo", isDirectory: true)
            if let cloud { migrate(to: cloud) }
            DispatchQueue.main.async {
                if let cloud { root = cloud; inCloud = true }
                DrumKits.directory = kitsDir
                trace("store", "almacén del modo Autónomo", ["root": root.path, "icloud": inCloud])
                prepare()
                isReady = true
                waiting.forEach { $0() }
                waiting = []
                done()
            }
        }
    }

    /// Lo que pida el almacén espera a que `setUp` haya decidido dónde está.
    static func whenReady(_ block: @escaping () -> Void) {
        if isReady { block() } else { waiting.append(block) }
    }

    /// Documentos/Autónomo → iCloud, moviendo (no copiando) fichero a fichero. Lo que ya está
    /// en iCloud con el mismo nombre se queda y se borra la copia local.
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
                trace("error", "no se pudo pasar a iCloud", ["file": rel, "error": "\(error)"])
            }
        }
        if failed == 0 { try? fm.removeItem(at: localRoot) }
        trace("store", "Autónomo pasado a iCloud", ["moved": moved, "failed": failed])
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

    /// Dónde va en el iPad el sample que en el Mac está en `macPath`.
    static func localURL(forMacPath macPath: String) -> URL {
        let digest = SHA256.hash(data: Data(macPath.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let name = URL(fileURLWithPath: macPath).deletingPathExtension().lastPathComponent
        let ext = URL(fileURLWithPath: macPath).pathExtension
        // El nombre original delante: el análisis lee el BPM y la tonalidad del nombre.
        return samplesDir.appendingPathComponent("\(name) [\(digest)]").appendingPathExtension(ext)
    }

    /// El aviso de iCloud que deja iOS cuando quita un fichero del iPad (sistemas antiguos).
    static func placeholder(_ url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// Está, en el iPad o solo en iCloud.
    static func isPresent(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: placeholder(url).path)
    }

    /// Está en iCloud pero no en el iPad: hay que bajarlo antes de leerlo.
    static func needsDownload(_ url: URL) -> Bool {
        guard inCloud else { return false }
        if FileManager.default.fileExists(atPath: placeholder(url).path) { return true }
        guard let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              v.isUbiquitousItem == true else { return false }
        return v.ubiquitousItemDownloadingStatus != .current
    }

    /// Una sesión guardada con otra carpeta (Documentos, o iCloud en otra instalación): cada
    /// sample se busca por su nombre en la carpeta de samples de ahora.
    static func relocate(_ file: SessionController.File) -> SessionController.File {
        var file = file
        file.slots = file.slots.map { e in
            var e = e
            let here = samplesDir.appendingPathComponent(URL(fileURLWithPath: e.path).lastPathComponent)
            if e.path != here.path, isPresent(here) { e.path = here.path }
            return e
        }
        return file
    }

    /// Pide a iCloud lo que falte y espera, contando ficheros. Falla si en 30 s no baja nada.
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
            // «.Nombre.json.icloud»: sesión que iOS ha dejado solo en iCloud.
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

/// Copia del Mac al iPad: pide la lista, baja trozo a trozo lo que falta o ha cambiado y
/// escribe las sesiones con rutas del iPad. Con el Mac apagado, lo copiado sigue sirviendo.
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

    /// El enlace ya está abierto (el del modo Mando o el del cable).
    func start() {
        LocalStore.prepare()
        // El enlace puede llevar también el Launch Control y JUNTOS: siguen llegando a quien los espera.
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
            self?.fail("el Mac no contesta")
        }
    }

    private func handle(_ msg: RemoteMessage) {
        switch msg {
        case .syncManifest(let m):
            manifest = m
            queue = m.files.filter { f in
                // Fecha con margen: lo bajado del hub trae la del Mac leída por Python.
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
        // Se escribe aparte y se mueve al final: un corte a medias no deja un sample roto, ni
        // sube a iCloud un trozo.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("parciales", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let partial = tmp.appendingPathComponent(url.lastPathComponent).appendingPathExtension("parcial")
        try? FileManager.default.removeItem(at: partial)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: partial.path) else { fail("no se puede escribir \(url.lastPathComponent)"); return }
        current = (f, handle, partial, 0)
        progress.file = URL(fileURLWithPath: f.path).lastPathComponent
        link.send(.command(.fetchFile(path: f.path, offset: 0)))
    }

    private func finish() {
        timeout?.invalidate()
        var written = 0
        for s in manifest?.sessions ?? [] {
            guard var file = try? JSONDecoder().decode(SessionController.File.self, from: Data(s.json.utf8)) else { continue }
            file.slots = file.slots.map { e in
                var e = e
                e.path = LocalStore.localURL(forMacPath: e.path).path
                return e
            }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(file), (try? data.write(to: LocalStore.sessionURL(s.name))) != nil { written += 1 }
        }
        // Los bancos: su kit.json ya nombra los samples por su nombre dentro de la carpeta.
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

/// El motor de LoopGrid corriendo en el iPad. Habla con la interfaz igual que el Mac en
/// modo Mando: estado completo cuando cambia y medidores 15 veces por segundo.
///
/// Dos platos (`Decks.swift`, `DeckEngine.swift`): el A es la sesión de siempre; el B, otro tema
/// sonando a la vez al tempo y en compás con el A. La interfaz ve y maneja el plato a la vista
/// (`visible`): `session`, `onState` y las órdenes son las de ese plato.
final class LocalEngine: PadEngine {
    var onState: ((RemoteState) -> Void)?
    var onMeters: ((RemoteMeters) -> Void)?
    var onStatus: ((PadModel.Status) -> Void)?
    var onLatency: ((Double) -> Void)?
    /// El estado del plato que no está a la vista (nil: el B está vacío), para la otra parrilla.
    var onOtherState: ((RemoteState?) -> Void)?
    /// Lo de los dos platos: temas, crossfader, tonalidad, carga del B.
    var onDecks: ((DecksInfo) -> Void)?

    private let host: AudioHost?
    /// Prueba sin sonido (`-open`, autotest).
    private let muted: Bool
    let pair: DeckPair
    /// Plato A: manda en el tempo, la fase y el transporte.
    var deckA: SessionController { pair.a }
    /// 0 = A, 1 = B (solo si el B tiene tema).
    private(set) var visible = 0
    /// La sesión del plato a la vista: a ella van las órdenes de la interfaz.
    var session: SessionController { visible == 1 ? (pair.b ?? pair.a) : pair.a }
    func deckSession(_ d: Int) -> SessionController? { d == 1 ? pair.b : pair.a }

    struct Deck {
        var title = ""
        var savedFile: SessionController.File?
        /// Casillas cuyo sample aún está bajando del hub: cuentan al guardar.
        var hubPending: [SessionController.File.SlotEntry] = []
    }
    var decks = [Deck(), Deck()]
    /// Tema que está abriéndose en el B, y lo que pasa mientras (sale en la parrilla del B).
    var loadingB: String?
    var deckMessage: String?
    private var timers: [Timer] = []
    private var subscriptions: [AnyCancellable] = []
    private var bSubscription: AnyCancellable?
    private var pendingState = [false, false]
    private var pendingDecks = false
    /// Preescucha de la búsqueda y del mapa por columna (`LibraryViews.swift`).
    private var previewStore: ClipPreview?
    var preview: ClipPreview? {
        if previewStore == nil, let host { previewStore = ClipPreview(engine: host.engine) }
        return previewStore
    }
    /// SEGUIR: micro y acople, si están encendidos (`FollowViews.swift`).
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
        subscriptions.append(a.objectWillChange.sink { [weak self] _ in self?.scheduleState(0) })
        subscriptions.append(pair.objectWillChange.sink { [weak self] _ in self?.scheduleDecks() })
        subscriptions.append(pair.$b.sink { [weak self] b in
            self?.bSubscription = b?.objectWillChange.sink { [weak self] _ in self?.scheduleState(1) }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.pair.pump() })
        // ● REC (`Recordings.swift`): graba la salida común (los dos platos), con el nombre del plato A.
        Recorder.shared.attach(host) { [weak self] in self?.decks[0].title ?? "" }
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            onMeters?(RemoteAdapter.meters(session))
        })
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if host == nil { onStatus?(.failed("no hay salida de audio")); then?(false); return }
            LocalStore.whenReady { [weak self] in
                if let file { self?.adopt(file, title: sessionName); then?(true) } else { self?.open(sessionName, deck: 0, then: then) }
            }
        }
    }

    /// Abre `name` en el plato `deck`. `then(true)` corre cuando la sesión ya está puesta (sus
    /// clips pueden seguir cargando o bajando); `then(false)`, si no se pudo abrir.
    func open(_ name: String, deck d: Int, then: ((Bool) -> Void)? = nil) {
        if d == 1 { loadingB = name; deckMessage = nil; scheduleDecks() }
        trace("open", "abrir", ["name": name, "deck": d, "fromHub": HubLocal.load().sessions[name] != nil, "hubBusy": HubSync.shared.running])
        // Del hub: la sesión se abre en cuanto está al día (unos KB) y sus samples que falten
        // bajan después, primero los de la escena 1; cada clip se carga en cuanto llega.
        guard HubLocal.load().sessions[name] != nil, HubConfig.api() != nil else { return openNow(name, deck: d, then: then) }
        // Ya está en el aparato con todos sus samples: se abre al momento, sin esperar al hub
        // (antes esperaba a que acabara la sincronización en curso y a preguntar por ella: 20 s
        // sin que pasara nada en pantalla). La pasada normal la pone al día si cambia en el hub.
        if Self.completeHere(name) { return openNow(name, deck: d, then: then) }
        status(d, .connecting("\(Device.name) — preguntando al hub por «\(name)»"))
        var opened = false
        Task { [weak self] in
            let r = await HubSync.shared.fetch(name, onSessionReady: {
                trace("open", "hub: sesión lista", ["name": name])
                DispatchQueue.main.async { opened = true; self?.openNow(name, deck: d, then: then) }
            }, onFile: { path in
                DispatchQueue.main.async { self?.hubFileArrived(path, session: name, deck: d) }
            })
            trace("open", "hub: fin", ["name": name, "opened": opened, "error": r.error ?? "", "sessions": r.sessions])
            await MainActor.run {
                if !opened { self?.openNow(name, deck: d, then: then) }   // sin red: con lo que haya
            }
        }
    }

    /// La sesión está en `Sesiones/` y todos sus samples, en el aparato.
    static func completeHere(_ name: String) -> Bool {
        guard let data = try? Data(contentsOf: LocalStore.sessionURL(name)),
              let raw = try? JSONDecoder().decode(SessionController.File.self, from: data) else { return false }
        let file = LocalStore.relocate(raw)
        return !file.slots.isEmpty && file.slots.allSatisfy { FileManager.default.fileExists(atPath: $0.path) && !LocalStore.needsDownload(URL(fileURLWithPath: $0.path)) }
    }

    /// El estado de la conexión es el del plato A; lo del B sale en su parrilla.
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

    /// Carga los clips pendientes del hub cuyo sample ya está en el aparato. Mira el disco y no
    /// solo el aviso de llegada: un aviso que llega antes de abrir la sesión se pierde.
    private func loadArrived(deck d: Int) {
        guard let s = deckSession(d) else { return }
        let arrived = decks[d].hubPending.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !arrived.isEmpty else { return }
        decks[d].hubPending.removeAll { FileManager.default.fileExists(atPath: $0.path) }
        for e in arrived {
            // Con «ordenar por densidad», la columna se reordena mientras llegan sus clips y su
            // casilla puede estar ya ocupada: entonces va al primer hueco libre de la columna.
            // Si `restore` ya lo cargó (llegó justo entre apuntar lo pendiente y restaurar), no se duplica.
            let std = URL(fileURLWithPath: e.path).standardizedFileURL.path
            if (0..<SessionController.scenes).contains(where: {
                s.slot(SlotID(track: e.track, scene: $0)).path.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == std
            }) { continue }
            let scenes = [e.scene] + (0..<SessionController.scenes).filter { $0 != e.scene }
            guard let sc = scenes.first(where: { s.slot(SlotID(track: e.track, scene: $0)).status == .empty }) else {
                trace("hub", "columna llena: no cabe un clip que llega", ["path": e.path])
                continue
            }
            s.load(URL(fileURLWithPath: e.path), into: SlotID(track: e.track, scene: sc), kindOverride: e.kind, autoPitch: e.autoPitch ?? true)
        }
        scheduleState(d)
    }

    /// Lo que hay en la parrilla del plato más lo que aún baja del hub.
    func fullSnapshot(_ d: Int) -> SessionController.File? {
        guard var file = deckSession(d)?.snapshot() else { return nil }
        let taken = Set(file.slots.map { SlotID(track: $0.track, scene: $0.scene) })
        file.slots += decks[d].hubPending.filter { !taken.contains(SlotID(track: $0.track, scene: $0.scene)) }
        // El B suena al tempo y en la tonalidad del A: su sesión se guarda con los suyos.
        if d == 1, let saved = decks[1].savedFile { file.bpm = saved.bpm; file.key = saved.key }
        return file
    }

    private func openNow(_ name: String, deck d: Int, then: ((Bool) -> Void)? = nil) {
        let url = LocalStore.sessionURL(name)
        // Primero la sesión y luego sus samples: lo que iOS haya dejado solo en iCloud se baja.
        LocalStore.download([url], progress: { _, _ in }) { [weak self] ok in
            guard let self else { return }
            guard ok, let data = try? Data(contentsOf: url),
                  let raw = try? JSONDecoder().decode(SessionController.File.self, from: data) else {
                trace("error", "no se puede abrir", ["name": name, "ok": ok, "exists": FileManager.default.fileExists(atPath: url.path),
                                                     "decode": (try? Data(contentsOf: url)).map { d in (try? JSONDecoder().decode(SessionController.File.self, from: d)) != nil } ?? false])
                status(d, .failed(ok ? "no se puede abrir «\(name)»" : "«\(name)» está en iCloud y no baja: ¿hay internet?"))
                then?(false)
                return
            }
            let file = LocalStore.relocate(raw)
            let samples = Array(Set(file.slots.map { URL(fileURLWithPath: $0.path) }))
            LocalStore.download(samples, progress: { [weak self] got, total in
                self?.status(d, .connecting("\(Device.name) — bajando de iCloud \(got)/\(total) samples"))
            }) { [weak self] ok in
                guard let self else { return }
                if !ok {
                    let missing = samples.filter(LocalStore.needsDownload).count
                    status(d, .failed("faltan \(missing) samples de «\(name)» en el \(Device.name) y no bajan de iCloud: ¿hay internet?"))
                    then?(false)
                    return
                }
                // Lo que falta se apunta ANTES de restaurar: un sample que el hub termine de bajar
                // mientras se restaura no lo carga `restore` ni llega a «pendiente» (se perdía un clip).
                decks[d].hubPending = file.slots.filter { !FileManager.default.fileExists(atPath: $0.path) }
                trace("open", "restaurar", ["name": name, "slots": file.slots.count, "pending": decks[d].hubPending.count])
                restore(file, name: name, deck: d)
                loadArrived(deck: d)
                if let s = deckSession(d) {
                    // El B usa la misma librería que el A (indexarla dos veces no sirve de nada).
                    if d == 1, let lib = deckA.suggest.library { s.suggest.library = lib } else { SuggestLocal.attach(s) }
                }
                status(d, .connected(Device.name))
                if d == 1 { loadingB = nil; scheduleDecks() }
                then?(true)
            }
        }
    }

    /// JUNTOS: el tema del Mac tal como lo tiene ahora (sus samples ya están aquí).
    func adopt(_ file: SessionController.File, title: String) {
        decks[0].hubPending = []
        restore(file, name: title, deck: 0)
        // Lo guardado es lo del iPad: si el Mac lo tiene cambiado, sale como editado.
        if let data = try? Data(contentsOf: LocalStore.sessionURL(title)),
           let saved = try? JSONDecoder().decode(SessionController.File.self, from: data) {
            decks[0].savedFile = LocalStore.relocate(saved).normalized()
        }
        SuggestLocal.attach(deckA)
        status(0, .connected(Device.name))
        trace("juntos", "tema del Mac abierto", ["title": title, "slots": file.slots.count])
    }

    /// JUNTOS: callado mientras suena el Mac (en las pruebas, siempre).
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
        // PAISAJES de esta sesión, guardados en el iPad (Application Support/LoopGrid/Paisajes).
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

    /// Cambia el plato a la vista: el estado de los dos sale ya, para que la interfaz no parpadee.
    func setVisible(_ d: Int) {
        let v = d == 1 && pair.b != nil && !decks[1].title.isEmpty ? 1 : 0
        guard v != visible else { return }
        visible = v
        trace("ui", "plato a la vista", ["deck": v == 0 ? "A" : "B"])
        emitState(0)
        emitState(1)
        onMeters?(RemoteAdapter.meters(session))
        onDecks?(decksInfo)
    }

    func send(_ command: RemoteCommand) { send(command, deck: visible) }

    /// Una orden de la interfaz para el plato `d`. Lo que es de los dos (arrancar, parar, tempo)
    /// pasa por el A, que manda.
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
            // Con todo parado, lo lanzado en el B arranca el transporte común (`DeckBus`).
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

    /// Se guarda en el iPad sin pisar: con la siguiente _vN (`HubLocal.saveName`), y sube al
    /// hub en cuanto se pueda (`ipad/sesiones/`, o `mashups/` si es un mashup).
    @discardableResult
    func save(_ d: Int) -> String? {
        guard let file = fullSnapshot(d) else { return nil }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(file) else { return nil }
        let name = HubLocal.saveName(for: decks[d].title)
        guard (try? data.write(to: LocalStore.sessionURL(name))) != nil else { return nil }
        HubLocal.markMade(name)
        MashupColumns.carryOver(from: decks[d].title, to: name)   // un mashup guardado sigue yendo a mashups/
        decks[d].title = name
        decks[d].savedFile = file.normalized()
        scheduleState(d)
        scheduleDecks()
        HubSync.shared.uploadSoon()
        return name
    }

    func stop() {
        Recorder.shared.detach(host)   // lo grabado se guarda antes de apagar el audio
        previewStore?.stop()
        stopFollow()
        deckA.scapes.flush()
        pair.b?.scapes.flush()
        timers.forEach { $0.invalidate() }
        pair.stopBoth()
        host?.engine.stop()
    }
}
