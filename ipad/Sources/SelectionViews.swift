import LoopGridRemote
import SwiftUI

/// SELEC en el iPad: con el botón encendido, tocar casillas las marca (una por pista) y el panel
/// que sale en lugar del mezclador actúa sobre todas a la vez: lanzar, parar, VARIAR (mantener),
/// FIJA, el modo y tamaño de STUTTER y dos efectos (con su Pad 2D).
extension PadModel {
    func toggleSelect(track: Int, scene: Int) {
        group(selection.toggle(track: track, scene: scene))
    }

    /// Cada orden va en un solo mensaje: todas las casillas a la vez.
    func group(_ commands: [GroupCommand]) {
        for c in commands { send(.group(c)) }
    }
}

/// Botón SELEC de la barra de arriba, junto a STUTTER.
struct SelectButton: View {
    @ObservedObject var model: PadModel
    var width: CGFloat = 74

    var body: some View {
        let on = model.selectMode
        TouchButton { model.selectMode.toggle() } label: {
            Text(model.selection.isEmpty ? "SELEC" : "SELEC \(model.selection.count)")
                .font(.lg(size: 12, weight: .heavy)).lgFit(min: 0.7)
                .frame(width: width, height: 40)
                .background(on ? Color.lgInk : PadColor.panel)
                .foregroundColor(on ? PadColor.background : (model.selection.isEmpty ? PadColor.secondary : PadColor.text))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Marca de casilla elegida.
struct SelectedPadMark: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 6).stroke(Color.lgInk, lineWidth: 3)
            Image(systemName: "checkmark.circle.fill")
                .font(.lgIcon(size: 16))
                .foregroundStyle(PadColor.background, Color.lgInk)
                .padding(4)
        }
        .allowsHitTesting(false)
    }
}

/// El panel de SELEC, del alto del mezclador. Sin menús en lo que se toca con VARIAR pulsado:
/// un menú cancelaría el dedo que la mantiene.
struct SelectionPanel: View {
    @ObservedObject var model: PadModel
    let state: RemoteState

    var body: some View {
        let sel = model.selection
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 6) {
                Text(sel.isEmpty ? "Toca casillas" : "\(sel.count) \(sel.count == 1 ? "clip" : "clips")")
                    .font(.lg(size: 13, weight: .semibold)).lgFit().foregroundColor(PadColor.secondary)
                    .frame(height: 22)
                button("LANZAR", icon: "play.fill") { model.group(model.selection.launch()) }
                button("PARAR", icon: "stop.fill") { model.group(model.selection.stop()) }
                button("LIMPIAR", icon: "xmark") { model.group(model.selection.clear()) }
            }
            .frame(width: 118)

