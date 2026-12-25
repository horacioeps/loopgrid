import Foundation
import LoopGridCore

/// `lcxl3-test`, parte de AUTO: Shift + fila de solos = meta-botones, Shift + fila de abajo = estrellas.
extension LaunchControlTest {
    static func autoChecks() -> [CheckResult] {
        var checks: [CheckResult] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { checks.append(CheckResult("AUTO: " + name, pass: ok, detail)) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lcxl3-auto-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let file = try? ImproTest.material(dir: dir, sampleRate: 48000) else {
            check("material de prueba", false, "no se pudo escribir en \(dir.path)")
            return checks
        }
        let session = SessionController(mixer: Mixer(sampleRate: 48000), synchronous: true)
        session.restore(file)
        session.auto.learning = false // nada a Application Support
        session.auto.seed = 1
        let lc = LaunchControlXL3(session: session) { "Prueba AUTO" }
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
        check("con Shift, la fila de arriba enseña AUTO (apagado, verde tenue)", ledSent(37, [0, 19, 3]))
        sent.removeAll()
        cc(1, 39, 127)
        check("Shift + 3 con AUTO apagado no hace nada", !session.auto.on && session.auto.bias == 0 && screen("AUTO apagado"))
        cc(1, 37, 127); cc(1, 37, 0)
        check("Shift + 1 enciende AUTO", session.auto.on && screen("AUTO"))
        check("LED de AUTO verde vivo", ledSent(37, [0, 127, 20]))
        check("Shift + solo no cambia el solo", !session.mix[0].solo)
        cc(1, 39, 127)
        check("Shift + 3 = más intensidad", session.auto.bias > 0 && ledSent(39, [127, 50, 0]), "bias \(session.auto.bias)")
        cc(1, 38, 127); cc(1, 38, 127)
        check("Shift + 2 dos veces = menos intensidad", session.auto.bias < 0 && ledSent(38, [0, 40, 127]), "bias \(session.auto.bias)")
        cc(1, 40, 127)
        check("Shift + 4 = quieto", session.auto.hold && ledSent(40, [127, 127, 127]))
        cc(1, 40, 127)
        check("Shift + 4 otra vez = quieto no", !session.auto.hold)
        let before = session.auto.improviser?.events.count ?? 0
        cc(1, 41, 127); cc(1, 42, 127); cc(1, 43, 127)
        let kinds = session.auto.improviser?.events.dropFirst(before).map(\.detail) ?? []
        check("Shift + 5, 6, 7 = cambia ya, drop, break", kinds == ["cambia ya", "drop", "break"], "\(kinds)")
        cc(1, 48, 127)
        check("Shift + abajo 4 = 4 estrellas", session.auto.stars == 4 && ledSent(48, [127, 80, 0]) && ledSent(49, [20, 12, 0]))
        check("Shift + abajo no hace mute", !session.mix[3].mute)
        cc(1, 44, 127)
        check("Shift + 8 = me gusta (5 estrellas)", session.auto.stars == 5 && ledSent(44, [127, 80, 0]))
        cc(7, 63, 0) // suelta Shift
        check("sin Shift, vuelven los LEDs de solo y mute", ledSent(37, [8, 8, 8]) && sent.contains { $0.count == 13 && $0[8] == 48 && $0[9...11] != [127, 80, 0] })
        cc(1, 37, 127)
        check("sin Shift, el botón es solo otra vez", session.mix[0].solo && session.auto.on)
        cc(1, 37, 127)
        cc(7, 63, 127); cc(1, 37, 127); cc(7, 63, 0)
        check("Shift + 1 apaga AUTO", !session.auto.on)
        return checks
    }
}
