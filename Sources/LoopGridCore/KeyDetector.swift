import Foundation

public struct KeyEstimate: Codable, Sendable {
    public var key: MusicalKey
    /// Pearson correlation with the winning profile, -1...1.
    public var score: Double
    /// Difference from the second key.
    public var margin: Double
    /// "alta" | "media" | "baja"
    public var confidence: String
    public var profile: String
    /// Normalized mean chroma (maximum 1), index 0 = C.
    public var chroma: [Double]
    public var top: [Ranked]
    /// Harmonic fraction of the energy, 0...1 (see `KeyDetector.analyzeChroma`).
    public var tonalness: Double
    /// If the relative major/minor tie was broken by the bass, why.
    public var tieBreak: String?

    public struct Ranked: Codable, Sendable {
        public var key: String
        public var score: Double
    }

    public var isReliable: Bool { confidence != "baja" }
}

/// Key from chroma + Krumhansl-Kessler or Temperley profiles.
///
/// Ported from extensions/clip-key (chroma.ts and theory.ts), where it was tuned
/// with real bass loops: long window to resolve the low end, band from
/// A1 and subharmonic summation so the 3rd and 5th harmonics don't invent notes.
public enum KeyDetector {
    public static let chromaVersion = 2

    public struct Profile: Sendable {
        public let id: String
        public let major: [Double]
        public let minor: [Double]
    }

