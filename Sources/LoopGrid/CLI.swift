import Foundation
import LoopGridCore

/// Debug subcommands. Everything goes to stdout as readable text and also
/// as JSON inside the output folder, to compare between runs.
enum CLI {
    static let commands = ["selftest", "analyze", "corpus", "render", "warp", "check", "library", "play-session", "session-diff", "export-als", "serve", "remote-test", "ui-snapshot", "lcxl3-test", "fx-test", "drums-test", "impro", "index", "similar", "similar-test", "clone-test", "search", "search-test", "column-map", "dupes", "dupes-test", "prepare-scapes", "scapes-test", "morph-test", "play-test", "voice-test", "share-link", "mcp", "beat-test", "fp", "fp-test", "decks-test", "phones-test", "keys-test", "help-test", "lag-test", "link-test", "link-pad", "tablet-test", "tablet-serve", "create-test", "arrange", "song-map", "combos", "song-info", "open-music", "help"]

    static var cacheDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/LoopGrid", isDirectory: true)
    }

    static func option(_ args: [String], _ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func positional(_ args: [String]) -> [String] {
        var out: [String] = []
        var skip = false
        for a in args {
            if skip { skip = false; continue }
            if a.hasPrefix("--") {
                if !["--verbose", "--dump-clips"].contains(a) { skip = true }
                continue
            }
            out.append(a)
        }
        return out
    }

    static func json(_ value: some Encodable) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? String(data: enc.encode(value), encoding: .utf8)) ?? "{}"
    }

    static func write(_ value: some Encodable, to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(value).write(to: url)
    }

    static func printChecks(_ checks: [CheckResult]) {
        for c in checks {
            let v = c.value.map { String(format: "%.3f", $0) } ?? ""
            print("\(c.pass ? "PASS" : "FAIL")  \(c.name)  \(v)\(c.limit.map { "  [\($0)]" } ?? "")  — \(c.detail)")
        }
        let failed = checks.filter { !$0.pass }.count
        print("\n\(checks.count - failed)/\(checks.count) checks passed\(failed > 0 ? ", \(failed) FAILED" : "")")
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    static func run(_ args: [String]) -> Int32 {
        let command = args[0]
        let rest = Array(args.dropFirst())
        Trace.shared.open(tag: "cli-\(command)")
        Trace.shared.echoToStderr = rest.contains("--verbose")
        trace("app", "cli", ["args": args])
        defer { Trace.shared.flush() }
        // Variants of the key detector, to compare against the corpus.
        if let v = option(rest, "--fifth").flatMap(Double.init) { KeyDetector.defaultParams.fifthWeight = v }
        if let v = option(rest, "--third").flatMap(Double.init) { KeyDetector.defaultParams.thirdWeight = v }
        if let v = option(rest, "--fmin").flatMap(Double.init) { KeyDetector.defaultParams.fMin = v }
        if let v = option(rest, "--tonal").flatMap(Double.init) { KeyDetector.minTonalness = v }
        if let v = option(rest, "--profile") { KeyDetector.defaultProfile = KeyDetector.profile(v) }

        do {
            switch command {
            case "selftest":
                let out = option(rest, "--out").map { URL(fileURLWithPath: $0) } ?? cacheDir.appendingPathComponent("selftest-\(stamp())")
                let checks = try SelfTest.run(outDir: out)
                write(checks, to: out.appendingPathComponent("report.json"))
                printChecks(checks)
                print("output: \(out.path)\ntraces: \(Trace.shared.fileURL?.path ?? "-")")
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "analyze":
                let sr = Double(option(rest, "--rate") ?? "48000") ?? 48000
                let kind = option(rest, "--kind").flatMap(SampleKind.init(rawValue:))
                for path in positional(rest) {
                    let url = URL(fileURLWithPath: path)
                    let buffer = try AudioIO.load(url: url, targetRate: sr)
                    let a = Analyzer.analyze(buffer, name: url.lastPathComponent, forcedKind: kind)
                    print(json(a))
                }
                return 0

            case "corpus":
                let dirs = positional(rest).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                var files = Corpus.files(in: dirs)
                if let l = option(rest, "--limit").flatMap(Int.init) { files = Array(files.prefix(l)) }
                let outURL = option(rest, "--out").map { URL(fileURLWithPath: $0) }
                    ?? cacheDir.appendingPathComponent("corpus-\(stamp()).jsonl")
                try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: outURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: outURL)
                var rows: [Corpus.Row] = []
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: files.count) { i in
                    guard let row = Corpus.evaluate(files[i]) else { return }
                    lock.lock()
                    rows.append(row)
                    handle.write((json(row) + "\n").data(using: .utf8)!)
                    lock.unlock()
                }
                try handle.close()
                rows.sort { $0.file < $1.file }
                if rest.contains("--show-wrong") {
                    for r in rows where r.tempoResult != "exact" && r.tempoResult != "n/a" {
                        print("TEMPO \(r.tempoResult)  expected \(r.truth.bpm ?? 0)  got \(String(format: "%.2f", r.bpm ?? 0)) (free \(String(format: "%.2f", r.freeBpm ?? 0)), \(r.method ?? ""), \(r.beats ?? 0) t, \(String(format: "%.2f", r.duration)) s)  \((r.file as NSString).lastPathComponent)")
                    }
                    for r in rows where ["wrong", "fifth", "parallel"].contains(r.keyResult) {
                        print("KEY \(r.keyResult)  expected \(r.truth.tonic.map { NoteName.pitchClass($0) } ?? "?")\(r.truth.mode == .minor ? "m" : r.truth.mode == .major ? "" : "?")  got \(r.key ?? "-") (\(r.keyConfidence ?? ""))  \((r.file as NSString).lastPathComponent)")
                    }
                }
                let summary = Corpus.summary(rows)
                let data = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
                print(String(data: data, encoding: .utf8)!)
                print("detail: \(outURL.path)")
                return 0

            case "render":
                guard let path = positional(rest).first else { throw usage }
                let sc = try Scenario.load(URL(fileURLWithPath: path))
                let out = option(rest, "--out").map { URL(fileURLWithPath: $0) }
                    ?? cacheDir.appendingPathComponent("render-\(sc.name ?? "escenario")-\(stamp())")
                let report = try ScenarioRunner.runOffline(sc, outDir: out, dumpClips: rest.contains("--dump-clips"))
                write(report, to: out.appendingPathComponent("report.json"))
                printChecks(report.checks)
                print("render: \(String(format: "%.0f", report.renderMs)) ms for \(sc.seconds) s of audio")
                print("wav: \(report.wav ?? "-")\noutput: \(out.path)\ntraces: \(Trace.shared.fileURL?.path ?? "-")")
                return report.pass ? 0 : 1

            case "warp":
                guard let path = positional(rest).first, let bpm = option(rest, "--bpm").flatMap(Double.init),
                      let key = option(rest, "--key").flatMap(MusicalKey.parse) else { throw usage }
                let url = URL(fileURLWithPath: path)
                let sr = 48000.0
                let source = try AudioIO.load(url: url, targetRate: sr)
                let kind = option(rest, "--kind").flatMap(SampleKind.init(rawValue:))
                let analysis = Analyzer.analyze(source, name: url.lastPathComponent, forcedKind: kind)
                let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: source.frames, sampleRate: sr,
                                            targetBpm: bpm, targetKey: key, autoPitch: true)
                let warped = try Warper.render(source: source, plan: plan)
                let outURL = option(rest, "--out").map { URL(fileURLWithPath: $0) }
                    ?? cacheDir.appendingPathComponent("warp-\(url.deletingPathExtension().lastPathComponent)-\(Int(bpm))-\(key.short).wav")
                try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try AudioIO.writeWAV(warped, to: outURL)
                print(json(plan))
                printChecks(Checks.warpedClip(source: source, warped: warped, plan: plan, sourceAnalysis: analysis, label: "warp"))
                print("wav: \(outURL.path)")
                return 0

            case "check":
                guard let path = positional(rest).first else { throw usage }
                let url = URL(fileURLWithPath: path)
                let file = try AudioIO.load(url: url, targetRate: 48000)
                var checks = ScenarioRunner.mixChecks(file)
                if let bpm = option(rest, "--bpm").flatMap(Double.init) {
                    let n = file.frames
                    let first = Checks.gridOffsetMs(file, bpm: bpm, range: 0..<(n / 2))
                    let second = Checks.gridOffsetMs(file, bpm: bpm, range: (n / 2)..<n)
                    checks.append(CheckResult("drift between halves", pass: abs(second - first) < 3, value: second - first,
                                              limit: "< 3 ms", "grid: first half \(String(format: "%.1f", first)) ms, second \(String(format: "%.1f", second)) ms"))
                }
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "library":
                let dirs = positional(rest).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                let files = Corpus.files(in: dirs).filter { LibraryPicker.category(for: $0) != nil }
                print("\(files.count) files with a category; analyzing…")
                var cands: [LibraryPicker.Candidate] = []
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: files.count) { i in
                    guard let c = LibraryPicker.candidate(files[i]) else { return }
                    lock.lock(); cands.append(c); lock.unlock()
                }
                cands.sort { $0.path < $1.path }
                let out = option(rest, "--out-dir").map { URL(fileURLWithPath: $0) } ?? cacheDir.appendingPathComponent("library-\(stamp())")
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                write(cands, to: out.appendingPathComponent("candidatos.json"))
                let pick = LibraryPicker.pick(cands, bpm: option(rest, "--bpm").flatMap(Double.init),
                                              key: option(rest, "--key").flatMap(MusicalKey.parse))
                write(pick, to: out.appendingPathComponent("eleccion.json"))
                print("\(cands.count) square loops. Project: \(pick.bpm) BPM, \(pick.key)")
                for (i, col) in pick.columns.enumerated() {
                    let cat = LibraryPicker.Category(rawValue: i)!
                    print("\n[\(i + 1)] \(cat.title) — \(pick.counts[cat.title] ?? 0) candidates")
                    for c in col {
                        print(String(format: "  %5.2f  %6.2f bpm %2d t  %@  — %@", c.score, c.bpm, c.beats,
                                     (c.path as NSString).lastPathComponent, c.notes.joined(separator: ", ")))
                    }
                }
                let session = LibraryPicker.sessionFile(pick)
                let sessionURL = option(rest, "--session").map { URL(fileURLWithPath: $0) } ?? out.appendingPathComponent("sesion.json")
                write(session, to: sessionURL)
                print("\nsession: \(sessionURL.path)")
                return 0

            case "play-session":
                // Goes through a saved session's scenes offline and checks each clip and the mix.
                guard let path = positional(rest).first else { throw usage }
                let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                let sc = Scenario.walkthrough(of: file, secondsPerScene: Double(option(rest, "--seconds") ?? "8") ?? 8)
                let out = option(rest, "--out").map { URL(fileURLWithPath: $0) } ?? cacheDir.appendingPathComponent("play-session-\(stamp())")
                let report = try ScenarioRunner.runOffline(sc, outDir: out, dumpClips: rest.contains("--dump-clips"))
                write(report, to: out.appendingPathComponent("report.json"))
                printChecks(report.checks)
                print("wav: \(report.wav ?? "-")")
                return report.pass ? 0 : 1

            case "impro":
                // Auto improv offline: a long .m4a to listen to, with a report.
                guard let path = positional(rest).first else { throw usage }
                let url = URL(fileURLWithPath: path)
                let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
                let name = url.deletingPathExtension().lastPathComponent
                let minutes = Double(option(rest, "--minutos") ?? "20") ?? 20
                let seed = UInt64(option(rest, "--semilla") ?? "1") ?? 1
                let dir = option(rest, "--out").map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Impro")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // A previous one is never overwritten: _vN.
                let base = "\(name) · semilla \(seed)"
                let v = (1...999).first { !FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(base)_v\($0).m4a").path) } ?? 999
                let audio = dir.appendingPathComponent("\(base)_v\(v).m4a")
                // --aprendido: with the saved stars (or those in a file); --sin-graves: without the low-end rule.
                let memory = rest.contains("--aprendido") ? (option(rest, "--aprendido").flatMap { $0.hasPrefix("--") ? nil : $0 }
                    .flatMap { try? JSONDecoder().decode(ImproMemory.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) } ?? ImproMemory.load())
                    : ImproMemory()
                let report = try ImproRender.run(file: file, name: name, minutes: minutes, seed: seed, out: audio, memory: memory) { impro in
                    impro.avoidLowClash = !rest.contains("--sin-graves")
                    if let v = option(rest, "--graves-clip").flatMap(Double.init) { impro.heavyLow = v }
                    if let v = option(rest, "--graves-mezcla").flatMap(Double.init) { impro.maxMixLow = v }
                    guard rest.contains("--graves") else { return }
                    for c in impro.allCandidates.flatMap({ $0 }) {
                        print(String(format: "lows %3.0f %%  energy %6.1f dB  %@ · %@", c.low * 100, 10 * log10(c.energy + 1e-12),
                                     file.tracks[c.track].name, c.name))
                    }
                }
                write(report, to: dir.appendingPathComponent("\(base)_v\(v).json"))
                try ImproRender.markdown(report).write(to: dir.appendingPathComponent("\(base)_v\(v).md"), atomically: true, encoding: .utf8)
                print("score \(report.score)/100 · \(report.phrases.count) phrases · \(report.renderSeconds) s")
                print("audio: \(audio.path)")
                return 0

            case "fx-test":
                let checks = EffectsTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "phones-test":
                // Speakers and headphones separately. --devices: with this Mac's devices, silently.
                let checks = args.contains("--devices") ? PhonesTest.devices(seconds: option(args, "--seconds").flatMap(Double.init) ?? 5) : PhonesTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "decks-test":
                // Two decks (mashup): shared clock, A's tempo and key, crossfader, no clicks.
                let checks = DecksTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "drums-test":
                // Pads: the engine measured and, with Ableton's kits, one WAV per lesson to hear it.
                let out = option(args, "--out").map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Pads-prueba")
                let checks = DrumsTest.run(outDir: out)
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "index": return try SimilarCLI.index(rest)
            case "similar": return try SimilarCLI.similar(rest)
            case "similar-test": return try SimilarCLI.test(rest)
            case "clone-test":
                // “Clone this clip” with real clips: clone-test DRUMS_FILE BASS_FILE [another one…]
                let checks = CloneTest.run(files: positional(rest))
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1
            case "fp": return try FingerprintCLI.show(rest)
            case "fp-test": return try FingerprintCLI.test(rest)
            case "search": return try SearchCLI.search(rest)
            case "search-test": return try SearchCLI.test(rest)
            case "column-map": return try SearchCLI.columnMap(rest)
            case "dupes": return try DupesCLI.run(rest)
            case "dupes-test": return try DupesCLI.test(rest)

            case "prepare-scapes": return try PrepareCLI.run(rest)

            case "scapes-test":
                // LANDSCAPES alone (they also go in the selftest), in a temporary folder.
                let out = option(rest, "--out").map { URL(fileURLWithPath: $0) } ?? cacheDir.appendingPathComponent("paisajes-\(stamp())")
                let checks = LandscapeTest.run(outDir: out)
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "mcp":
                return ClaudeServer.run(rest)

            case "tablet-test": return TabletTest.run(rest)
            case "tablet-serve": return TabletTest.serve(rest)
            case "share-link":
                // share-link FICHERO.mp4 [--title T] | share-link --remove ID. Server: LOOPGRID_HUB_URL and LOOPGRID_HUB_TOKEN.
                guard let config = HubShare.Config.load() else { print("LOOPGRID_HUB_TOKEN is missing"); return 1 }
                let wait = DispatchSemaphore(value: 0)
                let remove = option(rest, "--remove"), title = option(rest, "--title") ?? ""
                var file = rest.first ?? ""
                // With --video, any audio: its video is made first, as in ⌥P. --from and --seconds, the slice.
                if remove == nil, rest.contains("--video") {
                    do {
                        let b = try AudioIO.load(url: URL(fileURLWithPath: file), targetRate: 48000)
                        let from = Int((option(rest, "--from").flatMap(Double.init) ?? 0) * 48000), n = Int((option(rest, "--seconds").flatMap(Double.init) ?? 30) * 48000)
                        guard from < b.frames, let piece = b.slice(max(0, from)..<min(b.frames, from + n)).readyToShare() else { print("that section has no sound"); return 1 }
                        let out = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-enlace-\(UUID().uuidString).mp4")
                        try ShareClip.writeVideo(piece, title: title, subtitle: option(rest, "--sub") ?? "", shape: rest.contains("--vertical") ? .vertical : .square, to: out)
                        file = out.path
                        print("video: \(file)")
                    } catch { print("error: \(error)"); return 1 }
                }
                let upload = file
                nonisolated(unsafe) var code: Int32 = 0
                Task.detached {
                    do {
                        if let remove { try await HubShare.remove(remove, config: config); print("removed") } else {
                            print(try await HubShare.upload(URL(fileURLWithPath: upload), title: title, config: config).url.absoluteString)
                        }
                    } catch { print("error: \(error)"); code = 1 }
                    wait.signal()
                }
                wait.wait()
                return code

            case "voice-test":
                let checks = VoiceTest.run() + VoiceTest.share()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "play-test":
                // Scale degrees, sequences, fade between clips, generator, song parts and slow AUTO.
                let checks = PlayTest.run(outDir: cacheDir.appendingPathComponent("tocar-\(stamp())"))
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "create-test":
                // Arrangement, song map, combinations, song sheet and microphone.
                let checks = CreateTest.run(outDir: cacheDir.appendingPathComponent("create-\(stamp())"))
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "arrange", "song-map", "combos", "song-info", "open-music": return try CreateCLI.run(command, rest)

            case "morph-test":
                // MORPHING: the mixer's crossfade (fast) and, with --sesion, also from the
                // Net and through the protocol (goes through the whole JOURNEY).
                var checks = MorphTest.engine()
                if rest.contains("--sesion") {
                    // JOURNEY already includes the mixer ones.
                    let out = cacheDir.appendingPathComponent("morphing-\(stamp())")
                    checks = TravelTest.run(outDir: out).filter { $0.name.contains("orphing") || $0.name.contains("rossfade") }
                }
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "link-test":
                // Simulated Mac and iPad: whom the Launch Control controls, and TOGETHER.
                let checks = LinkTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "link-pad":
                return try LinkPadTest.run(rest)

            case "lcxl3-test":
                return LaunchControlTest.run()

            case "beat-test":
                // FOLLOW offline: tempo and phase detector and lock, with the room simulated.
                return BeatTest.run(rest)

            case "ui-snapshot":
                return try UISnapshot.run(rest)

            case "keys-test":
                return KeysTest.run(rest)

            case "lag-test": exit(LagTest.run(rest))
            case "help-test":
                return HelpTest.run(rest)

            case "serve":
                return try RemoteCLI.serve(rest)

            case "remote-test":
                return try RemoteCLI.test(rest)

            case "export-als":
                // Session → Live Set, analyzing the samples without stretching anything.
                guard let path = positional(rest).first else { throw usage }
                let url = URL(fileURLWithPath: path)
                let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
                let name = option(rest, "--name") ?? url.deletingPathExtension().lastPathComponent
                let spec = try AlsExport.spec(from: file, name: name)
                let outDir = option(rest, "--out").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                    ?? AlsExport.defaultDirectory
                if let dump = option(rest, "--spec") { write(spec, to: URL(fileURLWithPath: dump)) }
                let result = try AlsExport.run(spec, outDir: outDir)
                print(json(result))
                return 0

            case "session-diff":
                // Opens a session offline and says what changes on saving it again.
                guard let path = positional(rest).first else { throw usage }
                let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                let a = file.normalized(), b = SessionController.roundTrip(file).normalized()
                var diffs: [String] = []
                if a.bpm != b.bpm { diffs.append("bpm \(a.bpm) → \(b.bpm)") }
                if a.key != b.key { diffs.append("key \(a.key) → \(b.key)") }
                if a.quantum != b.quantum { diffs.append("quantum \(a.quantum) → \(b.quantum)") }
                if a.masterDb != b.masterDb { diffs.append("master \(a.masterDb) → \(b.masterDb)") }
                for (x, y) in zip(a.tracks, b.tracks) where x != y { diffs.append("track \(x) → \(y)") }
                if a.tracks.count != b.tracks.count { diffs.append("tracks \(a.tracks.count) → \(b.tracks.count)") }
                let sa = Set(a.slots.map { "\($0.track),\($0.scene) \($0.kind?.rawValue ?? "auto") \($0.autoPitch ?? true) \($0.path)" })
                let sb = Set(b.slots.map { "\($0.track),\($0.scene) \($0.kind?.rawValue ?? "auto") \($0.autoPitch ?? true) \($0.path)" })
                for x in sa.subtracting(sb).sorted() { diffs.append("only in the file: \(x)") }
                for x in sb.subtracting(sa).sorted() { diffs.append("only after opening: \(x)") }
                print(diffs.isEmpty ? "same" : diffs.joined(separator: "\n"))
                return diffs.isEmpty ? 0 : 1

            default:
                print(helpText)
                return command == "help" ? 0 : 2
            }
        } catch {
            print("error: \(error)")
            trace("error", "cli", ["error": "\(error)"])
            return 2
        }
    }

    static var usage: Error { NSError(domain: "cli", code: 2, userInfo: [NSLocalizedDescriptionKey: "incomplete arguments\n\(helpText)"]) }

    static let helpText = """
    LoopGrid — with no arguments it opens the app.

      selftest [--out DIR]                       tests with a known answer; exit code 1 if anything fails
      analyze FILE... [--kind loop|oneShot]      tempo, key and pitch as JSON
      corpus DIR... [--limit N] [--show-wrong]   accuracy against the BPM and key in the file name
      render SCENARIO.json [--dump-clips]        offline session + WAV + checks
      warp FILE --bpm N --key K [--out WAV]      warps a file and checks it
      check WAV [--bpm N]                        measures a recording (NaN, clipping, clicks, drift)
      library DIR... [--bpm N] [--key K]         picks the best square loops per column and writes a session
      play-session SESSION.json [--seconds N]    goes through the scenes offline and checks everything
      impro SESSION.json [--minutos 20] [--semilla 1] [--out DIR] [--aprendido [FILE]] [--sin-graves] [--graves]
                                                        offline auto impro → .m4a + report in ~/Music/LoopGrid/Impro
      export-als SESSION.json [--out DIR]         session → Live Set (.als) with the original samples
      session-diff SESSION.json                  what changes when opening and saving again
      index [--max-seconds 600] [--index F]      similarity index of Sesiones and Canciones (only what's new)
      similar FILE | SESSION TRACK SCENE [-n 8] [--tipo bajo] [--audio]   similar samples and why
      similar ... --por ritmo=0.7,timbre=-0.3 | --solo armonia   by fingerprints (ritmo timbre armonia dinamica exacto; negative = different)
      fp FILE | SESSION TRACK SCENE [--json]     the sample's five fingerprints, size and time
      fp-test [--reales 30]                      fingerprints: transposed, volume, EQ, kits, copies; times and sizes
      similar-test [--index F]                  index precision by kind, variants and suggestions
      search "PHRASE" [-n 8] [--suena PATH]… [--esto PATH] [--bpm N] [--tono Am]   search the library with a plain phrase
      clone-test DRUMS BASS [FILE…]             “Clone this clip” with real files, in a temporary folder
      search-test [--index F] [--quiet]          test phrases against the index: accuracy by kind of phrase and times
      column-map SESSION.json TRACK [--index F]  map of a column: its clips, library candidates and transition scores
      dupes SESSION.json… | --todas [--umbral 0.8] [--pares F.json]   near-duplicate clips by column
      dupes-test [SESSION]   near-duplicate detector and “swap for a different one” with a v1 session
      create-test                                arrangement, song map, combinations, song sheet, microphone and open music
      arrange SESSION.json [--out X.wav]         the session's saved arrangement, to a WAV
      song-map [SONG]                            which songs sound alike, and the nearest clips
      combos SONG [SONG]                         the best combinations of clips, and why
      song-info [SONG]                           its sheet: when, how and from which second each clip comes
      open-music "trip hop" [--nc yes] [--get N] [--process yes]   music that may be cut and reused, with author and license
      keys-test [SESSION.json]                   Mac keyboard: one key per control, no repeats, letters on a Spanish keyboard and real key presses
      help-test [SESSION.json] [--png BUBBLE.png]  help bubble: 3 s with the mouse over the controls (without moving the real one)
      scapes-test                                LANDSCAPES: save, no duplicates, launch, score, splice, disk, protocol, JOURNEY, Next up and Net
      morph-test [--sesion]                      MORPHING: crossfade without clicks, power, crossfader by hand, routes (and in the session)
      beat-test [--out DIR] [--only X] [--quick] [--wav]  FOLLOW: tempo and phase of outside music and feedback, in a simulated room
      serve SESSION.json [--port N] [--seconds S] [--silent] [--advertise] [--scapes-port N] [--scapes-dir DIR] [--advertise-scapes]
                                                     LoopGrid without a window, for the iPad (and the iPad 2 landscapes controller)
      remote-test [--port N]                     a fake iPad that presses everything and checks the replies

    Scripted app (tests the real app, hands-free):
      LoopGrid --scenario SCENARIO.json [--record OUTPUT.wav] [--snapshot WINDOW.png] [--report R.json] [--silent] [--quit]

    Common options: --verbose repeats the traces on stderr.
    Traces: ~/Library/Logs/LoopGrid/*.jsonl (latest-<tag>.jsonl points to the last one).
    """
}
