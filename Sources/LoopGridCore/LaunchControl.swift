import Combine
import CoreMIDI
import Foundation
import LoopGridRemote

/// Novation Launch Control XL 3 como mando de LoopGrid, en su modo DAW.
///
/// Mapa (guía del programador de Novation, v1.0, págs. 8-17):
/// - Faders: CC 5-12, canal 16 → volumen de cada pista.
/// - Knobs: CC 13-36, canal 16 → libres para los efectos (por llegar); se iluminan con el color de su pista.
/// - Fila de arriba (CC 37-44, canal 1) → solo.
/// - Fila de abajo (CC 45-52, canal 1) → mute, o select si se pulsa "Mute/Select" (CC 66).
/// - Play (CC 116) → arrancar/parar. Page ↑/↓ (CC 106/107) → escena elegida; Record (CC 118) → lanzarla.
/// - Track ‹/› (CC 103/102) → pista elegida.
/// - Shift + fila de arriba → AUTO y sus meta-botones; Shift + fila de abajo 1-5 → estrellas
///   (ver `LaunchControl+Auto.swift`).
/// - Shift + Mute/Select → cambiar entre el Mac y el iPad; Shift + Track ‹/› → plato A / B
///   (los coge `LaunchControlHub`, que decide a quién maneja el aparato).
/// Los LEDs se colorean devolviendo el mismo CC (canal 1) o por SysEx RGB; la pantalla, por SysEx.
public final class LaunchControlXL3 {
    public enum LowerRow { case mute, select }

    public private(set) var session: SessionController
    private let title: () -> String
    private var subscriptions: [AnyCancellable] = []
    private var pending = false
    public private(set) var lowerRow = LowerRow.mute
    public private(set) var selectedTrack = 0
    public private(set) var selectedScene = 0
    /// Shift pulsado: los knobs eligen efecto en vez de mover su mando.
    var shiftHeld = false
    /// Lo último enviado a cada LED, para no repetir.
    private var sentLED: [UInt8: [UInt8]] = [:]
    /// Manejando esta sesión: sus cambios salen por los LEDs.
    public private(set) var isActive = false
    /// Faders por «recoger»: al pasar a manejar otro sitio, el fader físico no está donde el volumen.
    /// Hasta que no pasa por él, no mueve nada (si no, el volumen daría un salto).
    private var pickup = Set<Int>()
    private var lastFader: [Int: Double] = [:]

    public init(session: SessionController, title: @escaping () -> String) {
        self.session = session
        self.title = title
    }

    // MARK: - Empezar y dejar de manejar

    /// Pasa a manejar la sesión: LEDs y pantalla de nuevo. `pickup`: los faders esperan a pasar por
    /// el volumen de cada pista.
    public func activate(pickup soft: Bool = false) {
        isActive = true
        shiftHeld = false
        pickup = soft ? Set(0..<8) : []
        lastFader = [:]
        sentLED = [:]
        sentKnob = [:]
        subscribe()
        refresh(force: true)
        showStationary()
    }

    public func deactivate() {
        isActive = false
        shiftHeld = false
        subscriptions = []
    }

    /// Cambia de plato (u otra sesión) sin dejar de manejar.
    public func use(_ s: SessionController) {
        guard s !== session else { return }
        session = s
        resume = Array(repeating: nil, count: 8)
        if isActive { activate(pickup: true) }
    }

    private func subscribe() {
        subscriptions = []
        session.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    }

    /// El volumen de la pista, o nil si el fader aún no ha pasado por él.
    private func picked(_ t: Int, _ db: Double) -> Bool {
        guard pickup.contains(t) else { return true }
        let now = session.mix[t].volumeDb
        defer { lastFader[t] = db }
        let crossed = lastFader[t].map { ($0 - now) * (db - now) <= 0 } ?? false
        guard crossed || abs(db - now) <= 1 else { return false }
        pickup.remove(t)
        return true
    }

    // MARK: - Lo que llega del aparato

