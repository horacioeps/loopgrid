import Foundation

/// `decks-test`: two decks through the real engine, offline and measured. Two tracks at different
/// tempos; B follows A, what is launched on B lands on A's bar, the crossfader gives −3 dB at
/// the center, loading B with A playing makes no clicks and, without B, output is as before.
public enum DecksTest {
    static let sr = 48000.0
    static let block = 512

    /// A two-deck engine in virtual time: blocks of 512 like a sound card.
    final class Rig {
        let mixerA = Mixer(sampleRate: DecksTest.sr, bpm: 100)
        let bus: DeckBus
        let a: SessionController
        let pair: DeckPair
        var out: [Float] = []
        var outR: [Float] = []
        var frames = 0
        /// Bus frame at which deck B made its first block.
        var bStart: Int?
        var eventsA: [MixerEvent] = []
        var eventsB: [MixerEvent] = []
        /// Largest difference between A's musical time and B's after a block (in beats).
        var maxBeatDiff = 0.0

        init() {
            bus = DeckBus(a: mixerA)
            a = SessionController(mixer: mixerA, synchronous: true)
            pair = DeckPair(bus: bus, a: a)
            a.onEvent = { [unowned self] e in eventsA.append(e) }
        }

        func makeB() -> SessionController {
            let b = pair.makeB(synchronous: true)
            bStart = frames
            b.onEvent = { [unowned self] e in eventsB.append(e) }
            return b
        }

        func render(seconds: Double) {
            let n = Int(seconds * DecksTest.sr)
            var l = [Float](repeating: 0, count: block), r = l
            var done = 0
            while done < n {
                let c = min(block, n - done)
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    bus.render(frames: c, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out.append(contentsOf: l[0..<c])
                outR.append(contentsOf: r[0..<c])
                frames += c
                done += c
                pair.pump()
                if let b = pair.b, b.transportPlaying, a.transportPlaying {
                    let ca = mixerA.clock.snapshot(), cb = b.mixer.clock.snapshot()
                    maxBeatDiff = max(maxBeatDiff, abs(ca.beat - cb.beat))
                }
            }
        }
    }

    static func rms(_ x: [Float], _ r: Range<Int>) -> Double {
        let s = x[r.clamped(to: 0..<x.count)]
        guard !s.isEmpty else { return 0 }
        return (s.reduce(0) { $0 + Double($1 * $1) } / Double(s.count)).squareRoot()
    }

    static func db(_ v: Double) -> Double { 20 * log10(max(v, 1e-12)) }

    /// Largest second-difference jump (what sounds like a click) in the segment.
    static func maxCurvature(_ x: [Float], _ r: Range<Int>) -> Double {
        var m = 0.0
        for i in max(2, r.lowerBound)..<min(x.count, r.upperBound) {
            m = max(m, Double(abs(x[i] - 2 * x[i - 1] + x[i - 2])))
        }
        return m
    }

    static func file(bpm: Double, key: String, path: URL) -> SessionController.File {
        SessionController.File(bpm: bpm, key: key, quantum: 4, masterDb: -3,
                               tracks: (0..<SessionController.tracks).map { TrackMix(name: "\($0 + 1)") },
                               slots: [.init(track: 0, scene: 0, path: path.path, kind: nil, autoPitch: true),
                                       .init(track: 1, scene: 0, path: path.path, kind: nil, autoPitch: true)])
    }

