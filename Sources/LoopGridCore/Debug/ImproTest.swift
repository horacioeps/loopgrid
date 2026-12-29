import Foundation

/// Tests of AUTO (live auto impro) and of what it learns from the stars. They go in `selftest`.
///
/// Synthetic material: drums (kick on every beat, low), a "top" with no kick (light),
/// a sustained bass on A1 (low) and four chord progressions. What is learned gets written
/// to a temporary folder, never to Application Support.
public enum ImproTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) throws -> [CheckResult] {
        var out: [CheckResult] = []
        let dir = outDir.appendingPathComponent("auto")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedDir = ImproMemory.directory
        ImproMemory.directory = dir.appendingPathComponent("aprendido", isDirectory: true)
        defer { ImproMemory.directory = savedDir }

        let file = try material(dir: dir, sampleRate: sr)

        // 1. Stars change the choice (and with the same stars and seed, everything repeats).
        do {
            let probe = Sim(file: file, sampleRate: sr)
            let teclas = Improviser(session: probe.session, seed: 1).allCandidates[2]
            guard teclas.count == 4 else {
                out.append(CheckResult("auto: test material", pass: false, "\(teclas.count) keys clips ready (4 expected)"))
                return out
            }
            let liked = teclas[1], disliked = teclas[2]
            var memory = ImproMemory()
            for _ in 0..<6 { memory.rate(5, keys: [liked.key]); memory.rate(1, keys: [disliked.key]) }
            func shares(_ m: ImproMemory) -> (liked: Double, disliked: Double, events: [String]) {
                var l = 0, d = 0, n = 0
                var events: [String] = []
                for seed in 1...6 as ClosedRange<UInt64> {
                    let sim = Sim(file: file, sampleRate: sr)
                    let impro = Improviser(session: sim.session, seed: seed, memory: m)
                    impro.avoidLowClash = false
                    sim.offline(impro, bars: 64) { _ in
                        guard let s = impro.active[2] else { return }
                        n += 1
                        if s == liked.scene { l += 1 }
                        if s == disliked.scene { d += 1 }
                    }
                    events += impro.events.map(\.detail)
                }
                return (Double(l) / Double(max(1, n)), Double(d) / Double(max(1, n)), events)
            }
            let neutral = shares(ImproMemory()), learned = shares(memory), again = shares(memory)
            out.append(CheckResult("auto: 5★ raises a clip", pass: learned.liked > neutral.liked + 0.1, value: learned.liked,
                                   limit: "> \(String(format: "%.2f", neutral.liked + 0.1))",
                                   "“\(liked.name)” plays in \(Int(neutral.liked * 100))% → \(Int(learned.liked * 100))% of the bars with keys"))
            out.append(CheckResult("auto: 1★ lowers another", pass: learned.disliked < neutral.disliked * 0.6, value: learned.disliked,
                                   limit: "< \(String(format: "%.2f", neutral.disliked * 0.6))",
                                   "“\(disliked.name)” \(Int(neutral.disliked * 100))% → \(Int(learned.disliked * 100))%"))
            out.append(CheckResult("auto: same stars and seed, same impro", pass: learned.events == again.events && learned.events != neutral.events,
                                   "\(learned.events.count) decisions in 6 seeds"))
        }

        // 2. Low end: drums with kick + bass don't play together; the drums switch to the "top".
        do {
            func count(_ avoid: Bool) -> (both: Int, drums: Int, low: Double, heavy: Double) {
                var both = 0, drums = 0, low = 0.0, bars = 0, heavyLow = 0.0
                for seed in 1...4 as ClosedRange<UInt64> {
                    let sim = Sim(file: file, sampleRate: sr)
                    let impro = Improviser(session: sim.session, seed: seed)
                    // The synthetic kick and the bass must count as low end and the top must not.
                    let c = impro.allCandidates
                    impro.heavyLow = min(c[0].map(\.low).max() ?? 1, c[1].map(\.low).max() ?? 1) - 0.05
                    heavyLow = impro.heavyLow
                    impro.avoidLowClash = avoid
                    sim.offline(impro, bars: 64) { _ in
                        let a = impro.active
                        let heavyDrums = a[0].map { s in (c[0].first { $0.scene == s }?.low ?? 0) >= impro.heavyLow } ?? false
                        if heavyDrums && a[1] != nil && impro.mixLow(a) > impro.maxMixLow { both += 1 }
                        if a[0] != nil { drums += 1 }
                        low += impro.mixLow(a)
                        bars += 1
                    }
                }
                return (both, drums, low / Double(max(1, bars)), heavyLow)
            }
            let before = count(false), after = count(true)
            out.append(CheckResult("auto: doesn't put kick and bass together", pass: before.both > 0 && after.both == 0, value: Double(after.both), limit: "0",
                                   "bars with both (lows ≥ \(String(format: "%.2f", after.heavy))): \(before.both) → \(after.both); "
                                       + "average lows \(String(format: "%.2f", before.low)) → \(String(format: "%.2f", after.low))"))
            out.append(CheckResult("auto: without losing the drums", pass: Double(after.drums) > 0.7 * Double(before.drums),
                                   value: Double(after.drums), limit: "> 70% of \(before.drums)",
                                   "bars with drums: \(before.drums) → \(after.drums) (the top comes in when the bass plays)"))
        }

