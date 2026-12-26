import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// La red: cada canción en una esquina, unidas todas con todas, y un punto que se arrastra. Donde esté el
/// punto es lo que suena: en una letra, solo esa canción; en una línea, sus dos; dentro, las tres.
struct NetPad: View {
    @ObservedObject var pair: DeckPair

    var body: some View {
        let members = pair.members, spots = DeckPair.layout(members), g = pair.net
        GeometryReader { geo in
            let m = lgs(16), w = geo.size.width - 2 * m, h = geo.size.height - 2 * m
            let at = { (p: SIMD2<Double>) in CGPoint(x: m + CGFloat(p.x) * w, y: m + CGFloat(p.y) * h) }
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Palette.panel)
                ForEach(Array(DeckPair.edges(members).enumerated()), id: \.offset) { _, e in
                    let live = g[e.0] > 0 && g[e.1] > 0
                    Path { p in p.move(to: at(spots[e.0]!)); p.addLine(to: at(spots[e.1]!)) }
                        .stroke(live ? Palette.queued : Palette.clip, lineWidth: live ? 3 : 1.5)
                }
                ForEach(members, id: \.self) { d in
                    Circle().fill(Palette.clip).overlay(Circle().fill(Palette.playing).opacity(g[d]))
                        .overlay(Text(DeckPair.letters[d]).font(.lg(size: 12, weight: .heavy)).foregroundColor(g[d] > 0.5 ? .black : Palette.text))
                        .frame(width: lgs(24), height: lgs(24)).position(at(spots[d]!))
                }
                Circle().stroke(Palette.text, lineWidth: 2.5).background(Circle().fill(Palette.queued.opacity(0.35)))
                    .frame(width: lgs(17), height: lgs(17)).position(at(pair.netPoint))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                pair.setNet(point: SIMD2(Double((v.location.x - m) / w), Double((v.location.y - m) / h)))
            })
        }
        .frame(width: lgs(230), height: lgs(130))
        .lgHelp("La red: arrastra el punto. En una letra suena solo esa canción; en una línea, las dos que une; dentro de un triángulo, las tres. Verde: lo que suena.")
    }
}

/// Lo que se maneja de un plato C o D sin tener que irse a él.
struct ExtraDeckRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pair: DeckPair
    let deck: Int
    let extra: DeckPair.Extra

    var body: some View {
        HStack(spacing: 8) {
            Text(DeckPair.letters[deck]).font(.lg(size: 12, weight: .heavy))
            SegmentedLG(items: DeckPair.Extra.Role.allCases.map { ($0.title, $0) }, selection: Binding(get: { extra.role }, set: { pair.setRole(deck, $0) }), size: 11) {
                $0 == .background ? "De fondo: suena por debajo de las demás, con su propio volumen. El crossfader no la toca."
                    : "En la red: entra en el reparto con las otras canciones. En vez del crossfader sale la red."
            }
            KeyHint(.ui(deck == 2 ? "net.role.c" : "net.role.d"))
            if extra.role == .background {
                Slider(value: Binding(get: { extra.levelDb }, set: { pair.setLevel(deck, db: $0) }), in: -40...6)
                    .controlSize(.mini).frame(width: lgs(110))
                    .lgHelp("Volumen de fondo de esta canción: \(String(format: "%.0f", extra.levelDb)) dB.")
                Button { pair.setAssist(deck, !extra.assist) } label: { Text("Entra sola: \(extra.assist ? "sí" : "no")").barChip(on: extra.assist) }
                    .buttonStyle(.plain)
                    .lgHelp("Sube ella sola cuando lo que se oye no lleva batería, y se va en un compás cuando la lleva.")
            }
            Button { if !pair.setRhythmOnly(deck, !extra.rhythmOnly) { model.deckMessage = "Ese tema no tiene pistas de batería" } } label: {
                Text("Solo ritmo: \(extra.rhythmOnly ? "sí" : "no")").barChip(on: extra.rhythmOnly)
            }
            .buttonStyle(.plain)
            .lgHelp("Deja solo la batería y la percusión de esta canción; lo demás queda callado.")
            Button { model.nextRhythm(deck) } label: {
                HStack(spacing: 4) { Text("▶ ritmo"); KeyHint(.ui(deck == 2 ? "net.rhythm.c" : "net.rhythm.d")) }.barChip()
            }
            .buttonStyle(.plain)
            .lgHelp("Lanza un loop de batería de esta canción, a compás. Otra vez: el siguiente.")
            Button { model.removeDeck(deck) } label: { Image(systemName: "xmark").font(.lg(size: 9, weight: .bold)).barChip() }
                .buttonStyle(.plain)
                .lgHelp("Quita la canción de este plato.")
            Spacer(minLength: 0)
        }
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(26))
    }
}

/// REAL ↔ CLON para toda la canción. Solo sale si alguna casilla lleva clones.
struct VariantBar: View {
    @ObservedObject var session: SessionController

    var body: some View {
        let all = session.variantLabels
        if !all.isEmpty {
            // Si no cabe (ventana de portátil), los nombres cortos.
            ViewThatFits(in: .horizontal) {
                row(all, title: VariantMark.title)
                row(all) { ["Casi igual": "Casi", "Parecida": "Parec."][$0] ?? $0 }
            }
        }
    }

    private func row(_ all: [String], title: (String) -> String) -> some View {
        HStack(spacing: 6) {
            Text("Real o clon").foregroundColor(Palette.secondary).fixedSize()
                .lgHelp("Los clips con etiqueta de color (batería y bajo) tienen el sonido real de la canción y tres clones: copias tocadas de nuevo por el ordenador. Aquí los cambias todos a la vez; en la etiqueta de cada clip, solo ese.")
            SegmentedLG(items: all.map { (title($0), Optional($0)) }, selection: Binding(get: { session.commonVariant }, set: { if let l = $0 { session.setVariants(l) } }),
                        size: 11, help: { VariantMark.help($0 ?? "") })
            KeyHint(.ui("var.all"))
        }
    }
}

