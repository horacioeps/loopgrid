import Foundation

/// SCRATCH in `fx-test`: synthetic fingers over a network with delay and jerks, against the
/// real mixer and without a sound card. It measures the record's head (position and
/// speed), the audio (no clicks, silent when still, low-pass when slow) and the return to tempo.
enum ScratchTest {
    static let sr = 48000.0
    /// The “iPad” clock starts somewhere other than the audio's: only differences count.
    static let clock = 1000.0

    struct Msg {
        var arrive: Double
        var cmd: ScratchInput
    }

    /// A gesture: touch at `start`, points every 1/`rate` s until `end` and release, all in audio
    /// time. Each message arrives `latency` + a random jerk of up to `jitter` (in order, as over TCP).
    static func gesture(start: Double, end: Double, rate: Double = 120, latency: Double, jitter: Double, delay: Double,
                        seed: UInt64 = 7, d: (Double) -> Double, fader: (Double) -> Float = { _ in 1 }) -> [Msg] {
        var x = seed | 1
        func rand() -> Double {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            return Double(x % 10_000) / 10_000
        }
        var msgs: [Msg] = []
        var last = 0.0
        func send(_ t: Double, _ c: ScratchInput) {
            let a = max(last, t + latency + jitter * rand())
            last = a
            msgs.append(Msg(arrive: a, cmd: c))
        }
        send(start, .grab(t: start + clock, fader: fader(0), delay: delay))
        var k = 1
        while true {
            let t = start + Double(k) / rate
            if t > end { break }
            send(t, .move(t: t + clock, d: d(t - start), fader: fader(t - start)))
            k += 1
        }
        send(end, .release(t: end + clock))
        return msgs
    }

    struct Run {
        var left: [Float]
        /// Record head (clip frames, without wrapping) and cut, at the end of each block.
        var heads: [Double]
        var faders: [Float]
        /// The record sounds (with a finger, or fading on release).
        var active: [Bool]
        var block: Int
        var ms: Double

        func head(at sec: Double) -> Double { heads[min(heads.count - 1, max(0, Int(sec * ScratchTest.sr) / block))] }
        /// Average speed (×) between two instants.
        func speed(_ a: Double, _ b: Double) -> Double { (head(at: b) - head(at: a)) / ((b - a) * ScratchTest.sr) }
    }

