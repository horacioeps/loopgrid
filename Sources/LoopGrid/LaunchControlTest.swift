import Foundation
import LoopGridCore

/// `lcxl3-test`: el Launch Control XL 3 simulado. Se le meten los mensajes que mandaría el
/// aparato y se comprueba lo que cambia en la sesión y lo que se le devolvería (LEDs, pantalla).
enum LaunchControlTest {
    static func run() -> Int32 {
        let session = SessionController(mixer: Mixer(sampleRate: 48000), synchronous: true)
        for t in 0..<8 { session.renameTrack(t, "Pista \(t + 1)") }
        session.renameTrack(1, "Batería Tor")
        let lc = LaunchControlXL3(session: session) { "Prueba" }
        var sent: [[UInt8]] = []
        lc.sink = { sent.append($0) }
        var checks: [CheckResult] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { checks.append(CheckResult(name, pass: ok, detail)) }
        func cc(_ ch: UInt8, _ n: UInt8, _ v: UInt8) { lc.handle([0xB0 | (ch - 1), n, v]) }
        func ledSent(_ index: UInt8, _ rgb: [UInt8]) -> Bool {
            sent.contains { $0.count == 13 && $0[7] == 0x53 && $0[8] == index && Array($0[9...11]) == rgb }
        }

        cc(16, 5, 127); check("fader 1 arriba = +6 dB", session.mix[0].volumeDb == 6, "\(session.mix[0].volumeDb)")
        cc(16, 5, 0); check("fader 1 abajo = -inf", session.mix[0].volumeDb == -60, "\(session.mix[0].volumeDb)")
        // 0 dB cae al 84 % del recorrido (la curva del iPad): CC 107.
        cc(16, 12, 107); check("fader 8 al 84 % = 0 dB", abs(session.mix[7].volumeDb) <= 0.5, "\(session.mix[7].volumeDb)")
        let screen = sent.contains { $0.count > 9 && $0[6] == 0x06 && $0[7] == 12 && String(bytes: $0[9..<($0.count - 1)], encoding: .ascii) == "Pista 8" }
        check("pantalla: nombre de la pista al mover el fader", screen)

        sent.removeAll()
        cc(1, 45, 127); check("mute pista 1", session.mix[0].mute)
        lc.refresh(force: false)
        check("LED de mute apagado", ledSent(45, [0, 0, 0]))
        cc(1, 45, 0); check("soltar el botón no cambia nada", session.mix[0].mute)
        cc(1, 45, 127); check("quitar mute", !session.mix[0].mute)
        cc(1, 38, 127); check("solo pista 2", session.mix[1].solo)
        lc.refresh(force: false)
        check("LED de solo encendido", ledSent(38, [127, 100, 0]))
        cc(1, 38, 127); check("quitar solo", !session.mix[1].solo)

        cc(1, 66, 127); check("Mute/Select pasa a select", lc.lowerRow == .select)
        cc(1, 47, 127); check("select pista 3", lc.selectedTrack == 2 && !session.mix[2].mute)
        cc(1, 102, 127); check("Track › pasa a la pista 4", lc.selectedTrack == 3)
        cc(1, 66, 127); check("de vuelta a mute", lc.lowerRow == .mute)
        cc(1, 107, 127); cc(1, 107, 127); check("Page ↓ dos veces = escena 3", lc.selectedScene == 2)

        // Knobs: fila 2 del canal 3 = hueco 2 (delay de serie) de la pista 3.
        cc(16, 23, 64); check("knob fila 2 canal 3 → delay de la pista 3", abs(session.effects[2][1].amount - 64.0 / 127) < 1e-9,
                              "\(session.effects[2][1].amount)")
        session.setEffect(4, slot: 0, kind: .none)
        cc(16, 17, 100); check("knob de un hueco sin efecto no cambia nada", session.effects[4][0].amount == 0)
        sent.removeAll()
        session.setEffectAmount(0, slot: 2, amount: 0.5)
        lc.refresh(force: false)
        check("posición del knob enviada al cambiar desde el Mac", sent.contains { $0 == [0xBF, 29, 64] })

        // Shift + knob: elige efecto. Knob a tope = el último del catálogo (Ancho).
        cc(7, 63, 127)
        cc(16, 13, 127); check("Shift + knob a tope = último efecto", session.effects[0][0].kind == EffectKind.selectable.last,
                              "\(session.effects[0][0].kind)")
        cc(16, 13, 0); check("Shift + knob abajo = sin efecto", session.effects[0][0].kind == EffectKind.none)
        cc(16, 13, 10); check("Shift + knob un poco = primer efecto", session.effects[0][0].kind == EffectKind.selectable.first)
        cc(7, 63, 0)
        cc(16, 13, 127); check("sin Shift, el knob vuelve a ser el mando",
                               session.effects[0][0].kind == EffectKind.selectable.first && session.effects[0][0].amount == 1)

        // Play sin nada sonando: lanza la escena elegida (aquí vacía: no debe romper nada).
        cc(1, 116, 127); check("Play con todo parado no falla", true)

        checks += autoChecks()

        check("texto sin acentos", LaunchControlXL3.ascii("Batería Tor") == Array("Bateria Tor".utf8))
        let sysexOK = sent.allSatisfy { $0.first != 0xF0 || ($0.last == 0xF7 && $0[1...5] == [0x00, 0x20, 0x29, 0x02, 0x15]) }
        check("todos los SysEx con cabecera de Novation y cierre", sysexOK)
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
