import Foundation
import LoopGridRemote

/// Tests of the similarity index and of the suggestions.
///
/// - `run`: with the real index (sessions and grids). Precision by type (are the neighbors of
///   a drum loop drum loops?), stretched and transposed variants that must find their
///   original, and suggestions on a real session.
/// - `quick`: synthetic material in a temporary folder, for the selftest: incremental index,
///   compatible keys and tempos, and suggestions that get applied.
public enum SimilarTest {
    // MARK: - With real data

    public static func run(index: SampleIndex, variants: Int, sessionFile: URL?) -> [CheckResult] {
        var out: [CheckResult] = []
        let entries = index.entries
        out.append(CheckResult("index with samples", pass: entries.count >= 100, value: Double(entries.count), limit: "≥ 100",
                               "\(Set(entries.map(\.group)).count) songs or packs"))
        out += precision(entries)
        out += variantChecks(entries, count: variants)
        if let sessionFile, let data = try? Data(contentsOf: sessionFile),
           let file = try? JSONDecoder().decode(SessionController.File.self, from: data) {
            out += suggestionChecks(file: file, index: index, label: sessionFile.deletingPathExtension().lastPathComponent)
        }
        return out
    }

    /// Neighbors of the same type among the 5 closest, with audio only (without looking at type).
    static func precision(_ entries: [SampleFeatures]) -> [CheckResult] {
        var out: [CheckResult] = []
        let labeled = entries.filter { $0.role != .otro && $0.kind == .loop }
        guard labeled.count > 20 else { return [CheckResult("accuracy by type", pass: false, "few samples with a type")] }
        var hits: [SampleRole: (any: Double, cross: Double, n: Int)] = [:]
        var self1 = 0
        let k = 5
        for q in labeled {
            let near = Similarity.nearest(to: q, in: labeled, count: k + 1, audioOnly: true)
            // An exact duplicate (the same audio in two grids) ties at distance 0.
            if near.first?.entry.path == q.path || near.first?.distance == 0 { self1 += 1 }
            let others = near.filter { $0.entry.path != q.path }.prefix(k)
            let cross = Similarity.nearest(to: q, in: labeled, count: k, audioOnly: true) { $0.group != q.group }
            var h = hits[q.role] ?? (0, 0, 0)
            h.any += Double(others.filter { $0.entry.role == q.role }.count) / Double(max(1, others.count))
            h.cross += Double(cross.filter { $0.entry.role == q.role }.count) / Double(max(1, cross.count))
            h.n += 1
            hits[q.role] = h
        }
        out.append(CheckResult("the closest to each clip is itself", pass: self1 == labeled.count,
                               value: Double(self1) / Double(labeled.count), limit: "100%", "\(self1)/\(labeled.count)"))
        var totalAny = 0.0, totalCross = 0.0
        for role in SampleRole.allCases {
            guard let h = hits[role], h.n >= 10 else { continue }
            let pAny = h.any / Double(h.n), pCross = h.cross / Double(h.n)
            totalAny += h.any
            totalCross += h.cross
            let chance = Double(h.n) / Double(labeled.count)
            // Rhythm and bass must separate well; for the rest (mixes, «resto», vocals) beating chance is enough.
            let need = [.bateria, .bajo].contains(role) ? 0.7 : max(2 * chance, 0.3)
            out.append(CheckResult("accuracy \(role.title) (5 neighbors, audio only)", pass: pAny >= need, value: pAny,
                                   limit: String(format: "≥ %.2f", need),
                                   String(format: "%d clips; between different songs %.2f; at random %.2f", h.n, pCross, chance)))
        }
        let n = Double(labeled.count)
        out.append(CheckResult("average accuracy by type", pass: totalAny / n >= 0.6, value: totalAny / n, limit: "≥ 0.60",
                               String(format: "between different songs %.2f", totalCross / n)))
        return out
    }

