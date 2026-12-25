import Foundation
import LoopGridRemote

/// Pruebas del índice de parecidos y de las sugerencias.
///
/// - `run`: con el índice de verdad (sesiones y parrillas). Precisión por tipo (¿los vecinos de
///   una batería son baterías?), variantes estiradas y transpuestas que tienen que encontrar su
///   original, y sugerencias sobre una sesión real.
/// - `quick`: material sintético en una carpeta temporal, para el selftest: índice incremental,
///   tonalidades y tempos compatibles, y sugerencias que se aplican.
public enum SimilarTest {
    // MARK: - Con datos de verdad

    public static func run(index: SampleIndex, variants: Int, sessionFile: URL?) -> [CheckResult] {
        var out: [CheckResult] = []
        let entries = index.entries
        out.append(CheckResult("índice con samples", pass: entries.count >= 100, value: Double(entries.count), limit: "≥ 100",
                               "\(Set(entries.map(\.group)).count) canciones o packs"))
        out += precision(entries)
        out += variantChecks(entries, count: variants)
        if let sessionFile, let data = try? Data(contentsOf: sessionFile),
           let file = try? JSONDecoder().decode(SessionController.File.self, from: data) {
            out += suggestionChecks(file: file, index: index, label: sessionFile.deletingPathExtension().lastPathComponent)
        }
        return out
    }

    /// Vecinos del mismo tipo entre los 5 más cercanos, solo con el audio (sin mirar el tipo).
    static func precision(_ entries: [SampleFeatures]) -> [CheckResult] {
        var out: [CheckResult] = []
        let labeled = entries.filter { $0.role != .otro && $0.kind == .loop }
        guard labeled.count > 20 else { return [CheckResult("precisión por tipo", pass: false, "pocos samples con tipo")] }
        var hits: [SampleRole: (any: Double, cross: Double, n: Int)] = [:]
        var self1 = 0
        let k = 5
        for q in labeled {
            let near = Similarity.nearest(to: q, in: labeled, count: k + 1, audioOnly: true)
            // Un duplicado exacto (el mismo audio en dos parrillas) empata a distancia 0.
            if near.first?.entry.path == q.path || near.first?.distance == 0 { self1 += 1 }
            let others = near.filter { $0.entry.path != q.path }.prefix(k)
            let cross = Similarity.nearest(to: q, in: labeled, count: k, audioOnly: true) { $0.group != q.group }
            var h = hits[q.role] ?? (0, 0, 0)
            h.any += Double(others.filter { $0.entry.role == q.role }.count) / Double(max(1, others.count))
            h.cross += Double(cross.filter { $0.entry.role == q.role }.count) / Double(max(1, cross.count))
            h.n += 1
            hits[q.role] = h
        }
        out.append(CheckResult("el más cercano de cada clip es él mismo", pass: self1 == labeled.count,
                               value: Double(self1) / Double(labeled.count), limit: "100 %", "\(self1)/\(labeled.count)"))
        var totalAny = 0.0, totalCross = 0.0
        for role in SampleRole.allCases {
            guard let h = hits[role], h.n >= 10 else { continue }
            let pAny = h.any / Double(h.n), pCross = h.cross / Double(h.n)
            totalAny += h.any
            totalCross += h.cross
            let chance = Double(h.n) / Double(labeled.count)
            // Ritmo y bajo tienen que separarse bien; el resto (mezclas, «resto», voces) basta con superar al azar.
            let need = [.bateria, .bajo].contains(role) ? 0.7 : max(2 * chance, 0.3)
            out.append(CheckResult("precisión \(role.title) (5 vecinos, solo audio)", pass: pAny >= need, value: pAny,
                                   limit: String(format: "≥ %.2f", need),
                                   String(format: "%d clips; entre canciones distintas %.2f; al azar %.2f", h.n, pCross, chance)))
        }
        let n = Double(labeled.count)
        out.append(CheckResult("precisión media por tipo", pass: totalAny / n >= 0.6, value: totalAny / n, limit: "≥ 0.60",
                               String(format: "entre canciones distintas %.2f", totalCross / n)))
        return out
    }