    public static func run(outDir: URL? = nil) -> [CheckResult] {
        var checks: [CheckResult] = []
        let dir = outDir ?? FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-decks-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let urlA = dir.appendingPathComponent("tema-a-drums-100bpm.wav")
        let urlB = dir.appendingPathComponent("tema-b-chords-C#m-128bpm.wav")
        do {
            try AudioIO.writeWAV(Synth.drums(bpm: 100, bars: 2, sampleRate: sr), to: urlA)
            try AudioIO.writeWAV(Synth.chords(key: MusicalKey(tonic: 1, mode: .minor), bpm: 128, bars: 2, sampleRate: sr), to: urlB)
        } catch {
            return [CheckResult("decks: write the test songs", pass: false, "\(error)")]
        }

        // 1. Without deck B, the bus gives the same as the mixer alone (not one sample different).
        do {
            let solo = Mixer(sampleRate: sr, bpm: 100)
            let s1 = SessionController(mixer: solo, synchronous: true)
            let rig = Rig()
            for s in [s1, rig.a] {
                s.restore(file(bpm: 100, key: "Am", path: urlA))
                s.launchScene(0)
            }
            var x = [Float](repeating: 0, count: block), y = x
            var outSolo: [Float] = []
            for _ in 0..<Int(2 * sr) / block {
                x.withUnsafeMutableBufferPointer { l in y.withUnsafeMutableBufferPointer { r in
                    solo.render(frames: block, left: l.baseAddress!, right: r.baseAddress!)
                } }
                outSolo += x
                s1.pump()
            }
            rig.render(seconds: Double(outSolo.count) / sr)
            let same = outSolo == rig.out
            checks.append(CheckResult("decks: without B it sounds exactly as before", pass: same && rms(outSolo, 0..<outSolo.count) > 0.01,
                                      same ? "\(outSolo.count) identical samples" : "different"))
        }

        // 2. A plays at 100; a track at 128 is loaded on B with A playing.
        let rig = Rig()
        rig.a.restore(file(bpm: 100, key: "Am", path: urlA))
        rig.pair.setHomeKeyA(rig.a.key)
        rig.a.launchScene(0)
        rig.render(seconds: 2.0)
        let loadAt = rig.frames
        let b = rig.makeB()
        let fileB = file(bpm: 128, key: "C#m", path: urlB)
        rig.pair.loadB(fileB, synchronous: true)
        rig.render(seconds: 1.0)

        // Reference: A alone with the same commands, to see what changed on loading B.
        let ref = Rig()
        ref.a.restore(file(bpm: 100, key: "Am", path: urlA))
        ref.a.launchScene(0)
        ref.render(seconds: 3.0)

        let planB = b.slot(SlotID(track: 0, scene: 0)).plan
        checks.append(CheckResult("decks: B follows A's tempo (re-warp, without changing the pitch)",
                                  pass: b.bpm == 100 && planB?.targetBpm == 100 && abs((planB?.sourceBpm ?? 0) - 128) < 1,
                                  value: b.bpm, "B: \(fmt(planB?.sourceBpm ?? 0)) → \(fmt(planB?.targetBpm ?? 0)) BPM; A \(fmt(rig.a.bpm))"))
        let keyB = b.key
        checks.append(CheckResult("decks: “A's key”: B is transposed to A's key",
                                  pass: DeckPair.majorPc(keyB) == DeckPair.majorPc(rig.a.key) && planB?.targetKey == keyB,
                                  "A \(rig.a.key.short), B \(fileB.key) → \(keyB.short) (\(planB.map { "\($0.semitones) st" } ?? "-"))"))

        // No clicks: what comes out is the reference A times the crossfader gain, which
        // drops smoothly to −3 dB; no new jump at the moment of loading.
        let win = (loadAt - 480)..<(loadAt + Int(0.05 * sr))
        let curvT = maxCurvature(rig.out, win), curvR = maxCurvature(ref.out, win)
        let settle = (loadAt + Int(0.1 * sr))..<(loadAt + Int(0.9 * sr))
        var resid = 0.0
        for i in settle { resid = max(resid, Double(abs(rig.out[i] - ref.out[i] * Float(0.5.squareRoot())))) }
        checks.append(CheckResult("decks: loading B while A plays makes no clicks", pass: curvT <= curvR * 1.02 + 1e-4 && resid < 1e-3,
                                  value: curvT, limit: "≤ \(String(format: "%.4f", curvR * 1.02 + 1e-4))",
                                  "largest jump \(String(format: "%.4f", curvT)) (A alone: \(String(format: "%.4f", curvR))); then A×0.707 with error \(String(format: "%.1e", resid))"))

        // 3. Crossfader in the center: −3 dB each.
        let g = DeckPair.gains(0.5, curve: .power)
        let measA = db(rms(rig.out, settle) / max(rms(ref.out, settle), 1e-12))
        checks.append(CheckResult("decks: crossfader at 0.5 → −3 dB each",
                                  pass: abs(db(Double(g.a)) + 3.01) < 0.02 && abs(db(Double(g.b)) + 3.01) < 0.02 && abs(measA + 3.01) < 0.05,
                                  value: measA, limit: "−3.01 ± 0.05 dB",
                                  "A \(String(format: "%.2f", db(Double(g.a)))) dB, B \(String(format: "%.2f", db(Double(g.b)))) dB; measured on A: \(String(format: "%.2f", measA)) dB"))
        let ends = DeckPair.gains(0, curve: .power), ends1 = DeckPair.gains(1, curve: .power), cut = DeckPair.gains(0.5, curve: .cut)
        checks.append(CheckResult("decks: crossfader at both ends and cut curve",
                                  pass: ends.a == 1 && ends.b < 1e-6 && ends1.a < 1e-6 && ends1.b == 1 && cut.a == 1 && cut.b == 1,
                                  "0 → (\(ends.a), \(ends.b)); 1 → (\(ends1.a), \(ends1.b)); cut at 0.5 → (\(cut.a), \(cut.b))"))

        // 4. Launch on B with A playing: comes in on A's next bar.
        rig.render(seconds: 0.37)
        rig.eventsB.removeAll()
        b.launch(SlotID(track: 0, scene: 0))
        rig.render(seconds: 3.0)
        var startedA: (frame: Int64, beat: Double)?
        for e in rig.eventsA { if case .transportStarted(let f) = e, startedA == nil { startedA = (f, 0) } }
        var startB: (beat: Double, frame: Int64)?
        for e in rig.eventsB { if case .clipStarted(0, 0, let beat, let f) = e, startB == nil { startB = (beat, f) } }
        if let sa = startedA, let sb = startB, let b0 = rig.bStart {
            // Time (in bus samples) of A's bar where it should have landed, and the real one.
            let bar = (sb.beat / 4).rounded() * 4
            let expected = Double(sa.frame) + bar * 60 / rig.a.bpm * sr
            let actual = Double(b0) + Double(sb.frame)
            let errMs = abs(actual - expected) / sr * 1000
            let onBar = abs(sb.beat - bar) < 1e-9 && sb.beat > Double(loadAt) / sr * rig.a.bpm / 60
            checks.append(CheckResult("decks: launching on B lands on A's bar", pass: onBar && errMs < 1, value: errMs, limit: "< 1 ms",
                                      "beat \(fmt(sb.beat)) (bar \(Int(bar / 4) + 1)); error \(String(format: "%.4f", errMs)) ms"))
        } else {
            checks.append(CheckResult("decks: launching on B lands on A's bar", pass: false, "no events (A \(startedA != nil), B \(startB != nil))"))
        }
        let diffMs = rig.maxBeatDiff * 60 / rig.a.bpm * 1000
        checks.append(CheckResult("decks: a single clock (A's and B's beats match in every block)", pass: diffMs < 0.01,
                                  value: diffMs, limit: "< 0.01 ms", "largest difference \(String(format: "%.6f", diffMs)) ms"))

        // B plays: with the crossfader fully at B only B comes out; in the center (and A muted),
        // B at −3 dB. A full loop pass is measured (8 beats at 100 = 4.8 s) so that
        // where it is doesn't matter.
        let loopS = 8 * 60 / rig.a.bpm
        rig.pair.setCrossfader(1)
        rig.render(seconds: 0.1)
        let s0 = rig.out.count
        rig.render(seconds: loopS)
        let bOnly = rms(rig.out, s0..<rig.out.count)
        rig.a.setMaster(db: -60)
        rig.pair.setCrossfader(0.5)
        rig.render(seconds: 0.1)
        let s1 = rig.out.count
        rig.render(seconds: loopS)
        let bHalf = rms(rig.out, s1..<rig.out.count)
        let dbB = db(bHalf / max(bOnly, 1e-12))
        checks.append(CheckResult("decks: B plays, and at 0.5 it drops −3 dB", pass: bOnly > 0.01 && abs(dbB + 3.01) < 0.05,
                                  value: dbB, limit: "−3.01 ± 0.05 dB", "B alone \(String(format: "%.3f", bOnly)) RMS; at 0.5: \(String(format: "%.2f", dbB)) dB"))
        rig.a.setMaster(db: -3)

        // 5. Change A's tempo: B is re-warped to that tempo.
        rig.a.setBpm(110)
        rig.render(seconds: 0.5)
        let planB2 = b.slot(SlotID(track: 0, scene: 0)).plan
        checks.append(CheckResult("decks: A changes tempo and B follows it", pass: b.bpm == 110 && planB2?.targetBpm == 110
                                  && b.mixer.clock.snapshot().bpm == rig.mixerA.clock.snapshot().bpm,
                                  "A 110 → B \(fmt(b.bpm)), clip at \(fmt(planB2?.targetBpm ?? 0))"))

        // 6. Intermediate key: both move toward each other.
        rig.pair.setKeyChoice(.middle)
        rig.render(seconds: 0.2)
        let mid = rig.pair.keys(choice: .middle, homeA: MusicalKey(tonic: 9, mode: .minor), homeB: MusicalKey(tonic: 1, mode: .minor))
        checks.append(CheckResult("decks: key in between (Am and C#m → both Bm)",
                                  pass: mid.a.short == "Bm" && mid.b.short == "Bm" && rig.a.key.short == "Bm" && b.key.short == "Bm"
                                  && b.slot(SlotID(track: 0, scene: 0)).plan?.targetKey.short == "Bm",
                                  "A \(rig.a.key.short), B \(b.key.short)"))
        rig.pair.setKeyChoice(.b)
        rig.render(seconds: 0.2)
        checks.append(CheckResult("decks: “B's key”: A is transposed to B's key", pass: DeckPair.majorPc(rig.a.key) == DeckPair.majorPc(b.key) && b.key.short == "C#m",
                                  "A \(rig.a.key.short), B \(b.key.short)"))
        rig.pair.setKeyChoice(.a)

        checks += autoFader(rig)

        // 7. Stopping A also stops B (shared transport).
        rig.a.stopAll()
        rig.render(seconds: 0.3)
        checks.append(CheckResult("decks: stopping A doesn't leave B hanging", pass: !rig.a.transportPlaying && !b.transportPlaying
                                  && b.playingSlot.allSatisfy { $0 == nil }, "A stopped: \(!rig.a.transportPlaying), B stopped: \(!b.transportPlaying)"))

        // 8. With everything stopped, launching on B starts the common transport and comes in on the first beat.
        rig.eventsB.removeAll()
        rig.eventsA.removeAll()
        b.launch(SlotID(track: 0, scene: 0))
        rig.render(seconds: 0.3)
        var firstB: (beat: Double, frame: Int64)?
        var startA: Int64?
        for e in rig.eventsB { if case .clipStarted(0, 0, let beat, let f) = e, firstB == nil { firstB = (beat, f) } }
        for e in rig.eventsA { if case .transportStarted(let f) = e, startA == nil { startA = f } }
        let gap = (firstB.map { Int64(rig.bStart ?? 0) + $0.frame } ?? -1) - (startA ?? -2)
        checks.append(CheckResult("decks: launching on B with everything stopped starts A", pass: rig.a.transportPlaying && firstB?.beat == 0 && gap == 0,
                                  "A running: \(rig.a.transportPlaying); B comes in on beat \(firstB.map { fmt($0.beat) } ?? "-"), \(gap) samples after A starts"))

        // 9. Remove B: it fades out and the bus gives A as is again.
        rig.pair.removeB()
        let removedAt = rig.out.count
        rig.render(seconds: 0.2)
        rig.render(seconds: 2.4)
        let tail = maxCurvature(rig.out, removedAt..<(removedAt + Int(0.05 * sr)))
        let steady = maxCurvature(rig.out, (removedAt + Int(0.2 * sr))..<rig.out.count)
        checks.append(CheckResult("decks: removing B without a click", pass: rig.pair.b == nil && tail <= steady * 1.05 + 1e-3, value: tail,
                                  limit: "≤ \(String(format: "%.4f", steady * 1.05 + 1e-3))",
                                  "largest jump when removing it \(String(format: "%.4f", tail)); A alone, one bar: \(String(format: "%.4f", steady))"))

        // 10. The mashup file round-trips the same.
        let ref1 = PlatosMashup.SessionRef(hub: "sesiones/A.json", sha256: String(repeating: "a", count: 64), name: "A")
        let ref2 = PlatosMashup.SessionRef(hub: "ipad/sesiones/B_v2.json", sha256: String(repeating: "b", count: 64), name: "B_v2")
        let m = PlatosMashup(name: "prueba", bpm: 110, keyChoice: .middle, crossfader: 0.3, curve: .cut,
                             a: PlatosMashup.deck(rig.a, ref: ref1, homeKey: MusicalKey(tonic: 9, mode: .minor)),
                             b: PlatosMashup.deck(rig.a, ref: ref2, homeKey: MusicalKey(tonic: 1, mode: .minor)))
        let data = m.encoded()
        let back = try? JSONDecoder().decode(PlatosMashup.self, from: data)
        checks.append(CheckResult("decks: the mashup (kind platos) makes the round trip unchanged", pass: back == m && PlatosMashup.isPlatos(data)
                                  && !PlatosMashup.isPlatos(Data(#"{"kind":"columnas"}"#.utf8)), "\(data.count) bytes"))

        checks += NetTest.run(dir: dir, urlA: urlA, urlB: urlB)
        try? FileManager.default.removeItem(at: dir)
        return checks
    }

    /// The crossfader alone: each way, with the engine running and fixed randomness; and the cuts, measured in the audio.
    static func autoFader(_ rig: Rig) -> [CheckResult] {
        var checks: [CheckResult] = []
        let auto = rig.pair.auto
        auto.remember = false
        let old = (auto.mode, auto.bars, rig.pair.curve)
        var seed: UInt64 = 7
        auto.random = { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
        let bar = 4 * 60 / rig.a.bpm
        /// `n` bars, with the crossfader every 1/10 of a beat: (beat, value).
        func watch(_ n: Double) -> [(beat: Double, x: Double)] {
            var out: [(beat: Double, x: Double)] = []
            for _ in 0..<Int(n * 40) { rig.render(seconds: bar / 40); out.append((rig.a.live.beat, rig.pair.crossfader)) }
            return out
        }
        func start(_ m: AutoFader.Mode, bars: Int, from x: Double) {
            auto.setOn(false)
            rig.pair.setCrossfader(x)
            auto.setMode(m)
            auto.setBars(bars)
            auto.setOn(true)
        }
        start(.wave, bars: 2, from: 0)
        let wave = watch(7)
        let jump = zip(wave, wave.dropFirst()).map { abs($1.x - $0.x) }.max() ?? 1
        checks.append(CheckResult("automatic crossfader: the sway goes from A to B and back without jumps", pass: wave.contains { $0.x > 0.99 } && wave.drop { $0.x < 0.99 }.contains { $0.x < 0.01 } && jump < 0.06,
                                  value: jump, limit: "< 0.06", "largest step between two readings"))
        start(.turns, bars: 2, from: 0)
        let turns = watch(8)
        let ends = Double(turns.filter { $0.x < 0.001 || $0.x > 0.999 }.count) / Double(turns.count)
        let crossing = turns.filter { $0.x > 0.01 && $0.x < 0.99 }.map { $0.beat.truncatingRemainder(dividingBy: 8) }
        checks.append(CheckResult("automatic crossfader: taking turns, it only crosses in the last bar of the group", pass: ends > 0.45 && !crossing.isEmpty && crossing.allSatisfy { $0 > 3.9 || $0 < 0.1 },
                                  "fully on one side \(Int(ends * 100))% of the time"))
        start(.random, bars: 1, from: 0.5)
        let rnd = watch(12)
        checks.append(CheckResult("automatic crossfader: at random, it visits different places and stays in range", pass: Set(rnd.map { Int($0.x * 8) }).count >= 4 && rnd.allSatisfy { (0...1).contains($0.x) }, "\(Set(rnd.map { Int($0.x * 8) }).count) zones out of 9"))

        // Manual rules until the next group.
        while rig.a.live.beat.truncatingRemainder(dividingBy: 16) > 1 { rig.render(seconds: 0.1) }
        start(.wave, bars: 4, from: 0)
        _ = watch(1.5)
        rig.pair.setCrossfader(0.3)
        let hand = watch(0.5)
        checks.append(CheckResult("automatic crossfader: if moved by hand, it stays there", pass: hand.allSatisfy { $0.x == 0.3 }, "half a bar at 0.3"))

        start(.cuts, bars: 4, from: 0)
        _ = watch(1.2)
        let seen = watch(2)
        let xs = Set(seen.map(\.x))
        checks.append(CheckResult("automatic crossfader: the cuts go all the way from A to B", pass: xs == [0, 1], "values \(xs.sorted())"))
        auto.setOn(false)

        // The exact cut, noted by the bus itself on the audio thread.
        let at = (rig.a.live.beat / 4).rounded(.up) * 4 + 4
        rig.pair.setCrossfader(0)
        rig.render(seconds: 0.2)
        rig.pair.cue(1, at: at)
        while rig.a.live.beat < at + 0.5 { rig.render(seconds: 0.05) }
        let g = rig.bus.lastCue
        checks.append(CheckResult("automatic crossfader: the cut lands on the exact sample of its beat", pass: abs(g.error) <= 1, value: g.error, limit: "≤ 1 sample", "beat \(fmt(g.beat))"))

        typealias S = AutoFader.Side
        let full = S(tracks: 4, bass: true, drums: true, energy: 8), light = S(tracks: 2, bass: false, drums: false, energy: 3)
        let beats = S(tracks: 2, bass: false, drums: true, energy: 5)
        func d(_ a: S, _ b: S, _ x: Double, key: Bool = true) -> Double { AutoFader.decide(a: a, b: b, at: x, side: 0, sameKey: key).to }
        let rules = [d(full, S(), 0.5) == 0, d(S(), full, 0) == 1, d(full, full, 0) == 1, d(full, full, 1) == 0, d(light, beats, 0) == 0.5,
                     d(light, beats, 0, key: false) == 1, d(light, beats, 0.5) == 1]
        checks.append(CheckResult("automatic crossfader: “Listen” alternates the lows, joins what fits together and leaves no silence", pass: rules.allSatisfy { $0 }, "\(rules)"))

        auto.setMode(old.0)
        auto.setBars(old.1)
        rig.pair.setCurve(old.2)
        rig.pair.setCrossfader(0.5)
        return checks
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.2f", v) }
}
