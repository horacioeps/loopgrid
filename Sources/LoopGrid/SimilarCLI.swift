import Foundation
import LoopGridCore

/// `index`, `similar` y `similar-test`: la librería de parecidos desde la terminal.
enum SimilarCLI {
    static func expand(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }

    /// Todos los valores de una opción que se puede repetir (`--dir A --dir B`).
    static func options(_ args: [String], _ name: String) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == name, i + 1 < args.count { out.append(args[i + 1]); i += 2 } else { i += 1 }
        }
        return out
    }

    static func indexURL(_ rest: [String]) -> URL {
        CLI.option(rest, "--index").map(expand) ?? SampleIndex.defaultURL
    }

    static func library(_ rest: [String]) -> (sessions: [URL], folders: [URL]) {
        let music = SampleLibrary.musicDir
        let sessions = options(rest, "--sesiones").map(expand)
        let dirs = options(rest, "--dir").map(expand)
        return (sessions.isEmpty ? [music.appendingPathComponent("Sesiones")] : sessions,
                dirs.isEmpty && sessions.isEmpty ? [music.appendingPathComponent("Canciones")] : dirs)
    }

    /// `index [--index F] [--sesiones DIR]… [--dir DIR]… [--max-seconds 600] [--workers N]`
    static func index(_ rest: [String]) throws -> Int32 {
        let url = indexURL(rest)
        let (sessions, folders) = library(rest)
        let old = SampleIndex.load(url)
        let sources = SampleIndex.sources(sessionDirs: sessions, folders: folders)
        let budget = Double(CLI.option(rest, "--max-seconds") ?? "600") ?? 600
        let workers = Int(CLI.option(rest, "--workers") ?? "") ?? max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
        print("\(sources.count) samples (\(old.entries.count) ya en el índice); \(workers) hilos, máximo \(Int(budget)) s")
        var shown = 0
        let lock = NSLock()
        let (index, report) = SampleIndex.update(old, sources: sources, workers: workers,
                                                 deadline: Date().addingTimeInterval(budget)) { done, total in
            lock.lock(); defer { lock.unlock() }
            if done - shown >= 200 || done == total { shown = done; print("  medidos \(done)/\(total)") }
        }
        try index.save(url)
        print("""
        índice: \(url.path)
        \(index.entries.count) samples · \(report.kept) sin cambios · \(report.computed) medidos · \(report.removed) quitados · \
        \(report.failed) fallidos · \(report.pending) pendientes · \(String(format: "%.1f", report.seconds)) s
        """)
        for e in report.errors { print("  fallo: \(e)") }
        var byRole: [SampleRole: Int] = [:]
        for e in index.entries { byRole[e.role, default: 0] += 1 }
        print("por tipo: " + SampleRole.allCases.compactMap { r in byRole[r].map { "\(r.title) \($0)" } }.joined(separator: " · "))
        if report.pending > 0 { print("quedan \(report.pending): vuelve a lanzar `LoopGrid index` para seguir") }
        return report.failed > 0 && report.computed == 0 && report.kept == 0 ? 1 : 0
    }

    /// Fichero, o sesión (nombre en Sesiones o ruta al .json) + pista + escena, contadas desde 1.
    static func query(_ pos: [String]) throws -> SampleSource {
        guard let first = pos.first else { throw CLI.usage }
        let asFile = expand(first)
        if AudioIO.supportedExtensions.contains(asFile.pathExtension.lowercased()) {
            guard FileManager.default.fileExists(atPath: asFile.path) else { throw fail("no existe \(asFile.path)") }
            return SampleSource(path: asFile.path)
        }
        guard pos.count >= 3, let t = Int(pos[1]), let s = Int(pos[2]) else {
            throw fail("uso: similar FICHERO | similar SESIÓN PISTA ESCENA (pista y escena desde 1)")
        }
        var url = asFile
        if url.pathExtension != "json" {
            url = SampleLibrary.musicDir.appendingPathComponent("Sesiones").appendingPathComponent(first + ".json")
        }
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        guard let slot = file.slots.first(where: { $0.track == t - 1 && $0.scene == s - 1 }) else {
            throw fail("la casilla pista \(t), escena \(s) de «\(url.deletingPathExtension().lastPathComponent)» está vacía")
        }
        return SampleSource(path: slot.path, track: t - 1 < file.tracks.count ? file.tracks[t - 1].name : nil)
    }

    static func fail(_ text: String) -> Error { NSError(domain: "similar", code: 2, userInfo: [NSLocalizedDescriptionKey: text]) }

    /// `similar FICHERO | SESIÓN PISTA ESCENA [-n 8] [--index F] [--audio] [--tipo bajo]`
    static func similar(_ rest: [String]) throws -> Int32 {
        var args = rest
        var count = 8
        if let i = args.firstIndex(of: "-n"), i + 1 < args.count {
            count = Int(args[i + 1]) ?? 8
            args.removeSubrange(i...(i + 1))
        }
        let audioOnly = args.contains("--audio")
        args.removeAll { $0 == "--audio" }
        // Por huellas: `--por ritmo=0.7,timbre=0.3` o `--solo armonia`.
        var weights: Fingerprints.Weights?
        for name in ["--por", "--solo"] {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { continue }
            let text = args[i + 1]
            if name == "--solo" {
                guard let k = Fingerprints.Kind.parse(text) else { throw fail("--solo ritmo|timbre|armonia|dinamica|exacto") }
                weights = .only(k)
            } else {
                guard let w = Fingerprints.Weights.parse(text) else { throw fail("--por ritmo=0.7,timbre=0.3 (ritmo timbre armonia dinamica exacto, de -1 a 1)") }
                weights = w
            }
            args.removeSubrange(i...(i + 1))
        }
        let source = try query(CLI.positional(args))
        let index = SampleIndex.load(indexURL(args))
        if index.entries.isEmpty { print("aviso: índice vacío en \(indexURL(args).path); lanza antes `LoopGrid index`") }
        var q = index.entries.first { $0.path == source.path }
        if q == nil || (weights != nil && q?.fp == nil) { q = try FeatureExtractor.extract(source) }
        guard let q else { return 1 }
        let role = CLI.option(args, "--tipo").flatMap { SampleRole.from(text: $0) }
        print("«\(q.name)» · \(q.role.title) · \(q.group) · \(fmt(q))")
        if let weights {
            let withFp = index.entries.filter { $0.fp != nil }.count
            print("por huellas: \(weights.text) · \(withFp) de \(index.entries.count) con huellas")
            let found = Fingerprints.nearest(to: q, in: index.entries, weights: weights, count: count) {
                $0.path != q.path && (role == nil || $0.role == role)
            }
            for (i, n) in found.enumerated() {
                let e = n.entry
                print(String(format: "%2d. %3.0f %%  ", i + 1, n.match.total * 100) + "\(e.role.title) · \(e.group) · «\(e.name)» · \(fmt(e))")
                print("           " + n.match.reasons(weights).joined(separator: ", "))
            }
            return 0
        }
        let matches = Similarity.nearest(to: q, in: index.entries, count: count, audioOnly: audioOnly) {
            $0.path != q.path && (role == nil || $0.role == role)
        }
        for (i, m) in matches.enumerated() {
            let e = m.entry
            print(String(format: "%2d. %5.2f  ", i + 1, m.distance) + "\(e.role.title) · \(e.group) · «\(e.name)» · \(fmt(e))")
            print("           " + m.reasons.joined(separator: ", "))
        }
        return 0
    }

    static func fmt(_ e: SampleFeatures) -> String {
        var parts: [String] = []
        if let b = e.bpm { parts.append("\(Int(b.rounded())) BPM") }
        parts.append(e.tonal ? (e.key ?? "–") : "sin tono")
        if let d = e.density { parts.append(String(format: "%.1f at/t", d)) }
        parts.append(String(format: "%.0f Hz", e.centroid))
        parts.append(String(format: "graves %.0f %%", e.bass * 100))
        return parts.joined(separator: " · ")
    }

    /// `similar-test [--index F] [--variantes 30] [--sesion NOMBRE]`
    static func test(_ rest: [String]) throws -> Int32 {
        var index = SampleIndex.load(indexURL(rest))
        if index.entries.isEmpty {
            // Sin índice: se hace en una carpeta temporal (no se toca el de verdad).
            let (sessions, folders) = library(rest)
            print("sin índice: midiendo las sesiones y las parrillas (solo lectura)…")
            index = SampleIndex.update(SampleIndex(), sources: SampleIndex.sources(sessionDirs: sessions, folders: folders),
                                       workers: max(2, ProcessInfo.processInfo.activeProcessorCount - 2)).0
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-similares-\(CLI.stamp()).json")
            try? index.save(tmp)
            print("índice temporal: \(tmp.path)")
        }
        let variants = Int(CLI.option(rest, "--variantes") ?? "60") ?? 60
        let session = CLI.option(rest, "--sesion") ?? "night-drive (v1)"
        let sessionURL = SampleLibrary.musicDir.appendingPathComponent("Sesiones/\(session).json")
        let checks = SimilarTest.run(index: index, variants: variants, sessionFile: sessionURL)
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