    static func run(_ clip: ClipBuffer, seconds: Double, msgs: [Msg], block: Int = 64, scratch: Bool = true,
                    extra: [(Double, ScratchInput)] = []) -> Run {
        let m = Mixer(sampleRate: sr, bpm: 120)
        m.send(.setQuantum(0))
        m.send(.setMaster(gain: 1))
        m.send(.setVolume(track: 0, gain: 1))
        m.send(.launch(track: 0, slot: 0, clip: clip))
        if scratch { m.send(.scratch(.arm(track: 0, clip: clip))) }
        let all = (msgs + extra.map { Msg(arrive: $0.0, cmd: $0.1) }).enumerated()
            .sorted { $0.element.arrive == $1.element.arrive ? $0.offset < $1.offset : $0.element.arrive < $1.element.arrive }
            .map(\.element)
        let total = Int(seconds * sr) / block * block
        var out = [Float](repeating: 0, count: total), right = out
        var heads: [Double] = [], faders: [Float] = [], active: [Bool] = []
        var next = 0
        let (_, ms) = measureMs {
            out.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in
                var done = 0
                while done < total {
                    let now = Double(done) / sr
                    while scratch, next < all.count, all[next].arrive <= now {
                        m.send(.scratch(all[next].cmd))
                        next += 1
                    }
                    m.render(frames: block, left: l.baseAddress! + done, right: r.baseAddress! + done)
                    done += block
                    heads.append(m.scratch.headFrames)
                    faders.append(m.scratch.faderNow)
                    active.append(m.scratch.isActive)
                    while m.events.pop() != nil {}
                    m.drainRetired()
                }
            } }
        }
        return Run(left: out, heads: heads, faders: faders, active: active, block: block, ms: ms)
    }

    static func maxJump(_ x: [Float], _ a: Double, _ b: Double) -> Float {
        var j: Float = 0
        for i in max(1, Int(a * sr))..<min(x.count, Int(b * sr)) { j = max(j, abs(x[i] - x[i - 1])) }
        return j
    }

    static func rms(_ x: [Float], _ a: Double, _ b: Double) -> Double {
        let s = x[Int(a * sr)..<min(x.count, Int(b * sr))]
        return (s.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, s.count))).squareRoot()
    }

    static func f(_ v: Double, _ digits: Int = 3) -> String { String(format: "%.\(digits)f", v) }

    static func checks() -> [CheckResult] {
        var out: [CheckResult] = []
        let beats = 8.0, clipSec = 4.0, frames = Int(clipSec * sr)

        // Ramp: each sample's value says which spot of the clip it comes from (position in the audio).
        var ramp = StereoBuffer(frames: frames, sampleRate: sr)
        for i in 0..<frames {
            ramp.left[i] = Float(-0.2 + 0.4 * Double(i) / Double(frames))
            ramp.right[i] = ramp.left[i]
        }
        let rampClip = ClipBuffer(ramp, isLoop: true, beats: beats, renderedBpm: 120, label: "rampa")
        // 220 Hz sine (exactly 880 cycles in the loop): any click shows as a jump.
        var sine = StereoBuffer(frames: frames, sampleRate: sr)
        for i in 0..<frames {
            sine.left[i] = Float(0.5 * sin(2 * Double.pi * 220 * Double(i) / sr))
            sine.right[i] = sine.left[i]
        }
        let sineClip = ClipBuffer(sine, isLoop: true, beats: beats, renderedBpm: 120, label: "seno")
        let normalJump = Float(0.5 * 2 * Double.pi * 220 / sr)

        // 1. Forward at 1× and back at 1.5×, over wifi (8 ms + jerks of up to 20 ms; delay 30 ms).
        // Touch at 1 s; still 0.1 s; 0.5 s forward; 0.4 s back; still 0.1 s; release at 2.1 s.
        let unit = 1 / clipSec // fraction of the clip per second at 1×
        func path(_ tau: Double) -> Double {
            if tau < 0.1 { return 0 }
            if tau < 0.6 { return (tau - 0.1) * unit }
            if tau < 1.0 { return 0.5 * unit - (tau - 0.6) * 1.5 * unit }
            return 0.5 * unit - 0.4 * 1.5 * unit
        }
        let wifi = gesture(start: 1.0, end: 2.1, latency: 0.008, jitter: 0.02, delay: 0.03, d: path)
        let a = run(rampClip, seconds: 2.6, msgs: wifi)
        let fwd = a.speed(1.25, 1.55), back = a.speed(1.75, 1.95)
        var worstV = 0.0
        for b in Int(1.25 * sr) / a.block..<Int(1.55 * sr) / a.block {
            worstV = max(worstV, abs((a.heads[b] - a.heads[b - 1]) / Double(a.block) - 1))
        }
        for b in Int(1.75 * sr) / a.block..<Int(1.95 * sr) / a.block {
            worstV = max(worstV, abs((a.heads[b] - a.heads[b - 1]) / Double(a.block) + 1.5))
        }
        out.append(CheckResult("scratch: finger speed, forward and back", pass: abs(fwd - 1) < 0.01 && abs(back + 1.5) < 0.01 && worstV < 0.02,
                               value: fwd, limit: "1× and −1.5× (±1%)",
                               "measured \(f(fwd))× and \(f(back))×; worst block at \(f(worstV * 100, 2))%, with network hiccups of up to 20 ms"))
        let moved = a.head(at: 2.15) - a.head(at: 1.15)
        let want = path(2) * Double(frames)
        out.append(CheckResult("scratch: position at the end of the gesture", pass: abs(moved - want) < 1, value: moved - want,
                               limit: "±1 sample", "travel \(f(moved, 1)) samples; the finger asked for \(f(want, 1))"))
        // The position that sounds is the head's: with the ramp, each sample says where it's from.
        // Track and master volumes stay within ~1e-5 of 1 (smoothing in Float): that gain is
        // measured on the untouched loop, which reads sample i at instant i.
        let normalRamp = run(rampClip, seconds: 2.6, msgs: [], scratch: false)
        let gi = Int(1.5 * sr)
        let gain = Double(normalRamp.left[gi]) / Double(ramp.left[gi])
        // (At constant speed: on wrapping around, the vinyl low-pass delays the audio a bit.)
        var posErr = 0.0
        for b in Array(Int(1.25 * sr) / a.block..<Int(1.55 * sr) / a.block) + Array(Int(1.75 * sr) / a.block..<Int(1.95 * sr) / a.block) {
            let i = (b + 1) * a.block - 1
            let fromAudio = (Double(a.left[i]) / gain + 0.2) / 0.4 * Double(frames)
            var h = a.heads[b].truncatingRemainder(dividingBy: Double(frames))
            if h < 0 { h += Double(frames) }
            posErr = max(posErr, abs(fromAudio - h))
        }
        out.append(CheckResult("scratch: what plays is where the head is", pass: posErr < 0.5, value: posErr, limit: "< 0.5 samples",
                               "with one ramp per clip, the value of each sample is its position"))

        // 2. On release it returns to tempo, on the exact sample (slip): as if never touched.
        var diff: Float = 0
        for i in Int(2.25 * sr)..<a.left.count { diff = max(diff, abs(a.left[i] - normalRamp.left[i])) }
        out.append(CheckResult("scratch: on release it returns in time", pass: diff < 1e-4, value: Double(diff), limit: "< 1e-4",
                               "largest difference from the untouched loop, from 0.1 s after release"))

        // 3. No clicks: baby scratch (3 Hz, up to 3×), with a good network and jerks longer than the delay.
        func baby(_ tau: Double) -> Double { 3 / (2 * Double.pi * 3 * clipSec) * (1 - cos(2 * Double.pi * 3 * tau)) }
        let normalSine = run(sineClip, seconds: 2.4, msgs: [], scratch: false)
        for (name, lat, jit, del) in [("normal network", 0.008, 0.02, 0.03), ("60 ms hiccups", 0.008, 0.06, 0.01)] {
            let r = run(sineClip, seconds: 2.4, msgs: gesture(start: 1.0, end: 2.0, latency: lat, jitter: jit, delay: del, seed: 11, d: baby))
            var vmax = 0.0
            for b in 1..<r.heads.count where r.active[b] && r.active[b - 1] {
                vmax = max(vmax, abs(r.heads[b] - r.heads[b - 1]) / Double(r.block))
            }
            let j = maxJump(r.left, 0.95, 2.4)
            let bound = normalJump * Float(vmax + 0.5)
            var after: Float = 0
            for i in Int(2.2 * sr)..<r.left.count { after = max(after, abs(r.left[i] - normalSine.left[i])) }
            out.append(CheckResult("scratch: no clicks (\(name))", pass: j <= bound && after < 1e-4, value: Double(j),
                                   limit: "≤ \(f(Double(bound))) (sine at \(f(vmax, 2))×)",
                                   "largest jump between samples with the touch, 1 s of baby scratch and the release; at 1× the sine jumps \(f(Double(normalJump))); then, in time (diff. \(String(format: "%.0e", after)))"))
        }

        // 4. Finger still: the record stops and makes no sound.
        let hold = run(sineClip, seconds: 1.8, msgs: gesture(start: 1.0, end: 1.6, latency: 0.005, jitter: 0, delay: 0.01, d: { _ in 0 }))
        let holdDb = 20 * log10(rms(hold.left, 1.08, 1.55) / (rms(normalSine.left, 1.08, 1.55) + 1e-12) + 1e-12)
        let stopJump = maxJump(hold.left, 0.98, 1.8)
        out.append(CheckResult("scratch: finger still, record stopped", pass: holdDb < -40 && stopJump <= normalJump * 1.5, value: holdDb,
                               limit: "< −40 dB and no click", "stops in ~12 ms; largest jump \(f(Double(stopJump)))"))

        // 5. Slow, like a vinyl at few turns: fewer highs than reading unfiltered at that speed.
        var noise = StereoBuffer(frames: frames, sampleRate: sr)
        var x: UInt64 = 0x1234_5678
        for i in 0..<frames {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            noise.left[i] = Float(Double(x % 20_000) / 20_000 - 0.5) * 0.6
            noise.right[i] = noise.left[i]
        }
        let noiseClip = ClipBuffer(noise, isLoop: true, beats: beats, renderedBpm: 120, label: "ruido")
        let slow = run(noiseClip, seconds: 1.8, msgs: gesture(start: 1.0, end: 1.7, latency: 0.005, jitter: 0, delay: 0.01,
                                                              d: { $0 < 0.05 ? 0 : ($0 - 0.05) * 0.2 * unit }))
        let measured = slow.speed(1.3, 1.6)
        // Control: the same reading (Hermite at 0.2×) without the low-pass.
        var control = [Float](repeating: 0, count: 16_384)
        for i in control.indices {
            let p = 1000 + Double(i) * 0.2
            let i0 = Int(p)
            control[i] = ScratchEngine.hermite(noiseClip.left, i0, Float(p - Double(i0)), noiseClip.frames, loop: true)
        }
        func highShare(_ s: [Float], _ start: Int) -> Double {
            let hi = EffectsTest.band(s, from: start, lo: 2400, hi: 24000)
            return hi / (hi + EffectsTest.band(s, from: start, lo: 20, hi: 2400) + 1e-12)
        }
        let shareSlow = highShare(slow.left, Int(1.25 * sr)), shareControl = highShare(control, 0)
        out.append(CheckResult("scratch: slow, vinyl low-pass", pass: shareSlow < shareControl * 0.75 && abs(measured - 0.2) < 0.01,
                               value: shareSlow, limit: "< 75% of unfiltered",
                               "noise at \(f(measured, 2))×: energy above 2.4 kHz \(f(shareSlow * 100, 1))% (unfiltered \(f(shareControl * 100, 1))%)"))

        // 6. Cut (Y axis): chirp over a jerky network. The cut falls when the record turns around.
        // Forward 2× 0.1 s, back 2× 0.1 s, four times; closed while going backwards.
        // In 1/120 s points: 24 per turn, 12 forward and 12 back.
        func chirpD(_ tau: Double) -> Double {
            let k = Int((tau * 120).rounded()) % 24
            return Double(k < 12 ? k : 24 - k) / 120 * 2 * unit
        }
        func chirpF(_ tau: Double) -> Float {
            let k = Int((tau * 120).rounded())
            return k >= 96 || k % 24 < 12 ? 1 : 0
        }
        let chirp = run(sineClip, seconds: 2.2, msgs: gesture(start: 1.0, end: 1.9, rate: 120, latency: 0.008, jitter: 0.02,
                                                              delay: 0.03, d: chirpD, fader: chirpF), block: 16)
        var offsets: [Double] = []
        var closedLevel = 0.0
        var b = Int(1.02 * sr) / chirp.block
        while b < chirp.heads.count - 1, offsets.count < 4 {
            let v0 = chirp.heads[b] - chirp.heads[b - 1], v1 = chirp.heads[b + 1] - chirp.heads[b]
            if v0 > 0 && v1 <= 0 {
                // First block from here with the cut below half.
                var c = b - 40
                while c < chirp.faders.count, chirp.faders[c] > 0.5 { c += 1 }
                offsets.append(Double((c - b) * chirp.block) / sr * 1000)
                let mid = Double((b + 1) * chirp.block) / sr + 0.05
                closedLevel = max(closedLevel, rms(chirp.left, mid - 0.02, mid + 0.02))
                b += Int(0.15 * sr) / chirp.block
            }
            b += 1
        }
        let worstOff = offsets.map(abs).max() ?? 99
        let closedDb = 20 * log10(closedLevel / 0.3536 + 1e-12)
        out.append(CheckResult("scratch: the cut lands on the turnaround (chirp)", pass: offsets.count == 4 && worstOff < 1.5 && closedDb < -60,
                               value: worstOff, limit: "< 1.5 ms and closed < −60 dB",
                               "cut/turnaround offset in ms: \(offsets.map { f($0, 2) }.joined(separator: ", ")); closed at \(f(closedDb, 0)) dB"))

        // 7. CUT with no finger on the record (transformer on what plays), at 8 hits per second.
        var cuts: [(Double, ScratchInput)] = []
        for k in 0..<8 { cuts.append((1.0 + Double(k) * 0.125, .fader(0))); cuts.append((1.0625 + Double(k) * 0.125, .fader(1))) }
        let tr = run(sineClip, seconds: 2.3, msgs: [], extra: cuts)
        var trOff = 0.0, trOn = 0.0
        for k in 0..<8 {
            let t0 = 1.0 + Double(k) * 0.125
            trOff = max(trOff, rms(tr.left, t0 + 0.005, t0 + 0.06))
            trOn += rms(tr.left, t0 + 0.0675, t0 + 0.12) / 8
        }
        let trJump = maxJump(tr.left, 0.98, 2.1)
        var trAfter: Float = 0
        for i in Int(2.1 * sr)..<tr.left.count { trAfter = max(trAfter, abs(tr.left[i] - normalSine.left[i])) }
        out.append(CheckResult("scratch: CUT with the other hand (transformer)", pass: 20 * log10(trOff / trOn + 1e-12) < -60 && trJump <= normalJump * 1.5 && trAfter < 1e-4,
                               value: 20 * log10(trOff / trOn + 1e-12), limit: "< −60 dB, no clicks",
                               "open \(f(trOn)), largest jump \(f(Double(trJump))); afterwards, same as untouched"))

        // 8. Single hit: pulling past the end doesn't go out of bounds or give NaN.
        let shotClip = ClipBuffer(sine, isLoop: false, beats: 0, renderedBpm: 120, label: "golpe")
        let shot = run(shotClip, seconds: 1.5, msgs: gesture(start: 0.5, end: 1.3, latency: 0.005, jitter: 0, delay: 0.01,
                                                             d: { $0 * 3 }))
        let finite = shot.left.allSatisfy(\.isFinite)
        let shotMax = shot.heads.max() ?? 0
        out.append(CheckResult("scratch: one-shot, without running off the end", pass: finite && shotMax <= Double(frames - 1), value: shotMax,
                               limit: "≤ \(frames - 1)", "pulling 3 clips past the end"))

        // 9. What it costs: the record moving for 1 s.
        let costMs = run(sineClip, seconds: 2.4, msgs: gesture(start: 1.0, end: 2.0, latency: 0.008, jitter: 0.02, delay: 0.03, d: baby),
                         block: 512).ms - run(sineClip, seconds: 2.4, msgs: [], block: 512, scratch: false).ms
        #if DEBUG
        let note = " (doesn't count in debug)", debugBuild = true
        #else
        let note = "", debugBuild = false
        #endif
        out.append(CheckResult("scratch: load", pass: costMs < 50 || debugBuild, value: costMs / 10, limit: "< 5% of real time",
                               "\(f(costMs, 1)) extra ms per 1 s of scratch" + note))
        return out
    }
}
