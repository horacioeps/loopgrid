import Foundation
import LoopGridCore

/// `prepare-scapes SESIÓN… | --todas [--parte I/N] [--lista] [--fuera CARPETA]`: deja hechos los PAISAJES de cada
/// canción antes de abrirla. Con --todas, la última versión de cada una. Nunca toca las que ya tienen alguno.
/// --lista enseña lo que haría sin escribir; --fuera escribe en otra carpeta (pruebas).
enum PrepareCLI {
    static func run(_ rest: [String]) throws -> Int32 {
        setlinebuf(stdout)
        var urls = CLI.positional(rest.filter { !["--todas", "--lista"].contains($0) }).map(DupesCLI.sessionURL)
        if rest.contains("--todas") { urls = latest() }
        if let p = CLI.option(rest, "--parte")?.split(separator: "/").compactMap({ Int($0) }), p.count == 2, p[1] > 0 {
            urls = urls.enumerated().filter { $0.offset % p[1] == p[0] }.map(\.element)
        }
        guard !urls.isEmpty else { throw CLI.usage }
        if let d = CLI.option(rest, "--fuera") { LandscapeRecorder.directory = URL(fileURLWithPath: d, isDirectory: true) }
        let dry = rest.contains("--lista"), library = SampleLibrary(sessionDirs: [], folders: [])
        library.use(SampleIndex.load(SampleIndex.defaultURL))
        var failed = 0
        for url in urls {
            autoreleasepool {
                let name = url.deletingPathExtension().lastPathComponent, t0 = Date()
                guard let file = AppModel.read(url) else { print("MAL   \(name): no se puede leer"); failed += 1; return }
                let s = SessionController(mixer: Mixer(sampleRate: 48000), synchronous: true)
                s.useCache = true
                s.scapes.persist = false
                s.scapes.open(name)
                guard s.scapes.scapes.isEmpty else { print("YA    \(name): \(s.scapes.scapes.count) paisajes"); return }
                s.suggest.library = library
                s.restore(file)
                s.suggest.measureMissing()
                s.scapes.persist = !dry
                let n = s.scapes.prepareNow(), links = s.scapes.currentLinks()
                s.scapes.flush()
                LandscapeRecorder.waitWrites()
                if n == 0 { failed += 1 }
                let by = Dictionary(uniqueKeysWithValues: s.scapes.scapes.map { ($0.id, $0.title ?? "") })
                let ready = links.filter { l in s.scapes.moves.contains { $0.from == l.a && $0.to == l.b } }
                print("\(n == 0 ? "NADA " : "BIEN ") \(name): \(n) paisajes, \(ready.count) pasos preparados (nota media \(ready.isEmpty ? 0 : ready.map(\.score).reduce(0, +) / ready.count)) y \(links.count - ready.count) posibles · \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
                if dry { print("      " + s.scapes.scapes.map { "#\($0.id) \($0.title ?? "")(\($0.trackCount))" }.joined(separator: " ") + "\n      " + ready.map { "\(by[$0.a]!)→\(by[$0.b]!) \($0.score)" }.joined(separator: ", ")) }
            }
        }
        return failed == 0 ? 0 : 1
    }

    /// La última versión de cada sesión: «night-drive (v4)», no «night-drive (v3)».
    static func latest() -> [URL] {
        let dir = SampleLibrary.musicDir.appendingPathComponent("Sesiones")
        let all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        var best: [String: (Int, URL)] = [:]
        for u in all {
            let n = u.deletingPathExtension().lastPathComponent
            var base = n, v = 0
            if n.hasSuffix(")"), let r = n.range(of: " (v", options: .backwards), let k = Int(n[r.upperBound...].dropLast()) { base = String(n[..<r.lowerBound]); v = k }
            if (best[base]?.0 ?? -1) < v { best[base] = (v, u) }
        }
        return best.values.map(\.1).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
