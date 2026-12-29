import Foundation
import LoopGridCore

/// `fp` and `fp-test`: the fingerprints of a sample and their tests.
enum FingerprintCLI {
    /// `fp FICHERO | SESIÓN PISTA ESCENA [--json]`: the five fingerprints, their size and time taken.
    static func show(_ rest: [String]) throws -> Int32 {
        let source = try SimilarCLI.query(CLI.positional(rest))
        let t0 = Date()
        let f = try FeatureExtractor.extract(source)
        let ms = Date().timeIntervalSince(t0) * 1000
        guard let fp = f.fp else { return 1 }
        print("“\(f.name)” · \(f.role.title) · \(SimilarCLI.fmt(f))")
        print("grid: \(f.bpm.map { "\(Int($0.rounded())) BPM" } ?? "no tempo (120)") · "
              + "\(f.beats.map { String(format: "%.0f beats", $0) } ?? "?") · measured in \(Int(ms)) ms")
        print(fp.describe())
        if rest.contains("--json") { print(CLI.json(fp)) }
        return 0
    }

    /// `fp-test [--reales 30]`: synthetic + real loops from Canciones.
    static func test(_ rest: [String]) throws -> Int32 {
        let wanted = Int(CLI.option(rest, "--reales") ?? "30") ?? 30
        let (sessions, folders) = SimilarCLI.library(rest)
        let all = SampleIndex.sources(sessionDirs: sessions, folders: folders).map(\.path)
            .filter { FileManager.default.fileExists(atPath: $0) }
        // Spread across the whole library, always the same ones.
        let step = max(1, all.count / max(1, wanted))
        let files = stride(from: 0, to: all.count, by: step).prefix(wanted).map { URL(fileURLWithPath: all[$0]) }
        print("fp-test: synthetic + \(files.count) real samples (of \(all.count))")
        let checks = FingerprintTest.run(realFiles: files, saveDir: CLI.option(rest, "--guardar").map(SimilarCLI.expand))
        print("")
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
