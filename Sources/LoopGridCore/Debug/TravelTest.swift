import Foundation
import LoopGridRemote

/// Tests of JOURNEY and the net layout (they go in `scapes-test` and in the selftest):
/// the path never has a worse barrier than the direct jump, the intermediates improve it, the
/// search is deterministic, playing the JOURNEY leaves exactly B playing, with no clicks (offline
/// render) and without saving passing landscapes; MORPHING (`MorphTest`); and the net overlaps no nodes
/// and always comes out the same.
public enum TravelTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) -> [CheckResult] {
        var out: [CheckResult] = []
        let dir = outDir.appendingPathComponent("travesia", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedDir = LandscapeRecorder.directory, savedImpro = ImproMemory.directory
        LandscapeRecorder.directory = dir.appendingPathComponent("guardados", isDirectory: true)
        ImproMemory.directory = dir.appendingPathComponent("impro", isDirectory: true)
        defer {
            LandscapeRecorder.directory = savedDir
            ImproMemory.directory = savedImpro
        }

        // Drums; bass and keys in A minor and in C; a sustained pad (sines with whole cycles in
        // the loop: any abrupt cut is heard and measured as a click).
        let am = MusicalKey.parse("Am")!, c = MusicalKey.parse("C")!
        let files: [(String, StereoBuffer)] = [
            ("trav Batería 120 bpm 2c", Synth.drums(bpm: 120, bars: 2, sampleRate: sr)),
            ("trav Bajo 1 120 bpm A 2c", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: false, sampleRate: sr)),
            ("trav Bajo 2 120 bpm C 2c", SimilarTest.bassLine(key: c, bpm: 120, bars: 2, busy: true, sampleRate: sr)),
            ("trav Teclas 1 120 bpm Am 4c", Synth.chords(key: am, bpm: 120, bars: 4, sampleRate: sr)),
            ("trav Teclas 2 120 bpm C 4c", Synth.chords(key: c, bpm: 120, bars: 4, sampleRate: sr)),
            ("trav Pad 1 120 bpm Am 2c", pad([110, 165, 220], seconds: 4, sampleRate: sr)),
            ("trav Pad 2 120 bpm C 2c", pad([131, 196, 262], seconds: 4, sampleRate: sr)),
        ]
        for (name, b) in files { try? AudioIO.writeWAV(b, to: dir.appendingPathComponent(name + ".wav")) }
        func path(_ i: Int) -> String { dir.appendingPathComponent(files[i].0 + ".wav").path }
        // File → (track, scene).
        let place: [(Int, Int)] = [(0, 0), (1, 0), (1, 1), (2, 0), (2, 1), (3, 0), (3, 1)]
        let file = SessionController.File(
            bpm: 120, key: "Am", quantum: 4, masterDb: -3,
            tracks: ["Batería", "Bajo", "Teclas", "Pad"].map { TrackMix(name: $0) } + (4..<8).map { TrackMix(name: "\($0 + 1)") },
            slots: place.enumerated().map { i, p in
                .init(track: p.0, scene: p.1, path: path(i), kind: i >= 5 ? .loop : nil, autoPitch: false)
            })
        let s = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
        s.restore(file)
        s.auto.learning = false
        let sc = s.scapes
        sc.persist = false
        sc.open("travesia")
        func play(_ beats: Double) { SimilarTest.play(s, beats: beats) }
        let f = { (p: String) in s.suggest.features(p) }

