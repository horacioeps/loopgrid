import CryptoKit
import Foundation
import LoopGridCore
import Security

/// LoopGrid HUB on the VPS (`hub/loopgrid_hub.py`): Standalone mode downloads from it
/// sessions and samples over HTTPS and uploads the sessions saved on the iPad.
///
/// Where each thing ends up on the iPad (inside `LocalStore.root`):
/// - Sesiones/<nombre>.json: the hub ones (`sesiones/`, `ipad/sesiones/`, `mashups/`) with iPad
///   paths, like those copied from the Mac.
/// - A sample with a known path on the Mac (the hub session has it in `hub.origen`) goes
///   to the same place as if copied from the Mac (`LocalStore.localURL(forMacPath:)`), and is
///   noted in copiados.json: both sources share the file and neither downloads it twice.
/// - The rest, to Hub/<ruta del hub>. Hub/ also keeps the session as it arrives from the hub.
/// - hub.json: hub path → hash and local file; sessions made on the iPad and whether uploaded.
///
/// Downloads go in 8 MB chunks with Range to a partial file in Caches: if cut off, the
/// next sync carries on where it was. At the end the sha256 hash is checked.

// MARK: - Settings and Keychain

enum HubKeychain {
    private static let service = "io.github.horacioeps.loopgrid.hub"
    private static let account = "token"

