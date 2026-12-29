import Foundation

/// Pitched sounds for the tablet keyboard: made here, without files. They die out by themselves, so
/// just touching them is enough. One take per octave (on C); other notes come from the nearest one.
public enum Tones {
    public static let names = ["Electric piano", "Marimba", "Bell", "Guitar", "Bass"]
    static let lowest = 24, octaves = 7

    /// Which take and how many semitones for a MIDI note.
    static func pick(_ tone: Int, midi: Int) -> (index: Int, semis: Int) {
        let o = max(0, min(octaves - 1, (midi - lowest + 6) / 12))
        return (tone * octaves + o, midi - (lowest + 12 * o))
    }

    static func kit(sampleRate sr: Double) -> DrumKitBuffer {
        var all: [StereoBuffer?] = []
        for t in names.indices { for o in 0..<octaves { all.append(render(t, midi: lowest + 12 * o, sr)) } }
        let n = all.count
        return DrumKitBuffer(name: "Keyboard", buffers: all, names: Array(repeating: "", count: n), chokes: Array(repeating: 0, count: n),
                             semis: Array(repeating: 0, count: n), gains: Array(repeating: 1, count: n), pitched: false)
    }

    private static func render(_ tone: Int, midi: Int, _ sr: Double) -> StereoBuffer {
        let f = 440 * pow(2, Double(midi - 69) / 12), high = Double(midi - 24) / 72
        let seconds = [2.6, 1.0, 2.6, 2.2, 1.8][tone] * (1 - 0.45 * high)
        let n = Int(seconds * sr), w = 2 * Double.pi * f / sr
        var x = [Float](repeating: 0, count: n)
        /// A partial only if it fits below what can be heard (even after raising it half an octave).
        func fits(_ ratio: Double) -> Double { f * ratio < sr * 0.3 ? 1 : 0 }
        if tone == 3 {
            // Plucked string: a noise that goes round, rounder each time. One round is P samples and the
            // mean of two neighbors adds another half: between the two, an exact period.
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
            // Without the DC step the noise leaves.
            var dc = 0.0
            for i in 0..<n { dc += (y[i] - dc) * 0.002; x[i] = Float(y[i] - dc) }
        } else {
            for i in 0..<n {
                let t = Double(i) / sr, p = w * Double(i)
                let v: Double
                switch tone {
                case 0: // phase modulation: body and a reed hit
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
        // Click-free start and end, and all with the same ceiling.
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
    /// Prepares the keyboard sounds (once, off the main thread).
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
