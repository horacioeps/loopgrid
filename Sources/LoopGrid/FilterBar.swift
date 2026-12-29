import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Above the grid: which clips are kept at hand (bars, intensity and part). The three add up.
struct FilterBar: View {
    @ObservedObject var session: SessionController

    var body: some View {
        let f = session.filter, n = session.barsCounts, parts = session.songSections
        HStack(spacing: 6) {
            Text("Filters").foregroundColor(Palette.secondary).fixedSize()
                .lgHelp("Filters: choose which clips to keep at hand and the rest are dimmed. They add up: 2 bars + soft leaves the ones that meet both. Clicking a dimmed clip still launches it.")
            if n.count > 1 {
                group("Bars", "Filter by bars: how long the loop lasts. The other clips are dimmed, and scenes, parts and AUTO use only the ones that remain.", key: "bars.next",
                      items: [("All", nil)] + n.keys.sorted().map { ("\($0)", Optional($0)) }, \.bars) { b in
                    b.map { "Only the clips of \($0) \($0 == 1 ? "bar" : "bars"): there are \(n[$0] ?? 0)." } ?? "No filter: all clips, however long they are."
                }
            }
            group("Intensity", "Filter by intensity: how loud and full the clip sounds, compared with the others in its column. A third of each column is soft, another medium and another loud.", key: "level.next",
                  items: [("All", nil)] + GridFilter.Level.allCases.map { (Self.title($0), Optional($0)) }, \.level) { l in
                switch l {
                case nil: return "No filter: from the softest to the loudest."
                case .soft: return "Only the softest of each column: to start or to wind down."
                case .medium: return "Only the middle of each column."
                case .loud: return "Only the loudest and fullest of each column: to build up."
                }
            }
            if parts.count > 1 {
                group("Part", "Filter by part: which section of the song the clip comes from. Clips that aren't from the song, like library ones, are dimmed.", key: "part.next",
                      items: [("All", nil)] + parts.map { (EnglishNames.part($0).prefix(1).uppercased() + EnglishNames.part($0).dropFirst(), Optional($0)) }, \.part) { p in
                    p.map { "Only the clips that come from the “\(EnglishNames.part($0))” part." } ?? "No filter: from any part of the song."
                }
            }
            if let pass = session.filterPass() {
                Text(pass.isEmpty ? "no clip meets everything" : "\(pass.count) \(pass.count == 1 ? "clip" : "clips")")
                    .foregroundColor(pass.isEmpty ? Palette.failed : Palette.secondary).fixedSize()
                    .lgHelp("How many clips pass the filters.")
                Button { session.filterWanted = GridFilter() } label: {
                    HStack(spacing: 4) { Text("Clear"); KeyHint(.ui("filter.clear")) }.barChip()
                }
                .buttonStyle(.plain)
                .lgHelp("Clears all filters.")
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .lgHelpArea("The filters: which clips to keep at hand by bars, intensity and part of the song.")
        .lgManual("filtro")
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(24))
    }

    static func title(_ l: GridFilter.Level) -> String {
        switch l {
        case .soft: return "Soft"
        case .medium: return "Medium"
        case .loud: return "Loud"
        }
    }

    private func group<T: Hashable>(_ name: String, _ about: String, key: String, items: [(String, T?)], _ path: WritableKeyPath<GridFilter, T?>,
                                    help: @escaping (T?) -> String) -> some View {
        HStack(spacing: 5) {
            Text(name).foregroundColor(Palette.secondary).fixedSize().lgHelp(about)
            SegmentedLG(items: items, selection: Binding(get: { session.filter[keyPath: path] }, set: { session.filterWanted[keyPath: path] = $0 }), size: 11, help: help)
            KeyHint(.ui(key))
        }
        .padding(.trailing, 6)
    }
}
