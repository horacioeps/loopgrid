import Foundation

/// The new stuff of decks C and D (background and in the net) and of a loop's versions, through the real
/// engine and measured. It goes inside `decks-test`.
enum NetTest {
    typealias D = DecksTest
    static let sr = DecksTest.sr

    static func run(dir: URL, urlA: URL, urlB: URL) -> [CheckResult] { weights() + decks(urlA, urlB) + variants(dir) + tones() }

    static func weights() -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult("net: " + n, pass: ok, d)) }
        let three = [0, 1, 2], four = [0, 1, 2, 3]
        for m in [three, four] {
            let at = DeckPair.layout(m)
            let corners = m.allSatisfy { DeckPair.weights(at: at[$0]!, members: m) == DeckPair.only($0) }
            let lines = DeckPair.edges(m).allSatisfy { e in
                let w = DeckPair.weights(at: (at[e.0]! + at[e.1]!) / 2, members: m)
                return abs(w[e.0] - 0.5) < 1e-6 && abs(w[e.1] - 0.5) < 1e-6
            }
            check("with \(m.count), on a letter one plays and on a line, its two", corners && lines, "\(DeckPair.edges(m).count) lines")
        }
        let c = DeckPair.weights(at: SIMD2(0.5, 1.0 / 3), members: three)
        check("inside the triangle, all three", c[0] > 0.2 && c[1] > 0.2 && c[2] > 0.2, "\(c.map { DecksTest.fmt($0) })")
        var worst = 0.0
        for m in [three, four] {
            for i in stride(from: -0.5, through: 1.5, by: 0.05) {
                for j in stride(from: -0.5, through: 1.5, by: 0.05) {
                    let w = DeckPair.weights(at: SIMD2(i, j), members: m)
                    worst = max(worst, abs(w.reduce(0, +) - 1), -(w.min() ?? 0))
                }
            }
        }
        check("at any point, also outside, the shares add up to 1", worst < 1e-9)
        return out
    }

    static func decks(_ urlA: URL, _ urlB: URL) -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult("decks C and D: " + n, pass: ok, d)) }
        func db(_ x: Double) -> String { String(format: "%.2f dB", x) }
        let rig = D.Rig(), pair = rig.pair
        var fileA = D.file(bpm: 100, key: "Am", path: urlA)
        fileA.tracks[0].name = "Batería"
        rig.a.restore(fileA)
        rig.a.launchScene(0)
        rig.render(seconds: 2)
        // What comes out of A with another deck in front must equal what would come out without it.
        let twin = D.Rig()
        twin.a.restore(fileA)
        twin.a.launchScene(0)
        twin.render(seconds: 2)
        var fileC = D.file(bpm: 128, key: "C#m", path: urlB)
        for t in 0..<8 { fileC.tracks[t].name = t == 0 ? "Batería" : "Voz" }
        let c = pair.loadExtra(2, fileC, synchronous: true)
        rig.render(seconds: 1)
        twin.render(seconds: 1)
        check("loading C doesn't touch what is playing", rig.out == twin.out, zip(rig.out, twin.out).enumerated().first { $1.0 != $1.1 }.map { "sample \($0): \($1.0) and \($1.1); largest \(zip(rig.out, twin.out).map { abs($0 - $1) }.max()!)" } ?? "\(rig.out.count) samples")
        check("C runs at A's tempo and in A's key", c.bpm == 100 && c.key.short == "Am" && c.slot(SlotID(track: 0, scene: 0)).status == .ready, "\(c.bpm) BPM, \(c.key.short)")

        /// The RMS of what the rest adds to A, a whole bar.
        func extraRms(_ seconds: Double = 2.4) -> Double {
            let from = rig.out.count
            rig.render(seconds: seconds)
            twin.render(seconds: seconds)
            let d = zip(rig.out[from...], twin.out[from...]).map { $0 - $1 }
            return D.rms(d, 0..<d.count)
        }
        var beat = Double.nan
        c.onEvent = { e in if case .clipStarted(_, _, let b, _) = e { beat = b } }
        c.launch(SlotID(track: 0, scene: 0))
        _ = extraRms(4.8)
        check("what is launched on C lands on A's bar", beat.truncatingRemainder(dividingBy: 4) == 0, "beat \(DecksTest.fmt(beat))")
        pair.setLevel(2, db: 0)
        _ = extraRms(0.5)
        let r0 = extraRms(4.8)
        pair.setLevel(2, db: -12)
        _ = extraRms(0.5)
        let r12 = extraRms(4.8)
        check("in the background, with its volume", r0 > 0.01 && abs(D.db(r12 / r0) + 12) < 0.1, "0 → −12 dB: measured \(db(D.db(r12 / r0)))")

        // Comes in by itself: A is drums, so the background leaves; with A not playing, it returns.
        pair.setAssist(2, true)
        _ = extraRms(5)
        let gone = pair.extra(2)!.presence
        rig.a.stopTrack(0); rig.a.stopTrack(1)
        rig.render(seconds: 7)
        check("“comes in by itself”: leaves with drums and comes back without them", gone == 0 && pair.extra(2)!.presence == 1, "\(gone) → \(pair.extra(2)!.presence)")
        pair.setAssist(2, false)

        // Rhythm only.
        c.setMute(3, true)
        pair.setRhythmOnly(2, true)
        let quiet = (0..<8).map { c.mix[$0].mute }
        pair.setRhythmOnly(2, false)
        let back = (0..<8).map { c.mix[$0].mute }
        check("rhythm only: silences the rest, and turning it off leaves it as it was", quiet == [false] + Array(repeating: true, count: 7) && back == (0..<8).map { $0 == 3 })
        c.setMute(3, false)
        check("▶ rhythm launches the drums", pair.nextRhythm(2) && (c.queuedSlot[0] == 0 || c.playingSlot[0] == 0))

        // The net.
        pair.setCrossfader(0)
        pair.setRole(2, .net)
        check("on joining the net nothing changes suddenly", pair.net == [1, 0, 0, 0] && pair.netOn && pair.members == [0, 2])
        rig.a.launchScene(0)
        rig.render(seconds: 5)
        let before = rig.out.count
        pair.setNet([0.5, 0, 0.5, 0])
        rig.render(seconds: 1)
        // −3 dB each; the clicks, at the onset of the new gain.
        let g = pair.mix
        check("in the middle of a line, −3 dB each", abs(D.db(Double(g[0])) + 3.01) < 0.02 && g[0] == g[2] && g[1] == 0)
        let around = D.maxCurvature(rig.out, before..<(before + 2400)), normal = D.maxCurvature(rig.out, (before - 120_000)..<before)
        check("moving the net makes no clicks", around < normal * 1.2, String(format: "%.4f vs. %.4f", around, normal))
        pair.walkNet(0.5)
        check("the keyboard reaches the next one", pair.net == [0, 0, 1, 0], "\(pair.net)")

        // All four, and the one that moves by itself.
        let b = rig.makeB()
        b.restore(D.file(bpm: 128, key: "C#m", path: urlB))
        let d = pair.loadExtra(3, fileA, role: .net, synchronous: true)
        b.launchScene(0); d.launchScene(0)
        pair.centerNet()
        rig.render(seconds: 3)
        check("four at once, a quarter each", pair.members == [0, 1, 2, 3] && pair.net.allSatisfy { abs($0 - 0.25) < 1e-9 })
        let clocks = [b, c, d].map { abs($0.mixer.clock.snapshot().beat - rig.mixerA.clock.snapshot().beat) }.max()!
        check("a single clock for all four", clocks < 1e-6, "\(clocks) beats")
        let t0 = Date()
        rig.render(seconds: 10)
        let load = Date().timeIntervalSince(t0) / 10
        check("four songs fit easily in the processor", load < 0.3, "\(Int((load * 100).rounded()))% of one core")

        let auto = pair.auto, old = (auto.mode, auto.bars)
        auto.setBars(1)
        for m in AutoFader.Mode.allCases {
            auto.setMode(m)
            pair.setNet([1, 0, 0, 0])
            auto.setOn(true)
            var seen = Set<Int>(), bad = false
            for _ in 0..<240 {
                rig.render(seconds: 0.1)
                if abs(pair.net.reduce(0, +) - 1) > 1e-6 { bad = true }
                if let i = pair.net.firstIndex(where: { $0 > 0.6 }) { seen.insert(i) }
            }
            auto.setOn(false)
            check("by itself, “\(m.title)”: goes through several songs", !bad && seen.count >= (m == .listen ? 1 : 2), "it was on \(seen.sorted().map { DeckPair.letters[$0] })")
        }
        auto.setMode(old.0)
        auto.setBars(old.1)

        rig.a.setBpm(110)
        rig.render(seconds: 1)
        check("the tempo is shared by all", b.bpm == 110 && c.bpm == 110 && d.bpm == 110)

        // The mashup saves C and D; an old one, without them, still reads.
        let ref = PlatosMashup.SessionRef(hub: "h", sha256: "s", name: "n")
        let deck = PlatosMashup.deck(c, ref: ref, homeKey: c.key)
        var m = PlatosMashup(name: "x", bpm: 110, keyChoice: .a, crossfader: 0, curve: .power, a: deck, b: deck)
        let plain = try? JSONDecoder().decode(PlatosMashup.self, from: m.encoded())
        (m.extras, m.net) = ([.init(index: 2, deck: deck, role: .net, levelDb: -5, assist: true)], [0.5, 0, 0.5, 0])
        let round = try? JSONDecoder().decode(PlatosMashup.self, from: m.encoded())
        check("the mashup saves C, D and the net", round == m && plain != nil && plain?.extras == nil)

        pair.setNet([1, 0, 0, 0])
        rig.render(seconds: 1)
        let cut = rig.out.count
        pair.removeExtra(2)
        pair.removeExtra(3)
        rig.render(seconds: 1)
        let q = D.maxCurvature(rig.out, cut..<(cut + 24_000))
        check("removing C and D without a click", q < normal * 1.2 && !pair.netOn && pair.loaded == [0, 1], String(format: "%.4f", q))
        return out
    }

    /// The keyboard: each note, tuned, through the mixer.
    static func tones() -> [CheckResult] {
        let m = Mixer(sampleRate: sr, bpm: 100)
        m.send(.drumTones(Tones.kit(sampleRate: sr)))
        var l = [Float](repeating: 0, count: 512), r = l, worst = 0.0, where_ = "", peak: Float = 0, quiet: Float = 1
        for (i, name) in Tones.names.enumerated() {
            for midi in stride(from: 40, through: 88, by: 7) {
                let p = Tones.pick(i, midi: midi)
                m.send(.drumTone(index: p.index, velocity: 0.85, semis: p.semis))
                var x: [Float] = []
                for _ in 0..<280 {
                    m.render(frames: 512, left: &l, right: &r)
                    x += l
                }
                // Pitch from the correlation of the 0.1-0.3 s stretch, near the expected period.
                let from = 4800, n = 9600, hz = 440 * pow(2, Double(midi - 69) / 12), t = sr / hz
                func corr(_ lag: Double) -> Double {
                    let a = Int(lag), f = Float(lag - Double(a))
                    var s = 0.0, e = 0.0, g = 0.0
                    for k in from..<(from + n) {
                        let y = x[k + a] * (1 - f) + x[k + a + 1] * f
                        s += Double(x[k] * y); e += Double(x[k] * x[k]); g += Double(y * y)
                    }
                    return s / max(1e-12, (e * g).squareRoot())
                }
                // Several periods together refine the measurement further.
                let many = Double(max(1, Int(2000 / t)))
                let cents = stride(from: -40.0, through: 40, by: 1).max { corr(t * many * pow(2, -$0 / 1200)) < corr(t * many * pow(2, -$1 / 1200)) }!
                if abs(cents) > abs(worst) { worst = cents; where_ = "\(name) \(midi)" }
                let top = x.map(abs).max()!
                peak = max(peak, top)
                quiet = min(quiet, top)
            }
        }
        return [CheckResult("keyboard: the notes, in tune", pass: abs(worst) <= 8, value: worst, limit: "± 8 cents", "the worst, \(where_)"),
                CheckResult("keyboard: all can be heard and none clips", pass: quiet > 0.05 && peak < 0.95, "peaks from \(quiet) to \(peak)")]
    }

    static func variants(_ dir: URL) -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult("versions: " + n, pass: ok, d)) }
        let k = MusicalKey(tonic: 9, mode: .minor)
        let real = dir.appendingPathComponent("bajo real 100 bpm Am.wav"), like = dir.appendingPathComponent("bajo casi igual 100 bpm Am.wav")
        try? AudioIO.writeWAV(Synth.chords(key: k, bpm: 100, bars: 2, sampleRate: sr), to: real)
        try? AudioIO.writeWAV(Synth.chords(key: k, bpm: 100, bars: 2, sampleRate: sr), to: like)
        var f = D.file(bpm: 100, key: "Cm", path: real)
        f.slots = [.init(track: 0, scene: 0, path: real.path, kind: nil, autoPitch: true,
                         variants: [ClipVariant(label: "Real", path: real.path), ClipVariant(label: "Casi igual", path: like.path)])]
        let rig = D.Rig(), twin = D.Rig(), id = SlotID(track: 0, scene: 0)
        for r in [rig, twin] {
            r.a.restore(f)
            r.a.launch(id)
            r.render(seconds: 3)
        }
        let st = rig.a.slot(id).plan?.semitones
        let from = rig.out.count
        rig.a.cycleVariant(id)
        rig.render(seconds: 3)
        twin.render(seconds: 3)
        // The two test versions are the same sound: if it enters at the same point, nothing is noticed.
        let diff = zip(rig.out[from...], twin.out[from...]).map { abs($0 - $1) }.max() ?? 1
        check("the change comes in at the same point and without a jump", diff < 0.001, String(format: "largest difference %.5f", diff))
        check("it keeps playing, with the same transposition", rig.a.playingSlot[0] == 0 && rig.a.slot(id).variantIndex == 1 && rig.a.slot(id).plan?.semitones == st, "\(st ?? 0) semitones")
        check("landscapes and parts recognize it just the same", rig.a.slot(id).homePath == real.path)
        let snap = rig.a.snapshot(), again = SessionController.roundTrip(snap)
        check("it is saved with the session and comes back", again.normalized() == snap.normalized() && again.slots.first?.path == like.path && again.slots.first?.variants?.count == 2)
        rig.a.setVariants("Real")
        check("all to the real one at once", rig.a.commonVariant == "Real" && rig.a.variantLabels == ["Real", "Casi igual"])
        try? FileManager.default.removeItem(at: like)
        rig.a.cycleVariant(id)
        check("if the file is missing, the current one stays", rig.a.slot(id).variantIndex == 0 && rig.a.slot(id).status == .ready)
        return out
    }
}
