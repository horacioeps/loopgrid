import Foundation

/// Lo fuerte que se oye un clip, como lo mide la radio (ITU-R BS.1770: filtro K y energía media), y la
/// «intensidad» con la que se ordenan las columnas.
public enum Loudness {
    /// Golpes o notas del clip: cada subida de 5 dB o más en 30 ms en cualquiera de cuatro bandas (de bombo a
    /// platos). Va en decibelios por banda para que un bombo fuerte no tape los platos flojos: con
    /// `Checks.onsets`, que compara con el golpe mayor, a una batería llena le salían uno o dos por compás.
    public static func notes(_ mono: [Float], sampleRate sr: Double) -> Int {
        let hop = Int(0.005 * sr), n = mono.count / max(1, hop), back = 6
        guard n > 2 * back else { return 0 }
        let bands: [(Double, Double)] = [(30, 150), (150, 800), (800, 4000), (4000, 14000)]
        let levels: [[Double]] = bands.map { lo, hi in
            var h = Filter(cutoff(lo, sr, high: true)), l = Filter(cutoff(min(hi, sr * 0.45), sr, high: false))
            var e = [Double](repeating: 0, count: n)
            for f in 0..<n {
                var sum = 0.0
                for i in f * hop..<(f + 1) * hop { let v = l.run(h.run(Double(mono[i]))); sum += v * v }
                e[f] = sum / Double(hop)
            }
            // Los graves, más alisados: su propia onda sube y baja en 10 ms.
            let w = lo > 100 ? 1 : 3
            return (0..<n).map { f in
                let r = max(0, f - w)...min(n - 1, f + w)
                return 10 * log10(r.reduce(0.0) { $0 + e[$1] } / Double(r.count) + 1e-10)
            }
        }
        let tops = levels.map { $0.max() ?? -100 }, loud = tops.max() ?? -100
        guard loud > -80 else { return 0 }
        var rise = [Double](repeating: 0, count: n)
        for (l, top) in zip(levels, tops) where top >= loud - 30 {
            // Es un loop: antes del principio va el final.
            for f in 0..<n { rise[f] = max(rise[f], max(l[f], top - 30) - max(l[(f - back + n) % n], top - 30)) }
        }
        var count = 0, last = -back - 1
        for f in 0..<n where rise[f] >= 5 && f - last > back && rise[f] == rise[max(0, f - back)...min(n - 1, f + back)].max() {
            count += 1
            last = f
        }
        return count
    }

    private static func cutoff(_ f: Double, _ sr: Double, high: Bool) -> Biquad {
        let w = 2 * .pi * f / sr, c = cos(w), al = sin(w) / 2.squareRoot(), a0 = 1 + al
        let b = high ? (1 + c) / 2 : (1 - c) / 2
        return Biquad(b0: b / a0, b1: (high ? -2 : 2) * b / a0, b2: b / a0, a1: -2 * c / a0, a2: (1 - al) / a0)
    }

    private struct Filter {
        let q: Biquad
        var z1 = 0.0, z2 = 0.0
        init(_ q: Biquad) { self.q = q }
        mutating func run(_ v: Double) -> Double {
            let y = q.b0 * v + z1
            z1 = q.b1 * v - q.a1 * y + z2
            z2 = q.b2 * v - q.a2 * y
            return y
        }
    }

    /// Sin puertas: un loop con silencios es, a propósito, menos intenso que uno lleno. nil: silencio.
    public static func lufs(_ b: StereoBuffer) -> Double? {
        guard b.frames > 0 else { return nil }
        let sr = b.sampleRate
        let power = [b.left, b.right].reduce(0.0) { $0 + meanSquare($1, shelf(sr), highpass(sr)) }
        guard power > 1e-9 else { return nil }
        return -0.691 + 10 * log10(power)
    }

    /// El doble de notas cuenta como unos 2 dB más. Los golpes solos no bastan: unos platos flojos dan muchos
    /// y suenan menos intensos que un bombo y una caja.
    public static func intensity(lufs: Double, notesPerBeat: Double?) -> Double {
        lufs + 2 * log2(1 + max(0, notesPerBeat ?? 0))
    }

    private struct Biquad { var b0, b1, b2, a1, a2: Double }

    private static func shelf(_ sr: Double) -> Biquad {
        let k = tan(.pi * 1681.974450955533 / sr), q = 0.7071752369554196
        let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k / q + k * k
        return Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                      a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    private static func highpass(_ sr: Double) -> Biquad {
        let k = tan(.pi * 38.13547087602444 / sr), q = 0.5003270373238773
        let a0 = 1 + k / q + k * k
        return Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    private static func meanSquare(_ x: [Float], _ f: Biquad, _ g: Biquad) -> Double {
        var f1 = 0.0, f2 = 0.0, g1 = 0.0, g2 = 0.0, sum = 0.0
        for s in x {
            let v = Double(s)
            let y = f.b0 * v + f1
            f1 = f.b1 * v - f.a1 * y + f2
            f2 = f.b2 * v - f.a2 * y
            let z = g.b0 * y + g1
            g1 = g.b1 * y - g.a1 * z + g2
            g2 = g.b2 * y - g.a2 * z
            sum += z * z
        }
        return sum / Double(max(1, x.count))
    }
}
