import Accelerate
import AVFoundation
import Foundation

/// Cambio de tempo y de tono en diferido, con el AVAudioUnitTimePitch del sistema.
///
/// El clip se renderiza una vez al tempo y la tonalidad del proyecto, y el
/// mezclador solo tiene que leerlo. Así la reproducción es exacta y se puede
/// probar sin tarjeta de sonido. Cuando cambia el tempo, se vuelve a renderizar
/// en segundo plano; mientras tanto el mezclador hace varispeed para no perder el compás.
public enum Warper {
    /// Solapamiento de ventanas del TimePitch (3...32, el sistema trae 8). Más es más suave.
    nonisolated(unsafe) public static var overlap: Float = 16

    public enum WarpError: Error { case engine(String) }

    private static let latencyLock = NSLock()
    nonisolated(unsafe) private static var latencyCache: [String: Int] = [:]

    public static func render(source: StereoBuffer, plan: WarpPlan) throws -> StereoBuffer {
        let src = source.slice(0..<plan.sourceFrames)
        let sr = source.sampleRate
        switch plan.kind {
        case .loop:
            let out = plan.isIdentity ? src : isNearNative(plan) ? renderNative(src, plan: plan)
                : try renderLoop(src, plan: plan, sampleRate: sr)
            return declickSeam(out)
        case .oneShot:
            if plan.isIdentity { return src }
            let latency = try latencyFrames(rate: plan.rate, cents: plan.cents, sampleRate: sr)
            let rendered = try process(inputs: [src], outFrames: plan.outFrames + latency + 4096,
                                       rate: plan.rate, cents: plan.cents, sampleRate: sr)
            trace("warp", "one-shot renderizado", ["cents": plan.cents, "latencyFrames": latency])
            return rendered.slice(latency..<(latency + plan.outFrames))
        }
    }

    /// A su tempo (o a menos de un 0,5 %) y sin transponer: el TimePitch no pinta nada. Un loop cortado de una
    /// canción nunca mide justo sus tiempos (107,99 BPM en una sesión a 108), y pasarlo por el vocoder de fase
    /// por esas milésimas emborrona los ataques y lo deja como enlatado. Se remuestrea a la longitud exacta:
    /// un 0,5 % son 9 cents como mucho; lo normal, menos de 1.
    static func isNearNative(_ plan: WarpPlan) -> Bool { abs(plan.cents) < 0.5 && abs(plan.rate - 1) <= 0.005 }

    static func renderNative(_ src: StereoBuffer, plan: WarpPlan) -> StereoBuffer {
        // El loop se sigue a sí mismo: antes de la primera muestra va la última.
        let n = src.frames, edge = min(64, n)
        var ring = StereoBuffer(frames: 0, sampleRate: src.sampleRate)
        ring.left = Array(src.left[(n - edge)...]) + src.left + Array(src.left[..<edge])
        ring.right = Array(src.right[(n - edge)...]) + src.right + Array(src.right[..<edge])
        trace("warp", "a su tempo: sin TimePitch", ["rate": plan.rate, "sourceFrames": n, "outFrames": plan.outFrames])
        return resample(ring, start: Double(edge), length: Double(n), to: plan.outFrames)
    }

