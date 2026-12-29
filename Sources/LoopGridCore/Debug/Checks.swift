import Foundation

public struct CheckResult: Codable, Sendable {
    public var name: String
    public var pass: Bool
    public var value: Double?
    public var limit: String?
    public var detail: String

    public init(_ name: String, pass: Bool, value: Double? = nil, limit: String? = nil, _ detail: String) {
        self.name = name
        self.pass = pass
        self.value = value
        self.limit = limit
        self.detail = detail
    }
}

/// Measurements on the audio. Each must catch its fault on a broken file,
/// not just say "fine" on a good one.
public enum Checks {
    /// Jump at the loop's splice point versus the signal's normal jumps.
    public static func seamJump(_ clip: StereoBuffer) -> (ratio: Double, jump: Double) {
        let x = clip.left
        guard x.count > 4 else { return (0, 0) }
        var diffs = [Double]()
        diffs.reserveCapacity(x.count / 7 + 1)
        var i = 1
        while i < x.count {
            diffs.append(Double(abs(x[i] - x[i - 1])))
            i += 7
        }
        diffs.sort()
        let p99 = diffs[min(diffs.count - 1, Int(Double(diffs.count) * 0.99))]
        let jump = Double(abs(x[0] - x[x.count - 1]))
        // If the loop starts with a hit, the first samples already jump a lot on their
        // own: the cut is compared with that too, otherwise every kick at sample 0
        // would look like a click.
        var local = 0.0
        for i in 1..<min(x.count, 49) { local = max(local, Double(abs(x[i] - x[i - 1]))) }
        let reference = max(p99, local)
        return (reference > 0 ? jump / reference : (jump > 1e-4 ? 99 : 0), jump)
    }

    /// Onsets: peaks of the fine-resolution spectral flux envelope (1.3 ms at 48 kHz).
    public static func onsets(_ mono: [Float], sampleRate sr: Double) -> [Double] {
        let hop = 64
        let (env, fr) = TempoDetector.onsetEnvelope(mono, sampleRate: sr, fftSize: 512, hop: hop)
        guard let mx = env.max(), mx > 0 else { return [] }
        let threshold = mx * 0.15
        let w = max(1, Int(0.03 * fr))
        var out: [Double] = []
        for i in 1..<max(1, env.count - 1) where env[i] > threshold {
            var isMax = true
            for k in max(0, i - w)...min(env.count - 1, i + w) where k != i && (env[k] > env[i] || (env[k] == env[i] && k < i)) {
                isMax = false
                break
            }
            guard isMax else { continue }
            let off = DSP.parabolicOffset(env[i - 1], env[i], env[i + 1])
            out.append((Double(i) + off) / fr)
        }
        return out
    }

    /// Median error of the warped clip's onsets against where they should fall
    /// according to the original's, in ms. Positive: they arrive late.
    public static func onsetAlignmentMs(source: StereoBuffer, warped: StereoBuffer, sourceBpm: Double,
                                        targetBpm: Double) -> (ms: Double, matched: Int, total: Int, spreadMs: Double) {
        // Fixed bias of the detector (half a window): subtracted before scaling.
        let bias = 256.0 / source.sampleRate
        let k = sourceBpm / targetBpm
        let src = onsets(source.mono, sampleRate: source.sampleRate)
        let dst = onsets(warped.mono, sampleRate: warped.sampleRate)
        var diffs: [Double] = []
        for t in src {
            let expected = (t - bias) * k + bias
            guard let nearest = dst.min(by: { abs($0 - expected) < abs($1 - expected) }),
                  abs(nearest - expected) < 0.04 else { continue }
            diffs.append((nearest - expected) * 1000)
        }
        guard !diffs.isEmpty else { return (.nan, 0, src.count, .nan) }
        let med = DSP.median(diffs)
        // Spread (median of absolute deviations): if large, the onsets are not
        // paired consistently and the median means nothing.
        return (med, diffs.count, src.count, DSP.median(diffs.map { abs($0 - med) }))
    }

    /// Offset of the onsets from the beat grid, in ms (median).
    public static func gridOffsetMs(_ buffer: StereoBuffer, bpm: Double, range: Range<Int>? = nil) -> Double {
        let b = range.map { buffer.slice($0) } ?? buffer
        let sixteenth = 60 / bpm / 4
        let devs = onsets(b.mono, sampleRate: b.sampleRate).map { t -> Double in
            let d = t - (t / sixteenth).rounded() * sixteenth
            return d * 1000
        }
        return devs.isEmpty ? .nan : DSP.median(devs)
    }

