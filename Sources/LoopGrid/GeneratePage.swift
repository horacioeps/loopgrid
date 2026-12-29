import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// The GENERATE screen's own: marking with the keyboard (and whether it shows instead of played).
final class GenerateUI: ObservableObject {
    @Published var on = false { didSet { if on { arrange = false } } }
    /// Arrange in view, instead of played or generated.
    @Published var arrange = false { didSet { if arrange { on = false } } }
    @Published var marked: Int?
    /// While they are being invented: with many clips it takes a moment.
    @Published var working = false
}

/// LANDSCAPES › Ready | Generate | Arrange.
struct ScapesSwitch: View {
    @ObservedObject var ui: GenerateUI

    var body: some View {
        HStack(spacing: 6) {
            SegmentedLG(items: [("Ready", 0), ("Generate", 1), ("Arrange", 2)],
                        selection: Binding(get: { ui.arrange ? 2 : ui.on ? 1 : 0 }, set: { ui.on = $0 == 1; ui.arrange = $0 == 2 }),
                        help: { ["The ones the song brings and the ones you have already played.", "New combinations made with your session's clips, with a score.",
                                 "The whole song, landscape by landscape: you put one and LoopGrid proposes the next."][$0] })
            KeyHint(.ui(ui.arrange ? "arr.close" : ui.on ? "gen.close" : "gen.open"))
            if !ui.arrange { KeyHint(.ui("arr.open")) }
        }
    }
}

/// LANDSCAPES › Generate: new combinations with the session's clips, by type and minimum score, and
/// the best paths between landscapes, played by fading each one into the next.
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
                    chip("gen.kind.\(i)", k.title, on: gen.kind == k && !gen.items.isEmpty).lgHelp("Generates combinations of this kind. " + k.help + ".")
                }
                Spacer(minLength: 8)
                chip("gen.min-", "−")
                Text("Minimum score \(gen.minScore)").font(.lg(size: 11).monospacedDigit())
                    .lgHelp("Only combinations with this score or higher are shown, from 0 to 100.")
                chip("gen.min+", "+")
            }
            if gen.items.isEmpty {
                Text(ui.working ? "Looking for combinations…" : "Choose a kind: LoopGrid combines the session's clips and scores how well they match (scale, lows, density and your stars).")
                    .font(.lg(size: 13)).foregroundColor(Palette.secondary).padding(.vertical, lgs(20))
            } else {
                HStack(spacing: 5) {
                    KeyHint(.ui("gen.mark-")); KeyHint(.ui("gen.mark+"))
                    Text("mark"); KeyHint(.ui("gen.launch")); Text("launch"); KeyHint(.ui("gen.save")); Text("save to LANDSCAPES")
                    Spacer(minLength: 0)
                    Text("\(list.count) of \(gen.items.count)").monospacedDigit()
                        .lgHelp("How many combinations reach the minimum score, out of all generated.")
                }
                .font(.lg(size: 11)).foregroundColor(Palette.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(list) { item($0) }
                        if list.isEmpty, !gen.items.isEmpty {
                            Text("None reaches \(gen.minScore): lower the minimum score or generate again").font(.lg(size: 12)).foregroundColor(Palette.secondary).padding(8)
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
                Text("Best routes").font(.lg(size: 13, weight: .semibold))
                    .lgHelp("Runs of several landscapes in a row, chosen so that each step sounds good.")
                chip("gen.routes", gen.routes.isEmpty ? "Search" : "Search again")
                chip("gen.bars", "\(gen.routeBars) bars per step")
                if travel.playing { chip("gen.stop", "Stop", on: true) }
                Spacer(minLength: 0)
                Text("among the generated ones in view and the saved ones").font(.lg(size: 11)).foregroundColor(Palette.secondary)
            }
            ForEach(Array(gen.routes.enumerated()), id: \.element.id) { i, r in
                HStack(spacing: 8) {
                    chip("gen.route.\(i)", "Play").frame(width: lgs(76), alignment: .leading)
                    Text(r.title).font(.lg(size: 12, weight: .semibold)).frame(width: lgs(76), alignment: .leading)
                    ForEach(Array(r.path.enumerated()), id: \.offset) { j, s in
                        if j > 0 { Text("→ \(r.scores[j - 1])").font(.lg(size: 11).monospacedDigit()).foregroundColor(Palette.secondary).lgHelp("Score of this step, from 0 to 100: how well one landscape leads to the next.") }
                        Dots(scape: s).lgHelp(names(s))
                    }
                    Spacer(minLength: 0)
                }
            }
            if gen.routes.isEmpty {
                Text("An energy build, an arc and a breakdown, through the best-scoring transitions").font(.lg(size: 11)).foregroundColor(Palette.secondary)
            }
        }
    }

    private func names(_ s: Landscape) -> String {
        s.parts.enumerated().compactMap { t, p in p.map { "\(session.mix[t].title): \($0.name)" } }.joined(separator: "\n")
    }

    private func item(_ i: LandscapeGenerator.Item) -> some View {
        HStack(spacing: 10) {
            Text("\(i.score)").font(.lg(size: 14, weight: .semibold).monospacedDigit()).frame(width: lgs(30), alignment: .trailing)
                .lgHelp("Score from 0 to 100: how well these clips match each other.")
            Dots(scape: i.scape).lgHelp("Which tracks play: each little square is a track; gray means silent.")
            VStack(alignment: .leading, spacing: 1) {
                Text(i.scape.parts.compactMap { $0?.name }.joined(separator: " · ")).font(.lg(size: 12)).lineLimit(1)
                Text("\(i.kind.title) · \(i.why)").font(.lg(size: 10)).foregroundColor(Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { gen.launch(i) } label: { Text("Launch").barChip() }.buttonStyle(.plain).lgHelp("Launches this combination's clips at the same time.")
            Button { gen.save(i) } label: { Text("Save").barChip() }.buttonStyle(.plain).lgHelp("Saves this combination in LANDSCAPES, to come back to it.")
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

    /// Which tracks are playing, in their usual color.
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
