import AVFoundation
import Combine
import Foundation
import LoopGridRemote
import Speech

/// El oído de las órdenes por voz: micrófono → texto en español → `VoiceCommands`. Todo en el propio
/// aparato: si el reconocimiento sin conexión no está instalado, avisa y no manda nada fuera.
/// Encendido, escucha seguido; cada frase se ejecuta en cuanto se calla un momento.
public final class VoiceListener: ObservableObject {
    @Published public private(set) var on = false
    /// Lo que va oyendo.
    @Published public private(set) var heard = ""
    /// Lo último que ha hecho, o por qué no puede.
    @Published public private(set) var said = ""
    @Published public private(set) var failed = false

    /// El estado del momento (el de aquí o el del Mac, en Mando) y a quién van las órdenes.
    public var state: () -> RemoteState? = { nil }
    public var send: (RemoteCommand) -> Void = { _ in }
    /// En el iPad y el iPhone, para poner la sesión de audio en modo de grabar y reproducir.
    public var willStart: () throws -> Void = {}
    public var didStop: () -> Void = {}

    private let engine = AVAudioEngine()
    private lazy var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "es-ES"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: DispatchWorkItem?
    private var restart: DispatchWorkItem?
    /// Sube con cada escucha nueva: lo que llega tarde de la anterior no cuenta.
    private var round = 0
    /// Segundos callado para dar la frase por terminada.
    static let pause = 0.7

    public init() {}

    public func toggle() { on ? stop() : start() }

    public func start() {
        guard !on else { return }
        // Sin estos textos en la app (desde la terminal), macOS la cierra al pedir permiso.
        guard Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else { return fail("La voz solo va en la app instalada") }
        SFSpeechRecognizer.requestAuthorization { [weak self] s in
            DispatchQueue.main.async {
                guard let self else { return }
                guard s == .authorized else { return self.fail("Falta el permiso de reconocimiento de voz (Ajustes › Privacidad)") }
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    DispatchQueue.main.async { ok ? self.begin() : self.fail("Falta el permiso del micrófono (Ajustes › Privacidad)") }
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
        guard let r = recognizer, r.isAvailable else { return fail("El reconocimiento de voz en español no está disponible") }
        guard r.supportsOnDeviceRecognition else { return fail("Falta el dictado en español sin conexión: actívalo en Ajustes › Teclado › Dictado") }
        do {
            try willStart()
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return fail("No hay micrófono") }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] b, _ in self?.request?.append(b) }
            engine.prepare()
            try engine.start()
        } catch { return fail("No se pudo abrir el micrófono: \(error.localizedDescription)") }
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
        r.contextualStrings = VoiceCommands.hints(state())
        request = r
        heard = ""
        task = recognizer.recognitionTask(with: r) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString, final = result?.isFinal ?? false, bad = error != nil
            DispatchQueue.main.async {
                guard let self, self.on, self.round == mine else { return }
                if let text, !text.isEmpty { self.heard(text, final: final) } else if bad || final {
                    // Un rato sin que nadie hable: se cierra solo; se vuelve a abrir, sin prisa.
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

    /// Una frase terminada (también para probar sin micrófono).
    public func run(_ text: String) {
        guard let s = state() else { return }
        if let r = VoiceCommands.parse(text, state: s) {
            r.commands.forEach(send)
            said = r.said
            failed = false
        } else {
            said = "«\(text)»: no lo entiendo"
            failed = true
        }
    }
}
