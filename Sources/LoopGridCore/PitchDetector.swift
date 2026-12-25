import Accelerate
import Foundation

public struct PitchEstimate: Codable, Sendable {
    public var hz: Double
    /// MIDI con decimales: 69.17 = La4 diecisiete cents alto.
    public var midi: Double
    public var note: String
    /// Desviación respecto a la nota más cercana, en cents (-50...50).
    public var cents: Double
    /// 0...1: fracción de tramos con altura clara por su claridad media.
    public var confidence: Double
    public var voicedFrames: Int

    public var nearestMidi: Int { Int(midi.rounded()) }
}

/// Altura de un sample de una sola nota con YIN (de Cheveigné y Kawahara, 2002).
///
/// Se salta el ataque, que es ruido, y analiza la parte que suena hasta que la
/// energía cae 40 dB. La mediana de los tramos con altura clara es la nota.
public enum PitchDetector {
    public static func detect(_ mono: [Float], sampleRate: Double, minHz: Double = 30, maxHz: Double = 2000) -> PitchEstimate? {
        let window = sampleRate > 60_000 ? 4096 : 2048
        let tauMin = max(2, Int(sampleRate / maxHz))
        let tauMax = min(window - 1, Int(sampleRate / minHz))
        let hop = window / 2
        guard mono.count > window + tauMax else { return nil }

        // Ataque: el máximo dentro de los primeros 250 ms; se empieza 30 ms después.
        let searchEnd = min(mono.count, Int(0.25 * sampleRate))
        var peakIdx = 0
        var peak: Float = 0
        for i in 0..<searchEnd where abs(mono[i]) > peak { peak = abs(mono[i]); peakIdx = i }
        let start = min(peakIdx + Int(0.03 * sampleRate), mono.count - window - tauMax - 1)
        let end = min(mono.count - window - tauMax, start + Int(1.5 * sampleRate))
        guard start >= 0, end > start else { return nil }

        let globalRms = DSP.rms(mono[start..<min(mono.count, start + window)])
        var d = [Float](repeating: 0, count: tauMax + 1)
        var pitches: [Double] = []
        var clarities: [Double] = []
        var frames = 0

        mono.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress!
            var offset = start
            while offset < end {
                frames += 1
                let frameRms = DSP.rms(mono[offset..<(offset + window)])
                if frameRms < globalRms * 0.01 { break } // -40 dB: ya no suena

                // Diferencia cuadrática para cada retardo.
                for tau in 1...tauMax {
                    var v: Float = 0
                    vDSP_distancesq(base + offset, 1, base + offset + tau, 1, &v, vDSP_Length(window))
                    d[tau] = v
                }
                // Diferencia normalizada por la media acumulada.
                var running: Float = 0
                var cmnd = [Float](repeating: 1, count: tauMax + 1)
                for tau in 1...tauMax {
                    running += d[tau]
                    cmnd[tau] = running > 0 ? d[tau] * Float(tau) / running : 1
                }
                // Primer mínimo por debajo del umbral; si no lo hay, el mínimo global.
                var chosen = -1
                var tau = tauMin
                while tau < tauMax {
                    if cmnd[tau] < 0.15 {
                        while tau + 1 < tauMax && cmnd[tau + 1] < cmnd[tau] { tau += 1 }
                        chosen = tau
                        break
                    }
                    tau += 1
                }
                if chosen < 0 {
                    var best: Float = 1
                    for t in tauMin..<tauMax where cmnd[t] < best { best = cmnd[t]; chosen = t }
                    if best > 0.35 { chosen = -1 }
                }
                if chosen > tauMin && chosen < tauMax {
                    let off = DSP.parabolicOffset(Double(cmnd[chosen - 1]), Double(cmnd[chosen]), Double(cmnd[chosen + 1]))
                    let t = Double(chosen) + off
                    pitches.append(sampleRate / t)
                    clarities.append(Double(1 - cmnd[chosen]))
                }
                offset += hop
            }
        }

        guard !pitches.isEmpty else { return nil }
        let logMedian = DSP.median(pitches.map { log2($0) })
        let hz = pow(2, logMedian)
        // Solo cuentan los tramos que están a menos de medio semitono de la mediana.
        let agreeing = pitches.indices.filter { abs(12 * log2(pitches[$0] / hz)) < 0.5 }
        let clarity = agreeing.isEmpty ? 0 : agreeing.map { clarities[$0] }.reduce(0, +) / Double(agreeing.count)
        let confidence = clarity * Double(agreeing.count) / Double(max(frames, 1))
        let midi = 69 + 12 * log2(hz / 440)
        let nearest = Int(midi.rounded())
        return PitchEstimate(
            hz: hz, midi: midi, note: NoteName.midi(nearest),
            cents: ((midi - Double(nearest)) * 1000).rounded() / 10,
            confidence: confidence, voicedFrames: agreeing.count
        )
    }
}