    /// How much the pitch has moved, in cents: cross-correlation of the average spectra
    /// on a log frequency scale. Does not depend on detecting key or notes.
    public static func pitchShiftCents(_ a: StereoBuffer, _ b: StereoBuffer, maxCents: Double = 900) -> (cents: Double, correlation: Double) {
        let n = 16384
        func meanSpectrum(_ x: [Float]) -> [Double] {
            let fft = RealFFT(size: n)
            var mags = [Float](repeating: 0, count: n / 2)
            var acc = [Double](repeating: 0, count: n / 2)
            var off = 0, frames = 0
            while off + n <= max(x.count, n) {
                fft.magnitudes(x, offset: off, into: &mags)
                for i in 0..<(n / 2) { acc[i] += Double(mags[i]) }
                frames += 1
                off += n / 2
            }
            return acc.map { $0 / Double(max(frames, 1)) }
        }
        let step = 5.0 // cents per bin
        // Below ~120 Hz each FFT bin spans almost a semitone: nothing is measured there.
        let fLo = 120.0, fHi = 6000.0
        let count = Int(1200 * log2(fHi / fLo) / step)
        func logSpectrum(_ spec: [Double], sr: Double) -> [Double] {
            var out = [Double](repeating: 0, count: count)
            for i in 0..<count {
                let f = fLo * pow(2, Double(i) * step / 1200)
                let bin = f * Double(n) / sr
                let j = Int(bin), t = bin - Double(j)
                guard j + 1 < spec.count else { continue }
                out[i] = log1p(1000 * (spec[j] * (1 - t) + spec[j + 1] * t) / Double(n))
            }
            let mean = out.reduce(0, +) / Double(count)
            return out.map { $0 - mean }
        }
        let sa = logSpectrum(meanSpectrum(a.mono), sr: a.sampleRate)
        let sb = logSpectrum(meanSpectrum(b.mono), sr: b.sampleRate)
        let maxLag = Int(maxCents / step)
        var scores: [Double] = []
        for lag in -maxLag...maxLag {
            var num = 0.0, da = 0.0, db = 0.0
            for i in 0..<count where i + lag >= 0 && i + lag < count {
                num += sa[i] * sb[i + lag]
                da += sa[i] * sa[i]
                db += sb[i + lag] * sb[i + lag]
            }
            scores.append(da > 0 && db > 0 ? num / (da * db).squareRoot() : 0)
        }
        let best = scores.indices.max { scores[$0] < scores[$1] }!
        var lag = Double(best - maxLag)
        if best > 0 && best < scores.count - 1 {
            lag += DSP.parabolicOffset(scores[best - 1], scores[best], scores[best + 1])
        }
        return (lag * step, scores[best])
    }

    public struct ClickReport: Codable, Sendable {
        public var count: Int
        public var timesSec: [Double]
    }

    /// Clicks: peaks of the second difference far above their local level and,
    /// also, isolated. A drum onset gives a high second difference too, but
    /// spread over many samples; a discontinuity is two or three lone samples.
    public static func clicks(_ buffer: StereoBuffer, threshold: Double = 14, minAbs: Double = 0.03) -> ClickReport {
        let x = buffer.left
        guard x.count > 3 else { return ClickReport(count: 0, timesSec: []) }
        var d = [Double](repeating: 0, count: x.count)
        for i in 2..<x.count { d[i] = Double(abs(x[i] - 2 * x[i - 1] + x[i - 2])) }
        let w = Int(0.01 * buffer.sampleRate)
        var acc = 0.0
        var times: [Double] = []
        var count = 0
        var lastHit = -w
        for i in 0..<x.count {
            acc += d[i] * d[i]
            if i >= w { acc -= d[i - w] * d[i - w] }
            let localRms = (max(acc, 0) / Double(min(i + 1, w))).squareRoot()
            if i > w, d[i] > minAbs, d[i] > threshold * localRms, i - lastHit > w,
               isolated(d, i) {
                count += 1
                lastHit = i
                if times.count < 20 { times.append((Double(i) / buffer.sampleRate * 1000).rounded() / 1000) }
            }
        }
        return ClickReport(count: count, timesSec: times)
    }

    static func isolated(_ d: [Double], _ i: Int) -> Bool {
        var neighbour = 0.0
        for k in 3...48 {
            if i - k >= 0 { neighbour = max(neighbour, d[i - k]) }
            if i + k < d.count { neighbour = max(neighbour, d[i + k]) }
        }
        return d[i] > 4 * neighbour
    }

    public static func levels(_ buffer: StereoBuffer) -> (peak: Double, nan: Int, clipped: Int) {
        var peak: Float = 0
        var nan = 0, clipped = 0
        for i in 0..<buffer.frames {
            for v in [buffer.left[i], buffer.right[i]] {
                if !v.isFinite { nan += 1; continue }
                let a = abs(v)
                if a > peak { peak = a }
                if a > 1 { clipped += 1 }
            }
        }
        return (Double(peak), nan, clipped)
    }

