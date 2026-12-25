import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// Debajo del mezclador: los DOS PLATOS. A y B (cuál se ve en la parrilla), la lista de platos
/// (cargar en el B, mashups) y, con tema en el B, el crossfader A ↔ B, la curva y la tonalidad.
struct DeckBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pair: DeckPair

    var body: some View {
        HStack(spacing: 8) {
            Text("PLATOS").font(.lg(size: 11, weight: .heavy)).foregroundColor(Palette.secondary)
            deckButton(0, title: model.deckATitle, key: "deck.a")
            deckButton(1, title: model.deckBTitle ?? "cargar un tema…", key: "deck.b")
            Button { KeyboardMap.shared.toggle(.list(.decks), model: model) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.up").font(.lg(size: 10))
                    Text(model.hasB ? "Platos y mashups" : "Mashups")
                    KeyHint(.ui("deck.menu"))
                }
                .font(.lg(size: 11, weight: .semibold))
                .padding(.horizontal, 8).frame(height: lgs(20))
                .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .lgAnchor("decks")
            .help("Cargar otro tema en el plato B, guardar o abrir un mashup de dos platos")
            if model.hasB {
                Text("A").font(.lg(size: 12, weight: .heavy))
                KeyHint(.ui("xf.left"), suffix: "◀")
                MacCrossfader(value: pair.crossfader) { pair.setCrossfader($0) }
                    .frame(minWidth: lgs(160), maxWidth: lgs(360))
                KeyHint(.ui("xf.right"), suffix: "▶")
                Text("B").font(.lg(size: 12, weight: .heavy))
                chip("centro", key: "xf.center") { pair.setCrossfader(0.5) }
                chip("Curva: \(pair.curve.title)", key: "xf.curve") { pair.setCurve(pair.curve == .power ? .cut : .power) }
                    .help("Suave: potencia constante (−3 dB en el centro). Corte: los dos enteros hasta cerca del borde")
                chip(keyTitle, key: "deck.key") {
                    if let c = KeyboardMap.cycle(DeckPair.KeyChoice.allCases, current: { $0 == pair.keyChoice }) { pair.setKeyChoice(c) }
                }
                .help("Tono de A: el B se transpone. Tono de B: el A se transpone. Intermedio: los dos se mueven hacia el otro")
            }
            if let m = model.deckMessage {
                Text(m).font(.lg(size: 11)).foregroundColor(Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            LinkButton(hub: model.controller, mirror: model.mirror)
        }
        .frame(height: lgs(26))
    }

    /// «Tono de B (Am · A: C)»: la elección y lo que suena en cada plato.
    private var keyTitle: String {
        let a = model.session.key.short, b = pair.b?.key.short ?? ""
        return "\(pair.keyChoice.title) · A: \(a) · B: \(b)"
    }

    private func deckButton(_ d: Int, title: String, key: String) -> some View {
        let on = model.deck == d
        return Button { model.showDeck(d) } label: {
            HStack(spacing: 4) {
                Text(d == 0 ? "A" : "B").font(.lg(size: 11, weight: .heavy))
                Text(title).font(.lg(size: 11, weight: on ? .semibold : .regular)).lineLimit(1)
                KeyHint(.ui(key))
            }
            .padding(.horizontal, 8).frame(height: lgs(20))
            .background(on ? Palette.queued : Palette.panel)
            .foregroundColor(on ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .help(d == 0 ? "Ver el plato A en la parrilla" : (model.hasB ? "Ver el plato B en la parrilla" : "Cargar otro tema en el plato B"))
    }

    private func chip(_ title: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                KeyHint(.ui(key))
            }
            .font(.lg(size: 11, weight: .semibold))
            .padding(.horizontal, 8).frame(height: lgs(20))
            .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// Crossfader horizontal, como el de una mesa de DJ: arrastrar mueve (con imán en el centro) y
/// doble clic lo deja en el centro.
struct MacCrossfader: View {
    let value: Double
    let change: (Double) -> Void
    @State private var local: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, knob = lgs(26)
            let v = local ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.panel).frame(height: 6)
                Rectangle().fill(Palette.secondary.opacity(0.6)).frame(width: 2, height: lgs(14)).offset(x: w / 2 - 1)
                RoundedRectangle(cornerRadius: 4).fill(Color.lgShade(0.6))
                    .frame(width: knob, height: lgs(18))
                    .overlay(Rectangle().fill(Palette.background).frame(width: 2, height: lgs(12)))
                    .offset(x: CGFloat(v) * (w - knob))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    var x = Double((g.location.x - knob / 2) / max(1, w - knob))
                    x = min(1, max(0, x))
                    if abs(x - 0.5) < 0.025 { x = 0.5 }
                    local = x
                    change(x)
                }
                .onEnded { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { local = nil } })
            .simultaneousGesture(TapGesture(count: 2).onEnded { change(0.5) })
        }
        .frame(height: lgs(22))
        .help("Crossfader A ↔ B (⌥← ⌥→; ⌥↓ al centro)")
    }
}
