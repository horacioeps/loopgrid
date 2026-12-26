import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Lo de la pantalla de GENERAR: el marcado con el teclado (y si se ve en vez de lo tocado).
final class GenerateUI: ObservableObject {
    @Published var on = false
    @Published var marked: Int?
    /// Mientras se inventan: con muchos clips tarda un momento.
    @Published var working = false
}

/// PAISAJES › Listos | Generar.
struct ScapesSwitch: View {
    @ObservedObject var ui: GenerateUI

    var body: some View {
        HStack(spacing: 6) {
            SegmentedLG(items: [("Listos", false), ("Generar", true)], selection: $ui.on,
                        help: { $0 ? "Combinaciones nuevas hechas con los clips de tu sesión, con nota." : "Las que trae la canción y las que ya has tocado." })
            KeyHint(.ui(ui.on ? "gen.close" : "gen.open"))
        }
    }
}

/// PAISAJES › Generar: combinaciones nuevas con los clips de la sesión, por tipo y con nota mínima, y
/// los mejores caminos entre paisajes, que se tocan fundiendo cada uno con el siguiente.
struct GeneratePage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var gen: LandscapeGenerator
    @ObservedObject var ui: GenerateUI

    static let minimums = [0, 50, 60, 70, 80, 90]

    var body: some View {
        let list = gen.visible
        VStack(alignment: .leading, spacing: lgs(10)) {
            HStack(spacing: 6) {
                ForEach(Array(LandscapeGenerator.Kind.allCases.enumerated()), id: \.offset) { i, k in
                    chip("gen.kind.\(i)", k.title, on: gen.kind == k && !gen.items.isEmpty).lgHelp("Genera combinaciones de este tipo. " + k.help + ".")
                }
                Spacer(minLength: 8)
                chip("gen.min-", "−")
                Text("Nota mínima \(gen.minScore)").font(.lg(size: 11).monospacedDigit())
                    .lgHelp("Solo salen las combinaciones con esta nota o más, de 0 a 100.")
                chip("gen.min+", "+")
            }
            if gen.items.isEmpty {
                Text(ui.working ? "Buscando combinaciones…" : "Elige un tipo: LoopGrid combina los clips de la sesión y puntúa lo bien que casan (escala, graves, densidad y tus estrellas).")
                    .font(.lg(size: 13)).foregroundColor(Palette.secondary).padding(.vertical, lgs(20))
            } else {
                HStack(spacing: 5) {
                    KeyHint(.ui("gen.mark-")); KeyHint(.ui("gen.mark+"))
                    Text("marcar"); KeyHint(.ui("gen.launch")); Text("lanzar"); KeyHint(.ui("gen.save")); Text("guardar en PAISAJES")
                    Spacer(minLength: 0)
                    Text("\(list.count) de \(gen.items.count)").monospacedDigit()
                        .lgHelp("Cuántas combinaciones llegan a la nota mínima, de todas las generadas.")
                }
                .font(.lg(size: 11)).foregroundColor(Palette.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(list) { item($0) }
                        if list.isEmpty, !gen.items.isEmpty {
                            Text("Ninguno llega a \(gen.minScore): baja la nota mínima o genera otra vez").font(.lg(size: 12)).foregroundColor(Palette.secondary).padding(8)
                        }
                    }
                }
                .onChange(of: ui.marked) { _, m in if let m { proxy.scrollTo(m) } }
            }
            Divider()
            routes
        }
        .foregroundColor(Palette.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var routes: some View {
        let travel = session.scapes.travel
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Mejores caminos").font(.lg(size: 13, weight: .semibold))
                    .lgHelp("Recorridos de varios paisajes seguidos, elegidos para que cada paso suene bien.")
                chip("gen.routes", gen.routes.isEmpty ? "Buscar" : "Buscar otra vez")
                chip("gen.bars", "\(gen.routeBars) compases por paso")
                if travel.playing { chip("gen.stop", "Parar", on: true) }
                Spacer(minLength: 0)
                Text("entre los generados que se ven y los guardados").font(.lg(size: 11)).foregroundColor(Palette.secondary)
            }
            ForEach(Array(gen.routes.enumerated()), id: \.element.id) { i, r in
                HStack(spacing: 8) {
                    chip("gen.route.\(i)", "Tocar").frame(width: lgs(76), alignment: .leading)
                    Text(r.title).font(.lg(size: 12, weight: .semibold)).frame(width: lgs(56), alignment: .leading)
                    ForEach(Array(r.path.enumerated()), id: \.offset) { j, s in
                        if j > 0 { Text("→ \(r.scores[j - 1])").font(.lg(size: 11).monospacedDigit()).foregroundColor(Palette.secondary).lgHelp("Nota de este paso, de 0 a 100: lo bien que se pasa de un paisaje al otro.") }
                        Dots(scape: s).lgHelp(names(s))
                    }
                    Spacer(minLength: 0)
                }
            }
            if gen.routes.isEmpty {
                Text("Una subida, un arco y una bajada de energía, por las transiciones de mejor nota").font(.lg(size: 11)).foregroundColor(Palette.secondary)
            }
        }
    }

    private func names(_ s: Landscape) -> String {
        s.parts.enumerated().compactMap { t, p in p.map { "\(session.mix[t].name): \($0.name)" } }.joined(separator: "\n")
    }

    private func item(_ i: LandscapeGenerator.Item) -> some View {
        HStack(spacing: 10) {
            Text("\(i.score)").font(.lg(size: 14, weight: .semibold).monospacedDigit()).frame(width: lgs(30), alignment: .trailing)
                .lgHelp("Nota de 0 a 100: lo bien que casan estos clips entre sí.")
            Dots(scape: i.scape).lgHelp("Qué pistas suenan: cada cuadrito es una pista; en gris, callada.")
            VStack(alignment: .leading, spacing: 1) {
                Text(i.scape.parts.compactMap { $0?.name }.joined(separator: " · ")).font(.lg(size: 12)).lineLimit(1)
                Text("\(i.kind.title) · \(i.why)").font(.lg(size: 10)).foregroundColor(Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { gen.launch(i) } label: { Text("Lanzar").barChip() }.buttonStyle(.plain).lgHelp("Lanza a la vez los clips de esta combinación.")
            Button { gen.save(i) } label: { Text("Guardar").barChip() }.buttonStyle(.plain).lgHelp("Guarda esta combinación en PAISAJES, para volver a ella.")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4).fill(ui.marked == i.id ? Palette.clip : Palette.panel))
        .contentShape(Rectangle())
        .onTapGesture { ui.marked = i.id }
        .lgHelp(names(i.scape))
        .id(i.id)
    }

    private func chip(_ id: String, _ title: String, on: Bool = false) -> some View {
        Button { model.performGenerate(id) } label: {
            HStack(spacing: 4) {
                Text(title)
                KeyHint(.ui(id))
            }
            .barChip(on: on)
        }
        .buttonStyle(.plain)
        .lgHelp(ControlHelp.text(id))
    }

    /// Qué pistas suenan, con su color de siempre.
    struct Dots: View {
        let scape: Landscape

        var body: some View {
            HStack(spacing: 2) {
                ForEach(0..<SessionController.tracks, id: \.self) { t in
                    let on = scape.parts.indices.contains(t) && scape.parts[t] != nil
                    RoundedRectangle(cornerRadius: 2)
                        .fill(on ? Color.lgHue(LoopGridPalette.hue(t), saturation: 0.6, brightness: 0.75) : Palette.emptySlot)
                        .frame(width: lgs(9), height: lgs(16))
                }
            }
        }
    }
}

