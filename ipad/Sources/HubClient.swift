import CryptoKit
import Foundation
import LoopGridCore
import Security

/// HUB de LoopGrid en el VPS (`hub/loopgrid_hub.py`): el modo Autónomo baja de ahí
/// sesiones y samples por HTTPS y sube las sesiones que se guardan en el iPad.
///
/// Dónde queda cada cosa en el iPad (dentro de `LocalStore.root`):
/// - Sesiones/<nombre>.json: las del hub (`sesiones/`, `ipad/sesiones/`, `mashups/`) con rutas del iPad,
///   igual que las copiadas del Mac.
/// - Un sample que en el Mac tiene ruta conocida (la sesión del hub la trae en `hub.origen`) va
///   al mismo sitio que si se copiara del Mac (`LocalStore.localURL(forMacPath:)`), y se apunta
///   en copiados.json: las dos fuentes comparten fichero y ninguna lo baja dos veces.
/// - Lo demás, a Hub/<ruta del hub>. Hub/ guarda también la sesión tal cual llega del hub.
/// - hub.json: ruta del hub → huella y fichero local; sesiones hechas en el iPad y si ya subieron.
///
/// Las descargas van a trozos de 8 MB con Range a un parcial en Caches: si se corta, la
/// siguiente sincronización sigue donde iba. Al final se comprueba la huella sha256.

// MARK: - Ajustes y Llavero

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
    /// Pruebas: `-hub URL -hubtoken T` (no se guardan) o lo que ponga el autotest.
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

    /// Bajar también lo que no usa ninguna sesión (toda la librería, unos GB).
    static var wholeLibrary: Bool {
        get { UserDefaults.standard.bool(forKey: "hubWholeLibrary") }
        set { UserDefaults.standard.set(newValue, forKey: "hubWholeLibrary") }
    }
}

// MARK: - La API

struct HubFile: Codable, Equatable {
    struct Variant: Codable, Equatable {
        var size: Int
        var sha256: String
    }
    var path: String
    var size: Int
    var sha256: String
    var modified: Double
    /// Copia FLAC idéntica (sin pérdida) que da el hub en /v1/flac/: baja casi el doble de rápido.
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

