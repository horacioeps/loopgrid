import Foundation
import LoopGridCore

/// `index`, `similar` and `similar-test`: the similarity library from the terminal.
enum SimilarCLI {
    static func expand(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }

    /// All the values of an option that can be repeated (`--dir A --dir B`).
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
        print("\(sources.count) samples (\(old.entries.count) already in the index); \(workers) threads, at most \(Int(budget)) s")
        var shown = 0
        let lock = NSLock()
        let (index, report) = SampleIndex.update(old, sources: sources, workers: workers,
                                                 deadline: Date().addingTimeInterval(budget)) { done, total in
            lock.lock(); defer { lock.unlock() }
            if done - shown >= 200 || done == total { shown = done; print("  measured \(done)/\(total)") }
        }
        try index.save(url)
        print("""
        index: \(url.path)
        \(index.entries.count) samples · \(report.kept) unchanged · \(report.computed) measured · \(report.removed) removed · \
        \(report.failed) failed · \(report.pending) pending · \(String(format: "%.1f", report.seconds)) s
        """)
        for e in report.errors { print("  failure: \(e)") }
        var byRole: [SampleRole: Int] = [:]
        for e in index.entries { byRole[e.role, default: 0] += 1 }
        print("by kind: " + SampleRole.allCases.compactMap { r in byRole[r].map { "\(r.title) \($0)" } }.joined(separator: " · "))
        if report.pending > 0 { print("\(report.pending) left: run `LoopGrid index` again to continue") }
        return report.failed > 0 && report.computed == 0 && report.kept == 0 ? 1 : 0
    }

    /// File, or session (name in Sessions or path to the .json) + track + scene, counted from 1.
    static func query(_ pos: [String]) throws -> SampleSource {
        guard let first = pos.first else { throw CLI.usage }
        let asFile = expand(first)
        if AudioIO.supportedExtensions.contains(asFile.pathExtension.lowercased()) {
            guard FileManager.default.fileExists(atPath: asFile.path) else { throw fail("\(asFile.path) does not exist") }
            return SampleSource(path: asFile.path)
        }
        guard pos.count >= 3, let t = Int(pos[1]), let s = Int(pos[2]) else {
            throw fail("usage: similar FILE | similar SESSION TRACK SCENE (track and scene from 1)")
        }
        var url = asFile
        if url.pathExtension != "json" {
            url = SampleLibrary.musicDir.appendingPathComponent("Sesiones").appendingPathComponent(first + ".json")
        }
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        guard let slot = file.slots.first(where: { $0.track == t - 1 && $0.scene == s - 1 }) else {
            throw fail("the cell at track \(t), scene \(s) of “\(url.deletingPathExtension().lastPathComponent)” is empty")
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
        // By fingerprints: `--por ritmo=0.7,timbre=0.3` or `--solo armonia`.
        var weights: Fingerprints.Weights?
        for name in ["--por", "--solo"] {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { continue }
            let text = args[i + 1]
            if name == "--solo" {
                guard let k = Fingerprints.Kind.parse(text) else { throw fail("--solo ritmo|timbre|armonia|dinamica|exacto") }
                weights = .only(k)
            } else {
                guard let w = Fingerprints.Weights.parse(text) else { throw fail("--por ritmo=0.7,timbre=0.3 (ritmo timbre armonia dinamica exacto: rhythm, timbre, harmony, dynamics, exact; from -1 to 1)") }
                weights = w
            }
            args.removeSubrange(i...(i + 1))
        }
        let source = try query(CLI.positional(args))
        let index = SampleIndex.load(indexURL(args))
        if index.entries.isEmpty { print("warning: empty index at \(indexURL(args).path); run `LoopGrid index` first") }
        var q = index.entries.first { $0.path == source.path }
        if q == nil || (weights != nil && q?.fp == nil) { q = try FeatureExtractor.extract(source) }
        guard let q else { return 1 }
        let role = CLI.option(args, "--tipo").flatMap { SampleRole.from(text: $0) }
        print("“\(q.name)” · \(q.role.title) · \(q.group) · \(fmt(q))")
        if let weights {
            let withFp = index.entries.filter { $0.fp != nil }.count
            print("by fingerprints: \(weights.text) · \(withFp) of \(index.entries.count) with fingerprints")
            let found = Fingerprints.nearest(to: q, in: index.entries, weights: weights, count: count) {
                $0.path != q.path && (role == nil || $0.role == role)
            }
            for (i, n) in found.enumerated() {
                let e = n.entry
                print(String(format: "%2d. %3.0f %%  ", i + 1, n.match.total * 100) + "\(e.role.title) · \(e.group) · “\(e.name)” · \(fmt(e))")
                print("           " + n.match.reasons(weights).joined(separator: ", "))
            }
            return 0
        }
        let matches = Similarity.nearest(to: q, in: index.entries, count: count, audioOnly: audioOnly) {
            $0.path != q.path && (role == nil || $0.role == role)
        }
        for (i, m) in matches.enumerated() {
            let e = m.entry
            print(String(format: "%2d. %5.2f  ", i + 1, m.distance) + "\(e.role.title) · \(e.group) · “\(e.name)” · \(fmt(e))")
            print("           " + m.reasons.joined(separator: ", "))
        }
        return 0
    }

    static func fmt(_ e: SampleFeatures) -> String {
        var parts: [String] = []
        if let b = e.bpm { parts.append("\(Int(b.rounded())) BPM") }
        parts.append(e.tonal ? (e.key ?? "–") : "no key")
        if let d = e.density { parts.append(String(format: "%.1f hits/beat", d)) }
        parts.append(String(format: "%.0f Hz", e.centroid))
        parts.append(String(format: "lows %.0f %%", e.bass * 100))
        return parts.joined(separator: " · ")
    }

    /// `similar-test [--index F] [--variantes 30] [--sesion NOMBRE]`
    static func test(_ rest: [String]) throws -> Int32 {
        var index = SampleIndex.load(indexURL(rest))
        if index.entries.isEmpty {
            // Without an index: built in a temporary folder (the real one is not touched).
            let (sessions, folders) = library(rest)
            print("no index: measuring the sessions and grids (read-only)…")
            index = SampleIndex.update(SampleIndex(), sources: SampleIndex.sources(sessionDirs: sessions, folders: folders),
                                       workers: max(2, ProcessInfo.processInfo.activeProcessorCount - 2)).0
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-similares-\(CLI.stamp()).json")
            try? index.save(tmp)
            print("temporary index: \(tmp.path)")
        }
        let variants = Int(CLI.option(rest, "--variantes") ?? "60") ?? 60
        let session = CLI.option(rest, "--sesion") ?? "night-drive (v1)"
        let sessionURL = SampleLibrary.musicDir.appendingPathComponent("Sesiones/\(session).json")
        let checks = SimilarTest.run(index: index, variants: variants, sessionFile: sessionURL)
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