extension AppModel {
    func performGenerate(_ id: String) {
        let session = visibleSession, gen = session.generator, ui = generateUI, list = gen.visible
        let marked = list.first { $0.id == ui.marked }
        if let i = KeyboardMap.index(id, "gen.kind."), LandscapeGenerator.Kind.allCases.indices.contains(i) {
            gen.generate(LandscapeGenerator.Kind.allCases[i])
            ui.marked = gen.visible.first?.id
            return
        }
        if let i = KeyboardMap.index(id, "gen.route.") {
            if gen.routes.indices.contains(i) { gen.play(gen.routes[i]) }
            return
        }
        switch id {
        case "gen.open": ui.on = true
        case "gen.close": ui.on = false
        case "gen.min-", "gen.min+":
            let all = GeneratePage.minimums, i = all.firstIndex(of: gen.minScore) ?? 2
            gen.minScore = all[min(all.count - 1, max(0, i + (id == "gen.min+" ? 1 : -1)))]
        case "gen.mark-", "gen.mark+":
            guard !list.isEmpty else { return }
            let i = list.firstIndex { $0.id == ui.marked }
            ui.marked = list[i.map { min(list.count - 1, max(0, $0 + (id == "gen.mark+" ? 1 : -1))) } ?? 0].id
        case "gen.launch": if let m = marked { gen.launch(m) }
        case "gen.save":
            guard let m = marked, let i = list.firstIndex(of: m) else { return }
            gen.save(m)
            let now = gen.visible
            ui.marked = now.isEmpty ? nil : now[min(i, now.count - 1)].id
        case "gen.routes": gen.findRoutes()
        case "gen.bars": gen.routeBars = KeyboardMap.cycle([2, 4, 8, 16], current: { $0 == gen.routeBars }) ?? 8
        case "gen.stop": session.scapes.travel.stop()
        default: break
        }
    }
}
