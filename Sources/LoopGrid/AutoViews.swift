import LoopGridCore
import LoopGridRemote
import LoopGridPadsUI
import SwiftUI

/// AUTO en el Mac: una fila encima de la parrilla. Encendido, LoopGrid toca solo la sesión
/// por frases de 8 compases; los meta-botones lo guían y las estrellas le enseñan qué gusta.
struct AutoBar: View {
    @ObservedObject var auto: AutoConductor
    let live: LiveState

    var body: some View {
        if auto.on {
            // En una sola fila si cabe; si no, los mandos de aprender, debajo.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { button; guide; learn; Spacer(minLength: 0) }.frame(height: lgs(22))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) { button; guide; Spacer(minLength: 0) }.frame(height: lgs(22))
                    HStack(spacing: 6) { learn; Spacer(minLength: 0) }.frame(height: lgs(22))
                }
            }
        } else {
            HStack(spacing: 6) {
                button
                Text(auto.message ?? "LoopGrid toca solo; tú guías con los botones y le pones estrellas")
                    .foregroundColor(auto.message == nil ? Palette.secondary : Palette.failed)
                Spacer(minLength: 0)
            }
            .frame(height: lgs(22))
        }
    }

    @ViewBuilder private var button: some View {
        Button { auto.setOn(!auto.on) } label: {
            Text("AUTO")
                .font(.lg(size: 11, weight: .heavy))
                .frame(width: lgs(52), height: lgs(20))
                .background(auto.on ? Palette.playing : Palette.panel)
                .foregroundColor(auto.on ? .black : Palette.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp("AUTO (0): LoopGrid toca solo la sesión, por frases de 8 compases. Lo que lances o pares a mano se respeta hasta el final de la frase. Apagar no para nada.")
        KeyHint(.auto)
    }

    @ViewBuilder private var guide: some View {
        AutoPhrase(auto: auto, live: live)
        meta("−", key: .autoNudge(-1), help: "Menos intensidad en las próximas frases", lit: auto.bias < -0.01) { auto.nudge(-1) }
        meta("+", key: .autoNudge(1), help: "Más intensidad en las próximas frases", lit: auto.bias > 0.01) { auto.nudge(1) }
        meta("Quieto", key: .autoHold, help: "La próxima frase repite lo que suena (otra vez: deshacer)", lit: auto.hold) { auto.holdToggle() }
        meta("Cambia ya", key: .autoChange, help: "Frase nueva en el compás siguiente", lit: false) { auto.changeNow() }
        meta("Drop", key: .autoDrop, help: "Drop: entra todo a la vez en el compás siguiente", lit: false) { auto.drop() }
        meta("Break", key: .autoBreak, help: "Break: en el compás siguiente se queda solo la base, para respirar", lit: false) { auto.breakdown() }
    }

    @ViewBuilder private var learn: some View {
        meta(auto.barsPerPhrase == 8 ? "Más despacio" : "Cada \(auto.barsPerPhrase)", key: .ui("auto.slower"),
             help: "Cambia menos a menudo: frases de 8, 16 o 32 compases, y vuelta a 8", lit: auto.barsPerPhrase != 8) { auto.slower() }
        meta("Probar", key: .ui("auto.explore"), help: "Prueba transiciones nuevas entre los clips con más estrellas; puntúalas y aprende", lit: auto.exploring) { auto.exploreToggle() }
        KeyHint(.autoStar(-1), suffix: "−★")
            .padding(.leading, 6)
        Stars(value: auto.stars) { auto.rate($0) }
        KeyHint(.autoStar(1), suffix: "+★")
        if let m = auto.message { Text(m).foregroundColor(Palette.queued).lineLimit(1) }
        if auto.manual.contains(true) {
            Text("a mano: " + auto.manual.enumerated().filter(\.element).map { "\($0.offset + 1)" }.joined(separator: " "))
                .foregroundColor(Palette.queued)
                .lgHelp("Pistas que has tocado tú: AUTO las deja hasta el final de la frase")
        }
    }

    private func meta(_ title: String, key: KeyboardMap.Action, help: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                KeyHint(key)
            }
                .font(.lg(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minWidth: lgs(26))
                .frame(height: lgs(20))
                .background(lit ? Palette.queued : Palette.panel)
                .foregroundColor(lit ? .black : Palette.text)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp(help)
    }
}

/// Sección, compás dentro de la frase e intensidad. Solo esta vista sigue al reloj.
struct AutoPhrase: View {
    @ObservedObject var auto: AutoConductor
    @ObservedObject var live: LiveState

    var body: some View {
        let bar = max(1, min(auto.barsPerPhrase, Int((live.beat - auto.phraseStartBeat) / 4) + 1))
        HStack(spacing: 6) {
            Text(RemoteAuto.sectionName(auto.section.rawValue))
                .font(.lg(size: 11, weight: .semibold))
                .frame(width: lgs(44), alignment: .leading)
            Text("\(bar)/\(auto.barsPerPhrase)")
                .font(.lg(size: 11).monospacedDigit())
                .foregroundColor(Palette.secondary)
                .frame(width: lgs(26), alignment: .leading)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.panel)
                RoundedRectangle(cornerRadius: 2).fill(Palette.playing)
                    .frame(width: lgs(60) * max(0.04, auto.intensity))
            }
            .frame(width: lgs(60), height: lgs(6))
            .lgHelp("Intensidad de la frase: \(Int(auto.intensity * 100)) %")
        }
        .padding(.horizontal, 4)
    }
}

/// Cinco estrellas: puntúan lo que suena (se guarda y AUTO lo tiene en cuenta).
struct Stars: View {
    let value: Int
    let rate: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Button { rate(n) } label: {
                    Image(systemName: n <= value ? "star.fill" : "star")
                        .font(.lg(size: 12))
                        .foregroundColor(n <= value ? Palette.queued : Palette.secondary)
                        .frame(width: lgs(18), height: lgs(20))
                }
                .buttonStyle(.plain)
                .lgHelp("Pon \(n) estrella\(n == 1 ? "" : "s") a lo que suena. AUTO aprende de tus notas.")
            }
        }
    }
}

/// A la derecha de las partes de la canción: SELEC con el teclado (⇥) y el menú de un clip (↓), los dos con su tecla.
struct GridKeysButtons: View {
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        HStack(spacing: 6) {
            button("SELEC", key: "select", on: keys.panel == .select, help: "SELEC: marca varios clips para lanzarlos, pararlos y ponerles efectos a la vez. La tecla de cada clip lo marca.") {
                keys.toggle(.select)
            }
            button("Menú de un clip", key: "clipMenu", on: keys.panel == .clipPick, help: "Las opciones del clic derecho de un clip, con el teclado: pulsa después la tecla del clip.") {
                keys.toggle(.clipPick)
            }
        }
    }

    private func button(_ title: String, key: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                KeyHint(.ui(key))
            }
            .font(.lg(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .frame(height: lgs(20))
            .background(on ? Palette.queued : Palette.panel)
            .foregroundColor(on ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp(help)
    }
}