    /// All the checks of a warped clip against its original.
    public static func warpedClip(source: StereoBuffer, warped: StereoBuffer, plan: WarpPlan,
                                  sourceAnalysis: SampleAnalysis, label: String) -> [CheckResult] {
        var out: [CheckResult] = []
        out.append(CheckResult("\(label): length", pass: abs(warped.frames - plan.outFrames) <= 1,
                               value: Double(warped.frames - plan.outFrames), limit: "±1 frame",
                               "\(warped.frames) frames, expected \(plan.outFrames)"))
        let lv = levels(warped)
        out.append(CheckResult("\(label): NaN", pass: lv.nan == 0, value: Double(lv.nan), limit: "0", "non-finite samples"))

        if plan.kind == .loop {
            let seam = seamJump(warped)
            out.append(CheckResult("\(label): splice", pass: seam.ratio < 1.5, value: seam.ratio, limit: "< 1.5",
                                   "jump at the cut / p99 of normal jumps (jump \(String(format: "%.4f", seam.jump)))"))

            let srcOnsets = onsets(source.slice(0..<plan.sourceFrames).mono, sampleRate: source.sampleRate)
            if let srcBpm = plan.sourceBpm, srcOnsets.count >= 4 {
                let al = onsetAlignmentMs(source: source.slice(0..<plan.sourceFrames), warped: warped,
                                          sourceBpm: srcBpm, targetBpm: plan.targetBpm)
                let conclusive = al.matched >= 8 && Double(al.matched) >= 0.6 * Double(al.total) && al.spreadMs < 3
                if conclusive {
                    out.append(CheckResult("\(label): grid", pass: abs(al.ms) < 3, value: al.ms, limit: "< 3 ms",
                                           "median error of the attacks after the warp (\(al.matched)/\(al.total) matched, "
                                               + "spread \(String(format: "%.1f", al.spreadMs)) ms)"))
                } else {
                    trace("check", "inconclusive grid", ["clip": label, "ms": al.ms, "matched": al.matched,
                                                               "total": al.total, "spreadMs": al.spreadMs])
                }
            }

            // Free tempo of the repeated clip, without the duration hint. Only makes sense
            // if the original has a clear rhythm: on a pad the autocorrelation says nothing.
            let srcRatio = (sourceAnalysis.tempo?.freeBpm ?? 0) / (plan.sourceBpm ?? 1)
            // And if the original is not ambiguous: with 3 against 4 the top two candidates nearly
            // tie and any tiny change flips the first one, with nothing being wrong.
            let cands = sourceAnalysis.tempo?.candidates ?? []
            let clear = (cands.first?.score ?? 0) >= 0.3 && (cands.count < 2 || cands[1].score < 0.8 * cands[0].score)
            let rhythmic = Double(srcOnsets.count) / max(plan.beats, 1) >= 1.5
                && [0.5, 1, 2].contains { abs(srcRatio / $0 - 1) < 0.015 } && clear
            var tiled = warped
            for _ in 0..<3 {
                tiled.left += warped.left
                tiled.right += warped.right
            }
            let free = TempoDetector.detect(tiled.mono, sampleRate: warped.sampleRate, isLoop: false).freeBpm
            let ratio = free / plan.targetBpm
            let octaveOk = [0.5, 1, 2].contains { abs(ratio / $0 - 1) < 0.015 }
            if rhythmic { out.append(CheckResult("\(label): tempo after warp", pass: octaveOk, value: free, limit: "≈\(plan.targetBpm) (or ×2, ÷2)",
                                   "autocorrelation, without looking at the duration")) }

            if plan.semitones != 0 {
                let original = source.slice(0..<plan.sourceFrames)
                let shift = pitchShiftCents(original, warped)
                var value = shift.cents
                var how = "shift of the average spectrum (correlation \(String(format: "%.2f", shift.correlation)))"
                // In a sub-bass almost all the energy falls where the FFT can't resolve semitones and
                // the average spectrum falls short. Second opinion: the note with YIN, if clear.
                if abs(value - plan.cents) >= 25, let p0 = PitchDetector.detect(original.mono, sampleRate: original.sampleRate),
                   let p1 = PitchDetector.detect(warped.mono, sampleRate: warped.sampleRate),
                   p0.confidence >= 0.5, p1.confidence >= 0.5 {
                    var yin = (p1.midi - p0.midi) * 100
                    while yin - plan.cents > 600 { yin -= 1200 } // YIN octave errors
                    while plan.cents - yin > 600 { yin += 1200 }
                    how += "; YIN \(p0.note)→\(p1.note): \(String(format: "%+.0f", yin)) cents"
                    if abs(yin - plan.cents) < abs(value - plan.cents) { value = yin }
                }
                out.append(CheckResult("\(label): transposition", pass: abs(value - plan.cents) < 25,
                                       value: value, limit: "\(Int(plan.cents)) ± 25 cents", how))
            }
        } else if let p = sourceAnalysis.pitch, p.confidence >= 0.5, plan.cents != 0 {
            if let after = PitchDetector.detect(warped.mono, sampleRate: warped.sampleRate) {
                let expected = p.midi + plan.cents / 100
                let errCents = (after.midi - expected) * 100
                out.append(CheckResult("\(label): tuning after warp", pass: abs(errCents) < 8, value: errCents,
                                       limit: "±8 cents", "detected \(after.note) \(after.cents)c, expected MIDI \(String(format: "%.2f", expected))"))
            } else {
                out.append(CheckResult("\(label): tuning after warp", pass: false, "no pitch detected in the result"))
            }
        }
        return out
    }
}
