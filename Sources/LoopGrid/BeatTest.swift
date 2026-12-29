import Foundation
import LoopGridCore

/// `LoopGrid beat-test [--out DIR] [--only NOMBRE] [--quick]`: FOLLOW offline, no mic.
///
/// The room is simulated: the outside music (synthetic or drum loops from the library, with
/// tempo changes, rubato, silence and bar noise), what comes out of LoopGrid (the real `Mixer`,
/// with its commands) reaching the mic with delay, and the times as the iPad would give them
/// (output latency 20 ms, input 12 ms). The detector and the lock are the app's.
///
/// Measures: tempo error (BPM), detector phase error (ms), time to lock, hit rate
/// for the “one” and, with the lock, the phase error of what plays against the outside music
/// (what someone in the room would hear) and its drift after 2 minutes.
enum BeatTest {
    static let sr = 48000.0
    static let outLat = 0.020
    static let inLat = 0.012
    static var roundTrip: Double { outLat + inLat }
    static let block = 256
    static let t0 = 1000.0 // machine time at start (s)

    // MARK: - Deterministic noise

    struct RNG {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
        mutating func bipolar() -> Float { Float(uniform() * 2 - 1) }
    }

    /// Band-pass filter (RBJ), one sample at a time.
    struct Biquad {
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(bandpass f: Double, q: Double, sr: Double) {
            let w = 2 * Double.pi * f / sr, al = sin(w) / (2 * q), a0 = 1 + al
            b0 = al / a0; b1 = 0; b2 = -al / a0; a1 = -2 * cos(w) / a0; a2 = (1 - al) / a0
        }
        init(highpass f: Double, sr: Double) {
            let w = 2 * Double.pi * f / sr, al = sin(w) / (2 * 0.707), a0 = 1 + al, c = cos(w)
            b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; b2 = (1 + c) / 2 / a0; a1 = -2 * c / a0; a2 = (1 - al) / a0
        }
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }

    /// Bar noise: pink background, six voices talking (band noise with syllables) and glasses.
    struct BarNoise {
        var rng = RNG(s: 77)
        var pink = [Double](repeating: 0, count: 7)
        var talkers: [(bp: Biquad, rate: Double, phase: Double, pauseUntil: Double)] = []
        var clink = (amp: 0.0, freq: 4000.0, ph: 0.0)
        init() {
            var r = RNG(s: 5)
            for _ in 0..<6 {
                talkers.append((Biquad(bandpass: 300 + r.uniform() * 1700, q: 0.8, sr: BeatTest.sr), 3 + r.uniform() * 2.5,
                                r.uniform() * 6.28, 0))
            }
        }
        /// RMS level of the noise as it comes out (measured once, 10 s).
        static let rms: Double = {
            var n = BarNoise(), s = 0.0
            let count = Int(10 * BeatTest.sr)
            for i in 0..<count { let v = Double(n.sample(Double(i) / BeatTest.sr)); s += v * v }
            return (s / Double(count)).squareRoot()
        }()

        mutating func sample(_ t: Double) -> Float {
            let w = Double(rng.bipolar())
            pink[0] = 0.99886 * pink[0] + w * 0.0555179; pink[1] = 0.99332 * pink[1] + w * 0.0750759
            pink[2] = 0.96900 * pink[2] + w * 0.1538520; pink[3] = 0.86650 * pink[3] + w * 0.3104856
            pink[4] = 0.55000 * pink[4] + w * 0.5329522; pink[5] = -0.7616 * pink[5] - w * 0.0168980
            let p = (pink[0] + pink[1] + pink[2] + pink[3] + pink[4] + pink[5] + pink[6] + w * 0.5362) * 0.11
            pink[6] = w * 0.115926
            var talk = 0.0
            for i in talkers.indices {
                let n = talkers[i].bp.run(Double(rng.bipolar()))
                if t < talkers[i].pauseUntil { continue }
                let env = max(0, sin(2 * .pi * talkers[i].rate * t + talkers[i].phase))
                talk += n * env * env * 3
                if rng.uniform() < 0.3 / BeatTest.sr { talkers[i].pauseUntil = t + 0.3 + rng.uniform() }
            }
            if rng.uniform() < 0.6 / BeatTest.sr { clink = (0.25 + 0.3 * rng.uniform(), 2500 + 3500 * rng.uniform(), 0) }
            clink.ph += 2 * .pi * clink.freq / BeatTest.sr
            let c = clink.amp * sin(clink.ph)
            clink.amp *= exp(-1 / (0.06 * BeatTest.sr))
            return Float(0.5 * p + 0.5 * talk + c)
        }
    }

    // MARK: - Outside music

    /// A loop playing at variable speed (tempo = native · rate(t)), with its level, noting down
    /// the time (room time) of each beat.
    final class ExtSource {
        let loop: [Float]
        let loopBeats: Double
        let nativeBpm: Double
        let rate: (Double) -> Double
        let gain: (Double) -> Double
        let start: Double
        private var apos = 0.0
        private(set) var beats: [(time: Double, index: Int)] = []