            VStack(spacing: 6) {
                HoldButton(hold: { model.group(model.selection.hold($0)) }) {
                    Text("VARIAR").font(.lg(size: 17, weight: .heavy)).lgFit()
                        .frame(width: 128, height: 112)
                        .background(sel.active ? PadColor.queued : PadColor.panel)
                        .foregroundColor(sel.active ? .black : PadColor.text)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                TouchButton { model.group(model.selection.setLatched(!model.selection.latched)) } label: {
                    Label("FIJA", systemImage: sel.latched ? "lock.fill" : "lock.open")
                        .font(.lg(size: 14, weight: .bold))
                        .frame(width: 128, height: 44)
                        .background(sel.latched ? PadColor.queued : PadColor.panel)
                        .foregroundColor(sel.latched ? .black : PadColor.text)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            // Qué variación y de qué tamaño: los mismos de STUTTER.
            VStack(alignment: .leading, spacing: 4) {
                let current = state.performMode ?? 0
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(PerformCatalog.all[(row * 3)..<min(PerformCatalog.all.count, row * 3 + 3)]) { e in
                            chip(e.button, selected: e.id == current, width: 92) {
                                model.send(.param(target: "perform/mode", value: Double(e.id)))
                            }
                        }
                    }
                }
                let div = state.stutterDivision ?? 0.25
                HStack(spacing: 4) {
                    ForEach([(2.0, "1/2"), (1.0, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32")], id: \.0) { d in
                        chip(d.1, selected: d.0 == div, width: 52.4) { model.send(.param(target: "stutter/div", value: d.0)) }
                    }
                }
            }

            // Dos efectos para todas las pistas marcadas, con su mando; y el Pad 2D que mueve los dos.
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<2, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        Menu {
                            ForEach(EffectCatalog.all, id: \.id) { e in
                                Button(e.title) { model.group(model.selection.setEffect(i, kind: e.id)) }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(i == 0 ? "X" : "Y").foregroundColor(PadColor.secondary)
                                Text(EffectCatalog.title(sel.fxKinds[i])).lgFit()
                                Image(systemName: "chevron.down").font(.lgIcon(size: 11))
                                Spacer(minLength: 0)
                                Text("\(Int((sel.fxAmounts[i] * 100).rounded()))%").monospacedDigit()
                            }
                            .font(.lg(size: 14, weight: .semibold))
                            .padding(.horizontal, 10).frame(width: 210, height: 34)
                            .background(Color.lgHue(EffectCatalog.hue(sel.fxKinds[i]), saturation: 0.45, brightness: 0.45))
                            .foregroundColor(PadColor.text)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        Slider(value: Binding(get: { model.selection.fxAmounts[i] },
                                              set: { model.group(model.selection.setAmount(i, $0)) }), in: 0...1)
                            .frame(width: 210)
                    }
                }
            }
            .disabled(sel.isEmpty)
            .opacity(sel.isEmpty ? 0.5 : 1)

            GroupXYPad(model: model)
                .frame(width: 168, height: 168)
                .disabled(sel.isEmpty)
                .opacity(sel.isEmpty ? 0.5 : 1)
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private func button(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        TouchButton(action: action) {
            Label(title, systemImage: icon).font(.lg(size: 13, weight: .bold)).lgFit()
                .frame(width: 118, height: 40)
                .background(PadColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func chip(_ title: String, selected: Bool, width: CGFloat, action: @escaping () -> Void) -> some View {
        TouchButton(action: action) {
            Text(title).font(.lg(size: 12, weight: selected ? .heavy : .semibold)).lgFit(min: 0.7)
                .frame(width: width, height: 30)
                .background(selected ? PadColor.queued : PadColor.panel)
                .foregroundColor(selected ? .black : PadColor.text)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }
}

/// Pad 2D del grupo: X mueve el primer efecto y Y el segundo, en todas las pistas marcadas.
struct GroupXYPad: View {
    @ObservedObject var model: PadModel
    @State private var lastSent = Date.distantPast

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let x = CGFloat(model.selection.fxAmounts[0]), y = CGFloat(model.selection.fxAmounts[1])
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(PadColor.panel)
                Path { p in
                    p.move(to: CGPoint(x: x * w, y: 0)); p.addLine(to: CGPoint(x: x * w, y: h))
                    p.move(to: CGPoint(x: 0, y: (1 - y) * h)); p.addLine(to: CGPoint(x: w, y: (1 - y) * h))
                }
                .stroke(PadColor.solo.opacity(0.35), lineWidth: 1.5)
                Circle().fill(PadColor.solo).frame(width: 28, height: 28).position(x: x * w, y: (1 - y) * h)
                Text("2D").font(.lg(size: 11, weight: .bold)).foregroundColor(PadColor.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(6)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in move(g.location, size: geo.size, force: false) }
                .onEnded { g in move(g.location, size: geo.size, force: true) })
        }
    }

    /// Como mucho 30 veces por segundo por la red; el último valor siempre llega.
    private func move(_ p: CGPoint, size: CGSize, force: Bool) {
        let x = Double(min(1, max(0, p.x / size.width))), y = Double(min(1, max(0, 1 - p.y / size.height)))
        let cx = model.selection.setAmount(0, x), cy = model.selection.setAmount(1, y)
        guard force || Date().timeIntervalSince(lastSent) > 1.0 / 30 else { return }
        lastSent = Date()
        model.group(cx + cy)
    }
}

extension AutoTest {
    /// SELEC: tres casillas de pistas distintas, lanzadas juntas, variadas, con efecto y paradas.
    static func selectSteps(_ model: PadModel) -> [(String, () -> Void, (RemoteState) -> Bool)] {
        final class Box { var cells: [GroupCommand.Cell] = [] }
        let box = Box()
        return [
            ("SELEC: marcar y lanzar juntas", {
                model.selectMode = true
                _ = model.selection.clear()
                let s = model.state
                for t in 0..<8 where box.cells.count < 3 {
                    if let sc = (0..<8).first(where: { s?.slots[t][$0].status == "ready" }) { box.cells.append(.init(track: t, scene: sc)) }
                }
                for c in box.cells { model.toggleSelect(track: c.track, scene: c.scene) }
                model.group(model.selection.launch())
            }, { s in !box.cells.isEmpty && s.playing && box.cells.allSatisfy { s.tracks[$0.track].playingSlot == $0.scene } }),
            ("SELEC: variación fija y quitarla", {
                model.group(model.selection.setLatched(true))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.group(model.selection.setLatched(false)) }
            }, { _ in !model.selection.active }),
            ("SELEC: filtro de grupo al 50 %", { model.group(model.selection.setAmount(0, 0.5)) }, { s in
                box.cells.allSatisfy { c in s.effects?[c.track].contains { $0.kind == 1 && $0.amount == 0.5 } == true }
            }),
            ("SELEC: filtro a cero, parar y limpiar", {
                model.group(model.selection.setAmount(0, 0))
                model.group(model.selection.stop())
                _ = model.selection.clear()
                model.selectMode = false
            }, { s in
                model.selection.isEmpty && box.cells.allSatisfy { s.tracks[$0.track].playingSlot == nil }
                    && box.cells.allSatisfy { c in s.effects?[c.track].contains { $0.kind == 1 && $0.amount == 0 } == true }
            }),
        ]
    }
}
