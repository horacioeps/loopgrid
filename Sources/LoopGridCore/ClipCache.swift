import CryptoKit
import Foundation

/// Caché en disco de análisis y clips warpeados: el segundo arranque no recalcula nada.
///
/// La clave lleva el fichero (ruta, tamaño, fecha) y el propio ejecutable (tamaño y
/// fecha). Cualquier build nueva invalida todo sola: una caché que sobrevive a un
/// cambio de algoritmo enseña resultados viejos como si fueran nuevos.
public enum ClipCache {
    public static var directory: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/LoopGrid/clips", isDirectory: true)
        #else
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("clips", isDirectory: true)
        #endif
    }

    static let buildStamp: String = {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let attrs = try? FileManager.default.attributesOfItem(atPath: exe.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int(date))"
    }()

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Identifica el fichero de audio tal como está ahora, a una frecuencia de trabajo.
    public static func fileKey(_ url: URL, sampleRate: Double) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(size)|\(Int(date))|\(Int(sampleRate))|\(buildStamp)"
    }

    struct AnalysisEntry: Codable {
        var analysis: SampleAnalysis
        var frames: Int
    }

    public static func analysis(_ fileKey: String, kind: SampleKind?) -> (analysis: SampleAnalysis, frames: Int)? {
        let url = directory.appendingPathComponent(hash("a|\(fileKey)|\(kind?.rawValue ?? "auto")") + ".json")
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(AnalysisEntry.self, from: data) else { return nil }
        touch(url)
        return (entry.analysis, entry.frames)
    }

    public static func storeAnalysis(_ fileKey: String, kind: SampleKind?, analysis: SampleAnalysis, frames: Int) {
        let url = directory.appendingPathComponent(hash("a|\(fileKey)|\(kind?.rawValue ?? "auto")") + ".json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(AnalysisEntry(analysis: analysis, frames: frames)).write(to: url)
    }

    static func clipURL(_ fileKey: String, plan: WarpPlan) -> URL {
        // Claves ordenadas: sin esto el orden cambia entre ejecuciones y la caché nunca acierta.
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let planText = (try? enc.encode(plan)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return directory.appendingPathComponent(hash("c|\(fileKey)|\(planText)") + ".f32")
    }

    /// Canal izquierdo y luego el derecho, Float32 crudo.
    public static func clip(_ fileKey: String, plan: WarpPlan, sampleRate: Double) -> StereoBuffer? {
        let url = clipURL(fileKey, plan: plan)
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
              data.count == plan.outFrames * 8 else { return nil }
        touch(url)
        var buffer = StereoBuffer(frames: plan.outFrames, sampleRate: sampleRate)
        data.withUnsafeBytes { raw in
            let f = raw.bindMemory(to: Float.self)
            buffer.left.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: f.baseAddress!, count: plan.outFrames) }
            buffer.right.withUnsafeMutableBufferPointer {
                $0.baseAddress!.update(from: f.baseAddress! + plan.outFrames, count: plan.outFrames)
            }
        }
        return buffer
    }

    public static func storeClip(_ fileKey: String, plan: WarpPlan, buffer: StereoBuffer) {
        guard buffer.frames == plan.outFrames else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var data = Data(capacity: buffer.frames * 8)
        buffer.left.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: $0.baseAddress, count: $0.count)) }
        buffer.right.withUnsafeBufferPointer { data.append(UnsafeBufferPointer(start: $0.baseAddress, count: $0.count)) }
        try? data.write(to: clipURL(fileKey, plan: plan))
    }

    static func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Tope de la caché: el Mac tiene disco de sobra; el iPad no.
    public static var defaultLimit: Int64 {
        #if os(macOS)
        2_000_000_000
        #else
        1_000_000_000
        #endif
    }

    /// Fichero con la build que escribió la caché. Las claves llevan la build, así que lo de
    /// otra build no se vuelve a leer nunca: se borra entero en vez de esperar al tope.
    static var stampURL: URL { directory.appendingPathComponent("build.txt") }

    /// Borra lo de builds anteriores y deja el resto por debajo de `maxBytes`, quitando primero
    /// lo que lleva más tiempo sin usarse.
    public static func prune(maxBytes: Int64 = defaultLimit) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = try? String(contentsOf: stampURL, encoding: .utf8)
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        let cached = files.filter { $0.lastPathComponent != stampURL.lastPathComponent }
        if previous != buildStamp {
            var bytes: Int64 = 0
            for url in cached {
                bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                try? fm.removeItem(at: url)
            }
            try? buildStamp.write(to: stampURL, atomically: true, encoding: .utf8)
            if !cached.isEmpty { trace("cache", "caché de otra build borrada", ["removed": cached.count, "bytes": bytes]) }
            return
        }
        var entries = cached.compactMap { url -> (URL, Int64, Date)? in
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > maxBytes else { return }
        entries.sort { $0.2 < $1.2 }
        var removed = 0
        for (url, size, _) in entries where total > maxBytes {
            try? fm.removeItem(at: url)
            total -= size
            removed += 1
        }
        trace("cache", "caché recortada", ["removed": removed, "bytes": total])
    }
}
