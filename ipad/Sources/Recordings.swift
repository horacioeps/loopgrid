import AVFoundation
import Foundation
import LoopGridCore

/// RECORD (Standalone mode): the ● REC button in the bar records to WAV what goes out on the master,
/// exactly as it sounds (effects and limiter included), at 24 bits and the session's sample rate.
///
/// - While recording, the file goes to tmp/grabando/: so iCloud doesn't upload half a file.
/// - On stop it moves to Grabaciones/«<sesión> AAAA-MM-DD HHMM.wav», inside `LocalStore.root`
///   (visible in the Files app, under LoopGrid Pad or iCloud Drive › LoopGrid).
/// - It is noted in hub.json (`recordings`, "" = still to upload) and uploads to the hub in the background to
///   grabaciones/<aparato>/<nombre>.wav. With no network it stays noted and uploads at the next
///   sync (`HubWorker.uploadRecordings`).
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
        /// Hub path if already uploaded.
        var uploadedAs: String?
    }

    /// A recording's hub path, without the _vN that a name clash may add.
    static func hubPath(_ name: String) -> String {
        "grabaciones/\(Device.name)/\(name)".precomposedStringWithCanonicalMapping
    }

    /// «<sesión> AAAA-MM-DD HHMM.wav», with _v2, _v3… if there is another that minute (here or uploaded).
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

    /// Duration and RMS level (0…1) of a WAV, reading it in chunks.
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

    /// Those in Grabaciones/, newest first.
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

    /// Deletes the iPad's copy; the hub's stays. If it hadn't uploaded yet, it never will.
    static func delete(_ name: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        HubLocal.update { idx in
            if idx.recordings[name] == "" { idx.recordings[name] = nil }
        }
        trace("rec", "recording deleted from the device", ["name": name])
    }

    /// What was left in tmp/grabando/ from a cut-off recording (the app closed while recording): to
    /// Grabaciones/, like the rest, with the WAV header sizes filled in by hand (AVAudioFile
    /// only writes them on close; without them the file looks empty).
    static func rescue() {
        let fm = FileManager.default
        let left = (try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)) ?? []
        for url in left where url.pathExtension == "wav" {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            fixWavSizes(url)
            guard !fm.fileExists(atPath: dest.path), (try? fm.moveItem(at: url, to: dest)) != nil else { continue }
            HubLocal.update { $0.recordings[url.lastPathComponent] = "" }
            trace("rec", "interrupted recording recovered", ["name": url.lastPathComponent])
        }
    }
}

extension Recordings {
    /// RIFF and "data" with the file's real size. Only touches a WAV (RIFF/WAVE) with a "data" chunk.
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

/// State of the ● REC button. One recording at a time; the Standalone engine drives it.
final class Recorder: ObservableObject {
    static let shared = Recorder()

    @Published private(set) var startedAt: Date?
    @Published var showList = false
    /// Goes up when the list changes (new recording, deletion, upload).
    @Published private(set) var revision = 0
    @Published var message: String?

    private weak var host: AudioHost?
    private var title: () -> String = { "" }
    private var current: (temp: URL, name: String)?

    var isRecording: Bool { startedAt != nil }

    private init() {
        // After each sync some ✓ may have changed.
        NotificationCenter.default.addObserver(forName: Recorder.changed, object: nil, queue: .main) { [weak self] _ in
            self?.revision += 1
        }
    }

    static let changed = Notification.Name("LoopGridRecordingsChanged")

    /// The Standalone engine at startup.
    func attach(_ host: AudioHost?, title: @escaping () -> String) {
        if isRecording { stop() }
        self.host = host
        self.title = title
        LocalStore.whenReady { if !self.isRecording { Recordings.rescue() } }
    }

    /// The engine goes away (another session, Close): what was recorded is saved.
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
        guard let host else { message = "There is no audio to record"; return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: Recordings.tempDir, withIntermediateDirectories: true)
        let name = Recordings.newName(session: title())
        let temp = Recordings.tempDir.appendingPathComponent(name)
        do {
            try host.startRecording(to: temp, bitDepth: 24)
        } catch {
            message = "Cannot record: \(error.localizedDescription)"
            trace("error", "could not start recording", ["error": "\(error)"])
            return false
        }
        current = (temp, name)
        startedAt = Date()
        message = nil
        return true
    }

    /// Stops, saves to Grabaciones/ and leaves the hub upload running. Returns the file.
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
            message = "Could not save the recording: \(error.localizedDescription)"
            trace("error", "could not save the recording", ["error": "\(error)"])
            return nil
        }
        HubLocal.update { $0.recordings[cur.name] = "" }
        let secs = (Recordings.measure(dest)?.seconds ?? 0)
        message = "Recorded “\(cur.name)” (\(Self.clock(secs)))" + (HubConfig.api() != nil ? "; uploading to the hub" : "")
        trace("rec", "recording saved", ["name": cur.name, "frames": frames, "seconds": secs])
        revision += 1
        // Tests only upload to a test hub (`-hub URL`), never to the real one.
        let testing = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-autotest") }
        if !testing || HubConfig.overrideURL != nil { HubSync.shared.uploadSoon() }
        return dest
    }

    /// "1:05", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
