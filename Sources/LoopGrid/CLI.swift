import Foundation
import LoopGridCore

/// Subcomandos de depuración. Todo sale por stdout en texto legible y, además,
/// en JSON dentro de la carpeta de salida, para comparar entre ejecuciones.
enum CLI {
    static let commands = ["selftest", "analyze", "corpus", "render", "warp", "check", "library", "play-session", "session-diff", "export-als", "serve", "remote-test", "ui-snapshot", "lcxl3-test", "fx-test", "drums-test", "impro", "index", "similar", "similar-test", "search", "search-test", "column-map", "dupes", "dupes-test", "prepare-scapes", "scapes-test", "morph-test", "play-test", "voice-test", "share-link", "mcp", "beat-test", "fp", "fp-test", "decks-test", "phones-test", "keys-test", "help-test", "link-test", "link-pad", "tablet-test", "tablet-serve", "help"]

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
        print("\n\(checks.count - failed)/\(checks.count) comprobaciones bien\(failed > 0 ? ", \(failed) FALLAN" : "")")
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
        // Variantes del detector de tonalidad, para comparar contra el corpus.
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
                print("salida: \(out.path)\ntrazas: \(Trace.shared.fileURL?.path ?? "-")")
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
                        print("TEMPO \(r.tempoResult)  esperado \(r.truth.bpm ?? 0)  sale \(String(format: "%.2f", r.bpm ?? 0)) (libre \(String(format: "%.2f", r.freeBpm ?? 0)), \(r.method ?? ""), \(r.beats ?? 0) t, \(String(format: "%.2f", r.duration)) s)  \((r.file as NSString).lastPathComponent)")
                    }
                    for r in rows where ["wrong", "fifth", "parallel"].contains(r.keyResult) {
                        print("KEY \(r.keyResult)  esperado \(r.truth.tonic.map { NoteName.pitchClass($0) } ?? "?")\(r.truth.mode == .minor ? "m" : r.truth.mode == .major ? "" : "?")  sale \(r.key ?? "-") (\(r.keyConfidence ?? ""))  \((r.file as NSString).lastPathComponent)")
                    }
                }
                let summary = Corpus.summary(rows)
                let data = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
                print(String(data: data, encoding: .utf8)!)
                print("detalle: \(outURL.path)")
                return 0

            case "render":
                guard let path = positional(rest).first else { throw usage }
                let sc = try Scenario.load(URL(fileURLWithPath: path))
                let out = option(rest, "--out").map { URL(fileURLWithPath: $0) }
                    ?? cacheDir.appendingPathComponent("render-\(sc.name ?? "escenario")-\(stamp())")
                let report = try ScenarioRunner.runOffline(sc, outDir: out, dumpClips: rest.contains("--dump-clips"))
                write(report, to: out.appendingPathComponent("report.json"))
                printChecks(report.checks)
                print("render: \(String(format: "%.0f", report.renderMs)) ms para \(sc.seconds) s de audio")
                print("wav: \(report.wav ?? "-")\nsalida: \(out.path)\ntrazas: \(Trace.shared.fileURL?.path ?? "-")")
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
                    checks.append(CheckResult("deriva entre mitades", pass: abs(second - first) < 3, value: second - first,
                                              limit: "< 3 ms", "rejilla: primera mitad \(String(format: "%.1f", first)) ms, segunda \(String(format: "%.1f", second)) ms"))
                }
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "library":
                let dirs = positional(rest).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                let files = Corpus.files(in: dirs).filter { LibraryPicker.category(for: $0) != nil }
                print("\(files.count) ficheros con categoría; analizando…")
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
                print("\(cands.count) loops cuadrados. Proyecto: \(pick.bpm) BPM, \(pick.key)")
                for (i, col) in pick.columns.enumerated() {
                    let cat = LibraryPicker.Category(rawValue: i)!
                    print("\n[\(i + 1)] \(cat.title) — \(pick.counts[cat.title] ?? 0) candidatos")
                    for c in col {
                        print(String(format: "  %5.2f  %6.2f bpm %2d t  %@  — %@", c.score, c.bpm, c.beats,
                                     (c.path as NSString).lastPathComponent, c.notes.joined(separator: ", ")))
                    }
                }
                let session = LibraryPicker.sessionFile(pick)
                let sessionURL = option(rest, "--session").map { URL(fileURLWithPath: $0) } ?? out.appendingPathComponent("sesion.json")
                write(session, to: sessionURL)
                print("\nsesión: \(sessionURL.path)")
                return 0

            case "play-session":
                // Recorre las escenas de una sesión guardada en diferido y comprueba cada clip y la mezcla.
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
                // Auto impro en diferido: un .m4a largo para escuchar, con informe.
                guard let path = positional(rest).first else { throw usage }
                let url = URL(fileURLWithPath: path)
                let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
                let name = url.deletingPathExtension().lastPathComponent
                let minutes = Double(option(rest, "--minutos") ?? "20") ?? 20
                let seed = UInt64(option(rest, "--semilla") ?? "1") ?? 1
                let dir = option(rest, "--out").map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Impro")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                // Nunca se pisa una anterior: _vN.
                let base = "\(name) · semilla \(seed)"
                let v = (1...999).first { !FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(base)_v\($0).m4a").path) } ?? 999
                let audio = dir.appendingPathComponent("\(base)_v\(v).m4a")
                // --aprendido: con las estrellas guardadas (o las de un fichero); --sin-graves: sin la regla de graves.
                let memory = rest.contains("--aprendido") ? (option(rest, "--aprendido").flatMap { $0.hasPrefix("--") ? nil : $0 }
                    .flatMap { try? JSONDecoder().decode(ImproMemory.self, from: Data(contentsOf: URL(fileURLWithPath: $0))) } ?? ImproMemory.load())
                    : ImproMemory()
                let report = try ImproRender.run(file: file, name: name, minutes: minutes, seed: seed, out: audio, memory: memory) { impro in
                    impro.avoidLowClash = !rest.contains("--sin-graves")
                    if let v = option(rest, "--graves-clip").flatMap(Double.init) { impro.heavyLow = v }
                    if let v = option(rest, "--graves-mezcla").flatMap(Double.init) { impro.maxMixLow = v }
                    guard rest.contains("--graves") else { return }
                    for c in impro.allCandidates.flatMap({ $0 }) {
                        print(String(format: "graves %3.0f %%  energía %6.1f dB  %@ · %@", c.low * 100, 10 * log10(c.energy + 1e-12),
                                     file.tracks[c.track].name, c.name))
                    }
                }
                write(report, to: dir.appendingPathComponent("\(base)_v\(v).json"))
                try ImproRender.markdown(report).write(to: dir.appendingPathComponent("\(base)_v\(v).md"), atomically: true, encoding: .utf8)
                print("nota \(report.score)/100 · \(report.phrases.count) frases · \(report.renderSeconds) s")
                print("audio: \(audio.path)")
                return 0

            case "fx-test":
                let checks = EffectsTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "phones-test":
                // Altavoces y auriculares por separado. --devices: con los aparatos de este Mac, en silencio.
                let checks = args.contains("--devices") ? PhonesTest.devices(seconds: option(args, "--seconds").flatMap(Double.init) ?? 5) : PhonesTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "decks-test":
                // Dos platos (mashup): reloj común, tempo y tono del A, crossfader, sin clics.
                let checks = DecksTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "drums-test":
                // Pads: el motor medido y, con los bancos de Ableton, un WAV por lección para oírlo.
                let out = option(args, "--out").map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Pads-prueba")
                let checks = DrumsTest.run(outDir: out)
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "index": return try SimilarCLI.index(rest)
            case "similar": return try SimilarCLI.similar(rest)
            case "similar-test": return try SimilarCLI.test(rest)
            case "fp": return try FingerprintCLI.show(rest)
            case "fp-test": return try FingerprintCLI.test(rest)
            case "search": return try SearchCLI.search(rest)
            case "search-test": return try SearchCLI.test(rest)
            case "column-map": return try SearchCLI.columnMap(rest)
            case "dupes": return try DupesCLI.run(rest)
            case "dupes-test": return try DupesCLI.test(rest)

            case "prepare-scapes": return try PrepareCLI.run(rest)

            case "scapes-test":
                // PAISAJES solos (también van en el selftest), en una carpeta temporal.
                let out = option(rest, "--out").map { URL(fileURLWithPath: $0) } ?? cacheDir.appendingPathComponent("paisajes-\(stamp())")
                let checks = LandscapeTest.run(outDir: out)
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "mcp":
                return ClaudeServer.run(rest)

            case "tablet-test": return TabletTest.run(rest)
            case "tablet-serve": return TabletTest.serve(rest)
            case "share-link":
                // share-link FICHERO.mp4 [--title T] | share-link --remove ID. Servidor: LOOPGRID_HUB_URL y LOOPGRID_HUB_TOKEN.
                guard let config = HubShare.Config.load() else { print("falta LOOPGRID_HUB_TOKEN"); return 1 }
                let wait = DispatchSemaphore(value: 0)
                let remove = option(rest, "--remove"), title = option(rest, "--title") ?? ""
                var file = rest.first ?? ""
                // Con --video, un audio cualquiera: se hace antes su vídeo, como en ⌥P. --from y --seconds, el trozo.
                if remove == nil, rest.contains("--video") {
                    do {
                        let b = try AudioIO.load(url: URL(fileURLWithPath: file), targetRate: 48000)
                        let from = Int((option(rest, "--from").flatMap(Double.init) ?? 0) * 48000), n = Int((option(rest, "--seconds").flatMap(Double.init) ?? 30) * 48000)
                        guard from < b.frames, let piece = b.slice(max(0, from)..<min(b.frames, from + n)).readyToShare() else { print("ese trozo no suena"); return 1 }
                        let out = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-enlace-\(UUID().uuidString).mp4")
                        try ShareClip.writeVideo(piece, title: title, subtitle: option(rest, "--sub") ?? "", shape: rest.contains("--vertical") ? .vertical : .square, to: out)
                        file = out.path
                        print("vídeo: \(file)")
                    } catch { print("error: \(error)"); return 1 }
                }
                let upload = file
                nonisolated(unsafe) var code: Int32 = 0
                Task.detached {
                    do {
                        if let remove { try await HubShare.remove(remove, config: config); print("retirado") } else {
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
                // Grados de escala, secuencias, fundido entre clips, generador, partes de canción y AUTO despacio.
                let checks = PlayTest.run(outDir: cacheDir.appendingPathComponent("tocar-\(stamp())"))
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "morph-test":
                // MORPHING: el fundido cruzado del mezclador (rápido) y, con --sesion, también desde la
                // Red y por el protocolo (pasa por TRAVESÍA entera).
                var checks = MorphTest.engine()
                if rest.contains("--sesion") {
                    // TRAVESÍA ya incluye las del mezclador.
                    let out = cacheDir.appendingPathComponent("morphing-\(stamp())")
                    checks = TravelTest.run(outDir: out).filter { $0.name.contains("orphing") || $0.name.contains("rossfade") }
                }
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "link-test":
                // Mac y iPad simulados: a quién maneja el Launch Control, y JUNTOS.
                let checks = LinkTest.run()
                printChecks(checks)
                return checks.allSatisfy(\.pass) ? 0 : 1

            case "link-pad":
                return try LinkPadTest.run(rest)

            case "lcxl3-test":
                return LaunchControlTest.run()

            case "beat-test":
                // SEGUIR en diferido: detector de tempo y fase y acople, con la sala simulada.
                return BeatTest.run(rest)

            case "ui-snapshot":
                return try UISnapshot.run(rest)

            case "keys-test":
                return KeysTest.run(rest)

            case "help-test":
                return HelpTest.run(rest)

            case "serve":
                return try RemoteCLI.serve(rest)

            case "remote-test":
                return try RemoteCLI.test(rest)

            case "export-als":
                // Sesión → Live Set, analizando los samples sin estirar nada.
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
                // Abre una sesión en diferido y dice qué cambia al volver a guardarla.
                guard let path = positional(rest).first else { throw usage }
                let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
                let a = file.normalized(), b = SessionController.roundTrip(file).normalized()
                var diffs: [String] = []
                if a.bpm != b.bpm { diffs.append("bpm \(a.bpm) → \(b.bpm)") }
                if a.key != b.key { diffs.append("key \(a.key) → \(b.key)") }
                if a.quantum != b.quantum { diffs.append("quantum \(a.quantum) → \(b.quantum)") }
                if a.masterDb != b.masterDb { diffs.append("master \(a.masterDb) → \(b.masterDb)") }
                for (x, y) in zip(a.tracks, b.tracks) where x != y { diffs.append("pista \(x) → \(y)") }
                if a.tracks.count != b.tracks.count { diffs.append("pistas \(a.tracks.count) → \(b.tracks.count)") }
                let sa = Set(a.slots.map { "\($0.track),\($0.scene) \($0.kind?.rawValue ?? "auto") \($0.autoPitch ?? true) \($0.path)" })
                let sb = Set(b.slots.map { "\($0.track),\($0.scene) \($0.kind?.rawValue ?? "auto") \($0.autoPitch ?? true) \($0.path)" })
                for x in sa.subtracting(sb).sorted() { diffs.append("solo en el fichero: \(x)") }
                for x in sb.subtracting(sa).sorted() { diffs.append("solo tras abrir: \(x)") }
                print(diffs.isEmpty ? "igual" : diffs.joined(separator: "\n"))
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

    static var usage: Error { NSError(domain: "cli", code: 2, userInfo: [NSLocalizedDescriptionKey: "argumentos incompletos\n\(helpText)"]) }

    static let helpText = """
    LoopGrid — sin argumentos abre la app.

      selftest [--out DIR]                       pruebas con respuesta conocida; código 1 si algo falla
      analyze FICHERO... [--kind loop|oneShot]   tempo, tonalidad y altura en JSON
      corpus DIR... [--limit N] [--show-wrong]   aciertos contra el BPM y la tonalidad del nombre
      render ESCENARIO.json [--dump-clips]       sesión en diferido + WAV + comprobaciones
      warp FICHERO --bpm N --key K [--out WAV]   warpea un fichero y lo comprueba
      check WAV [--bpm N]                        mide una grabación (NaN, saturación, chasquidos, deriva)
      library DIR... [--bpm N] [--key K]         elige los mejores loops cuadrados por columna y escribe una sesión
      play-session SESION.json [--seconds N]     recorre las escenas en diferido y lo comprueba todo
      impro SESION.json [--minutos 20] [--semilla 1] [--out DIR] [--aprendido [FICHERO]] [--sin-graves] [--graves]
                                                        auto impro en diferido → .m4a + informe en ~/Music/LoopGrid/Impro
      export-als SESION.json [--out DIR]          sesión → Live Set (.als) con los samples originales
      session-diff SESION.json                   qué cambia al abrir y volver a guardar
      index [--max-seconds 600] [--index F]      índice de parecidos de Sesiones y Canciones (solo lo nuevo)
      similar FICHERO | SESION PISTA ESCENA [-n 8] [--tipo bajo] [--audio]   samples parecidos y por qué
      similar ... --por ritmo=0.7,timbre=-0.3 | --solo armonia   por huellas (ritmo timbre armonia dinamica exacto; negativo = distinto)
      fp FICHERO | SESION PISTA ESCENA [--json]  las cinco huellas del sample, tamaño y tiempo
      fp-test [--reales 30]                      huellas: transpuesto, volumen, EQ, kits, copias; tiempos y tamaños
      similar-test [--index F]                  precisión del índice por tipo, variantes y sugerencias
      search "FRASE" [-n 8] [--suena RUTA]… [--esto RUTA] [--bpm N] [--tono Am]   buscar en la librería con una frase normal
      search-test [--index F] [--quiet]          frases de prueba contra el índice: aciertos por tipo de frase y tiempos
      column-map SESION.json PISTA [--index F]   mapa de una columna: sus clips, candidatos de la librería y notas de transición
      dupes SESION.json… | --todas [--umbral 0.8] [--pares F.json]   clips casi iguales por columna
      dupes-test [SESION]   detector de casi iguales y «cambiar por uno distinto» con una sesión v1
      keys-test [SESION.json]                    teclado del Mac: una tecla por control, sin repetir, letras en español y pulsaciones de verdad
      help-test [SESION.json] [--png GLOBO.png]  globo de ayuda: 3 s con el ratón encima de los controles (sin mover el de verdad)
      scapes-test                                PAISAJES: guardar, no duplicar, lanzar, nota, empalme, disco, protocolo, TRAVESÍA, Siguientes y Red
      morph-test [--sesion]                      MORPHING: fundido cruzado sin clics, potencia, crossfader a mano, caminos (y en la sesión)
      beat-test [--out DIR] [--only X] [--quick] [--wav]  SEGUIR: tempo y fase de la música de fuera y acople, en una sala simulada
      serve SESION.json [--port N] [--seconds S] [--silent] [--advertise] [--scapes-port N] [--scapes-dir DIR] [--advertise-scapes]
                                                     LoopGrid sin ventana, para el iPad (y el mando de paisajes del iPad 2)
      remote-test [--port N]                     un iPad falso que pulsa de todo y comprueba las respuestas

    App con guion (prueba de la app real, sin manos):
      LoopGrid --scenario ESCENARIO.json [--record SALIDA.wav] [--snapshot VENTANA.png] [--report R.json] [--silent] [--quit]

    Opciones comunes: --verbose repite las trazas por stderr.
    Trazas: ~/Library/Logs/LoopGrid/*.jsonl (latest-<tag>.jsonl apunta a la última).
    """
}
