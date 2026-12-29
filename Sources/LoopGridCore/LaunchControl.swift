import Combine
import CoreMIDI
import Foundation
import LoopGridRemote

/// Novation Launch Control XL 3 as a LoopGrid controller, in its DAW mode.
///
/// Map (Novation programmer's guide, v1.0, pp. 8-17):
/// - Faders: CC 5-12, channel 16 → volume of each track.
/// - Knobs: CC 13-36, channel 16 → free for effects (to come); lit with their track's color.
/// - Top row (CC 37-44, channel 1) → solo.
/// - Bottom row (CC 45-52, channel 1) → mute, or select if "Mute/Select" (CC 66) is pressed.
/// - Play (CC 116) → start/stop. Page ↑/↓ (CC 106/107) → selected scene; Record (CC 118) → launch it.
/// - Track ‹/› (CC 103/102) → selected track.
/// - Shift + top row → AUTO and its meta-buttons; Shift + bottom row 1-5 → stars
///   (see `LaunchControl+Auto.swift`).
/// - Shift + Mute/Select → switch between Mac and iPad; Shift + Track ‹/› → deck A / B
///   (handled by `LaunchControlHub`, which decides whom the device controls).
/// LEDs are colored by echoing the same CC (channel 1) or by RGB SysEx; the screen, by SysEx.
public final class LaunchControlXL3 {
    public enum LowerRow { case mute, select }

    public private(set) var session: SessionController
    private let title: () -> String
    private var subscriptions: [AnyCancellable] = []
    private var pending = false
    public private(set) var lowerRow = LowerRow.mute
    public private(set) var selectedTrack = 0
    public private(set) var selectedScene = 0
    /// Shift held: the knobs choose an effect instead of moving their knob.
    var shiftHeld = false
    /// Last thing sent to each LED, to avoid repeats.
    private var sentLED: [UInt8: [UInt8]] = [:]
    /// Controlling this session: its changes show on the LEDs.
    public private(set) var isActive = false
    /// Faders awaiting "pickup": on switching to control another place, the physical fader isn't at the volume.
    /// Until it passes through it, it moves nothing (otherwise the volume would jump).
    private var pickup = Set<Int>()
    private var lastFader: [Int: Double] = [:]

    public init(session: SessionController, title: @escaping () -> String) {
        self.session = session
        self.title = title
    }

    // MARK: - Starting and ending control

    /// Takes control of the session: LEDs and screen anew. `pickup`: faders wait to pass through
    /// each track's volume.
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

    /// Switches deck (or session) without releasing control.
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

    /// The track's volume, or nil if the fader hasn't passed through it yet.
    private func picked(_ t: Int, _ db: Double) -> Bool {
        guard pickup.contains(t) else { return true }
        let now = session.mix[t].volumeDb
        defer { lastFader[t] = db }
        let crossed = lastFader[t].map { ($0 - now) * (db - now) <= 0 } ?? false
        guard crossed || abs(db - now) <= 1 else { return false }
        pickup.remove(t)
        return true
    }

    // MARK: - What comes from the device

