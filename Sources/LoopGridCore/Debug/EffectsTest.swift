import Foundation

/// `fx-test`: each effect, through the real mixer and without a sound card, measured.
public enum EffectsTest {
    static let sr = 48000.0

    /// Runs `clip` through track 1 with an effect and returns `seconds` of output.
    static func render(_ clip: StereoBuffer, kind: EffectKind, amount: Float, seconds: Double, loop: Bool = true,
                       allTracks: Bool = false) -> (StereoBuffer, Double) {
        let m = Mixer(sampleRate: sr, bpm: 120)
        m.send(.setQuantum(0))
        m.send(.setMaster(gain: 1))
        let buffer = ClipBuffer(clip, isLoop: loop, beats: loop ? clip.duration * 2 : 0, renderedBpm: 120, label: "fx")
        let tracks = allTracks ? 0..<Mixer.trackCount : 0..<1
        for t in tracks {
            m.send(.setVolume(track: t, gain: 1))
            for slot in 0..<(allTracks ? Mixer.effectSlots : 1) {
                let k = allTracks ? [EffectKind.reverb, .delay, .chorus][slot] : kind
                m.send(.setEffect(track: t, slot: slot, kind: k))
                m.send(.setEffectAmount(track: t, slot: slot, amount: amount))
            }
        }
        // A few blocks before launching: the effect's knob is already set when the audio comes in.
        var preroll = [Float](repeating: 0, count: 2048), preR = preroll
        preroll.withUnsafeMutableBufferPointer { l in preR.withUnsafeMutableBufferPointer { r in
            m.render(frames: 2048, left: l.baseAddress!, right: r.baseAddress!)
        } }
        for t in tracks { m.send(.launch(track: t, slot: 0, clip: buffer)) }
        let total = Int(seconds * sr)
        var out = StereoBuffer(frames: total, sampleRate: sr)
        var done = 0
        let (_, ms) = measureMs {
            out.left.withUnsafeMutableBufferPointer { l in
                out.right.withUnsafeMutableBufferPointer { r in
                    while done < total {
                        let n = min(512, total - done)
                        m.render(frames: n, left: l.baseAddress! + done, right: r.baseAddress! + done)
                        done += n
                        while m.events.pop() != nil {}
                        m.drainRetired()
                    }
                }
            }
        }
        return (out, ms)
    }

    static func rms(_ x: [Float], _ r: Range<Int>) -> Double {
        let s = x[r.clamped(to: 0..<x.count)]
        guard !s.isEmpty else { return 0 }
        return (s.reduce(0) { $0 + Double($1 * $1) } / Double(s.count)).squareRoot()
    }

    static func db(_ v: Double) -> Double { 20 * log10(max(v, 1e-12)) }

    /// Energy of the band [lo, hi) Hz in the segment, by FFT.
    static func band(_ x: [Float], from start: Int, lo: Double, hi: Double) -> Double {
        let n = 16384
        let fft = RealFFT(size: n)
        var mags = [Float](repeating: 0, count: n / 2)
        fft.magnitudes(x, offset: start, into: &mags)
        let b0 = Int(lo / sr * Double(n)), b1 = min(n / 2, Int(hi / sr * Double(n)))
        return (b0..<b1).reduce(0) { $0 + Double(mags[$1] * mags[$1]) }
    }

