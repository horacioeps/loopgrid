import Foundation

/// Fingerprints of a sample, like those of molecules (ECFP, MACCS): five small vectors, each
/// looks at one thing, and they are compared separately. All runs to tempo: the grid is sixteenths
/// of the analysis BPM (120 if it has none) counted from the start of the file.
///
/// - Rhythmic: attack strength in 16 sixteenths (1 folded bar) in 3 bands → bits and counts, Tanimoto.
/// - Timbral: MFCC 1–12, mean and deviation → cosine.
/// - Harmonic: mean chroma and per bar (up to 4) → correlation with the best rotation (transposable).
/// - Dynamic: level per sixteenth (up to 4 bars), normalized → correlation.
/// - Exact: 16 bits per sixteenth Chromaprint-style (sign of the energy differences between
///   neighboring bands and consecutive frames) → equal bits at best offset. Volume or fixed EQ don't alter it.
public struct Fingerprints: Codable, Sendable, Equatable {
    /// Bump it if the computation changes (it goes inside the index version).
    public static let version = 1
    public static let rhythmBands = 3
    public static let rhythmSteps = 16
    public static let dynamicSteps = 64
    public static let exactSteps = 64
    public static let maxBars = 4

    /// 3 bands (lows < 150 Hz, mids, highs > 2.5 kHz) × 16 sixteenths, 0…255.
    public var rhythm: Data
    /// 12 means and 12 deviations of MFCC 1–12 (Int8; means ×2, deviations ×4).
    public var timbre: Data
    /// 12 of mean chroma and 12 for each bar (1–4), 0…255 (C, C#, D…).
    public var chroma: Data
    /// 64 sixteenths of normalized level (128 = the mean; all 128 = flat).
    public var dynamics: Data
    /// One UInt16 per sixteenth (up to 64).
    public var exact: Data

    enum CodingKeys: String, CodingKey { case rhythm = "r", timbre = "t", chroma = "h", dynamics = "d", exact = "x" }

    public var bytes: Int { rhythm.count + timbre.count + chroma.count + dynamics.count + exact.count }

    // MARK: - Fingerprint types and weights

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case ritmo, timbre, armonia, dinamica, exacto

        public var title: String {
            switch self {
            case .ritmo: return "Rhythm"
            case .timbre: return "Timbre"
            case .armonia: return "Harmony"
            case .dinamica: return "Dynamics"
            case .exacto: return "Exact"
            }
        }

