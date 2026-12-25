import Combine
import Foundation
import LoopGridRemote

/// La superficie de SCRATCH en la sesión: qué clip está elegido y las órdenes del dedo.
/// El sonido lo hace `ScratchEngine`, en el hilo de audio.
public final class ScratchController: ObservableObject {
    unowned let session: SessionController
    @Published public private(set) var armed: SlotID?
    /// Forma de onda fina del clip elegido (`ScratchWave.points` picos, 0...255).
    public private(set) var wave: [UInt8] = []
    private var waveBase64 = ""
    private var armedClip: ClipBuffer?

    init(session: SessionController) {
        self.session = session
    }

    /// Dónde va la cabeza, en fracción del clip (0...1). Se puede leer a ritmo de pantalla.
    public var head: Double { session.mixer.scratch.head }

    /// Elegir el clip de una casilla. Lo que suena no cambia hasta que se toca el disco.
    public func arm(_ id: SlotID) {
        guard let clip = session.clipBuffer(id) else { return }
        armedClip = clip
        if armed != id || wave.isEmpty {
            wave = Self.waveform(clip, points: ScratchWave.points)
            waveBase64 = Data(wave).base64EncodedString()
        }
        session.objectWillChange.send()
        armed = id
        trace("ui", "scratch: clip elegido", ["track": id.track, "scene": id.scene])
        session.mixer.send(.scratch(.arm(track: id.track, clip: clip)))
    }

    /// El clip que suena en la pista `t`.
    public func armPlaying(_ t: Int) {
        guard (0..<SessionController.tracks).contains(t), let s = session.playingSlot[t] else { return }
        arm(SlotID(track: t, scene: s))
    }

    public func disarm() {
        guard armed != nil else { return }
        session.objectWillChange.send()
        armed = nil
        armedClip = nil
        wave = []
        waveBase64 = ""
        session.mixer.send(.scratch(.disarm))
    }

    public func grab(t: Double, fader: Double, delay: Double) {
        guard let id = armed else { return }
        // Si el clip se re-estiró (tempo o tono nuevos), el disco pasa al render nuevo.
        if let c = session.clipBuffer(id), c !== armedClip { arm(id) }
        session.mixer.send(.scratch(.grab(t: t, fader: Float(fader), delay: min(0.2, max(0, delay)))))
    }

    public func move(t: Double, d: Double, fader: Double) {
        guard armed != nil, d.isFinite else { return }
        session.mixer.send(.scratch(.move(t: t, d: d, fader: Float(fader))))
    }

    public func release(t: Double) {
        guard armed != nil else { return }
        session.mixer.send(.scratch(.release(t: t)))
    }

    public func setFader(_ v: Double) {
        guard armed != nil else { return }
        session.mixer.send(.scratch(.fader(Float(v))))
    }

    public func apply(_ c: ScratchCommand) {
        switch c {
        case .arm(let t, let s):
            if (0..<SessionController.tracks).contains(t), (0..<SessionController.scenes).contains(s) { arm(SlotID(track: t, scene: s)) }
        case .grab(let t, let f, let delay): grab(t: t, fader: f, delay: delay)
        case .move(let t, let d, let f): move(t: t, d: d, fader: f)
        case .release(let t): release(t: t)
        case .fader(let v): setFader(v)
        case .disarm: disarm()
        }
    }

    /// Para el iPad: el clip elegido y su forma de onda.
    public func remoteState() -> RemoteScratch? {
        guard let id = armed, let clip = armedClip else { return nil }
        let seconds = clip.isLoop ? clip.beats * 60 / session.bpm : Double(clip.frames) / session.mixer.sampleRate
        return RemoteScratch(track: id.track, scene: id.scene, name: SlotInfo.displayName(session.slot(id).name), wave: waveBase64,
                             beats: clip.isLoop ? clip.beats : 0, seconds: seconds,
                             playing: session.transportPlaying && session.playingSlot[id.track] == id.scene)
    }

    public func remoteHead() -> Double? { armed == nil ? nil : head }

    /// Picos de `points` tramos, normalizados al más alto del clip.
    static func waveform(_ clip: ClipBuffer, points: Int) -> [UInt8] {
        var peaks = [Float](repeating: 0, count: points)
        let n = clip.frames
        for p in 0..<points {
            let a = p * n / points, b = max(a + 1, (p + 1) * n / points)
            var m: Float = 0
            for i in a..<min(b, n) { m = max(m, abs(clip.left[i]), abs(clip.right[i])) }
            peaks[p] = m
        }
        let top = max(peaks.max() ?? 0, 1e-6)
        return peaks.map { UInt8(min(255, ($0 / top * 255).rounded())) }
    }
}
