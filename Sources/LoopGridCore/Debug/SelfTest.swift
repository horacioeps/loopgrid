import Foundation
import LoopGridRemote

/// Tests with a known answer. `LoopGrid selftest` exits with code 1 if any fails.
public enum SelfTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) throws -> [CheckResult] {
        var out: [CheckResult] = []
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // 1. Tempo of synthetic loops.
        for (bpm, bars) in [(97.0, 2), (128.0, 1), (85.0, 4), (174.0, 2), (120.0, 4), (140.0, 2)] {
            let b = Synth.drums(bpm: bpm, bars: bars, sampleRate: sr)
            let t = TempoDetector.detect(b.mono, sampleRate: sr, isLoop: true)
            out.append(CheckResult("tempo drums \(Int(bpm)) bpm \(bars) bars",
                                   pass: abs(t.bpm - bpm) < 0.05 && t.beats == bars * 4, value: t.bpm,
                                   limit: "±0.05 and \(bars * 4) beats",
                                   "\(t.method), free \(String(format: "%.2f", t.freeBpm)), \(t.beats ?? -1) beats"))
        }

        // 2. Key of synthetic progressions.
        for (keyName, bpm) in [("E", 110.0), ("F#m", 92.0), ("Bb", 124.0), ("Cm", 100.0), ("A", 128.0), ("Gm", 90.0)] {
            let k = MusicalKey.parse(keyName)!
            let b = Synth.chords(key: k, bpm: bpm, bars: 4, sampleRate: sr)
            let est = KeyDetector.detect(b.mono, sampleRate: sr)
            let shift = KeyDetector.bestShift(chroma: est.chroma, target: k).best
            out.append(CheckResult("key of chords \(keyName)", pass: est.key == k, value: est.score,
                                   limit: "= \(keyName)",
                                   "detected \(est.key.short) (\(est.confidence)), top \(est.top.map { "\($0.key) \($0.score)" }), "
                                       + "shift to its own key \(shift.semitones)"))
        }

        // 3. Pitch of single notes.
        for midi in [45.17, 40.0 - 0.3, 72.0, 57.0 + 0.08, 33.0, 84.4] {
            let b = Synth.tone(midi: midi, seconds: 1.2, sampleRate: sr)
            if let p = PitchDetector.detect(b.mono, sampleRate: sr) {
                let err = (p.midi - midi) * 100
                out.append(CheckResult("pitch MIDI \(midi)", pass: abs(err) < 5 && p.confidence > 0.5, value: err,
                                       limit: "±5 cents, confidence > 0.5",
                                       "\(p.note) \(p.cents)c, \(String(format: "%.1f", p.hz)) Hz, confidence \(String(format: "%.2f", p.confidence))"))
            } else {
                out.append(CheckResult("pitch MIDI \(midi)", pass: false, "not detected"))
            }
        }

        // 4. Warp: tempo, key and tuning after the render.
        func warpCase(_ label: String, _ source: StereoBuffer, kind: SampleKind, bpm: Double, key: String) throws {
            let analysis = Analyzer.analyze(source, name: label, forcedKind: kind)
            let plan = WarpPlanner.plan(analysis: analysis, sourceFrames: source.frames, sampleRate: sr,
                                        targetBpm: bpm, targetKey: MusicalKey.parse(key)!, autoPitch: true)
            let warped = try Warper.render(source: source, plan: plan)
            try AudioIO.writeWAV(warped, to: outDir.appendingPathComponent("warp-\(label).wav"))
            out.append(CheckResult("warp \(label): plan", pass: true, "\(plan.pitchReason); rate \(String(format: "%.4f", plan.rate))"))
            out += Checks.warpedClip(source: source, warped: warped, plan: plan, sourceAnalysis: analysis, label: "warp \(label)")
        }
        try warpCase("drums97→120", Synth.drums(bpm: 97, bars: 2, sampleRate: sr), kind: .loop, bpm: 120, key: "Am")
        try warpCase("drums128→100", Synth.drums(bpm: 128, bars: 2, sampleRate: sr), kind: .loop, bpm: 100, key: "Am")
        try warpCase("E110→G124", Synth.chords(key: MusicalKey.parse("E")!, bpm: 110, bars: 4, sampleRate: sr),
                     kind: .loop, bpm: 124, key: "G")
        try warpCase("F#m92→Dm92", Synth.chords(key: MusicalKey.parse("F#m")!, bpm: 92, bars: 4, sampleRate: sr),
                     kind: .loop, bpm: 92, key: "Dm")
        try warpCase("A3+17c→C", Synth.tone(midi: 57.17, seconds: 1.2, sampleRate: sr), kind: .oneShot, bpm: 120, key: "C")
        try warpCase("E2-30c→Am", Synth.tone(midi: 39.7, seconds: 1.2, sampleRate: sr), kind: .oneShot, bpm: 120, key: "Am")