        init(loop: [Float], beats: Double, start: Double, rate: @escaping (Double) -> Double, gain: @escaping (Double) -> Double) {
            self.loop = loop
            loopBeats = beats
            nativeBpm = 60 * beats * BeatTest.sr / Double(loop.count)
            self.start = start
            self.rate = rate
            self.gain = gain
        }

        var spb: Double { Double(loop.count) / loopBeats }
        func bpm(at t: Double) -> Double { nativeBpm * rate(t) }

        /// Adds to `out` what plays between `t` and `t + n/sr` (room times).
        func add(_ out: inout [Float], _ n: Int, t: Double) {
            for i in 0..<n {
                let ti = t + Double(i) / BeatTest.sr
                guard ti >= start else { continue }
                if apos == 0 { beats.append((ti, 0)) }
                let g = gain(ti)
                let p = apos.truncatingRemainder(dividingBy: Double(loop.count))
                let i0 = Int(p), f = Float(p - Double(i0))
                let a = loop[i0], b = loop[(i0 + 1) % loop.count]
                out[i] += Float(g) * (a + (b - a) * f)
                let r = rate(ti)
                let before = Int(apos / spb)
                apos += r
                let after = Int(apos / spb)
                if after > before {
                    let frac = (apos - Double(after) * spb) / r
                    beats.append((ti + 1 / BeatTest.sr - frac / BeatTest.sr, after))
                }
            }
        }
    }

    /// A synthetic bar: kick on 1 and 3 (and on the “and” of 3), snare on 2 and 4, eighth-note hats.
    static func synthBar(bpm: Double) -> [Float] {
        let spb = Int(sr * 60 / bpm)
        var out = [Float](repeating: 0, count: spb * 4)
        var rng = RNG(s: 11)
        func kick(_ at: Int, _ v: Float) {
            var ph = 0.0
            for i in 0..<Int(0.25 * sr) where at + i < out.count {
                let t = Double(i) / sr
                ph += 2 * .pi * (50 + 90 * exp(-t / 0.04)) / sr
                out[at + i] += v * Float(sin(ph) * exp(-t / 0.12))
            }
        }
        func snare(_ at: Int) {
            var bp = Biquad(bandpass: 1800, q: 0.7, sr: sr)
            for i in 0..<Int(0.18 * sr) where at + i < out.count {
                let t = Double(i) / sr
                out[at + i] += Float(0.5 * bp.run(Double(rng.bipolar())) * exp(-t / 0.05) + 0.25 * sin(2 * .pi * 190 * t) * exp(-t / 0.04))
            }
        }
        func hat(_ at: Int, _ v: Float) {
            var hp = Biquad(highpass: 7000, sr: sr)
            for i in 0..<Int(0.04 * sr) where at + i < out.count {
                out[at + i] += v * Float(hp.run(Double(rng.bipolar())) * exp(-Double(i) / sr / 0.012))
            }
        }
        kick(0, 0.9); kick(2 * spb, 0.85); kick(2 * spb + spb / 2, 0.6)
        snare(spb); snare(3 * spb)
        for e in 0..<8 { hat(e * spb / 2, e % 2 == 0 ? 0.25 : 0.15) }
        return out
    }

    static func normalize(_ x: [Float], rmsDb: Double) -> [Float] {
        var s = 0.0
        for v in x { s += Double(v * v) }
        let rms = (s / Double(max(1, x.count))).squareRoot()
        let g = Float(pow(10, rmsDb / 20) / max(rms, 1e-9))
        return x.map { $0 * g }
    }

    static let songs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/LoopGrid/Canciones")

