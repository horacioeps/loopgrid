import Foundation

/// Short fingerprint of a loop to tell whether two clips in a column sound almost the same.
///
/// Per sixteenth: energy in 8 bands (timbre over time), onsets in lows, mids and
/// highs (rhythm) and, per beat, the chroma (harmony). Grouped by bars of 16 sixteenths:
/// so a 1-bar loop is compared with each bar of a 4-bar one. It costs a few milliseconds per
/// loop and does not depend on tempo (measured in sixteenths of the loop itself).
public struct LoopPrint: Sendable, Equatable {
    public static let bands = 8
    public static let steps = 16
    /// Band edges, in Hz.
    static let edges: [Double] = [30, 120, 250, 500, 1000, 2000, 4000, 8000, 11_000]

    /// Per bar: dB per sixteenth and band (`paso * bands + banda`).
    public var energy: [[Float]]
    /// Per bar: onsets per sixteenth in lows, mids and highs (`paso * 3 + zona`).
    public var flux: [[Float]]
    /// Per bar: chroma of each beat (`tiempo * 12 + nota`), each beat normalized to 1.
    public var chroma: [[Float]]
    /// Per bar: mean level in dB.
    public var levelDb: [Float]

    public var bars: Int { energy.count }

    /// `framesPerBeat` and `beats` say where the sixteenths fall (from the audio itself).
    public static func make(_ mono: [Float], sampleRate: Double, framesPerBeat: Double, beats: Double) -> LoopPrint? {
        guard beats >= 1, framesPerBeat > 100, mono.count > 2048 else { return nil }
        // ~24 kHz is enough: half the work.
        let dec = sampleRate > 30_000 ? 2 : 1
        var x: [Float]
        if dec == 2 {
            x = [Float](repeating: 0, count: mono.count / 2)
            for i in 0..<x.count { x[i] = 0.5 * (mono[2 * i] + mono[2 * i + 1]) }
        } else {
            x = mono
        }
        let sr = sampleRate / Double(dec)
        let stepFrames = framesPerBeat / Double(dec) / 4
        let totalSteps = max(1, Int((beats * 4).rounded()))
        let size = 2048, hop = 512, half = size / 2
        let fft = RealFFT(size: size)
        let binHz = sr / Double(size)
        // Band and note of each bin.
        var bandOf = [Int](repeating: -1, count: half)
        var noteOf = [Int](repeating: -1, count: half)
        for i in 1..<half {
            let f = Double(i) * binHz
            if let b = (0..<bands).first(where: { f >= edges[$0] && f < edges[$0 + 1] }) { bandOf[i] = b }
            if f >= 80, f <= 2500 {
                let midi = 69 + 12 * log2(f / 440)
                noteOf[i] = ((Int(midi.rounded()) % 12) + 12) % 12
            }
        }
        var power = [Double](repeating: 0, count: totalSteps * bands)
        var chromaSteps = [Double](repeating: 0, count: totalSteps * 12)
        var counts = [Int](repeating: 0, count: totalSteps)
        var mags = [Float](repeating: 0, count: half)
        var offset = 0
        let usable = min(x.count, Int(Double(totalSteps) * stepFrames))
        while offset + hop <= usable {
            let center = Double(offset + size / 2)
            let s = min(totalSteps - 1, Int(center / stepFrames))
            fft.magnitudes(x, offset: offset, into: &mags)
            counts[s] += 1
            for i in 1..<half {
                let m = Double(mags[i])
                if bandOf[i] >= 0 { power[s * bands + bandOf[i]] += m * m }
                if noteOf[i] >= 0 { chromaSteps[s * 12 + noteOf[i]] += m }
            }
            offset += hop
        }
        // Steps with no frame (very fast loops): they copy the previous one.
        for s in 0..<totalSteps where counts[s] == 0 {
            let p = s > 0 ? s - 1 : (1..<totalSteps).first { counts[$0] > 0 } ?? 0
            for b in 0..<bands { power[s * bands + b] = power[p * bands + b] }
            for n in 0..<12 { chromaSteps[s * 12 + n] = chromaSteps[p * 12 + n] }
            counts[s] = max(1, counts[p])
        }
        var db = [Float](repeating: -100, count: totalSteps * bands)
        var total = [Double](repeating: 0, count: totalSteps)
        for s in 0..<totalSteps {
            for b in 0..<bands {
                let p = power[s * bands + b] / Double(max(1, counts[s])) / Double(size)
                total[s] += p
                db[s * bands + b] = Float(10 * log10(p + 1e-10))
            }
        }
        // Bars of 16 sixteenths; if the loop is short or does not fit, it repeats (it is a loop).
        let barCount = max(1, Int((Double(totalSteps) / Double(steps)).rounded(.down)))
        var out = LoopPrint(energy: [], flux: [], chroma: [], levelDb: [])
        for bar in 0..<barCount {
            var e = [Float](repeating: 0, count: steps * bands)
            var fl = [Float](repeating: 0, count: steps * 3)
            var ch = [Float](repeating: 0, count: 4 * 12)
            var lv = 0.0
            for k in 0..<steps {
                let s = (bar * steps + k) % totalSteps
                let prev = (s - 1 + totalSteps) % totalSteps
                for b in 0..<bands { e[k * bands + b] = db[s * bands + b] }
                for z in 0..<3 {
                    let range = z == 0 ? 0..<2 : z == 1 ? 2..<5 : 5..<bands
                    var up: Float = 0
                    for b in range { up += max(0, db[s * bands + b] - db[prev * bands + b]) }
                    fl[k * 3 + z] = up / Float(range.count)
                }
                for n in 0..<12 { ch[(k / 4) * 12 + n] += Float(chromaSteps[s * 12 + n]) }
                lv += total[s]
            }
            for beat in 0..<4 {
                let sum = (0..<12).reduce(Float(0)) { $0 + ch[beat * 12 + $1] }
                if sum > 0 { for n in 0..<12 { ch[beat * 12 + n] /= sum } }
            }
            out.energy.append(e)
            out.flux.append(fl)
            out.chroma.append(ch)
            out.levelDb.append(Float(10 * log10(lv / Double(steps) + 1e-10)))
        }
        return out
    }

