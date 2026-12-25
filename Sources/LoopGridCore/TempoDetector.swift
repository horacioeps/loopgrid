import Foundation

public struct TempoEstimate: Codable, Sendable {
    /// Tempo final. En un loop recortado sale de la duración, así que es exacto.
    public var bpm: Double
    /// Lo que dice la autocorrelación sola, sin mirar la duración. Sirve para comprobar.
    public var freeBpm: Double
    /// Duración del loop en tiempos (negras). nil si no es un loop.
    public var beats: Int?
    /// "duration-snap" si el tempo sale de la duración del loop, "acf" si no cuadraba.
    public var method: String
    /// 0...1
    public var confidence: Double
    /// Los mejores candidatos, para las trazas.
    public var candidates: [Candidate]

    public struct Candidate: Codable, Sendable {
        public var bpm: Double
        public var score: Double
    }
}

/// Tempo por flujo espectral + autocorrelación, con la duración del loop como pista fuerte.
///
/// Un loop bien cortado dura un número entero de tiempos, así que su tempo es
/// 60·n/duración para algún n. La autocorrelación solo hace falta para elegir n
/// (sobre todo para no equivocarse de octava: 60, 120 o 240).
public enum TempoDetector {
    public struct Params: Sendable {
        public var minBpm = 60.0
        public var maxBpm = 200.0
        /// Centro del prior de octava y su anchura en octavas.
        public var priorCenter = 118.0
        public var priorWidth = 0.9
        /// Cuánto puede perder un candidato de duración frente al mejor libre y seguir ganando.
        public var snapScoreRatio = 0.80
        public init() {}
    }

    public static let fftSize = 1024
    public static let hop = 256

    /// Envolvente de ataques: flujo espectral con compresión logarítmica, sin la media local.
    public static func onsetEnvelope(_ mono: [Float], sampleRate: Double, fftSize: Int = fftSize,
                                     hop: Int = hop) -> (env: [Double], frameRate: Double) {
        let fft = RealFFT(size: fftSize)
        let frames = max(0, (mono.count - fftSize) / hop + 1)
        let maxBin = min(fftSize / 2, Int(10_000.0 / sampleRate * Double(fftSize)))
        var mags = [Float](repeating: 0, count: fftSize / 2)
        var prev = [Float](repeating: 0, count: fftSize / 2)
        var env = [Double](repeating: 0, count: frames)
        let scale = 2.0 / Float(fftSize)
        for f in 0..<frames {
            fft.magnitudes(mono, offset: f * hop, into: &mags)
            var flux: Float = 0
            for b in 1..<maxBin {
                let c = log1pf(1000 * mags[b] * scale)
                let d = c - prev[b]
                if d > 0 { flux += d }
                prev[b] = c
            }
            env[f] = Double(flux)
        }
        let frameRate = sampleRate / Double(hop)
        // Quitar la media local (≈0.4 s) deja solo los picos de ataque.
        let w = max(1, Int(0.2 * frameRate))
        var out = [Double](repeating: 0, count: frames)
        var acc = 0.0
        var lo = 0, hi = -1
        for i in 0..<frames {
            while hi < min(frames - 1, i + w) { hi += 1; acc += env[hi] }
            while lo < max(0, i - w) { acc -= env[lo]; lo += 1 }
            out[i] = max(0, env[i] - acc / Double(hi - lo + 1))
        }
        return (out, frameRate)
    }

    /// Autocorrelación normalizada (r[0] = 1). Circular si el material es un loop.
    static func autocorrelation(_ env: [Double], maxLag: Int, circular: Bool) -> [Double] {
        let n = env.count
        let mean = env.reduce(0, +) / Double(max(n, 1))
        let x = env.map { $0 - mean }
        var r = [Double](repeating: 0, count: maxLag + 1)
        for lag in 0...maxLag {
            var acc = 0.0
            if circular {
                for i in 0..<n { acc += x[i] * x[(i + lag) % n] }
                acc /= Double(n)
            } else {
                guard lag < n else { break }
                for i in 0..<(n - lag) { acc += x[i] * x[i + lag] }
                acc /= Double(n - lag)
            }
            r[lag] = acc
        }
        let r0 = r[0]
        return r0 > 0 ? r.map { $0 / r0 } : r
    }

