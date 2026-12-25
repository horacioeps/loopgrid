import AVFoundation
import Foundation
import LoopGridCore

/// GRABAR (modo Autónomo): el botón ● REC de la barra graba a WAV lo que sale por el master,
/// tal como suena (efectos y limitador incluidos), a 24 bits y a la frecuencia de la sesión.
///
/// - Mientras graba, el fichero va a tmp/grabando/: así iCloud no sube un trozo a medias.
/// - Al parar pasa a Grabaciones/«<sesión> AAAA-MM-DD HHMM.wav», dentro de `LocalStore.root`
///   (se ve en la app Archivos, en LoopGrid Pad o en iCloud Drive › LoopGrid).
/// - Se apunta en hub.json (`recordings`, "" = falta subir) y sube al hub en segundo plano a
///   grabaciones/<aparato>/<nombre>.wav. Sin red se queda apuntada y sube en la siguiente
///   sincronización (`HubWorker.uploadRecordings`).
enum Recordings {
    static var dir: URL { LocalStore.root.appendingPathComponent("Grabaciones", isDirectory: true) }
    static var tempDir: URL { FileManager.default.temporaryDirectory.appendingPathComponent("grabando", isDirectory: true) }

    struct Item: Identifiable, Equatable {
        var id: String { name }
        var url: URL
        var name: String
        var date: Date
        var seconds: Double
        var bytes: Int
        /// Ruta del hub si ya subió.
        var uploadedAs: String?
    }

    /// La ruta del hub de una grabación, sin la _vN que añada un choque de nombres.
    static func hubPath(_ name: String) -> String {
        "grabaciones/\(Device.name)/\(name)".precomposedStringWithCanonicalMapping
    }

    /// «<sesión> AAAA-MM-DD HHMM.wav», con _v2, _v3… si ya hay otra ese minuto (aquí o subida).
    static func newName(session title: String, date: Date = Date()) -> String {
        var base = title.isEmpty ? "LoopGrid" : title
        for bad in ["/", ":", "\\"] { base = base.replacingOccurrences(of: bad, with: "-") }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        base += " " + f.string(from: date)
        let known = Set(HubLocal.load().recordings.keys)
        func taken(_ n: String) -> Bool {
            known.contains(n) || LocalStore.isPresent(dir.appendingPathComponent(n))
                || FileManager.default.fileExists(atPath: tempDir.appendingPathComponent(n).path)
        }
        var name = base + ".wav"
        var v = 1
        while taken(name) { v += 1; name = "\(base)_v\(v).wav" }
        return name
    }

    /// Duración y nivel RMS (0…1) de un WAV, leyéndolo a trozos.
    static func measure(_ url: URL, rms wantRMS: Bool = false) -> (seconds: Double, rms: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        let seconds = rate > 0 ? Double(file.length) / rate : 0
        guard wantRMS else { return (seconds, 0) }
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else { return (seconds, 0) }
        var sum = 0.0
        var count = 0
        while file.framePosition < file.length {
            guard (try? file.read(into: buf)) != nil, buf.frameLength > 0, let ch = buf.floatChannelData else { break }
            for c in 0..<Int(buf.format.channelCount) {
                for i in 0..<Int(buf.frameLength) { let x = Double(ch[c][i]); sum += x * x }
            }
            count += Int(buf.frameLength) * Int(buf.format.channelCount)
        }
        return (seconds, count > 0 ? (sum / Double(count)).squareRoot() : 0)
    }

    /// Las de Grabaciones/, la más nueva primero.
    static func list() -> [Item] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        let idx = HubLocal.load()
        return urls.filter { ["wav", "flac", "m4a", "caf"].contains($0.pathExtension.lowercased()) }.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let name = url.lastPathComponent
            let up = idx.recordings[name].flatMap { $0.isEmpty ? nil : (idx.recordingsAs[name] ?? hubPath(name)) }
            return Item(url: url, name: name, date: v?.creationDate ?? v?.contentModificationDate ?? .distantPast,
                        seconds: measure(url)?.seconds ?? 0, bytes: v?.fileSize ?? 0, uploadedAs: up)
        }
        .sorted { ($0.date, $0.name) > ($1.date, $1.name) }
    }

    /// Borra la copia del iPad; la del hub se queda. Si aún no había subido, ya no subirá.
    static func delete(_ name: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        HubLocal.update { idx in
            if idx.recordings[name] == "" { idx.recordings[name] = nil }
        }
        trace("rec", "grabación borrada del aparato", ["name": name])
    }

    /// Lo que quedó en tmp/grabando/ de una grabación cortada (la app se cerró grabando): a
    /// Grabaciones/, como las demás, con los tamaños de la cabecera WAV puestos a mano (AVAudioFile
    /// solo los escribe al cerrar; sin ellos el fichero parece vacío).
    static func rescue() {
        let fm = FileManager.default
        let left = (try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)) ?? []
        for url in left where url.pathExtension == "wav" {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            fixWavSizes(url)
            guard !fm.fileExists(atPath: dest.path), (try? fm.moveItem(at: url, to: dest)) != nil else { continue }
            HubLocal.update { $0.recordings[url.lastPathComponent] = "" }
            trace("rec", "grabación cortada rescatada", ["name": url.lastPathComponent])
        }
    }
}

