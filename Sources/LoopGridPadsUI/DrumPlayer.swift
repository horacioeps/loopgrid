import Foundation
import LoopGridRemote

/// Lo que cambia muy a menudo en la página PADS: la posición (para el cabezal y la guía de la
/// lección) y la luz de cada pad. En el Mac lo alimenta la sesión; en el iPad, los medidores.
public final class PadsLive: ObservableObject {
    @Published public var sixteenth = 0 {
        didSet { if sixteenth != oldValue { stamp = Date() } }
    }
    @Published public var playing = false
    public let lights = (0..<DrumCatalog.padCount).map { _ in PadLight() }
    /// Cuándo llegó la semicorchea actual: con el tempo, da la posición fina (para la lluvia).
    public private(set) var stamp = Date()

    public init() {}

    /// Posición en tiempos entre semicorchea y semicorchea, suave para animar.
    public func beat(at now: Date, bpm: Double) -> Double {
        let base = Double(sixteenth) / 4
        guard playing, bpm > 0 else { return base }
        let dt = now.timeIntervalSince(stamp) * bpm / 60
        return base + min(0.4, max(0, dt))
    }

    /// Enciende los pads de la máscara (bit n = pad n).
    public func flash(mask: Int) {
        guard mask != 0 else { return }
        for i in lights.indices where mask & (1 << i) != 0 { lights[i].count &+= 1 }
    }
}

public final class PadLight: ObservableObject {
    @Published public var count = 0
}

/// Lo que es de esta pantalla y no de la sesión: modo BATERÍA o NOTAS, el sonido y la octava
/// del modo NOTAS, REPEAT y BORRAR PAD. Traduce cada toque en órdenes (`RemoteCommand`): el Mac
/// las aplica a su sesión y el iPad/iPhone las manda por la red o a su motor propio.
public final class DrumPlayer: ObservableObject {
    public enum Mode: String { case kit, notes }

    @Published public var mode = Mode.kit
    /// Pad cuyo sonido se toca en modo NOTAS.
    @Published public var notesPad = 0
    @Published public var octave = 0
    @Published public var repeatOn = false
    @Published public var eraseOn = false
    /// Lección en modo lluvia: las notas caen hacia los pads (en lugar del patrón en pasos).
    @Published public var rain = UserDefaults.standard.bool(forKey: "padsRain") {
        didSet { UserDefaults.standard.set(rain, forKey: "padsRain") }
    }
    /// Parrilla: tocar un clip lo arma (para trocearlo en los pads) en lugar de lanzarlo.
    @Published public var armMode = false
    @Published public var showProgress = false
    /// Pads con el dedo (o la tecla) encima, para pintarlos pulsados.
    @Published public private(set) var down = Set<Int>()
    public var send: (RemoteCommand) -> Void
    private var holding: [Int: (pad: Int, semis: Int, loop: Bool)] = [:]

    public init(send: @escaping (RemoteCommand) -> Void = { _ in }) {
        self.send = send
    }

    /// Nota MIDI que da el pad `pad` en modo NOTAS.
    public func noteMidi(_ pad: Int, drums: RemoteDrums, tonic: Int, minor: Bool) -> Int {
        let p = drums.pitches.indices.contains(notesPad) ? drums.pitches[notesPad] : -1
        return DrumCatalog.noteMidi(pad: pad, tonic: tonic, minor: minor, samplePitch: p > 0 ? p : nil, octave: octave)
    }

    /// Un pad tocado (`isDown`) o soltado.
    public func press(_ pad: Int, isDown: Bool, drums: RemoteDrums, tonic: Int, minor: Bool) {
        if isDown {
            guard !down.contains(pad) else { return }
            down.insert(pad)
        } else {
            down.remove(pad)
        }
        if eraseOn {
            if isDown { send(.param(target: "drums/erase", value: Double(mode == .kit ? pad : notesPad))) }
            return
        }
        if !isDown {
            if let h = holding.removeValue(forKey: pad) { letGo(h) }
            return
        }
        var target = pad, semis = 0
        if mode == .notes {
            target = notesPad
            let p = drums.pitches.indices.contains(notesPad) ? drums.pitches[notesPad] : -1
            semis = DrumCatalog.semis(toMidi: noteMidi(pad, drums: drums, tonic: tonic, minor: minor),
                                      samplePitch: p > 0 ? p : nil, tonic: tonic)
        } else {
            notesPad = pad // el último pad tocado es el sonido del modo NOTAS
        }
        if repeatOn {
            // Con REPEAT el primer golpe ya va en la rejilla (como en una MPC): sin golpe suelto delante.
            holding[pad] = (target, semis, false)
            send(.drumHold(pad: target, semis: semis, on: true))
        } else if drums.holdLoop == true {
            holding[pad] = (target, semis, true)
            send(.drumLoop(pad: target, semis: semis, on: true))
        } else {
            send(.drumHit(pad: target, velocity: 0.85, semis: semis))
        }
    }

    private func letGo(_ h: (pad: Int, semis: Int, loop: Bool)) {
        send(h.loop ? .drumLoop(pad: h.pad, semis: h.semis, on: false) : .drumHold(pad: h.pad, semis: h.semis, on: false))
    }

    /// LOOP y REPEAT, uno u otro: los dos dicen qué hace un pad mantenido.
    public func toggleLoop(_ drums: RemoteDrums) {
        let on = !(drums.holdLoop == true && !repeatOn)
        repeatOn = false
        param("loop", on ? 1 : 0)
    }

    /// Suelta todo (al cambiar de página o perder la ventana): que nada se quede repitiendo.
    public func releaseAll() {
        for (_, h) in holding { letGo(h) }
        holding = [:]
        down = []
    }

    public func param(_ name: String, _ value: Double = 1) { send(.param(target: "drums/" + name, value: value)) }

    /// Parrilla en modo ARMAR: un toque arma ese clip (o lo desarma si ya lo estaba) y el modo
    /// se apaga. Solo clips listos.
    public func arm(track: Int, scene: Int, drums: RemoteDrums?) {
        let on = drums?.slices?.armed != [track, scene]
        param("arm/\(track)/\(scene)", on ? 1 : 0)
        armMode = false
    }

    /// La tecla de activación: los trozos del clip armado pasan a los pads.
    public func activateArmed() { param("slicearmed") }
}