    /// Un mensaje de 3 bytes. Público para las pruebas: se puede simular el aparato.
    public func handle(_ m: [UInt8]) {
        guard m.count == 3 else { return }
        let status = m[0] & 0xF0, channel = m[0] & 0x0F, cc = Int(m[1]), value = Int(m[2])
        guard status == 0xB0 else { return }
        let pressed = value > 0
        switch (channel, cc) {
        case (15, 5...12):
            let t = cc - 5
            let db = Self.faderDb(Double(value) / 127)
            guard picked(t, db) else {
                let now = session.mix[t].volumeDb
                showTemporary(target: UInt8(cc), name: session.mix[t].name, value: (db > now ? "baja a " : "sube a ") + (now <= -60 ? "-inf" : String(format: "%.1f", now)))
                break
            }
            session.setVolume(t, db: db)
            showTemporary(target: UInt8(cc), name: session.mix[t].name, value: db <= -60 ? "-inf" : String(format: "%.1f dB", db))
        case (6, 63):
            // Shift (canal 7 en modo DAW): mientras está pulsado, los knobs eligen efecto.
            shiftHeld = pressed
            refresh(force: false) // con Shift, la fila de solos enseña los meta-botones de AUTO
        case (15, 13...36) where shiftHeld:
            let t = (cc - 13) % 8, slot = (cc - 13) / 8
            let options: [EffectKind] = [.none] + EffectKind.selectable
            let kind = options[min(options.count - 1, value * options.count / 128)]
            session.setEffect(t, slot: slot, kind: kind)
            showTemporary(target: UInt8(cc), name: "\(session.mix[t].name) FX\(slot + 1)", value: kind == .none ? "sin efecto" : kind.short)
        case (15, 13...36):
            // Knobs: fila 1, 2 y 3 = los tres huecos de efecto de cada pista.
            let t = (cc - 13) % 8, slot = (cc - 13) / 8
            let fx = session.effects[t][slot]
            if fx.kind == .none {
                showTemporary(target: UInt8(cc), name: "\(session.mix[t].name) FX\(slot + 1)", value: "Shift+knob: efecto")
            } else {
                let a = Double(value) / 127
                sentKnob[UInt8(cc)] = UInt8(value)
                session.setEffectAmount(t, slot: slot, amount: a)
                showTemporary(target: UInt8(cc), name: "\(session.mix[t].name) \(fx.kind.short)", value: "\(Int((a * 100).rounded()))%")
            }
        case (0, 37...44) where shiftHeld:
            if pressed { autoButton(cc - 37) }
        case (0, 45...49) where shiftHeld:
            if pressed { autoStars(cc - 44) }
        case (0, 37...44) where pressed:
            let t = cc - 37
            session.setSolo(t, !session.mix[t].solo)
        case (0, 45...52) where pressed:
            let t = cc - 45
            switch lowerRow {
            case .mute: session.setMute(t, !session.mix[t].mute)
            case .select: select(track: t)
            }
        case (0, 66) where pressed:
            lowerRow = lowerRow == .mute ? .select : .mute
            trace("midi", "fila de abajo", ["modo": lowerRow == .mute ? "mute" : "select"])
            showTemporary(target: 0x36, name: "Fila de abajo", value: lowerRow == .mute ? "Mute" : "Select")
            refresh(force: true)
        case (0, 116) where pressed:
            togglePlay()
        case (0, 106) where pressed, (0, 107) where pressed:
            selectedScene = max(0, min(SessionController.scenes - 1, selectedScene + (cc == 107 ? 1 : -1)))
            showTemporary(target: 0x36, name: "Escena", value: "\(selectedScene + 1)")
        case (0, 118) where pressed:
            session.launchScene(selectedScene)
            showTemporary(target: 0x36, name: "Lanzar escena", value: "\(selectedScene + 1)")
        case (0, 103) where pressed, (0, 102) where pressed:
            select(track: max(0, min(7, selectedTrack + (cc == 102 ? 1 : -1))))
        default:
            break
        }
        trace("midi", "entrada", ["ch": Int(channel) + 1, "cc": cc, "value": value])
    }

    /// Lo que sonaba al parar con Play, para que el siguiente Play lo retome.
    private var resume: [Int?] = Array(repeating: nil, count: 8)

    /// Play: si suena algo, para (y recuerda qué sonaba). Si no, retoma lo de antes o, si no
    /// había nada, lanza la escena elegida. Arrancar solo el reloj, sin clips, no sonaba a nada.
    private func togglePlay() {
        if session.playingSlot.contains(where: { $0 != nil }) {
            resume = session.playingSlot
            session.stopAll()
            showTemporary(target: 0x36, name: "Stop", value: "")
            return
        }
        let toResume = resume.enumerated().compactMap { t, s in s.map { (t, $0) } }
            .filter { session.slot(SlotID(track: $0.0, scene: $0.1)).status == .ready }
        if toResume.isEmpty {
            session.launchScene(selectedScene)
            showTemporary(target: 0x36, name: "Play", value: "Escena \(selectedScene + 1)")
        } else {
            for (t, s) in toResume { session.launch(SlotID(track: t, scene: s)) }
            showTemporary(target: 0x36, name: "Play", value: "\(toResume.count) clips")
        }
    }