    static func read() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        let s = String(decoding: data, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(token.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

enum HubConfig {
    static let defaultURL = "https://hub.example.com"
    /// Tests: `-hub URL -hubtoken T` (not saved) or whatever the autotest sets.
    static var overrideURL: String? = UserDefaults.standard.string(forKey: "hub")
    static var overrideToken: String? = UserDefaults.standard.string(forKey: "hubtoken")

    static var urlString: String {
        get { overrideURL ?? UserDefaults.standard.string(forKey: "hubURL") ?? defaultURL }
        set { UserDefaults.standard.set(newValue, forKey: "hubURL") }
    }
    static var token: String? { overrideToken ?? HubKeychain.read() }
    static var host: String { URL(string: urlString)?.host ?? urlString }

    static func api() -> HubAPI? {
        guard let token, let url = URL(string: urlString), url.scheme == "https" || url.scheme == "http" else { return nil }
        return HubAPI(base: url, token: token)
    }

    /// Also download what no session uses (the whole library, a few GB).
    static var wholeLibrary: Bool {
        get { UserDefaults.standard.bool(forKey: "hubWholeLibrary") }
        set { UserDefaults.standard.set(newValue, forKey: "hubWholeLibrary") }
    }
}

// MARK: - The API

struct HubFile: Codable, Equatable {
    struct Variant: Codable, Equatable {
        var size: Int
        var sha256: String
    }
    var path: String
    var size: Int
    var sha256: String
    var modified: Double
    /// Identical (lossless) FLAC copy served by the hub at /v1/flac/: downloads almost twice as fast.
    var flac: Variant?
}

struct HubError: LocalizedError {
    var errorDescription: String?
    var status = 0
    init(_ why: String, status: Int = 0) { errorDescription = why; self.status = status }
}

struct HubAPI {
    let base: URL
    let token: String
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 3600
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    /// The hub path, letter by letter in NFC and with odd characters escaped.
    static func encode(_ rel: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#[]%;")
        return rel.precomposedStringWithCanonicalMapping.addingPercentEncoding(withAllowedCharacters: allowed) ?? rel
    }

    func request(_ path: String, method: String = "GET") -> URLRequest {
        var s = base.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        var r = URLRequest(url: URL(string: s + path)!)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return r
    }

    private func check(_ resp: URLResponse, _ data: Data, ok: Set<Int>) throws -> Int {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw HubError("the token is not valid", status: 401) }
        guard ok.contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw HubError("the hub answers \(code)\(msg.map { ": \($0)" } ?? "")", status: code)
        }
        return code
    }

    struct Health: Decodable {
        var ok: Bool
        var files: Int
        var bytes: Int
        var device: String?
    }

    func health() async throws -> Health {
        let (data, resp) = try await Self.session.data(for: request("/v1/health"))
        _ = try check(resp, data, ok: [200])
        return try JSONDecoder().decode(Health.self, from: data)
    }

    func manifest() async throws -> [String: HubFile] {
        struct M: Decodable { var files: [HubFile] }
        var r = request("/v1/manifest")
        r.timeoutInterval = 600 // the first time the hub computes hashes
        let (data, resp) = try await Self.session.data(for: r)
        _ = try check(resp, data, ok: [200])
        let files = try JSONDecoder().decode(M.self, from: data).files
        return Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func data(_ rel: String) async throws -> Data {
        let (data, resp) = try await Self.session.data(for: request("/v1/file/" + Self.encode(rel)))
        _ = try check(resp, data, ok: [200])
        return data
    }

    /// Bytes [from, to] of a file (or of its FLAC copy).
    func range(_ rel: String, flac: Bool = false, from: Int, to: Int) async throws -> Data {
        var r = request((flac ? "/v1/flac/" : "/v1/file/") + Self.encode(rel))
        r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        let (data, resp) = try await Self.session.data(for: r)
        let code = try check(resp, data, ok: [200, 206])
        if code == 200 { // no range: fine if requested from the start
            guard from == 0 else { throw HubError("the hub does not support Range") }
            return data.prefix(to + 1)
        }
        return data
    }

    /// Upload: 201 new, 200 already identical; 409 if there is other content with that name.
    func put(_ rel: String, data: Data) async throws -> Int {
        var r = request("/v1/file/" + Self.encode(rel), method: "PUT")
        r.setValue(HubLocal.sha256(data), forHTTPHeaderField: "X-Sha256")
        let (body, resp) = try await Self.session.upload(for: r, from: data)
        return try check(resp, body, ok: [200, 201, 409])
    }

    func put(_ rel: String, file: URL, sha: String) async throws -> Int {
        var r = request("/v1/file/" + Self.encode(rel), method: "PUT")
        r.setValue(sha, forHTTPHeaderField: "X-Sha256")
        let (body, resp) = try await Self.session.upload(for: r, fromFile: file)
        return try check(resp, body, ok: [200, 201, 409])
    }
}

// MARK: - What is stored on the iPad

enum HubLocal {
    struct Entry: Codable, Equatable {
        var sha: String
        var size: Int
        /// Ruta relativa a `LocalStore.root`.
        var local: String
    }

    struct Index: Codable {
        /// Hub path → local file.
        var files: [String: Entry] = [:]
        /// Local session → hash of the hub one it was written from.
        var sessions: [String: String] = [:]
        /// Sessions saved on the iPad → hash of what was uploaded ("" = still to upload).
        var made: [String: String] = [:]
        /// iPad session → path it was uploaded to in the hub.
        var uploadedAs: [String: String] = [:]
        /// Mashups saved here → their «mashup» record in JSON: they go up to mashups/ with it
        /// (`MashupColumns.swift`). Optional: older hub.json files don't have it.
        var mashups: [String: String]?
        /// Recordings (file in Grabaciones/) → hash of what was uploaded ("" = still to upload).
        var recordings: [String: String] = [:]
        /// Recording → path it was uploaded to (grabaciones/<aparato>/…, maybe with _vN).
        var recordingsAs: [String: String] = [:]
    }

    private static let lock = NSLock()
    static var indexURL: URL { LocalStore.root.appendingPathComponent("hub.json") }
    static var hubDir: URL { LocalStore.root.appendingPathComponent("Hub", isDirectory: true) }
    static var partialsDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("hub-parciales", isDirectory: true)
    }

    static func load() -> Index {
        lock.lock(); defer { lock.unlock() }
        return (try? JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))) ?? Index()
    }

    /// Read, change and save without another thread slipping in between.
    @discardableResult
    static func update<T>(_ change: (inout Index) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        var idx = (try? JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))) ?? Index()
        let out = change(&idx)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try? FileManager.default.createDirectory(at: LocalStore.root, withIntermediateDirectories: true)
        try? enc.encode(idx).write(to: indexURL, options: .atomic)
        return out
    }

    static func relative(_ url: URL) -> String {
        let root = LocalStore.root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p
    }

    static func absolute(_ local: String) -> URL {
        local.hasPrefix("/") ? URL(fileURLWithPath: local) : LocalStore.root.appendingPathComponent(local)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(file url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The same hub path that `hub_push.py` gives to a Mac file.
    static func hubPath(forMacPath mac: String) -> String {
        let n = mac.precomposedStringWithCanonicalMapping
        if let r = n.range(of: "/Music/LoopGrid/") {
            let rest = String(n[r.upperBound...])
            let parts = rest.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[0] == "Canciones" { return "canciones/" + parts[1] }
            if parts.count == 2, parts[0] == "Impro" { return "impro/" + parts[1] }
            return "otros/" + rest
        }
        // Hash of the path as is (like `LocalStore.localURL`), name in NFC.
        let digest = SHA256.hash(data: Data(mac.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let u = URL(fileURLWithPath: mac)
        let ext = u.pathExtension.isEmpty ? "" : ".\(u.pathExtension)"
        return "externos/\(u.deletingPathExtension().lastPathComponent) [\(digest)]\(ext)".precomposedStringWithCanonicalMapping
    }

    // MARK: Versions of the iPad's sessions

    /// «X_v3» → («X», 3); «X» → («X», 1).
    static func splitVersion(_ name: String) -> (String, Int) {
        if let r = name.range(of: #"_v(\d+)$"#, options: .regularExpression), let n = Int(name[r].dropFirst(2)) {
            return (String(name[..<r.lowerBound]), n)
        }
        return (name, 1)
    }

    /// Session names that already exist here or in the hub (the last that was known of it).
    static func takenNames() -> Set<String> {
        var taken = Set(LocalStore.sessionNames)
        for rel in load().files.keys where rel.hasSuffix(".json") && (rel.hasPrefix("sesiones/") || rel.hasPrefix("ipad/sesiones/") || rel.hasPrefix("mashups/")) {
            taken.insert(URL(fileURLWithPath: rel).deletingPathExtension().lastPathComponent)
        }
        return taken
    }

    static func nextVersion(of name: String, taken: Set<String>) -> String {
        let (base, n0) = splitVersion(name)
        var n = n0
        for t in taken {
            let (b, k) = splitVersion(t)
            if b == base { n = max(n, k) }
        }
        return "\(base)_v\(n + 1)"
    }

    /// Name a session is saved under on the iPad: never overwrites. An iPad draft that
    /// hasn't been uploaded yet keeps being saved over; anything else moves to the next _vN.
    static func saveName(for title: String) -> String {
        let idx = load()
        if !title.isEmpty, idx.made[title] == "" { return title }
        return nextVersion(of: title.isEmpty ? "\(Device.name) session" : title, taken: takenNames())
    }

    static func markMade(_ name: String) {
        update { $0.made[name] = "" }
    }
}

/// A hub.json from an earlier version (without the new keys) reads fine: if it failed, the
/// next write would leave it blank.
extension HubLocal.Index {
    private enum Keys: String, CodingKey { case files, sessions, made, uploadedAs, mashups, recordings, recordingsAs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        files = try c.decodeIfPresent([String: HubLocal.Entry].self, forKey: .files) ?? [:]
        sessions = try c.decodeIfPresent([String: String].self, forKey: .sessions) ?? [:]
        made = try c.decodeIfPresent([String: String].self, forKey: .made) ?? [:]
        uploadedAs = try c.decodeIfPresent([String: String].self, forKey: .uploadedAs) ?? [:]
        recordings = try c.decodeIfPresent([String: String].self, forKey: .recordings) ?? [:]
        recordingsAs = try c.decodeIfPresent([String: String].self, forKey: .recordingsAs) ?? [:]
        mashups = try c.decodeIfPresent([String: String].self, forKey: .mashups)
    }
}

// MARK: - Syncing

/// One pass: downloads the manifest and sessions (not much) and uploads what was made here. Samples
/// are NOT downloaded in the pass: a session's are downloaded when opening it (`only`), since the
/// iPad has little space. With “whole library” checked, the pass does download everything.
/// Runs off the main thread; the music doesn't notice.
final class HubWorker: @unchecked Sendable {
    struct Progress: Equatable {
        var done = 0
        var total = 0
        var files = 0
        var filesTotal = 0
        var file = ""
    }

    struct Report: Equatable {
        var sessions = 0
        var downloaded = 0
        var bytes = 0
        var resumedBytes = 0
        var adopted = 0
        var moved = 0
        var uploaded = 0
        var uploadedSamples = 0
        var uploadedRecordings = 0
        var missing = 0
        var renamed: [String: String] = [:]
        var error: String?
    }

    private let api: HubAPI
    private let wholeLibrary: Bool
    /// Only this session and its samples (when opening it); uploads nothing.
    private let only: String?
    /// With `only`: the session is already written with its paths (it can be opened) and each sample
    /// that arrives (iPad path), in grid order: scene 1 first.
    var onSessionReady: (() -> Void)?
    var onFile: ((String) -> Void)?
    /// Download the FLAC copy when there is one (turned off for the WAV tests).
    static var useFlac: Bool {
        get { UserDefaults.standard.object(forKey: "hubFlac") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hubFlac") }
    }
    private let onProgress: (Progress) -> Void
    private var progress = Progress()
    private var report = Report()
    static let chunk = 8 << 20

    init(api: HubAPI, wholeLibrary: Bool, only: String? = nil, onProgress: @escaping (Progress) -> Void) {
        self.api = api
        self.wholeLibrary = wholeLibrary
        self.only = only
        self.onProgress = onProgress
    }

    func run() async -> Report {
        do {
            try await sync()
        } catch is CancellationError {
            report.error = "canceled"
        } catch {
            report.error = error.localizedDescription
        }
        trace(report.error == nil ? "hub" : "error", "sync with the hub", [
            "sessions": report.sessions, "downloaded": report.downloaded, "bytes": report.bytes,
            "resumed": report.resumedBytes, "adopted": report.adopted, "uploaded": report.uploaded,
            "recordings": report.uploadedRecordings,
            "missing": report.missing, "error": report.error ?? ""])
        return report
    }

    private func sync() async throws {
        LocalStore.prepare()
        let fm = FileManager.default
        try? fm.createDirectory(at: HubLocal.hubDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: HubLocal.partialsDir, withIntermediateDirectories: true)
        var manifest = try await api.manifest()

        // 0. Song catalog (genre, artist): the `otros/catalogo/temas_vN.json` with the highest N.
        if only == nil, let rel = TemaCatalog.latest(in: manifest.keys), let f = manifest[rel] {
            let url = HubLocal.hubDir.appendingPathComponent(rel)
            if (try? Data(contentsOf: url)).map(HubLocal.sha256) != f.sha256, let data = try? await api.data(rel),
               HubLocal.sha256(data) == f.sha256 {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
                TemaCatalog.reload()
            }
        }

        // 1. Sessions: download new or changed ones; from all of them come the samples needed.
        let sessionRels = manifest.keys.filter(Self.isSession).sorted().filter { only == nil || Self.sessionName($0) == only }
        var origins: [String: String] = [:]   // hub path → Mac path
        var originStamp: [String: LocalStore.Copied] = [:]   // and its size and date on the Mac
        var needed = Set<String>()
        var order: [String] = []   // with `only`: hub paths in grid order
        var parsed: [(rel: String, raw: Data)] = []
        for rel in sessionRels {
            try Task.checkCancellation()
            let f = manifest[rel]!
            let rawURL = HubLocal.hubDir.appendingPathComponent(rel)
            var raw = try? Data(contentsOf: rawURL)
            if raw == nil || HubLocal.sha256(raw!) != f.sha256 {
                let data = try await api.data(rel)
                guard HubLocal.sha256(data) == f.sha256 else { throw HubError("the session \(rel) arrived damaged") }
                try? fm.createDirectory(at: rawURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: rawURL, options: .atomic)
                HubLocal.update { $0.files[rel] = .init(sha: f.sha256, size: f.size, local: HubLocal.relative(rawURL)) }
                raw = data
            }
            // The date in the hub (the start list sorts by it).
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: f.modified)], ofItemAtPath: rawURL.path)
            guard let raw, let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { continue }
            if let hub = obj["hub"] as? [String: Any], let origen = hub["origen"] as? [String: Any] {
                for (r, o) in origen {
                    guard let o = o as? [String: Any], let mac = o["mac"] as? String else { continue }
                    origins[r] = mac
                    if let size = (o["size"] as? NSNumber)?.intValue, let mod = (o["modified"] as? NSNumber)?.doubleValue {
                        originStamp[r] = .init(size: size, modified: mod)
                    }
                }
            }
            if only != nil {
                let slots = (obj["slots"] as? [[String: Any]] ?? []).sorted {
                    (($0["scene"] as? Int) ?? 0, ($0["track"] as? Int) ?? 0) < (($1["scene"] as? Int) ?? 0, ($1["track"] as? Int) ?? 0)
                }
                // The clones of each cell go last: the session can be played without them.
                let clones = slots.flatMap { $0["variants"] as? [[String: Any]] ?? [] }
                for s in slots + clones { if let p = s["path"] as? String, needed.insert(p).inserted { order.append(p) } }
            }
            parsed.append((rel, raw))
        }

        /// Where a hub file lives on the iPad. If the original isn't there already and the hub has
        /// a FLAC copy, that one is downloaded (same audio, half the bytes) as «<nombre>.wav.flac».
        let flacOK = Self.useFlac
        func original(_ rel: String) -> URL {
            if let mac = origins[rel] { return LocalStore.localURL(forMacPath: mac) }
            return HubLocal.hubDir.appendingPathComponent(rel)
        }
        func destination(_ rel: String) -> URL {
            let wav = original(rel)
            guard flacOK, manifest[rel]?.flac != nil, !LocalStore.isPresent(wav) else { return wav }
            return wav.appendingPathExtension("flac")
        }

        // 2. The sessions with iPad paths. Those made on the iPad are never overwritten.
        let made = HubLocal.load().made
        for (rel, raw) in parsed {
            let name = Self.sessionName(rel)
            guard made[name] == nil, var file = try? JSONDecoder().decode(SessionController.File.self, from: raw) else { continue }
            file = file.mapPaths { destination($0).path }
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(file) {
                let url = LocalStore.sessionURL(name)
                if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
                HubLocal.update { $0.sessions[name] = HubLocal.sha256(raw) }
                report.sessions += 1
            }
        }

        if only != nil { onSessionReady?() }

        // 3. Samples: those of the session being opened (or all, if asked), whatever is missing or changed.
        var wanted = needed.filter { manifest[$0] != nil }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        report.missing = needed.count - wanted.count
        if wholeLibrary && only == nil {
            // Not the recordings: they are on the device that made them and no session uses them.
            wanted.formUnion(manifest.keys.filter { !Self.isSession($0) && !$0.hasPrefix("ipad/sesiones/") && !$0.hasPrefix("grabaciones/") })
        }
        var queue: [(HubFile, URL)] = []
        var copied = LocalStore.index()
        var copiedChanged = false
        // The index is read once and written in batches (there are thousands of files).
        let known = HubLocal.load().files
        var pending: [String: HubLocal.Entry] = [:]
        func flush() {
            guard !pending.isEmpty else { return }
            let batch = pending
            pending = [:]
            HubLocal.update { $0.files.merge(batch) { _, new in new } }
        }
        defer { flush() }
        for rel in wanted.sorted(by: { (rank[$0] ?? Int.max, $0) < (rank[$1] ?? Int.max, $1) }) {
            let f = manifest[rel]!
            let dest = destination(rel)
            let entry = known[rel]
            if entry?.sha == f.sha256, entry.map({ HubLocal.absolute($0.local).path }) == dest.path, LocalStore.isPresent(dest) {
                continue
            }
            // It was already elsewhere (downloaded before without knowing its Mac path): it is moved.
            if let entry, entry.sha == f.sha256, HubLocal.absolute(entry.local).path != dest.path,
               HubLocal.absolute(entry.local).pathExtension == dest.pathExtension,
               fm.fileExists(atPath: HubLocal.absolute(entry.local).path) {
                try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: dest)
                if (try? fm.moveItem(at: HubLocal.absolute(entry.local), to: dest)) != nil {
                    pending[rel] = .init(sha: f.sha256, size: f.size, local: HubLocal.relative(dest))
                    report.moved += 1
                    onFile?(dest.standardizedFileURL.path)
                    continue
                }
            }
            // Copied from the Mac with the same content: adopted without downloading.
            if fm.fileExists(atPath: dest.path),
               (try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.intValue == f.size,
               HubLocal.sha256(file: dest) == f.sha256 {
                pending[rel] = .init(sha: f.sha256, size: f.size, local: HubLocal.relative(dest))
                report.adopted += 1
                continue
            }
            queue.append((f, dest))
        }
        flush()
        func bytes(_ f: HubFile, _ dest: URL) -> Int { dest.pathExtension == "flac" ? (f.flac?.size ?? f.size) : f.size }
        progress = Progress(total: queue.reduce(0) { $0 + bytes($1.0, $1.1) }, filesTotal: queue.count)
        onProgress(progress)
        for (f, dest) in queue {
            try Task.checkCancellation()
            progress.file = URL(fileURLWithPath: f.path).lastPathComponent
            onProgress(progress)
            let asFlac = dest.pathExtension == "flac" && f.flac != nil
            try await download(f, to: dest, flac: asFlac)
            pending[f.path] = .init(sha: f.sha256, size: bytes(f, dest), local: HubLocal.relative(dest))
            if pending.count >= 25 || only != nil { flush() }
            onFile?(dest.standardizedFileURL.path)
            if !asFlac, let mac = origins[f.path], let stamp = originStamp[f.path] {
                // The Mac copy will consider it copied.
                copied[mac] = stamp
                copiedChanged = true
            }
            progress.files += 1
            report.downloaded += 1
            report.bytes += bytes(f, dest)
            onProgress(progress)
        }
        flush()
        if copiedChanged {
            let snapshot = copied
            await MainActor.run {
                var idx = LocalStore.index()
                idx.merge(snapshot) { _, new in new }
                LocalStore.saveIndex(idx)
            }
        }

        // 4. Upload what was made on the iPad: sessions and recordings.
        if only == nil {
            try await upload(&manifest)
            try await uploadRecordings(manifest)
        }
    }

    /// The ● REC button recordings still to upload, to grabaciones/<aparato>/. If another
    /// already has the name (409), with _v2, _v3… The local one keeps its name.
    private func uploadRecordings(_ manifest: [String: HubFile]) async throws {
        let pending = HubLocal.load().recordings.filter { $0.value.isEmpty }.keys.sorted()
        let fm = FileManager.default
        for name in pending {
            try Task.checkCancellation()
            let url = Recordings.dir.appendingPathComponent(name)
            if LocalStore.needsDownload(url) { try? fm.startDownloadingUbiquitousItem(at: url); continue }
            guard fm.fileExists(atPath: url.path) else {
                HubLocal.update { $0.recordings[name] = nil }   // deleted before uploading
                continue
            }
            guard let sha = HubLocal.sha256(file: url) else { continue }
            progress = Progress(total: (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0, filesTotal: 1, file: name)
            onProgress(progress)
            let first = Recordings.hubPath(name)
            var rel = first
            var code = manifest[rel]?.sha256 == sha ? 200 : try await api.put(rel, file: url, sha: sha)
            var v = 1
            while code == 409 && v < 50 {
                v += 1
                let base = (first as NSString).deletingPathExtension, ext = (first as NSString).pathExtension
                rel = "\(base)_v\(v).\(ext)"
                code = manifest[rel]?.sha256 == sha ? 200 : try await api.put(rel, file: url, sha: sha)
            }
            guard code == 200 || code == 201 else { throw HubError("could not upload the recording “\(name)”") }
            let finalRel = rel
            HubLocal.update { $0.recordings[name] = sha; $0.recordingsAs[name] = finalRel }
            if code == 201 { report.uploadedRecordings += 1 }
            trace("hub", "recording uploaded", ["name": name, "rel": finalRel, "code": code])
        }
    }

    static func sessionName(_ rel: String) -> String {
        URL(fileURLWithPath: rel).deletingPathExtension().lastPathComponent
    }

    static func isSession(_ rel: String) -> Bool {
        rel.hasSuffix(".json") && (rel.hasPrefix("sesiones/") && rel.split(separator: "/").count == 2
            || rel.hasPrefix("ipad/sesiones/") && rel.split(separator: "/").count == 3
            || rel.hasPrefix("mashups/") && rel.split(separator: "/").count == 2)
    }

    /// Chunked download to a partial file (by hash) that survives interruptions and closing the app.
    private func download(_ file: HubFile, to dest: URL, flac: Bool = false) async throws {
        let fm = FileManager.default
        var f = file
        if flac, let v = file.flac { f.size = v.size; f.sha256 = v.sha256 }
        let partial = HubLocal.partialsDir.appendingPathComponent("\(f.sha256).parcial")
        var offset = (try? fm.attributesOfItem(atPath: partial.path)[.size] as? NSNumber)?.intValue ?? 0
        if offset > f.size { try? fm.removeItem(at: partial); offset = 0 }
        if !fm.fileExists(atPath: partial.path) { fm.createFile(atPath: partial.path, contents: nil) }
        if offset > 0 {
            report.resumedBytes += offset
            progress.done += offset
            trace("hub", "download resumed", ["file": f.path, "offset": offset, "size": f.size])
        }
        guard let h = try? FileHandle(forWritingTo: partial) else { throw HubError("cannot write \(dest.lastPathComponent)") }
        try h.seekToEnd()
        while offset < f.size {
            try Task.checkCancellation()
            let end = min(offset + Self.chunk, f.size) - 1
            let data = try await api.range(f.path, flac: flac, from: offset, to: end)
            guard data.count == end - offset + 1 else { try? h.close(); throw HubError("short chunk of \(f.path)") }
            try h.write(contentsOf: data)
            offset += data.count
            progress.done += data.count
            onProgress(progress)
        }
        try h.close()
        guard HubLocal.sha256(file: partial) == f.sha256 else {
            try? fm.removeItem(at: partial)
            throw HubError("\(dest.lastPathComponent) arrived with a different fingerprint; it will be downloaded again")
        }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dest)
        try? fm.removeItem(at: LocalStore.placeholder(dest))
        try fm.moveItem(at: partial, to: dest)
    }

    /// Sessions saved on the iPad still to upload (or changed after uploading), as
    /// ipad/sesiones/<nombre>.json (or mashups/<nombre>.json if mashups) with hub paths. What isn't in the hub is uploaded first.
    private func upload(_ manifest: inout [String: HubFile]) async throws {
        let idx = HubLocal.load()
        guard !idx.made.isEmpty else { return }
        var byLocal: [String: String] = [:]   // local path → hub path
        for (rel, e) in idx.files { byLocal[HubLocal.absolute(e.local).standardizedFileURL.path] = rel }
        var macOf: [String: String] = [:]     // local path → Mac path (copied from the Mac)
        for mac in LocalStore.index().keys { macOf[LocalStore.localURL(forMacPath: mac).standardizedFileURL.path] = mac }
        // Samples of hub sessions not yet downloaded: their hub path comes from the session.
        var paired: [String: HubLocal.Paired]?

        for name in idx.made.keys.sorted() {
            try Task.checkCancellation()
            let url = LocalStore.sessionURL(name)
            guard let raw = try? Data(contentsOf: url),
                  var file = try? JSONDecoder().decode(SessionController.File.self, from: raw) else { continue }
            var origen: [String: [String: Any]] = [:]
            var onHub: [String: String] = [:]
            for path in file.allPaths where onHub[path] == nil {
                let local = URL(fileURLWithPath: path)
                let key = local.standardizedFileURL.path
                if let rel = byLocal[key] {
                    onHub[path] = rel
                    if let mac = macOf[key] { origen[rel] = ["mac": mac] }
                    continue
                }
                if paired == nil { paired = HubLocal.pairedSamples() }
                if let p = paired?[key] {
                    onHub[path] = p.rel
                    if let o = p.origen { origen[p.rel] = o }
                    continue
                }
                guard FileManager.default.fileExists(atPath: key), let sha = HubLocal.sha256(file: local) else {
                    onHub[path] = HubLocal.hubPath(forMacPath: macOf[key] ?? key)
                    continue
                }
                // A sample the hub doesn't have: to its usual path or, if taken, to ipad/samples/.
                var rel = macOf[key].map(HubLocal.hubPath(forMacPath:)) ?? "ipad/samples/\(local.lastPathComponent)".precomposedStringWithCanonicalMapping
                if manifest[rel]?.sha256 != sha {
                    var code = try await api.put(rel, file: local, sha: sha)
                    if code == 409 {
                        rel = "ipad/samples/\(String(sha.prefix(12)))-\(local.lastPathComponent)".precomposedStringWithCanonicalMapping
                        code = try await api.put(rel, file: local, sha: sha)
                    }
                    guard code == 200 || code == 201 else { throw HubError("could not upload \(local.lastPathComponent)") }
                    let size = (try? FileManager.default.attributesOfItem(atPath: key)[.size] as? NSNumber)?.intValue ?? 0
                    manifest[rel] = HubFile(path: rel, size: size, sha256: sha, modified: Date().timeIntervalSince1970)
                    report.uploadedSamples += 1
                }
                HubLocal.update { $0.files[rel] = .init(sha: sha, size: manifest[rel]?.size ?? 0, local: HubLocal.relative(local)) }
                byLocal[key] = rel
                if let mac = macOf[key] { origen[rel] = ["mac": mac] }
                onHub[path] = rel
            }
            file = file.mapPaths { onHub[$0] ?? $0 }
            for (rel, o) in origen {
                guard let mac = o["mac"] as? String, let c = LocalStore.index()[mac] else { continue }
                origen[rel] = ["mac": mac, "size": c.size, "modified": c.modified]
            }
            guard var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(file)) as? [String: Any] else { continue }
            obj["hub"] = ["version": 1, "origen": origen, "aparato": Device.name]
            let meta = idx.mashups?[name].flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            if let meta { obj["mashup"] = meta }
            let dir = meta != nil ? "mashups" : "ipad/sesiones"
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
            let sha = HubLocal.sha256(data)
            if HubLocal.load().made[name] == sha { continue } // already uploaded that way

            var target = name
            var rel = "\(dir)/\(target).json".precomposedStringWithCanonicalMapping
            var code = try await api.put(rel, data: data)
            if code == 409 {
                // That name is already used by another session (another device, or this one before changing it):
                // the local one moves to the next _vN, here and in the hub.
                var taken = HubLocal.takenNames()
                taken.formUnion(manifest.keys.filter(Self.isSession).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
                target = HubLocal.nextVersion(of: name, taken: taken)
                rel = "\(dir)/\(target).json".precomposedStringWithCanonicalMapping
                code = try await api.put(rel, data: data)
                guard code != 409 else { throw HubError("could not upload “\(name)”: name taken") }
                try FileManager.default.moveItem(at: url, to: LocalStore.sessionURL(target))
                report.renamed[name] = target
            }
            let finalName = target
            HubLocal.update { idx in
                idx.made[name] = nil
                idx.made[finalName] = sha
                if finalName != name, let m = idx.mashups?[name] { idx.mashups?[name] = nil; idx.mashups?[finalName] = m }
                idx.uploadedAs[finalName] = rel
                idx.files[rel] = .init(sha: sha, size: data.count, local: HubLocal.relative(HubLocal.hubDir.appendingPathComponent(rel)))
            }
            // Exact copy in Hub/ so the next pass doesn't download it.
            let rawURL = HubLocal.hubDir.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: rawURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: rawURL, options: .atomic)
            manifest[rel] = HubFile(path: rel, size: data.count, sha256: sha, modified: Date().timeIntervalSince1970)
            report.uploaded += 1
        }
    }
}

