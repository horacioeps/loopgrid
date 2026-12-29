import Foundation
import LoopGridRemote

/// What changes very often on the PADS page: the position (for the playhead and the lesson
/// guide) and each pad's light. On the Mac the session feeds it; on the iPad, the meters.
public final class PadsLive: ObservableObject {
    @Published public var sixteenth = 0 {
        didSet { if sixteenth != oldValue { stamp = Date() } }
    }
    @Published public var playing = false
    public let lights = (0..<DrumCatalog.padCount).map { _ in PadLight() }
    /// When the current sixteenth arrived: with the tempo, it gives the fine position (for the rain).
    public private(set) var stamp = Date()

    public init() {}

    /// Position in beats between one sixteenth and the next, smooth for animating.
    public func beat(at now: Date, bpm: Double) -> Double {
        let base = Double(sixteenth) / 4
        guard playing, bpm > 0 else { return base }
        let dt = now.timeIntervalSince(stamp) * bpm / 60
        return base + min(0.4, max(0, dt))
    }

    /// Lights the pads in the mask (bit n = pad n).
    public func flash(mask: Int) {
        guard mask != 0 else { return }
        for i in lights.indices where mask & (1 << i) != 0 { lights[i].count &+= 1 }
    }
}

public final class PadLight: ObservableObject {
    @Published public var count = 0
}

/// What belongs to this screen and not to the session: DRUMS or NOTES mode, the sound and octave
/// of NOTES mode, REPEAT and CLEAR PAD. Turns each touch into commands (`RemoteCommand`): the Mac
/// applies them to its session and the iPad/iPhone sends them over the network or to its own engine.
public final class DrumPlayer: ObservableObject {
    public enum Mode: String { case kit, notes }

    @Published public var mode = Mode.kit
    /// Pad whose sound is played in NOTES mode.
    @Published public var notesPad = 0
    @Published public var octave = 0
    @Published public var repeatOn = false
    @Published public var eraseOn = false
    /// Lesson in rain mode: the notes fall towards the pads (instead of the step pattern).
    @Published public var rain = UserDefaults.standard.bool(forKey: "padsRain") {
        didSet { UserDefaults.standard.set(rain, forKey: "padsRain") }
    }
    /// Grid: tapping a clip arms it (to slice it onto the pads) instead of launching it.
    @Published public var armMode = false
    @Published public var showProgress = false
    /// Pads with a finger (or key) on them, to draw them pressed.
    @Published public private(set) var down = Set<Int>()
    public var send: (RemoteCommand) -> Void
    private var holding: [Int: (pad: Int, semis: Int, loop: Bool)] = [:]

    public init(send: @escaping (RemoteCommand) -> Void = { _ in }) {
        self.send = send
    }

    /// MIDI note that pad `pad` gives in NOTES mode.
    public func noteMidi(_ pad: Int, drums: RemoteDrums, tonic: Int, minor: Bool) -> Int {
        let p = drums.pitches.indices.contains(notesPad) ? drums.pitches[notesPad] : -1
        return DrumCatalog.noteMidi(pad: pad, tonic: tonic, minor: minor, samplePitch: p > 0 ? p : nil, octave: octave)
    }

    /// A pad touched (`isDown`) or released.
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
            notesPad = pad // the last pad touched is the sound of NOTES mode
        }
        if repeatOn {
            // With REPEAT the first hit is already on the grid (as on an MPC): no loose hit before it.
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

    /// LOOP and REPEAT, one or the other: both say what a held pad does.
    public func toggleLoop(_ drums: RemoteDrums) {
        let on = !(drums.holdLoop == true && !repeatOn)
        repeatOn = false
        param("loop", on ? 1 : 0)
    }

    /// Releases everything (on changing page or losing the window): nothing is left repeating.
    public func releaseAll() {
        for (_, h) in holding { letGo(h) }
        holding = [:]
        down = []
    }

    public func param(_ name: String, _ value: Double = 1) { send(.param(target: "drums/" + name, value: value)) }

    /// Grid in ARM mode: one tap arms that clip (or disarms it if it already was) and the mode
    /// turns off. Ready clips only.
    public func arm(track: Int, scene: Int, drums: RemoteDrums?) {
        let on = drums?.slices?.armed != [track, scene]
        param("arm/\(track)/\(scene)", on ? 1 : 0)
        armMode = false
    }

    /// The activation key: the slices of the armed clip go to the pads.
    public func activateArmed() { param("slicearmed") }
}
