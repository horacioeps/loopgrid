import Foundation

/// Sonidos con notas para el teclado de la tableta: hechos aquí, sin ficheros. Se apagan solos, así que
/// basta con tocarlos. Hay una toma por octava (en do) y las demás notas se sacan de la más cercana.
public enum Tones {
    public static let names = ["Piano eléctrico", "Marimba", "Campana", "Guitarra", "Bajo"]
    static let lowest = 24, octaves = 7

    /// Qué toma y cuántos semitonos para una nota MIDI.
    static func pick(_ tone: Int, midi: Int) -> (index: Int, semis: Int) {
        let o = max(0, min(octaves - 1, (midi - lowest + 6) / 12))
        return (tone * octaves + o, midi - (lowest + 12 * o))
    }

    static func kit(sampleRate sr: Double) -> DrumKitBuffer {
        var all: [StereoBuffer?] = []
        for t in names.indices { for o in 0..<octaves { all.append(render(t, midi: lowest + 12 * o, sr)) } }
        let n = all.count
        return DrumKitBuffer(name: "Teclado", buffers: all, names: Array(repeating: "", count: n), chokes: Array(repeating: 0, count: n),
                             semis: Array(repeating: 0, count: n), gains: Array(repeating: 1, count: n), pitched: false)
    }

    private static func render(_ tone: Int, midi: Int, _ sr: Double) -> StereoBuffer {
        let f = 440 * pow(2, Double(midi - 69) / 12), high = Double(midi - 24) / 72
        let seconds = [2.6, 1.0, 2.6, 2.2, 1.8][tone] * (1 - 0.45 * high)
        let n = Int(seconds * sr), w = 2 * Double.pi * f / sr
        var x = [Float](repeating: 0, count: n)
        /// Un parcial solo si cabe por debajo de lo que se oye (y aún tras subirlo media octava).
        func fits(_ ratio: Double) -> Double { f * ratio < sr * 0.3 ? 1 : 0 }
        if tone == 3 {
            // Cuerda pulsada: un ruido que da vueltas, cada vez más redondo. La vuelta son P muestras y la
            // media de dos vecinas añade otra media: entre las dos, un periodo exacto.
            let period = sr / f - 0.5, whole = Int(period), part = period - Double(whole)
            let keep = pow(0.001, 1 / (f * seconds))
            var y = [Double](repeating: 0, count: n), seed = UInt64(midi) &* 0x9E37_79B9_7F4A_7C15, soft = 0.0
            for i in 0..<n {
                if i <= whole + 2 {
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    soft += (Double(seed >> 33) / Double(1 << 30) - 1 - soft) * 0.45
                    y[i] = soft
                } else {
                    let j = i - whole
                    y[i] = keep * 0.5 * (y[j] * (1 - part) + y[j - 1] + y[j - 2] * part)
                }
            }
            // Sin el escalón de continua que deja el ruido.
            var dc = 0.0
            for i in 0..<n { dc += (y[i] - dc) * 0.002; x[i] = Float(y[i] - dc) }
        } else {
            for i in 0..<n {
                let t = Double(i) / sr, p = w * Double(i)
                let v: Double
                switch tone {
                case 0: // modulación de fase: cuerpo y un golpe de lengüeta
                    v = sin(p + 1.1 * (1 - 0.7 * high) * exp(-t * 3) * sin(p)) * exp(-t * (1.6 + 2 * high)) + 0.12 * fits(14) * sin(14 * p) * exp(-t * 22)
                case 1:
                    v = sin(p) * exp(-t * (5 + 5 * high)) + 0.35 * fits(3.93) * sin(3.93 * p) * exp(-t * 16) + 0.12 * fits(9.2) * sin(9.2 * p) * exp(-t * 40)
                case 2:
                    v = sin(p) * exp(-t * 2) + 0.5 * fits(2) * sin(2 * p) * exp(-t * 2.6) + 0.4 * fits(3.01) * sin(3.01 * p) * exp(-t * 4) + 0.25 * fits(5.4) * sin(5.4 * p) * exp(-t * 7)
                default:
                    v = sin(p) * exp(-t * 2.2) + 0.5 * fits(2) * sin(2 * p) * exp(-t * 4) + 0.3 * fits(3) * sin(3 * p) * exp(-t * 7) + 0.15 * fits(4) * sin(4 * p) * exp(-t * 10)
                }
                x[i] = Float(v)
            }
        }
        // Principio y final sin clic, y todos con el mismo tope.
        let up = Int(0.002 * sr), down = min(n / 3, Int(0.15 * sr)), top = max(1e-6, x.map(abs).max() ?? 1)
        for i in 0..<n {
            var g: Float = 0.6 / top
            if i < up { g *= Float(i) / Float(up) }
            if i >= n - down { g *= Float(n - 1 - i) / Float(down) }
            x[i] *= g
        }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }
}

extension DrumController {
    /// Prepara los sonidos del teclado (una vez, fuera del hilo principal).
    public func openTones() {
        guard !tonesAsked else { return }
        tonesAsked = true
        let sr = session.mixer.sampleRate, mixer = session.mixer
        DispatchQueue.global(qos: .userInitiated).async {
            let k = Tones.kit(sampleRate: sr)
            DispatchQueue.main.async { mixer.send(.drumTones(k)) }
        }
    }

    public func tone(_ i: Int, midi: Int, velocity: Double = 0.85) {
        guard Tones.names.indices.contains(i) else { return }
        let p = Tones.pick(i, midi: max(12, min(120, midi)))
        session.mixer.send(.drumTone(index: p.index, velocity: Float(max(0, min(1, velocity))), semis: p.semis))
    }
}
