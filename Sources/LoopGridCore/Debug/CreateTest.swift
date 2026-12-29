import Foundation

/// ARRANGE, the song map, the combinations, the song's sheet and SAMPLE, without a sound card or a microphone.
public enum CreateTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { out.append(CheckResult(name, pass: ok, detail)) }
        let dir = outDir.appendingPathComponent("create", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let saved = (LandscapeRecorder.directory, ImproMemory.directory, Arranger.directory, MicSampler.directory)
        LandscapeRecorder.directory = dir.appendingPathComponent("scapes")
        ImproMemory.directory = dir.appendingPathComponent("impro")
        Arranger.directory = dir.appendingPathComponent("arrangements")
        MicSampler.directory = dir.appendingPathComponent("mic")
        defer { (LandscapeRecorder.directory, ImproMemory.directory, Arranger.directory, MicSampler.directory) = saved }

        // Two invented songs in their folders, as `song_grid.py` leaves them.
        let am = MusicalKey.parse("Am")!, c = MusicalKey.parse("C")!, fsm = MusicalKey.parse("F#m")!
        func song(_ name: String, _ bpm: Double, _ clips: [(String, StereoBuffer)]) -> [String] {
            let f = dir.appendingPathComponent("\(name)_v1", isDirectory: true)
            try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            return clips.map { n, b in
                let u = f.appendingPathComponent("\(name) \(n) \(Int(bpm)) bpm.wav")
                try? AudioIO.writeWAV(b, to: u)
                return u.path
            }
        }
        let one = song("uno", 120, [("Batería 1", Synth.drums(bpm: 120, bars: 2, sampleRate: sr)),
                                    ("Bajo 1", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: false, sampleRate: sr)),
                                    ("Bajo 2", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: true, sampleRate: sr)),
                                    ("Teclas 1", Synth.chords(key: am, bpm: 120, bars: 2, sampleRate: sr)),
                                    ("Teclas 2", Synth.chords(key: c, bpm: 120, bars: 2, sampleRate: sr))])
        let two = song("dos", 122, [("Batería 1", Synth.drums(bpm: 122, bars: 2, sampleRate: sr)),
                                    ("Bajo 1", SimilarTest.bassLine(key: am, bpm: 122, bars: 2, busy: false, sampleRate: sr)),
                                    ("Teclas 1", Synth.chords(key: am, bpm: 122, bars: 2, sampleRate: sr))])
        let far = song("tres", 170, [("Batería 1", Synth.drums(bpm: 170, bars: 2, sampleRate: sr)),
                                     ("Teclas 1", Synth.chords(key: fsm, bpm: 170, bars: 2, sampleRate: sr))])

        let file = SessionController.File(
            bpm: 120, key: "Am", quantum: 4, masterDb: -3,
            tracks: ["Batería", "Bajo", "Teclas"].map { TrackMix(name: $0) } + (3..<8).map { TrackMix(name: "\($0 + 1)") },
            slots: zip(one, [(0, 0), (1, 0), (1, 1), (2, 0), (2, 1)]).map { .init(track: $1.0, scene: $1.1, path: $0, kind: .loop, autoPitch: false) })
        let s = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
        s.restore(file)
        s.auto.learning = false
        s.scapes.open("uno (v1)")
        let ar = s.arranger
        func part(_ i: Int) -> Landscape.Part { .init(path: one[i].precomposedStringWithCanonicalMapping, name: "\(i)", density: 1) }
        func parts(_ d: Int?, _ b: Int?, _ k: Int?) -> [Landscape.Part?] { [d.map(part), b.map(part), k.map(part)] + Array(repeating: nil, count: 5) }

        // ARRANGE: from nothing, one landscape at a time.
        ar.suggest()
        check("arrange: with nothing yet, it proposes how to start", ar.nexts.count >= 2 && ar.nexts.allSatisfy { $0.move == .start }, "\(ar.nexts.map(\.why))")
        ar.add(parts(nil, nil, 3), bars: 2)
        check("arrange: after the first one, different ways to go on", !ar.nexts.isEmpty && Set(ar.nexts.map(\.move)).count == ar.nexts.count, "\(ar.nexts.map { "\($0.move.rawValue) \($0.score) \($0.why)" })")
        check("arrange: after a quiet start, it proposes to build", ar.nexts.contains { $0.move == .build }, "\(ar.nexts.first?.move.rawValue ?? "-")")
        let first = ar.nexts.map(\.parts)
        ar.more()
        check("arrange: “Others” does not repeat the ones on view", ar.nexts.allSatisfy { n in !first.contains(n.parts) }, "\(ar.nexts.count)")
        ar.go(3)
        check("arrange: “4 more” adds as many blocks", ar.blocks.count == 4, "\(ar.blocks.count)")
        check("arrange: neighbors are never the same", zip(ar.blocks, ar.blocks.dropFirst()).allSatisfy { $0.parts != $1.parts })
        ar.undo()
        check("arrange: undo removes the last one", ar.blocks.count == 3)
        ar.select(ar.blocks[0].id)
        let id = ar.add(parts(0, nil, nil), bars: 1)
        check("arrange: with one chosen, the new one goes after it", ar.blocks[1].id == id && ar.selected == id)
        let back = Arranger.read("uno (v1)")
        check("arrange: it is saved with the session", back?.blocks == ar.blocks, "\(back?.blocks.count ?? -1) blocks")
        s.scapes.rename("uno (v2)")
        check("arrange: save as keeps the arrangement", Arranger.read("uno (v2)")?.blocks == ar.blocks)

        // The energy shape.
        check("arrange: after a high part, it rests; after a breakdown, it builds",
              Arranger.wanted([2, 4, 7, 7]) == .drop && Arranger.wanted([5, 7, 3]) == .build && Arranger.wanted([]) == .start)

        // Playback, on the exact bar: silence where there is nothing and each block where it goes.
        ar.persist = false
        let blocks: [Arrangement.Block] = [.init(id: 1, parts: parts(0, nil, nil), bars: 2), .init(id: 2, parts: parts(nil, nil, nil), bars: 1),
                                           .init(id: 3, parts: parts(0, 1, nil), bars: 3), .init(id: 4, parts: parts(nil, nil, 3), bars: 1)]
        do {
            let a = try ArrangementRender.audio(file: file, blocks: blocks, sampleRate: sr)
            let bar = Int(2 * sr)
            func rms(_ b: Int) -> Float { let x = a.left[(b * bar + 2400)..<((b + 1) * bar - 2400)]; return (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot() }
            let l = (0..<7).map(rms)
            check("arrange: the render has each block in its place", l[0] > 0.01 && l[1] > 0.01 && l[2] < 1e-3 && l[3] > 0.01 && l[5] > 0.01 && l[6] > 0.005, "\(l)")
            // The same clip, one bar later or two: identical, so it came in on the exact sample.
            let d = zip(a.left[0..<bar], a.left[(6 * bar)..<(7 * bar)]).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
            check("arrange: the render ends when the arrangement ends", a.frames == Int(15 * sr) && d > 0, "\(a.duration) s")
            let solo = try ArrangementRender.audio(file: file, blocks: [.init(id: 1, parts: parts(nil, nil, nil), bars: 1), blocks[0]], sampleRate: sr)
            // The second bar of the clip: at the first one, the master volume is still coming up.
            let shift = zip(a.left[bar..<(2 * bar)], solo.left[(2 * bar)..<(3 * bar)]).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
            check("arrange: a block that starts on bar 2 comes in on the exact sample", shift < 2e-3, "difference \(shift)")
        } catch { check("arrange: render", false, "\(error)") }
        ar.use(blocks)
        ar.play()
        SimilarTest.play(s, beats: 9)
        check("arrange: it follows the timeline", ar.playing && ar.playingBlock == 1, "block \(ar.playingBlock ?? -1)")
        SimilarTest.play(s, beats: 21)
        check("arrange: at the end it stops the clips and lets go", !ar.playing && s.playingSlot.allSatisfy { $0 == nil }, "\(s.playingSlot)")

        // The map.
        let feats = (one + two + far).compactMap { try? FeatureExtractor.extract(SampleSource(path: $0)) }
        let m = SongMap.build(feats)
        check("map: the three songs", m.songs.count == 3, "\(m.songs.map(\.name))")
        let uno = m.song(named: "Uno")
        check("map: the song alike comes first", uno?.near.first.map { m.songs[$0.song].name } == "dos", "\(uno?.near.map { "\(m.songs[$0.song].name) \($0.score)" } ?? [])")
        let bass = feats.first { $0.name.contains("Bajo 1") && $0.name.hasPrefix("uno") }!
        let near = m.nearest(to: bass)
        check("map: a clip's nearest is of its kind and from another song", near.first?.entry.role == .bajo && near.first?.song == "dos", "\(near.map { "\($0.song) \($0.score)" })")
        check("map: the open session is recognized by its name and by its clips", m.song(session: "uno (v3)", paths: [])?.name == "uno" && m.song(session: "x", paths: two)?.name == "dos")
        check("map: every song fits in the drawing", m.songs.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })

        let old = feats.filter { $0.name.hasPrefix("dos") }.map { f in var o = f; o.path = f.path.replacingOccurrences(of: "_v1/", with: "_v0/"); return o }
        check("map: only the last version of each song", !old.isEmpty && old.allSatisfy { $0.path.contains("_v0/") } && SongMap.build(feats + old).entries.count == m.entries.count, "\(old.count) old clips")
        var slow = bass, fast = bass
        slow.bpm = 112; fast.bpm = 77
        check("map: double time also says what is left to stretch", Similarity.reasons(slow, fast).contains { $0.hasPrefix("tempo at") && $0.contains("stretched") }, "\(Similarity.reasons(slow, fast))")

        // The combinations.
        let fa = m.clips(uno!), fb = m.clips(m.song(named: "dos")!), fc = m.clips(m.song(named: "tres")!)
        let good = Combos.find(fa, fb), bad = Combos.find(fa, fc)
        check("combine: always with clips from both songs", !good.isEmpty && good.allSatisfy { Set($0.pieces.map(\.song)).count == 2 }, "\(good.count)")
        check("combine: never two clips of the same column", good.allSatisfy { c in Set(c.pieces.map { Combos.column($0.clip.role) }).count == c.pieces.count })
        check("combine: same key and tempo score higher than far ones", (good.first?.score ?? 0) > (bad.first?.score ?? 0), "\(good.first?.score ?? -1) versus \(bad.first?.score ?? -1)")
        let target = Combos.target(fa)
        let grid = Combos.session(good, to: target)
        let g = SessionController(mixer: Mixer(sampleRate: sr), synchronous: true)
        g.restore(grid)
        let wantedCells = good.prefix(8).reduce(0) { $0 + $1.pieces.count }
        let allReady = grid.slots.allSatisfy { e in g.slot(SlotID(track: e.track, scene: e.scene)).status == .ready }
        check("combine: the grid opens with each combination in its scene", grid.slots.count == wantedCells && allReady, "\(grid.slots.count) cells at \(grid.bpm) \(grid.key)")

        // The sheet.
        let folder = URL(fileURLWithPath: one[0]).deletingLastPathComponent()
        let report = #"{"song":"Uno.mp3","label":"uno","version":"v1","motor":"sw","bpm":120,"key":"Am","made":"2026-12-29 10:30","origin":{"license":"CC BY 4.0","artist":null},"columns":[{"name":"Batería","source":"canción","loops":[{"file":"a.wav","beats":8,"t0":62.5,"made":"tal cual"}]}]}"#
        try? Data(report.utf8).write(to: folder.appendingPathComponent("informe.json"))
        let sheet = SongSheet.read(folder)
        let firstClip = sheet?.columns.first?.clips.first, span = firstClip.flatMap { c in sheet?.span(c) }
        check("sheet: date, engine and second of the original", sheet?.engine == "BS-RoFormer SW" && sheet?.columns.first?.name == "Drums" && span == 62.5...66.5 && sheet?.origin.count == 1,
              "\(sheet?.columns.first?.clips.first?.start ?? -1)")
        try? Data(#"{"song":"Mix","columns":["a:Batería"]}"#.utf8).write(to: folder.appendingPathComponent("informe.json"))
        check("sheet: an old report does not break it", SongSheet.read(folder)?.columns.isEmpty == true)

        out += mic(s, sr)
        #if os(macOS)
        out += open()
        #endif
        return out
    }

    #if os(macOS)
    /// The open music catalogs, with saved answers: nothing goes out to the network.
    private static func open() -> [CheckResult] {
        let l = { (s: String) in OpenMusic.License("http://creativecommons.org/" + s) }
        let read = l("licenses/by/3.0/") == .attribution && l("licenses/by-sa/4.0/") == .shareAlike && l("licenses/by-nc/3.0/") == .nonCommercial
            && l("licenses/by-nd/3.0/") == .unusable && l("licenses/by-nc-nd/4.0/") == .unusable && l("publicdomain/zero/1.0/") == .publicDomain && OpenMusic.License("") == .unusable
        let cc = try? OpenMusic.ccMixter(Data(#"[{"upload_id":1,"upload_name":"A","user_name":"b","license_url":"http://creativecommons.org/licenses/by/3.0/","file_page_url":"https://x/1","upload_extra":{"bpm":90},"files":[{"download_url":"https://x/a.zip"},{"download_url":"https://x/a.mp3"}]},{"upload_name":"no file"}]"#.utf8))
        let ia = try? OpenMusic.archive(Data(#"{"response":{"docs":[{"identifier":"z","title":["T","U"],"creator":"c","licenseurl":"http://creativecommons.org/licenses/by-nd/3.0/"}]}}"#.utf8))
        let f = try? OpenMusic.archiveFile(Data(#"{"files":[{"name":"01 b.mp3"},{"name":"01 b.flac"},{"name":"02.flac"},{"name":"01 b_64kb.mp3"},{"name":"z.png"}]}"#.utf8), id: "z")
        return [CheckResult("open music: each license says what may be done", pass: read, ""),
                CheckResult("open music: the catalogs are read, with author and license", pass: cc?.count == 1 && cc?.first?.bpm == 90 && cc?.first?.file?.pathExtension == "mp3" && cc?.first?.origin["artist"] == "b" && ia?.first?.license == .unusable, "\(cc?.count ?? -1) \(ia?.count ?? -1)"),
                CheckResult("open music: the first song, in the best format", pass: f?.lastPathComponent == "01 b.flac", f?.absoluteString ?? "none")]
    }
    #endif

    /// The microphone, simulated: a click on each beat of what is playing, delayed as in the air.
    private static func mic(_ s: SessionController, _ sr: Double) -> [CheckResult] {
        var out: [CheckResult] = []
        s.stopAll()
        SimilarTest.play(s, beats: 0.1)
        s.launch(SlotID(track: 0, scene: 0))
        SimilarTest.play(s, beats: 1)
        let mic = s.mic, rate = 44100.0, delay = 0.031, ring = SampleRing(seconds: 60, sampleRate: rate)
        ring.isEnabled = true
        mic.bars = 1
        mic.launches = false
        mic.track = 5
        // The transport's clock says at what time each beat goes out; the microphone hears it `delay` later.
        let c0 = s.mixer.clock.snapshot()
        mic.begin(ring: ring, latency: delay)
        let seconds = 6.0, from = c0.host - 0.2
        var x = [Float](repeating: 0, count: Int(seconds * rate))
        for b in 0..<40 {
            let t = c0.host + (Double(b) - c0.beat) * 60 / c0.bpm + delay, i = Int(((t - from) * rate).rounded())
            // The first beat of the bar, louder.
            for k in 0..<200 where i + k >= 0 && i + k < x.count { x[i + k] = (b % 4 == 0 ? 0.5 : 0.2) * exp(-Float(k) / 40) }
        }
        x.withUnsafeBufferPointer { p in for i in stride(from: 0, to: x.count - 512, by: 512) { ring.write(p.baseAddress! + i, 512, host: from + Double(i) / rate) } }
        mic.poll()
        let cell = s.slot(SlotID(track: 5, scene: 0))
        let b = mic.last.flatMap { try? AudioIO.load(url: $0, targetRate: rate) }
        let peak = b.map { b in b.left.indices.max { abs(b.left[$0]) < abs(b.left[$1]) } ?? -1 } ?? -1
        out.append(CheckResult("sample: exactly one bar, with the beat at the start", pass: b.map { abs($0.frames - Int(2 * rate)) <= 1 } == true && peak >= 0 && peak < 45, value: Double(peak), limit: "< 45 samples (1 ms)", mic.message))
        out.append(CheckResult("sample: the recording is in its cell, as a loop", pass: cell.status == .ready && cell.plan?.kind == .loop && cell.plan?.beats == 4, "\(cell.name)"))
        out.append(CheckResult("sample: silence is not saved", pass: MicSampler.cut([Float](repeating: 0, count: 50000), rate: rate, at: 100, frames: 40000) == nil, ""))
        s.stopAll()
        return out
    }
}