    static func interp(_ r: [Double], _ lag: Double) -> Double {
        let i = Int(lag)
        guard i + 1 < r.count, i >= 0 else { return 0 }
        let f = lag - Double(i)
        return r[i] * (1 - f) + r[i + 1] * f
    }

    public static func detect(_ mono: [Float], sampleRate: Double, isLoop: Bool, params: Params = Params()) -> TempoEstimate {
        let duration = Double(mono.count) / sampleRate
        let (env, fr) = onsetEnvelope(mono, sampleRate: sampleRate)
        guard env.count > 8 else {
            return TempoEstimate(bpm: 120, freeBpm: 120, beats: nil, method: "too-short", confidence: 0, candidates: [])
        }

        let maxLagNeeded = Int(4 * fr * 60 / params.minBpm) + 2
        let maxLag = isLoop ? min(maxLagNeeded, env.count - 1) : min(maxLagNeeded, env.count * 3 / 4)
        let r = autocorrelation(env, maxLag: max(maxLag, 2), circular: isLoop)

        func score(_ bpm: Double) -> Double {
            let lag = fr * 60 / bpm
            var s = 0.0
            for (k, w) in [(1.0, 1.0), (2.0, 0.5), (3.0, 0.33), (4.0, 0.25)] where k * lag < Double(r.count - 1) {
                s += w * interp(r, k * lag)
            }
            return s
        }
        func prior(_ bpm: Double) -> Double {
            let z = log2(bpm / params.priorCenter) / params.priorWidth
            return exp(-0.5 * z * z)
        }

        // Barrido libre.
        var grid: [(bpm: Double, s: Double)] = []
        var b = params.minBpm
        while b <= params.maxBpm {
            grid.append((b, score(b) * prior(b)))
            b += 0.1
        }
        var peaks: [(bpm: Double, s: Double)] = []
        for i in 1..<(grid.count - 1) where grid[i].s > grid[i - 1].s && grid[i].s >= grid[i + 1].s {
            let off = DSP.parabolicOffset(grid[i - 1].s, grid[i].s, grid[i + 1].s)
            peaks.append((grid[i].bpm + off * 0.1, grid[i].s))
        }
        peaks.sort { $0.s > $1.s }
        let best = peaks.first ?? (120, 0)
        let mean = grid.map(\.s).reduce(0, +) / Double(grid.count)
        let freeConfidence = best.s > 0 ? max(0, min(1, (best.s - mean) / max(best.s, 1e-9))) : 0
        let candidates = peaks.prefix(5).map { TempoEstimate.Candidate(bpm: ($0.bpm * 100).rounded() / 100, score: $0.s) }

        guard isLoop else {
            return TempoEstimate(bpm: best.bpm, freeBpm: best.bpm, beats: nil, method: "acf",
                                 confidence: freeConfidence, candidates: candidates)
        }

        // Candidatos que hacen que el loop dure un número entero de tiempos.
        var snapped: (n: Int, bpm: Double, s: Double)?
        for n in 1...512 {
            let bpm = 60 * Double(n) / duration
            if bpm < params.minBpm { continue }
            if bpm > params.maxBpm { break }
            let bar = n % 4 == 0 ? 1.0 : (n % 2 == 0 ? 0.92 : 0.8)
            let s = score(bpm) * prior(bpm) * bar
            if snapped == nil || s > snapped!.s { snapped = (n, bpm, s) }
        }

        if let snap = snapped {
            let close = abs(snap.bpm - best.bpm) / best.bpm < 0.04
            if close || snap.s >= params.snapScoreRatio * best.s {
                return TempoEstimate(bpm: snap.bpm, freeBpm: best.bpm, beats: snap.n, method: "duration-snap",
                                     confidence: freeConfidence, candidates: candidates)
            }
        }

        // No cuadra con la duración (cola de reverb, loop mal cortado): tempo libre y
        // longitud redondeada hacia abajo a tiempos enteros.
        let beats = max(1, Int((duration * best.bpm / 60 + 0.1).rounded(.down)))
        return TempoEstimate(bpm: best.bpm, freeBpm: best.bpm, beats: beats, method: "acf",
                             confidence: freeConfidence, candidates: candidates)
    }
}