    private func select(track t: Int) {
        selectedTrack = t
        showTemporary(target: 0x36, name: "Pista", value: "\(t + 1) \(session.mix[t].name)")
        refresh(force: true)
    }

    /// La misma curva que los faders del iPad: los últimos 30 dB ocupan el 80 % del recorrido.
    public static func faderDb(_ p: Double) -> Double {
        if p <= 0.004 { return -60 }
        if p < 0.2 { return ((p / 0.2 * 36 - 60) * 2).rounded() / 2 }
        return (((p - 0.2) / 0.8 * 30 - 24) * 2).rounded() / 2
    }

    // MARK: - LEDs y pantalla

    private var lastStationary = ""

    private func scheduleRefresh() {
        guard !pending, isActive else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending = false
            guard isActive else { return }
            refresh(force: false)
            let now = "\(title())|\(session.bpm)|\(session.key.short)"
            if now != lastStationary {
                lastStationary = now
                showStationary()
            }
        }
    }

    /// RGB de 7 bits a partir del tono de la pista (los mismos tonos que en pantalla), saturado del
    /// todo: en los LEDs, lo que importa es distinguir cada columna de un vistazo.
    private static func rgb(hue: Double, brightness: Double) -> [UInt8] {
        let h = hue * 6, i = Int(h) % 6, f = h - Double(Int(h)), s = 1.0, v = brightness
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        let (r, g, b): (Double, Double, Double) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][i]
        return [r, g, b].map { UInt8(max(0, min(127, ($0 * 127).rounded()))) }
    }

    /// Posición de cada knob en el aparato: si se cambia desde el Mac o el iPad, el knob no salta.
    private var sentKnob: [UInt8: UInt8] = [:]

    private func knobPosition(_ index: UInt8, _ value: UInt8, force: Bool) {
        guard force || sentKnob[index] != value else { return }
        sentKnob[index] = value
        send([0xBF, index, value])
    }

    func led(_ index: UInt8, _ color: [UInt8], force: Bool) {
        guard force || sentLED[index] != color else { return }
        sentLED[index] = color
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x01, 0x53, index] + color + [0xF7])
    }

    public func refresh(force: Bool) {
        guard sink != nil else { return }
        let off: [UInt8] = [0, 0, 0]
        for t in 0..<8 {
            let hue = LoopGridPalette.hue(t)
            let m = session.mix[t]
            let bright = Self.rgb(hue: hue, brightness: 1)
            let dim = Self.rgb(hue: hue, brightness: 0.28)
            // Knobs: los tres del color de su columna, más vivos cuanto más mando; tenues si el hueco
            // no tiene efecto (así se ve de un vistazo qué columna es cada uno).
            for slot in 0..<3 {
                let fx = session.effects[t][slot]
                let index = UInt8(13 + slot * 8 + t)
                led(index, fx.kind == .none ? dim : Self.rgb(hue: hue, brightness: 0.35 + 0.65 * fx.effectiveAmount), force: force)
                knobPosition(index, UInt8((fx.amount * 127).rounded()), force: force)
            }
            // Arriba: solo (amarillo encendido); con Shift, los meta-botones de AUTO.
            led(UInt8(37 + t), shiftHeld ? autoLED(t) : (m.solo ? [127, 100, 0] : [8, 8, 8]), force: force)
            // Abajo: mute (color de la pista si suena, apagado si está en mute) o select.
            switch lowerRow {
            case _ where shiftHeld && t < 5: led(UInt8(45 + t), starLED(t + 1), force: force)
            case .mute: led(UInt8(45 + t), m.mute ? off : bright, force: force)
            case .select: led(UInt8(45 + t), t == selectedTrack ? [127, 127, 127] : dim, force: force)
            }
        }
        let sounding = session.playingSlot.contains { $0 != nil }
        led(116, sounding ? [0, 127, 20] : [0, 20, 4], force: force)
        led(118, [60, 0, 0], force: force)
        led(66, lowerRow == .select ? [127, 127, 127] : [20, 20, 20], force: force)
    }

    /// Pantalla fija: título de la sesión, tempo y tonalidad.
    public func showStationary() {
        sysexText(target: 0x35, arrangement: 1, fields: [title(), "\(Int(session.bpm.rounded())) BPM  \(session.key.short)"])
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, 0x35, 0x7F, 0xF7])
    }

    /// Pantalla temporal de un control: nombre y valor, y se enseña.
    func showTemporary(target: UInt8, name: String, value: String) {
        sysexText(target: target, arrangement: 1, fields: [name, value])
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, target, 0x7F, 0xF7])
    }

    private func sysexText(target: UInt8, arrangement: UInt8, fields: [String]) {
        guard sink != nil else { return }
        // Configurar: disposición sin pantallas automáticas (las pone LoopGrid).
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, target, arrangement, 0xF7])
        for (i, text) in fields.enumerated() {
            send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x06, target, UInt8(i)] + Self.ascii(text) + [0xF7])
        }
    }

    /// La pantalla solo entiende ASCII: "Batería" → "Bateria".
    public static func ascii(_ s: String) -> [UInt8] {
        let plain = s.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "es"))
        return Array(plain.unicodeScalars.compactMap { $0.value >= 0x20 && $0.value <= 0x7E ? UInt8($0.value) : nil }.prefix(18))
    }

    // MARK: - Envío

    /// Por dónde salen los LEDs y la pantalla: el aparato de aquí (`LaunchControlPort`), el enlace
    /// hasta donde esté enchufado o, en las pruebas, una lista.
    public var sink: (([UInt8]) -> Void)?

    private func send(_ bytes: [UInt8]) { sink?(bytes) }
}