        /// Landscape with a file (or nothing) on each of the 4 tracks.
        func scape(_ id: Int, _ clips: [Int?], key: String) -> Landscape {
            let parts: [Landscape.Part?] = (0..<SessionController.tracks).map { t in
                guard t < clips.count, let i = clips[t] else { return nil }
                return .init(path: path(i).precomposedStringWithCanonicalMapping, name: files[i].0, density: f(path(i))?.density ?? 1)
            }
            return Landscape(id: id, parts: parts, bpm: 120, key: key, fx: 0, stars: 0, favorite: false, first: Date(), seen: 1, source: "prueba")
        }
        // A: no drums, all in A minor. B: all changed and in C (4 tracks at once).
        let a = scape(1, [nil, 1, 3, 5], key: "Am"), b = scape(2, [0, 2, 4, 6], key: "C")
        let list = [a, b,
                    scape(3, [0, nil, nil, nil], key: "Am"), scape(4, [0, 1, nil, nil], key: "Am"), scape(5, [0, 1, 3, nil], key: "Am"),
                    scape(6, [0, 1, 3, 5], key: "Am"), scape(7, [nil, 2, 4, nil], key: "C"), scape(8, [0, 2, nil, 6], key: "C"),
                    scape(9, [nil, nil, 4, 6], key: "C"), scape(10, [0, nil, 3, nil], key: "Am")]
        sc.replaceForTesting(scapes: list, moves: [LandscapeMove(from: 3, to: 4, count: 2, last: Date())])
        let score = sc.scorer()

        // 1. Never worse than the direct one, with any pair and intensity.
        var worse: [String] = [], pairs = 0, improved = 0
        for x in list {
            for y in list where x.id != y.id {
                for i in [0.0, 0.5, 1.0] {
                    let r = TravelSearch.find(from: x, to: y, among: list, intensity: i, score: score)
                    pairs += 1
                    if r.barrierScore < r.direct { worse.append("#\(x.id)→#\(y.id) i=\(i): \(r.barrierScore) < \(r.direct)") }
                    if r.barrierScore > r.direct { improved += 1 }
                    if r.path.first?.id != x.id || r.path.last?.id != y.id { worse.append("#\(x.id)→#\(y.id): doesn't start on A or doesn't end on B") }
                }
            }
        }
        out.append(CheckResult("journey: the route's barrier is never worse than the direct jump", pass: worse.isEmpty && pairs > 0,
                               value: Double(worse.count), limit: "0",
                               "\(pairs) searches (\(list.count) landscapes, intensity 0 / 0.5 / 1); better barrier in \(improved)\(worse.isEmpty ? "" : "; " + worse.prefix(3).joined(separator: " | "))"))

        // 2. With new intermediates, the barrier improves (A to B changes 4 tracks and the key).
        let t0 = Date()
        let hard = TravelSearch.find(from: a, to: b, among: [a, b], intensity: 0, score: score)
        let ms = Date().timeIntervalSince(t0) * 1000
        func describe(_ r: TravelSearch.Result) -> String {
            zip(r.path, r.scores).map { p, s in (s >= 0 ? " →\(s)→ " : "") + (p.id >= 0 ? "#\(p.id)" : "new") }.joined()
        }
        out.append(CheckResult("journey: the steps in between (one track at a time) improve the barrier", pass: hard.barrierScore > hard.direct && hard.generated > 0
                               && hard.path.count > 2, value: Double(hard.barrierScore - hard.direct), limit: "> 0",
                               "direct \(hard.direct); route \(describe(hard)); barrier \(hard.barrierScore) on step \(hard.barrier) (‡); \(hard.nodes) nodes, \(String(format: "%.1f", ms)) ms"))
        // And with the landscapes that already exist they are used too.
        let withScapes = TravelSearch.find(from: a, to: b, among: list, intensity: 0, score: score)
        out.append(CheckResult("journey: with existing landscapes, the barrier is equal or better than with new ones only",
                               pass: withScapes.barrierScore >= hard.barrierScore,
                               "new ones only \(hard.barrierScore); with the \(list.count) landscapes \(withScapes.barrierScore): \(describe(withScapes))"))
        // Intensity: with 1, the path climbs to a landscape with more energy than with 0.
        let calm = TravelSearch.find(from: scape(11, [nil, 1, nil, nil], key: "Am"), to: scape(12, [nil, 2, 4, nil], key: "C"), among: list, intensity: 0, score: score)
        let wild = TravelSearch.find(from: scape(11, [nil, 1, nil, nil], key: "Am"), to: scape(12, [nil, 2, 4, nil], key: "C"), among: list, intensity: 1, score: score)
        func peak(_ r: TravelSearch.Result) -> Double { r.path.map { LandscapeScore.level($0) }.max() ?? 0 }
        out.append(CheckResult("journey: with more intensity the route climbs to more energy (and the barrier is no worse than the direct jump)",
                               pass: peak(wild) > peak(calm) && wild.barrierScore >= wild.direct,
                               String(format: "intensity 0: %@ (peak %.1f); intensity 1: %@ (peak %.1f)", describe(calm), peak(calm), describe(wild), peak(wild))))