/// The state of the hub sync for the interface. One at a time.
final class HubSync: ObservableObject, @unchecked Sendable {
    static let shared = HubSync()

    @Published private(set) var running = false
    @Published private(set) var progress: HubWorker.Progress?
    @Published var message: String?
    @Published var showSettings = false
    @Published private(set) var hasToken = HubConfig.token != nil
    @Published private(set) var lastReport: HubWorker.Report?
    /// The model's session list, up to date after each pass.
    var onSessionsChanged: (() -> Void)?
    /// iPad paths of the open session's samples (not deleted when freeing space).
    var keepPaths: (() -> Set<String>)?
    private var task: Task<HubWorker.Report, Never>?
    private var again = false

    func refreshToken() { hasToken = HubConfig.token != nil }

    /// Starts a pass if there is no other; if there is, leaves another requested for later.
    func start() {
        guard HubConfig.api() != nil else { return }
        if running { again = true; return }
        Task { await self.sync() }
    }

    /// A whole pass; returns the summary (used by the autotest).
    @discardableResult
    func sync() async -> HubWorker.Report { await pass(only: nil) }

    /// Before opening a hub session: the session and its missing samples. Without a network,
    /// it returns the error and opens with whatever is there.
    @discardableResult
    func fetch(_ session: String, onSessionReady: (() -> Void)? = nil, onFile: ((String) -> Void)? = nil) async -> HubWorker.Report {
        guard HubLocal.load().sessions[session] != nil, HubConfig.api() != nil else { return .init() }
        while let task { _ = await task.value }
        return await pass(only: session, onSessionReady: onSessionReady, onFile: onFile)
    }