extension Recordings {
    /// RIFF y «data» con el tamaño real del fichero. Solo toca un WAV (RIFF/WAVE) con chunk «data».
    static func fixWavSizes(_ url: URL) {
        guard let h = try? FileHandle(forUpdating: url) else { return }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size > 44, size < UInt64(UInt32.max) else { return }
        try? h.seek(toOffset: 0)
        guard let head = try? h.read(upToCount: 4096), head.count >= 12,
              head.prefix(4) == Data("RIFF".utf8), head[8..<12] == Data("WAVE".utf8) else { return }
        func le(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var pos = 12
        while pos + 8 <= head.count {
            let id = head[pos..<pos + 4]
            let len = head[pos + 4..<pos + 8].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
            if id == Data("data".utf8) {
                let dataLen = UInt32(size) - UInt32(pos + 8)
                try? h.seek(toOffset: UInt64(pos + 4)); try? h.write(contentsOf: le(dataLen))
                try? h.seek(toOffset: 4); try? h.write(contentsOf: le(UInt32(size) - 8))
                return
            }
            pos += 8 + Int(len) + Int(len & 1)
        }
    }
}

/// El estado del botón ● REC. Una grabación a la vez; la toca el motor del modo Autónomo.
final class Recorder: ObservableObject {
    static let shared = Recorder()

    @Published private(set) var startedAt: Date?
    @Published var showList = false
    /// Sube cuando cambia la lista (grabación nueva, borrada, subida).
    @Published private(set) var revision = 0
    @Published var message: String?

    private weak var host: AudioHost?
    private var title: () -> String = { "" }
    private var current: (temp: URL, name: String)?

    var isRecording: Bool { startedAt != nil }

    private init() {
        // Tras cada sincronización puede haber cambiado el ✓ de alguna.
        NotificationCenter.default.addObserver(forName: Recorder.changed, object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        }
    }

    static let changed = Notification.Name("LoopGridRecordingsChanged")

    /// El motor del modo Autónomo al arrancar.
    func attach(_ host: AudioHost?, title: @escaping () -> String) {
        if isRecording { stop() }
        self.host = host
        self.title = title
        LocalStore.whenReady { if !self.isRecording { Recordings.rescue() } }
    }

    /// El motor se va (otra sesión, Cerrar): lo grabado se guarda.
    func detach(_ host: AudioHost?) {
        guard host === self.host else { return }
        if isRecording { stop() }
        self.host = nil
    }

    func toggle() {
        if isRecording { stop() } else { start() }
    }

    @discardableResult
    func start() -> Bool {
        guard !isRecording else { return true }
        guard let host else { message = "No hay audio que grabar"; return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: Recordings.tempDir, withIntermediateDirectories: true)
        let name = Recordings.newName(session: title())
        let temp = Recordings.tempDir.appendingPathComponent(name)
        do {
            try host.startRecording(to: temp, bitDepth: 24)
        } catch {
            message = "No se puede grabar: \(error.localizedDescription)"
            trace("error", "no se pudo empezar a grabar", ["error": "\(error)"])
            return false
        }
        current = (temp, name)
        startedAt = Date()
        message = nil
        return true
    }

    /// Para, guarda en Grabaciones/ y deja la subida al hub en marcha. Devuelve el fichero.
    @discardableResult
    func stop() -> URL? {
        guard let cur = current else { startedAt = nil; return nil }
        let frames = host?.stopRecording() ?? 0
        current = nil
        startedAt = nil
        let fm = FileManager.default
        try? fm.createDirectory(at: Recordings.dir, withIntermediateDirectories: true)
        let dest = Recordings.dir.appendingPathComponent(cur.name)
        do {
            try fm.moveItem(at: cur.temp, to: dest)
        } catch {
            message = "No se pudo guardar la grabación: \(error.localizedDescription)"
            trace("error", "no se pudo guardar la grabación", ["error": "\(error)"])
            return nil
        }
        HubLocal.update { $0.recordings[cur.name] = "" }
        let secs = (Recordings.measure(dest)?.seconds ?? 0)
        message = "Grabado «\(cur.name)» (\(Self.clock(secs)))" + (HubConfig.api() != nil ? "; sube al hub" : "")
        trace("rec", "grabación guardada", ["name": cur.name, "frames": frames, "seconds": secs])
        revision += 1
        // Las pruebas solo suben a un hub de prueba (`-hub URL`), nunca al de verdad.
        let testing = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-autotest") }
        if !testing || HubConfig.overrideURL != nil { HubSync.shared.uploadSoon() }
        return dest
    }

    /// «1:05», «1:02:03».
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
