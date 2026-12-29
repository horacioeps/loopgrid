import Foundation
import LoopGridCore

/// `lcxl3-test`, AUTO part: Shift + solo row = meta-buttons, Shift + bottom row = stars.
extension LaunchControlTest {
    static func autoChecks() -> [CheckResult] {
        var checks: [CheckResult] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { checks.append(CheckResult("AUTO: " + name, pass: ok, detail)) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lcxl3-auto-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let file = try? ImproTest.material(dir: dir, sampleRate: 48000) else {
            check("test material", false, "could not write to \(dir.path)")
            return checks
        }
        let session = SessionController(mixer: Mixer(sampleRate: 48000), synchronous: true)
        session.restore(file)
        session.auto.learning = false // nothing to Application Support
        session.auto.seed = 1
        let lc = LaunchControlXL3(session: session) { "AUTO test" }
        var sent: [[UInt8]] = []
        lc.sink = { sent.append($0) }
        func cc(_ ch: UInt8, _ n: UInt8, _ v: UInt8) { lc.handle([0xB0 | (ch - 1), n, v]) }
        func ledSent(_ index: UInt8, _ rgb: [UInt8]) -> Bool {
            sent.contains { $0.count == 13 && $0[7] == 0x53 && $0[8] == index && Array($0[9...11]) == rgb }
        }
        func screen(_ text: String) -> Bool {
            sent.contains { $0.count > 9 && $0[6] == 0x06 && String(bytes: $0[9..<($0.count - 1)], encoding: .ascii) == text }
        }

        cc(7, 63, 127) // Shift
        check("with Shift, the top row shows AUTO (off, dim green)", ledSent(37, [0, 19, 3]))
        sent.removeAll()
        cc(1, 39, 127)
        check("Shift + 3 with AUTO off does nothing", !session.auto.on && session.auto.bias == 0 && screen("AUTO off"))
        cc(1, 37, 127); cc(1, 37, 0)
        check("Shift + 1 turns on AUTO", session.auto.on && screen("AUTO"))
        check("AUTO LED bright green", ledSent(37, [0, 127, 20]))
        check("Shift + solo does not change the solo", !session.mix[0].solo)
        cc(1, 39, 127)
        check("Shift + 3 = more intensity", session.auto.bias > 0 && ledSent(39, [127, 50, 0]), "bias \(session.auto.bias)")
        cc(1, 38, 127); cc(1, 38, 127)
        check("Shift + 2 twice = less intensity", session.auto.bias < 0 && ledSent(38, [0, 40, 127]), "bias \(session.auto.bias)")
        cc(1, 40, 127)
        check("Shift + 4 = hold still", session.auto.hold && ledSent(40, [127, 127, 127]))
        cc(1, 40, 127)
        check("Shift + 4 again = no longer holding still", !session.auto.hold)
        let before = session.auto.improviser?.events.count ?? 0
        cc(1, 41, 127); cc(1, 42, 127); cc(1, 43, 127)
        let kinds = session.auto.improviser?.events.dropFirst(before).map(\.detail) ?? []
        check("Shift + 5, 6, 7 = change now, drop, break", kinds == ["change now", "drop", "break"], "\(kinds)")
        cc(1, 48, 127)
        check("Shift + bottom 4 = 4 stars", session.auto.stars == 4 && ledSent(48, [127, 80, 0]) && ledSent(49, [20, 12, 0]))
        check("Shift + bottom does not mute", !session.mix[3].mute)
        cc(1, 44, 127)
        check("Shift + 8 = I like it (5 stars)", session.auto.stars == 5 && ledSent(44, [127, 80, 0]))
        cc(7, 63, 0) // lets go of Shift
        check("without Shift, the solo and mute LEDs come back", ledSent(37, [8, 8, 8]) && sent.contains { $0.count == 13 && $0[8] == 48 && $0[9...11] != [127, 80, 0] })
        cc(1, 37, 127)
        check("without Shift, the button is solo again", session.mix[0].solo && session.auto.on)
        cc(1, 37, 127)
        cc(7, 63, 127); cc(1, 37, 127); cc(7, 63, 0)
        check("Shift + 1 turns off AUTO", !session.auto.on)
        return checks
    }
}