        // 3. The live conductor: starts the transport, advances phrases with it, respects what was
        //    played by hand, saves stars and log, and switches off on stop.
        do {
            let sim = Sim(file: file, sampleRate: sr)
            let s = sim.session, auto = s.auto
            auto.seed = 3
            s.setQuantum(2)
            var starts: [Double] = []
            s.onEvent = { if case .clipStarted(_, _, let beat, _) = $0 { starts.append(beat) } }
            auto.start()
            sim.advance(beats: 0.5)
            out.append(CheckResult("live auto: starts the transport", pass: auto.on && s.transportPlaying && s.quantum == 4,
                                   "on \(auto.on), transport \(s.transportPlaying), quantize \(s.quantum)"))
            sim.advance(beats: 4 * 17 - 0.5) // up to bar 18 (beat 68)
            let phrases = auto.improviser?.phrase ?? -1
            out.append(CheckResult("live auto: phrases follow the transport", pass: phrases == 2 && auto.phraseStartBeat == 64,
                                   value: Double(phrases), limit: "2 (bars 1, 9 and 17)",
                                   "phrase \(phrases), starts on beat \(auto.phraseStartBeat), section \(auto.section)"))
            let offGrid = starts.filter { abs($0 / 4 - ($0 / 4).rounded()) > 1e-6 }
            out.append(CheckResult("live auto: everything comes in on the bar", pass: !starts.isEmpty && offGrid.isEmpty,
                                   "\(starts.count) starts, \(offGrid.count) off the bar"))

            // By hand halfway through bar 18: it comes in on 19 and the track stays in the player's hands
            // until the end of the phrase (bar 24); on 25 it returns to AUTO.
            sim.advance(beats: 2.3)
            let mine = ((auto.improviser?.active[2] ?? -1) + 1) % 4
            s.launch(SlotID(track: 2, scene: mine))
            sim.advance(beats: 0.2)
            let lockedNow = auto.manual[2]
            var kept = true
            for _ in 0..<25 {
                sim.advance(beats: 1)
                if s.live.beat >= 76.5 && s.live.beat < 96 && s.playingSlot[2] != mine { kept = false }
            }
            out.append(CheckResult("live auto: respects what you launch by hand", pass: lockedNow && kept,
                                   "by hand \(lockedNow), yours plays from bar 19 to 24: \(kept)"))
            sim.advance(beats: 4 * 2) // bar 26 (beat 103)
            out.append(CheckResult("live auto: the track goes back to AUTO in the next phrase", pass: !auto.manual[2],
                                   "by hand \(auto.manual[2]) on beat \(Int(s.live.beat))"))

            // Stars: saved right away, and the log carries them.
            auto.rate(5)
            let keys = auto.improviser?.soundingKeys() ?? []
            sim.advance(beats: 4)
            ImproMemory.flush()
            let saved = ImproMemory.load()
            out.append(CheckResult("live auto: stars saved", pass: !keys.isEmpty && keys.allSatisfy { saved.clips[$0]?.count == 1 },
                                   "\(keys.count) clips with 5★ in \(ImproMemory.directory.lastPathComponent)/aprendido.json"))

            s.stopAll()
            sim.advance(beats: 0.5)
            ImproMemory.flush()
            let log = auto.currentLogURL.flatMap { try? JSONDecoder().decode(ImproLog.self, from: Data(contentsOf: $0)) }
            out.append(CheckResult("live auto: stopping the transport turns AUTO off", pass: !auto.on && s.quantum == 2,
                                   "on \(auto.on), quantize \(s.quantum) (it was 2)"))
            let rated = log?.phrases.contains { $0.stars == [5] } ?? false
            let manual = log?.phrases.contains { $0.commands.contains { $0.hasPrefix("by hand") } } ?? false
            out.append(CheckResult("live auto: phrase-by-phrase log", pass: (log?.phrases.count ?? 0) >= 3 && rated && manual,
                                   "\(log?.phrases.count ?? 0) phrases, stars \(rated), by hand \(manual): \(auto.currentLogURL?.lastPathComponent ?? "-")"))
        }

