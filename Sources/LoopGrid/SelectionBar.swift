import AppKit
import LoopGridCore
import LoopGridRemote
import LoopGridPadsUI
import SwiftUI

/// SELEC en el Mac: ⌘-clic (o ⇧-clic) en las casillas las marca, una por pista; la barra que
/// sale encima de la parrilla actúa sobre todas a la vez. Esc limpia.
extension AppModel {
    func toggleSelect(_ id: SlotID) {
        group(selection.toggle(track: id.track, scene: id.scene))
    }

    /// Las órdenes de la selección van al plato elegido, por el mismo camino que las del iPad.
    func group(_ commands: [GroupCommand]) {
        for c in commands { applyVisible(.group(c)) }
    }
}

struct SelectionBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        let keyboard = keys.panel == .select
        // En una fila si cabe; si no (letra grande, teclas pintadas), en dos.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                selectAndPlay
                Divider().frame(height: lgs(18))
                variation
                Divider().frame(height: lgs(18))
                effects
                Spacer(minLength: 0)
                clear
            }
            .frame(height: lgs(28))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    selectAndPlay
                    Divider().frame(height: lgs(18))
                    variation
                    Spacer(minLength: 0)
                }
                .frame(height: lgs(28))
                HStack(spacing: 8) {
                    effects
                    Spacer(minLength: 0)
                    clear
                }
                .frame(height: lgs(28))
            }
        }
        .padding(.horizontal, 8)
        .background(Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Palette.queued, lineWidth: keyboard ? 1.5 : 0))
    }

    @ViewBuilder private var selectAndPlay: some View {
        let sel = model.selection
        let keyboard = keys.panel == .select
        Button { keys.toggle(.select, model: model) } label: {
            Text("SELEC · \(sel.count) \(sel.count == 1 ? "clip" : "clips")")
                .font(.lg(size: 11, weight: .bold))
                .foregroundColor(keyboard ? .black : Palette.queued)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3).fill(keyboard ? Palette.queued : Color.clear))
                .fixedSize()
        }
        .buttonStyle(.plain)
        .lgHelp(keyboard ? "Con el teclado: la tecla de un clip lo marca o lo quita (⇥ o esc para acabar)"
                       : "Los clips marcados, para manejarlos juntos. Clic o ⇥: marcar más con el teclado.")
        KeyHint(.ui("select"))
        Button("Lanzar") { model.group(model.selection.launch()) }
            .fixedSize()
            .lgHelp("Lanzar juntas, en el mismo compás")
        KeyHint(.ui("sel.launch"))
        Button("Parar") { model.group(model.selection.stop()) }
            .fixedSize()
            .lgHelp("Parar sus pistas en el mismo compás (y quitar la variación)")
        KeyHint(.ui("sel.stop"))
    }

    @ViewBuilder private var variation: some View {
        MacHoldButton(title: "VARIAR", active: model.selection.held) { model.group(model.selection.hold($0)) }
            .fixedSize()
            .lgHelp("Mantén pulsado: los clips marcados hacen la variación elegida; al soltar vuelven a su sitio.")
        KeyHint(.ui("sel.vary"))
        Toggle("Fija", isOn: Binding(get: { model.selection.latched }, set: { model.group(model.selection.setLatched($0)) }))
            .toggleStyle(.button)
            .fixedSize()
            .lgHelp("La variación sigue sin pulsar, hasta quitarla")
        KeyHint(.ui("sel.latch"))
        Picker("", selection: Binding(get: { session.performMode.rawValue },
                                      set: { session.setPerformMode(PerformMode(rawValue: $0) ?? .stutter) })) {
            ForEach(PerformCatalog.all) { Text($0.title).tag($0.id) }
        }
        .labelsHidden()
        .frame(width: lgs(180))
        .lgHelp("Qué hace VARIAR con los clips (lo mismo que STUTTER en el iPad).")
        KeyHint(.ui("sel.mode-"))
        KeyHint(.ui("sel.mode+"))
        Picker("", selection: Binding(get: { session.stutterDivision }, set: { session.setStutterDivision($0) })) {
            ForEach(Self.sizes, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden()
        .frame(width: lgs(64))
        .lgHelp("Tamaño del trozo que se repite: de medio compás a una fusa")
        KeyHint(.ui("sel.size"))
    }

    @ViewBuilder private var effects: some View {
        ForEach(0..<2, id: \.self) { i in
            Picker("", selection: Binding(get: { model.selection.fxKinds[i] },
                                          set: { model.group(model.selection.setEffect(i, kind: $0)) })) {
                ForEach(EffectCatalog.all, id: \.id) { Text($0.title).tag($0.id) }
            }
            .labelsHidden()
            .frame(width: lgs(96))
            .lgHelp("Efecto que se pone a la vez en las pistas marcadas.")
            KeyHint(.ui("sel.fx\(i)"))
            Slider(value: Binding(get: { model.selection.fxAmounts[i] }, set: { model.group(model.selection.setAmount(i, $0)) }),
                   in: 0...1)
                .frame(width: lgs(76))
                .lgHelp("El mismo efecto, con el mismo mando, en las pistas marcadas")
            KeyHint(.ui("sel.amount\(i)-"))
            KeyHint(.ui("sel.amount\(i)+"))
        }
    }

    @ViewBuilder private var clear: some View {
        Button("Limpiar") { model.group(model.selection.clear()) }
            .keyboardShortcut(.escape, modifiers: [])
            .fixedSize()
            .lgHelp("Desmarca todos los clips.")
        if keys.panel == .select { KeyHint(.ui("sel.clear")) } else { MenuKeyHint(text: "esc") }
    }

    static let sizes: [(Double, String)] = [(2, "1/2"), (1, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32")]
}

/// Botón que avisa al pulsar y al soltar (el ratón mantenido).
struct MacHoldButton: View {
    let title: String
    let active: Bool
    let hold: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        Text(title)
            .font(.lg(size: 11, weight: .heavy))
            .padding(.horizontal, 10)
            .frame(height: lgs(20))
            .background(active ? Palette.queued : Color.lgShade(0.25))
            .foregroundColor(active ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !pressed { pressed = true; hold(true) }
                }
                .onEnded { _ in
                    pressed = false
                    hold(false)
                })
    }
}

/// Marca de casilla elegida en SELEC.
struct SelectedMark: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 3).stroke(Color.white, lineWidth: 2)
            Image(systemName: "checkmark.circle.fill")
                .font(.lg(size: 10))
                .foregroundStyle(.black, .white)
                .padding(2)
        }
        .allowsHitTesting(false)
    }
}
