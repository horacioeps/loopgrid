import Darwin
import Foundation
import Synchronization

/// Reloj de la máquina (`mach_absolute_time`) en segundos. Las marcas de tiempo del micro y de
/// la salida de audio vienen en esta escala, así que se pueden comparar entre sí.
public enum HostTime {
    private static let factor: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    public static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * factor }
    public static func ticks(_ seconds: Double) -> UInt64 { UInt64(max(0, seconds / factor).rounded()) }
    public static var now: Double { seconds(mach_absolute_time()) }
}

/// Dónde va el transporte del mezclador, publicado desde el hilo de audio sin bloqueos
/// (un «seqlock»: el lector reintenta si el escritor estaba a medias).
public final class TransportClock: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        /// Fotograma del mezclador y tiempo musical (en tiempos) al final del último bloque.
        public var frame: Int64 = 0
        public var beat: Double = 0
        /// Tempo efectivo (el de la sesión por el empujón de SEGUIR).
        public var bpm: Double = 120
        /// Hora del reloj de la máquina (s) en que ese fotograma sale por la salida de audio.
        public var host: Double = 0
        public var playing = false

        /// Tiempo musical en la hora `t` (misma escala que `host`), extrapolado al tempo actual.
        public func beat(at t: Double) -> Double { beat + (t - host) * bpm / 60 }
    }

    private let seq = Atomic<Int>(0)
    private let frame = Atomic<Int64>(0)
    private let beat = Atomic<UInt64>(0)
    private let bpm = Atomic<UInt64>(0)
    private let host = Atomic<UInt64>(0)
    private let playing = Atomic<Bool>(false)

    public init() {}

    /// Solo el hilo de audio.
    func publish(frame f: Int64, beat b: Double, bpm t: Double, host h: Double, playing p: Bool) {
        seq.add(1, ordering: .sequentiallyConsistent)
        frame.store(f, ordering: .sequentiallyConsistent)
        beat.store(b.bitPattern, ordering: .sequentiallyConsistent)
        bpm.store(t.bitPattern, ordering: .sequentiallyConsistent)
        host.store(h.bitPattern, ordering: .sequentiallyConsistent)
        playing.store(p, ordering: .sequentiallyConsistent)
        seq.add(1, ordering: .sequentiallyConsistent)
    }

    public func snapshot() -> Snapshot {
        for _ in 0..<1000 {
            let s1 = seq.load(ordering: .sequentiallyConsistent)
            if s1 & 1 == 1 { continue }
            let s = Snapshot(frame: frame.load(ordering: .sequentiallyConsistent),
                             beat: Double(bitPattern: beat.load(ordering: .sequentiallyConsistent)),
                             bpm: Double(bitPattern: bpm.load(ordering: .sequentiallyConsistent)),
                             host: Double(bitPattern: host.load(ordering: .sequentiallyConsistent)),
                             playing: playing.load(ordering: .sequentiallyConsistent))
            if seq.load(ordering: .sequentiallyConsistent) == s1 { return s }
        }
        return Snapshot()
    }
}

/// Muestras mono de un productor (hilo de audio) a un consumidor (hilo de análisis), con la
/// hora de cada bloque. El productor solo copia en memoria ya reservada; si el consumidor se
/// queda atrás, salta adelante y pierde lo más viejo.
public final class SampleRing: @unchecked Sendable {
    public struct Stamp: Sendable {
        public var index: Int
        public var host: Double
    }

    public let sampleRate: Double
    private let capacity: Int
    private let mask: Int
    private let data: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let stamps = SPSCRing<Stamp>(capacity: 1024)
    /// Encendido por el consumidor; apagado, el productor no copia nada.
    private let on = Atomic<Bool>(false)

    // Lado del consumidor.
    private var readPos = 0
    private var lastStamp: Stamp?

    public init(seconds: Double, sampleRate: Double) {
        self.sampleRate = sampleRate
        var c = 1
        while c < Int(seconds * sampleRate) { c <<= 1 }
        capacity = c
        mask = c - 1
        data = .allocate(capacity: c)
        data.initialize(repeating: 0, count: c)
    }

    deinit { data.deallocate() }

    public var isEnabled: Bool {
        get { on.load(ordering: .relaxed) }
        set { on.store(newValue, ordering: .relaxed) }
    }

    // MARK: Productor (tiempo real: sin reservar ni bloquear)

    @inline(__always) private func stamp(_ host: Double) -> Int {
        let w = written.load(ordering: .relaxed)
        _ = stamps.push(Stamp(index: w, host: host))
        return w
    }

    public func write(_ p: UnsafePointer<Float>, _ n: Int, host: Double) {
        guard isEnabled, n > 0 else { return }
        let w = stamp(host)
        for i in 0..<n { data[(w + i) & mask] = p[i] }
        written.store(w + n, ordering: .releasing)
    }

    /// Estéreo a mono (media de los dos canales).
    public func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int, host: Double) {
        guard isEnabled, n > 0 else { return }
        let w = stamp(host)
        for i in 0..<n { data[(w + i) & mask] = 0.5 * (l[i] + r[i]) }
        written.store(w + n, ordering: .releasing)
    }

    // MARK: Consumidor

    /// Copia lo nuevo en `out` (como mucho `max`) y dice la hora de su primera muestra.
    public func read(into out: UnsafeMutablePointer<Float>, max: Int) -> (count: Int, host: Double)? {
        while let s = stamps.pop() { lastStamp = s }
        let w = written.load(ordering: .acquiring)
        if w - readPos > capacity - 4096 { readPos = w - capacity / 2 }
        let n = min(max, w - readPos)
        guard n > 0, let s = lastStamp else { return nil }
        for i in 0..<n { out[i] = data[(readPos + i) & mask] }
        let host = s.host + Double(readPos - s.index) / sampleRate
        readPos += n
        return (n, host)
    }

    /// Olvida lo pendiente (al volver a encender).
    public func reset() {
        while stamps.pop() != nil {}
        readPos = written.load(ordering: .acquiring)
        lastStamp = nil
    }
}
