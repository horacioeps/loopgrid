import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// Encima de la parrilla: qué clips se tienen a mano (compases, intensidad y parte). Los tres se suman.
struct FilterBar: View {
    @ObservedObject var session: SessionController

    var body: some View {
        let f = session.filter, n = session.barsCounts, parts = session.songSections
        HStack(spacing: 6) {
            Text("Filtros").foregroundColor(Palette.secondary).fixedSize()
                .lgHelp("Filtros: elige qué clips quieres tener a mano y los demás se apagan. Se suman: 2 compases + suave deja los que cumplen las dos cosas. Un clic en un clip apagado lo lanza igual.")
            if n.count > 1 {
                group("Compases", "Filtro por compases: cuánto dura el loop. Los demás clips se apagan, y las escenas, las partes y AUTO usan solo los que quedan.", key: "bars.next",
                      items: [("Todos", nil)] + n.keys.sorted().map { ("\($0)", Optional($0)) }, \.bars) { b in
                    b.map { "Solo los clips de \($0) \($0 == 1 ? "compás" : "compases"): hay \(n[$0] ?? 0)." } ?? "Sin filtro: todos los clips, duren lo que duren."
                }
            }
            group("Intensidad", "Filtro por intensidad: lo fuerte y lleno que suena el clip, comparado con los de su columna. Un tercio de cada columna es suave, otro medio y otro fuerte.", key: "level.next",
                  items: [("Toda", nil)] + GridFilter.Level.allCases.map { (Self.title($0), Optional($0)) }, \.level) { l in
                switch l {
                case nil: return "Sin filtro: de lo más suave a lo más fuerte."
                case .soft: return "Solo lo más suave de cada columna: para empezar o para bajar."
                case .medium: return "Solo lo de en medio de cada columna."
                case .loud: return "Solo lo más fuerte y lleno de cada columna: para subir."
                }
            }
            if parts.count > 1 {
                group("Parte", "Filtro por parte: de qué trozo de la canción sale el clip. Los que no son de la canción, como los de librería, se apagan.", key: "part.next",
                      items: [("Todas", nil)] + parts.map { ($0.prefix(1).uppercased() + $0.dropFirst(), Optional($0)) }, \.part) { p in
                    p.map { "Solo los clips que salen de la parte «\($0)»." } ?? "Sin filtro: de cualquier parte de la canción."
                }
            }
            if let pass = session.filterPass() {
                Text(pass.isEmpty ? "ningún clip cumple todo" : "\(pass.count) \(pass.count == 1 ? "clip" : "clips")")
                    .foregroundColor(pass.isEmpty ? Palette.failed : Palette.secondary).fixedSize()
                    .lgHelp("Cuántos clips pasan los filtros.")
                Button { session.filterWanted = GridFilter() } label: {
                    HStack(spacing: 4) { Text("Quitar"); KeyHint(.ui("filter.clear")) }.barChip()
                }
                .buttonStyle(.plain)
                .lgHelp("Quita todos los filtros.")
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .lgHelpArea("Los filtros: qué clips tener a mano por compases, intensidad y parte de la canción.")
        .lgManual("filtro")
        .font(.lg(size: 11, weight: .semibold))
        .frame(height: lgs(24))
    }

    static func title(_ l: GridFilter.Level) -> String {
        switch l {
        case .soft: return "Suave"
        case .medium: return "Media"
        case .loud: return "Fuerte"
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
