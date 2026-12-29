import AVFoundation
import Foundation

/// The mixer connected to the real audio output.
public final class AudioHost {
    public let engine = AVAudioEngine()
    public let mixer: Mixer
    /// Deck A (`mixer`) and, if present, B, summed with the crossfader (`Decks.swift`). Without B it sounds
    /// exactly like A. The sum comes out of a single node (`source`): recording there captures both.
    public let bus: DeckBus
    /// The last thing that played, to share a slice without having recorded.
    public let recent: RecentAudio
    /// The two outputs (speakers and headphones). By default, only one.
    public let phones: PhonesTap
    private var source: AVAudioSourceNode!
    private var splitSource: AVAudioSourceNode?
    public private(set) var isSplit = false
    private var recordFile: AVAudioFile?
    private var recordedFrames: Int64 = 0
    private let recordLock = NSLock()
    private var configObserver: NSObjectProtocol?

    public init() throws {
        #if os(iOS)
        // On the iPad: play even with the silent switch on, and without mixing with other apps.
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
            throw Warper.WarpError.engine("output format")
        }
        let bus = self.bus, recent = self.recent, phones = self.phones
        source = AVAudioSourceNode(format: format) { _, timestamp, frameCount, bufferList -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(bufferList)
            guard list.count >= 2,
                  let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = list[1].mData?.assumingMemoryBound(to: Float.self)
            else { return noErr }
            // The block's time, so FOLLOW knows when each beat goes out (0 if it doesn't carry it).
            let ts = timestamp.pointee
            let host = ts.mFlags.contains(.hostTimeValid) ? ts.mHostTime : 0
            phones.render(bus, frames: Int(frameCount), left: l, right: r, hostTime: host, recent: recent)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1
        try engine.start()
        trace("engine", "audio started", [
            "sampleRate": sr, "outputDevice": hw.description,
            "ioBufferDuration": engine.outputNode.presentationLatency,
        ])

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let newRate = self.engine.outputNode.outputFormat(forBus: 0).sampleRate
            trace("engine", "audio device changed", ["newSampleRate": newRate, "mixerRate": sr])
            do { try self.engine.start() } catch {
                trace("error", "could not restart the audio", ["error": "\(error)"])
            }
        }
    }

    /// Speakers on the left and headphones on the right of the same output, for a DJ split cable. The mix stays
    /// in `source`, silent but still running: recordings and shared clips keep their stereo.
    public func setSplit(_ on: Bool) {
        guard on != isSplit else { return }
        if on, splitSource == nil {
            let phones = self.phones, format = source.outputFormat(forBus: 0)
            let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
                let list = UnsafeMutableAudioBufferListPointer(bufferList)
                guard list.count >= 2,
                      let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                      let r = list[1].mData?.assumingMemoryBound(to: Float.self)
                else { return noErr }
                phones.readSplit(l, r, Int(frameCount))
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            splitSource = node
        }
        isSplit = on
        phones.setSplit(on)
        source.volume = on ? 0 : 1
        splitSource?.volume = on ? 1 : 0
        trace("engine", "split output (speakers left, headphones right)", ["on": on])
    }

    /// Tests with nothing sounding on the speakers: the recording is taken before the output.
    public private(set) var isSilent = false
    var onSilent: ((Bool) -> Void)?

    public func setSilent(_ silent: Bool) {
        isSilent = silent
        onSilent?(silent)
        engine.mainMixerNode.outputVolume = silent ? 0 : 1
        trace("engine", silent ? "output silenced (test)" : "output active")
    }

    /// Records what comes out of the mixer to WAV: the same as is heard, after the master and its
    /// effects (limiter included), and before the output volume (so also in `--silent`).
    /// By default, 32-bit float (the Mac tests, `--record`); the iPad's ● REC
    /// button records in 24-bit integer. The audio thread does nothing new: AVAudioEngine
    /// delivers the tap on a thread of its own, and the file is written there.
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
        trace("engine", "recording output", ["path": url.path, "bits": bitDepth, "sampleRate": format.sampleRate])
    }

    public var isRecording: Bool {
        recordLock.lock(); defer { recordLock.unlock() }
        return recordFile != nil
    }

    /// Closes the file (WAV header with its final size). Returns the frames written.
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
        trace("engine", "recording closed", ["frames": frames])
        return frames
    }
}
