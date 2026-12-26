import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// Los DOS PLATOS, en todas las páginas: A y B (la canción que se ve y se maneja), la lista de platos
/// (cargar en el B, mashups) y, con tema en el B, el crossfader A ↔ B, la curva y la tonalidad.
struct DeckBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pair: DeckPair
    /// El botón «Mac + iPad» (solo en CLIPS).
    var link = true

    /// En PADS, ⌥ y las flechas mueven el cursor del patrón: el crossfader, con el ratón.
    private var xfKeys: Bool { model.page != .pads }

    var body: some View {
        VStack(alignment: .leading, spacing: lgs(4)) {
            decks
            if model.canMix { AutoFaderBar(auto: pair.auto).lgManual("crossfader-solo") }
            if pair.extras.contains(where: { $0 != nil }) {
                HStack(alignment: .top, spacing: 14) {
                    if pair.netOn { NetPad(pair: pair) }
                    VStack(alignment: .leading, spacing: lgs(4)) {
                        ForEach(2..<4, id: \.self) { d in
                            if let e = pair.extra(d) { ExtraDeckRow(model: model, pair: pair, deck: d, extra: e) }
                        }
                    }
                }
                .lgManual("red-canciones")
            }
        }
    }

    private var decks: some View {
        HStack(spacing: 8) {
            Text(link ? "PLATOS" : "CANCIÓN").font(.lg(size: 11, weight: .heavy)).foregroundColor(Palette.secondary)
                .lgHelp("La canción encendida es la que ves y manejas en todas las páginas. La otra sigue sonando.")
            deckButton(0, title: model.deckATitle, key: "deck.a")
            deckButton(1, title: model.deckBTitle ?? "cargar un tema…", key: "deck.b")
            deckButton(2, title: model.deckTitle(2) ?? "+ fondo", key: "deck.c")
            if pair.extra(2) != nil || pair.extra(3) != nil { deckButton(3, title: model.deckTitle(3) ?? "+", key: "deck.d") }
            Button { model.openDeckList(model.deck == 0 ? 1 : model.deck) } label: {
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
            .lgHelp("Cargar otro tema en el plato B, guardar o abrir un mashup de dos platos")
            if model.hasB, !pair.netOn {
                Text("A").font(.lg(size: 12, weight: .heavy))
                if xfKeys { KeyHint(.ui("xf.left"), suffix: "◀") }
                MacCrossfader(value: pair.crossfader) { pair.setCrossfader($0) }
                    .frame(minWidth: lgs(160), maxWidth: lgs(360))
                if xfKeys { KeyHint(.ui("xf.right"), suffix: "▶") }
                Text("B").font(.lg(size: 12, weight: .heavy))
            }
            if model.canMix {
                chip(pair.netOn ? "todas" : "centro", key: "xf.center") { pair.netOn ? pair.centerNet() : pair.setCrossfader(0.5) }
                    .lgHelp(pair.netOn ? "La red al centro: suenan todas las canciones a la vez." : "Crossfader al centro: suenan los dos platos.")
                chip("Curva: \(pair.curve.title)", key: "xf.curve") { pair.setCurve(pair.curve == .power ? .cut : .power) }
                    .lgHelp("Suave: potencia constante (−3 dB en el centro). Corte: los dos enteros hasta cerca del borde")
            }
            if model.hasB {
                chip(keyTitle, key: "deck.key") {
                    if let c = KeyboardMap.cycle(DeckPair.KeyChoice.allCases, current: { $0 == pair.keyChoice }) { pair.setKeyChoice(c) }
                }
                .lgHelp("Tono de A: el B se transpone. Tono de B: el A se transpone. Intermedio: los dos se mueven hacia el otro")
            }
            if let m = model.deckMessage {
                Text(m).font(.lg(size: 11)).foregroundColor(Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if link { LinkButton(hub: model.controller, mirror: model.mirror).lgManual("mac-ipad") }
        }
        .frame(height: lgs(26))
        .contentShape(Rectangle())
        .lgHelpArea("Los platos: hasta cuatro canciones a la vez. A y B se mezclan con el crossfader; C y D, de fondo o en la red.")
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
                Text(DeckPair.letters[d]).font(.lg(size: 11, weight: .heavy))
                Text(title).font(.lg(size: 11, weight: on ? .semibold : .regular)).lineLimit(1)
                KeyHint(.ui(key))
            }
            .padding(.horizontal, 8).frame(height: lgs(20))
            .background(on ? Palette.queued : Palette.panel)
            .foregroundColor(on ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp(d > 1 ? extraHelp(d) : d == 0 ? "Canción A: elige que todo lo que ves y tocas sea de esta canción. La otra sigue sonando." : (model.hasB ? "Canción B: elige que todo lo que ves y tocas sea de esta canción. La otra sigue sonando." : "Plato B: carga otro tema para mezclarlo con el A."))
    }

    private func extraHelp(_ d: Int) -> String {
        let L = DeckPair.letters[d]
        if pair.extra(d) != nil { return "Canción \(L): elige que todo lo que ves y tocas sea de esta canción. Las otras siguen sonando." }
        return d == 2 ? "Plato C: carga un tema para que suene por debajo de A y B. Empieza solo con su batería, para darles ritmo."
            : "Plato D: una cuarta canción, de fondo o en la red con las demás."
    }

    private func chip(_ title: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                if xfKeys || !key.hasPrefix("xf.") { KeyHint(.ui(key)) }
            }
            .font(.lg(size: 11, weight: .semibold))
            .padding(.horizontal, 8).frame(height: lgs(20))
            .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// El crossfader que se mueve solo: encenderlo, de qué manera y cada cuánto; al final, qué hace ahora.
struct AutoFaderBar: View {
    @ObservedObject var auto: AutoFader

    var body: some View {
        HStack(spacing: 8) {
            Button { auto.setOn(!auto.on) } label: {
                HStack(spacing: 4) {
                    Image(systemName: auto.on ? "arrow.left.arrow.right.circle.fill" : "arrow.left.arrow.right.circle").font(.lg(size: 11))
                    Text("Crossfader solo: \(auto.on ? "sí" : "no")")
                    KeyHint(.ui("xfa.on"))
                }
                .barChip(on: auto.on)
            }
            .buttonStyle(.plain)
            .lgHelp("El crossfader se mueve solo entre las dos canciones, al compás. Si lo mueves tú, te hace caso hasta el siguiente cambio.")
            SegmentedLG(items: AutoFader.Mode.allCases.map { ($0.title, $0) }, selection: Binding(get: { auto.mode }, set: { auto.setMode($0) }),
                        size: 11, help: { $0.help })
            KeyHint(.ui("xfa.mode"))
            Text("cada").foregroundColor(Palette.secondary).lgHelp("Cada cuántos compases cambia el crossfader solo.")
            SegmentedLG(items: AutoFader.barChoices.map { ("\($0)", $0) }, selection: Binding(get: { auto.bars }, set: { auto.setBars($0) }),
                        size: 11, help: { "Cambia cada \($0 == 1 ? "compás" : "\($0) compases")." })
            KeyHint(.ui("xfa.bars"))
            Text(auto.bars == 1 ? "compás" : "compases").foregroundColor(Palette.secondary)
            if auto.on {
                Text(auto.why).foregroundColor(Palette.queued).lineLimit(1)
                    .lgHelp("Lo que está haciendo el crossfader ahora, y por qué.")
            }
            Spacer(minLength: 0)
        }
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(26))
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
        .lgHelp("Crossfader: mezcla los dos platos. A la izquierda suena A; a la derecha, B. Doble clic: al centro.")
    }
}