        // 5. Negative controls: the checks have to catch a broken clip.
        let good = Synth.chords(key: MusicalKey.parse("C")!, bpm: 120, bars: 2, sampleRate: sr)
        let cut = good.slice(0..<(good.frames - Int(0.0123 * sr)))
        let seamCut = Checks.seamJump(cut).ratio
        out.append(CheckResult("control: a broken splice is detected", pass: seamCut >= 1.5, value: seamCut, limit: "≥ 1.5",
                               "loop trimmed by 12.3 ms mid-cycle"))
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        var late = StereoBuffer(frames: drums.frames, sampleRate: sr)
        let shift = Int(0.012 * sr)
        for i in 0..<drums.frames {
            late.left[(i + shift) % drums.frames] = drums.left[i]
            late.right[(i + shift) % drums.frames] = drums.right[i]
        }
        let d = Checks.onsetAlignmentMs(source: drums, warped: late, sourceBpm: 120, targetBpm: 120).ms
        out.append(CheckResult("control: a 12 ms delay is measured", pass: abs(d - 12) < 2, value: d, limit: "12 ± 2 ms",
                               "loop shifted 12 ms on purpose"))
        var clicky = good
        clicky.left[good.frames / 2] += 0.6
        let nClicks = Checks.clicks(clicky).count
        out.append(CheckResult("control: a click is detected", pass: nClicks >= 1, value: Double(nClicks), limit: "≥ 1",
                               "impulse of 0.6 in the middle of the clip"))

        do {
            // A clip "transposed +3" that in fact hasn't moved has to fail.
            let src = Synth.chords(key: MusicalKey.parse("E")!, bpm: 120, bars: 2, sampleRate: sr)
            let analysis = Analyzer.analyze(src, name: "control", forcedKind: .loop, useNameHints: false)
            var plan = WarpPlanner.plan(analysis: analysis, sourceFrames: src.frames, sampleRate: sr, targetBpm: 120,
                                        targetKey: MusicalKey.parse("E")!, autoPitch: false)
            plan.semitones = 3
            plan.cents = 300
            let caught = Checks.warpedClip(source: src, warped: src, plan: plan, sourceAnalysis: analysis, label: "control")
                .first { $0.name.hasSuffix("transposition") }
            out.append(CheckResult("control: a transposition that wasn't applied is detected", pass: caught?.pass == false,
                                   value: caught?.value, limit: "the check fails", caught?.detail ?? "no check"))
        }

