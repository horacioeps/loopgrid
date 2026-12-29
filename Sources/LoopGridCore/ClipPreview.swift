import AVFoundation
import Foundation

/// Pre-listen: a library sample plays on its own, looped, at the tempo and in the key of
/// the session, without entering the grid. It runs on its own AVAudioEngine player beside the
/// LoopGrid mixer (does not touch the mixer's audio thread). If the transport is playing,
/// it comes in on the next bar.
public final class ClipPreview {
    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var connectedFormat: AVAudioFormat?
    private var token = 0
    /// The one playing (or loading).
    public private(set) var playingPath: String?
    /// Called on the main thread when it starts or stops.
    public var onChange: (() -> Void)?
    /// Pre-listen volume (0...1).
    public var volume: Float = 0.75 { didSet { player.volume = volume } }

    public init(engine: AVAudioEngine) {
        self.engine = engine
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(pitch, to: engine.mainMixerNode, format: nil)
        player.volume = volume
    }

    /// Semitones LoopGrid would move the clip to the session key (same scale = 0).
    public static func semitones(from: MusicalKey?, to: MusicalKey) -> Int {
        guard let from else { return 0 }
        let a = from.mode == .minor ? from.tonic + 3 : from.tonic
        let b = to.mode == .minor ? to.tonic + 3 : to.tonic
        return shortestShift(b - a)
    }

    /// Reads up to 30 s of the file off the main thread and loops it.
    /// `beat`: transport position in beats (nil if stopped), to come in on the bar.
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
            // A whole loop: what its beats say, so that the loop closes.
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
                    // To the next bar (of 4), counting the output not yet played.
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
