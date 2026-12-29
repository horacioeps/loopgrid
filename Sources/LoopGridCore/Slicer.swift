import Foundation
import LoopGridRemote

/// Slices a clip at its onsets to play it on the pads (and rebuild it).
///
/// 1. Onset envelope (spectral flux, window of 512 and hop of 64: ~1.3 ms).
/// 2. Envelope peaks: candidates.
/// 3. Each candidate is refined on the waveform: first point where the maximum of the previous
///    10 ms passes 5 % of the rise; the cut, 0.5 ms earlier and at the nearest previous
///    zero crossing. Its strength is how much the waveform rises.
/// 4. Those very close together are merged (the later one goes), 0 is always kept and, if there
///    are too many, the weakest are removed down to 16.
/// Without clear onsets (fewer than three slices), the clip is split into equal parts.
public enum Slicer {
    public struct Result: Sendable {
        /// Frame where each slice starts (the first, 0), in order.
        public var cuts: [Int]
        /// Equal parts: no clear onsets, or requested that way.
        public var even: Bool
    }

    /// Before the onset (so as not to eat the start of the hit).
    static let preroll = 0.0005
    /// How far back at most to look for the zero crossing.
    static let zeroSearch = 0.001

    /// Onset cuts of `mono`. `beatFrames`: frames per beat of the clip (so as not to
    /// split finer than a tenth of a beat).
    public static func attacks(_ mono: [Float], sampleRate sr: Double, beatFrames: Double,
                               maxSlices: Int = DrumCatalog.padCount) -> Result {
        let n = mono.count
        guard n > Int(0.05 * sr) else { return Result(cuts: [0], even: true) }
        let hop = 64, size = 512
        let (env, fr) = TempoDetector.onsetEnvelope(mono, sampleRate: sr, fftSize: size, hop: hop)
        guard let mx = env.max(), mx > 0 else { return even(frames: n, count: maxSlices, beatFrames: beatFrames) }
        // Peaks: above 8 % of the largest and maxima within ±40 ms.
        let threshold = mx * 0.08
        let w = max(1, Int(0.04 * fr))
        var cands: [(frame: Int, strength: Double)] = []
        for i in 1..<max(1, env.count - 1) where env[i] > threshold {
            var isMax = true
            for k in max(0, i - w)...min(env.count - 1, i + w) where k != i && (env[k] > env[i] || (env[k] == env[i] && k < i)) {
                isMax = false
                break
            }
            guard isMax else { continue }
            // The window center is where the flux rises most with a sharp hit.
            let center = i * hop + size / 2
            // Strength: how much the waveform rises (a loud kick is worth more than a soft hi-hat).
            if let r = refine(mono, around: center, sampleRate: sr) { cands.append((r.cut, Double(r.rise))) }
        }
        cands.sort { $0.frame < $1.frame }
        let minGap = Int(max(0.05 * sr, 0.1 * beatFrames))
        // Merge: one arriving too soon after another stays inside that slice.
        var kept: [(frame: Int, strength: Double)] = []
        for c in cands {
            if let last = kept.last, c.frame - last.frame < minGap {
                kept[kept.count - 1].strength = max(last.strength, c.strength)
                continue
            }
            kept.append(c)
        }
        // The first slice starts at 0: an onset very near the start is moved there.
        if let first = kept.first, first.frame < minGap {
            kept[0].frame = 0
            kept[0].strength = .infinity
        } else {
            kept.insert((0, .infinity), at: 0)
        }
        // No tiny slice can come out of the end.
        while kept.count > 1, n - kept[kept.count - 1].frame < minGap / 2 { kept.removeLast() }
        while kept.count > maxSlices {
            let weakest = kept.indices.dropFirst().min { kept[$0].strength < kept[$1].strength }!
            kept.remove(at: weakest)
        }
        if kept.count < 3 { return even(frames: n, count: maxSlices, beatFrames: beatFrames) }
        return Result(cuts: kept.map(\.frame), even: false)
    }

    /// Equal parts: 16 (or fewer if the clip is very short: slices of at least 50 ms).
    public static func even(frames n: Int, count: Int = DrumCatalog.padCount, beatFrames: Double) -> Result {
        let k = max(1, min(count, n / 2400))
        return Result(cuts: (0..<k).map { $0 * n / k }, even: true)
    }

    /// First point of the onset near `center`. Envelope: the maximum of |x| in the previous
    /// 10 ms (it rises on the very sample of the hit and has no dips in the tail of a low
    /// kick, which would otherwise look like silences). The onset is where it passes the prior level plus
    /// 5 % of the rise. Returns the cut (a bit earlier, at a zero crossing) and the rise,
    /// or nil if nothing rises there.
    static func refine(_ x: [Float], around center: Int, sampleRate sr: Double) -> (cut: Int, rise: Float)? {
        let n = x.count
        let ms = sr / 1000
        let lo = max(0, center - Int(14 * ms)), hi = min(n, center + Int(14 * ms))
        guard hi - lo > 16 else { return nil }
        let hold = Int(10 * ms)
        let from = max(0, lo - hold)
        // Sliding maximum (deque): O(n).
        var env = [Float](repeating: 0, count: hi - from)
        var dq: [Int] = []
        dq.reserveCapacity(hold + 1)
        var head = 0
        for i in from..<hi {
            let v = abs(x[i])
            while dq.count > head, abs(x[dq[dq.count - 1]]) <= v { dq.removeLast() }
            dq.append(i)
            if dq[head] <= i - hold { head += 1 }
            env[i - from] = abs(x[dq[head]])
        }
        func e(_ i: Int) -> Float { env[i - from] }
        var peak: Float = 0, peakAt = lo
        for i in lo..<hi where e(i) > peak { peak = e(i); peakAt = i }
        // Prior level: the lowest of the envelope before the peak (the tail of the previous hit).
        var base = peak, minAt = lo
        for i in lo..<peakAt where e(i) <= base { base = e(i); minAt = i }
        guard peak > base * 1.6 + 1e-4 else { return nil }
        let thr = base + 0.05 * (peak - base)
        var onset = minAt
        while onset < peakAt, e(onset) < thr { onset += 1 }
        return (zeroCrossing(x, before: max(0, onset - Int(preroll * sr)), within: Int(zeroSearch * sr)), peak - base)
    }

