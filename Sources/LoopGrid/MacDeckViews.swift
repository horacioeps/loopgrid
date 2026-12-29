import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// The TWO DECKS, on all pages: A and B (the song seen and controlled), the deck list
/// (load on B, mashups) and, with a song on B, the A ↔ B crossfader, the curve and the key.
struct DeckBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pair: DeckPair
    /// The “Mac + iPad” button (only in CLIPS).
    var link = true

    /// In PADS, ⌥ and arrows move the pattern cursor: the crossfader, with the mouse.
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
            Text(link ? "DECKS" : "SONG").font(.lg(size: 11, weight: .heavy)).foregroundColor(Palette.secondary)
                .lgHelp("The highlighted song is the one you see and control on every page. The other keeps playing.")
            deckButton(0, title: model.deckATitle, key: "deck.a")
            deckButton(1, title: model.deckBTitle.map { $0 + (model.isDirtyB ? " — edited" : "") } ?? "load a song…", key: "deck.b")
            deckButton(2, title: model.deckTitle(2) ?? "+ background", key: "deck.c")
            if pair.extra(2) != nil || pair.extra(3) != nil { deckButton(3, title: model.deckTitle(3) ?? "+", key: "deck.d") }
            Button { model.openDeckList(model.deck == 0 ? 1 : model.deck) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.up").font(.lg(size: 10))
                    Text(model.hasB ? "Decks and mashups" : "Mashups")
                    KeyHint(.ui("deck.menu"))
                }
                .font(.lg(size: 11, weight: .semibold))
                .padding(.horizontal, 8).frame(height: lgs(20))
                .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .lgAnchor("decks")
            .lgHelp("Load another song on deck B, save or open a two-deck mashup")
            if model.hasB, !pair.netOn {
                Text("A").font(.lg(size: 12, weight: .heavy))
                if xfKeys { KeyHint(.ui("xf.left"), suffix: "◀") }
                MacCrossfader(value: pair.crossfader) { pair.setCrossfader($0) }
                    .frame(minWidth: lgs(160), maxWidth: lgs(360))
                if xfKeys { KeyHint(.ui("xf.right"), suffix: "▶") }
                Text("B").font(.lg(size: 12, weight: .heavy))
            }
            if model.canMix {
                chip(pair.netOn ? "all" : "center", key: "xf.center") { pair.netOn ? pair.centerNet() : pair.setCrossfader(0.5) }
                    .lgHelp(pair.netOn ? "The net at the center: all songs play at once." : "Crossfader at the center: both decks play.")
                chip("Curve: \(pair.curve.title)", key: "xf.curve") { pair.setCurve(pair.curve == .power ? .cut : .power) }
                    .lgHelp("Smooth: constant power (−3 dB at the center). Cut: both at full until near the edge")
            }
            if model.hasB {
                chip(keyTitle, key: "deck.key") {
                    if let c = KeyboardMap.cycle(DeckPair.KeyChoice.allCases, current: { $0 == pair.keyChoice }) { pair.setKeyChoice(c) }
                }
                .lgHelp("Key of A: B is transposed. Key of B: A is transposed. In between: both move toward each other")
            }
            if let m = model.deckMessage {
                Text(m).font(.lg(size: 11)).foregroundColor(Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if link { LinkButton(hub: model.controller, mirror: model.mirror).lgManual("mac-ipad") }
        }
        .frame(height: lgs(26))
        .contentShape(Rectangle())
        .lgHelpArea("The decks: up to four songs at once. A and B are mixed with the crossfader; C and D, in the background or in the net.")
    }

    /// “Key of B (Am · A: C)”: the choice and what plays on each deck.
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
        .lgHelp(d > 1 ? extraHelp(d) : d == 0 ? "Song A: makes everything you see and play belong to this song. The other keeps playing." : (model.hasB ? "Song B: makes everything you see and play belong to this song. The other keeps playing." : "Deck B: load another song to mix it with A."))
    }

    private func extraHelp(_ d: Int) -> String {
        let L = DeckPair.letters[d]
        if pair.extra(d) != nil { return "Song \(L): makes everything you see and play belong to this song. The others keep playing." }
        return d == 2 ? "Deck C: load a song to play underneath A and B. It starts with only its drums, to give them rhythm."
            : "Deck D: a fourth song, in the background or in the net with the others."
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

/// The crossfader that moves by itself: turn it on, style and how often; at the end, what it does now.
struct AutoFaderBar: View {
    @ObservedObject var auto: AutoFader

    var body: some View {
        HStack(spacing: 8) {
            Button { auto.setOn(!auto.on) } label: {
                HStack(spacing: 4) {
                    Image(systemName: auto.on ? "arrow.left.arrow.right.circle.fill" : "arrow.left.arrow.right.circle").font(.lg(size: 11))
                    Text("Automatic crossfader: \(auto.on ? "on" : "off")")
                    KeyHint(.ui("xfa.on"))
                }
                .barChip(on: auto.on)
            }
            .buttonStyle(.plain)
            .lgHelp("The crossfader moves by itself between the two songs, in time. If you move it, it follows you until the next change.")
            SegmentedLG(items: AutoFader.Mode.allCases.map { ($0.title, $0) }, selection: Binding(get: { auto.mode }, set: { auto.setMode($0) }),
                        size: 11, help: { $0.help })
            KeyHint(.ui("xfa.mode"))
            Text("every").foregroundColor(Palette.secondary).lgHelp("How many bars between changes of the automatic crossfader.")
            SegmentedLG(items: AutoFader.barChoices.map { ("\($0)", $0) }, selection: Binding(get: { auto.bars }, set: { auto.setBars($0) }),
                        size: 11, help: { "Changes every \($0 == 1 ? "bar" : "\($0) bars")." })
            KeyHint(.ui("xfa.bars"))
            Text(auto.bars == 1 ? "bar" : "bars").foregroundColor(Palette.secondary)
            if auto.on {
                Text(auto.why).foregroundColor(Palette.queued).lineLimit(1)
                    .lgHelp("What the crossfader is doing now, and why.")
            }
            Spacer(minLength: 0)
        }
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(26))
    }
}

/// Horizontal crossfader, like on a DJ mixer: dragging moves it (with a magnet at center) and
/// double click leaves it at center.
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
        .lgHelp("Crossfader: mixes the two decks. On the left, A plays; on the right, B. Double-click: to the center.")
    }
}
