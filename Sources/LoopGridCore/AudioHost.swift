import AVFoundation
import Foundation

/// El mezclador conectado a la salida de audio real.
public final class AudioHost {
    public let engine = AVAudioEngine()
    public let mixer: Mixer
    /// Plato A (`mixer`) y, si hay, el B, sumados con el crossfader (`Decks.swift`). Sin B suena
    /// exactamente el A. La suma sale por un solo nodo (`source`): grabar ahí capta los dos.
    public let bus: DeckBus
    /// Lo último que ha sonado, para compartir un trozo sin haber grabado.
    public let recent: RecentAudio
    /// Las dos salidas (altavoces y auriculares). De serie, una sola.
    public let phones: PhonesTap
    private var source: AVAudioSourceNode!
    private var recordFile: AVAudioFile?
    private var recordedFrames: Int64 = 0
    private let recordLock = NSLock()
    private var configObserver: NSObjectProtocol?

    public init() throws {
        #if os(iOS)
        // En el iPad: que suene aunque el interruptor de silencio esté puesto, y sin mezclar con otras apps.
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playback, mode: .default)
        try audioSession.setPreferredIOBufferDuration(0.005)
        try audioSession.setActive(true)
        #endif
        let hw = engine.outputNode.outputFormat(forBus: 0)
        let sr = hw.sampleRate > 0 ? hw.sampleRate : 48000
        mixer = Mixer(sampleRate: sr)
        bus = DeckBus(a: mixer)
        recent = RecentAudio(sampleRate: sr)
        phones = PhonesTap(sampleRate: sr)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2) else {
            throw Warper.WarpError.engine("formato de salida")
        }
        let bus = self.bus, recent = self.recent, phones = self.phones
        source = AVAudioSourceNode(format: format) { _, timestamp, frameCount, bufferList -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(bufferList)
            guard list.count >= 2,
                  let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self)
            else { return noErr }
            // La hora del bloque, para que SEGUIR sepa cuándo sale cada tiempo (0 si no la trae).
            let ts = timestamp.pointee
            let host = ts.mFlags.contains(.hostTimeValid) ? ts.mHostTime : 0
            phones.render(bus, frames: Int(frameCount), left: l, right: r, hostTime: host, recent: recent)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1
        try engine.start()
        trace("engine", "audio arrancado", [
            "sampleRate": sr, "outputDevice": hw.description,
            "ioBufferDuration": engine.outputNode.presentationLatency,
        ])

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let newRate = self.engine.outputNode.outputFormat(forBus: 0).sampleRate
            trace("engine", "cambio de dispositivo de audio", ["newSampleRate": newRate, "mixerRate": sr])
            do { try self.engine.start() } catch {
                trace("error", "no se pudo rearrancar el audio", ["error": "\(error)"])
            }
        }
    }

    /// Pruebas sin que suene nada por los altavoces: la grabación se toma antes de la salida.
    public private(set) var isSilent = false
    var onSilent: ((Bool) -> Void)?

    public func setSilent(_ silent: Bool) {
        isSilent = silent
        onSilent?(silent)
        engine.mainMixerNode.outputVolume = silent ? 0 : 1
        trace("engine", silent ? "salida silenciada (prueba)" : "salida activa")
    }

    /// Graba lo que sale del mezclador a WAV: lo mismo que se oye, después del master y sus
    /// efectos (el limitador incluido), y antes del volumen de salida (así también en `--silent`).
    /// De serie, coma flotante de 32 bits (las pruebas del Mac, `--record`); el botón ● REC del
    /// iPad graba a 24 bits enteros. El hilo de audio no hace nada nuevo: el tap lo entrega
    /// AVAudioEngine en un hilo suyo, y ahí se escribe el fichero.
    public func startRecording(to url: URL, bitDepth: Int = 32) throws {
        stopRecording()
        let format = source.outputFormat(forBus: 0)
        try? FileManager.default.removeItem(at: url)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVLinearPCMIsNonInterleaved: false,
        ]
        if bitDepth == 32 {
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
        } else {
            settings[AVLinearPCMBitDepthKey] = bitDepth
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        recordLock.lock()
        recordFile = file
        recordedFrames = 0
        recordLock.unlock()
        source.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.recordLock.lock()
            defer { self.recordLock.unlock() }
            guard let file = self.recordFile else { return }
            try? file.write(from: buffer)
            self.recordedFrames += Int64(buffer.frameLength)
        }
        trace("engine", "grabando salida", ["path": url.path, "bits": bitDepth, "sampleRate": format.sampleRate])
    }

    public var isRecording: Bool {
        recordLock.lock(); defer { recordLock.unlock() }
        return recordFile != nil
    }

    /// Cierra el fichero (cabecera WAV con su tamaño final). Devuelve los cuadros escritos.
    @discardableResult
    public func stopRecording() -> Int64 {
        recordLock.lock()
        let open = recordFile != nil
        recordLock.unlock()
        guard open else { return 0 }
        source.removeTap(onBus: 0)
        recordLock.lock()
        recordFile?.close()
        recordFile = nil
        let frames = recordedFrames
        recordLock.unlock()
        trace("engine", "grabación cerrada", ["frames": frames])
        return frames
    }
}