    /// Loop: tres vueltas seguidas y se queda la del medio, así el TimePitch ve el
    /// material de antes y de después del corte.
    ///
    /// El TimePitch no da exactamente la velocidad pedida (la redondea, con errores
    /// de hasta ~0.2 %, que en un loop de 4 compases son varios milisegundos) ni dice
    /// su latencia. Las dos cosas se miden con una sonda de ráfagas renderizada con los
    /// mismos ajustes y la misma longitud. Con eso se sabe dónde empieza la vuelta del
    /// medio y cuánto dura de verdad, y se remuestrea a la longitud exacta en tiempos.
    ///
    /// El empalme se cierra por construcción: los últimos milisegundos se funden con lo
    /// que en la salida va justo antes del inicio de la vuelta, que es lo que tiene que
    /// sonar antes de la primera muestra del loop.
    static func renderLoop(_ src: StereoBuffer, plan: WarpPlan, sampleRate sr: Double) throws -> StereoBuffer {
        let n = src.frames
        let total = Int(3 * Double(n) / plan.rate) + 8192
        let rendered = try process(inputs: [src, src, src], outFrames: total,
                                   rate: plan.rate, cents: plan.cents, sampleRate: sr)
        let map = try probeMapping(sourceFrames: n, rate: plan.rate, cents: plan.cents, sampleRate: sr)
        let start = map.offset + map.slope * Double(n)
        let period = map.slope * Double(n)
        let count = plan.outFrames
        let step = period / Double(count)
        let fade = min(Int(0.02 * sr), count / 4)

        func extract(_ start: Double) -> (StereoBuffer, StereoBuffer) {
            let pre = resample(rendered, start: start - Double(fade) * step, length: Double(count + fade) * step,
                               to: count + fade)
            return (pre, pre.slice(fade..<(fade + count)))
        }
        var (withPreroll, out) = extract(start)

        // La sonda mide el centro de la energía; el oído sigue el ataque, y el vocoder de
        // fase emborrona los ataques unos milisegundos. Si hay ataques de sobra para medir,
        // se alinean los del resultado con los del original.
        var attackShiftMs = 0.0
        if let srcBpm = plan.sourceBpm {
            let al = Checks.onsetAlignmentMs(source: src, warped: out, sourceBpm: srcBpm, targetBpm: plan.targetBpm)
            if al.matched >= 4, al.matched * 2 >= al.total, al.spreadMs < 3, abs(al.ms) > 0.5, abs(al.ms) < 20 {
                attackShiftMs = al.ms
                (withPreroll, out) = extract(start + al.ms / 1000 * sr)
            }
        }
        for i in 0..<fade {
            let w = Double(i + 1) / Double(fade)
            let gOut = Float(cos(w * .pi / 2)), gIn = Float(sin(w * .pi / 2))
            let j = count - fade + i
            out.left[j] = out.left[j] * gOut + withPreroll.left[i] * gIn
            out.right[j] = out.right[j] * gOut + withPreroll.right[i] * gIn
        }
        trace("warp", "loop renderizado", [
            "rate": plan.rate, "cents": plan.cents, "sourceFrames": n, "outFrames": count,
            "probeOffset": map.offset, "probeSlope": map.slope, "rateError": 1 / (map.slope * plan.rate) - 1,
            "probeResidualFrames": map.residual, "periodMeasured": period, "periodNominal": Double(n) / plan.rate,
            "seamFadeFrames": fade, "attackShiftMs": attackShiftMs,
        ])
        return out
    }

    /// Si el corte del loop salta (pasa en ficheros mal cortados, aunque no se procesen),
    /// microfundido: 2 ms de salida al final y 0.5 ms de entrada al principio.
    static func declickSeam(_ clip: StereoBuffer) -> StereoBuffer {
        let seam = Checks.seamJump(clip)
        guard seam.ratio >= 1.5, clip.frames > 1000 else { return clip }
        var out = clip
        let fadeOut = Int(0.002 * clip.sampleRate), fadeIn = Int(0.0005 * clip.sampleRate)
        for i in 0..<fadeOut {
            let g = Float(fadeOut - i) / Float(fadeOut)
            out.left[clip.frames - fadeOut + i] *= g
            out.right[clip.frames - fadeOut + i] *= g
        }
        for i in 0..<fadeIn {
            let g = Float(i) / Float(fadeIn)
            out.left[i] *= g
            out.right[i] *= g
        }
        trace("warp", "corte del loop suavizado", ["seamRatio": seam.ratio, "jump": seam.jump,
                                                     "after": Checks.seamJump(out).ratio])
        return out
    }

