import Foundation
import os

/// Trazas en JSONL: una línea por evento, legibles por máquina.
///
/// Es la pieza que permite depurar sin quien toca delante: cada carga, análisis,
/// warp, lanzamiento y estadística del hilo de audio queda escrita con sus
/// números, y luego se filtra con `jq` o se compara entre ejecuciones.
/// Ficheros en ~/Library/Logs/LoopGrid/<tag>-<fecha>.jsonl y un enlace
/// `latest-<tag>.jsonl` al último.
///
/// Nunca se llama desde el hilo de audio: el mezclador manda eventos por una
/// cola sin bloqueo y es el hilo principal quien los traza.
public final class Trace: @unchecked Sendable {
    public static let shared = Trace()

    private let queue = DispatchQueue(label: "loopgrid.trace")
    private var handle: FileHandle?
    public private(set) var fileURL: URL?
    /// Repite cada línea por stderr (lo activan los subcomandos de CLI con --verbose).
    public var echoToStderr = false
    private let start = Date()
    private let osLog = Logger(subsystem: "io.github.horacioeps.loopgrid", category: "trace")

    public static var defaultDirectory: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/LoopGrid", isDirectory: true)
        #else
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
        #endif
    }

    public func open(tag: String, directory: URL? = nil) {
        let dir = directory ?? Self.defaultDirectory
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("\(tag)-\(formatter.string(from: Date())).jsonl")
        fm.createFile(atPath: url.path, contents: nil)
        queue.sync {
            handle = try? FileHandle(forWritingTo: url)
            fileURL = url
        }

        let latest = dir.appendingPathComponent("latest-\(tag).jsonl")
        try? fm.removeItem(at: latest)
        try? fm.createSymbolicLink(at: latest, withDestinationURL: url)
        prune(directory: dir, tag: tag, keep: 40)
    }

    public func log(_ category: String, _ message: String, _ fields: [String: Any] = [:]) {
        let t = Date().timeIntervalSince(start)
        queue.async { [self] in
            var line: [String: Any] = ["t": (t * 1000).rounded() / 1000, "cat": category, "msg": message]
            for (k, v) in fields { line[k] = Self.sanitize(v) }
            guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
                return
            }
            handle?.write(data)
            handle?.write(Data([0x0A]))
            if echoToStderr {
                FileHandle.standardError.write(data)
                FileHandle.standardError.write(Data([0x0A]))
            }
            if category == "error" { osLog.error("\(message, privacy: .public)") }
        }
    }

    public func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    /// JSONSerialization revienta con NaN, infinitos y tipos propios: todo pasa por aquí.
    static func sanitize(_ value: Any) -> Any {
        switch value {
        case let v as Double: return v.isFinite ? (v * 1e6).rounded() / 1e6 : String(describing: v)
        case let v as Float: return sanitize(Double(v))
        case let v as Int: return v
        case let v as Int64: return v
        case let v as Bool: return v
        case let v as String: return v
        case let v as [Any]: return v.map(sanitize)
        case let v as [String: Any]: return v.mapValues(sanitize)
        case let v as URL: return v.path
        case let v as Encodable:
            if let data = try? JSONEncoder().encode(AnyEncodable(v)),
               let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                return obj
            }
            return String(describing: v)
        default: return String(describing: value)
        }
    }

    private func prune(directory: URL, tag: String, keep: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let mine = files.filter { $0.hasPrefix("\(tag)-") && $0.hasSuffix(".jsonl") }.sorted()
        for name in mine.dropLast(keep) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

private struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

public func trace(_ category: String, _ message: String, _ fields: [String: Any] = [:]) {
    Trace.shared.log(category, message, fields)
}

/// Mide lo que tarda un bloque y lo devuelve en milisegundos.
public func measureMs<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let t0 = DispatchTime.now().uptimeNanoseconds
    let result = try body()
    let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
    return (result, (ms * 100).rounded() / 100)
}