        // 4. Switching on with music playing: adopts what is playing and comes in on the next bar.
        do {
            let sim = Sim(file: file, sampleRate: sr)
            let s = sim.session, auto = s.auto
            auto.seed = 9
            auto.learning = false
            s.launch(SlotID(track: 0, scene: 0))
            s.launch(SlotID(track: 1, scene: 0))
            sim.advance(beats: 5.3)
            var starts: [(Int, Double)] = []
            s.onEvent = { if case .clipStarted(let t, _, let beat, _) = $0 { starts.append((t, beat)) } }
            auto.start()
            let adopted = auto.improviser?.active[0] == 0 || auto.improviser?.active[1] == 0
            let first = auto.improviser?.section
            sim.advance(beats: 4)
            out.append(CheckResult("auto with music playing: comes in on the next bar", pass: auto.phraseStartBeat == 8 && starts.allSatisfy { $0.1 == 8 } && adopted && first != .intro,
                                   "phrase on beat \(auto.phraseStartBeat), starts \(starts.map { "\($0.0 + 1)@\($0.1)" }), first section \(first.map { "\($0)" } ?? "-")"))
            auto.stop()
            sim.advance(beats: 1)
            out.append(CheckResult("auto with music playing: turning it off stops nothing", pass: !auto.on && s.playingSlot.contains { $0 != nil },
                                   "\(s.playingSlot.compactMap { $0 }.count) tracks keep playing"))
        }
        return out
    }

    /// Drums, top, bass and four progressions at 100 BPM in G.
    public static func material(dir: URL, sampleRate sr: Double) throws -> SessionController.File {
        func wav(_ name: String, _ b: StereoBuffer) throws -> String {
            let u = dir.appendingPathComponent(name)
            try AudioIO.writeWAV(b, to: u)
            return u.path
        }
        // Top: only eighth-note hi-hats (noise with a crude high-pass), no kick.
        let frames = Int(2 * 4 * 60.0 / 100 * sr)
        var top = [Float](repeating: 0, count: frames)
        var seed: UInt32 = 7
        for k in 0..<16 {
            let start = k * frames / 16
            var prev: Float = 0
            for i in 0..<Int(0.05 * sr) where start + i < frames {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let n = Float(seed >> 8) / Float(1 << 24) * 2 - 1
                top[start + i] = (n - prev) * 0.3 * Float(exp(-Double(i) / sr * 60))
                prev = n
            }
        }
        var tracks = (0..<8).map { TrackMix(name: "\($0 + 1)") }
        tracks[0].name = "Batería"
        tracks[1].name = "Bajo"
        tracks[2].name = "Teclas"
        var slots: [SessionController.File.SlotEntry] = [
            .init(track: 0, scene: 0, path: try wav("bateria 100 bpm.wav", Synth.drums(bpm: 100, bars: 2, sampleRate: sr)), kind: .loop, autoPitch: true),
            .init(track: 0, scene: 1, path: try wav("top 100 bpm.wav", StereoBuffer(left: top, right: top, sampleRate: sr)), kind: .loop, autoPitch: true),
            .init(track: 1, scene: 0, path: try wav("bajo 100 bpm G.wav", Synth.tone(midi: 31, seconds: 4.8, sampleRate: sr)), kind: .loop, autoPitch: false),
        ]
        for (i, k) in ["G", "C", "Em", "D"].enumerated() {
            let b = Synth.chords(key: MusicalKey.parse(k)!, bpm: 100, bars: 2, sampleRate: sr)
            slots.append(.init(track: 2, scene: i, path: try wav("teclas \(i + 1) 100 bpm \(k).wav", b), kind: .loop, autoPitch: false))
        }
        return SessionController.File(bpm: 100, key: "G", quantum: 4, masterDb: -3, tracks: tracks, slots: slots)
    }

    /// An offline session that advances as if live: audio blocks, `pump()` after each one.
    final class Sim {
        let session: SessionController
        let mixer: Mixer
        let sr: Double
        let bpm: Double
        /// 480 samples at 48 kHz and 100 BPM: each beat falls right at the start of a block.
        private let block = 480
        private let l: UnsafeMutablePointer<Float>
        private let r: UnsafeMutablePointer<Float>

        init(file: SessionController.File, sampleRate: Double) {
            sr = sampleRate
            bpm = file.bpm
            mixer = Mixer(sampleRate: sampleRate, bpm: file.bpm)
            session = SessionController(mixer: mixer, synchronous: true)
            session.useCache = true
            session.restore(file)
            l = .allocate(capacity: block)
            r = .allocate(capacity: block)
        }

        deinit {
            l.deallocate()
            r.deallocate()
        }

        func advance(beats: Double) {
            let frames = Int(beats * 60 / bpm * sr)
            var f = 0
            while f < frames {
                mixer.render(frames: block, left: l, right: r)
                session.pump()
                f += block
            }
        }

        /// The improviser by hand, beat by beat, with no sound: the mixer only processes the
        /// commands (one minimal block per beat). `bar` is called once per bar with the requests.
        func offline(_ impro: Improviser, bars: Int, bar: (Int) -> Void) {
            for beat in 0..<(bars * 4) {
                impro.tick(beat: beat)
                if beat % 4 == 2 { bar(beat / 4) }
                mixer.render(frames: 16, left: l, right: r)
                session.pump()
            }
        }
    }
}