    static func noise(_ seconds: Double) -> StereoBuffer {
        var rng = Synth.RNG(state: 3)
        let x = (0..<Int(seconds * sr)).map { _ in rng.next() * 0.3 }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    static func sine(_ hz: Double, _ seconds: Double, amp: Float = 0.5) -> StereoBuffer {
        let x = (0..<Int(seconds * sr)).map { Float(sin(2 * .pi * hz * Double($0) / sr)) * amp }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    /// A hit at the start of a bar of silence: 5 ms of tone (to measure the echo) or
    /// 50 ms of noise (to measure the reverb tail).
    static func burst(seconds: Double, noiseMs: Int = 0) -> StereoBuffer {
        var x = [Float](repeating: 0, count: Int(seconds * sr))
        if noiseMs > 0 {
            var rng = Synth.RNG(state: 9)
            for i in 0..<(noiseMs * 48) { x[i] = rng.next() * 0.5 }
        } else {
            for i in 0..<240 { x[i] = Float(sin(2 * .pi * 1000 * Double(i) / sr) * exp(-Double(i) / 60)) * 0.8 }
        }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    static func peakIndex(_ x: [Float], _ r: Range<Int>) -> (Int, Float) {
        var best = (r.lowerBound, Float(0))
        for i in r.clamped(to: 0..<x.count) where abs(x[i]) > best.1 { best = (i, abs(x[i])) }
        return best
    }

    public static func run() -> [CheckResult] {
        var out: [CheckResult] = []

        // Filter: white noise; at maximum, the highs must disappear.
        let n = noise(2)
        let dry = render(n, kind: .filter, amount: 0, seconds: 1.5).0
        let wet = render(n, kind: .filter, amount: 1, seconds: 1.5).0
        let cut = db(band(wet.left, from: 24000, lo: 2000, hi: 20000)) - db(band(dry.left, from: 24000, lo: 2000, hi: 20000))
        out.append(CheckResult("filter all the way up: highs", pass: cut < -25, value: cut, limit: "< -25 dB", "energy at 2-20 kHz compared with no filter"))
        let half = render(n, kind: .filter, amount: 0.5, seconds: 1.5).0
        let cutHalf = db(band(half.left, from: 24000, lo: 2000, hi: 20000)) - db(band(dry.left, from: 24000, lo: 2000, hi: 20000))
        out.append(CheckResult("filter halfway: in between", pass: cutHalf < -3 && cutHalf > cut, value: cutHalf,
                               limit: "between 0 and the full one", "gradual cutoff"))

        // Delay: one hit; the echo must fall at 3/4 of a beat (0.375 s at 120 BPM).
        let b = burst(seconds: 2)
        let (d, _) = render(b, kind: .delay, amount: 1, seconds: 1.5)
        let origin = peakIndex(d.left, 0..<4800)
        let echo = peakIndex(d.left, 12000..<24000)
        let echoMs = Double(echo.0 - origin.0) / sr * 1000
        out.append(CheckResult("delay: echo at 3/16", pass: abs(echoMs - 375) < 3 && echo.1 > origin.1 * 0.2, value: echoMs,
                               limit: "375 ± 3 ms, > 20% of the hit", "echo level \(String(format: "%.0f", echo.1 / origin.1 * 100))%"))
        let rEcho = peakIndex(d.right, 30000..<42000)
        out.append(CheckResult("delay: bounce to the right", pass: rEcho.1 > origin.1 * 0.1, value: Double(rEcho.0 - origin.0) / sr * 1000,
                               limit: "≈ 750 ms", "second echo in the right channel"))

        // Reverb: 50 ms of noise; must leave a tail, and the tail must die away.
        let nb = burst(seconds: 3, noiseMs: 50)
        let (rv, _) = render(nb, kind: .reverb, amount: 1, seconds: 2)
        let (rd, _) = render(nb, kind: .reverb, amount: 0, seconds: 2)
        let hit = db(rms(rd.left, 0..<2400))
        let tailEarly = db(rms(rv.left, 16800..<40800)) - hit, tailLate = db(rms(rv.left, 64800..<88800)) - hit
        let tailDry = db(rms(rd.left, 16800..<40800)) - hit
        out.append(CheckResult("reverb: leaves a tail", pass: tailEarly > -40, value: tailEarly,
                               limit: "> -40 dB from the hit", "0.3 to 0.8 s after the hit (without reverb: \(Int(tailDry)) dB)"))
        out.append(CheckResult("reverb: the tail dies away", pass: tailLate < tailEarly - 6 && tailLate > -90, value: tailLate - tailEarly,
                               limit: "< -6 dB", "1.3-1.8 s compared with 0.3-0.8 s"))

        // Distortion: a 220 Hz sine; at maximum the third harmonic must appear.
        let s = sine(220, 2)
        let sd = render(s, kind: .distortion, amount: 0, seconds: 1.5).0
        let sw = render(s, kind: .distortion, amount: 1, seconds: 1.5).0
        let h3Dry = db(band(sd.left, from: 24000, lo: 640, hi: 680)) - db(band(sd.left, from: 24000, lo: 200, hi: 240))
        let h3Wet = db(band(sw.left, from: 24000, lo: 640, hi: 680)) - db(band(sw.left, from: 24000, lo: 200, hi: 240))
        out.append(CheckResult("distortion: harmonics", pass: h3Wet > -20 && h3Wet > h3Dry + 30, value: h3Wet,
                               limit: "3rd harmonic > -20 dB", "without distortion: \(Int(h3Dry)) dB"))
        let levelChange = db(rms(sw.left, 24000..<72000)) - db(rms(sd.left, 24000..<72000))
        out.append(CheckResult("distortion: similar level", pass: abs(levelChange) < 6, value: levelChange, limit: "± 6 dB",
                               "the volume must not jump"))

        // Chorus: a 440 Hz sine; changes the waveform but not the level.
        let c = sine(440, 2)
        let cd = render(c, kind: .chorus, amount: 0, seconds: 1.5).0
        let cw = render(c, kind: .chorus, amount: 1, seconds: 1.5).0
        let diff = zip(cw.left[24000..<72000], cd.left[24000..<72000]).map { abs($0 - $1) }.max() ?? 0
        let chLevel = db(rms(cw.left, 24000..<72000)) - db(rms(cd.left, 24000..<72000))
        out.append(CheckResult("chorus: modulates", pass: diff > 0.05, value: Double(diff), limit: "> 0.05", "largest difference from the dry signal"))
        out.append(CheckResult("chorus: similar level", pass: abs(chLevel) < 4, value: chLevel, limit: "± 4 dB", ""))

        // HP filter: noise; at maximum, the low end must disappear.
        let hp = render(n, kind: .highpass, amount: 1, seconds: 1.5).0
        let lowCut = db(band(hp.left, from: 24000, lo: 30, hi: 300)) - db(band(dry.left, from: 24000, lo: 30, hi: 300))
        out.append(CheckResult("HP filter all the way up: lows", pass: lowCut < -20, value: lowCut, limit: "< -20 dB", "energy at 30-300 Hz"))

        // Tremolo: sine; the volume must pulse in eighth notes (4 times per second at 120 BPM).
        let tr = render(sine(440, 3), kind: .tremolo, amount: 1, seconds: 2).0
        let win = 480 // 10 ms
        let envs = stride(from: 24000, to: 72000, by: win).map { rms(tr.left, $0..<($0 + win)) }
        let depth = db((envs.min() ?? 0) / max(envs.max() ?? 1, 1e-9))
        out.append(CheckResult("tremolo: pulses", pass: depth < -14, value: depth, limit: "< -14 dB between trough and peak", ""))
        var peaks = 0
        for i in 1..<(envs.count - 1) where envs[i] > envs[i - 1] && envs[i] >= envs[i + 1] && envs[i] > (envs.max() ?? 0) * 0.9 { peaks += 1 }
        out.append(CheckResult("tremolo: on eighth notes", pass: (3...5).contains(peaks), value: Double(peaks), limit: "4 peaks per second", ""))

        // Autopan: sine; the sound must go from side to side.
        let ap = render(sine(440, 3), kind: .autopan, amount: 1, seconds: 2).0
        let sides = stride(from: 0, to: 96000 - 2400, by: 2400).map { db(rms(ap.left, $0..<($0 + 2400))) - db(rms(ap.right, $0..<($0 + 2400))) }
        let swing = (sides.max() ?? 0) - (sides.min() ?? 0)
        out.append(CheckResult("autopan: goes from side to side", pass: swing > 20, value: swing, limit: "> 20 dB of swing", "left-right difference"))

        // Gate: noise; in the silent sixteenth notes, silence.
        let gt = render(n, kind: .gate, amount: 1, seconds: 2).0
        let sixteenth = 6000 // 1/16 a 120 BPM
        let on = (0..<6).map { rms(gt.left, ($0 * 2 * sixteenth + 1500)..<($0 * 2 * sixteenth + 4500)) }.reduce(0, +)
        let off = (0..<6).map { rms(gt.left, (($0 * 2 + 1) * sixteenth + 1500)..<(($0 * 2 + 1) * sixteenth + 4500)) }.reduce(0, +)
        out.append(CheckResult("gate: chops into sixteenth notes", pass: db(off / max(on, 1e-9)) < -30, value: db(off / max(on, 1e-9)),
                               limit: "< -30 dB", "silent sixteenth notes compared with the ones that play"))

        // Bitcrusher: sine; dirt appears in the highs.
        let sClean = render(sine(440, 2), kind: .bitcrusher, amount: 0, seconds: 1.5).0
        let bc = render(sine(440, 2), kind: .bitcrusher, amount: 1, seconds: 1.5).0
        let dirt = db(band(bc.left, from: 24000, lo: 3000, hi: 20000)) - db(band(sClean.left, from: 24000, lo: 3000, hi: 20000))
        out.append(CheckResult("bitcrusher: adds dirt", pass: dirt > 30, value: dirt, limit: "> 30 dB more at 3-20 kHz", ""))

        // Compressor: drums; the peaks must get closer to the average (lower crest factor).
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        func crest(_ b: StereoBuffer) -> Double { db(Double(b.left[24000..<96000].map { abs($0) }.max() ?? 0)) - db(rms(b.left, 24000..<96000)) }
        let cDry = render(drums, kind: .compressor, amount: 0, seconds: 2).0
        let cWet = render(drums, kind: .compressor, amount: 1, seconds: 2).0
        let crestDrop = crest(cWet) - crest(cDry)
        out.append(CheckResult("compressor: squashes the peaks", pass: crestDrop < -3, value: crestDrop, limit: "< -3 dB of crest factor", ""))

        // Ring mod: 220 Hz sine; the fundamental must drop (it spreads into sidebands).
        let rm = render(sine(220, 2), kind: .ringmod, amount: 0.6, seconds: 1.5).0
        let fund = db(band(rm.left, from: 24000, lo: 200, hi: 240)) - db(band(sd.left, from: 24000, lo: 200, hi: 240))
        out.append(CheckResult("ring mod: moves the fundamental", pass: fund < -10, value: fund, limit: "< -10 dB at 220 Hz", ""))

        // Width: stereo with some side content; the side part must rise.
        var rng = Synth.RNG(state: 5)
        let stereo: StereoBuffer = {
            let base = sine(330, 2)
            var b = base
            for i in 0..<b.frames { let x = rng.next() * 0.1; b.left[i] += x; b.right[i] -= x }
            return b
        }()
        func sideDb(_ b: StereoBuffer) -> Double { db(rms(zip(b.left, b.right).map { ($0 - $1) * 0.5 }, 24000..<72000)) }
        let wDry = render(stereo, kind: .width, amount: 0, seconds: 1.5).0
        let wWet = render(stereo, kind: .width, amount: 1, seconds: 1.5).0
        out.append(CheckResult("width: more side signal", pass: sideDb(wWet) - sideDb(wDry) > 3, value: sideDb(wWet) - sideDb(wDry), limit: "> 3 dB", ""))

        // Phaser and flanger: change the sound without level jumps.
        for k in [EffectKind.phaser, .flanger] {
            let w = render(n, kind: k, amount: 1, seconds: 1.5).0
            let change = db(rms(zip(w.left, dry.left).map { $0 - $1 }, 24000..<72000)) - db(rms(dry.left, 24000..<72000))
            let lvl = db(rms(w.left, 24000..<72000)) - db(rms(dry.left, 24000..<72000))
            out.append(CheckResult("\(k.title): changes the sound", pass: change > -15 && abs(lvl) < 6, value: change,
                                   limit: "difference > -15 dB, level ± 6 dB", String(format: "level %+.1f dB", lvl)))
        }

        // All at maximum with noise: no NaN or runaway feedback.
        for k in EffectKind.selectable {
            let (o, _) = render(n, kind: k, amount: 1, seconds: 3)
            let lv = Checks.levels(o)
            out.append(CheckResult("\(k.title) all the way up: stable", pass: lv.nan == 0 && lv.peak <= 1.0, value: lv.peak,
                                   limit: "no NaN, peak ≤ 1", ""))
        }

        // Load: the 24 units active (8 tracks × reverb, delay and chorus).
        let (_, ms) = render(n, kind: .reverb, amount: 0.8, seconds: 10, allTracks: true)
        let load = ms / 10_000
        out.append(CheckResult("load with 24 active effects", pass: load < 0.2, value: load * 100, limit: "< 20% of real time",
                               String(format: "%.0f ms for 10 s of audio", ms)))
        out += stutterChecks()
        out += performChecks()
        out += groupChecks()
        out += ScratchTest.checks()
        return out
    }

    /// Stutter: with the finger on the pad, the track repeats the current sixteenth; on release,
    /// it returns exactly to where the loop would be had it not been touched.
    static func stutterChecks() -> [CheckResult] {
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        let clip = ClipBuffer(drums, isLoop: true, beats: 8, renderedBpm: 120, label: "stutter")
        func play(stutterFrom: Double?, until: Double?, seconds: Double, division: (at: Double, beats: Double)? = nil) -> [Float] {
            let m = Mixer(sampleRate: sr, bpm: 120)
            m.send(.setQuantum(0))
            m.send(.setMaster(gain: 1))
            m.send(.setVolume(track: 0, gain: 1))
            m.send(.launch(track: 0, slot: 0, clip: clip))
            var out = [Float](), l = [Float](repeating: 0, count: 480), r = l
            for b in 0..<Int(seconds * sr / 480) {
                let t = Double(b * 480) / sr
                if let s0 = stutterFrom, abs(t - s0) < 1e-9 { m.send(.perform(track: 0, clip: clip)) }
                if let s1 = until, abs(t - s1) < 1e-9 { m.send(.performOff(track: 0)) }
                if let d = division, abs(t - d.at) < 1e-9 { m.send(.setPerformDivision(d.beats)) }
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    m.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out += l
                while m.events.pop() != nil {}
                m.drainRetired()
            }
            return out
        }
        let normal = play(stutterFrom: nil, until: nil, seconds: 3)
        let st = play(stutterFrom: 1.01, until: 2.0, seconds: 3)
        func corr(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Double {
            var ab = 0.0, aa = 0.0, bb = 0.0
            for (x, y) in zip(a, b) { ab += Double(x * y); aa += Double(x * x); bb += Double(y * y) }
            return ab / ((aa * bb).squareRoot() + 1e-12)
        }
        // Sixteenth at 120 BPM = 0.125 s = 6000 samples: two consecutive passes must be identical.
        let L = Int(0.125 * sr), a = Int(1.3 * sr)
        let rep = corr(st[a..<(a + L)], st[(a + L)..<(a + 2 * L)])
        let normalRep = corr(normal[a..<(a + L)], normal[(a + L)..<(a + 2 * L)])
        let b = Int(2.1 * sr), e = Int(2.9 * sr)
        let back = corr(st[b..<e], normal[b..<e])
        var jump: Float = 0
        for i in (a + 1)..<(a + 4 * L) { jump = max(jump, abs(st[i] - st[i - 1])) }
        var normalJump: Float = 0
        for i in (a + 1)..<(a + 4 * L) { normalJump = max(normalJump, abs(normal[i] - normal[i - 1])) }
        // With the finger held, from 1/16 to 1/32: repeats the 32nd at once, no clicks on change.
        let ch = play(stutterFrom: 1.01, until: 2.5, seconds: 3, division: (1.5, 0.125))
        let L2 = Int(0.0625 * sr), a2 = Int(1.7 * sr)
        let rep2 = corr(ch[a2..<(a2 + L2)], ch[(a2 + L2)..<(a2 + 2 * L2)])
        var jump2: Float = 0
        for i in Int(1.45 * sr)..<Int(1.6 * sr) { jump2 = max(jump2, abs(ch[i] - ch[i - 1])) }
        return [
            CheckResult("stutter: change the division with the finger down", pass: rep2 > 0.99 && jump2 <= normalJump * 1.5 + 0.02,
                        value: rep2, limit: "> 0.99 and no clicks",
                        "from 1/16 to 1/32 halfway: two identical thirty-second passes; largest jump on the change \(String(format: "%.3f", jump2))"),
            CheckResult("stutter: repeats the sixteenth note", pass: rep > 0.99, value: rep, limit: "> 0.99",
                        "correlation between two passes in a row; without stutter, \(String(format: "%.2f", normalRep))"),
            CheckResult("stutter: no clicks at the cut", pass: jump <= normalJump * 1.5 + 0.02, value: Double(jump),
                        limit: "like the normal loop", "largest jump between samples; without stutter \(String(format: "%.3f", normalJump))"),
            CheckResult("stutter: on release it returns in time", pass: back > 0.999, value: back, limit: "> 0.999",
                        "same as if it had never been touched"),
        ]
    }

    /// The other STUTTER modes: each measured against the untouched loop. Synthetic drums
    /// of 2 bars at 120 BPM; the pad is pressed at 1 s (beat 2) and released at 3.2 s.
    static func performChecks() -> [CheckResult] {
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        let clip = ClipBuffer(drums, isLoop: true, beats: 8, renderedBpm: 120, label: "perform")
        func play(_ mode: PerformMode?, division: Double = 0.25) -> [Float] {
            let m = Mixer(sampleRate: sr, bpm: 120)
            m.send(.setQuantum(0))
            m.send(.setMaster(gain: 1))
            m.send(.setVolume(track: 0, gain: 1))
            m.send(.setPerformDivision(division))
            if let mode { m.send(.setPerformMode(mode)) }
            m.send(.launch(track: 0, slot: 0, clip: clip))
            var out = [Float](), l = [Float](repeating: 0, count: 480), r = l
            for b in 0..<Int(4.0 * sr / 480) {
                if mode != nil, b == 100 { m.send(.perform(track: 0, clip: clip)) }
                if mode != nil, b == 320 { m.send(.performOff(track: 0)) }
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    m.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out += l
                while m.events.pop() != nil {}
                m.drainRetired()
            }
            return out
        }
        func corr(_ a: [Float], _ b: [Float]) -> Double {
            var ab = 0.0, aa = 0.0, bb = 0.0
            for (x, y) in zip(a, b) { ab += Double(x * y); aa += Double(x * x); bb += Double(y * y) }
            if aa < 1e-9 && bb < 1e-9 { return 1 } // both silent: equal
            return ab / ((aa * bb).squareRoot() + 1e-12)
        }
        func rms(_ a: ArraySlice<Float>) -> Double { (a.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, a.count))).squareRoot() }
        func at(_ sec: Double) -> Int { Int((sec * sr).rounded()) }
        let normal = play(nil)
        var normalJump: Float = 0
        for i in at(1)..<at(3) { normalJump = max(normalJump, abs(normal[i] - normal[i - 1])) }
        func jump(_ x: [Float]) -> Float {
            var j: Float = 0
            for i in at(0.95)..<at(3.3) { j = max(j, abs(x[i] - x[i - 1])) }
            return j
        }
        var out: [CheckResult] = []
        let f0 = at(1)

        let rev = play(.reverse)
        let revOK = corr((at(1.05)..<at(1.45)).map { rev[$0] }, (at(1.05)..<at(1.45)).map { normal[2 * f0 - $0] })
        out.append(CheckResult("reverse: backwards from where it was", pass: revOK > 0.98, value: revOK, limit: "> 0.98",
                               "correlation with the loop read in reverse from the press"))

        let half = play(.halfTime)
        let halfOK = corr((0..<at(0.4)).map { half[f0 + 2 * $0] }, (0..<at(0.4)).map { normal[f0 + $0] })
        out.append(CheckResult("half-time: at half speed", pass: halfOK > 0.95, value: halfOK, limit: "> 0.95",
                               "each sample at twice the distance matches the normal loop"))

        let tape = play(.tapeStop)
        let tapeTail = 20 * log10(rms(tape[at(1.55)..<at(3.1)]) / (rms(normal[at(1.55)..<at(3.1)]) + 1e-12) + 1e-12)
        let tapeStart = rms(tape[at(1.0)..<at(1.15)]) / (rms(normal[at(1.0)..<at(1.15)]) + 1e-12)
        out.append(CheckResult("tape stop: slows down and stops", pass: tapeTail < -50 && tapeStart > 0.3, value: tapeTail,
                               limit: "< -50 dB after stopping", "stopped at 0.5 s (4 sixteenth notes); at the start it plays at \(Int(tapeStart * 100))%"))

        let gate = play(.gate)
        var onE = 0.0, offE = 0.0
        for w in 0..<8 {
            let base = 1.25 + Double(w) * 0.25
            onE += rms(gate[at(base + 0.01)..<at(base + 0.115)])
            offE += rms(gate[at(base + 0.135)..<at(base + 0.24)])
        }
        let gateDb = 20 * log10(offE / (onE + 1e-12) + 1e-12)
        out.append(CheckResult("gate: one sixteenth note plays, the next one doesn't", pass: gateDb < -40, value: gateDb, limit: "< -40 dB",
                               "level of the gaps compared with what plays"))

        // Reorder: 16 slices of 0.125 s per 2 s bar.
        let slice = 0.125
        // A slice without its 6 ms at each edge. Always the same length: with noise (hi-hat), one
        // sample of offset already decorrelates.
        func sl(_ x: [Float], _ sec: Double) -> [Float] {
            let a = at(sec) + 288
            return (a..<(a + at(slice) - 576)).map { x[$0] }
        }
        let back = play(.backwards)
        let backOK = corr(sl(back, 10 * slice), sl(normal, 5 * slice))
        out.append(CheckResult("reorder backwards: slice 11 is slice 6", pass: backOK > 0.99, value: backOK, limit: "> 0.99",
                               "in a bar of 16 sixteenth notes, number k sounds like 15-k"))
        let pat = play(.pattern1134)
        let patOK = (0..<4).map { corr(sl(pat, 2.5 + Double($0) * slice), sl(normal, 2.0 + Double($0) * slice)) }.min() ?? 0
        out.append(CheckResult("reorder 1-1-3-4: the second quarter repeats the first", pass: patOK > 0.99, value: patOK,
                               limit: "> 0.99", "bar 2: slices 5-8 sound like 1-4"))
        let srev = play(.sliceReverse)
        let a = at(1.25 + 0.006), b = at(1.25 + slice - 0.006), sA = at(1.25), sB = at(1.25 + slice)
        let srevOK = corr((a..<b).map { srev[$0] }, (a..<b).map { normal[sA + sB - $0] })
        out.append(CheckResult("reorder with each slice reversed", pass: srevOK > 0.98, value: srevOK, limit: "> 0.98",
                               "the slice plays reversed in its place"))
        let shuf = play(.shuffle)
        let shufSame = corr((at(2.0)..<at(3.0)).map { shuf[$0] }, (at(2.0)..<at(3.0)).map { normal[$0] })
        let shufLevel = rms(shuf[at(2.0)..<at(3.0)]) / (rms(normal[at(2.0)..<at(3.0)]) + 1e-12)
        out.append(CheckResult("random reorder: another order, same material", pass: shufSame < 0.9 && shufLevel > 0.5 && shufLevel < 2,
                               value: shufSame, limit: "< 0.9 similarity and similar level", "level \(String(format: "%.2f", shufLevel)) of normal"))

        let worst = [rev, half, tape, gate, back, pat, srev, shuf].map(jump).max() ?? 0
        out.append(CheckResult("STUTTER modes without clicks", pass: worst <= normalJump * 1.5 + 0.02, value: Double(worst),
                               limit: "like the normal loop", "largest jump between samples; normal \(String(format: "%.3f", normalJump))"))
        let backAfter = corr((at(3.3)..<at(3.9)).map { rev[$0] }, (at(3.3)..<at(3.9)).map { normal[$0] })
        out.append(CheckResult("on release, it returns in time (reverse)", pass: backAfter > 0.999, value: backAfter, limit: "> 0.999",
                               "same as if it had never been touched"))
        return out
    }
}
