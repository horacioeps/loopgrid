import Foundation

public struct KeyEstimate: Codable, Sendable {
    public var key: MusicalKey
    /// Correlación de Pearson con el perfil ganador, -1...1.
    public var score: Double
    /// Diferencia con la segunda tonalidad.
    public var margin: Double
    /// "alta" | "media" | "baja"
    public var confidence: String
    public var profile: String
    /// Croma medio normalizado (máximo 1), índice 0 = Do.
    public var chroma: [Double]
    public var top: [Ranked]
    /// Fracción armónica de la energía, 0...1 (ver `KeyDetector.analyzeChroma`).
    public var tonalness: Double
    /// Si se desempató relativa mayor/menor por el bajo, por qué.
    public var tieBreak: String?

    public struct Ranked: Codable, Sendable {
        public var key: String
        public var score: Double
    }

    public var isReliable: Bool { confidence != "baja" }
}

/// Tonalidad por croma + perfiles de Krumhansl-Kessler o Temperley.
///
/// Portado de extensions/clip-key (chroma.ts y theory.ts), donde ya se ajustó
/// con loops de bajo reales: ventana larga para resolver el grave, banda desde
/// A1 y suma subarmónica para que los armónicos 3.º y 5.º no inventen notas.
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

    /// Ajustes por defecto; la CLI los cambia para probar variantes contra el corpus.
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
        /// Croma de la parte armónica, máximo 1.
        public var chroma: [Double]
        /// Croma solo del grave (55-220 Hz, sin suma subarmónica), máximo 1.
        public var bass: [Double]
        /// Fracción de la energía que es armónica (líneas estables en el tiempo), 0...1.
        /// Una batería da poco; un pad o un bajo, mucho.
        public var tonalness: Double
    }

    /// Croma con separación armónico/percusivo por filtros de mediana (Fitzgerald, 2010):
    /// lo que se mantiene en el tiempo es armónico, lo que se extiende en frecuencia es
    /// percusivo. El croma se calcula solo con lo armónico, así la batería de un loop
    /// no ensucia la tonalidad.
    public static func analyzeChroma(_ mono: [Float], sampleRate: Double, params: ChromaParams = ChromaParams()) -> ChromaResult {
        var frameSize = params.frameSize
        while frameSize > 1024 && mono.count < frameSize { frameSize /= 2 }
        let empty = ChromaResult(chroma: [Double](repeating: 0, count: 12), bass: [Double](repeating: 0, count: 12), tonalness: 0)
        guard mono.count >= frameSize else { return empty }

        let hop = frameSize / 2
        let frameCount = (mono.count - frameSize) / hop + 1
        let stride = max(1, Int((Double(frameCount) / Double(params.maxFrames)).rounded(.up)))

        // Bins dentro de la banda y su clase de altura con peso cos².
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

        // Espectrograma de la banda, saltando el silencio.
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

        // Medianas en tiempo (armónico) y en frecuencia (percusivo).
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
                // Suma subarmónica: el 3.er armónico de una nota está una quinta por encima y el 5.º
                // una tercera mayor (dos octavas) por encima; se les devuelve parte a su fundamental.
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

    /// Hacen falta las dos cosas: margen sobre la segunda y correlación buena en absoluto.
    static func confidence(top: Double, margin: Double) -> String {
        if top < 0.55 { return "baja" }
        if margin >= 0.08 && top >= 0.72 { return "alta" }
        if margin >= 0.03 && top >= 0.6 { return "media" }
        return "baja"
    }

    /// Por debajo de esto el material se trata como percusión: no se transpone.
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
        // Relativa mayor/menor: mismas notas, los perfiles apenas las separan. Decide el grave:
        // en la práctica el bajo se apoya en la tónica.
        if let bass, ranked.count > 1 {
            let a = ranked[0].key, b = ranked[1].key
            let relatives = a.mode != b.mode && (a.mode == .major ? (a.tonic + 9) % 12 == b.tonic : (a.tonic + 3) % 12 == b.tonic)
            if relatives, ranked[0].score - ranked[1].score < 0.2, bass[b.tonic] > bass[a.tonic] * 1.15 {
                ranked.swapAt(0, 1)
                tieBreak = "bajo en \(NoteName.pitchClass(b.tonic)): \(ranked[0].key.short) antes que \(ranked[1].key.short)"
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

    // MARK: - Transposición

    /// Rota un croma como si el material subiera `semitones`.
    static func transpose(_ chroma: [Double], _ semitones: Int) -> [Double] {
        (0..<12).map { chroma[(($0 - semitones) % 12 + 12) % 12] }
    }

    public struct Shift: Codable, Sendable {
        public var semitones: Int
        /// Fracción de la energía que cae dentro de la escala, 0...1.
        public var inScale: Double
        public var score: Double
    }

    /// Desplazamiento que mete el croma del clip en la escala de `target`.
    ///
    /// NO es la diferencia de tónicas: un loop en Am contra un proyecto en C mayor
    /// ya está en la misma escala y debe quedarse en 0. Se mide la energía dentro
    /// de la escala (tónica y quinta desempatan) y se penaliza cada semitono, porque
    /// mover un loop cinco semitonos suena peor que dejarlo si la mejora es marginal.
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
