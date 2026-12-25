import AVFoundation
import Foundation
import os

/// El oído de SEGUIR: micro → `LiveBeatTracker`, con la salida del mezclador como referencia.
///
/// - El micro va en un `AVAudioEngine` aparte (el de la salida no se toca) con un `AVAudioSinkNode`:
///   su bloque corre en el hilo de audio y solo copia a un anillo ya reservado.
/// - Un hilo propio (cada 20 ms) vacía los dos anillos y analiza; el estado se lee con `state`.
/// - En el iPad, la sesión de audio pasa a `.playAndRecord` con `.defaultToSpeaker` (que siga
///   sonando por el altavoz y no por el auricular) y `.allowBluetoothA2DP`, y vuelve a `.playback`
///   al apagar. El bloque de E/S se vuelve a pedir de 5 ms, como en `AudioHost`.
/// - Sin permiso de micro no arranca: la app sigue igual (`start` devuelve el error).
/// - Pruebas: `inject` mete audio en lugar del micro (AutoTest), con las mismas horas.
public final class LiveListen {
    public enum Failure: Error, CustomStringConvertible {
        case denied, noInput, engine(String)
        public var description: String {
            switch self {
            case .denied: return "sin permiso de micro"
            case .noInput: return "no hay micro"
            case .engine(let m): return "micro: \(m)"
            }
        }
    }

    public let mixer: Mixer
    public private(set) var tracker: LiveBeatTracker?
    private var engine: AVAudioEngine?
    private var sink: AVAudioSinkNode?
    private var micRing: SampleRing?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "loopgrid.seguir", qos: .userInitiated)
    private var lock = os_unfair_lock()
    private var latest = LiveBeatTracker.State()
    private var scratch: UnsafeMutablePointer<Float>
    private let scratchSize = 1 << 15
    /// Latencias del sistema (s): entrada, salida y bloque de E/S.
    public private(set) var latencies = (input: 0.0, output: 0.0, io: 0.0)
    public private(set) var running = false
    /// Tempo de la sesión, para elegir entre doble y mitad.
    public var preferredBpm: Double = 120 {
        didSet { let v = preferredBpm; queue.async { [weak self] in self?.tracker?.preferredBpm = v } }
    }

    public init(mixer: Mixer) {
        self.mixer = mixer
        scratch = .allocate(capacity: scratchSize)
    }

    deinit {
        stop()
        scratch.deallocate()
    }

    /// Lo último del detector (desde cualquier hilo).
    public var state: LiveBeatTracker.State {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return latest
    }

    /// Pide el permiso de micro (en el principal).
    public static func requestPermission(_ done: @escaping (Bool) -> Void) {
        #if os(iOS)
        AVAudioApplication.requestRecordPermission { ok in DispatchQueue.main.async { done(ok) } }
        #else
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: done(true)
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
        default: done(false)
        }
        #endif
    }

    /// Enciende el micro. `inject`: en vez del micro, audio de prueba (mono, a `injectRate`) que se
    /// irá metiendo a tiempo real, como si llegara por el micro.
    public func start(inject: [Float]? = nil, injectRate: Double = 48000) throws {
        guard !running else { return }
        var rate = injectRate
        if inject == nil {
            #if os(iOS)
            let s = AVAudioSession.sharedInstance()
            guard AVAudioApplication.shared.recordPermission == .granted else { throw Failure.denied }
            do {
                try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
                try s.setPreferredIOBufferDuration(0.005)
                try s.setActive(true)
            } catch { throw Failure.engine("\(error)") }
            guard s.isInputAvailable else { throw Failure.noInput }
            latencies = (s.inputLatency, s.outputLatency, s.ioBufferDuration)
            #endif
            let e = AVAudioEngine()
            let input = e.inputNode
            let format = input.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInput }
            rate = format.sampleRate
            let ring = SampleRing(seconds: 3, sampleRate: rate)
            ring.isEnabled = true
            let node = AVAudioSinkNode { timestamp, frames, list -> OSStatus in
                // Hilo de audio: copiar el primer canal y la hora, nada más.
                let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
                guard let first = abl.first, let p = first.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                let ts = timestamp.pointee
                let host = ts.mFlags.contains(.hostTimeValid) ? HostTime.seconds(ts.mHostTime) : HostTime.now
                ring.write(p, Int(frames), host: host)
                return noErr
            }
            e.attach(node)
            e.connect(input, to: node, format: format)
            do { try e.start() } catch { throw Failure.engine("\(error)") }
            engine = e
            sink = node
            micRing = ring
        } else {
            let ring = SampleRing(seconds: 3, sampleRate: rate)
            ring.isEnabled = true
            micRing = ring
            startInjection(inject!, rate: rate, ring: ring)
        }

        var p = LiveBeatTracker.Params()
        // Ida y vuelta según el sistema; luego se mide con el eco de lo que suena.
        p.roundTrip = max(0.01, latencies.input + latencies.output + latencies.io)
        let t = LiveBeatTracker(micRate: rate, outputRate: mixer.sampleRate, params: p)
        t.preferredBpm = preferredBpm
        tracker = t
        mixer.monitor.reset()
        mixer.monitor.isEnabled = true
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.02, repeating: 0.02)
        timer.setEventHandler { [weak self] in self?.process() }
        timer.resume()
        self.timer = timer
        running = true
        trace("seguir", "micro encendido", ["rate": rate, "inputLatency": latencies.input, "outputLatency": latencies.output,
                                            "io": latencies.io, "injected": inject != nil])
    }

    private var injectTimer: DispatchSourceTimer?

    /// Mete el audio de prueba a ritmo real, en bloques de 10 ms, con la hora de ahora.
    private func startInjection(_ samples: [Float], rate: Double, ring: SampleRing) {
        let block = Int(rate * 0.01)
        var pos = 0
        let t0 = HostTime.now
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "loopgrid.seguir.prueba", qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: 0.005)
        timer.setEventHandler {
            let due = Int((HostTime.now - t0) * rate)
            while pos + block <= due {
                let start = pos % samples.count
                samples.withUnsafeBufferPointer { b in
                    if start + block <= b.count {
                        ring.write(b.baseAddress! + start, block, host: t0 + Double(pos) / rate)
                    }
                }
                pos += block
            }
        }
        timer.resume()
        injectTimer = timer
    }

    private func process() {
        guard let t = tracker, let ring = micRing else { return }
        while let r = mixer.monitor.read(into: scratch, max: scratchSize) { t.feedOutput(scratch, r.count, host: r.host) }
        while let r = ring.read(into: scratch, max: scratchSize) { t.feedMic(scratch, r.count, host: r.host) }
        let s = t.state
        os_unfair_lock_lock(&lock)
        latest = s
        os_unfair_lock_unlock(&lock)
    }

    public func stop() {
        guard running else { return }
        running = false
        injectTimer?.cancel()
        injectTimer = nil
        timer?.cancel()
        timer = nil
        mixer.monitor.isEnabled = false
        engine?.stop()
        if let e = engine, let n = sink { e.detach(n) }
        engine = nil
        sink = nil
        queue.sync {}
        tracker = nil
        micRing = nil
        #if os(iOS)
        // De vuelta a solo salida, como la deja `AudioHost`.
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default)
        try? s.setPreferredIOBufferDuration(0.005)
        try? s.setActive(true)
        #endif
        os_unfair_lock_lock(&lock)
        latest = LiveBeatTracker.State()
        os_unfair_lock_unlock(&lock)
        trace("seguir", "micro apagado")
    }
}