    /// The nearest zero crossing before `f` (or `f` if there is none nearby).
    static func zeroCrossing(_ x: [Float], before f: Int, within: Int) -> Int {
        guard f > 0, f < x.count else { return max(0, min(f, x.count - 1)) }
        var i = f
        while i > max(0, f - within) {
            if x[i] == 0 || (x[i] > 0) != (x[i - 1] > 0) { return i }
            i -= 1
        }
        return f
    }

    /// Places `starts` (in clip beats) on frames of a clip with `frames` frames and
    /// `beats` beats. To cut the same clip again after a tempo change: the cut goes
    /// right on its beat (not on a zero crossing), so the lesson keeps matching the
    /// clip to the frame; the 0.2 ms fade-in avoids the click.
    public static func frames(atBeats starts: [Double], frames n: Int, beats: Double) -> [Int] {
        guard beats > 0, n > 0 else { return [0] }
        let per = Double(n) / beats
        var out: [Int] = []
        for (i, b) in starts.enumerated() {
            let c = i == 0 ? 0 : Int((b * per).rounded())
            if let last = out.last, c <= last { out.append(last + 1) } else { out.append(min(n - 1, c)) }
        }
        return out
    }

    /// The slices of a clip between cuts (the last, to the end), with a minimal fade-in
    /// and a short fade-out: the cut is right before the next onset.
    public static func cut(_ clip: ClipBuffer, at cuts: [Int], sampleRate sr: Double) -> [StereoBuffer] {
        var out: [StereoBuffer] = []
        for (i, a) in cuts.enumerated() {
            let b = i + 1 < cuts.count ? cuts[i + 1] : clip.frames
            guard b > a else { continue }
            var buf = StereoBuffer(frames: b - a, sampleRate: sr)
            buf.left.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: clip.left + a, count: b - a) }
            buf.right.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: clip.right + a, count: b - a) }
            DrumKits.fadeEdges(&buf, fadeIn: 0.0002, fadeOut: 0.002)
            out.append(buf)
        }
        return out
    }

    /// Waveform of a slice: `points` peaks from 0 to 255 (relative to the clip peak).
    public static func waveform(_ b: StereoBuffer, points: Int = 24, reference: Float) -> [UInt8] {
        guard b.frames > 0, reference > 0 else { return [] }
        let per = max(1, b.frames / points)
        return (0..<points).map { p in
            let a = p * per, e = min(b.frames, a + per)
            guard a < e else { return 0 }
            var m: Float = 0
            for i in a..<e { m = max(m, abs(b.left[i]), abs(b.right[i])) }
            return UInt8(max(0, min(255, (m / reference * 255).rounded())))
        }
    }
}

extension ClipBuffer {
    /// Mono mix of the clip (to analyze it).
    var mono: [Float] {
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames { out[i] = 0.5 * (left[i] + right[i]) }
        return out
    }

    /// Length in beats: that of the loop or, for a one-shot hit, how long it lasts at tempo `bpm`.
    func lengthBeats(bpm: Double, sampleRate: Double) -> Double {
        isLoop && beats > 0 ? beats : Double(frames) / sampleRate * bpm / 60
    }
}

extension DrumKits {
    /// A kit with the slices of a clip: pad i is slice i (in order), all in the same
    /// choke group, so played in order they sound like the clip.
    public static func sliceKit(of clip: ClipBuffer, cuts: [Int], name: String, sampleRate sr: Double)
        -> (kit: DrumKitBuffer, waves: [[UInt8]]) {
        let n = DrumCatalog.padCount
        let parts = Slicer.cut(clip, at: cuts, sampleRate: sr)
        var buffers = [StereoBuffer?](repeating: nil, count: n)
        var waves = [[UInt8]](repeating: [], count: n)
        var ref: Float = 0
        for i in 0..<clip.frames { ref = max(ref, abs(clip.left[i]), abs(clip.right[i])) }
        for (i, p) in parts.prefix(n).enumerated() {
            buffers[i] = p
            waves[i] = Slicer.waveform(p, reference: ref)
        }
        let names = (0..<n).map { $0 < parts.count ? "Slice \($0 + 1)" : "" }
        let kit = DrumKitBuffer(name: slicePrefix + name, buffers: buffers, names: names,
                                chokes: Array(repeating: 1, count: n), semis: Array(repeating: 0, count: n),
                                gains: Array(repeating: 1, count: n), pitched: false)
        return (kit, waves)
    }
}
