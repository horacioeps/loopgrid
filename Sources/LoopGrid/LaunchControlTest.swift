import Foundation
import LoopGridCore

/// `lcxl3-test`: the simulated Launch Control XL 3. It is fed the messages the device would
/// send and we check what changes in the session and what would be returned (LEDs, screen).
enum LaunchControlTest {
    static func run() -> Int32 {
        let session = SessionController(mixer: Mixer(sampleRate: 48000), synchronous: true)
        for t in 0..<8 { session.renameTrack(t, "Track \(t + 1)") }
        session.renameTrack(1, "Batería Tor")
        let lc = LaunchControlXL3(session: session) { "Test" }
        var sent: [[UInt8]] = []
        lc.sink = { sent.append($0) }
        var checks: [CheckResult] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { checks.append(CheckResult(name, pass: ok, detail)) }
        func cc(_ ch: UInt8, _ n: UInt8, _ v: UInt8) { lc.handle([0xB0 | (ch - 1), n, v]) }
        func ledSent(_ index: UInt8, _ rgb: [UInt8]) -> Bool {
            sent.contains { $0.count == 13 && $0[7] == 0x53 && $0[8] == index && Array($0[9...11]) == rgb }
        }

        cc(16, 5, 127); check("fader 1 up = +6 dB", session.mix[0].volumeDb == 6, "\(session.mix[0].volumeDb)")
        cc(16, 5, 0); check("fader 1 down = -inf", session.mix[0].volumeDb == -60, "\(session.mix[0].volumeDb)")
        // 0 dB falls at 84 % of the travel (the iPad curve): CC 107.
        cc(16, 12, 107); check("fader 8 at 84% = 0 dB", abs(session.mix[7].volumeDb) <= 0.5, "\(session.mix[7].volumeDb)")
        let screen = sent.contains { $0.count > 9 && $0[6] == 0x06 && $0[7] == 12 && String(bytes: $0[9..<($0.count - 1)], encoding: .ascii) == "Track 8" }
        check("screen: track name when the fader moves", screen)

        sent.removeAll()
        cc(1, 45, 127); check("mute track 1", session.mix[0].mute)
        lc.refresh(force: false)
        check("mute LED off", ledSent(45, [0, 0, 0]))
        cc(1, 45, 0); check("releasing the button changes nothing", session.mix[0].mute)
        cc(1, 45, 127); check("unmute", !session.mix[0].mute)
        cc(1, 38, 127); check("solo track 2", session.mix[1].solo)
        lc.refresh(force: false)
        check("solo LED on", ledSent(38, [127, 100, 0]))
        cc(1, 38, 127); check("unsolo", !session.mix[1].solo)

        cc(1, 66, 127); check("Mute/Select switches to select", lc.lowerRow == .select)
        cc(1, 47, 127); check("select track 3", lc.selectedTrack == 2 && !session.mix[2].mute)
        cc(1, 102, 127); check("Track › goes to track 4", lc.selectedTrack == 3)
        cc(1, 66, 127); check("back to mute", lc.lowerRow == .mute)
        cc(1, 107, 127); cc(1, 107, 127); check("Page ↓ twice = scene 3", lc.selectedScene == 2)

        // Knobs: row 2 of channel 3 = slot 2 (series delay) of track 3.
        cc(16, 23, 64); check("knob row 2 channel 3 → delay of track 3", abs(session.effects[2][1].amount - 64.0 / 127) < 1e-9,
                              "\(session.effects[2][1].amount)")
        session.setEffect(4, slot: 0, kind: .none)
        cc(16, 17, 100); check("knob of a slot with no effect changes nothing", session.effects[4][0].amount == 0)
        sent.removeAll()
        session.setEffectAmount(0, slot: 2, amount: 0.5)
        lc.refresh(force: false)
        check("knob position sent when changed from the Mac", sent.contains { $0 == [0xBF, 29, 64] })

        // With the screen busy: the last value of each fader remains, and buttons all come in, in order.
        let inbox = MidiInbox()
        var got: [[UInt8]] = []
        let batch: [[UInt8]] = [[0xBF, 5, 10], [0xBF, 6, 1], [0xBF, 5, 20], [0xB6, 63, 127], [0xBF, 5, 30], [0xBF, 5, 40], [0xB0, 45, 127], [0xB0, 45, 0]]
        for m in batch { inbox.add([m]) { got.append($0) } }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let want: [[UInt8]] = [[0xBF, 5, 20], [0xBF, 6, 1], [0xB6, 63, 127], [0xBF, 5, 40], [0xB0, 45, 127], [0xB0, 45, 0]]
        check("piled-up messages: the last one of each fader and all the buttons", got == want, "\(got)")

        // On moving a fader, the session notifies once on release; whoever paints the fader, while moving.
        var whole = 0, small = 0
        let a = session.objectWillChange.sink { whole += 1 }, b = session.fine.objectWillChange.sink { small += 1 }
        for v in 0..<20 { session.setVolume(0, db: -Double(v)); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let during = whole
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check("moving a fader notifies the session only on release", during == 0 && whole == 1 && small > 2, "during \(during), at the end \(whole), from the controller \(small)")
        withExtendedLifetime((a, b)) {}
        session.setVolume(0, db: 0)

        // Shift + knob: chooses effect. Knob at max = the last in the catalog (Width).
        cc(7, 63, 127)
        cc(16, 13, 127); check("Shift + knob all the way up = last effect", session.effects[0][0].kind == EffectKind.selectable.last,
                              "\(session.effects[0][0].kind)")
        cc(16, 13, 0); check("Shift + knob down = no effect", session.effects[0][0].kind == EffectKind.none)
        cc(16, 13, 10); check("Shift + knob a little = first effect", session.effects[0][0].kind == EffectKind.selectable.first)
        cc(7, 63, 0)
        cc(16, 13, 127); check("without Shift, the knob is the effect's amount again",
                               session.effects[0][0].kind == EffectKind.selectable.first && session.effects[0][0].amount == 1)

        // Play with nothing playing: launches the chosen scene (empty here: must break nothing).
        cc(1, 116, 127); check("Play with everything stopped does not fail", true)

        checks += autoChecks()

        check("text without accents", LaunchControlXL3.ascii("Batería Tor") == Array("Bateria Tor".utf8))
        let sysexOK = sent.allSatisfy { $0.first != 0xF0 || ($0.last == 0xF7 && $0[1...5] == [0x00, 0x20, 0x29, 0x02, 0x15]) }
        check("all SysEx with Novation header and ending", sysexOK)
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