    /// Ajuste lineal entrada → salida del TimePitch con estos ajustes y esta longitud.
    static func probeMapping(sourceFrames n: Int, rate: Double, cents: Double, sampleRate sr: Double)
        throws -> (offset: Double, slope: Double, residual: Double) {
        let burstLen = Int(0.01 * sr)
        let silence = StereoBuffer(frames: n, sampleRate: sr)
        var copies = [silence, silence, silence]
        var positions: [Double] = []
        var rng = Synth.RNG(state: 7)
        // Ráfagas a 1/8, 3/8, 5/8 y 7/8 de cada vuelta.
        for c in 0..<3 {
            for q in [0.125, 0.375, 0.625, 0.875] {
                let p = Int(Double(n) * q)
                guard p + burstLen < n else { continue }
                for i in 0..<burstLen {
                    let w = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(burstLen - 1)))
                    let v = rng.next() * w
                    copies[c].left[p + i] = v
                    copies[c].right[p + i] = v
                }
                positions.append(Double(c * n + p) + Double(burstLen) / 2)
            }
        }
        // En mono: la sonda solo mira un canal, y así cuesta la mitad.
        let out = try process(inputs: copies, outFrames: Int(3 * Double(n) / rate) + 8192,
                              rate: rate, cents: cents, sampleRate: sr, channels: 1)
        // Primera estimación con la latencia de la ráfaga suelta; luego centroide local.
        let rough = Double(try latencyFrames(rate: rate, cents: cents, sampleRate: sr))
        let search = Int(0.03 * sr / min(rate, 1))
        var xs: [Double] = [], ys: [Double] = []
        for p in positions {
            let expected = rough + p / rate
            let lo = max(0, Int(expected) - search), hi = min(out.frames, Int(expected) + search)
            guard hi > lo else { continue }
            var num = 0.0, den = 0.0
            for i in lo..<hi {
                let e = Double(out.left[i] * out.left[i])
                num += e * Double(i)
                den += e
            }
            guard den > 0 else { continue }
            xs.append(p)
            ys.append(num / den)
        }
        guard xs.count >= 2 else { return (rough, 1 / rate, .nan) }
        let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
        var sxy = 0.0, sxx = 0.0
        for i in xs.indices {
            sxy += (xs[i] - mx) * (ys[i] - my)
            sxx += (xs[i] - mx) * (xs[i] - mx)
        }
        let slope = sxy / sxx
        let offset = my - slope * mx
        let residual = (xs.indices.map { pow(ys[$0] - (offset + slope * xs[$0]), 2) }.reduce(0, +) / Double(xs.count)).squareRoot()
        return (offset, slope, residual)
    }

    /// Seno cardinal con ventana de Kaiser (32 puntos, 512 fases): plano hasta 20 kHz a 48 kHz.
    /// Antes era Hermite de 4 puntos, que se come los agudos.
    private static let sincTaps = 32, sincPhases = 512
    private static let sincTable: [Float] = {
        func i0(_ x: Double) -> Double {
            var s = 1.0, k = 1.0, term = 1.0
            while term > 1e-12 * s { term *= (x / (2 * k)) * (x / (2 * k)); s += term; k += 1 }
            return s
        }
        let half = Double(sincTaps / 2), beta = 8.0
        var table = [Float](repeating: 0, count: (sincPhases + 1) * sincTaps)
        for p in 0...sincPhases {
            let frac = Double(p) / Double(sincPhases)
            var row = (0..<sincTaps).map { k -> Double in
                let d = Double(k) - (half - 1) - frac
                let w = abs(d) < half ? i0(beta * (1 - (d / half) * (d / half)).squareRoot()) / i0(beta) : 0
                return (abs(d) < 1e-9 ? 1 : sin(.pi * d) / (.pi * d)) * w
            }
            let sum = row.reduce(0, +)
            row = row.map { $0 / sum }
            for k in 0..<sincTaps { table[p * sincTaps + k] = Float(row[k]) }
        }
        return table
    }()

    /// Remuestrea `length` fotogramas (no enteros) desde `start` a exactamente `count`.
    static func resample(_ b: StereoBuffer, start: Double, length: Double, to count: Int) -> StereoBuffer {
        var out = StereoBuffer(frames: count, sampleRate: b.sampleRate)
        let step = length / Double(count), taps = sincTaps, phases = Double(sincPhases), n = b.frames
        guard n > 0 else { return out }
        func run(_ x: [Float], _ y: inout [Float]) {
            // Con los extremos repetidos, para no mirar en cada muestra si se sale.
            let pad = [Float](repeating: x[0], count: taps), tail = [Float](repeating: x[n - 1], count: taps)
            let z = pad + x + tail
            z.withUnsafeBufferPointer { z in
                sincTable.withUnsafeBufferPointer { h in
                    for i in 0..<count {
                        let pos = min(max(start + Double(i) * step, 0), Double(n - 1))
                        let k = Int(pos), f = (pos - Double(k)) * phases
                        let p = Int(f), u = Float(f - Double(p))
                        let s = z.baseAddress! + taps + k - (taps / 2 - 1), h0 = h.baseAddress! + p * taps
                        var a: Float = 0, c: Float = 0
                        vDSP_dotpr(s, 1, h0, 1, &a, vDSP_Length(taps))
                        vDSP_dotpr(s, 1, h0 + (p < sincPhases ? taps : 0), 1, &c, vDSP_Length(taps))
                        y[i] = a + (c - a) * u
                    }
                }
            }
        }
        run(b.left, &out.left)
        run(b.right, &out.right)
        return out
    }

    /// Ejecuta la cadena player → TimePitch en modo offline y devuelve `outFrames` fotogramas.
    /// Con `channels: 1` solo procesa el canal izquierdo, y el derecho del resultado es una copia.
    static func process(inputs: [StereoBuffer], outFrames: Int, rate: Double, cents: Double, sampleRate: Double,
                        channels: AVAudioChannelCount = 2) throws -> StereoBuffer {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels) else {
            throw WarpError.engine("formato")
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(rate)
        timePitch.pitch = Float(cents)
        timePitch.overlap = overlap
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        let chunk: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunk)
        try engine.start()
        defer { engine.stop() }

        for input in inputs {
            let pcm: AVAudioPCMBuffer?
            if channels == 1 {
                pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.frames))
                pcm?.frameLength = AVAudioFrameCount(input.frames)
                input.left.withUnsafeBufferPointer { pcm?.floatChannelData?[0].update(from: $0.baseAddress!, count: input.frames) }
            } else {
                pcm = AudioIO.makePCM(input)
            }
            guard let pcm else { throw WarpError.engine("buffer") }
            player.scheduleBuffer(pcm, completionHandler: nil)
        }
        player.play()

        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else {
            throw WarpError.engine("buffer de salida")
        }
        var result = StereoBuffer(frames: 0, sampleRate: sampleRate)
        result.left.reserveCapacity(outFrames)
        result.right.reserveCapacity(outFrames)
        while result.frames < outFrames {
            let want = AVAudioFrameCount(min(Int(chunk), outFrames - result.frames))
            let status = try engine.renderOffline(want, to: buffer)
            guard status == .success else { throw WarpError.engine("renderOffline: \(status.rawValue)") }
            let n = Int(buffer.frameLength)
            let data = buffer.floatChannelData!
            result.left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: n))
            result.right.append(contentsOf: UnsafeBufferPointer(start: data[channels == 1 ? 0 : 1], count: n))
        }
        return result
    }

    /// Retardo del TimePitch para estos ajustes, medido con una ráfaga de ruido.
    ///
    /// No basta con `AVAudioNode.latency`, que da 0: hay que medirlo, porque si no
    /// cada clip warpeado llega unos milisegundos tarde respecto a los no warpeados.
    public static func latencyFrames(rate: Double, cents: Double, sampleRate: Double) throws -> Int {
        let key = "\(String(format: "%.4f", rate))|\(Int(cents.rounded()))|\(Int(sampleRate))"
        latencyLock.lock()
        if let cached = latencyCache[key] { latencyLock.unlock(); return cached }
        latencyLock.unlock()

        let frames = Int(sampleRate)
        let burstStart = Int(0.2 * sampleRate)
        let burstLen = Int(0.02 * sampleRate)
        var probe = StereoBuffer(frames: frames, sampleRate: sampleRate)
        var rng = SystemRandomNumberGenerator()
        for i in 0..<burstLen {
            let w = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(burstLen - 1)))
            let v = Float.random(in: -1...1, using: &rng) * w
            probe.left[burstStart + i] = v
            probe.right[burstStart + i] = v
        }
        let out = try process(inputs: [probe], outFrames: Int(Double(frames) / rate) + 8192,
                              rate: rate, cents: cents, sampleRate: sampleRate)
        let centerIn = (Double(burstStart) + Double(burstLen) / 2) / rate
        let centerOut = energyCentroid(out.left)
        let latency = max(0, Int((centerOut - centerIn).rounded()))

        latencyLock.lock()
        latencyCache[key] = latency
        latencyLock.unlock()
        trace("warp", "latencia medida", ["rate": rate, "cents": cents, "latencyFrames": latency])
        return latency
    }

    /// Centro de gravedad de la energía alrededor del máximo (±30 ms).
    static func energyCentroid(_ x: [Float]) -> Double {
        guard let peak = x.indices.max(by: { abs(x[$0]) < abs(x[$1]) }) else { return 0 }
        let span = 1500
        var num = 0.0, den = 0.0
        for i in max(0, peak - span)..<min(x.count, peak + span) {
            let e = Double(x[i] * x[i])
            num += e * Double(i)
            den += e
        }
        return den > 0 ? num / den : Double(peak)
    }
}