        /// «ritmo», «rítmica», «rhythm»…
        public static func parse(_ s: String) -> Kind? {
            let t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            if t.hasPrefix("rit") || t.hasPrefix("rhy") { return .ritmo }
            if t.hasPrefix("tim") { return .timbre }
            if t.hasPrefix("arm") || t.hasPrefix("har") || t.hasPrefix("ton") { return .armonia }
            if t.hasPrefix("din") || t.hasPrefix("dyn") || t.hasPrefix("env") { return .dinamica }
            if t.hasPrefix("exa") || t.hasPrefix("cop") || t.hasPrefix("aud") { return .exacto }
            return nil
        }
    }

    /// Weight of each fingerprint, from −1 to 1. Positive: be similar. Negative: be different.
    /// 0: doesn't matter.
    public struct Weights: Sendable, Equatable, Codable {
        public var rhythm: Double
        public var timbre: Double
        public var harmony: Double
        public var dynamics: Double
        public var exact: Double

        public init(rhythm: Double = 0, timbre: Double = 0, harmony: Double = 0, dynamics: Double = 0, exact: Double = 0) {
            self.rhythm = rhythm
            self.timbre = timbre
            self.harmony = harmony
            self.dynamics = dynamics
            self.exact = exact
        }

        /// The usual mix (that of `Similarity`, which looks mostly at timbre and density).
        public static let standard = Weights(rhythm: 0.35, timbre: 0.45, harmony: 0.1, dynamics: 0.1, exact: 0)
        /// “Same rhythm, other timbre”.
        public static let sameRhythmOtherTimbre = Weights(rhythm: 1, timbre: -0.5)
        /// “Same harmony in any key”.
        public static let sameHarmony = Weights(harmony: 1)
        /// “Near duplicates”.
        public static let copies = Weights(exact: 1)

        public static func only(_ k: Kind) -> Weights {
            var w = Weights()
            w[k] = 1
            return w
        }

        public subscript(_ k: Kind) -> Double {
            get {
                switch k {
                case .ritmo: return rhythm
                case .timbre: return timbre
                case .armonia: return harmony
                case .dinamica: return dynamics
                case .exacto: return exact
                }
            }
            set {
                switch k {
                case .ritmo: rhythm = newValue
                case .timbre: timbre = newValue
                case .armonia: harmony = newValue
                case .dinamica: dynamics = newValue
                case .exacto: exact = newValue
                }
            }
        }

        public var isZero: Bool { Kind.allCases.allSatisfy { self[$0] == 0 } }

        /// «ritmo=0.7,timbre=0.3» (also «ritmo:0.7 timbre:-0.3»). Whatever isn't said is worth 0.
        public static func parse(_ text: String) -> Weights? {
            var w = Weights()
            var any = false
            for part in text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" }) {
                let kv = part.split(whereSeparator: { $0 == "=" || $0 == ":" })
                guard let k = kv.first.flatMap({ Kind.parse(String($0)) }) else { return nil }
                let v = kv.count > 1 ? Double(kv[1].replacingOccurrences(of: ",", with: ".")) : 1
                guard let v else { return nil }
                w[k] = max(-1, min(1, v))
                any = true
            }
            return any ? w : nil
        }

        public var text: String {
            Kind.allCases.filter { self[$0] != 0 }.map { "\($0.rawValue)=\(String(format: "%g", self[$0]))" }.joined(separator: ",")
        }
    }

    // MARK: - Comparison

    /// How similar they are, per fingerprint (0…1) and in total with given weights.
    public struct Match: Sendable, Equatable {
        /// Average of Tanimoto on bits and on counts.
        public var rhythm = 0.0
        public var rhythmBits = 0.0
        public var rhythmCounts = 0.0
        public var timbre = 0.0
        /// With the best chroma rotation.
        public var harmony = 0.0
        /// Without transposing.
        public var harmonySameKey = 0.0
        /// Semitones `b` is above `a` (−5…+6): “same harmony +3 semitones”.
        public var shift = 0
        /// Both have clear harmony (not drums or noise).
        public var tonal = false
        public var dynamics = 0.0
        public var exact = 0.0
        /// Proportion of equal bits at the best offset (0.5 is chance).
        public var exactBits = 0.0
        /// Offset of that best case, in sixteenths.
        public var exactOffset = 0
        /// Mix according to the weights, 0…1.
        public var total = 0.0

        public subscript(_ k: Kind) -> Double {
            switch k {
            case .ritmo: return rhythm
            case .timbre: return timbre
            case .armonia: return harmony
            case .dinamica: return dynamics
            case .exacto: return exact
            }
        }

        static func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

        /// Short phrases for the UI: what weighs most first, “same harmony +3 semitones”.
        public func reasons(_ w: Weights = .standard) -> [String] {
            var out: [String] = []
            let order = Kind.allCases.sorted { abs(w[$0]) > abs(w[$1]) }
            for k in order {
                let s = self[k]
                let level = s >= 0.8 ? "almost the same" : s >= 0.6 ? "similar" : s >= 0.4 ? "somewhat similar" : "different"
                switch k {
                case .ritmo:
                    out.append("rhythm \(level) (\(Self.pct(rhythm)))")
                case .timbre:
                    out.append("timbre \(level) (\(Self.pct(timbre)))")
                case .armonia:
                    if !tonal { if w.harmony != 0 { out.append("unclear harmony") }; continue }
                    if harmony >= 0.6 {
                        out.append(shift == 0 ? "same harmony, same key (\(Self.pct(harmony)))"
                                              : "same harmony \(shift > 0 ? "+" : "")\(shift) semitones (\(Self.pct(harmony)))")
                    } else {
                        out.append("harmony \(level) (\(Self.pct(harmony)))")
                    }
                case .dinamica:
                    out.append("dynamics \(level) (\(Self.pct(dynamics)))")
                case .exacto:
                    if exact >= 0.8 { out.append("almost exact copy (\(Self.pct(exactBits)) bits)") }
                    else if w.exact != 0 { out.append("audio \(exact >= 0.4 ? "somewhat similar" : "different") (\(Self.pct(exactBits)) bits)") }
                }
            }
            return out
        }
    }

    /// The function used by search, the CLI and the near-duplicate clip detector.
    public static func similarity(_ a: Fingerprints, _ b: Fingerprints, weights: Weights = .standard) -> Match {
        var m = Match()
        // Rhythm.
        let (bits, counts) = rhythmTanimoto(a.rhythm, b.rhythm)
        m.rhythmBits = bits
        m.rhythmCounts = counts
        m.rhythm = 0.5 * bits + 0.5 * counts
        m.timbre = timbreSimilarity(a.timbre, b.timbre)
        let h = harmony(a.chroma, b.chroma)
        m.harmony = h.score
        m.harmonySameKey = h.sameKey
        m.shift = h.shift
        m.tonal = isTonal(a.chroma) && isTonal(b.chroma)
        m.dynamics = dynamicsSimilarity(a.dynamics, b.dynamics)
        let x = exactMatch(a.exact, b.exact)
        m.exactBits = x.fraction
        m.exactOffset = x.offset
        m.exact = max(0, min(1, (x.fraction - 0.62) / (0.93 - 0.62)))
        m.total = total(m, weights)
        return m
    }

    /// With the index measures: nil if either lacks fingerprints.
    public static func similarity(_ a: SampleFeatures, _ b: SampleFeatures, weights: Weights = .standard) -> Match? {
        guard let fa = a.fp, let fb = b.fp else { return nil }
        return similarity(fa, fb, weights: weights)
    }

    /// Weighted average: negative weights reward what is different (1 − s).
    public static func total(_ m: Match, _ w: Weights) -> Double {
        var sum = 0.0, norm = 0.0
        for k in Kind.allCases {
            let wk = w[k]
            guard wk != 0 else { continue }
            // Without clear harmony, harmony says nothing: it counts by half.
            let s = k == .armonia && !m.tonal ? 0.5 * m[k] : m[k]
            sum += wk > 0 ? wk * s : -wk * (1 - s)
            norm += abs(wk)
        }
        return norm > 0 ? sum / norm : 0
    }

    public struct Neighbor: Sendable {
        public var entry: SampleFeatures
        public var match: Match
    }

    /// The `count` most similar by the weights (those without fingerprints don't enter).
    public static func nearest(to q: SampleFeatures, in entries: [SampleFeatures], weights: Weights, count: Int,
                               where keep: (SampleFeatures) -> Bool = { _ in true }) -> [Neighbor] {
        guard let fq = q.fp else { return [] }
        var scored: [(Double, Int, Match)] = []
        for (i, e) in entries.enumerated() where keep(e) {
            guard let fe = e.fp else { continue }
            let m = similarity(fq, fe, weights: weights)
            scored.append((m.total, i, m))
        }
        scored.sort { $0.0 > $1.0 || $0.0 == $1.0 && $0.1 < $1.1 }
        return scored.prefix(count).map { Neighbor(entry: entries[$0.1], match: $0.2) }
    }

    // MARK: Comparisons for each fingerprint

    /// Average of the bands separately and of all together (the max of the three in each
    /// sixteenth): with another kit the snare may fall in another band, but the pattern is the same.
    static func rhythmTanimoto(_ a: Data, _ b: Data) -> (bits: Double, counts: Double) {
        guard a.count == b.count, a.count == rhythmBands * rhythmSteps else { return (0, 0) }
        func combined(_ d: Data) -> Data {
            Data((0..<rhythmSteps).map { s in (0..<rhythmBands).map { d[$0 * rhythmSteps + s] }.max() ?? 0 })
        }
        let bands = tanimoto(a, b), all = tanimoto(combined(a), combined(b))
        return (0.5 * (bands.bits + all.bits), 0.5 * (bands.counts + all.counts))
    }

    static func tanimoto(_ a: Data, _ b: Data) -> (bits: Double, counts: Double) {
        guard a.count == b.count, !a.isEmpty else { return (0, 0) }
        var inter = 0, union = 0
        var mn = 0.0, mx = 0.0
        for i in 0..<a.count {
            let x = a[i], y = b[i]
            let bx = x >= bitThreshold, by = y >= bitThreshold
            if bx && by { inter += 1 }
            if bx || by { union += 1 }
            mn += Double(min(x, y))
            mx += Double(max(x, y))
        }
        // Two with no attacks at all (a pad and another pad): equal in rhythm.
        return (union == 0 ? 1 : Double(inter) / Double(union), mx == 0 ? 1 : mn / mx)
    }

    /// An attack counts as a bit if it reaches 45 % of the strongest of its band.
    static let bitThreshold: UInt8 = 115

    /// Bits of the rhythmic fingerprint (`bandas × 16`), to show it.
    public var rhythmBits: [Bool] { rhythm.map { $0 >= Self.bitThreshold } }

    static func int8s(_ d: Data) -> [Double] { d.map { Double(Int8(bitPattern: $0)) } }

    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in 0..<min(a.count, b.count) { ab += a[i] * b[i]; aa += a[i] * a[i]; bb += b[i] * b[i] }
        return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : (aa == 0 && bb == 0 ? 1 : 0)
    }

    static func pearson(_ a: [Double], _ b: [Double]) -> Double? {
        let n = min(a.count, b.count)
        guard n > 1 else { return nil }
        let ma = a.prefix(n).reduce(0, +) / Double(n), mb = b.prefix(n).reduce(0, +) / Double(n)
        var ab = 0.0, aa = 0.0, bb = 0.0
        for i in 0..<n { let x = a[i] - ma, y = b[i] - mb; ab += x * y; aa += x * x; bb += y * y }
        guard aa > 1e-12, bb > 1e-12 else { return nil }
        return ab / (aa * bb).squareRoot()
    }

    /// Weighting of each MFCC: high ones vary less, so they weigh more (like “liftering”).
    static let lifter: [Double] = (1...12).map { pow(Double($0), 0.6) }

    /// Cosine of the means (with lifter), distance between the means and similarity of the
    /// deviations, mapped to 0…1. The cosine only looks at the spectrum shape (almost all
    /// drums fall off toward the highs alike): the distance separates one kit from another.
    static func timbreSimilarity(_ a: Data, _ b: Data) -> Double {
        guard a.count == 24, b.count == 24 else { return 0 }
        let x = int8s(a), y = int8s(b)
        let ma = (0..<12).map { x[$0] / 2 * lifter[$0] }, mb = (0..<12).map { y[$0] / 2 * lifter[$0] }
        let cos = cosine(ma, mb)
        var d2 = 0.0
        for i in 0..<12 { let d = (x[i] - y[i]) / 2; d2 += d * d }
        var diff = 0.0, sum = 0.0
        for i in 12..<24 { diff += abs(x[i] - y[i]); sum += x[i] + y[i] }
        let std = sum > 0 ? 1 - diff / sum : 1
        // A cosine of 0.5 or less is already another timbre; 3 MFCC units of distance, quite different.
        let c = max(0, (cos - 0.5) / 0.5)
        let e = exp(-d2 / 9)
        return max(0, min(1, 0.25 * c + 0.6 * e + 0.15 * std))
    }

    static func chromaVectors(_ d: Data) -> [[Double]] {
        let v = d.map(Double.init)
        return stride(from: 0, to: v.count - 11, by: 12).map { Array(v[$0..<($0 + 12)]) }
    }

    /// The chroma has notes that stand out (if flat, harmony says nothing).
    static func isTonal(_ d: Data) -> Bool {
        guard d.count >= 12 else { return false }
        let v = d.prefix(12).map(Double.init)
        let mean = v.reduce(0, +) / 12
        guard mean > 0 else { return false }
        let sd = (v.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 12).squareRoot()
        return sd / mean > 0.35
    }

    /// Chroma correlation with the best rotation: mean (60 %) and per bar (40 %).
    static func harmony(_ a: Data, _ b: Data) -> (score: Double, sameKey: Double, shift: Int) {
        let va = chromaVectors(a), vb = chromaVectors(b)
        guard let ma = va.first, let mb = vb.first else { return (0, 0, 0) }
        let ba = Array(va.dropFirst()), bb = Array(vb.dropFirst())
        func rot(_ v: [Double], _ r: Int) -> [Double] { (0..<12).map { v[($0 + r) % 12] } }
        func score(_ r: Int) -> Double {
            let mean = pearson(ma, rot(mb, r)) ?? 0
            var seq = mean
            let n = max(ba.count, bb.count)
            if n > 0, !ba.isEmpty, !bb.isEmpty {
                var s = 0.0
                for i in 0..<n { s += pearson(ba[i % ba.count], rot(bb[i % bb.count], r)) ?? 0 }
                seq = s / Double(n)
            }
            return max(0, 0.6 * mean + 0.4 * seq)
        }
        var best = (score: -1.0, r: 0)
        for r in 0..<12 {
            let s = score(r)
            if s > best.score + 1e-9 { best = (s, r) }
        }
        return (best.score, score(0), shortestShift(best.r) == -6 ? 6 : shortestShift(best.r))
    }

    static func dynamicsSimilarity(_ a: Data, _ b: Data) -> Double {
        let flatA = a.allSatisfy { $0 == 128 }, flatB = b.allSatisfy { $0 == 128 }
        if flatA && flatB { return 1 }
        if flatA || flatB { return 0.2 }
        return max(0, pearson(a.map(Double.init), b.map(Double.init)) ?? 0)
    }

    static func words(_ d: Data) -> [UInt16] {
        stride(from: 0, to: d.count - 1, by: 2).map { UInt16(d[$0]) | UInt16(d[$0 + 1]) << 8 }
    }

    /// Equal bits at the best circular offset (loops wrap around).
    static func exactMatch(_ a: Data, _ b: Data) -> (fraction: Double, offset: Int) {
        let wa = words(a), wb = words(b)
        let n = min(wa.count, wb.count)
        guard n > 0 else { return (0.5, 0) }
        var best = (0, 0)
        for s in 0..<wb.count {
            var same = 0
            for i in 0..<n { same += 16 - (wa[i] ^ wb[(i + s) % wb.count]).nonzeroBitCount }
            if same > best.0 { best = (same, s) }
        }
        let off = best.1 > wb.count / 2 ? best.1 - wb.count : best.1
        return (Double(best.0) / Double(16 * n), off)
    }

    // MARK: - Computation

    /// From mono audio. `bpm` and `beats` from the analysis; without tempo, grid at 120.
    public static func compute(_ mono: [Float], sampleRate sr: Double, bpm: Double?, beats: Double?) -> Fingerprints {
        let tempo = (bpm ?? 0) > 20 ? bpm! : 120
        let stepSec = 60 / tempo / 4
        let duration = Double(mono.count) / sr
        let totalSteps = max(1, Int(((beats.map { $0 * 4 }) ?? duration / stepSec).rounded()))
        let stepFrames = stepSec * sr

        // Short pass (≈23 ms, hop ≈12 ms): attacks, bands for the exact fingerprint and MFCC.
        let size = sr > 30_000 ? 1024 : 512
        let hop = size / 2
        let half = size / 2
        let binHz = sr / Double(size)
        let fft = RealFFT(size: size)
        var mags = [Float](repeating: 0, count: half)
        let nFrames = max(1, (mono.count - half + hop - 1) / hop)

        // Rhythm bands.
        let rLimits = [0.0, 150, 2500, sr / 2]
        func bandOf(_ f: Double) -> Int { f < rLimits[1] ? 0 : f < rLimits[2] ? 1 : 2 }
        let rBin = (0..<half).map { bandOf(Double($0) * binHz) }
        var rCount = [Double](repeating: 0, count: 3)
        for i in 1..<half { rCount[rBin[i]] += 1 }
        // Bands of the exact fingerprint: 17 logarithmic from 250 Hz to 8 kHz.
        let xEdges = (0...17).map { 250 * pow(8000 / 250, Double($0) / 17) }
        let xBin: [Int] = (0..<half).map { i in
            let f = Double(i) * binHz
            guard f >= xEdges[0], f < min(xEdges[17], sr / 2) else { return -1 }
            return min(16, Int(log(f / 250) / log(8000.0 / 250) * 17))
        }
        // 26-band mel for the MFCCs.
        let melN = 26
        let melLo = FeatureExtractor.mel(60), melHi = FeatureExtractor.mel(min(11_000, sr / 2 * 0.95))
        let melEdges = (0..<(melN + 2)).map { FeatureExtractor.hz(melLo + (melHi - melLo) * Double($0) / Double(melN + 1)) }
        var melW: [[(Int, Double)]] = Array(repeating: [], count: melN)
        for m in 0..<melN {
            let (a, c, z) = (melEdges[m], melEdges[m + 1], melEdges[m + 2])
            for i in 1..<half {
                let f = Double(i) * binHz
                let w = f <= c ? (f - a) / max(c - a, 1e-9) : (z - f) / max(z - c, 1e-9)
                if w > 0 { melW[m].append((i, w)) }
            }
            if melW[m].isEmpty { melW[m] = [(max(1, min(half - 1, Int((c / binHz).rounded()))), 1)] }
        }

        var flux = [[Double]](repeating: [Double](repeating: 0, count: nFrames), count: 3)
        var xPow = [[Double]](repeating: [Double](repeating: 0, count: 17), count: nFrames)
        var mfcc: [[Double]] = []
        var frameEnergy: [Double] = []
        var prevLog = [Double](repeating: 0, count: half)
        var power = [Double](repeating: 0, count: half)
        for t in 0..<nFrames {
            fft.magnitudes(mono, offset: t * hop, into: &mags)
            var e = 0.0
            var bandFlux = [0.0, 0.0, 0.0]
            for i in 1..<half {
                let mg = Double(mags[i])
                let p = mg * mg
                power[i] = p
                e += p
                let l = log(1 + 10 * mg)
                let d = l - prevLog[i]
                if d > 0 { bandFlux[rBin[i]] += d }
                prevLog[i] = l
                let xb = xBin[i]
                if xb >= 0 { xPow[t][xb] += p }
            }
            for b in 0..<3 { flux[b][t] = t == 0 ? 0 : bandFlux[b] / rCount[b] }
            frameEnergy.append(e)
            var logMel = [Double](repeating: 0, count: melN)
            for m in 0..<melN {
                var s = 0.0
                for (i, w) in melW[m] { s += w * power[i] }
                logMel[m] = log(s + 1e-7 * e + 1e-20)
            }
            var c = [Double](repeating: 0, count: 12)
            for n in 1...12 {
                var s = 0.0
                for m in 0..<melN { s += logMel[m] * cos(.pi * Double(n) * (Double(m) + 0.5) / Double(melN)) }
                c[n - 1] = s * (2 / Double(melN)).squareRoot()
            }
            mfcc.append(c)
        }
        // Center of frame t: t·hop + size/2.
        func frames(inStep k: Int) -> Range<Int> {
            let a = Int((((Double(k) - 0.5) * stepFrames - Double(half)) / Double(hop)).rounded(.up))
            let b = Int((((Double(k) + 0.5) * stepFrames - Double(half)) / Double(hop)).rounded(.up))
            return max(0, a)..<min(nFrames, max(a + 1, b))
        }

        // Rhythmic: maximum of the flux in each sixteenth, folded to one bar.
        let period = min(rhythmSteps, totalSteps)
        var fold = [[Double]](repeating: [Double](repeating: 0, count: period), count: 3)
        var foldN = [Double](repeating: 0, count: period)
        for k in 0..<totalSteps {
            let r = frames(inStep: k)
            guard !r.isEmpty else { break }
            for b in 0..<3 { fold[b][k % period] += flux[b][r].max() ?? 0 }
            foldN[k % period] += 1
        }
        let bandMax = (0..<3).map { b in (0..<period).map { fold[b][$0] / max(1, foldN[$0]) }.max() ?? 0 }
        let globalMax = bandMax.max() ?? 0
        var rhythm = Data(count: rhythmBands * rhythmSteps)
        for b in 0..<3 where bandMax[b] > 0.12 * globalMax && bandMax[b] > 1e-6 {
            for s in 0..<rhythmSteps {
                let p = s % period
                let v = fold[b][p] / max(1, foldN[p]) / bandMax[b]
                rhythm[b * rhythmSteps + s] = UInt8(max(0, min(255, (v * 255).rounded())))
            }
        }

        // Timbral: MFCC of the frames with signal.
        let eMax = frameEnergy.max() ?? 0
        let live = (0..<nFrames).filter { frameEnergy[$0] > eMax * 1e-5 && frameEnergy[$0] > 0 }
        var timbre = Data(count: 24)
        if !live.isEmpty {
            for n in 0..<12 {
                let vals = live.map { mfcc[$0][n] }
                let mean = vals.reduce(0, +) / Double(vals.count)
                let sd = (vals.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(vals.count)).squareRoot()
                timbre[n] = UInt8(bitPattern: Int8(max(-127, min(127, (mean * 2).rounded()))))
                timbre[12 + n] = UInt8(bitPattern: Int8(max(0, min(127, (sd * 4).rounded()))))
            }
        }

        // Dynamic: level of each sixteenth (up to 4 bars, repeated if the loop is shorter).
        let dPeriod = min(dynamicSteps, totalSteps)
        var dSum = [Double](repeating: 0, count: dPeriod), dN = [Double](repeating: 0, count: dPeriod)
        for k in 0..<totalSteps {
            let a = Int((Double(k) * stepFrames).rounded()), z = min(mono.count, Int((Double(k + 1) * stepFrames).rounded()))
            guard a < z else { break }
            var s: Float = 0
            for i in a..<z { s += mono[i] * mono[i] }
            dSum[k % dPeriod] += Double(s) / Double(z - a)
            dN[k % dPeriod] += 1
        }
        let db = (0..<dPeriod).map { 10 * log10(dSum[$0] / max(1, dN[$0]) + 1e-10) }
        let dMean = db.reduce(0, +) / Double(max(1, db.count))
        let dSd = (db.map { ($0 - dMean) * ($0 - dMean) }.reduce(0, +) / Double(max(1, db.count))).squareRoot()
        var dynamics = Data(repeating: 128, count: dynamicSteps)
        if dSd > 0.75 {
            for s in 0..<dynamicSteps {
                let z = (db[s % dPeriod] - dMean) / dSd
                dynamics[s] = UInt8(max(0, min(255, (128 + z * 40).rounded())))
            }
        }

        // Exact: energy per sixteenth in 17 bands; bit = sign of the difference between neighboring
        // bands minus that of the previous sixteenth (the last one for the first: the loop wraps).
        let xn = min(exactSteps, totalSteps)
        var xe = [[Double]](repeating: [Double](repeating: 0, count: 17), count: xn)
        for k in 0..<xn {
            let r = frames(inStep: k)
            for t in r { for b in 0..<17 { xe[k][b] += xPow[t][b] } }
            for b in 0..<17 { xe[k][b] = log(xe[k][b] / Double(max(1, r.count)) + 1e-9) }
        }
        var exact = Data(count: 2 * xn)
        for k in 0..<xn {
            let p = (k + xn - 1) % xn
            var w: UInt16 = 0
            for b in 0..<16 {
                let d = (xe[k][b] - xe[k][b + 1]) - (xe[p][b] - xe[p][b + 1])
                if d > 0 { w |= 1 << UInt16(b) }
            }
            exact[2 * k] = UInt8(w & 0xFF)
            exact[2 * k + 1] = UInt8(w >> 8)
        }

        let chroma = chromaPrint(mono, sampleRate: sr, barSec: 16 * stepSec, totalSteps: totalSteps)
        return Fingerprints(rhythm: rhythm, timbre: timbre, chroma: chroma, dynamics: dynamics, exact: exact)
    }

    /// Chroma with a long window (≈186 ms, 5 Hz bins: separates semitones from ~90 Hz): mean and
    /// per bar, up to 4 bars. Each bin weighs by how close it falls to the center of its semitone.
    static func chromaPrint(_ mono: [Float], sampleRate sr: Double, barSec: Double, totalSteps: Int) -> Data {
        let size = sr > 30_000 ? 8192 : 4096
        let hop = size / 2
        let half = size / 2
        let binHz = sr / Double(size)
        let fft = RealFFT(size: size)
        var mags = [Float](repeating: 0, count: half)
        var weightOf = [Double](repeating: 0, count: half)
        let pcOf: [Int] = (0..<half).map { i in
            let f = Double(i) * binHz
            guard f >= 80, f <= 5000 else { return -1 }
            let m = 12 * log2(f / 440) + 69
            let d = m - m.rounded()
            weightOf[i] = pow(cos(.pi * d), 2)
            return ((Int(m.rounded())) % 12 + 12) % 12
        }
        let bars = max(1, min(maxBars, Int((Double(totalSteps) / 16).rounded())))
        var perBar = [[Double]](repeating: [Double](repeating: 0, count: 12), count: bars)
        var mean = [Double](repeating: 0, count: 12)
        var offset = 0
        var frames: [(Int, [Double], Double)] = []
        repeat {
            fft.magnitudes(mono, offset: offset, into: &mags)
            var c = [Double](repeating: 0, count: 12)
            var e = 0.0
            for i in 1..<half where pcOf[i] >= 0 { c[pcOf[i]] += weightOf[i] * Double(mags[i]); e += Double(mags[i]) }
            let center = (Double(offset) + Double(size) / 2) / sr
            frames.append((Int(center / barSec) % bars, c, e))
            offset += hop
        } while offset + hop < mono.count
        let eMax = frames.map(\.2).max() ?? 0
        for (bar, c, e) in frames where e > eMax * 0.01 {
            let mx = c.max() ?? 0
            guard mx > 0 else { continue }
            for pc in 0..<12 { perBar[bar][pc] += c[pc] / mx; mean[pc] += c[pc] / mx }
        }
        func q(_ v: [Double]) -> [UInt8] {
            let mx = v.max() ?? 0
            return v.map { mx > 0 ? UInt8(($0 / mx * 255).rounded()) : 0 }
        }
        return Data(q(mean) + perBar.flatMap(q))
    }

    // MARK: - To read them

    static let noteNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B"]

    /// Multi-line text with the five fingerprints.
    public func describe() -> String {
        var out: [String] = []
        let bands = ["low", "mid", "high"]
        out.append("rhythm (\(rhythm.count) B; 1 bar in sixteenths, x = attack, number = strength 0-9):")
        for b in 0..<Self.rhythmBands {
            let row = (0..<Self.rhythmSteps).map { s -> String in
                let v = rhythm[b * Self.rhythmSteps + s]
                return v >= Self.bitThreshold ? "x" : v < 26 ? "." : String(Int(v) * 10 / 256)
            }
            let beats = stride(from: 0, to: 16, by: 4).map { row[$0..<($0 + 4)].joined() }.joined(separator: " ")
            out.append("  \(bands[b].padding(toLength: 7, withPad: " ", startingAt: 0)) \(beats)")
        }
        let x = Self.int8s(timbre)
        out.append("timbre (\(timbre.count) B; MFCC 1-12):")
        out.append("  mean  " + (0..<12).map { String(format: "%5.1f", x[$0] / 2) }.joined())
        out.append("  dev.  " + (12..<24).map { String(format: "%5.1f", x[$0] / 4) }.joined())
        let cv = Self.chromaVectors(chroma)
        out.append("harmony (\(chroma.count) B; average chroma and per bar, “#” strong):")
        out.append("        " + Self.noteNames.map { $0.padding(toLength: 3, withPad: " ", startingAt: 0) }.joined())
        for (i, v) in cv.enumerated() {
            let label = i == 0 ? "mean  " : "bar  \(i)"
            out.append("  \(label)" + v.map { $0 >= 200 ? "#  " : $0 >= 120 ? "+  " : $0 >= 60 ? ".  " : "   " }.joined())
        }
        if let top = cv.first {
            let order = (0..<12).sorted { top[$0] > top[$1] }.prefix(4).map { Self.noteNames[$0] }
            out.append("  loudest notes: \(order.joined(separator: " ")) · \(Self.isTonal(chroma) ? "tonal" : "not very tonal")")
        }
        let ramp = Array(" ▁▂▃▄▅▆▇█")
        let flat = dynamics.allSatisfy { $0 == 128 }
        out.append("dynamics (\(dynamics.count) B; 4 bars in sixteenths)\(flat ? ": flat" : ":")")
        if !flat {
            for bar in 0..<4 {
                let s = (0..<16).map { i -> Character in
                    let v = Int(dynamics[bar * 16 + i])
                    return ramp[max(0, min(8, (v - 48) * 8 / 160))]
                }
                out.append("  bar  \(bar + 1) \(String(s))")
            }
        }
        out.append("exact (\(exact.count) B; 16 bits per sixteenth):")
        let hex = Self.words(exact).map { String(format: "%04x", $0) }
        for i in stride(from: 0, to: hex.count, by: 16) { out.append("  " + hex[i..<min(hex.count, i + 16)].joined(separator: " ")) }
        out.append("total: \(bytes) bytes")
        return out.joined(separator: "\n")
    }
}

// MARK: - In the search box

public extension LibrarySearcher {
    /// The most similar to `reference` by fingerprints, as search results (for the same list).
    func similarByPrints(to reference: SampleFeatures, weights: Fingerprints.Weights, count: Int = 12,
                         exclude: Set<String> = []) -> [SearchResult] {
        let entries = items.map(\.features)
        let found = Fingerprints.nearest(to: reference, in: entries, weights: weights, count: count) {
            $0.path != reference.path && !exclude.contains($0.path)
        }
        var byPath: [String: LibraryClip] = [:]
        for it in items where byPath[it.path] == nil { byPath[it.path] = it }
        return found.compactMap { n in
            guard let item = byPath[n.entry.path] else { return nil }
            let total = n.match.total
            return SearchResult(item: item, penalty: 1 - total, fit: Int((total * 100).rounded()),
                                why: n.match.reasons(weights).prefix(4).joined(separator: " · "))
        }
    }
}