        // Save and open: a restored session has to save the same way again.
        do {
            let dir = outDir.appendingPathComponent("sesion-guardada")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let a = dir.appendingPathComponent("a.wav"), b = dir.appendingPathComponent("b.wav")
            try AudioIO.writeWAV(Synth.drums(bpm: 100, bars: 2, sampleRate: sr), to: a)
            try AudioIO.writeWAV(Synth.chords(key: MusicalKey.parse("G")!, bpm: 100, bars: 2, sampleRate: sr), to: b)
            var tracks = (0..<8).map { TrackMix(name: "\($0 + 1)") }
            tracks[2] = TrackMix(name: "Bajo raro", volumeDb: -7.5, mute: true, solo: false)
            tracks[5].solo = true
            let file = SessionController.File(
                bpm: 97.5, key: "F#m", quantum: 2, masterDb: -1.5, tracks: tracks,
                slots: [.init(track: 4, scene: 6, path: b.path, kind: .loop, autoPitch: false),
                        .init(track: 0, scene: 0, path: a.path, kind: nil, autoPitch: true)])
            var withFx = file
            var fx = Array(repeating: EffectSetting.defaults, count: 8)
            fx[3][0] = EffectSetting(kind: .distortion, amount: 0.35)
            fx[6][2] = EffectSetting(kind: .none, amount: 0)
            fx[1][1] = EffectSetting(kind: .phaser, amount: 0.6, on: false)
            withFx.effects = fx
            let backFx = SessionController.roundTrip(withFx, sampleRate: sr)
            out.append(CheckResult("session: effects saved", pass: backFx.normalized().effects == fx,
                                   "distortion at 35% on track 4, an empty slot on 7 and a phaser turned off on 2"))
            var withPads = file
            var pads = [FXPad?](repeating: nil, count: 8)
            pads[2] = FXPad(x: .init(track: 2, slot: 2), y: .init(track: 2, slot: 0))
            pads[5] = FXPad(x: .init(track: 5, slot: 1), y: .init(track: 7, slot: 2))
            withPads.fxPads = pads
            let json = try JSONDecoder().decode(SessionController.File.self, from: JSONEncoder().encode(withPads))
            let backPads = SessionController.roundTrip(json, sampleRate: sr)
            out.append(CheckResult("session: 2D surface pairs saved", pass: backPads.fxPads == pads && json.fxPads == pads,
                                   "own pair on track 3, one across tracks on 6, none on the rest"))
            let kinds = [[1, 0, 3], [0, 2, 0]] + Array(repeating: [1, 2, 3], count: 6)
            let coded = pads.compactMap { $0 }.allSatisfy { FXPad(code: $0.code) == $0 }
            let first = FXPad.resolve(track: 0, chosen: nil, kinds: kinds) == FXPad(x: .init(track: 0, slot: 0), y: .init(track: 0, slot: 2))
            let empty = FXPad.resolve(track: 1, chosen: nil, kinds: kinds) == nil
                && FXPad.resolve(track: 0, chosen: FXPad(x: .init(track: 0, slot: 0), y: .init(track: 0, slot: 1)), kinds: kinds) == nil
            let swapped = pads[2]!.setting(pads[2]!.y, onX: true) == FXPad(x: pads[2]!.y, y: pads[2]!.x)
            out.append(CheckResult("2D surface: default pair, empty slots and swap", pass: coded && first && empty && swapped && FXPad(code: 0) == nil,
                                   "code \(coded), first two \(first), panel if there are not two \(empty), swap \(swapped)"))
            let back = SessionController.roundTrip(file, sampleRate: sr)
            out.append(CheckResult("session: save and open", pass: back.normalized() == file.normalized(),
                                   back.normalized() == file.normalized() ? "same tempo, key, mix and cells"
                                       : "different: \(back) vs. \(file)"))
        }