/// Solo los clips de tantos compases. Sale si en la canción hay más de un largo.
struct BarsBar: View {
    @ObservedObject var session: SessionController

    var body: some View {
        let n = session.barsCounts
        if n.count > 1 {
            HStack(spacing: 6) {
                Text("Compases").foregroundColor(Palette.secondary).fixedSize()
                    .lgHelp("Filtro por compases: elige un largo y los demás clips se apagan. Las escenas, las partes y AUTO usan solo los que quedan. Un clic en uno apagado lo lanza igual.")
                SegmentedLG(items: [("Todos", nil)] + n.keys.sorted().map { ("\($0)", Optional($0)) },
                            selection: Binding(get: { session.barsFilter }, set: { session.setBarsFilter($0) }), size: 11,
                            help: { b in b.map { "Solo los clips de \($0) \($0 == 1 ? "compás" : "compases"): hay \(n[$0] ?? 0)." } ?? "Sin filtro: todos los clips, duren lo que duren." })
                KeyHint(.ui("bars.next"))
            }
        }
    }
}

/// La etiqueta de una casilla con versiones: qué suena, y clic para pasar a la siguiente.
enum VariantMark {
    /// En la casilla, corto.
    static func short(_ label: String) -> String {
        ["Real": "REAL", "Casi igual": "CLON CASI", "Parecida": "CLON PAREC.", "Libre": "CLON LIBRE"][label] ?? label.uppercased()
    }
    /// Entero: que se vea cuál es el real y cuáles los clones. (Las etiquetas del fichero de sesión no cambian.)
    static func title(_ label: String) -> String {
        ["Casi igual": "Clon casi igual", "Parecida": "Clon parecido", "Libre": "Clon libre"][label] ?? label
    }
    static func color(_ i: Int) -> Color {
        i == 0 ? Color(white: 0.85) : [Color(red: 0.45, green: 0.8, blue: 1), Color(red: 0.8, green: 0.65, blue: 1), Color(red: 1, green: 0.6, blue: 0.75)][min(i, 3) - 1]
    }
    static func help(_ label: String) -> String {
        switch label {
        case "Real": return "Real: el sonido sacado de la canción, sin clonar."
        case "Casi igual": return "Clon casi igual: los mismos golpes o notas, tocados de nuevo por el ordenador."
        case "Parecida": return "Clon parecido: respeta los golpes o notas fuertes y cambia los demás."
        case "Libre": return "Clon libre: otro ritmo u otras notas, con el mismo aire y los mismos sonidos."
        default: return label
        }
    }
}

/// En el menú de un clip: qué suena (el real o cuál de sus clones), cómo se llama cada fichero y en qué se parece.
struct ClonesView: View {
    @ObservedObject var session: SessionController
    let id: SlotID

    /// Lo que midió `imitate_loops.py` al clonar (`imitacion.json`, junto a los clones).
    private struct Report: Decodable {
        struct Loop: Decodable {
            let file: String, match: Double, timbre: Double
            enum CodingKeys: String, CodingKey { case file, match = "ritmo o notas", timbre }
        }
        let loops: [Loop]
    }

    private static func measured(_ path: String) -> String? {
        let u = URL(fileURLWithPath: path), name = u.lastPathComponent.precomposedStringWithCanonicalMapping
        guard let d = try? Data(contentsOf: u.deletingLastPathComponent().appendingPathComponent("imitacion.json")),
              let l = (try? JSONDecoder().decode(Report.self, from: d))?.loops.first(where: { $0.file.precomposedStringWithCanonicalMapping == name }) else { return nil }
        return "\(name.contains("Bajo") ? "notas" : "ritmo") \(Int((l.match * 100).rounded())) % igual, sonido \(Int((l.timbre * 100).rounded())) %"
    }

    var body: some View {
        let info = session.slot(id)
        VStack(alignment: .leading, spacing: 2) {
            if let now = info.variantIndex {
                HStack(spacing: 6) {
                    KeyHint(.ui("slot.variant")).frame(minWidth: lgs(22), alignment: .leading)
                    Text("Real o clon: ahora suena «\(VariantMark.title(info.variants[now].label))»").font(.lg(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 6).frame(height: lgs(22))
                .lgHelp(ControlHelp.text("slot.variant"))
                ForEach(info.variants.indices, id: \.self) { i in
                    let v = info.variants[i]
                    Button { session.setVariant(i, for: id) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: i == now ? "largecircle.fill.circle" : "circle").font(.lg(size: 11))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(VariantMark.title(v.label)).font(.lg(size: 12, weight: i == now ? .semibold : .regular))
                                    + Text(Self.measured(v.path).map { "  \($0)" } ?? "").font(.lg(size: 10.5)).foregroundColor(Palette.secondary)
                                Text((v.path as NSString).lastPathComponent).font(.lg(size: 10)).foregroundColor(Palette.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 2).fill(VariantMark.color(i)).frame(width: 8, height: 8)
                        }
                        .padding(.leading, 34).padding(.trailing, 8).padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .lgHelp(VariantMark.help(v.label) + " Clic: que suene este.")
                }
            } else {
                Text(info.status == .empty ? "" : "Real o clon: suena el real; este clip no tiene clones").font(.lg(size: 12)).foregroundColor(Palette.secondary)
                    .padding(.horizontal, 6).frame(height: lgs(22))
                    .lgHelp("Un clon es una copia tocada de nuevo por el ordenador. De momento solo los tienen la batería y el bajo de algunas canciones.")
            }
        }
        .lgManual("clones")
    }
}