    /// From a clip already stretched to the session tempo (what plays).
    public static func make(_ clip: ClipBuffer, sampleRate: Double) -> LoopPrint? {
        guard clip.isLoop, clip.beats >= 1, clip.frames > 0 else { return nil }
        var mono = [Float](repeating: 0, count: clip.frames)
        for i in 0..<clip.frames { mono[i] = 0.5 * (clip.left[i] + clip.right[i]) }
        return make(mono, sampleRate: sampleRate, framesPerBeat: Double(clip.frames) / clip.beats, beats: clip.beats)
    }

    /// From the original audio with its analysis (the tempo and bars LoopGrid uses).
    public static func make(_ buffer: StereoBuffer, analysis: SampleAnalysis) -> LoopPrint? {
        guard analysis.kind == .loop, let t = analysis.tempo, t.bpm > 0 else { return nil }
        let beats = Double(t.beats ?? max(1, Int((buffer.duration * t.bpm / 60).rounded())))
        return make(buffer.mono, sampleRate: buffer.sampleRate, framesPerBeat: 60 / t.bpm * buffer.sampleRate, beats: beats)
    }
}

/// Near duplicate clips within a column.
public enum NearDuplicates {
    /// Above this, “near duplicate”. Calibrated with the song sessions (`LoopGrid dupes --todas`):
    /// against the fine measure, ~80 % of what is flagged really is a near duplicate and ~85 % of the
    /// real ones are found; in v3 (made to be diverse) it flags ~1.5 % of pairs, in v1 ~12 %.
    public static var threshold = 0.85

    public struct Parts: Sendable, Equatable {
        public var rhythm = 0.0, envelope = 0.0, timbre = 0.0, harmony = 0.0, level = 0.0
        public var total = 0.0
    }