    public static let krumhansl = Profile(
        id: "krumhansl",
        major: [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88],
        minor: [6.33, 2.68, 3.52, 5.38, 2.6, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    )
    public static let temperley = Profile(
        id: "temperley",
        major: [5.0, 2.0, 3.5, 2.0, 4.5, 4.0, 2.0, 4.5, 2.0, 3.5, 1.5, 4.0],
        minor: [5.0, 2.0, 3.5, 4.5, 2.0, 4.0, 2.0, 4.5, 3.5, 2.0, 1.5, 4.0]
    )
    public static func profile(_ id: String) -> Profile { id == "temperley" ? temperley : krumhansl }

    /// Default settings; the CLI changes them to test variants against the corpus.
    nonisolated(unsafe) public static var defaultParams = ChromaParams()
    nonisolated(unsafe) public static var defaultProfile = krumhansl

    public struct ChromaParams: Sendable {
        public var frameSize = 8192
        public var fMin = 55.0
        public var fMax = 2093.0
        public var fifthWeight = 0.5
        public var thirdWeight = 0.25
        public var maxFrames = 1500
        public init() {}
    }

    public struct ChromaResult: Sendable {
        /// Chroma of the harmonic part, maximum 1.
        public var chroma: [Double]
        /// Chroma of the low end only (55-220 Hz, no subharmonic summation), maximum 1.
        public var bass: [Double]
        /// Fraction of the energy that is harmonic (lines stable over time), 0...1.
        /// Drums give little; a pad or a bass, a lot.
        public var tonalness: Double
    }

    /// Chroma with harmonic/percussive separation by median filters (Fitzgerald, 2010):
    /// what holds over time is harmonic, what spreads across frequency is
    /// percussive. The chroma is computed from the harmonic part only, so a loop's
    /// drums don't muddy the key.
    public static func analyzeChroma(_ mono: [Float], sampleRate: Double, params: ChromaParams = ChromaParams()) -> ChromaResult {
        var frameSize = params.frameSize
        while frameSize > 1024 && mono.count < frameSize { frameSize /= 2 }
        let empty = ChromaResult(chroma: [Double](repeating: 0, count: 12), bass: [Double](repeating: 0, count: 12), tonalness: 0)
        guard mono.count >= frameSize else { return empty }

        let hop = frameSize / 2
        let frameCount = (mono.count - frameSize) / hop + 1
        let stride = max(1, Int((Double(frameCount) / Double(params.maxFrames)).rounded(.up)))

        // Bins inside the band and their pitch class with cos² weighting.
        let loBin = max(1, Int(params.fMin * Double(frameSize) / sampleRate))
        let hiBin = min(frameSize / 2 - 1, Int(params.fMax * Double(frameSize) / sampleRate) + 1)
        let bassHi = Int(220 * Double(frameSize) / sampleRate) + 1
        var binPc = [Int](repeating: -1, count: hiBin + 1)
        var binW = [Double](repeating: 0, count: hiBin + 1)
        for bin in loBin...hiBin {
            let freq = Double(bin) * sampleRate / Double(frameSize)
            guard freq >= params.fMin, freq <= params.fMax else { continue }
            let midi = 69 + 12 * log2(freq / 440)
            let nearest = midi.rounded()
            let w = pow(cos(Double.pi * abs(midi - nearest)), 2)
            if w < 0.05 { continue }
            binPc[bin] = ((Int(nearest) % 12) + 12) % 12
            binW[bin] = w
        }

        // Spectrogram of the band, skipping silence.
        var offsets: [Int] = []
        var energies: [Float] = []
        var f = 0
        while f < frameCount {
            let off = f * hop
            offsets.append(off)
            energies.append(DSP.rms(mono[off..<(off + frameSize)]))
            f += stride
        }
        let gate = (energies.max() ?? 0) * 0.01
        let fft = RealFFT(size: frameSize)
        var mags = [Float](repeating: 0, count: frameSize / 2)
        let nb = hiBin - loBin + 1
        var spec: [[Float]] = []
        for (i, off) in offsets.enumerated() where energies[i] > gate {
            fft.magnitudes(mono, offset: off, into: &mags)
            spec.append(Array(mags[loBin...hiBin]))
        }
        guard !spec.isEmpty else { return empty }

        // Medians over time (harmonic) and over frequency (percussive).
        let nf = spec.count
        let kt = 4, kf = 4
        func median(_ v: inout [Float]) -> Float {
            v.sort()
            return v[v.count / 2]
        }
        var harmonic = spec
        var percussive = spec
        var buf: [Float] = []
        for b in 0..<nb {
            for t in 0..<nf {
                buf.removeAll(keepingCapacity: true)
                for k in max(0, t - kt)...min(nf - 1, t + kt) { buf.append(spec[k][b]) }
                harmonic[t][b] = median(&buf)
            }
        }
        for t in 0..<nf {
            for b in 0..<nb {
                buf.removeAll(keepingCapacity: true)
                for k in max(0, b - kf)...min(nb - 1, b + kf) { buf.append(spec[t][k]) }
                percussive[t][b] = median(&buf)
            }
        }

        var chroma = [Double](repeating: 0, count: 12)
        var bass = [Double](repeating: 0, count: 12)
        var hEnergy = 0.0, total = 0.0
        for t in 0..<nf {
            var frame = [Double](repeating: 0, count: 12)
            for b in 0..<nb {
                let m = Double(spec[t][b])
                let h = Double(harmonic[t][b]), p = Double(percussive[t][b])
                let mask = (h * h) / max(h * h + p * p, 1e-20)
                total += m * m
                hEnergy += m * m * mask
                let bin = b + loBin
                let pc = binPc[bin]
                guard pc >= 0 else { continue }
                let v = m * mask * binW[bin]
                frame[pc] += v
                // Subharmonic summation: a note's 3rd harmonic is a fifth above and the 5th
                // a major third (two octaves) above; part of them is given back to their fundamental.
                frame[(pc + 5) % 12] += v * params.fifthWeight
                frame[(pc + 8) % 12] += v * params.thirdWeight
                if bin <= bassHi { bass[pc] += v }
            }
            let mx = frame.max() ?? 0
            guard mx > 0 else { continue }
            for pc in 0..<12 { chroma[pc] += frame[pc] / mx }
        }
        func norm(_ v: [Double]) -> [Double] {
            guard let mx = v.max(), mx > 0 else { return v }
            return v.map { $0 / mx }
        }
        return ChromaResult(chroma: norm(chroma), bass: norm(bass), tonalness: total > 0 ? hEnergy / total : 0)
    }

    public static func chroma(_ mono: [Float], sampleRate: Double, params: ChromaParams = ChromaParams()) -> [Double] {
        analyzeChroma(mono, sampleRate: sampleRate, params: params).chroma
    }

    static func rotate(_ profile: [Double], to pc: Int) -> [Double] {
        (0..<12).map { profile[(($0 - pc) % 12 + 12) % 12] }
    }

    public static func rank(_ chroma: [Double], profile: Profile) -> [(key: MusicalKey, score: Double)] {
        var out: [(MusicalKey, Double)] = []
        for mode in Mode.allCases {
            let base = mode == .major ? profile.major : profile.minor
            for pc in 0..<12 {
                out.append((MusicalKey(tonic: pc, mode: mode), DSP.pearson(chroma, rotate(base, to: pc))))
            }
        }
        return out.sorted { $0.1 > $1.1 }
    }

    /// Both are needed: margin over the second and good correlation in absolute terms.
    static func confidence(top: Double, margin: Double) -> String {
        if top < 0.55 { return "baja" }
        if margin >= 0.08 && top >= 0.72 { return "alta" }
        if margin >= 0.03 && top >= 0.6 { return "media" }
        return "baja"
    }

    /// Below this the material is treated as percussion: it isn't transposed.
    nonisolated(unsafe) public static var minTonalness = 0.35

    public static func detect(_ mono: [Float], sampleRate: Double, profile: Profile = defaultProfile,
                              params: ChromaParams = defaultParams) -> KeyEstimate {
        let c = analyzeChroma(mono, sampleRate: sampleRate, params: params)
        return estimate(fromChroma: c.chroma, bass: c.bass, tonalness: c.tonalness, profile: profile)
    }

    public static func estimate(fromChroma c: [Double], bass: [Double]? = nil, tonalness: Double = 1,
                                profile: Profile = krumhansl) -> KeyEstimate {
        var ranked = rank(c, profile: profile)
        var tieBreak: String?
        // Relative major/minor: same notes, profiles barely separate them. The low end decides:
        // in practice the bass leans on the tonic.
        if let bass, ranked.count > 1 {
            let a = ranked[0].key, b = ranked[1].key
            let relatives = a.mode != b.mode && (a.mode == .major ? (a.tonic + 9) % 12 == b.tonic : (a.tonic + 3) % 12 == b.tonic)
            if relatives, ranked[0].score - ranked[1].score < 0.2, bass[b.tonic] > bass[a.tonic] * 1.15 {
                ranked.swapAt(0, 1)
                tieBreak = "bass on \(NoteName.pitchClass(b.tonic)): \(ranked[0].key.short) rather than \(ranked[1].key.short)"
            }
        }
        let top = ranked[0].score
        let margin = abs(top - ranked[1].score)
        var conf = confidence(top: top, margin: max(margin, tieBreak != nil ? 0.08 : 0))
        if tonalness < minTonalness { conf = "baja" }
        return KeyEstimate(
            key: ranked[0].key, score: top, margin: margin,
            confidence: conf, profile: profile.id,
            chroma: c.map { ($0 * 1000).rounded() / 1000 },
            top: ranked.prefix(4).map { .init(key: $0.key.short, score: ($0.score * 1000).rounded() / 1000) },
            tonalness: (tonalness * 1000).rounded() / 1000, tieBreak: tieBreak
        )
    }

    // MARK: - Transposition

    /// Rotates a chroma as if the material went up `semitones`.
    static func transpose(_ chroma: [Double], _ semitones: Int) -> [Double] {
        (0..<12).map { chroma[(($0 - semitones) % 12 + 12) % 12] }
    }

    public struct Shift: Codable, Sendable {
        public var semitones: Int
        /// Fraction of the energy falling within the scale, 0...1.
        public var inScale: Double
        public var score: Double
    }

    /// Shift that puts the clip's chroma into the scale of `target`.
    ///
    /// It is NOT the difference between tonics: a loop in Am against a project in C major
    /// is already in the same scale and should stay at 0. The energy inside the
    /// scale is measured (tonic and fifth break ties) and each semitone is penalized, because
    /// moving a loop five semitones sounds worse than leaving it if the gain is marginal.
    public static func bestShift(chroma: [Double], target: MusicalKey, maxShift: Int = 6,
                                 penaltyPerSemitone: Double = 0.015) -> (best: Shift, table: [Shift]) {
        var mask = [Double](repeating: 0, count: 12)
        var weights = [Double](repeating: 0, count: 12)
        for interval in target.intervals {
            let pc = (target.tonic + interval) % 12
            mask[pc] = 1
            weights[pc] = 1 + (interval == 0 ? 0.3 : interval == 7 ? 0.15 : (interval == 3 || interval == 4) ? 0.1 : 0)
        }
        var table: [Shift] = []
        for n in -maxShift...maxShift {
            let rotated = transpose(chroma, n)
            let total = rotated.reduce(0, +)
            guard total > 0 else { table.append(Shift(semitones: n, inScale: 0, score: 0)); continue }
            var weighted = 0.0, inScale = 0.0
            for i in 0..<12 {
                weighted += rotated[i] * weights[i]
                inScale += rotated[i] * mask[i]
            }
            table.append(Shift(semitones: n, inScale: inScale / total,
                               score: weighted / total - penaltyPerSemitone * Double(abs(n))))
        }
        var best = table[0]
        for o in table {
            let better = o.score > best.score + 1e-9
            let tie = abs(o.score - best.score) <= 1e-9
            if better || (tie && abs(o.semitones) < abs(best.semitones)) { best = o }
        }
        return (best, table)
    }
}
