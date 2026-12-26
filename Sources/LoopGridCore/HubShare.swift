import CryptoKit
import Foundation

/// Un trozo con enlace: se sube al hub propio (`PUT /v1/share/…`) y lo ve quien tenga el enlace. No se
/// puede adivinar, no sale en buscadores, caduca solo y se puede retirar antes.
public struct SharedLink: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let url: URL
    public let expires: Date
}

public enum HubShare {
    public struct Config: Sendable {
        public let url: URL
        public let token: String

        public init(url: URL, token: String) { self.url = url; self.token = token }

        static let defaultURL = "https://hub.example.com"

        /// `LOOPGRID_HUB_URL` y `LOOPGRID_HUB_TOKEN`, del entorno o de un fichero con líneas CLAVE=valor
        /// (el mismo que usan los scripts de `hub/`). nil si no hay token.
        public static func load() -> Config? {
            var found = ProcessInfo.processInfo.environment
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            for file in [".config/loopgrid/hub.env", "~/.config/loopgrid/hub.env"] {
                guard let text = try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8) else { continue }
                for (k, v) in parse(text) where found[k, default: ""].isEmpty { found[k] = v }
            }
            guard let token = found["LOOPGRID_HUB_TOKEN"], !token.isEmpty,
                  let url = URL(string: found["LOOPGRID_HUB_URL"] ?? defaultURL), url.host != nil else { return nil }
            return Config(url: url, token: token)
        }

        /// Solo las claves del hub: el resto del fichero ni se guarda.
        static func parse(_ text: String) -> [String: String] {
            var out: [String: String] = [:]
            for raw in text.split(whereSeparator: \.isNewline) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
                guard let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                guard key == "LOOPGRID_HUB_URL" || key == "LOOPGRID_HUB_TOKEN" else { continue }
                out[key] = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t'\""))
            }
            return out
        }
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    private struct Reply: Decodable { let id: String; let title: String; let page: String; let expires: Double }

    public static func upload(_ file: URL, title: String, config: Config) async throws -> SharedLink {
        let data = try Data(contentsOf: file)
        // El nombre del fichero no viaja: solo su tipo y el título elegido.
        var r = request(config, "v1/share/trozo.\(file.pathExtension.lowercased())", "PUT")
        r.setValue(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "X-Sha256")
        r.setValue(title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "", forHTTPHeaderField: "X-Title")
        let (body, response) = try await URLSession.shared.upload(for: r, from: data)
        try check(response, body)
        let reply = try JSONDecoder().decode(Reply.self, from: body)
        guard let page = URL(string: reply.page, relativeTo: config.url)?.absoluteURL else { throw Failure(description: "respuesta rara del servidor") }
        return SharedLink(id: reply.id, title: reply.title, url: page, expires: Date(timeIntervalSince1970: reply.expires))
    }

    /// Retira el enlace. Si ya no existía (caducó), también vale.
    public static func remove(_ id: String, config: Config) async throws {
        let (body, response) = try await URLSession.shared.data(for: request(config, "v1/share/\(id)", "DELETE"))
        if (response as? HTTPURLResponse)?.statusCode == 404, String(data: body, encoding: .utf8)?.contains("no existe") == true { return }
        try check(response, body)
    }

    private static func request(_ c: Config, _ path: String, _ method: String) -> URLRequest {
        var r = URLRequest(url: c.url.appendingPathComponent(path))
        r.httpMethod = method
        r.timeoutInterval = 60
        r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
        return r
    }

    private static func check(_ response: URLResponse, _ body: Data) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(code) else { return }
        if code == 404 || code == 405 { throw Failure(description: "el servidor aún no sabe compartir: hay que actualizar y reiniciar el hub") }
        let said = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String
        throw Failure(description: said ?? "el servidor contestó \(code)")
    }
}
