import AVFoundation
import Foundation

/// Preescucha: un sample de la librería suena suelto, en bucle, al tempo y en la tonalidad de
/// la sesión, sin entrar en la parrilla. Va por su propio reproductor de AVAudioEngine junto al
/// mezclador de LoopGrid (no toca el hilo de audio del mezclador). Si el transporte suena,
/// entra en el siguiente compás.
public final class ClipPreview {
    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var connectedFormat: AVAudioFormat?
    private var token = 0
    /// El que suena (o está cargando).
    public private(set) var playingPath: String?
    /// Se llama en el hilo principal cuando empieza o para.
    public var onChange: (() -> Void)?
    /// Volumen de la preescucha (0...1).
    public var volume: Float = 0.75 { didSet { player.volume = volume } }

    public init(engine: AVAudioEngine) {
        self.engine = engine
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(pitch, to: engine.mainMixerNode, format: nil)
        player.volume = volume
    }

    /// Semitonos que LoopGrid movería el clip para la tonalidad de la sesión (misma escala = 0).
    public static func semitones(from: MusicalKey?, to: MusicalKey) -> Int {
        guard let from else { return 0 }
        let a = from.mode == .minor ? from.tonic + 3 : from.tonic
        let b = to.mode == .minor ? to.tonic + 3 : to.tonic
        return shortestShift(b - a)
    }

    /// Lee hasta 30 s del fichero fuera del hilo principal y lo pone en bucle.
    /// `beat`: posición del transporte en tiempos (nil si está parado), para entrar a compás.
    public func play(_ f: SampleFeatures, url: URL, bpm: Double, key: MusicalKey, beat: Double?) {
        token += 1
        let mine = token
        playingPath = f.path
        onChange?()
        let rate: Float
        if let src = f.bpm, src > 0 {
            let r = Similarity.tempoRelation(bpm, src)
            rate = Float(min(2, max(0.5, 1 / r.stretch)))
        } else {
            rate = 1
        }
        let cents = f.tonal ? Float(Self.semitones(from: f.musicalKey, to: key) * 100) : 0
        let beats = f.beats
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let file = try? AVAudioFile(forReading: url) else {
                DispatchQueue.main.async { if self?.token == mine { self?.stop() } }
                return
            }
            let fmt = file.processingFormat
            var frames = min(file.length, AVAudioFramePosition(30 * fmt.sampleRate))
            // Un loop entero: lo que dicen sus tiempos, para que el bucle cierre.
            if let beats, let src = f.bpm, src > 0 {
                frames = min(frames, AVAudioFramePosition((beats * 60 / src * fmt.sampleRate).rounded()))
            }
            guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)),
                  (try? file.read(into: buf, frameCount: AVAudioFrameCount(frames))) != nil else {
                DispatchQueue.main.async { if self?.token == mine { self?.stop() } }
                return
            }
            DispatchQueue.main.async {
                guard let self, self.token == mine else { return }
                self.player.stop()
                if self.connectedFormat != fmt {
                    self.engine.disconnectNodeOutput(self.player)
                    self.engine.connect(self.player, to: self.pitch, format: fmt)
                    self.connectedFormat = fmt
                }
                self.pitch.rate = rate
                self.pitch.pitch = cents
                self.player.scheduleBuffer(buf, at: nil, options: .loops)
                if !self.engine.isRunning { try? self.engine.start() }
                var when: AVAudioTime?
                if let beat, bpm > 0 {
                    // Al siguiente compás (de 4), contando la salida que aún no ha sonado.
                    let wait = (ceil(beat / 4 + 1e-6) * 4 - beat) * 60 / bpm
                    if wait > 0.02 {
                        when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: wait))
                    }
                }
                self.player.play(at: when)
            }
        }
    }

    public func stop() {
        token += 1
        player.stop()
        if playingPath != nil {
            playingPath = nil
            onChange?()
        }
    }
}
