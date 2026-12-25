import Foundation

/// Material de prueba con la respuesta conocida: tempo, tonalidad y afinación exactos.
public enum Synth {
    struct RNG {
        var state: UInt64
        mutating func next() -> Float {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Float(Double(z >> 11) / Double(1 << 53)) * 2 - 1
        }
    }

    static func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }

    /// Bombo en cada tiempo, caja en 2 y 4, charles en corcheas. Ataques con rampa de 1 ms.
    public static func drums(bpm: Double, bars: Int, sampleRate sr: Double) -> StereoBuffer {
        let beatFrames = 60 / bpm * sr
        let total = Int((Double(bars * 4) * beatFrames).rounded())
        var out = [Float](repeating: 0, count: total)
        var rng = RNG(state: 42)
        let ramp = Int(0.001 * sr)
        func add(at start: Int, length: Int, _ sample: (Int) -> Float) {
            for i in 0..<length where start + i < total {
                let a: Float = i < ramp ? Float(i) / Float(ramp) : 1
                out[start + i] += a * sample(i)
            }
        }
        for b in 0..<(bars * 4) {
            let s = Int((Double(b) * beatFrames).rounded())
            add(at: s, length: Int(0.18 * sr)) { i in
                let t = Double(i) / sr
                let f = 50 + 100 * exp(-t * 30)
                return Float(sin(2 * .pi * f * t) * exp(-t * 14)) * 0.9
            }
            if b % 2 == 1 {
                add(at: s, length: Int(0.15 * sr)) { i in
                    let t = Double(i) / sr
                    return (rng.next() * 0.5 + Float(sin(2 * .pi * 190 * t)) * 0.3) * Float(exp(-t * 25))
                }
            }
            for half in 0..<2 {
                let hs = Int((Double(b) * beatFrames + Double(half) * beatFrames / 2).rounded())
                var prev: Float = 0
                add(at: hs, length: Int(0.04 * sr)) { i in
                    let n = rng.next()
                    let hp = n - prev // paso alto tosco
                    prev = n
                    return hp * 0.25 * Float(exp(-Double(i) / sr * 90))
                }
            }
        }
        return StereoBuffer(left: out, right: out, sampleRate: sr)
    }

    /// Progresión de cuatro acordes diatónicos (I vi IV V o i VI III VII), uno por compás, con bajo.
    public static func chords(key: MusicalKey, bpm: Double, bars: Int, sampleRate sr: Double) -> StereoBuffer {
        let beatFrames = 60 / bpm * sr
        let barFrames = 4 * beatFrames
        let total = Int((Double(bars) * barFrames).rounded())
        var out = [Float](repeating: 0, count: total)
        // I vi IV V / i iv i v: la tónica tiene que oírse como tónica, si no la prueba es ambigua.
        let degrees = key.mode == .major ? [0, 5, 3, 4] : [0, 3, 0, 4]
        let scale = key.intervals
        let base = 48.0 + Double(key.tonic)
        for bar in 0..<bars {
            let d = degrees[bar % degrees.count]
            var notes: [Double] = (0..<3).map { k in
                let idx = d + 2 * k
                return base + Double(scale[idx % 7] + 12 * (idx / 7))
            }
            notes.append(notes[0] - 12)
            let start = Int((Double(bar) * barFrames).rounded())
            let length = Int(barFrames.rounded())
            for (n, midi) in notes.enumerated() {
                let f = hz(midi)
                let amp = n == 3 ? 0.22 : 0.12
                for i in 0..<length where start + i < total {
                    let t = Double(i) / sr
                    let env = min(1, t / 0.01) * min(1, Double(length - i) / (0.02 * sr))
                    var v = 0.0
                    for h in 1...6 { v += sin(2 * .pi * f * Double(h) * t) / Double(h) }
                    out[start + i] += Float(v * amp * env)
                }
            }
        }
        return StereoBuffer(left: out, right: out, sampleRate: sr)
    }

    /// Nota sostenida con armónicos y caída exponencial.
    public static func tone(midi: Double, seconds: Double, sampleRate sr: Double) -> StereoBuffer {
        let n = Int(seconds * sr)
        let f = hz(midi)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sr
            var v = 0.0
            for h in 1...8 where f * Double(h) < sr / 2 { v += sin(2 * .pi * f * Double(h) * t + Double(h)) / Double(h) }
            out[i] = Float(v * 0.3 * min(1, t / 0.005) * exp(-t * 2.5))
        }
        return StereoBuffer(left: out, right: out, sampleRate: sr)
    }
}
