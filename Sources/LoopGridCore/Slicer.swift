import Foundation
import LoopGridRemote

/// Trocea un clip por sus ataques para tocarlo en los pads (y reconstruirlo).
///
/// 1. Envolvente de ataques (flujo espectral, ventana de 512 y salto de 64: ~1,3 ms).
/// 2. Picos de la envolvente: candidatos.
/// 3. Cada candidato se afina en la forma de onda: primer punto donde el máximo de los 10 ms
///    anteriores pasa del 5 % de la subida; el corte, 0,5 ms antes y en el cruce por cero
///    anterior más cercano. Su fuerza es lo que sube la forma de onda.
/// 4. Se juntan los que quedan muy cerca (el más tardío se va), se deja el 0 siempre y, si
///    sobran, se quitan los más flojos hasta 16.
/// Sin ataques claros (menos de tres trozos), el clip va en partes iguales.
public enum Slicer {
    public struct Result: Sendable {
        /// Fotograma donde empieza cada trozo (el primero, 0), en orden.
        public var cuts: [Int]
        /// Partes iguales: sin ataques claros o pedido así.
        public var even: Bool
    }

    /// Antes del ataque (para no comerse el principio del golpe).
    static let preroll = 0.0005
    /// Como mucho tan atrás para buscar el cruce por cero.
    static let zeroSearch = 0.001

    /// Cortes por ataques de `mono`. `beatFrames`: fotogramas por tiempo del clip (para no
    /// partir más fino que una décima de tiempo).
    public static func attacks(_ mono: [Float], sampleRate sr: Double, beatFrames: Double,
                               maxSlices: Int = DrumCatalog.padCount) -> Result {
        let n = mono.count
        guard n > Int(0.05 * sr) else { return Result(cuts: [0], even: true) }
        let hop = 64, size = 512
        let (env, fr) = TempoDetector.onsetEnvelope(mono, sampleRate: sr, fftSize: size, hop: hop)
        guard let mx = env.max(), mx > 0 else { return even(frames: n, count: maxSlices, beatFrames: beatFrames) }
        // Picos: por encima del 8 % del mayor y máximos en ±40 ms.
        let threshold = mx * 0.08
        let w = max(1, Int(0.04 * fr))
        var cands: [(frame: Int, strength: Double)] = []
        for i in 1..<max(1, env.count - 1) where env[i] > threshold {
            var isMax = true
            for k in max(0, i - w)...min(env.count - 1, i + w) where k != i && (env[k] > env[i] || (env[k] == env[i] && k < i)) {
                isMax = false
                break
            }
            guard isMax else { continue }
            // El centro de la ventana es donde el flujo sube más con un golpe seco.
            let center = i * hop + size / 2
            // Fuerza: lo que sube la forma de onda (un bombo fuerte vale más que un charles flojo).
            if let r = refine(mono, around: center, sampleRate: sr) { cands.append((r.cut, Double(r.rise))) }
        }
        cands.sort { $0.frame < $1.frame }
        let minGap = Int(max(0.05 * sr, 0.1 * beatFrames))
        // Juntar: el que llega demasiado pronto tras otro se queda dentro de ese trozo.
        var kept: [(frame: Int, strength: Double)] = []
        for c in cands {
            if let last = kept.last, c.frame - last.frame < minGap {
                kept[kept.count - 1].strength = max(last.strength, c.strength)
                continue
            }
            kept.append(c)
        }
        // El primer trozo empieza en 0: un ataque muy cerca del principio se lleva allí.
        if let first = kept.first, first.frame < minGap {
            kept[0].frame = 0
            kept[0].strength = .infinity
        } else {
            kept.insert((0, .infinity), at: 0)
        }
        // Del final no puede salir un trozo de nada.
        while kept.count > 1, n - kept[kept.count - 1].frame < minGap / 2 { kept.removeLast() }
        while kept.count > maxSlices {
            let weakest = kept.indices.dropFirst().min { kept[$0].strength < kept[$1].strength }!
            kept.remove(at: weakest)
        }
        if kept.count < 3 { return even(frames: n, count: maxSlices, beatFrames: beatFrames) }
        return Result(cuts: kept.map(\.frame), even: false)
    }

    /// Partes iguales: 16 (o menos si el clip es muy corto: trozos de 50 ms como poco).
    public static func even(frames n: Int, count: Int = DrumCatalog.padCount, beatFrames: Double) -> Result {
        let k = max(1, min(count, n / 2400))
        return Result(cuts: (0..<k).map { $0 * n / k }, even: true)
    }

    /// Primer punto del ataque cerca de `center`. Envolvente: el máximo de |x| en los 10 ms
    /// anteriores (sube en la misma muestra del golpe y no tiene valles en la cola de un bombo
    /// grave, que si no parecen silencios). El ataque es donde pasa del nivel de antes más el
    /// 5 % de la subida. Devuelve el corte (un poco antes, en un cruce por cero) y la subida,
    /// o nil si ahí no sube nada.
    static func refine(_ x: [Float], around center: Int, sampleRate sr: Double) -> (cut: Int, rise: Float)? {
        let n = x.count
        let ms = sr / 1000
        let lo = max(0, center - Int(14 * ms)), hi = min(n, center + Int(14 * ms))
        guard hi - lo > 16 else { return nil }
        let hold = Int(10 * ms)
        let from = max(0, lo - hold)
        // Máximo deslizante (cola doble): O(n).
        var env = [Float](repeating: 0, count: hi - from)
        var dq: [Int] = []
        dq.reserveCapacity(hold + 1)
        var head = 0
        for i in from..<hi {
            let v = abs(x[i])
            while dq.count > head, abs(x[dq[dq.count - 1]]) <= v { dq.removeLast() }
            dq.append(i)
            if dq[head] <= i - hold { head += 1 }
            env[i - from] = abs(x[dq[head]])
        }
        func e(_ i: Int) -> Float { env[i - from] }
        var peak: Float = 0, peakAt = lo
        for i in lo..<hi where e(i) > peak { peak = e(i); peakAt = i }
        // Nivel de antes: lo más bajo de la envolvente antes del pico (la cola del golpe anterior).
        var base = peak, minAt = lo
        for i in lo..<peakAt where e(i) <= base { base = e(i); minAt = i }
        guard peak > base * 1.6 + 1e-4 else { return nil }
        let thr = base + 0.05 * (peak - base)
        var onset = minAt
        while onset < peakAt, e(onset) < thr { onset += 1 }
        return (zeroCrossing(x, before: max(0, onset - Int(preroll * sr)), within: Int(zeroSearch * sr)), peak - base)
    }

