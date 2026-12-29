import AVFoundation
import Combine
import Foundation
import LoopGridRemote
import Speech

/// The ear for voice commands: microphone → text in Spanish → `VoiceCommands`. All on the device
/// itself: if offline recognition is not installed, it says so and sends nothing outside.
/// When on, it listens continuously; each phrase runs as soon as there's a short silence.
public final class VoiceListener: ObservableObject {
    @Published public private(set) var on = false
    /// What it is hearing.
    @Published public private(set) var heard = ""
    /// The last thing it did, or why it can't.
    @Published public private(set) var said = ""
    @Published public private(set) var failed = false

    /// The current state (this device's or the Mac's, in Remote) and who the commands go to.
    public var state: () -> RemoteState? = { nil }
    public var send: (RemoteCommand) -> Void = { _ in }
    /// On the iPad and iPhone, to put the audio session in record-and-playback mode.
    public var willStart: () throws -> Void = {}
    public var didStop: () -> Void = {}

    private let engine = AVAudioEngine()
    /// It listens in Spanish if that is the language of the device; if not, in English. The orders are understood in both.
    public static let english = Locale.preferredLanguages.first?.hasPrefix("es") != true
    private lazy var recognizer = SFSpeechRecognizer(locale: Locale(identifier: Self.english ? "en-US" : "es-ES"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: DispatchWorkItem?
    private var restart: DispatchWorkItem?
    /// Goes up with each new listen: whatever arrives late from the previous one doesn't count.
    private var round = 0
    /// Seconds of silence to consider the phrase finished.
    static let pause = 0.7

    public init() {}

    public func toggle() { on ? stop() : start() }

    public func start() {
        guard !on else { return }
        // Without these texts in the app (from the terminal), macOS kills it when asking for permission.
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else { return fail("Voice only works in the installed app") }
        SFSpeechRecognizer.requestAuthorization { [weak self] s in
            DispatchQueue.main.async {
                guard let self else { return }
                guard s == .authorized else { return self.fail("Speech recognition permission is missing (Settings › Privacy)") }
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    DispatchQueue.main.async { ok ? self.begin() : self.fail("Microphone permission is missing (Settings › Privacy)") }
                }
            }
        }
    }

    private func fail(_ text: String) {
        stop()
        said = text
        failed = true
    }

    private func begin() {
        guard !on else { return }
        guard let r = recognizer, r.isAvailable else { return fail("Speech recognition in \(Self.english ? "English" : "Spanish") is not available") }
        guard r.supportsOnDeviceRecognition else { return fail("Offline dictation in \(Self.english ? "English" : "Spanish") is missing: turn it on in Settings › Keyboard › Dictation") }
        do {
            try willStart()
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return fail("No microphone") }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] b, _ in self?.request?.append(b) }
            engine.prepare()
            try engine.start()
        } catch { return fail("Could not open the microphone: \(error.localizedDescription)") }
        on = true
        failed = false
        said = ""
        listen()
    }

    public func stop() {
        guard on else { return }
        on = false
        round += 1
        silence?.cancel()
        restart?.cancel()
        task?.cancel()
        task = nil
        request = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        heard = ""
        didStop()
    }

    private func listen() {
        guard on, let recognizer else { return }
        round += 1
        let mine = round
        task?.cancel()
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.requiresOnDeviceRecognition = true
        r.taskHint = .search
        r.contextualStrings = VoiceCommands.hints(state(), english: Self.english)
        request = r
        heard = ""
        task = recognizer.recognitionTask(with: r) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString, final = result?.isFinal ?? false, bad = error != nil
            DispatchQueue.main.async {
                guard let self, self.on, self.round == mine else { return }
                if let text, !text.isEmpty { self.heard(text, final: final) } else if bad || final {
                    // A while with nobody talking: it closes by itself; it reopens, no rush.
                    let w = DispatchWorkItem { [weak self] in self?.listen() }
                    self.restart = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
                }
            }
        }
    }

    private func heard(_ text: String, final: Bool) {
        heard = text
        silence?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.finish(text) }
        silence = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (final ? 0 : Self.pause), execute: w)
    }

    private func finish(_ text: String) {
        run(text)
        listen()
    }

    /// A finished phrase (also for testing without a microphone).
    public func run(_ text: String) {
        guard let s = state() else { return }
        if let r = VoiceCommands.parse(text, state: s) {
            r.commands.forEach(send)
            said = r.said
            failed = false
        } else {
            said = "“\(text)”: I don't understand"
            failed = true
        }
    }
}