        // Sort by intensity: chords, with one attack per bar and softer, on top; drums below; empties last.
        do {
            let dir = outDir.appendingPathComponent("densidad")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let drums = dir.appendingPathComponent("drums.wav"), chords = dir.appendingPathComponent("chords.wav")
            try AudioIO.writeWAV(Synth.drums(bpm: 100, bars: 2, sampleRate: sr), to: drums)
            var soft = Synth.chords(key: MusicalKey.parse("G")!, bpm: 100, bars: 2, sampleRate: sr)
            soft.left = soft.left.map { $0 * 0.25 }
            soft.right = soft.right.map { $0 * 0.25 }
            try AudioIO.writeWAV(soft, to: chords)
            // BS.1770: a 997 Hz sine at 0 dBFS on one channel gives −3.01 LUFS.
            var tone = StereoBuffer(frames: Int(4 * sr), sampleRate: sr)
            for i in 0..<tone.frames { tone.left[i] = Float(sin(2 * .pi * 997 * Double(i) / sr)) }
            let lufs = Loudness.lufs(tone) ?? 0
            out.append(CheckResult("level in LUFS: 997 Hz sine", pass: abs(lufs + 3.01) < 0.05, value: lufs, limit: "−3.01 ± 0.05", "BS.1770"))
            // Counted hits: one, two and four per beat, weak ones behind a very strong one.
            var seen: [Int] = []
            for per in [1, 2, 4] {
                var x = [Float](repeating: 0, count: Int(4 * sr / 2))
                var rng = SystemRandomNumberGenerator()
                for i in 0..<(4 * per) {
                    let at = Int(Double(i) * sr / 2 / Double(per)), g: Float = i == 0 ? 0.8 : 0.08
                    for k in 0..<min(4000, x.count - at) { x[at + k] += g * Float.random(in: -1...1, using: &rng) * Float(exp(-Double(k) / 800)) }
                }
                seen.append(Loudness.notes(x, sampleRate: sr))
            }
            out.append(CheckResult("hits per beat: 1, 2 and 4", pass: seen == [4, 8, 16], "\(seen) in 4 beats"))
            // The progress bar: beat, what is left and lap, at the edges and midway.
            let c0 = ClipClock(now: 8, start: 8, length: 16, loops: true), c1 = ClipClock(now: 20.5, start: 8, length: 16, loops: true)
            let c2 = ClipClock(now: 24 - 1e-9, start: 8, length: 16, loops: true), shot = ClipClock(now: 30, start: 8, length: 0.4, loops: false)
            let w = ClipClock.wait(now: 5, from: 4, at: 8)
            let seenClock = [c0, c1, c2, shot].map { [$0.beat, $0.left, $0.lap] }
            let wantClock = [[1, 16, 1], [13, 4, 1], [1, 16, 2], [1, 1, 1]]
            let parts = abs(c1.fraction - 0.78125) < 1e-5 && shot.fraction == 1 && w.left == 3 && abs(w.fraction - 0.25) < 1e-9
            out.append(CheckResult("clip progress: beat, what is left and pass", pass: seenClock == wantClock && parts, "\(seenClock) · wait \(w)"))
            let s = SessionController(mixer: Mixer(sampleRate: sr), synchronous: true)
            s.load(drums, into: SlotID(track: 2, scene: 0))
            s.load(chords, into: SlotID(track: 2, scene: 3))
            let dDrums = s.slot(SlotID(track: 2, scene: 0)).analysis?.intensity ?? 0
            let dChords = s.slot(SlotID(track: 2, scene: 3)).analysis?.intensity ?? 0
            // With the drums playing: they must keep playing, now in their new cell.
            func play(_ seconds: Double) {
                var l = [Float](repeating: 0, count: 512), r = l
                for _ in 0..<Int(seconds * sr / 512) {
                    l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                        s.mixer.render(frames: 512, left: lp.baseAddress!, right: rp.baseAddress!)
                    } }
                    s.pump()
                }
            }
            s.launch(SlotID(track: 2, scene: 0))
            play(3)
            let before = s.playingSlot[2]
            let moved = s.sortByDensity(tracks: [2])
            let rightAway = s.playingSlot[2]
            play(1)
            out.append(CheckResult("sort while the track plays", pass: before == 0 && rightAway == 1 && s.playingSlot[2] == 1,
                                   "it was playing in \(before ?? -1), after sorting \(rightAway ?? -1) and then \(s.playingSlot[2] ?? -1)"))
            let names = (0..<3).map { s.slot(SlotID(track: 2, scene: $0)).name }
            let clipsFollow = s.clipBuffer(SlotID(track: 2, scene: 0)) != nil && s.clipBuffer(SlotID(track: 2, scene: 1)) != nil
                && s.clipBuffer(SlotID(track: 2, scene: 3)) == nil
            out.append(CheckResult("sort by intensity", pass: names == ["chords", "drums", ""] && moved == 2 && clipsFollow,
                                   "intensity chords \(String(format: "%.2f", dChords)), drums \(String(format: "%.2f", dDrums)) "
                                       + "; order \(names), moved \(moved ?? -1)"))
            let again = s.sortByDensity()
            out.append(CheckResult("sorting twice moves nothing", pass: again == 0, "moved \(again ?? -1)"))
        }

        // Auto impro: same seed, same impro; changes on the bar, sounds and doesn't saturate.
        do {
            let dir = outDir.appendingPathComponent("impro")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let d = dir.appendingPathComponent("drums 100 bpm.wav"), c = dir.appendingPathComponent("chords 100 bpm G.wav")
            try AudioIO.writeWAV(Synth.drums(bpm: 100, bars: 2, sampleRate: sr), to: d)
            try AudioIO.writeWAV(Synth.chords(key: MusicalKey.parse("G")!, bpm: 100, bars: 2, sampleRate: sr), to: c)
            var tracks = (0..<8).map { TrackMix(name: "\($0 + 1)") }
            tracks[0].name = "Batería"
            tracks[2].name = "Teclas"
            let file = SessionController.File(bpm: 100, key: "G", quantum: 4, masterDb: -3, tracks: tracks,
                                              slots: [.init(track: 0, scene: 0, path: d.path, kind: .loop, autoPitch: true),
                                                      .init(track: 2, scene: 0, path: c.path, kind: .loop, autoPitch: true)])
            let a = try ImproRender.run(file: file, name: "prueba", minutes: 0.6, seed: 7, out: dir.appendingPathComponent("a.m4a"), sampleRate: sr)
            let b = try ImproRender.run(file: file, name: "prueba", minutes: 0.6, seed: 7, out: dir.appendingPathComponent("b.m4a"), sampleRate: sr)
            let same = a.events.map(\.detail) == b.events.map(\.detail)
            let launches = a.events.filter { $0.kind == "phrase" || $0.kind == "variation" }
            out.append(CheckResult("impro: same seed, same impro", pass: same && !launches.isEmpty,
                                   "\(a.events.count) decisions; first: \(launches.first?.detail ?? "none")"))
            // "Saturating" = samples in the soft limiter's knee (> -2 dBFS); a few are normal.
            let clipped = a.phrases.map(\.clipped).reduce(0, +)
            let loud = a.phrases.allSatisfy { $0.rmsDb > -40 } && Double(clipped) < 0.001 * 0.6 * 60 * sr
            out.append(CheckResult("impro: plays and doesn't clip", pass: loud, value: a.phrases.map(\.rmsDb).min(),
                                   limit: "> -40 dB and < 0.1% in the limiter",
                                   "\(a.phrases.count) phrases, score \(a.score)/100, \(clipped) samples in the limiter"))
        }

        // Live AUTO, stars and low end.
        out += try ImproTest.run(outDir: outDir, sampleRate: sr)

        // 6. Full session offline.
        let sc = Scenario(
            name: "selftest-sesion", sampleRate: sr, bpm: 120, key: "G", quantum: 4, seconds: 20,
            slots: [
                .init(track: 0, scene: 0, synth: .init(type: "drums", bpm: 97, bars: 2)),
                .init(track: 1, scene: 0, synth: .init(type: "chords", bpm: 110, bars: 4, key: "E")),
                .init(track: 1, scene: 1, synth: .init(type: "chords", bpm: 130, bars: 2, key: "Dm")),
                .init(track: 2, scene: 0, synth: .init(type: "tone", midi: 57.17, seconds: 1.2)),
                .init(track: 3, scene: 1, synth: .init(type: "drums", bpm: 140, bars: 1)),
            ],
            actions: [
                .init(t: 0, do: "launchScene", scene: 0),
                .init(t: 3.1, do: "launch", track: 1, scene: 1),
                .init(t: 5.0, do: "launch", track: 3, scene: 1),
                .init(t: 6.0, do: "tempo", bpm: 126),
                .init(t: 9.0, do: "key", key: "C"),
                .init(t: 10.5, do: "mute", track: 0, on: true),
                .init(t: 12.0, do: "mute", track: 0, on: false),
                .init(t: 13.0, do: "launch", track: 2, scene: 0),
                .init(t: 15.0, do: "stop", track: 1),
                .init(t: 18.0, do: "stopAll"),
            ]
        )
        let report = try ScenarioRunner.runOffline(sc, outDir: outDir.appendingPathComponent("sesion"), dumpClips: true)
        out += report.checks.map { var c = $0; c.name = "session: " + c.name; return c }
        let swaps = report.events.filter { $0.kind == "clipSwapped" }.count
        out.append(CheckResult("session: hot re-warp", pass: swaps >= 2, value: Double(swaps), limit: "≥ 2",
                               "clips swapped while playing after tempo and key"))

        // PADS page: hits, pattern, quantization, swing, choke, REPEAT, slices and lessons.
        out += DrumsTest.run()
        // Similar and suggestions (“What next?”), with synthetic samples in the output folder.
        out += SimilarTest.quick(outDir: outDir)
        // LANDSCAPES: save, no duplicates, launch, the score, the splice, the disk and the protocol.
        out += LandscapeTest.run(outDir: outDir)
        // Arrangement, song map, combinations, song sheet, microphone and open music.
        out += CreateTest.run(outDir: outDir.appendingPathComponent("create"))
        // Search with normal phrases: the interpreter alone (no index; the rest in `search-test`).
        out += SearchTest.parserChecks()
        return out
    }
}