    private func pass(only: String?, onSessionReady: (() -> Void)? = nil, onFile: ((String) -> Void)? = nil) async -> HubWorker.Report {
        if let task, only == nil { return await task.value }
        guard let api = HubConfig.api() else {
            let r = HubWorker.Report(error: "the hub token is missing")
            await MainActor.run { message = "The hub token is missing"; lastReport = r }
            return r
        }
        let whole = HubConfig.wholeLibrary
        await MainActor.run {
            running = true
            progress = nil
            message = "Connecting to \(HubConfig.host)…"
        }
        let t = Task.detached(priority: .utility) { () -> HubWorker.Report in
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { LocalStore.whenReady { c.resume() } }
            }
            // Progress to the interface at most 10 times a second.
            var last = Date.distantPast
            let worker = HubWorker(api: api, wholeLibrary: whole, only: only) { [weak self] p in
                let now = Date()
                guard now.timeIntervalSince(last) > 0.1 || p.files == p.filesTotal else { return }
                last = now
                DispatchQueue.main.async { self?.progress = p; self?.message = nil }
            }
            worker.onSessionReady = onSessionReady
            worker.onFile = onFile
            return await worker.run()
        }
        task = t
        let r = await t.value
        await MainActor.run {
            task = nil
            running = false
            progress = nil
            lastReport = r
            NotificationCenter.default.post(name: Recorder.changed, object: nil)
            message = only.map { r.error == nil ? (r.downloaded > 0 ? "“\($0)”: \(r.downloaded) samples downloaded (\(r.bytes / 1_000_000) MB)" : nil) : "“\($0)”: no hub (\(r.error!)), opening with what is here" } ?? Self.describe(r)
            onSessionsChanged?()
            if again { again = false; start() }
        }
        return r
    }

    func cancel() { task?.cancel() }

    static func describe(_ r: HubWorker.Report) -> String {
        if let e = r.error { return "Hub: could not sync (\(e)). What is already downloaded still works without a network." }
        var parts = ["\(r.sessions) sessions"]
        parts.append(r.downloaded > 0 ? "\(r.downloaded) new samples (\(r.bytes / 1_000_000) MB)" : "samples download when you open each session")
        if r.uploaded > 0 { parts.append("\(r.uploaded) sessions uploaded") }
        if r.uploadedRecordings > 0 { parts.append(r.uploadedRecordings == 1 ? "1 recording uploaded" : "\(r.uploadedRecordings) recordings uploaded") }
        if r.missing > 0 { parts.append("\(r.missing) samples that are not on the hub") }
        return "Hub up to date: " + parts.joined(separator: ", ")
    }

    /// How much the samples downloaded from the hub take up on the iPad.
    static func downloadedBytes() -> Int {
        HubLocal.load().files.filter { !HubWorker.isSession($0.key) && !$0.key.hasPrefix("ipad/sesiones/") }
            .reduce(0) { $0 + (FileManager.default.fileExists(atPath: HubLocal.absolute($1.value.local).path) ? $1.value.size : 0) }
    }

    /// Deletes the samples downloaded from the hub except `keep` (iPad paths of the open session).
    /// They remain in the hub: downloaded again when a session that uses them is opened.
    @discardableResult
    static func freeSpace(keeping keep: Set<String>) -> (files: Int, bytes: Int) {
        let fm = FileManager.default
        var gone = Set<String>()
        var bytes = 0
        HubLocal.update { idx in
            for (rel, e) in idx.files where !HubWorker.isSession(rel) && !rel.hasPrefix("ipad/sesiones/") {
                let path = HubLocal.absolute(e.local).standardizedFileURL.path
                guard !keep.contains(path) else { continue }
                if fm.fileExists(atPath: path), (try? fm.removeItem(atPath: path)) != nil { bytes += e.size }
                gone.insert(path)
                idx.files[rel] = nil
            }
        }
        try? fm.removeItem(at: HubLocal.partialsDir)
        // So the Mac copy doesn't consider them copied.
        var copied = LocalStore.index()
        let before = copied.count
        copied = copied.filter { !gone.contains(LocalStore.localURL(forMacPath: $0.key).standardizedFileURL.path) }
        if copied.count != before { LocalStore.saveIndex(copied) }
        trace("hub", "space freed", ["files": gone.count, "bytes": bytes])
        return (gone.count, bytes)
    }

    /// After saving on the iPad: upload as soon as possible.
    func uploadSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }
}