    /// El cruce por cero más cercano antes de `f` (o `f` si no hay ninguno cerca).
    static func zeroCrossing(_ x: [Float], before f: Int, within: Int) -> Int {
        guard f > 0, f < x.count else { return max(0, min(f, x.count - 1)) }
        var i = f
        while i > max(0, f - within) {
            if x[i] == 0 || (x[i] > 0) != (x[i - 1] > 0) { return i }
            i -= 1
        }
        return f
    }

    /// Pone `starts` (en tiempos del clip) en fotogramas de un clip de `frames` fotogramas y
    /// `beats` tiempos. Para volver a cortar el mismo clip tras un cambio de tempo: el corte va
    /// justo en su tiempo (no en un cruce por cero), para que la lección siga cuadrando con el
    /// clip al fotograma; el fundido de entrada de 0,2 ms evita el chasquido.
    public static func frames(atBeats starts: [Double], frames n: Int, beats: Double) -> [Int] {
        guard beats > 0, n > 0 else { return [0] }
        let per = Double(n) / beats
        var out: [Int] = []
        for (i, b) in starts.enumerated() {
            let c = i == 0 ? 0 : Int((b * per).rounded())
            if let last = out.last, c <= last { out.append(last + 1) } else { out.append(min(n - 1, c)) }
        }
        return out
    }

    /// Los trozos de un clip entre cortes (el último, hasta el final), con un fundido de entrada
    /// mínimo y uno de salida corto: el corte está justo antes del ataque siguiente.
    public static func cut(_ clip: ClipBuffer, at cuts: [Int], sampleRate sr: Double) -> [StereoBuffer] {
        var out: [StereoBuffer] = []
        for (i, a) in cuts.enumerated() {
            let b = i + 1 < cuts.count ? cuts[i + 1] : clip.frames
            guard b > a else { continue }
            var buf = StereoBuffer(frames: b - a, sampleRate: sr)
            buf.left.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: clip.left + a, count: b - a) }
            buf.right.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: clip.right + a, count: b - a) }
            DrumKits.fadeEdges(&buf, fadeIn: 0.0002, fadeOut: 0.002)
            out.append(buf)
        }
        return out
    }

    /// Forma de onda de un trozo: `points` picos de 0 a 255 (relativos al pico del clip).
    public static func waveform(_ b: StereoBuffer, points: Int = 24, reference: Float) -> [UInt8] {
        guard b.frames > 0, reference > 0 else { return [] }
        let per = max(1, b.frames / points)
        return (0..<points).map { p in
            let a = p * per, e = min(b.frames, a + per)
            guard a < e else { return 0 }
            var m: Float = 0
            for i in a..<e { m = max(m, abs(b.left[i]), abs(b.right[i])) }
            return UInt8(max(0, min(255, (m / reference * 255).rounded())))
        }
    }
}

extension ClipBuffer {
    /// Mezcla mono del clip (para analizarlo).
    var mono: [Float] {
        var out = [Float](repeating: 0, count: frames)
        for i in 0..<frames { out[i] = 0.5 * (left[i] + right[i]) }
        return out
    }

    /// Largo en tiempos: el del loop o, en un golpe, lo que dura al tempo `bpm`.
    func lengthBeats(bpm: Double, sampleRate: Double) -> Double {
        isLoop && beats > 0 ? beats : Double(frames) / sampleRate * bpm / 60
    }
}

extension DrumKits {
    /// Un banco con los trozos de un clip: el pad i es el trozo i (en orden), todos en el mismo
    /// grupo de choke, así tocados en orden suenan como el clip.
    public static func sliceKit(of clip: ClipBuffer, cuts: [Int], name: String, sampleRate sr: Double)
        -> (kit: DrumKitBuffer, waves: [[UInt8]]) {
        let n = DrumCatalog.padCount
        let parts = Slicer.cut(clip, at: cuts, sampleRate: sr)
        var buffers = [StereoBuffer?](repeating: nil, count: n)
        var waves = [[UInt8]](repeating: [], count: n)
        var ref: Float = 0
        for i in 0..<clip.frames { ref = max(ref, abs(clip.left[i]), abs(clip.right[i])) }
        for (i, p) in parts.prefix(n).enumerated() {
            buffers[i] = p
            waves[i] = Slicer.waveform(p, reference: ref)
        }
        let names = (0..<n).map { $0 < parts.count ? "Trozo \($0 + 1)" : "" }
        let kit = DrumKitBuffer(name: slicePrefix + name, buffers: buffers, names: names,
                                chokes: Array(repeating: 1, count: n), semis: Array(repeating: 0, count: n),
                                gains: Array(repeating: 1, count: n), pitched: false)
        return (kit, waves)
    }
}
