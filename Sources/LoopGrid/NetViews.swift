import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// The net: each song in a corner, all joined to all, and a dot to drag. Where the
/// dot is is what plays: on a letter, only that song; on a line, its two; inside, all three.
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
        .lgHelp("The net: drag the dot. On a letter only that song plays; on a line, the two it joins; inside a triangle, all three. Green: what's playing.")
    }
}

/// What is controlled on a C or D deck without having to go to it.
struct ExtraDeckRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pair: DeckPair
    let deck: Int
    let extra: DeckPair.Extra

    var body: some View {
        HStack(spacing: 8) {
            Text(DeckPair.letters[deck]).font(.lg(size: 12, weight: .heavy))
            SegmentedLG(items: DeckPair.Extra.Role.allCases.map { ($0.title, $0) }, selection: Binding(get: { extra.role }, set: { pair.setRole(deck, $0) }), size: 11) {
                $0 == .background ? "Background: plays underneath the others, with its own volume. The crossfader doesn't affect it."
                    : "In the net: shares the mix with the other songs. The net is shown instead of the crossfader."
            }
            KeyHint(.ui(deck == 2 ? "net.role.c" : "net.role.d"))
            if extra.role == .background {
                Slider(value: Binding(get: { extra.levelDb }, set: { pair.setLevel(deck, db: $0) }), in: -40...6)
                    .controlSize(.mini).frame(width: lgs(110))
                    .lgHelp("Background volume of this song: \(String(format: "%.0f", extra.levelDb)) dB.")
                Button { pair.setAssist(deck, !extra.assist) } label: { Text("Comes in by itself: \(extra.assist ? "yes" : "no")").barChip(on: extra.assist) }
                    .buttonStyle(.plain)
                    .lgHelp("It rises by itself when what you hear has no drums, and leaves within a bar when it does.")
            }
            Button { if !pair.setRhythmOnly(deck, !extra.rhythmOnly) { model.deckMessage = "That song has no drum tracks" } } label: {
                Text("Rhythm only: \(extra.rhythmOnly ? "yes" : "no")").barChip(on: extra.rhythmOnly)
            }
            .buttonStyle(.plain)
            .lgHelp("Leaves only this song's drums and percussion; the rest is silent.")
            Button { model.nextRhythm(deck) } label: {
                HStack(spacing: 4) { Text("▶ rhythm"); KeyHint(.ui(deck == 2 ? "net.rhythm.c" : "net.rhythm.d")) }.barChip()
            }
            .buttonStyle(.plain)
            .lgHelp("Launches a drum loop from this song, in time. Again: the next one.")
            Button { model.removeDeck(deck) } label: { Image(systemName: "xmark").font(.lg(size: 9, weight: .bold)).barChip() }
                .buttonStyle(.plain)
                .lgHelp("Removes the song from this deck.")
            Spacer(minLength: 0)
        }
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(26))
    }
}

/// REAL ↔ CLONE for the whole song. Only shows if some cell has clones.
struct VariantBar: View {
    @ObservedObject var session: SessionController

    var body: some View {
        let all = session.variantLabels
        if !all.isEmpty {
            // If it doesn't fit (laptop window), the short names.
            ViewThatFits(in: .horizontal) {
                row(all, title: VariantMark.title)
                row(all) { ["Casi igual": "Near", "Parecida": "Sim.", "Libre": "Free"][$0] ?? $0 }
            }
        }
    }

    private func row(_ all: [String], title: (String) -> String) -> some View {
        HStack(spacing: 6) {
            Text("Real or clone").foregroundColor(Palette.secondary).fixedSize()
                .lgHelp("Clips with a colored tag (drums and bass) have the song's real sound and three clones: copies played again by the computer. Here you change them all at once; on each clip's tag, only that one.")
            SegmentedLG(items: all.map { (title($0), Optional($0)) }, selection: Binding(get: { session.commonVariant }, set: { if let l = $0 { session.setVariants(l) } }),
                        size: 11, help: { VariantMark.help($0 ?? "") })
            KeyHint(.ui("var.all"))
        }
    }
}