        // 3. Deterministic: with the list in another order the result is the same.
        var shuffled = list
        var rng = Synth.RNG(state: 7)
        for i in stride(from: shuffled.count - 1, to: 0, by: -1) { shuffled.swapAt(i, Int((rng.next() + 1) / 2 * Float(i)) % (i + 1)) }
        let again = TravelSearch.find(from: a, to: b, among: shuffled, intensity: 0, score: score)
        out.append(CheckResult("journey: deterministic search", pass: again == withScapes && again.path.map(\.signature) == withScapes.path.map(\.signature),
                               "\(describe(again))"))

        // 4. Play it: with each interpolation exactly B ends up playing, no clicks, no passing landscapes saved.
        let wantB = sc.scenes(b).map { $0 >= 0 ? $0 : nil }
        for interp in RemoteTravel.Interp.allCases {
            s.stopAll()
            play(1)
            sc.launch(a.id)
            play(8)
            let before = sc.scapes.count
            sc.travel.configure(from: a.id, to: b.id, bars: 1, intensity: 0, interp: interp)
            let steps = sc.travel.plan?.scenes.count ?? 0
            let startBeat = s.live.beat
            guard sc.travel.start() else {
                out.append(CheckResult("journey: play (\(interp.title))", pass: false, "doesn't start"))
                continue
            }
            // The synthetic drums and bass already have clicks of their own (1 ms attacks, notes cut
            // dead): measured without them, with the keys and the sustained pad, which also change.
            s.setMute(0, true)
            s.setMute(1, true)
            var audio = (l: [Float](), r: [Float]())
            var beats = 0.0
            while sc.travel.playing && beats < Double(steps * 4 + 24) {
                render(s, beats: 0.25, into: &audio)
                beats += 0.25
            }
            render(s, beats: 2, into: &audio)
            s.setMute(0, false)
            s.setMute(1, false)
            let rendered = StereoBuffer(left: audio.l, right: audio.r, sampleRate: sr)
            let clicks = Checks.clicks(rendered)
            if clicks.count > 0 { try? AudioIO.writeWAV(rendered, to: dir.appendingPathComponent("clics \(interp.title).wav")) }
            let took = s.live.beat - startBeat
            let exact = s.playingSlot == wantB && s.queuedSlot.allSatisfy { $0 == nil }
            // The fade (volume or filter) goes all the way down; cut and track by track don't fade.
            let dipOK = interp == .fade || interp == .filter ? sc.travel.deepestDip > 0.95 : sc.travel.deepestDip == 0
            out.append(CheckResult("journey: playing \(steps) steps with “\(interp.title)” leaves exactly B playing, no clicks",
                                   pass: exact && dipOK && !sc.travel.playing && clicks.count == 0 && sc.scapes.count == before && sc.current == b.id && sc.sounding,
                                   value: Double(clicks.count), limit: "0 clicks",
                                   "playing \(s.playingSlot.prefix(4).map { $0.map(String.init) ?? "-" }), B \(wantB.prefix(4).map { $0.map(String.init) ?? "-" }); \(String(format: "%.1f", took)) beats; clicks \(clicks.count) \(clicks.timesSec.prefix(3)); landscapes \(before) → \(sc.scapes.count); fade down to \(String(format: "%.2f", sc.travel.deepestDip))"))
        }