    static func clamp(_ v: Double) -> Double { min(1, max(0, v)) }

    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in 0..<min(a.count, b.count) {
            ab += Double(a[i]) * Double(b[i]); aa += Double(a[i]) * Double(a[i]); bb += Double(b[i]) * Double(b[i])
        }
        return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : (aa == 0 && bb == 0 ? 1 : 0)
    }

    /// One bar against another (each part 0...1).
    static func bar(_ a: LoopPrint, _ i: Int, _ b: LoopPrint, _ j: Int, tonal: Bool) -> Parts {
        let nb = LoopPrint.bands, ns = LoopPrint.steps
        let ea = a.energy[i], eb = b.energy[j]
        // Timbre: mean dB per band, without the level.
        var ma = [Double](repeating: 0, count: nb), mb = [Double](repeating: 0, count: nb)
        for k in 0..<ns { for x in 0..<nb { ma[x] += Double(ea[k * nb + x]); mb[x] += Double(eb[k * nb + x]) } }
        for x in 0..<nb { ma[x] /= Double(ns); mb[x] /= Double(ns) }
        let la = ma.reduce(0, +) / Double(nb), lb = mb.reduce(0, +) / Double(nb)
        var d2 = 0.0
        for x in 0..<nb { let d = (ma[x] - la) - (mb[x] - lb); d2 += d * d }
        var p = Parts()
        p.timbre = clamp(1 - (d2 / Double(nb)).squareRoot() / 8)
        // Envelope: how each band moves within the bar (correlation of its departure from its mean).
        var ra = [Float](repeating: 0, count: ns * nb), rb = ra
        for k in 0..<ns {
            for x in 0..<nb {
                // Almost empty bands do not count (noise).
                let wa: Float = ma[x] > la - 25 ? 1 : 0, wb: Float = mb[x] > lb - 25 ? 1 : 0
                let w = min(wa, wb)
                ra[k * nb + x] = w * (ea[k * nb + x] - Float(ma[x]))
                rb[k * nb + x] = w * (eb[k * nb + x] - Float(mb[x]))
            }
        }
        p.envelope = clamp(cosine(ra, rb))
        p.rhythm = clamp((cosine(a.flux[i], b.flux[j]) - 0.3) / 0.7)
        p.harmony = tonal ? clamp((cosine(a.chroma[i], b.chroma[j]) - 0.6) / 0.4) : 0
        p.level = clamp(1 - Double(abs(a.levelDb[i] - b.levelDb[j])) / 10)
        // Weights fitted against a fine measure (48-band spectrogram at 10 ms) on 12 sessions:
        // the envelope says the most; harmony separates riffs with the same rhythm and other notes.
        p.total = tonal
            ? 0.15 * p.rhythm + 0.5 * p.envelope + 0.1 * p.timbre + 0.2 * p.harmony + 0.05 * p.level
            : 0.3 * p.rhythm + 0.5 * p.envelope + 0.15 * p.timbre + 0.05 * p.level
        return p
    }

    /// Similarity between two loops: each bar of one against the most similar bar of the other, in
    /// both directions (a 1-bar loop inside another of 4 scores high, not 1).
    public static func similarity(_ a: LoopPrint, _ b: LoopPrint, tonal: Bool) -> Parts {
        guard a.bars > 0, b.bars > 0 else { return Parts() }
        var S = [[Parts]](repeating: [Parts](repeating: Parts(), count: b.bars), count: a.bars)
        for i in 0..<a.bars { for j in 0..<b.bars { S[i][j] = bar(a, i, b, j, tonal: tonal) } }
        var out = Parts()
        func add(_ p: Parts, _ w: Double) {
            out.rhythm += w * p.rhythm; out.envelope += w * p.envelope; out.timbre += w * p.timbre
            out.harmony += w * p.harmony; out.level += w * p.level; out.total += w * p.total
        }
        let wa = 0.5 / Double(a.bars), wb = 0.5 / Double(b.bars)
        for i in 0..<a.bars { add(S[i].max { $0.total < $1.total }!, wa) }
        for j in 0..<b.bars { add((0..<a.bars).map { S[$0][j] }.max { $0.total < $1.total }!, wb) }
        return out
    }

    /// The earlier clip that one in a column resembles most.
    public struct Mark: Sendable, Equatable {
        public var of: Int
        public var similarity: Double
        public var pct: Int { Int((similarity * 100).rounded()) }
    }

    /// For each scene, the clip of an earlier scene that it resembles above the threshold
    /// (the first of each group stays unflagged).
    public static func marks(_ column: [LoopPrint?], tonal: Bool, threshold: Double = NearDuplicates.threshold) -> [Mark?] {
        var out = [Mark?](repeating: nil, count: column.count)
        for s in column.indices {
            guard let b = column[s] else { continue }
            var best: Mark?
            for r in 0..<s {
                guard let a = column[r] else { continue }
                let v = similarity(a, b, tonal: tonal).total
                if v >= threshold, v > (best?.similarity ?? -1) { best = Mark(of: r, similarity: v) }
            }
            out[s] = best
        }
        return out
    }

    /// The highest similarity of a clip with any of the others in the list.
    public static func maxSimilarity(_ p: LoopPrint, to others: [LoopPrint], tonal: Bool) -> Double {
        others.map { similarity(p, $0, tonal: tonal).total }.max() ?? 0
    }
}