/// The label of a cell with versions: what plays, and click to go to the next.
enum VariantMark {
    /// In the cell, short.
    static func short(_ label: String) -> String {
        ["Real": "REAL", "Casi igual": "NEAR CLONE", "Parecida": "SIM. CLONE", "Libre": "FREE CLONE"][label] ?? label.uppercased()
    }
    /// In full: to see which is the real one and which the clones. (Session file labels don't change.)
    static func title(_ label: String) -> String {
        EnglishNames.clone(label)
    }
    static func color(_ i: Int) -> Color {
        i == 0 ? Color(white: 0.85) : [Color(red: 0.45, green: 0.8, blue: 1), Color(red: 0.8, green: 0.65, blue: 1), Color(red: 1, green: 0.6, blue: 0.75)][min(i, 3) - 1]
    }
    static func help(_ label: String) -> String {
        switch label {
        case "Real": return "Real: the sound taken from the song, not cloned."
        case "Casi igual": return "Near clone: the same hits or notes, played again by the computer."
        case "Parecida": return "Similar clone: keeps the strong hits or notes and changes the rest."
        case "Libre": return "Free clone: a different rhythm or different notes, with the same feel and the same sounds."
        default: return label
        }
    }
}

/// In a clip's menu: what plays (the real one or which clone), each file's name and likeness.
struct ClonesView: View {
    @ObservedObject var session: SessionController
    @ObservedObject var cloner: Cloner
    @ObservedObject private var keys = KeyboardMap.shared
    let model: AppModel
    let id: SlotID

    /// What `imitate_loops.py` measured when cloning (`imitacion.json`, next to the clones).
    private struct Report: Decodable {
        struct Loop: Decodable {
            let file: String, match: Double, timbre: Double
            enum CodingKeys: String, CodingKey { case file, match = "ritmo o notas", timbre }
        }
        let loops: [Loop]
    }

    /// The clip has no clones yet: the button that makes them, or why it cannot be cloned.
    @ViewBuilder private var cloneRow: some View {
        let busy = cloner.working.contains(id)
        let why: String? = { if case .no(let w) = cloner.ability(id) { return w } else { return nil } }()
        Button { keys.perform(.ui("slot.clone"), model: model) } label: {
            HStack(spacing: 8) {
                KeyHint(.ui("slot.clone")).frame(minWidth: lgs(22), alignment: .leading)
                if busy { ProgressView().controlSize(.mini) }
                Text(busy ? "Cloning… (10 to 30 seconds)" : "Clone this clip").font(.lg(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).frame(height: lgs(22)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || why != nil)
        .opacity(why == nil ? 1 : 0.45)
        .lgHelp(ControlHelp.text("slot.clone"))
        if let text = why ?? cloner.problems[id] {
            Text(text).font(.lg(size: 10.5)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 34).padding(.trailing, 8)
        }
    }

    private static func measured(_ path: String) -> String? {
        let u = URL(fileURLWithPath: path), name = u.lastPathComponent.precomposedStringWithCanonicalMapping
        guard let d = try? Data(contentsOf: u.deletingLastPathComponent().appendingPathComponent("imitacion.json")),
              let l = (try? JSONDecoder().decode(Report.self, from: d))?.loops.first(where: { $0.file.precomposedStringWithCanonicalMapping == name }) else { return nil }
        return "\(name.contains("Bajo") ? "notes" : "rhythm") \(Int((l.match * 100).rounded()))% the same, sound \(Int((l.timbre * 100).rounded()))%"
    }

    var body: some View {
        let info = session.slot(id)
        VStack(alignment: .leading, spacing: 2) {
            if let now = info.variantIndex {
                HStack(spacing: 6) {
                    KeyHint(.ui("slot.variant")).frame(minWidth: lgs(22), alignment: .leading)
                    Text("Real or clone: now playing “\(VariantMark.title(info.variants[now].label))”").font(.lg(size: 12, weight: .semibold))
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
                    .lgHelp(VariantMark.help(v.label) + " Click: play this one.")
                }
            } else if info.status != .empty {
                cloneRow
            } else {
                Text("").font(.lg(size: 12)).foregroundColor(Palette.secondary)
                    .padding(.horizontal, 6).frame(height: lgs(22))
                    .lgHelp("A clone is a copy played again by the computer. For now only the drums and bass of some songs have them.")
            }
        }
        .lgManual("clones")
    }
}