        // 5. Speed: with 2 bars per step it lasts twice as long; and starts with transport stopped.
        s.stopAll()
        play(1)
        sc.travel.configure(from: a.id, to: b.id, bars: 2, intensity: 0, interp: .cut)
        let n2 = sc.travel.plan?.scenes.count ?? 0
        _ = sc.travel.start()
        var t2 = 0.0
        var firstBeat: Double?
        while sc.travel.playing && t2 < Double(n2 * 8 + 24) {
            play(0.25)
            t2 += 0.25
            if firstBeat == nil, s.transportPlaying { firstBeat = s.live.beat }
        }
        play(1)
        let lasted = s.live.beat - (firstBeat ?? 0)
        out.append(CheckResult("journey: from stopped and at 2 bars per step, it lasts what it should and ends on B",
                               pass: s.playingSlot == wantB && abs(lasted - Double((n2 - 1) * 8)) <= 2.5,
                               value: lasted, limit: "\((n2 - 1) * 8) beats ± 2.5",
                               "\(n2) steps, \(String(format: "%.1f", lasted)) beats to the end"))

        // 6. Stop midway: it stops advancing.
        s.stopAll()
        play(1)
        sc.launch(a.id)
        play(8)
        sc.travel.configure(from: a.id, to: b.id, bars: 1, intensity: 0, interp: .fade)
        _ = sc.travel.start()
        play(5)
        let mid = sc.travel.step
        RemoteAdapter.apply(RemoteTravel.stop, to: s)
        play(12)
        out.append(CheckResult("journey: stop halfway", pass: !sc.travel.playing && s.playingSlot != wantB,
                               "stopped on step \(mid); playing \(s.playingSlot.prefix(4).map { $0.map(String.init) ?? "-" })"))

        // 7. Over the protocol: choose A and B, see the path, start and stop. Compact and compatible.
        RemoteAdapter.apply(RemoteTravel.from(a.id), to: s)
        RemoteAdapter.apply(RemoteTravel.to(b.id), to: s)
        RemoteAdapter.apply(RemoteTravel.interp(.filter), to: s)
        RemoteAdapter.apply(RemoteTravel.bars(4), to: s)
        let st = RemoteAdapter.state(s, title: "travesía", dirty: false, sessions: [])
        let tr = st.landscapes?.travel
        let bytes = (try? JSONEncoder().encode(tr)).map(\.count) ?? 0
        let old = #"{"scapes":[{"id":1,"n":1,"sc":[0,-1,-1,-1,-1,-1,-1,-1],"st":0,"bpm":120,"k":"Am"}],"links":[],"sounding":false}"#
        let decodedOld = try? JSONDecoder().decode(RemoteLandscapes.self, from: Data(old.utf8))
        let round = (try? JSONEncoder().encode(st.landscapes)).flatMap { try? JSONDecoder().decode(RemoteLandscapes.self, from: $0) }
        out.append(CheckResult("journey through the protocol: route with its ‡, JSON round trip and compatible with earlier versions",
                               pass: (tr?.steps.count ?? 0) >= 2 && tr?.barrier != nil && tr?.interpolation == .filter && tr?.bars == 4
                                   && round == st.landscapes && decodedOld?.travel == nil && decodedOld?.scapes.first?.energy == nil
                                   && st.landscapes?.scapes.allSatisfy { $0.energy != nil } == true,
                               value: Double(bytes), "\(tr?.steps.count ?? 0) steps, ‡ on \(tr?.barrier ?? -1) (score \(tr?.barrierScore ?? -1), direct \(tr?.direct ?? -1)); \(bytes) B"))
        RemoteAdapter.apply(RemoteTravel.start, to: s)
        play(2)
        let on = RemoteAdapter.state(s, title: "", dirty: false, sessions: []).landscapes?.travel?.playing == true
        RemoteAdapter.apply(RemoteTravel.stop, to: s)
        play(1)
        let off = RemoteAdapter.state(s, title: "", dirty: false, sessions: []).landscapes?.travel?.playing == false
        out.append(CheckResult("journey through the protocol: start and stop", pass: on && off, "running \(on), stopped \(off)"))
        s.stopAll()
        play(1)