    /// Variants of a clip like the ones LoopGrid makes: stretched by 6 % (and also raised 2
    /// semitones). They must find their original, or a variant of it (same type and same
    /// song), as the closest. With transposition only the audio is compared: the
    /// key changes on purpose.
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
                // With the original's name: tempo comes from the name and the duration, as in the app.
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
        for (v, label) in ["stretched by 6%", "stretched by 6% and +2 st"].enumerated() {
            let t = tallies[v]
            let n = Double(max(1, t.tested))
            let need = v == 0 ? 0.9 : 0.8
            out.append(CheckResult("variant \(label): its original or one of its variants comes first", pass: Double(t.variant1) / n >= need,
                                   value: Double(t.variant1) / n, limit: String(format: "≥ %.2f", need),
                                   "\(t.variant1)/\(t.tested); the exact original first \(t.top1), among the first 3 \(t.top3)"
                                       + (t.misses.isEmpty ? "" : "; misses: " + t.misses.joined(separator: "; "))))
        }
        return out
    }

    /// Same song, also in another mix: “night-drive” and “night-drive-long-mix”.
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

    /// Plays offline: `beats` beats at the session's tempo, draining the events.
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

    /// The suggestions walkthrough on an already loaded session: get started, bring in the bass,
    /// “what next?”, bring a sample from the library to an emptied cell, remove a track and the
    /// same over the iPad protocol.
    static func exercise(_ s: SessionController, label: String) -> [CheckResult] {
        var out: [CheckResult] = []
        let sg = s.suggest
        let tag = "suggestions \(label)"
        let roles = (0..<SessionController.tracks).map { t in
            sg.role(t, clips: (0..<SessionController.scenes).compactMap { sc in
                let i = s.slot(SlotID(track: t, scene: sc))
                return i.status == .ready ? Suggester.Clip(scene: sc, name: i.name, path: i.path ?? "", density: nil,
                                                           features: i.path.flatMap(sg.features)) : nil
            })
        }

        // 1. With nothing playing: get started, with the drums.
        let t0 = Date()
        sg.refresh()
        let ms = Date().timeIntervalSince(t0) * 1000
        let first = sg.cards
        let drums = roles.firstIndex(of: .bateria)
        out.append(CheckResult("\(tag): with nothing playing, 2 or 3 options and the first one starts\(drums != nil ? " with the drums" : "")",
                               pass: (2...3).contains(first.count) && first.first?.kind == .start && (drums == nil || first.first?.track == drums),
                               value: Double(first.count), limit: "2-3", describe(first)))
        guard let start = first.first else { return out }
        sg.apply(id: start.id)
        play(s, beats: 1)
        out.append(CheckResult("\(tag): one tap starts the track", pass: s.playingSlot[start.track] != nil,
                               "track \(start.track + 1): \(s.playingSlot[start.track].map { "scene \($0 + 1)" } ?? "silent")"))

        // 2. With the rhythm playing, bring in the bass.
        play(s, beats: 4)
        sg.refresh()
        let second = sg.cards
        if let bass = roles.firstIndex(of: .bajo) {
            let card = second.first { $0.kind == .enter && $0.track == bass }
            out.append(CheckResult("\(tag): with the drums playing, suggests bringing in the bass", pass: card != nil, describe(second)))
            if let card {
                sg.apply(id: card.id)
                play(s, beats: 5)
                out.append(CheckResult("\(tag): the bass comes in on its bar", pass: s.playingSlot[bass] != nil,
                                       "track \(bass + 1): \(s.playingSlot[bass].map { "scene \($0 + 1)" } ?? "silent")"))
            }
        }

        // 3. “What next?”: different ones.
        sg.refresh()
        let before = Set(sg.cards.map(\.key))
        sg.more()
        let after = Set(sg.cards.map(\.key))
        // With plenty of paths, all new; if few, at least one; if no more, the same ones.
        let pool = sg.candidates(playing: s.playingSlot, now: s.live.beat).count
        let fresh = after.subtracting(before).count
        out.append(CheckResult("\(tag): “What next?” brings others",
                               pass: pool >= 2 * Suggester.maxCards ? fresh == after.count && fresh > 0 : fresh > 0 || pool <= before.count,
                               value: Double(fresh), "\(fresh) new out of \(after.count), \(pool) possible options: " + describe(sg.cards)))

        // 4. Bring from the library to an empty cell: one is emptied on a track that isn't playing.
        if !(sg.library?.entries.isEmpty ?? true),
           let t = (0..<SessionController.tracks).first(where: { s.playingSlot[$0] == nil && [.voz, .teclas, .guitarra].contains(roles[$0]) })
            ?? (0..<SessionController.tracks).first(where: { s.playingSlot[$0] == nil && roles[$0] != .otro }) {
            var removedPath: String?
            if let victim = (0..<SessionController.scenes).reversed().first(where: { s.slot(SlotID(track: t, scene: $0)).status != .empty }) {
                removedPath = s.slot(SlotID(track: t, scene: victim)).path?.precomposedStringWithCanonicalMapping
                s.clear(SlotID(track: t, scene: victim))
            }
            // What was just removed is a valid suggestion, but here something new is wanted.
            var bring: Suggestion?
            for _ in 0..<10 {
                sg.refresh()
                if let b = sg.cards.first(where: { c in
                    guard c.kind == .bring, c.track == t, case .load(let p, _, _) = c.action else { return false }
                    return p != removedPath
                }) { bring = b; break }
                sg.more()
            }
            out.append(CheckResult("\(tag): with an empty cell in \(roles[t].title), brings something from the library",
                                   pass: bring != nil, bring.map { "\($0.title) — \($0.reason)" } ?? describe(sg.cards)))
            if let bring, case .load(let path, let slot, _) = bring.action, let f = sg.library?.entry(path) {
                func tempoFits(_ e: SampleFeatures, _ lo: Double, _ hi: Double) -> Bool {
                    e.bpm.map { b -> Bool in let r = Similarity.tempoRelation(s.bpm, b).stretch; return r > lo && r < hi } ?? true
                }
                func keyFits(_ e: SampleFeatures) -> Bool { !e.tonal || Similarity.keyRelation(s.key, e.musicalKey).compatible }
                // If something fits fully, it must be that; otherwise what stretches or transposes more will do.
                let strictExists = sg.library!.entries.contains { $0.role == roles[t] && $0.kind == .loop && tempoFits($0, 0.8, 1.25) && keyFits($0) }
                let tempoOK = strictExists ? tempoFits(f, 0.8, 1.25) : tempoFits(f, 0.7, 1.43)
                let keyOK = !strictExists || keyFits(f)
                let fresh = !(0..<SessionController.tracks).contains { tr in
                    (0..<SessionController.scenes).contains { s.slot(SlotID(track: tr, scene: $0)).path?.precomposedStringWithCanonicalMapping == path }
                }
                out.append(CheckResult("\(tag): what it brings is the same type, fits in tempo and key and wasn't in the session",
                                       pass: f.role == roles[t] && tempoOK && keyOK && fresh,
                                       "\(f.role.title) · \(f.bpm.map { "\(Int($0.rounded())) BPM" } ?? "-") · \(f.tonal ? f.key ?? "-" : "no key") · session \(Int(s.bpm.rounded())) BPM \(s.key.short)"))
                sg.apply(id: bring.id)
                play(s, beats: 5)
                // With “always sort by density” it may end up in another cell of the track.
                let now = (0..<SessionController.scenes).first { s.slot(SlotID(track: slot.track, scene: $0)).path?.precomposedStringWithCanonicalMapping == path }
                out.append(CheckResult("\(tag): one tap loads it into the empty cell and it comes in",
                                       pass: now != nil && s.playingSlot[slot.track] == now,
                                       "track \(slot.track + 1): loaded into cell \(slot.scene + 1)\(now.map { $0 != slot.scene ? ", sorted to \($0 + 1)" : "" } ?? " (not there)"), playing \(s.playingSlot[slot.track].map { "\($0 + 1)" } ?? "-")"))
            }
        }

        // 5. With many tracks playing, “remove” shows up.
        s.launchScene(0)
        play(s, beats: 5)
        let busy = s.playingSlot.compactMap { $0 }.count
        var drop: Suggestion?
        for _ in 0..<10 {
            sg.refresh()
            if let d = sg.cards.first(where: { $0.kind == .drop }) { drop = d; break }
            sg.more()
        }
        out.append(CheckResult("\(tag): with \(busy) tracks playing, suggests removing one", pass: busy < 4 || drop != nil,
                               drop.map { "\($0.title) — \($0.reason)" } ?? describe(sg.cards)))
        if let drop {
            sg.apply(id: drop.id)
            play(s, beats: 5)
            out.append(CheckResult("\(tag): and one tap removes it", pass: s.playingSlot[drop.track] == nil, "track \(drop.track + 1)"))
        }

        // 6. Over the protocol, like the iPad.
        sg.refresh()
        let state = RemoteAdapter.state(s, title: label, dirty: false, sessions: [])
        let ids = state.suggestions?.cards.map(\.id) ?? []
        out.append(CheckResult("\(tag): they travel in the iPad's state", pass: !ids.isEmpty && ids == sg.cards.map(\.id),
                               value: Double(ids.count), state.suggestions?.note ?? "-"))
        let keys = Set(sg.cards.map(\.key))
        RemoteAdapter.apply(RemoteSuggestions.more, to: s)
        let pool2 = sg.candidates(playing: s.playingSlot, now: s.live.beat).count
        out.append(CheckResult("\(tag): “What next?” from the iPad", pass: Set(sg.cards.map(\.key)) != keys || pool2 <= keys.count,
                               "\(pool2) possible options: " + describe(sg.cards)))
        if let c = sg.cards.first {
            RemoteAdapter.apply(RemoteSuggestions.apply(c.id), to: s)
            play(s, beats: 5)
            let ok: Bool
            switch c.action {
            case .launch(let slot), .load(_, let slot, _): ok = s.playingSlot[slot.track] == slot.scene
            case .stop(let t): ok = s.playingSlot[t] == nil
            }
            out.append(CheckResult("\(tag): apply from the iPad", pass: ok, c.title))
        }

        // Fast: scoring is done on the main thread.
        let t1 = Date()
        for _ in 0..<10 { sg.more() }
        let avg = Date().timeIntervalSince(t1) * 100
        out.append(CheckResult("\(tag): working out the suggestions", pass: avg < 30, value: avg, limit: "< 30 ms",
                               String(format: "%.1f ms on average with %d samples in the library (the first time %.1f ms)",
                                      avg, sg.library?.entries.count ?? 0, ms)))
        return out
    }

    // MARK: - Synthetic (selftest)

    /// Bass line: one note per beat (or two, `busy`) on the tonic and the fifth, an octave down.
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

    /// Incremental index, compatible keys and tempos and suggestions, with synthetic files
    /// in a temporary folder.
    public static func quick(outDir: URL, sampleRate sr: Double = 48000) -> [CheckResult] {
        var out: [CheckResult] = []
        // Key and tempo.
        let am = MusicalKey.parse("Am")!
        let cases: [(String, Similarity.KeyRelation)] = [("Am", .same), ("C", .relative), ("Em", .fifth), ("Dm", .fifth),
                                                          ("G", .fifth), ("Bbm", .other(1)), ("A", .other(-3))]
        let wrong = cases.filter { Similarity.keyRelation(am, MusicalKey.parse($0.0)!) != $0.1 }
        out.append(CheckResult("similar: keys compatible with Am", pass: wrong.isEmpty,
                               wrong.isEmpty ? "same, relative (C), fifth and fourth (Em, Dm, G); Bbm and A are transposed" : "failing: \(wrong.map(\.0))"))
        let t1 = Similarity.tempoRelation(70, 140), t2 = Similarity.tempoRelation(120, 126), t3 = Similarity.tempoRelation(128, 63)
        out.append(CheckResult("similar: half and double tempo don't count",
                               pass: t1.factor == 0.5 && abs(t1.stretch - 1) < 1e-9 && t2.factor == 1 && abs(t2.stretch - 1.05) < 1e-9
                                   && t3.factor == 2 && abs(t3.stretch - 126.0 / 128) < 1e-9,
                               String(format: "70↔140 ×%.1f, 120↔126 stretches %.3f, 128↔63 ×%.0f", t1.factor, t2.stretch, t3.factor)))

        // Folder of synthetic samples (with names like those in the grids).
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
        // Session: drums, bass and keys; bass 3 and keys 2 are only in the folder.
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
        out.append(CheckResult("similar: folder index and types from the name",
                               pass: index.entries.count == files.count && roleOK
                                   && index.entries.first { $0.name.hasPrefix("sint Bajo 1") }?.track == "Bajo",
                               value: Double(index.entries.count), limit: "\(files.count)",
                               "\(r1.computed) measured in \(String(format: "%.2f", r1.seconds)) s; "
                                   + index.entries.map { "\($0.name): \($0.role.title)" }.joined(separator: ", ")))
        // Neighbors by audio alone: drums with drums, bass with bass.
        var nearOK = 0, nearTotal = 0, nearText: [String] = []
        for q in index.entries {
            guard let m = Similarity.nearest(to: q, in: index.entries, count: 1, audioOnly: true, where: { $0.path != q.path }).first else { continue }
            nearTotal += 1
            if m.entry.role == q.role { nearOK += 1 } else { nearText.append("\(q.name) → \(m.entry.name)") }
        }
        out.append(CheckResult("similar: each one's neighbor is of its type (audio only)", pass: nearOK == nearTotal,
                               value: Double(nearOK), limit: "\(nearTotal)", nearText.isEmpty ? "all" : nearText.joined(separator: "; ")))
        // Incremental.
        let (again, r2) = SampleIndex.update(index, sources: sources, workers: 2)
        let changed = lib.appendingPathComponent("sint Batería 3 120 bpm 4c.wav")
        try? AudioIO.writeWAV(Synth.drums(bpm: 120, bars: 2, sampleRate: sr), to: changed)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: changed.path)
        let removed = lib.appendingPathComponent("sint Teclas 2 120 bpm C 4c.wav")
        try? FileManager.default.removeItem(at: removed)
        let sources3 = SampleIndex.sources(sessionDirs: [sessions], folders: [songs])
        let (third, r3) = SampleIndex.update(again, sources: sources3, workers: 2)
        out.append(CheckResult("similar: incremental (only what is new or changed)",
                               pass: r2.computed == 0 && r2.kept == files.count && r3.computed == 1 && r3.removed == 1
                                   && third.entries.count == files.count - 1,
                               "no changes: \(r2.kept) kept and \(r2.computed) measured; after changing one and deleting another: \(r3.computed) measured, \(r3.removed) removed"))
        let saved = dir.appendingPathComponent("indice.json")
        try? third.save(saved)
        out.append(CheckResult("similar: save and read the index", pass: SampleIndex.load(saved).entries == third.entries,
                               saved.lastPathComponent))
        let base = "/x/Containers/Data/Application/"
        out.append(CheckResult("similar: the index follows the app when iOS moves its folder",
                               pass: SampleIndex.rebased(base + "AAA/Documents/a b.wav", home: base + "BBB") == base + "BBB/Documents/a b.wav"
                                   && SampleIndex.rebased("/otra/a.wav", home: base + "BBB") == "/otra/a.wav", ""))
        // For the suggestions the C keys come back: they're in the library, not in the session.
        try? AudioIO.writeWAV(Synth.chords(key: C, bpm: 120, bars: 4, sampleRate: sr), to: removed)
        let (full, _) = SampleIndex.update(third, sources: SampleIndex.sources(sessionDirs: [sessions], folders: [songs]), workers: 2)

        let session = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
        session.restore(file)
        let library = SampleLibrary(indexURL: saved, sessionDirs: [], folders: [])
        library.use(full)
        session.suggest.library = library
        out += exercise(session, label: "synthetic")
        return out
    }
}
