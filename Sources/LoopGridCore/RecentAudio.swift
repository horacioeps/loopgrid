import Foundation

/// Los últimos 60 segundos de lo que sale por los altavoces, siempre a mano para compartir un trozo que
/// ya ha sonado. El hilo de audio solo copia muestras a memoria reservada de antemano: ni bloquea ni
/// reserva. Quien lee copia el tramo y luego comprueba que no se haya pisado mientras tanto.
public final class RecentAudio: @unchecked Sendable {
    public static let seconds = 60.0
    public let sampleRate: Double
    private let capacity: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    /// Muestras escritas desde el principio. Solo escribe el hilo de audio.
    private let written: UnsafeMutablePointer<Int64>

    public init(sampleRate: Double, seconds: Double = RecentAudio.seconds) {
        self.sampleRate = sampleRate
        // Dos segundos de colchón: lo más viejo que se pide no se pisa mientras se copia.
        capacity = Int((seconds + 2) * sampleRate)
        left = .allocate(capacity: capacity)
        right = .allocate(capacity: capacity)
        left.initialize(repeating: 0, count: capacity)
        right.initialize(repeating: 0, count: capacity)
        written = .allocate(capacity: 1)
        written.initialize(to: 0)
    }

    deinit { left.deallocate(); right.deallocate(); written.deallocate() }

    public func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            let at = Int((written.pointee + Int64(done)) % Int64(capacity)), n = min(frames - done, capacity - at)
            (left + at).update(from: l + done, count: n)
            (right + at).update(from: r + done, count: n)
            done += n
        }
        OSMemoryBarrier()
        written.pointee += Int64(frames)
    }

    /// Lo último, hasta `seconds`; menos si aún no ha sonado tanto. nil: nada, o no se pudo leer entero.
    public func last(_ seconds: Double) -> StereoBuffer? {
        let end = written.pointee
        OSMemoryBarrier()
        let n = Int(min(Double(end), min(seconds, Self.seconds) * sampleRate, Double(capacity)))
        guard n > 0 else { return nil }
        var out = StereoBuffer(frames: n, sampleRate: sampleRate)
        let from = end - Int64(n)
        for (src, isLeft) in [(left, true), (right, false)] {
            func copy(_ d: UnsafeMutablePointer<Float>) {
                var done = 0
                while done < n {
                    let at = Int((from + Int64(done)) % Int64(capacity)), k = min(n - done, capacity - at)
                    (d + done).update(from: src + at, count: k)
                    done += k
                }
            }
            if isLeft { out.left.withUnsafeMutableBufferPointer { copy($0.baseAddress!) } } else { out.right.withUnsafeMutableBufferPointer { copy($0.baseAddress!) } }
        }
        OSMemoryBarrier()
        return written.pointee - from <= Int64(capacity) ? out : nil
    }
}

extension StereoBuffer {
    /// Sin el silencio de delante y de detrás, con 10 ms de entrada y 300 de salida: listo para mandar.
    public func readyToShare() -> StereoBuffer? {
        let floor: Float = 0.001
        guard let a = (0..<frames).first(where: { abs(left[$0]) > floor || abs(right[$0]) > floor }),
              let b = (0..<frames).last(where: { abs(left[$0]) > floor || abs(right[$0]) > floor }), b - a > Int(sampleRate / 2) else { return nil }
        var x = slice(a..<(b + 1))
        let fi = Int(0.01 * sampleRate), fo = min(x.frames / 4, Int(0.3 * sampleRate))
        for i in 0..<min(fi, x.frames) { let g = Float(i) / Float(fi); x.left[i] *= g; x.right[i] *= g }
        for i in 0..<fo { let g = Float(i) / Float(fo), j = x.frames - 1 - i; x.left[j] *= g; x.right[j] *= g }
        return x
    }
}