    /// A 3-byte message. Public for tests: the device can be simulated.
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
                showTemporary(target: UInt8(cc), name: session.mix[t].title, value: (db > now ? "down to " : "up to ") + (now <= -60 ? "-inf" : String(format: "%.1f", now)))
                break
            }
            session.setVolume(t, db: db)
            showTemporary(target: UInt8(cc), name: session.mix[t].title, value: db <= -60 ? "-inf" : String(format: "%.1f dB", db))
        case (6, 63):
            // Shift (channel 7 in DAW mode): while held, the knobs choose an effect.
            shiftHeld = pressed
            refresh(force: false) // with Shift, the solo row shows AUTO's meta-buttons
        case (15, 13...36) where shiftHeld:
            let t = (cc - 13) % 8, slot = (cc - 13) / 8
            let options: [EffectKind] = [.none] + EffectKind.selectable
            let kind = options[min(options.count - 1, value * options.count / 128)]
            session.setEffect(t, slot: slot, kind: kind)
            showTemporary(target: UInt8(cc), name: "\(session.mix[t].title) FX\(slot + 1)", value: kind == .none ? "no effect" : kind.short)
        case (15, 13...36):
            // Knobs: rows 1, 2 and 3 = the three effect slots of each track.
            let t = (cc - 13) % 8, slot = (cc - 13) / 8
            let fx = session.effects[t][slot]
            if fx.kind == .none {
                showTemporary(target: UInt8(cc), name: "\(session.mix[t].title) FX\(slot + 1)", value: "Shift+knob: effect")
            } else {
                let a = Double(value) / 127
                sentKnob[UInt8(cc)] = UInt8(value)
                session.setEffectAmount(t, slot: slot, amount: a)
                showTemporary(target: UInt8(cc), name: "\(session.mix[t].title) \(fx.kind.short)", value: "\(Int((a * 100).rounded()))%")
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
            trace("midi", "bottom row", ["modo": lowerRow == .mute ? "mute" : "select"])
            showTemporary(target: 0x36, name: "Bottom row", value: lowerRow == .mute ? "Mute" : "Select")
            refresh(force: true)
        case (0, 116) where pressed:
            togglePlay()
        case (0, 106) where pressed, (0, 107) where pressed:
            selectedScene = max(0, min(SessionController.scenes - 1, selectedScene + (cc == 107 ? 1 : -1)))
            showTemporary(target: 0x36, name: "Scene", value: "\(selectedScene + 1)")
        case (0, 118) where pressed:
            session.launchScene(selectedScene)
            showTemporary(target: 0x36, name: "Launch scene", value: "\(selectedScene + 1)")
        case (0, 103) where pressed, (0, 102) where pressed:
            select(track: max(0, min(7, selectedTrack + (cc == 102 ? 1 : -1))))
        default:
            break
        }
        trace("midi", "input", ["ch": Int(channel) + 1, "cc": cc, "value": value])
    }

    /// What was playing when stopping with Play, so the next Play resumes it.
    private var resume: [Int?] = Array(repeating: nil, count: 8)

    /// Play: if something is playing, stops (and remembers what). If not, resumes it or, if there
    /// was nothing, launches the selected scene. Starting only the clock, with no clips, sounded like nothing.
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
            showTemporary(target: 0x36, name: "Play", value: "Scene \(selectedScene + 1)")
        } else {
            for (t, s) in toResume { session.launch(SlotID(track: t, scene: s)) }
            showTemporary(target: 0x36, name: "Play", value: "\(toResume.count) clips")
        }
    }

    private func select(track t: Int) {
        selectedTrack = t
        showTemporary(target: 0x36, name: "Track", value: "\(t + 1) \(session.mix[t].title)")
        refresh(force: true)
    }

    /// The same curve as the iPad faders: the last 30 dB take up 80 % of the travel.
    public static func faderDb(_ p: Double) -> Double {
        if p <= 0.004 { return -60 }
        if p < 0.2 { return ((p / 0.2 * 36 - 60) * 2).rounded() / 2 }
        return (((p - 0.2) / 0.8 * 30 - 24) * 2).rounded() / 2
    }

    // MARK: - LEDs and screen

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

    /// 7-bit RGB from the track's hue (the same hues as on screen), fully
    /// saturated: on the LEDs, what matters is telling each column apart at a glance.
    private static func rgb(hue: Double, brightness: Double) -> [UInt8] {
        let h = hue * 6, i = Int(h) % 6, f = h - Double(Int(h)), s = 1.0, v = brightness
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        let (r, g, b): (Double, Double, Double) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][i]
        return [r, g, b].map { UInt8(max(0, min(127, ($0 * 127).rounded()))) }
    }

    /// Position of each knob on the device: if changed from the Mac or iPad, the knob doesn't jump.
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
            // Knobs: the three in their column's color, brighter the higher the knob; dim if the slot
            // has no effect (so you can see at a glance which column each one is).
            for slot in 0..<3 {
                let fx = session.effects[t][slot]
                let index = UInt8(13 + slot * 8 + t)
                led(index, fx.kind == .none ? dim : Self.rgb(hue: hue, brightness: 0.35 + 0.65 * fx.effectiveAmount), force: force)
                knobPosition(index, UInt8((fx.amount * 127).rounded()), force: force)
            }
            // Top: solo (lit yellow); with Shift, AUTO's meta-buttons.
            led(UInt8(37 + t), shiftHeld ? autoLED(t) : (m.solo ? [127, 100, 0] : [8, 8, 8]), force: force)
            // Bottom: mute (track color if it plays, off if muted) or select.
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

    /// Fixed screen: session title, tempo and key.
    public func showStationary() {
        sysexText(target: 0x35, arrangement: 1, fields: [title(), "\(Int(session.bpm.rounded())) BPM  \(session.key.short)"])
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, 0x35, 0x7F, 0xF7])
    }

    /// Temporary screen for a control: name and value, and it is shown.
    func showTemporary(target: UInt8, name: String, value: String) {
        sysexText(target: target, arrangement: 1, fields: [name, value])
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, target, 0x7F, 0xF7])
    }

    private func sysexText(target: UInt8, arrangement: UInt8, fields: [String]) {
        guard sink != nil else { return }
        // Configure: layout without automatic screens (LoopGrid draws them).
        send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x04, target, arrangement, 0xF7])
        for (i, text) in fields.enumerated() {
            send([0xF0, 0x00, 0x20, 0x29, 0x02, 0x15, 0x06, target, UInt8(i)] + Self.ascii(text) + [0xF7])
        }
    }

    /// The screen only understands ASCII: "Batería" → "Bateria".
    public static func ascii(_ s: String) -> [UInt8] {
        let plain = s.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "es"))
        return Array(plain.unicodeScalars.compactMap { $0.value >= 0x20 && $0.value <= 0x7E ? UInt8($0.value) : nil }.prefix(18))
    }

    // MARK: - Sending

    /// Where LEDs and screen go out: the device here (`LaunchControlPort`), the link
    /// to wherever it is plugged in or, in tests, a list.
    public var sink: (([UInt8]) -> Void)?

    private func send(_ bytes: [UInt8]) { sink?(bytes) }
}