        // MORPHING: the mixer's crossfade and, in this session, from the Net and over the protocol.
        out += MorphTest.engine()
        out += MorphTest.session(s, a: a, b: b, nearFrom: list[4], near: list[5], dir: dir)

        out += layoutChecks()
        return out
    }

    /// Sustained pad: sines with a whole number of cycles in the loop, no attack or decay.
    static func pad(_ hz: [Double], seconds: Double, sampleRate sr: Double) -> StereoBuffer {
        let n = Int(seconds * sr)
        let x = (0..<n).map { i -> Float in
            let t = Double(i) / sr
            return Float(hz.reduce(0) { $0 + sin(2 * .pi * $1 * t) } * 0.12)
        }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    /// Like `SimilarTest.play`, saving the output.
    static func render(_ s: SessionController, beats: Double, into out: inout (l: [Float], r: [Float])) {
        let n = Int(beats * 60 / s.bpm * s.mixer.sampleRate)
        var l = [Float](repeating: 0, count: 480), r = l
        var done = 0
        while done < n {
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in s.mixer.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!) }
            }
            out.l += l
            out.r += r
            s.pump()
            done += 480
        }
    }

    // MARK: - “Next ones”

    /// The LANDSCAPES “Next ones” view: with 5 or 150 landscapes, at most 5 next ones, from
    /// best to worst, repeating none, not even the center one; the trail follows the visited ones; no overlap.
    static func layoutChecks() -> [CheckResult] {
        var out: [CheckResult] = []
        var rng = Synth.RNG(state: 11)
        func make(_ n: Int) -> RemoteLandscapes {
            let scapes = (1...n).map { RemoteLandscapes.Scape(id: $0, number: $0, scenes: [0, -1, -1, -1, -1, -1, -1, -1], stars: 0,
                                                              favorite: nil, bpm: 120, key: "Am", fx: nil, energy: ($0 * 37) % 100) }
            func score() -> Int { Int((rng.next() + 1) / 2 * 100) }
            // Each with the next one (lived) and a few possible ones, in both directions.
            var links = (1..<n).map {
                RemoteLandscapes.Link(a: $0, b: $0 + 1, score: score(), lived: 1, parts: [score(), score(), -1, -1, -1, -1], facts: [])
            }
            for i in 1...n {
                for _ in 0..<4 {
                    let j = 1 + Int((rng.next() + 1) / 2 * Float(n - 1))
                    if j != i { links.append(.init(a: i, b: j, score: score(), lived: 0, parts: [score(), -1, -1, -1, -1, -1], facts: [0])) }
                }
            }
            return RemoteLandscapes(scapes: scapes, links: links, current: n / 2 + 1, sounding: true)
        }
        var bad: [String] = []
        for n in [5, 150] {
            let all = make(n)
            guard let c = all.center else {
                bad.append("\(n): no center")
                continue
            }
            let nx = all.nexts(from: c)
            let ids = nx.map(\.scape)
            let sorted = zip(nx, nx.dropFirst()).allSatisfy { $0.link.score >= $1.link.score }
            if nx.isEmpty || nx.count > 5 || Set(ids).count != ids.count || ids.contains(c) || !sorted || nx.contains(where: { $0.word.isEmpty }) {
                bad.append("\(n): \(nx.map { "#\($0.scape) \($0.link.score) \($0.word)" })")
            }
            let tr = all.trail(to: c, limit: 3)
            if tr != Array(max(1, c - 3)..<c) { bad.append("\(n): trail \(tr)") }
        }
        out.append(CheckResult("Next up: with 5 and with 150 landscapes, 1-5 next ones from best to worst, without repeats; trail along the ones you played",
                               pass: bad.isEmpty, bad.isEmpty ? "fine" : bad.joined(separator: "; ")))
        var clashes: [String] = []
        for (w, h) in [(1100.0, 560.0), (800.0, 480.0), (390.0, 520.0), (1400.0, 900.0), (600.0, 300.0)] {
            for n in 0...5 {
                let f = NextLayout.frames(nexts: n, width: w, height: h)
                let boxes = [f.center] + f.nexts
                let inside = boxes.allSatisfy { $0.x >= -0.5 && $0.y >= -0.5 && $0.maxX <= w + 0.5 && $0.maxY <= h + 0.5 }
                let clash = boxes.indices.contains { i in boxes.indices.contains { j in j > i && boxes[i].overlaps(boxes[j]) } }
                let order = zip(f.nexts, f.nexts.dropFirst()).allSatisfy { $0.maxY < $1.y }
                let right = f.nexts.allSatisfy { $0.x > f.center.maxX }
                if !inside || clash || !order || !right { clashes.append("\(Int(w))×\(Int(h)) with \(n)") }
            }
        }
        out.append(CheckResult("Next up: the boxes fit, don't overlap and the lines don't cross (5 sizes, 0-5 next ones)",
                               pass: clashes.isEmpty, clashes.isEmpty ? "fine" : clashes.joined(separator: ", ")))

        // The Net: with 150 landscapes, only the best 3 of each; force-directed, no overlaps, deterministic and fast.
        let big = make(150)
        let net = big.netLinks(perNode: 3)
        var degree: [Int: Int] = [:]
        for l in net { degree[l.a, default: 0] += 1; degree[l.b, default: 0] += 1 }
        let pairs = Set(net.map { "\(min($0.a, $0.b))-\(max($0.a, $0.b))" })
        let allPairs = Set(big.links.map { "\(min($0.a, $0.b))-\(max($0.a, $0.b))" })
        let everyone = big.scapes.allSatisfy { degree[$0.id, default: 0] >= 1 }
        out.append(CheckResult("Net: 3 best edges per landscape (150), one per pair and none left loose",
                               pass: net.count <= 150 * 3 && pairs.count == net.count && everyone && net.count < allPairs.count,
                               value: Double(net.count), "\(net.count) edges out of \(allPairs.count) pairs; max. degree \(degree.values.max() ?? 0); all with at least one: \(everyone)"))
        let index = Dictionary(uniqueKeysWithValues: big.scapes.enumerated().map { ($1.id, $0) })
        let springs = net.compactMap { l -> GraphLayout.Spring? in
            guard let a = index[l.a], let b = index[l.b] else { return nil }
            return GraphLayout.Spring(a: a, b: b, weight: l.lived > 0 ? 2 : 1)
        }
        let w = 104.0, h = 104.0 * 0.78
        let t0 = Date()
        let p1 = GraphLayout.force(count: 150, springs: springs, w: w, h: h)
        let ms = Date().timeIntervalSince(t0) * 1000
        let p2 = GraphLayout.force(count: 150, springs: springs, w: w, h: h)
        let ov = GraphLayout.overlaps(p1, w: w, h: h)
        out.append(CheckResult("Net: force layout without overlaps, deterministic and fast (150 nodes)",
                               pass: ov == 0 && p1 == p2 && ms < 1500, value: ms, limit: "0 overlaps, < 1500 ms",
                               "\(ov) overlaps, \(String(format: "%.0f", ms)) ms, \(springs.count) edges; same in two passes: \(p1 == p2)"))
        let hues = [0, 75, 149].map { GraphLayout.spectrumHue(order: $0, count: 150) }
        out.append(CheckResult("Net: color by order from blue (first) to red (last)",
                               pass: abs(hues[0] - 0.667) < 0.01 && hues[2] < 0.01 && hues[1] > 0.2 && hues[1] < 0.45,
                               hues.map { String(format: "%.2f", $0) }.joined(separator: " → ")))
        return out
    }
}