    /// A loop from the library (read only): mono at 48 kHz and its beat count (from the “Nc” in the name).
    static func libraryLoop(_ folder: String, _ name: String) -> (mono: [Float], beats: Double)? {
        let url = songs.appendingPathComponent(folder).appendingPathComponent(name)
        guard let buf = try? AudioIO.load(url: url, targetRate: sr) else { return nil }
        let bars = name.range(of: #" (\d+)c\.wav"#, options: .regularExpression)
            .flatMap { Int(name[$0].filter(\.isNumber)) } ?? 1
        return (buf.mono, Double(bars * 4))
    }

    // MARK: - Scenarios

    struct Scenario {
        var name: String
        var detail: String
        var duration: Double
        var ext: ExtSource
        var noiseDb: Double? = nil
        /// LoopGrid: its loop, level at the mic, when it starts, if it starts aligned and its session tempo.
        var selfLoop: (mono: [Float], beats: Double)? = nil
        var selfGain: Double = 0.7
        var selfStart: Double = 0
        var alignedStart = false
        var sessionBpm: Double = 120
        var follow: BeatFollower.Mode = .off
        /// When the outside music goes quiet (to measure whether it is given up as lost).
        var extStops: Double? = nil
        /// When the music changes (to measure the re-lock).
        var changeAt: Double? = nil
        /// Hard: only tempo counts (phase is given, but not required).
        var hard = false
        /// Wrong initial latency value (s), to see if the echo corrects it.
        var roundTripPrior: Double = BeatTest.roundTrip
    }

    struct Result: Encodable {
        var name: String
        var detail: String
        var trueBpm: Double
        var lockSeconds: Double?
        var relockSeconds: Double?
        var bpmErrorMedian: Double?
        var bpmErrorP90: Double?
        var phaseErrorMedianMs: Double?
        var phaseErrorP90Ms: Double?
        var downbeatOk: Double?
        var downbeatHalfOk: Double?
        var lostAfterStopSeconds: Double?
        var bpmHeld: Double?
        var followedSelf: Bool?
        var roundTripMs: Double?
        var echoMeasured: Bool?
        var loopLockSeconds: Double?
        var loopErrorMeanMs: Double?
        var loopErrorAbsMeanMs: Double?
        var loopErrorP90Ms: Double?
        var loopDriftMs: Double?
        var firstBeatErrorMs: Double?
        var maxNudgePct: Double?
        var finalBpm: Double?
        /// 1 = at the outside tempo; 2 or 0.5 = double or half (the most common).
        var octave: Double?
        /// Median tempo error (double or half count) in the last 15 s, ignoring phase.
        var tempoOnlyBpmError: Double?
        /// Median phase error in the last 15 s (signed), locked or not.
        var rawPhaseMs: Double?
    }

    static func median(_ x: [Double]) -> Double? {
        guard !x.isEmpty else { return nil }
        let s = x.sorted()
        return s[s.count / 2]
    }

    static func p90(_ x: [Double]) -> Double? {
        guard !x.isEmpty else { return nil }
        let s = x.sorted()
        return s[min(s.count - 1, Int(Double(s.count) * 0.9))]
    }

    // MARK: - Simulation

    static var debug = false

    static func simulate(_ sc: Scenario, wavOut: URL?) -> Result {
        let mixer = Mixer(sampleRate: sr, bpm: sc.sessionBpm)
        var sessionBpm = sc.sessionBpm
        mixer.send(.setTempo(sessionBpm))
        mixer.send(.setQuantum(4))
        var p = LiveBeatTracker.Params()
        p.roundTrip = sc.roundTripPrior
        let tracker = LiveBeatTracker(micRate: sr, outputRate: sr, params: p)
        tracker.preferredBpm = sessionBpm
        let follower = BeatFollower(mixer: mixer, sessionBpm: { sessionBpm }, setSessionBpm: { v in
            sessionBpm = (v * 100).rounded() / 100
            mixer.send(.setTempo(sessionBpm))
        })
        follower.mode = sc.follow
        var noise = BarNoise()
        let noiseGain = sc.noiseDb.map { Float(pow(10, $0 / 20) / BarNoise.rms) } ?? 0

        let total = Int(sc.duration * sr)
        let delay = Int((roundTrip * sr).rounded())
        var outHist = [Float](repeating: 0, count: total + block)
        var micAll: [Float] = wavOut != nil ? [Float](repeating: 0, count: total + block) : []
        let L = UnsafeMutablePointer<Float>.allocate(capacity: block), R = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer { L.deallocate(); R.deallocate() }
        var mono = [Float](repeating: 0, count: block)
        var micBlock = [Float](repeating: 0, count: block)
        let feedEvery = 4 // blocks of 256 → ~21 ms, like the analysis thread

        var pendingOut: [Float] = [], pendingMic: [Float] = []
        var pendingHost = 0.0
        var launched = false
        var ourBeats: [Double] = [] // room times of our beats
        var prevBeat: Double?
        var samples: [(t: Double, s: LiveBeatTracker.State, st: BeatFollower.Status)] = []
        var maxNudge = 0.0
        let selfClip = sc.selfLoop.map { l -> ClipBuffer in
            let st = StereoBuffer(left: l.mono, right: l.mono, sampleRate: sr)
            return ClipBuffer(st, isLoop: true, beats: l.beats, renderedBpm: 60 * l.beats * sr / Double(l.mono.count), label: "LoopGrid")
        }

        var k = 0
        var blockIndex = 0
        while k < total {
            let host = t0 + Double(k) / sr
            // LoopGrid: launch (aligned with outside if required).
            if let clip = selfClip, !launched, host - t0 >= sc.selfStart {
                if sc.alignedStart {
                    if follower.startAligned(tracker.state, now: host) || host - t0 > sc.selfStart + 20 {
                        mixer.send(.launch(track: 0, slot: 0, clip: clip))
                        launched = true
                    }
                } else {
                    mixer.send(.launch(track: 0, slot: 0, clip: clip))
                    launched = true
                }
            }
            mixer.render(frames: block, left: L, right: R, hostTime: HostTime.ticks(host))
            while mixer.events.pop() != nil {}
            mixer.drainRetired()
            let c = mixer.clock.snapshot()
            if c.playing {
                // Whole beats this block has crossed, in room time (out + output latency).
                let endBeat = c.beat
                if let pb = prevBeat, pb.rounded(.down) < endBeat.rounded(.down), endBeat - pb < 1 {
                    let b = endBeat.rounded(.down)
                    let th = c.host - (endBeat - b) * 60 / c.bpm
                    ourBeats.append(th + outLat)
                }
                prevBeat = endBeat
            } else { prevBeat = nil }
            for i in 0..<block {
                mono[i] = 0.5 * (L[i] + R[i])
                outHist[k + i] = mono[i]
            }
            // The mic: outside (in the room, mic time − input) + LoopGrid with its delay + noise.
            for i in 0..<block { micBlock[i] = 0 }
            sc.ext.add(&micBlock, block, t: host - inLat - t0)
            for i in 0..<block {
                let j = k + i - delay
                var v = micBlock[i]
                if j >= 0 { v += Float(sc.selfGain) * outHist[j] }
                if noiseGain > 0 { v += noiseGain * noise.sample(Double(k + i) / sr) }
                micBlock[i] = v
                if !micAll.isEmpty { micAll[k + i] = v }
            }
            if pendingOut.isEmpty { pendingHost = host }
            pendingOut += mono
            pendingMic += micBlock
            blockIndex += 1
            if blockIndex % feedEvery == 0 {
                pendingOut.withUnsafeBufferPointer { tracker.feedOutput($0.baseAddress!, $0.count, host: pendingHost) }
                pendingMic.withUnsafeBufferPointer { tracker.feedMic($0.baseAddress!, $0.count, host: pendingHost) }
                pendingOut.removeAll(keepingCapacity: true)
                pendingMic.removeAll(keepingCapacity: true)
                let now = host + Double(block) / sr
                let st = follower.tick(tracker.state, now: now)
                maxNudge = max(maxNudge, abs(st.nudge - 1))
                samples.append((now - t0, tracker.state, st))
                if debug, samples.count % 48 == 0 {
                    let s = tracker.state
                    let room = s.beatTime - inLat - t0
                    let near = sc.ext.beats.min { abs($0.time - room) < abs($1.time - room) }
                    if sc.selfLoop != nil { print("    eco " + tracker.debugEcho) }
                    print(String(format: "    phase det %.1f ms (hit %d, db %d, dbconf %.2f)", ((room - (near?.time ?? 0)) * 1000), near?.index ?? -1, s.downbeat, s.downbeatConfidence))
                    print(String(format: "  t=%5.1f trk=%d bpm=%6.2f conf=%.2f tq=%.2f pq=%.2f sal=%.1f lvl=%5.1f share=%.2f self=%.2f rt=%.1f nudge=%.4f err=%.1f",
                                 now - t0, s.tracking ? 1 : 0, s.bpm, s.confidence, s.tempoConfidence, s.phaseConfidence, s.salience, s.levelDb,
                                 s.externalShare, s.selfCorrelation, s.roundTrip * 1000, st.nudge, st.phaseErrorMs))
                }
            }
            k += block
        }

        if let url = wavOut, !micAll.isEmpty {
            try? AudioIO.writeWAV(StereoBuffer(left: micAll, right: micAll, sampleRate: sr), to: url)
        }

        // MARK: Measurements
        let extBeats = sc.ext.beats // room times, relative to t0
        func extBeatsNear(_ t: Double) -> (time: Double, index: Int)? {
            var lo = 0, hi = extBeats.count - 1
            guard hi >= 0 else { return nil }
            while hi - lo > 1 { let m = (lo + hi) / 2; if extBeats[m].time < t { lo = m } else { hi = m } }
            return abs(extBeats[lo].time - t) < abs(extBeats[hi].time - t) ? extBeats[lo] : extBeats[hi]
        }
        let audible: (Double) -> Bool = { t in t >= sc.ext.start + 0.5 && sc.ext.gain(t) > 0.01 && (sc.extStops.map { t < $0 } ?? true) }
        var res = Result(name: sc.name, detail: sc.detail, trueBpm: (sc.ext.bpm(at: sc.ext.start + 1) * 100).rounded() / 100)

        // Detector: errors per instant.
        var octaves: [Double: Int] = [:]
        /// Distance to the outside grid (with half beats if it goes at double).
        func gridError(_ t: Double, _ near: (time: Double, index: Int), _ oct: Double) -> Double {
            var e = t - near.time
            if oct > 1.5, extBeats.count > 1 {
                let half = 30 / sc.ext.bpm(at: t)
                if abs(e - half) < abs(e) { e -= half } else if abs(e + half) < abs(e) { e += half }
            }
            return e
        }
        struct Point { var t: Double; var ok: Bool; var bpmErr: Double; var phaseMs: Double; var db: Bool; var dbHalf: Bool }
        var pts: [Point] = []
        for (t, s, _) in samples where audible(t) {
            guard s.tracking, s.bpm > 0 else { pts.append(Point(t: t, ok: false, bpmErr: .nan, phaseMs: .nan, db: false, dbHalf: false)); continue }
            // Real tempo: that of the last 4 outside beats (with rubato, that of each instant
            // wavers back and forth faster than anyone follows it).
            var tb = sc.ext.bpm(at: t)
            if let k = extBeats.lastIndex(where: { $0.time <= t - inLat }), k >= 4 {
                tb = 240 / (extBeats[k].time - extBeats[k - 4].time)
            }
            // Double or half count (it follows in the session's octave): measured in the detector's.
            let oct = BeatFollower.octave(tb, toward: s.bpm)
            octaves[oct, default: 0] += 1
            let bpmErr = s.bpm - tb * oct
            // The detector's hit (mic time) in room time.
            let room = s.beatTime - inLat - t0
            guard let near = extBeatsNear(room) else { continue }
            let ph = gridError(room, near, oct) * 1000
            let rel = ((s.beatIndex - s.downbeat) - near.index) % 4
            // Locked: enough confidence to act, tempo within 2 % (with rubato, the tempo of each
            // instant wavers) and hit within 30 ms.
            let ok = s.confidence >= 0.5 && abs(bpmErr) / tb < 0.02 && abs(ph) < 30
            pts.append(Point(t: t, ok: ok, bpmErr: bpmErr, phaseMs: ph, db: oct == 1 && (rel + 4) % 4 == 0,
                             dbHalf: oct == 1 && (rel + 4) % 2 == 0))
        }
        func lockTime(from: Double, until: Double) -> Double? {
            // First instant from which it follows well for at least 5 s in a row.
            var run: Double?
            for p in pts where p.t >= from && p.t < until {
                if p.ok { if run == nil { run = p.t }; if p.t - run! >= 5 { return run! - from } } else { run = nil }
            }
            return nil
        }
        let musicEnd = sc.changeAt ?? sc.extStops ?? sc.duration
        res.lockSeconds = lockTime(from: sc.ext.start, until: musicEnd)
        if let ch = sc.changeAt { res.relockSeconds = lockTime(from: ch, until: sc.extStops ?? sc.duration) }
        if let lock = res.lockSeconds {
            let after = pts.filter { $0.t >= sc.ext.start + lock && !$0.bpmErr.isNaN && $0.t < (sc.changeAt ?? .infinity) }
            res.bpmErrorMedian = median(after.map { abs($0.bpmErr) })
            res.bpmErrorP90 = p90(after.map { abs($0.bpmErr) })
            res.phaseErrorMedianMs = median(after.map { abs($0.phaseMs) })
            res.phaseErrorP90Ms = p90(after.map { abs($0.phaseMs) })
            res.downbeatOk = Double(after.filter(\.db).count) / Double(max(1, after.count))
            res.downbeatHalfOk = Double(after.filter(\.dbHalf).count) / Double(max(1, after.count))
        }
        let late = pts.filter { !$0.bpmErr.isNaN && $0.t > musicEnd - 15 && $0.t < musicEnd }
        res.tempoOnlyBpmError = median(late.map { abs($0.bpmErr) })
        res.rawPhaseMs = median(late.map(\.phaseMs))
        if let stop = sc.extStops {
            let firstLost = samples.first { $0.t >= stop && (!$0.s.tracking || $0.s.lost) }
            res.lostAfterStopSeconds = firstLost.map { $0.t - stop }
            res.bpmHeld = samples.last?.s.bpm
            // Did it start following LoopGrid? (tracking with high confidence ≥ 2 s after outside goes quiet)
            res.followedSelf = samples.contains { $0.t > stop + 6 && $0.s.tracking && $0.s.confidence >= 0.5 }
        }
        res.octave = octaves.max { $0.value < $1.value }?.key
        res.roundTripMs = samples.last.map { $0.s.roundTrip * 1000 }
        res.echoMeasured = samples.last?.s.echoMeasured
        res.maxNudgePct = sc.follow == .phase ? maxNudge * 100 : nil
        res.finalBpm = sessionBpm

        // Lock: our beats against the outside ones, in the room.
        if sc.follow == .phase, !ourBeats.isEmpty {
            var errs: [(t: Double, ms: Double)] = []
            let oct = BeatFollower.octave(sc.ext.bpm(at: sc.duration / 2), toward: sessionBpm)
            for ob in ourBeats {
                let t = ob - t0
                guard audible(t), let near = extBeatsNear(t) else { continue }
                errs.append((t, gridError(t, near, oct) * 1000))
            }
            if sc.alignedStart, let first = errs.first { res.firstBeatErrorMs = first.ms }
            // Locked: 8 beats in a row within 20 ms.
            var run = 0
            for (i, e) in errs.enumerated() {
                run = abs(e.ms) < 20 ? run + 1 : 0
                if run >= 8 { res.loopLockSeconds = errs[i - 7].t - max(sc.ext.start, sc.selfStart); break }
            }
            let tail = errs.filter { $0.t > (sc.extStops ?? sc.duration) - 30 && $0.t < (sc.extStops ?? sc.duration) }
            if !tail.isEmpty {
                res.loopErrorMeanMs = tail.map(\.ms).reduce(0, +) / Double(tail.count)
                res.loopErrorAbsMeanMs = tail.map { abs($0.ms) }.reduce(0, +) / Double(tail.count)
                res.loopErrorP90Ms = p90(tail.map { abs($0.ms) })
                // Drift after 2 minutes: mean error of the last 30 s minus that of the 30 s
                // following the lock.
                if let lock = res.loopLockSeconds {
                    let from = max(sc.ext.start, sc.selfStart) + lock
                    let early = errs.filter { $0.t >= from && $0.t < from + 30 }
                    if !early.isEmpty, let mean = res.loopErrorMeanMs {
                        res.loopDriftMs = mean - early.map(\.ms).reduce(0, +) / Double(early.count)
                    }
                }
            }
        }
        return res
    }

    // MARK: - List of tests

    static func scenarios(quick: Bool) -> [Scenario] {
        var out: [Scenario] = []
        let one = { (_: Double) in 1.0 }
        let bar120 = normalize(synthBar(bpm: 120), rmsDb: -20)
        out.append(Scenario(name: "synthetic-120", detail: "synthetic drums at 120, no noise", duration: 40,
                            ext: ExtSource(loop: bar120, beats: 4, start: 0.37, rate: one, gain: { _ in 1 })))
        out.append(Scenario(name: "synthetic-120-bar", detail: "the same with bar noise at −26 dBFS (SNR ≈ 6 dB)", duration: 40,
                            ext: ExtSource(loop: bar120, beats: 4, start: 0.37, rate: one, gain: { _ in 1 }), noiseDb: -26))
        let bar97 = normalize(synthBar(bpm: 97.3), rmsDb: -20)
        out.append(Scenario(name: "rubato-97", detail: "97.3 BPM with ±1% rubato (8 s sway) and bar noise", duration: 60,
                            ext: ExtSource(loop: bar97, beats: 4, start: 0.2, rate: { 1 + 0.01 * sin(2 * .pi * $0 / 8) }, gain: { _ in 1 }),
                            noiseDb: -30))
        let bar124 = normalize(synthBar(bpm: 124), rmsDb: -20)
        out.append(Scenario(name: "change-124-132", detail: "124 BPM and after 40 s it jumps to 132 (another song)", duration: 80,
                            ext: ExtSource(loop: bar124, beats: 4, start: 0.1, rate: { $0 < 40 ? 1 : 132.0 / 124 }, gain: { _ in 1 }),
                            noiseDb: -32, changeAt: 40))
        out.append(Scenario(name: "silence", detail: "120 BPM for 30 s and then silence with bar noise", duration: 45,
                            ext: ExtSource(loop: bar120, beats: 4, start: 0.3, rate: one, gain: { $0 < 30 ? 1 : 0 }),
                            noiseDb: -34, extStops: 30))

        // Real loops + bar noise (SNR ≈ 6 dB). The “hard” ones (very syncopated solo drums or with
        // triplets) get the tempo right but lock phase off the beat: only tempo is measured.
        let real: [(String, [String], String, Bool)] = [
            ("song-a_v1", ["song-a Batería 1 127 bpm 4c.wav", "song-a Bajo 1 127 bpm B 4c.wav"], "drums and bass from a song, 127 BPM", false),
            ("song-b_v1", ["song-b Batería 1 109 bpm 2c.wav"], "breakbeat 109 BPM", false),
            ("night-drive_v1", ["night-drive Batería 1 77 bpm 1c.wav"], "77 BPM with the session at 120 (double or half?)", false),
            ("song-c_v1", ["song-c Batería 1 132 bpm 4c.wav"], "132 BPM", false),
            ("song-d_v1", ["song-d Batería 1 118 bpm 4c.wav"], "118 BPM with triplets (hard)", true),
            ("song-e_v1", ["song-e Batería 1 127 bpm 2c.wav"], "127 BPM big beat (hard)", true),
        ]
        for (folder, files, detail, hard) in real {
            let parts = files.compactMap { libraryLoop(folder, $0) }
            guard parts.count == files.count, let first = parts.first else { print("(\(folder) is missing: skipped)"); continue }
            var mix = first.mono
            for p in parts.dropFirst() where p.mono.count == mix.count { for i in mix.indices { mix[i] += p.mono[i] } }
            var sc = Scenario(name: "real-" + folder.replacingOccurrences(of: "_v1", with: ""), detail: "real loop: \(detail) + bar noise",
                              duration: 40,
                              ext: ExtSource(loop: normalize(mix, rmsDb: -20), beats: first.beats, start: 0.41, rate: one, gain: { _ in 1 }),
                              noiseDb: -26)
            sc.hard = hard
            out.append(sc)
        }
        // LoopGrid playing loud at another tempo while listening to outside music; then outside stops.
        if let ext = libraryLoop("song-c_v1", "song-c Batería 1 132 bpm 4c.wav"),
           let mine = libraryLoop("night-drive-b_v1", "night-drive-b Batería 1 125 bpm 2c.wav") {
            out.append(Scenario(name: "own-output", detail: "outside 132; LoopGrid at 125, louder than outside in the mic (+6 dB); after 45 s the outside goes silent",
                                duration: 70,
                                ext: ExtSource(loop: normalize(ext.mono, rmsDb: -22), beats: ext.beats, start: 0.5, rate: one, gain: { $0 < 45 ? 1 : 0 }),
                                noiseDb: -34, selfLoop: (normalize(mine.mono, rmsDb: -16), mine.beats), selfGain: 1.0, selfStart: 0,
                                sessionBpm: 125, follow: .off, extStops: 45))
        }
        // The 2-minute lock: LoopGrid already playing at 120 with any phase; outside at 127.
        if let ext = libraryLoop("song-a_v1", "song-a Batería 1 127 bpm 4c.wav"),
           let bass = libraryLoop("song-a_v1", "song-a Bajo 1 127 bpm B 4c.wav"),
           let mine = libraryLoop("song-d_v1", "song-d Bajo 1 118 bpm 4c.wav") ?? libraryLoop("song-d_v1", "song-d Batería 2 118 bpm 4c.wav") {
            out.append(Scenario(name: "coupling-2min", detail: "LoopGrid plays at 120 with any phase; outside, drums and bass at 127 + noise; FOLLOW tempo and phase for 130 s; assumed latency 10 ms short",
                                duration: quick ? 70 : 130,
                                ext: ExtSource(loop: normalize(zip(ext.mono, bass.mono).map { $0 + $1 }, rmsDb: -20), beats: ext.beats, start: 1.7,
                                               rate: one, gain: { _ in 1 }),
                                noiseDb: -30, selfLoop: (normalize(mine.mono, rmsDb: -20), mine.beats), selfGain: 0.8, selfStart: 0.9,
                                sessionBpm: 120, follow: .phase, roundTripPrior: roundTrip - 0.010))
        }
        // Aligned start: LoopGrid stopped; launched at 8 s, it must come in on the outside “one”.
        let bar126 = normalize(synthBar(bpm: 126.4), rmsDb: -20)
        if let mine = libraryLoop("night-drive-b_v1", "night-drive-b Batería 1 125 bpm 2c.wav") {
            out.append(Scenario(name: "aligned-start", detail: "outside 126.4 with ±1% rubato; LoopGrid stopped, launched after 8 s (comes in on the “one”)",
                                duration: quick ? 60 : 125,
                                ext: ExtSource(loop: bar126, beats: 4, start: 0.63, rate: { 1 + 0.01 * sin(2 * .pi * $0 / 11) }, gain: { _ in 1 }),
                                noiseDb: -30, selfLoop: (normalize(mine.mono, rmsDb: -20), mine.beats), selfGain: 0.8, selfStart: 8,
                                alignedStart: true, sessionBpm: 125, follow: .phase))
        }
        return out
    }

    /// `--survey`: all the «Batería 1» of the library, 30 s each with bar noise.
    static func survey() -> Int32 {
        let fm = FileManager.default
        let folders = ((try? fm.contentsOfDirectory(atPath: songs.path)) ?? []).sorted()
        var rows: [(String, Double, Result)] = []
        for folder in folders {
            guard let file = ((try? fm.contentsOfDirectory(atPath: songs.appendingPathComponent(folder).path)) ?? [])
                .first(where: { $0.contains("Batería 1 ") && $0.hasSuffix(".wav") }),
                let l = libraryLoop(folder, file) else { continue }
            let sc = Scenario(name: folder, detail: file, duration: 30,
                              ext: ExtSource(loop: normalize(l.mono, rmsDb: -20), beats: l.beats, start: 0.41, rate: { _ in 1 }, gain: { _ in 1 }),
                              noiseDb: -26)
            let r = simulate(sc, wavOut: nil)
            rows.append((folder, sc.ext.nativeBpm, r))
            print(String(format: "%-48@ %6.1f BPM  oct %@  locks %@ s  tempo ±%@  phase %@ ms  tempo-only ±%@  raw-phase %@ ms",
                         folder as NSString, sc.ext.nativeBpm, fmt(r.octave, 1) as NSString, fmt(r.lockSeconds, 1) as NSString,
                         fmt(r.bpmErrorMedian) as NSString, fmt(r.phaseErrorMedianMs, 1) as NSString,
                         fmt(r.tempoOnlyBpmError) as NSString, fmt(r.rawPhaseMs, 0) as NSString))
        }
        let n = Double(rows.count)
        let locked = rows.filter { ($0.2.lockSeconds ?? 99) < 10 }.count
        let tempoOk = rows.filter { ($0.2.tempoOnlyBpmError ?? 99) < 0.5 }.count
        let half = rows.filter { r in r.2.rawPhaseMs.map { abs(abs($0) - 30000 / r.1) < 40 } ?? false }.count
        print(String(format: "\n%d loops: tempo right (±0.5 BPM, double or half included) %d (%.0f %%) · phase locked in < 10 s %d (%.0f %%) · on the offbeat (half a beat) %d",
                     rows.count, tempoOk, 100 * Double(tempoOk) / n, locked, 100 * Double(locked) / n, half))
        return 0
    }

    static func fmt(_ v: Double?, _ d: Int = 2) -> String { v.map { String(format: "%.\(d)f", $0) } ?? "—" }

    static func run(_ args: [String]) -> Int32 {
        let out = CLI.option(args, "--out").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("beat-test-\(CLI.stamp())")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        if args.contains("--survey") { return survey() }
        let only = CLI.option(args, "--only")
        let wav = args.contains("--wav")
        debug = args.contains("--debug")
        var results: [Result] = []
        var checks: [CheckResult] = []
        for sc in scenarios(quick: args.contains("--quick")) where only == nil || sc.name.contains(only!) {
            let t = Date()
            let r = simulate(sc, wavOut: wav ? out.appendingPathComponent("\(sc.name)-micro.wav") : nil)
            results.append(r)
            print("""
            ── \(r.name): \(r.detail)  [\(String(format: "%.1f", Date().timeIntervalSince(t))) s of computing]
               true tempo \(fmt(r.trueBpm))\(r.octave.map { $0 == 1 ? "" : " (followed at \($0 > 1 ? "double" : "half"))" } ?? "") · locks in \(fmt(r.lockSeconds, 1)) s\(r.relockSeconds != nil || sc.changeAt != nil ? " · locks again after the change in \(fmt(r.relockSeconds, 1)) s" : "")
               tempo error |median| \(fmt(r.bpmErrorMedian)) BPM (p90 \(fmt(r.bpmErrorP90))) · phase error |median| \(fmt(r.phaseErrorMedianMs, 1)) ms (p90 \(fmt(r.phaseErrorP90Ms, 1)))
               “one” right \(fmt(r.downbeatOk.map { $0 * 100 }, 0))% (half a bar off \(fmt(r.downbeatHalfOk.map { $0 * 100 }, 0))%) · round trip \(fmt(r.roundTripMs, 1)) ms (true \(fmt(roundTrip * 1000, 1)), measured: \(r.echoMeasured == true ? "yes" : "no"))
            """)
            if sc.extStops != nil {
                print("   outside goes silent: lost in \(fmt(r.lostAfterStopSeconds, 1)) s · tempo held \(fmt(r.bpmHeld)) · followed itself: \(r.followedSelf == true ? "YES" : "no")")
            }
            if sc.follow == .phase {
                print("   coupling: locks in \(fmt(r.loopLockSeconds, 1)) s · last 30 s: mean error \(fmt(r.loopErrorMeanMs, 1)) ms, |mean| \(fmt(r.loopErrorAbsMeanMs, 1)) ms, p90 \(fmt(r.loopErrorP90Ms, 1)) ms · drift \(fmt(r.loopDriftMs, 1)) ms · max. nudge \(fmt(r.maxNudgePct, 2))% · session \(fmt(r.finalBpm)) BPM\(r.firstBeatErrorMs != nil ? " · first beat \(fmt(r.firstBeatErrorMs, 1)) ms" : "")")
            }
            checks += verdict(sc, r)
        }
        CLI.write(results, to: out.appendingPathComponent("beat-test.json"))
        print("")
        CLI.printChecks(checks)
        print("output: \(out.path)")
        return checks.allSatisfy(\.pass) ? 0 : 1
    }

    static func check(_ name: String, _ v: Double?, _ ok: (Double) -> Bool, _ limit: String, _ detail: String) -> CheckResult {
        CheckResult(name, pass: v.map(ok) ?? false, value: v, limit: limit, detail)
    }

    /// Thresholds: what it would take for a DJ not to notice (phase < 20 ms) and to lock soon.
    static func verdict(_ sc: Scenario, _ r: Result) -> [CheckResult] {
        var c: [CheckResult] = []
        let n = sc.name
        if sc.hard {
            c.append(check("\(n): tempo", r.tempoOnlyBpmError, { $0 < 0.5 }, "< 0.5 BPM", "median tempo error (phase \(fmt(r.rawPhaseMs, 0)) ms, does not count)"))
        } else if sc.follow != .phase || sc.alignedStart {
            // With LoopGrid louder than the outside music at the mic, more margin is given.
            let lockLimit = sc.selfLoop != nil && sc.follow == .off ? 15.0 : 10.0
            c.append(check("\(n): locks", r.lockSeconds, { $0 < lockLimit }, "< \(Int(lockLimit)) s", "time until it locks"))
            c.append(check("\(n): tempo", r.bpmErrorMedian, { $0 < 0.5 }, "< 0.5 BPM", "median tempo error"))
            c.append(check("\(n): phase", r.phaseErrorMedianMs, { $0 < 20 }, "< 20 ms", "median phase error of the detector"))
        }
        if sc.changeAt != nil { c.append(check("\(n): locks again", r.relockSeconds, { $0 < 10 }, "< 10 s", "after the song change")) }
        if sc.extStops != nil {
            c.append(check("\(n): gets lost when it goes silent", r.lostAfterStopSeconds, { $0 < 5 }, "< 5 s", "and holds \(fmt(r.bpmHeld))"))
            c.append(CheckResult("\(n): does not follow itself", pass: r.followedSelf == false, "no high confidence after the outside goes silent"))
        }
        if sc.follow == .phase {
            c.append(check("\(n): coupling locks", r.loopLockSeconds, { $0 < 20 }, "< 20 s", "8 beats in a row at < 20 ms"))
            let limit = sc.alignedStart ? 25.0 : 15.0 // the starting one has rubato
            c.append(check("\(n): coupling |error|", r.loopErrorAbsMeanMs, { $0 < limit }, "< \(Int(limit)) ms", "average over the last 30 s"))
            c.append(check("\(n): drift", r.loopDriftMs.map(abs), { $0 < limit * 2 / 3 }, "< \(Int(limit * 2 / 3)) ms",
                           "mean error of the last 30 s minus that of the 30 s after locking"))
            if sc.alignedStart {
                c.append(check("\(n): first beat", r.firstBeatErrorMs.map(abs), { $0 < 30 }, "< 30 ms", "what is launched comes in on time"))
            }
        }
        return c
    }
}