/// The device: what comes in and what goes out. In tests, a simulated one.
public protocol LaunchControlDevice: AnyObject {
    var connected: Bool { get }
    var onInput: (([UInt8]) -> Void)? { get set }
    /// It was plugged in or unplugged.
    var onChange: (() -> Void)? { get set }
    func start()
    func stop()
    func send(_ bytes: [UInt8])
}

/// The Launch Control XL 3 plugged by USB into this device (Mac or iPad), via CoreMIDI.
public final class LaunchControlPort: LaunchControlDevice {
    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var outPort = MIDIPortRef()
    private var source: MIDIEndpointRef = 0
    private var destination: MIDIEndpointRef = 0
    public var connected: Bool { source != 0 && destination != 0 }
    public var onInput: (([UInt8]) -> Void)?
    private let inbox = MidiInbox()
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
                for w in packet.words() where (w >> 28) == 0x2 { // Channel MIDI 1.0
                    messages.append([UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0xFF), UInt8(w & 0xFF)])
                }
            }
            self?.inbox.add(messages) { self?.onInput?($0) }
        }
        MIDIOutputPortCreate(client, "LCXL3 out" as CFString, &outPort)
        connect()
    }

    private static func name(_ e: MIDIEndpointRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }

    /// Looks for the "LCXL3 … DAW" ports. Called at startup and every time MIDI changes.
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
            if src == 0 && dst == 0 { trace("midi", "Launch Control XL 3 disconnected") }
            onChange?()
            return
        }
        MIDIPortConnectSource(inPort, src, nil)
        // DAW mode, mixer, and "pickup" on the faders: no jumps if the physical fader doesn't match.
        send([0x9F, 0x0C, 0x7F])
        send([0xB6, 0x1E, 0x01])
        send([0xB6, 0x46, 0x7F])
        trace("midi", "Launch Control XL 3 connected in DAW mode",
              ["in": Self.name(src), "out": Self.name(dst)])
        onChange?()
    }

    /// When LoopGrid closes, the device returns to its normal mode.
    public func stop() {
        guard destination != 0 else { return }
        send([0x9F, 0x0C, 0x00])
        trace("midi", "Launch Control XL 3 out of DAW mode")
    }

    public func send(_ bytes: [UInt8]) {
        guard destination != 0 else { return }
        // Swift's MIDIPacketList has a fixed size: a real buffer for the screen SysEx.
        let size = 1024
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        _ = bytes.withUnsafeBufferPointer { MIDIPacketListAdd(list, size, packet, 0, bytes.count, $0.baseAddress!) }
        MIDISend(outPort, destination, list)
    }
}

/// What comes from the device, bound for the main thread. If it's busy, values of the same fader or knob
/// don't queue up: the last one wins. Buttons all get in, in order.
public final class MidiInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [[UInt8]] = []

    public init() {}

    static func continuous(_ m: [UInt8]) -> Bool { m.count == 3 && m[0] == 0xBF && (5...36).contains(m[1]) }

    /// `handle` is called on the main thread.
    public func add(_ messages: [[UInt8]], handle: @escaping ([UInt8]) -> Void) {
        guard !messages.isEmpty else { return }
        lock.lock()
        let first = waiting.isEmpty
        for m in messages {
            // Backwards up to a button: a value never overtakes it (Shift changes what a knob does).
            if Self.continuous(m), let i = waiting.lastIndex(where: { !Self.continuous($0) || $0[1] == m[1] }), Self.continuous(waiting[i]) {
                waiting[i] = m
            } else {
                waiting.append(m)
            }
        }
        lock.unlock()
        guard first else { return }
        DispatchQueue.main.async { self.take().forEach(handle) }
    }

    func take() -> [[UInt8]] {
        lock.lock()
        defer { lock.unlock() }
        let all = waiting
        waiting = []
        return all
    }
}
