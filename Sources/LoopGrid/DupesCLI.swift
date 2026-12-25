import Foundation
import LoopGridCore
import LoopGridRemote

/// `dupes` y `dupes-test`: clips casi iguales en las columnas de una sesión.
enum DupesCLI {
    struct Pair: Codable {
        var session: String
        var track: Int
        var trackName: String
        var a: Int
        var b: Int
        var nameA: String
        var nameB: String
        var rhythm: Double, envelope: Double, timbre: Double, harmony: Double, level: Double, total: Double
    }

    /// Huellas de los clips de una sesión: [pista][escena], medidas como en el motor (análisis de LoopGrid).
    static func prints(_ file: SessionController.File, sampleRate: Double = 48000) -> [[LoopPrint?]] {
        var out = [[LoopPrint?]](repeating: [LoopPrint?](repeating: nil, count: SessionController.scenes),
                                 count: SessionController.tracks)
        let slots = file.slots.filter { $0.track < SessionController.tracks && $0.scene < SessionController.scenes }
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: slots.count) { i in
            let e = slots[i]
            let url = URL(fileURLWithPath: e.path)
            guard let buf = try? AudioIO.load(url: url, targetRate: sampleRate) else { return }
            let a = Analyzer.analyze(buf, name: url.lastPathComponent, forcedKind: e.kind)
            let p = LoopPrint.make(buf, analysis: a)
            lock.lock(); out[e.track][e.scene] = p; lock.unlock()
        }
        return out
    }

    static func tonal(_ file: SessionController.File, track t: Int) -> Bool {
        let name = t < file.tracks.count ? file.tracks[t].name : nil
        let path = file.slots.first { $0.track == t }?.path ?? ""
        return !SampleRole.guess(track: name, path: path).percussive
    }

    static func sessionURL(_ arg: String) -> URL {
        let u = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath)
        if u.pathExtension == "json" { return u }
        return SampleLibrary.musicDir.appendingPathComponent("Sesiones/\(arg).json")
    }

    /// `dupes SESIÓN.json… | --todas [--umbral 0.8] [--pares F.json]`
    static func run(_ rest: [String]) throws -> Int32 {
        if let v = CLI.option(rest, "--umbral").flatMap(Double.init) { NearDuplicates.threshold = v }
        var urls = CLI.positional(rest).map(sessionURL)
        if rest.contains("--todas") {
            let dir = SampleLibrary.musicDir.appendingPathComponent("Sesiones")
            urls = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        guard !urls.isEmpty else { throw CLI.usage }
        var pairs: [Pair] = []
        var flagged = 0, clips = 0
        for url in urls {
            guard let file = try? JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url)) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let t0 = Date()
            let p = prints(file)
            print("== \(name)  (\(String(format: "%.1f", Date().timeIntervalSince(t0))) s)")
            for t in 0..<SessionController.tracks {
                let column = p[t]
                guard column.compactMap({ $0 }).count > 1 else { continue }
                let tonal = tonal(file, track: t)
                let trackName = t < file.tracks.count ? file.tracks[t].name : "\(t + 1)"
                func clipName(_ s: Int) -> String {
                    let path = file.slots.first { $0.track == t && $0.scene == s }?.path ?? ""
                    return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                }
                for a in 0..<column.count {
                    for b in (a + 1)..<column.count {
                        guard let pa = column[a], let pb = column[b] else { continue }
                        let s = NearDuplicates.similarity(pa, pb, tonal: tonal)
                        pairs.append(Pair(session: name, track: t, trackName: trackName, a: a, b: b,
                                          nameA: clipName(a), nameB: clipName(b), rhythm: s.rhythm, envelope: s.envelope,
                                          timbre: s.timbre, harmony: s.harmony, level: s.level, total: s.total))
                    }
                }
                let marks = NearDuplicates.marks(column, tonal: tonal)
                clips += column.compactMap { $0 }.count
                let lines = marks.enumerated().compactMap { s, m -> String? in
                    guard let m else { return nil }
                    return "    escena \(s + 1) ≈ escena \(m.of + 1)  \(m.pct) %   «\(clipName(s))» ≈ «\(clipName(m.of))»"
                }
                flagged += lines.count
                if !lines.isEmpty {
                    print("  \(trackName)\(tonal ? "" : " (ritmo)"):")
                    lines.forEach { print($0) }
                }
            }
        }
        print("\n\(flagged) de \(clips) clips marcados como casi iguales (umbral \(Int(NearDuplicates.threshold * 100)) %)")
        if let out = CLI.option(rest, "--pares") { CLI.write(pairs, to: URL(fileURLWithPath: out)); print("pares: \(out)") }
        return 0
    }

    /// `dupes-test [SESIÓN v1] [--diversa SESIÓN v3]`: el detector en el motor (con los clips ya
    /// estirados) y «cambiar por uno distinto» con la librería de verdad.
    static func test(_ rest: [String]) throws -> Int32 {
        var checks: [CheckResult] = []
        let name = CLI.positional(rest).first ?? "night-drive-b (v1)"
        let diverse = CLI.option(rest, "--diversa") ?? "night-drive-b (v3)"
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: sessionURL(name)))
        let raw = prints(file)
        func rawMarks(_ f: SessionController.File, _ p: [[LoopPrint?]]) -> [[NearDuplicates.Mark?]] {
            (0..<SessionController.tracks).map { NearDuplicates.marks(p[$0], tonal: tonal(f, track: $0)) }
        }
        let marksV1 = rawMarks(file, raw)
        let countV1 = marksV1.joined().compactMap { $0 }.count
        let clipsV1 = raw.joined().compactMap { $0 }.count
        // La columna con más casi iguales.
        guard let track = (0..<SessionController.tracks).max(by: {
            marksV1[$0].compactMap { $0 }.count < marksV1[$1].compactMap { $0 }.count }),
              marksV1[track].contains(where: { $0 != nil }) else {
            checks.append(CheckResult("hay casi iguales en \(name)", pass: false, "ninguna columna con marcas"))
            CLI.printChecks(checks)
            return 1
        }
        checks.append(CheckResult("casi iguales en \(name)", pass: countV1 >= 1, value: Double(countV1),
                                  limit: ">= 1", "\(countV1) de \(clipsV1) clips; columna \(track + 1) con más"))

        // Diversa (hecha para que no se parezcan): menos marcas que la v1.
        if let f3 = try? JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: sessionURL(diverse))) {
            let p3 = prints(f3)
            let c3 = rawMarks(f3, p3).joined().compactMap { $0 }.count
            let n3 = p3.joined().compactMap { $0 }.count
            checks.append(CheckResult("\(diverse): menos casi iguales", pass: Double(c3) / Double(max(1, n3)) < Double(countV1) / Double(max(1, clipsV1)),
                                      value: Double(c3), limit: "< proporción de la v1", "\(c3) de \(n3) clips"))
        }

        // En el motor: solo esa columna, más un mismo fichero dos veces en la pista 8.
        var one = file
        one.slots = file.slots.filter { $0.track == track }
        let session = SessionController(mixer: Mixer(sampleRate: 48000), synchronous: true)
        let lib = SampleLibrary(sessionDirs: [], folders: [])
        lib.use(SampleIndex.load(SampleIndex.defaultURL))
        session.suggest.library = lib
        let t0 = Date()
        session.restore(one)
        let twin = file.slots.first { $0.track == track }!.path
        session.renameTrack(7, file.tracks[track].name)
        session.load(URL(fileURLWithPath: twin), into: SlotID(track: 7, scene: 0))
        session.load(URL(fileURLWithPath: twin), into: SlotID(track: 7, scene: 1))
        let engine = (0..<SessionController.scenes).map { session.dupes.mark(SlotID(track: track, scene: $0)) }
        let rawSet = Set(marksV1[track].enumerated().compactMap { $0.element == nil ? nil : $0.offset })
        let engSet = Set(engine.enumerated().compactMap { $0.element == nil ? nil : $0.offset })
        let agree = Double(rawSet.intersection(engSet).count) / Double(max(1, rawSet.union(engSet).count))
        checks.append(CheckResult("motor marca la columna \(track + 1)", pass: !engSet.isEmpty && agree >= 0.5, value: agree,
                                  limit: "coincide >= 0,5 con los ficheros",
                                  "motor \(engSet.sorted().map { $0 + 1 }), ficheros \(rawSet.sorted().map { $0 + 1 }); "
                                  + String(format: "%.1f s", Date().timeIntervalSince(t0))))
        let twinMark = session.dupes.mark(SlotID(track: 7, scene: 1))
        checks.append(CheckResult("el mismo fichero dos veces", pass: twinMark?.of == 0 && (twinMark?.pct ?? 0) >= 95,
                                  value: Double(twinMark?.pct ?? 0), limit: "≈ escena 1, >= 95 %", "\(String(describing: twinMark))"))
        let state = RemoteAdapter.state(session, title: "", dirty: false, sessions: [])
        let remoteMarked = state.slots[track].filter { $0.nearDuplicateOf != nil }.count
        checks.append(CheckResult("estado remoto con nearDuplicateOf", pass: remoteMarked == engSet.count, value: Double(remoteMarked),
                                  limit: "= \(engSet.count)", "campos opcionales en RemoteState.Slot"))
        // Un cliente viejo (sin los campos) sigue leyendo el estado.
        if let data = try? JSONEncoder().encode(state),
           var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            obj["dupesNotice"] = nil
            let back = try? JSONDecoder().decode(RemoteState.self, from: JSONSerialization.data(withJSONObject: obj))
            checks.append(CheckResult("compatible sin los campos nuevos", pass: back != nil, "decodifica sin dupesNotice"))
        }

        // Cambiar el más parecido por uno distinto (como desde el menú: por la orden remota).
        let worst = engine.enumerated().compactMap { s, m in m.map { (s, $0) } }.max { $0.1.similarity < $1.1.similarity }!
        let id = SlotID(track: track, scene: worst.0)
        let oldPath = session.slot(id).path
        RemoteAdapter.apply(.param(target: "dupes/replace/\(track)/\(worst.0)", value: 1), to: session)
        let r = session.dupes.lastReplacement
        print("cambiar escena \(worst.0 + 1): \(r?.message ?? "-")")
        // Con «ordenar por densidad» activo (las sesiones de canciones), la columna se reordena al
        // terminar de cargar: el clip nuevo se busca por su ruta, no por la escena.
        let newScene = (0..<SessionController.scenes).first { session.slot(SlotID(track: track, scene: $0)).path == r?.path }
        let newID = newScene.map { SlotID(track: track, scene: $0) }
        let paths = (0..<SessionController.scenes).compactMap { session.slot(SlotID(track: track, scene: $0)).path }
        checks.append(CheckResult("cambiar por uno distinto pone otro",
                                  pass: r?.path != nil && newID.map { session.slot($0).status == .ready } == true && !paths.contains(oldPath ?? ""),
                                  "\(URL(fileURLWithPath: oldPath ?? "").lastPathComponent) → \(URL(fileURLWithPath: r?.path ?? "").lastPathComponent)"
                                  + " (escena \((newScene ?? -1) + 1))"))
        let slotBefore = r?.before ?? 1, slotAfter = r?.after ?? 1
        checks.append(CheckResult("baja el parecido de esa casilla", pass: slotAfter < slotBefore, value: slotAfter,
                                  limit: String(format: "< %.2f", slotBefore), "máximo con el resto de la columna"))
        // Parecido máximo de la columna (dos a dos) antes y después, medido en los ficheros.
        let colBefore = maxPair(raw[track], tonal: tonal(file, track: track))
        let after: [LoopPrint?] = paths.map { path -> LoopPrint? in
            guard let b = try? AudioIO.load(url: URL(fileURLWithPath: path), targetRate: 48000) else { return nil }
            return LoopPrint.make(b, analysis: Analyzer.analyze(b, name: URL(fileURLWithPath: path).lastPathComponent))
        }
        let colAfter = maxPair(after, tonal: tonal(file, track: track))
        checks.append(CheckResult("baja el parecido máximo de la columna", pass: colAfter < colBefore, value: colAfter,
                                  limit: String(format: "< %.2f", colBefore), "dos a dos"))
        let newMark = newID.flatMap { session.dupes.mark($0) }
        checks.append(CheckResult("el clip nuevo no sale marcado como casi igual", pass: newMark == nil,
                                  value: newMark?.similarity ?? 0, "tras recalcular las marcas"))
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }

    static func maxPair(_ c: [LoopPrint?], tonal: Bool) -> Double {
        var m = 0.0
        for a in c.indices { for b in c.indices where b > a {
            if let x = c[a], let y = c[b] { m = max(m, NearDuplicates.similarity(x, y, tonal: tonal).total) }
        } }
        return m
    }
}