    /// La ruta del hub, letra a letra en NFC y con los caracteres raros escapados.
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
        if code == 401 { throw HubError("el token no vale", status: 401) }
        guard ok.contains(code) else {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw HubError("el hub responde \(code)\(msg.map { ": \($0)" } ?? "")", status: code)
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
        r.timeoutInterval = 600 // la primera vez el hub calcula huellas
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

    /// Bytes [from, to] de un fichero (o de su copia FLAC).
    func range(_ rel: String, flac: Bool = false, from: Int, to: Int) async throws -> Data {
        var r = request((flac ? "/v1/flac/" : "/v1/file/") + Self.encode(rel))
        r.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        let (data, resp) = try await Self.session.data(for: r)
        let code = try check(resp, data, ok: [200, 206])
        if code == 200 { // sin rango: vale si se pedía desde el principio
            guard from == 0 else { throw HubError("el hub no admite Range") }
            return data.prefix(to + 1)
        }
        return data
    }

    /// Subida: 201 nuevo, 200 ya estaba igual; 409 si hay otro contenido con ese nombre.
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

// MARK: - Lo guardado en el iPad

enum HubLocal {
    struct Entry: Codable, Equatable {
        var sha: String
        var size: Int
        /// Ruta relativa a `LocalStore.root`.
        var local: String
    }

    struct Index: Codable {
        /// Ruta del hub → fichero local.
        var files: [String: Entry] = [:]
        /// Sesión local → huella de la del hub con la que se escribió.
        var sessions: [String: String] = [:]
        /// Sesiones guardadas en el iPad → huella de lo subido ("" = falta subir).
        var made: [String: String] = [:]
        /// Sesión del iPad → ruta con la que subió al hub.
        var uploadedAs: [String: String] = [:]
        /// Mashups guardados aquí → su ficha «mashup» en JSON: suben a mashups/ con ella
        /// (`MashupColumns.swift`). Opcional: los hub.json de antes no lo traen.
        var mashups: [String: String]?
        /// Grabaciones (fichero de Grabaciones/) → huella de lo subido ("" = falta subir).
        var recordings: [String: String] = [:]
        /// Grabación → ruta con la que subió (grabaciones/<aparato>/…, quizá con _vN).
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

    /// Leer, cambiar y guardar sin que otro hilo se cuele en medio.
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

    /// La misma ruta del hub que da `hub_push.py` a un fichero del Mac.
    static func hubPath(forMacPath mac: String) -> String {
        let n = mac.precomposedStringWithCanonicalMapping
        if let r = n.range(of: "/Music/LoopGrid/") {
            let rest = String(n[r.upperBound...])
            let parts = rest.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2, parts[0] == "Canciones" { return "canciones/" + parts[1] }
            if parts.count == 2, parts[0] == "Impro" { return "impro/" + parts[1] }
            return "otros/" + rest
        }
        // Huella de la ruta tal cual (como `LocalStore.localURL`), nombre en NFC.
        let digest = SHA256.hash(data: Data(mac.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let u = URL(fileURLWithPath: mac)
        let ext = u.pathExtension.isEmpty ? "" : ".\(u.pathExtension)"
        return "externos/\(u.deletingPathExtension().lastPathComponent) [\(digest)]\(ext)".precomposedStringWithCanonicalMapping
    }

    // MARK: Versiones de las sesiones del iPad

    /// «X_v3» → («X», 3); «X» → («X», 1).
    static func splitVersion(_ name: String) -> (String, Int) {
        if let r = name.range(of: #"_v(\d+)$"#, options: .regularExpression), let n = Int(name[r].dropFirst(2)) {
            return (String(name[..<r.lowerBound]), n)
        }
        return (name, 1)
    }

    /// Nombres de sesión que ya existen aquí o en el hub (lo último que se supo de él).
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

    /// Nombre con el que se guarda una sesión en el iPad: nunca pisa. Un borrador del iPad que
    /// aún no ha subido se sigue guardando encima; lo demás pasa a la siguiente _vN.
    static func saveName(for title: String) -> String {
        let idx = load()
        if !title.isEmpty, idx.made[title] == "" { return title }
        return nextVersion(of: title.isEmpty ? "Sesión del \(Device.name)" : title, taken: takenNames())
    }

    static func markMade(_ name: String) {
        update { $0.made[name] = "" }
    }
}

/// Un hub.json de una versión anterior (sin las claves nuevas) se lee igual: si fallara, la
/// siguiente escritura lo dejaría en blanco.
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

// MARK: - Sincronizar

/// Una pasada: baja el manifiesto y las sesiones (poca cosa) y sube lo hecho aquí. Los samples
/// NO se bajan en la pasada: se bajan los de una sesión al abrirla (`only`), porque el iPad tiene
/// poco sitio. Con «toda la librería» marcado, la pasada sí lo baja todo.
/// Corre fuera del hilo principal; la música no se entera.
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
    /// Solo esta sesión y sus samples (al abrirla); sin subir nada.
    private let only: String?
    /// Con `only`: la sesión ya está escrita con sus rutas (se puede abrir) y cada sample que
    /// llega (ruta del iPad), en el orden de la parrilla: primero la escena 1.
    var onSessionReady: (() -> Void)?
    var onFile: ((String) -> Void)?
    /// Bajar la copia FLAC cuando la haya (se apaga para las pruebas del WAV).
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
            report.error = "cancelada"
        } catch {
            report.error = error.localizedDescription
        }
        trace(report.error == nil ? "hub" : "error", "sincronización con el hub", [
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

        // 0. Catálogo de temas (género, artista): el `otros/catalogo/temas_vN.json` de N mayor.
        if only == nil, let rel = TemaCatalog.latest(in: manifest.keys), let f = manifest[rel] {
            let url = HubLocal.hubDir.appendingPathComponent(rel)
            if (try? Data(contentsOf: url)).map(HubLocal.sha256) != f.sha256, let data = try? await api.data(rel),
               HubLocal.sha256(data) == f.sha256 {
                try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
                TemaCatalog.reload()
            }
        }

        // 1. Sesiones: se bajan las nuevas o cambiadas; de todas salen los samples que hacen falta.
        let sessionRels = manifest.keys.filter(Self.isSession).sorted().filter { only == nil || Self.sessionName($0) == only }
        var origins: [String: String] = [:]   // ruta del hub → ruta del Mac
        var originStamp: [String: LocalStore.Copied] = [:]   // y su tamaño y fecha en el Mac
        var needed = Set<String>()
        var order: [String] = []   // con `only`: rutas del hub en el orden de la parrilla
        var parsed: [(rel: String, raw: Data)] = []
        for rel in sessionRels {
            try Task.checkCancellation()
            let f = manifest[rel]!
            let rawURL = HubLocal.hubDir.appendingPathComponent(rel)
            var raw = try? Data(contentsOf: rawURL)
            if raw == nil || HubLocal.sha256(raw!) != f.sha256 {
                let data = try await api.data(rel)
                guard HubLocal.sha256(data) == f.sha256 else { throw HubError("la sesión \(rel) llega mal") }
                try? fm.createDirectory(at: rawURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: rawURL, options: .atomic)
                HubLocal.update { $0.files[rel] = .init(sha: f.sha256, size: f.size, local: HubLocal.relative(rawURL)) }
                raw = data
            }
            // La fecha del hub (la lista de inicio ordena por ella).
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
                for s in slots { if let p = s["path"] as? String, needed.insert(p).inserted { order.append(p) } }
            }
            parsed.append((rel, raw))
        }

        /// Dónde vive en el iPad un fichero del hub. Si no está ya el original y el hub tiene
        /// copia FLAC, se baja esa (mismo audio, la mitad de bytes) como «<nombre>.wav.flac».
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

        // 2. Las sesiones con rutas del iPad. Las hechas en el iPad no se pisan nunca.
        let made = HubLocal.load().made
        for (rel, raw) in parsed {
            let name = Self.sessionName(rel)
            guard made[name] == nil, var file = try? JSONDecoder().decode(SessionController.File.self, from: raw) else { continue }
            file.slots = file.slots.map { e in
                var e = e
                e.path = destination(e.path).path
                return e
            }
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

        // 3. Samples: los de la sesión que se abre (o todo, si se pidió), lo que falte o haya cambiado.
        var wanted = needed.filter { manifest[$0] != nil }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        report.missing = needed.count - wanted.count
        if wholeLibrary && only == nil {
            // Las grabaciones no: están en el aparato que las hizo y no las usa ninguna sesión.
            wanted.formUnion(manifest.keys.filter { !Self.isSession($0) && !$0.hasPrefix("ipad/sesiones/") && !$0.hasPrefix("grabaciones/") })
        }
        var queue: [(HubFile, URL)] = []
        var copied = LocalStore.index()
        var copiedChanged = false
        // El índice se lee una vez y se escribe a tandas (son miles de ficheros).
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
            // Ya estaba en otro sitio (bajado antes sin saber su ruta del Mac): se mueve.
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
            // Copiado del Mac con el mismo contenido: se adopta sin bajarlo.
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
                // La copia del Mac lo dará por copiado.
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

        // 4. Subir lo hecho en el iPad: sesiones y grabaciones.
        if only == nil {
            try await upload(&manifest)
            try await uploadRecordings(manifest)
        }
    }

    /// Las grabaciones del botón ● REC que faltan por subir, a grabaciones/<aparato>/. Si el
    /// nombre ya lo tiene otra (409), con _v2, _v3… La de aquí no cambia de nombre.
    private func uploadRecordings(_ manifest: [String: HubFile]) async throws {
        let pending = HubLocal.load().recordings.filter { $0.value.isEmpty }.keys.sorted()
        let fm = FileManager.default
        for name in pending {
            try Task.checkCancellation()
            let url = Recordings.dir.appendingPathComponent(name)
            if LocalStore.needsDownload(url) { try? fm.startDownloadingUbiquitousItem(at: url); continue }
            guard fm.fileExists(atPath: url.path) else {
                HubLocal.update { $0.recordings[name] = nil }   // borrada antes de subir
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
            guard code == 200 || code == 201 else { throw HubError("no se pudo subir la grabación «\(name)»") }
            let finalRel = rel
            HubLocal.update { $0.recordings[name] = sha; $0.recordingsAs[name] = finalRel }
            if code == 201 { report.uploadedRecordings += 1 }
            trace("hub", "grabación subida", ["name": name, "rel": finalRel, "code": code])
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

    /// Descarga a trozos a un parcial (por huella) que sobrevive a cortes y a cerrar la app.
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
            trace("hub", "descarga reanudada", ["file": f.path, "offset": offset, "size": f.size])
        }
        guard let h = try? FileHandle(forWritingTo: partial) else { throw HubError("no se puede escribir \(dest.lastPathComponent)") }
        try h.seekToEnd()
        while offset < f.size {
            try Task.checkCancellation()
            let end = min(offset + Self.chunk, f.size) - 1
            let data = try await api.range(f.path, flac: flac, from: offset, to: end)
            guard data.count == end - offset + 1 else { try? h.close(); throw HubError("trozo corto de \(f.path)") }
            try h.write(contentsOf: data)
            offset += data.count
            progress.done += data.count
            onProgress(progress)
        }
        try h.close()
        guard HubLocal.sha256(file: partial) == f.sha256 else {
            try? fm.removeItem(at: partial)
            throw HubError("\(dest.lastPathComponent) llega con otra huella; se bajará otra vez")
        }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: dest)
        try? fm.removeItem(at: LocalStore.placeholder(dest))
        try fm.moveItem(at: partial, to: dest)
    }

    /// Sesiones guardadas en el iPad que faltan por subir (o cambiaron tras subir), como
    /// ipad/sesiones/<nombre>.json (o mashups/<nombre>.json si son mashups) con rutas del hub. Lo que no esté en el hub se sube antes.
    private func upload(_ manifest: inout [String: HubFile]) async throws {
        let idx = HubLocal.load()
        guard !idx.made.isEmpty else { return }
        var byLocal: [String: String] = [:]   // ruta local → ruta del hub
        for (rel, e) in idx.files { byLocal[HubLocal.absolute(e.local).standardizedFileURL.path] = rel }
        var macOf: [String: String] = [:]     // ruta local → ruta del Mac (copiados del Mac)
        for mac in LocalStore.index().keys { macOf[LocalStore.localURL(forMacPath: mac).standardizedFileURL.path] = mac }
        // Samples de sesiones del hub que aún no han bajado: su ruta del hub sale de la sesión.
        var paired: [String: HubLocal.Paired]?

        for name in idx.made.keys.sorted() {
            try Task.checkCancellation()
            let url = LocalStore.sessionURL(name)
            guard let raw = try? Data(contentsOf: url),
                  var file = try? JSONDecoder().decode(SessionController.File.self, from: raw) else { continue }
            var origen: [String: [String: Any]] = [:]
            for i in file.slots.indices {
                let local = URL(fileURLWithPath: file.slots[i].path)
                let key = local.standardizedFileURL.path
                if let rel = byLocal[key] {
                    file.slots[i].path = rel
                    if let mac = macOf[key] { origen[rel] = ["mac": mac] }
                    continue
                }
                if paired == nil { paired = HubLocal.pairedSamples() }
                if let p = paired?[key] {
                    file.slots[i].path = p.rel
                    if let o = p.origen { origen[p.rel] = o }
                    continue
                }
                guard FileManager.default.fileExists(atPath: key), let sha = HubLocal.sha256(file: local) else {
                    file.slots[i].path = HubLocal.hubPath(forMacPath: macOf[key] ?? key)
                    continue
                }
                // Un sample que el hub no tiene: a su ruta de siempre o, si está ocupada, a ipad/samples/.
                var rel = macOf[key].map(HubLocal.hubPath(forMacPath:)) ?? "ipad/samples/\(local.lastPathComponent)".precomposedStringWithCanonicalMapping
                if manifest[rel]?.sha256 != sha {
                    var code = try await api.put(rel, file: local, sha: sha)
                    if code == 409 {
                        rel = "ipad/samples/\(String(sha.prefix(12)))-\(local.lastPathComponent)".precomposedStringWithCanonicalMapping
                        code = try await api.put(rel, file: local, sha: sha)
                    }
                    guard code == 200 || code == 201 else { throw HubError("no se pudo subir \(local.lastPathComponent)") }
                    let size = (try? FileManager.default.attributesOfItem(atPath: key)[.size] as? NSNumber)?.intValue ?? 0
                    manifest[rel] = HubFile(path: rel, size: size, sha256: sha, modified: Date().timeIntervalSince1970)
                    report.uploadedSamples += 1
                }
                HubLocal.update { $0.files[rel] = .init(sha: sha, size: manifest[rel]?.size ?? 0, local: HubLocal.relative(local)) }
                byLocal[key] = rel
                if let mac = macOf[key] { origen[rel] = ["mac": mac] }
                file.slots[i].path = rel
            }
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
            if HubLocal.load().made[name] == sha { continue } // ya subida así

            var target = name
            var rel = "\(dir)/\(target).json".precomposedStringWithCanonicalMapping
            var code = try await api.put(rel, data: data)
            if code == 409 {
                // Ese nombre ya lo usa otra sesión (otro aparato, o esta antes de cambiarla):
                // la de aquí pasa a la siguiente _vN, aquí y en el hub.
                var taken = HubLocal.takenNames()
                taken.formUnion(manifest.keys.filter(Self.isSession).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent })
                target = HubLocal.nextVersion(of: name, taken: taken)
                rel = "\(dir)/\(target).json".precomposedStringWithCanonicalMapping
                code = try await api.put(rel, data: data)
                guard code != 409 else { throw HubError("no se pudo subir «\(name)»: nombre ocupado") }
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
            // Copia tal cual en Hub/ para que la próxima pasada no la baje.
            let rawURL = HubLocal.hubDir.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: rawURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: rawURL, options: .atomic)
            manifest[rel] = HubFile(path: rel, size: data.count, sha256: sha, modified: Date().timeIntervalSince1970)
            report.uploaded += 1
        }
    }
}

/// El estado de la sincronización con el hub para la interfaz. Una a la vez.
final class HubSync: ObservableObject, @unchecked Sendable {
    static let shared = HubSync()

    @Published private(set) var running = false
    @Published private(set) var progress: HubWorker.Progress?
    @Published var message: String?
    @Published var showSettings = false
    @Published private(set) var hasToken = HubConfig.token != nil
    @Published private(set) var lastReport: HubWorker.Report?
    /// La lista de sesiones del modelo, al día tras cada pasada.
    var onSessionsChanged: (() -> Void)?
    /// Rutas del iPad de los samples de la sesión abierta (no se borran al liberar espacio).
    var keepPaths: (() -> Set<String>)?
    private var task: Task<HubWorker.Report, Never>?
    private var again = false

    func refreshToken() { hasToken = HubConfig.token != nil }

    /// Empieza una pasada si no hay otra; si la hay, deja otra pedida para después.
    func start() {
        guard HubConfig.api() != nil else { return }
        if running { again = true; return }
        Task { await self.sync() }
    }

    /// Una pasada entera; devuelve el resumen (lo usa el autotest).
    @discardableResult
    func sync() async -> HubWorker.Report { await pass(only: nil) }

    /// Antes de abrir una sesión del hub: la sesión y sus samples que falten. Si no hay red,
    /// vuelve con el error y se abre con lo que ya haya.
    @discardableResult
    func fetch(_ session: String, onSessionReady: (() -> Void)? = nil, onFile: ((String) -> Void)? = nil) async -> HubWorker.Report {
        guard HubLocal.load().sessions[session] != nil, HubConfig.api() != nil else { return .init() }
        while let task { _ = await task.value }
        return await pass(only: session, onSessionReady: onSessionReady, onFile: onFile)
    }

    private func pass(only: String?, onSessionReady: (() -> Void)? = nil, onFile: ((String) -> Void)? = nil) async -> HubWorker.Report {
        if let task, only == nil { return await task.value }
        guard let api = HubConfig.api() else {
            let r = HubWorker.Report(error: "falta el token del hub")
            await MainActor.run { message = "Falta el token del hub"; lastReport = r }
            return r
        }
        let whole = HubConfig.wholeLibrary
        await MainActor.run {
            running = true
            progress = nil
            message = "Conectando con \(HubConfig.host)…"
        }
        let t = Task.detached(priority: .utility) { () -> HubWorker.Report in
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { LocalStore.whenReady { c.resume() } }
            }
            // Progreso a la interfaz como mucho 10 veces por segundo.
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
            message = only.map { r.error == nil ? (r.downloaded > 0 ? "«\($0)»: \(r.downloaded) samples bajados (\(r.bytes / 1_000_000) MB)" : nil) : "«\($0)»: sin hub (\(r.error!)), se abre con lo que hay" } ?? Self.describe(r)
            onSessionsChanged?()
            if again { again = false; start() }
        }
        return r
    }

    func cancel() { task?.cancel() }

    static func describe(_ r: HubWorker.Report) -> String {
        if let e = r.error { return "Hub: no se pudo sincronizar (\(e)). Lo ya bajado sigue sirviendo sin red." }
        var parts = ["\(r.sessions) sesiones"]
        parts.append(r.downloaded > 0 ? "\(r.downloaded) samples nuevos (\(r.bytes / 1_000_000) MB)" : "los samples se bajan al abrir cada sesión")
        if r.uploaded > 0 { parts.append("\(r.uploaded) sesiones subidas") }
        if r.uploadedRecordings > 0 { parts.append(r.uploadedRecordings == 1 ? "1 grabación subida" : "\(r.uploadedRecordings) grabaciones subidas") }
        if r.missing > 0 { parts.append("\(r.missing) samples que no están en el hub") }
        return "Hub al día: " + parts.joined(separator: ", ")
    }

    /// Lo que ocupan en el iPad los samples bajados del hub.
    static func downloadedBytes() -> Int {
        HubLocal.load().files.filter { !HubWorker.isSession($0.key) && !$0.key.hasPrefix("ipad/sesiones/") }
            .reduce(0) { $0 + (FileManager.default.fileExists(atPath: HubLocal.absolute($1.value.local).path) ? $1.value.size : 0) }
    }

    /// Borra los samples bajados del hub salvo `keep` (rutas del iPad de la sesión abierta).
    /// Siguen en el hub: se vuelven a bajar al abrir la sesión que los use.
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
        // Que la copia del Mac no los dé por copiados.
        var copied = LocalStore.index()
        let before = copied.count
        copied = copied.filter { !gone.contains(LocalStore.localURL(forMacPath: $0.key).standardizedFileURL.path) }
        if copied.count != before { LocalStore.saveIndex(copied) }
        trace("hub", "espacio liberado", ["files": gone.count, "bytes": bytes])
        return (gone.count, bytes)
    }

    /// Tras guardar en el iPad: subir en cuanto se pueda.
    func uploadSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }
}