/// El aparato: lo que entra y lo que sale. En las pruebas, uno simulado.
public protocol LaunchControlDevice: AnyObject {
    var connected: Bool { get }
    var onInput: (([UInt8]) -> Void)? { get set }
    /// Se enchufó o se desenchufó.
    var onChange: (() -> Void)? { get set }
    func start()
    func stop()
    func send(_ bytes: [UInt8])
}

/// El Launch Control XL 3 enchufado por USB a este aparato (Mac o iPad), por CoreMIDI.
public final class LaunchControlPort: LaunchControlDevice {
    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var outPort = MIDIPortRef()
    private var source: MIDIEndpointRef = 0
    private var destination: MIDIEndpointRef = 0
    public var connected: Bool { source != 0 && destination != 0 }
    public var onInput: (([UInt8]) -> Void)?
    public var onChange: (() -> Void)?

    public init() {}

    public func start() {
        MIDIClientCreateWithBlock("LoopGrid" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async { self?.connect() }
            }
        }
        MIDIInputPortCreateWithProtocol(client, "LCXL3 in" as CFString, ._1_0, &inPort) { [weak self] list, _ in
            var messages: [[UInt8]] = []
            for packet in list.unsafeSequence() {
                for w in packet.words() where (w >> 28) == 0x2 { // MIDI 1.0 de canal
                    messages.append([UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)])
                }
            }
            DispatchQueue.main.async { messages.forEach { self?.onInput?($0) } }
        }
        MIDIOutputPortCreate(client, "LCXL3 out" as CFString, &outPort)
        connect()
    }

    private static func name(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }

    /// Busca los puertos "LCXL3 … DAW". Se llama al arrancar y cada vez que cambia el MIDI.
    private func connect() {
        let src = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource).first {
            let n = Self.name($0); return n.contains("LCXL3") && n.contains("DAW")
        } ?? 0
        let dst = (0..<MIDIGetNumberOfDestinations()).map(MIDIGetDestination).first {
            let n = Self.name($0); return n.contains("LCXL3") && n.contains("DAW")
        } ?? 0
        guard src != source || dst != destination else { return }
        if source != 0 { MIDIPortDisconnectSource(inPort, source) }
        source = src
        destination = dst
        guard src != 0, dst != 0 else {
            if src == 0 && dst == 0 { trace("midi", "Launch Control XL 3 desconectado") }
            onChange?()
            return
        }
        MIDIPortConnectSource(inPort, src, nil)
        // Modo DAW, mezclador, y "pickup" en los faders: no saltan si el fader físico no coincide.
        send([0x9F, 0x0C, 0x7F])
        send([0xB6, 0x1E, 0x01])
        send([0xB6, 0x46, 0x7F])
        trace("midi", "Launch Control XL 3 conectado en modo DAW",
              ["in": Self.name(src), "out": Self.name(dst)])
        onChange?()
    }

    /// Al cerrar LoopGrid, el aparato vuelve a su modo normal.
    public func stop() {
        guard destination != 0 else { return }
        send([0x9F, 0x0C, 0x00])
        trace("midi", "Launch Control XL 3 fuera del modo DAW")
    }

    public func send(_ bytes: [UInt8]) {
        guard destination != 0 else { return }
        // MIDIPacketList de Swift tiene sitio fijo: un búfer de verdad para los SysEx de la pantalla.
        let size = 1024
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        _ = bytes.withUnsafeBufferPointer { MIDIPacketListAdd(list, size, packet, 0, bytes.count, $0.baseAddress!) }
        MIDISend(outPort, destination, list)
    }
}