    /// Variantes de un clip como las que hace LoopGrid: estirado un 6 % (y además subido 2
    /// semitonos). Tienen que encontrar su original, o una variante suya (mismo tipo y misma
    /// canción), como el más cercano. Con la transposición se compara solo el audio: la
    /// tonalidad cambia a propósito.
    static func variantChecks(_ entries: [SampleFeatures], count: Int) -> [CheckResult] {
        let loops = entries.filter { $0.kind == .loop && $0.bpm != nil && $0.duration < 30 }
        guard !loops.isEmpty, count > 0 else { return [] }
        let step = max(1, loops.count / count)
        let picks = stride(from: 0, to: loops.count, by: step).prefix(count).map { loops[$0] }
        struct Tally { var top1 = 0, variant1 = 0, top3 = 0, tested = 0; var misses: [String] = [] }
        var tallies = [Tally(), Tally()]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: picks.count) { i in
            let e = picks[i]
            guard let source = try? AudioIO.load(url: URL(fileURLWithPath: e.path), targetRate: 48000) else { return }
            let analysis = Analyzer.analyze(source, name: (e.path as NSString).lastPathComponent)
            let key = analysis.key?.key ?? MusicalKey(tonic: 0, mode: .minor)
            for (v, semis) in [0, 2].enumerated() {
                let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: source.frames, sampleRate: 48000,
                                            targetBpm: (analysis.tempo?.bpm ?? 120) * 1.06,
                                            targetKey: MusicalKey(tonic: key.tonic + semis, mode: key.mode),
                                            autoPitch: semis != 0 && !e.role.percussive)
                guard let warped = try? Warper.render(source: source, plan: plan) else { continue }
                // Con el nombre del original: el tempo sale del nombre y la duración, como en la app.
                let name = (e.path as NSString).lastPathComponent
                var q = FeatureExtractor.features(warped, name: name, path: "/variante/\(name)", track: e.track)
                q.role = e.role
                let near = Similarity.nearest(to: q, in: entries, count: 3)
                lock.lock()
                tallies[v].tested += 1
                if near.first?.entry.path == e.path { tallies[v].top1 += 1 }
                if let f = near.first?.entry, f.path == e.path || (sameSong(f.group, e.group) && f.role == e.role) { tallies[v].variant1 += 1 }
                else if tallies[v].misses.count < 4 { tallies[v].misses.append("\(e.name) → \(near.first?.entry.name ?? "-")") }
                if near.contains(where: { $0.entry.path == e.path }) { tallies[v].top3 += 1 }
                lock.unlock()
            }
        }
        var out: [CheckResult] = []
        for (v, label) in ["estirada un 6 %", "estirada un 6 % y +2 st"].enumerated() {
            let t = tallies[v]
            let n = Double(max(1, t.tested))
            let need = v == 0 ? 0.9 : 0.8
            out.append(CheckResult("variante \(label): su original o una variante suya, la primera", pass: Double(t.variant1) / n >= need,
                                   value: Double(t.variant1) / n, limit: String(format: "≥ %.2f", need),
                                   "\(t.variant1)/\(t.tested); el original justo el primero \(t.top1), entre los 3 primeros \(t.top3)"
                                       + (t.misses.isEmpty ? "" : "; fallos: " + t.misses.joined(separator: "; "))))
        }
        return out
    }

    /// Misma canción, también en otra mezcla: «night-drive» y «night-drive-long-mix».
    static func sameSong(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "-") || b.hasPrefix(a + "-") }

    static func suggestionChecks(file: SessionController.File, index: SampleIndex, label: String) -> [CheckResult] {
        let session = SessionController(mixer: Mixer(sampleRate: 48000, bpm: file.bpm), synchronous: true)
        session.useCache = true
        session.restore(file)
        let library = SampleLibrary(sessionDirs: [], folders: [])
        library.use(index)
        session.suggest.library = library
        return exercise(session, label: label)
    }

    /// Toca en diferido: `beats` tiempos al tempo de la sesión, vaciando los eventos.
    static func play(_ s: SessionController, beats: Double) {
        let n = Int(beats * 60 / s.bpm * s.mixer.sampleRate)
        var l = [Float](repeating: 0, count: 480), r = [Float](repeating: 0, count: 480)
        var done = 0
        while done < n {
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in s.mixer.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!) }
            }
            s.pump()
            done += 480
        }
    }

    static func describe(_ c: [Suggestion]) -> String {
        c.map { "[\($0.kind.rawValue)] \($0.title) — \($0.reason)" }.joined(separator: " | ")
    }

    /// El recorrido de las sugerencias sobre una sesión ya cargada: arrancar, que entre el bajo,
    /// «¿y ahora?», traer un sample de la librería a una casilla vaciada, quitar una pista y lo
    /// mismo por el protocolo del iPad.
    static func exercise(_ s: SessionController, label: String) -> [CheckResult] {
        var out: [CheckResult] = []
        let sg = s.suggest
        let tag = "sugerencias \(label)"
        let roles = (0..<SessionController.tracks).map { t in
            sg.role(t, clips: (0..<SessionController.scenes).compactMap { sc in
                let i = s.slot(SlotID(track: t, scene: sc))
                return i.status == .ready ? Suggester.Clip(scene: sc, name: i.name, path: i.path ?? "", density: nil,
                                                           features: i.path.flatMap(sg.features)) : nil
            })
        }

        // 1. Sin nada sonando: arrancar, con la batería.
        let t0 = Date()
        sg.refresh()
        let ms = Date().timeIntervalSince(t0) * 1000
        let first = sg.cards
        let drums = roles.firstIndex(of: .bateria)
        out.append(CheckResult("\(tag): sin nada sonando, 2 o 3 caminos y el primero arranca\(drums != nil ? " con la batería" : "")",
                               pass: (2...3).contains(first.count) && first.first?.kind == .start && (drums == nil || first.first?.track == drums),
                               value: Double(first.count), limit: "2-3", describe(first)))
        guard let start = first.first else { return out }
        sg.apply(id: start.id)
        play(s, beats: 1)
        out.append(CheckResult("\(tag): un toque arranca la pista", pass: s.playingSlot[start.track] != nil,
                               "pista \(start.track + 1): \(s.playingSlot[start.track].map { "escena \($0 + 1)" } ?? "callada")"))

        // 2. Con el ritmo sonando, que entre el bajo.
        play(s, beats: 4)
        sg.refresh()
        let second = sg.cards
        if let bass = roles.firstIndex(of: .bajo) {
            let card = second.first { $0.kind == .enter && $0.track == bass }
            out.append(CheckResult("\(tag): con la batería sonando, propone que entre el bajo", pass: card != nil, describe(second)))
            if let card {
                sg.apply(id: card.id)
                play(s, beats: 5)
                out.append(CheckResult("\(tag): el bajo entra en su compás", pass: s.playingSlot[bass] != nil,
                                       "pista \(bass + 1): \(s.playingSlot[bass].map { "escena \($0 + 1)" } ?? "callada")"))
            }
        }

        // 3. «¿Y ahora?»: otras distintas.
        sg.refresh()
        let before = Set(sg.cards.map(\.key))
        sg.more()
        let after = Set(sg.cards.map(\.key))
        // Con caminos de sobra, todas nuevas; si hay pocos, al menos una; si no hay más, las mismas.
        let pool = sg.candidates(playing: s.playingSlot, now: s.live.beat).count
        let fresh = after.subtracting(before).count
        out.append(CheckResult("\(tag): «¿y ahora?» trae otras",
                               pass: pool >= 2 * Suggester.maxCards ? fresh == after.count && fresh > 0 : fresh > 0 || pool <= before.count,
                               value: Double(fresh), "\(fresh) nuevas de \(after.count), \(pool) caminos posibles: " + describe(sg.cards)))

        // 4. Traer de la librería a una casilla vacía: se vacía una de una pista que no suene.
        if !(sg.library?.entries.isEmpty ?? true),
           let t = (0..<SessionController.tracks).first(where: { s.playingSlot[$0] == nil && [.voz, .teclas, .guitarra].contains(roles[$0]) })
            ?? (0..<SessionController.tracks).first(where: { s.playingSlot[$0] == nil && roles[$0] != .otro }) {
            var removedPath: String?
            if let victim = (0..<SessionController.scenes).reversed().first(where: { s.slot(SlotID(track: t, scene: $0)).status != .empty }) {
                removedPath = s.slot(SlotID(track: t, scene: victim)).path?.precomposedStringWithCanonicalMapping
                s.clear(SlotID(track: t, scene: victim))
            }
            // Lo recién quitado vale como sugerencia, pero aquí se busca algo nuevo.
            var bring: Suggestion?
            for _ in 0..<10 {
                sg.refresh()
                if let b = sg.cards.first(where: { c in
                    guard c.kind == .bring, c.track == t, case .load(let p, _, _) = c.action else { return false }
                    return p != removedPath
                }) { bring = b; break }
                sg.more()
            }
            out.append(CheckResult("\(tag): con una casilla vacía en \(roles[t].title), trae algo de la librería",
                                   pass: bring != nil, bring.map { "\($0.title) — \($0.reason)" } ?? describe(sg.cards)))
            if let bring, case .load(let path, let slot, _) = bring.action, let f = sg.library?.entry(path) {
                func tempoFits(_ e: SampleFeatures, _ lo: Double, _ hi: Double) -> Bool {
                    e.bpm.map { b -> Bool in let r = Similarity.tempoRelation(s.bpm, b).stretch; return r > lo && r < hi } ?? true
                }
                func keyFits(_ e: SampleFeatures) -> Bool { !e.tonal || Similarity.keyRelation(s.key, e.musicalKey).compatible }
                // Si hay algo que cuadre del todo, tiene que ser eso; si no, vale lo que se estire o transponga más.
                let strictExists = sg.library!.entries.contains { $0.role == roles[t] && $0.kind == .loop && tempoFits($0, 0.8, 1.25) && keyFits($0) }
                let tempoOK = strictExists ? tempoFits(f, 0.8, 1.25) : tempoFits(f, 0.7, 1.43)
                let keyOK = !strictExists || keyFits(f)
                let fresh = !(0..<SessionController.tracks).contains { tr in
                    (0..<SessionController.scenes).contains { s.slot(SlotID(track: tr, scene: $0)).path?.precomposedStringWithCanonicalMapping == path }
                }
                out.append(CheckResult("\(tag): lo traído es del mismo tipo, cuadra en tempo y tonalidad y no estaba en la sesión",
                                       pass: f.role == roles[t] && tempoOK && keyOK && fresh,
                                       "\(f.role.title) · \(f.bpm.map { "\(Int($0.rounded())) BPM" } ?? "-") · \(f.tonal ? f.key ?? "-" : "sin tono") · sesión \(Int(s.bpm.rounded())) BPM \(s.key.short)"))
                sg.apply(id: bring.id)
                play(s, beats: 5)
                // Con «ordenar siempre por densidad» puede acabar en otra casilla de la pista.
                let now = (0..<SessionController.scenes).first { s.slot(SlotID(track: slot.track, scene: $0)).path?.precomposedStringWithCanonicalMapping == path }
                out.append(CheckResult("\(tag): un toque lo carga en la casilla vacía y entra",
                                       pass: now != nil && s.playingSlot[slot.track] == now,
                                       "pista \(slot.track + 1): cargado en la casilla \(slot.scene + 1)\(now.map { $0 != slot.scene ? ", ordenado a la \($0 + 1)" : "" } ?? " (no está)"), suena \(s.playingSlot[slot.track].map { "\($0 + 1)" } ?? "-")"))
            }
        }

        // 5. Con muchas pistas sonando aparece «quita».
        s.launchScene(0)
        play(s, beats: 5)
        let busy = s.playingSlot.compactMap { $0 }.count
        var drop: Suggestion?
        for _ in 0..<10 {
            sg.refresh()
            if let d = sg.cards.first(where: { $0.kind == .drop }) { drop = d; break }
            sg.more()
        }
        out.append(CheckResult("\(tag): con \(busy) pistas sonando propone quitar una", pass: busy < 4 || drop != nil,
                               drop.map { "\($0.title) — \($0.reason)" } ?? describe(sg.cards)))
        if let drop {
            sg.apply(id: drop.id)
            play(s, beats: 5)
            out.append(CheckResult("\(tag): y un toque la quita", pass: s.playingSlot[drop.track] == nil, "pista \(drop.track + 1)"))
        }

        // 6. Por el protocolo, como el iPad.
        sg.refresh()
        let state = RemoteAdapter.state(s, title: label, dirty: false, sessions: [])
        let ids = state.suggestions?.cards.map(\.id) ?? []
        out.append(CheckResult("\(tag): viajan en el estado del iPad", pass: !ids.isEmpty && ids == sg.cards.map(\.id),
                               value: Double(ids.count), state.suggestions?.note ?? "-"))
        let keys = Set(sg.cards.map(\.key))
        RemoteAdapter.apply(RemoteSuggestions.more, to: s)
        let pool2 = sg.candidates(playing: s.playingSlot, now: s.live.beat).count
        out.append(CheckResult("\(tag): «¿y ahora?» desde el iPad", pass: Set(sg.cards.map(\.key)) != keys || pool2 <= keys.count,
                               "\(pool2) caminos posibles: " + describe(sg.cards)))
        if let c = sg.cards.first {
            RemoteAdapter.apply(RemoteSuggestions.apply(c.id), to: s)
            play(s, beats: 5)
            let ok: Bool
            switch c.action {
            case .launch(let slot), .load(_, let slot, _): ok = s.playingSlot[slot.track] == slot.scene
            case .stop(let t): ok = s.playingSlot[t] == nil
            }
            out.append(CheckResult("\(tag): aplicar desde el iPad", pass: ok, c.title))
        }

        // Rápido: se puntúa en el hilo principal.
        let t1 = Date()
        for _ in 0..<10 { sg.more() }
        let avg = Date().timeIntervalSince(t1) * 100
        out.append(CheckResult("\(tag): calcular las sugerencias", pass: avg < 30, value: avg, limit: "< 30 ms",
                               String(format: "%.1f ms de media con %d samples en la librería (la primera vez %.1f ms)",
                                      avg, sg.library?.entries.count ?? 0, ms)))
        return out
    }

    // MARK: - Sintético (selftest)

    /// Línea de bajo: una nota por tiempo (o dos, `busy`) en la tónica y la quinta, una octava abajo.
    static func bassLine(key: MusicalKey, bpm: Double, bars: Int, busy: Bool, sampleRate sr: Double) -> StereoBuffer {
        let beat = 60 / bpm * sr
        let total = Int((Double(bars * 4) * beat).rounded())
        var out = [Float](repeating: 0, count: total)
        let per = busy ? 2 : 1
        for n in 0..<(bars * 4 * per) {
            let midi = 36.0 + Double(key.tonic) + (n % 4 == 3 ? 7 : 0)
            let f = 440 * pow(2, (midi - 69) / 12)
            let start = Int((Double(n) * beat / Double(per)).rounded())
            let len = Int(beat / Double(per) * 0.9)
            for i in 0..<len where start + i < total {
                let t = Double(i) / sr
                let env = min(1, t / 0.005) * exp(-t * 3)
                out[start + i] += Float((sin(2 * .pi * f * t) + 0.3 * sin(4 * .pi * f * t)) * 0.5 * env)
            }
        }
        return StereoBuffer(left: out, right: out, sampleRate: sr)
    }

    /// Índice incremental, tonalidades y tempos compatibles y sugerencias, con ficheros sintéticos
    /// en una carpeta temporal.
    public static func quick(outDir: URL, sampleRate sr: Double = 48000) -> [CheckResult] {
        var out: [CheckResult] = []
        // Tonalidad y tempo.
        let am = MusicalKey.parse("Am")!
        let cases: [(String, Similarity.KeyRelation)] = [("Am", .same), ("C", .relative), ("Em", .fifth), ("Dm", .fifth),
                                                          ("G", .fifth), ("Bbm", .other(1)), ("A", .other(-3))]
        let wrong = cases.filter { Similarity.keyRelation(am, MusicalKey.parse($0.0)!) != $0.1 }
        out.append(CheckResult("parecidos: tonalidades compatibles con Am", pass: wrong.isEmpty,
                               wrong.isEmpty ? "misma, relativa (C), quinta y cuarta (Em, Dm, G); Bbm y A se transponen" : "fallan \(wrong.map(\.0))"))
        let t1 = Similarity.tempoRelation(70, 140), t2 = Similarity.tempoRelation(120, 126), t3 = Similarity.tempoRelation(128, 63)
        out.append(CheckResult("parecidos: tempo a la mitad y al doble no cuenta",
                               pass: t1.factor == 0.5 && abs(t1.stretch - 1) < 1e-9 && t2.factor == 1 && abs(t2.stretch - 1.05) < 1e-9
                                   && t3.factor == 2 && abs(t3.stretch - 126.0 / 128) < 1e-9,
                               String(format: "70↔140 ×%.1f, 120↔126 estira %.3f, 128↔63 ×%.0f", t1.factor, t2.stretch, t3.factor)))

        // Carpeta de samples sintéticos (con nombres como los de las parrillas).
        let dir = outDir.appendingPathComponent("similares", isDirectory: true)
        let songs = dir.appendingPathComponent("Canciones", isDirectory: true)
        let lib = songs.appendingPathComponent("sint_v1", isDirectory: true)
        let sessions = dir.appendingPathComponent("Sesiones", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let A = MusicalKey.parse("A")!, C = MusicalKey.parse("C")!
        let files: [(String, StereoBuffer)] = [
            ("sint Batería 1 120 bpm 2c", Synth.drums(bpm: 120, bars: 2, sampleRate: sr)),
            ("sint Batería 2 120 bpm 1c", Synth.drums(bpm: 120, bars: 1, sampleRate: sr)),
            ("sint Batería 3 120 bpm 4c", Synth.drums(bpm: 120, bars: 4, sampleRate: sr)),
            ("sint Bajo 1 120 bpm A 2c", bassLine(key: A, bpm: 120, bars: 2, busy: false, sampleRate: sr)),
            ("sint Bajo 2 120 bpm A 2c", bassLine(key: A, bpm: 120, bars: 2, busy: true, sampleRate: sr)),
            ("sint Bajo 3 118 bpm C 2c", bassLine(key: C, bpm: 118, bars: 2, busy: false, sampleRate: sr)),
            ("sint Teclas 1 120 bpm Am 4c", Synth.chords(key: am, bpm: 120, bars: 4, sampleRate: sr)),
            ("sint Teclas 2 120 bpm C 4c", Synth.chords(key: C, bpm: 120, bars: 4, sampleRate: sr)),
        ]
        for (name, b) in files { try? AudioIO.writeWAV(b, to: lib.appendingPathComponent(name + ".wav")) }
        func path(_ name: String) -> String { lib.appendingPathComponent(name + ".wav").path }
        // Sesión: batería, bajo y teclas; el bajo 3 y las teclas 2 solo están en la carpeta.
        let file = SessionController.File(
            bpm: 120, key: "Am", quantum: 4, masterDb: -3,
            tracks: ["Batería", "Bajo", "Teclas"].map { TrackMix(name: $0) } + (3..<8).map { TrackMix(name: "\($0 + 1)") },
            slots: [.init(track: 0, scene: 0, path: path("sint Batería 2 120 bpm 1c"), kind: nil, autoPitch: false),
                    .init(track: 0, scene: 1, path: path("sint Batería 1 120 bpm 2c"), kind: nil, autoPitch: false),
                    .init(track: 0, scene: 2, path: path("sint Batería 3 120 bpm 4c"), kind: nil, autoPitch: false),
                    .init(track: 1, scene: 0, path: path("sint Bajo 1 120 bpm A 2c"), kind: nil, autoPitch: true),
                    .init(track: 1, scene: 1, path: path("sint Bajo 2 120 bpm A 2c"), kind: nil, autoPitch: true),
                    .init(track: 2, scene: 0, path: path("sint Teclas 1 120 bpm Am 4c"), kind: nil, autoPitch: true)])
        try? JSONEncoder().encode(file).write(to: sessions.appendingPathComponent("sint.json"))

        let sources = SampleIndex.sources(sessionDirs: [sessions], folders: [songs])
        let (index, r1) = SampleIndex.update(SampleIndex(), sources: sources, workers: 2)
        let roles = Dictionary(index.entries.map { ($0.name, $0.role) }, uniquingKeysWith: { a, _ in a })
        let roleOK = files.allSatisfy { name, _ in
            roles[name] == (name.contains("Batería") ? .bateria : name.contains("Bajo") ? .bajo : .teclas)
        }
        out.append(CheckResult("parecidos: índice de la carpeta y tipos por el nombre",
                               pass: index.entries.count == files.count && roleOK
                                   && index.entries.first { $0.name.hasPrefix("sint Bajo 1") }?.track == "Bajo",
                               value: Double(index.entries.count), limit: "\(files.count)",
                               "\(r1.computed) medidos en \(String(format: "%.2f", r1.seconds)) s; "
                                   + index.entries.map { "\($0.name): \($0.role.title)" }.joined(separator: ", ")))
        // Vecinos solo por el audio: batería con batería, bajo con bajo.
        var nearOK = 0, nearTotal = 0, nearText: [String] = []
        for q in index.entries {
            guard let m = Similarity.nearest(to: q, in: index.entries, count: 1, audioOnly: true, where: { $0.path != q.path }).first else { continue }
            nearTotal += 1
            if m.entry.role == q.role { nearOK += 1 } else { nearText.append("\(q.name) → \(m.entry.name)") }
        }
        out.append(CheckResult("parecidos: el vecino de cada uno es de su tipo (solo audio)", pass: nearOK == nearTotal,
                               value: Double(nearOK), limit: "\(nearTotal)", nearText.isEmpty ? "todos" : nearText.joined(separator: "; ")))
        // Incremental.
        let (again, r2) = SampleIndex.update(index, sources: sources, workers: 2)
        let changed = lib.appendingPathComponent("sint Batería 3 120 bpm 4c.wav")
        try? AudioIO.writeWAV(Synth.drums(bpm: 120, bars: 2, sampleRate: sr), to: changed)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: changed.path)
        let removed = lib.appendingPathComponent("sint Teclas 2 120 bpm C 4c.wav")
        try? FileManager.default.removeItem(at: removed)
        let sources3 = SampleIndex.sources(sessionDirs: [sessions], folders: [songs])
        let (third, r3) = SampleIndex.update(again, sources: sources3, workers: 2)
        out.append(CheckResult("parecidos: incremental (solo lo nuevo o cambiado)",
                               pass: r2.computed == 0 && r2.kept == files.count && r3.computed == 1 && r3.removed == 1
                                   && third.entries.count == files.count - 1,
                               "sin cambios: \(r2.kept) se quedan y \(r2.computed) medidos; tras cambiar uno y borrar otro: \(r3.computed) medido, \(r3.removed) quitado"))
        let saved = dir.appendingPathComponent("indice.json")
        try? third.save(saved)
        out.append(CheckResult("parecidos: guardar y leer el índice", pass: SampleIndex.load(saved).entries == third.entries,
                               saved.lastPathComponent))
        // Para las sugerencias vuelven las teclas en Do: están en la librería, no en la sesión.
        try? AudioIO.writeWAV(Synth.chords(key: C, bpm: 120, bars: 4, sampleRate: sr), to: removed)
        let (full, _) = SampleIndex.update(third, sources: SampleIndex.sources(sessionDirs: [sessions], folders: [songs]), workers: 2)

        let session = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
        session.restore(file)
        let library = SampleLibrary(indexURL: saved, sessionDirs: [], folders: [])
        library.use(full)
        session.suggest.library = library
        out += exercise(session, label: "sintéticas")
        return out
    }
}
