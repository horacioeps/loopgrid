import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// «¿Y ahora?» en el iPad y el iPhone: una bombilla en la barra de arriba abre una ventana
/// flotante con las tarjetas. Las calcula quien suena: el Mac en Mando, el iPad en Autónomo.
struct SuggestButton: View {
    @ObservedObject var model: PadModel
    var compact = false
    @State private var open = false

    var body: some View {
        if model.state?.suggestions != nil {
            Button { open = true } label: {
                Image(systemName: open ? "lightbulb.fill" : "lightbulb")
                    .font(.lgIcon(size: compact ? 15 : 18, weight: .semibold))
                    .frame(width: compact ? 36 : 48, height: compact ? 30 : 40)
                    .background(open ? PadColor.queued : PadColor.panel)
                    .foregroundColor(open ? .black : PadColor.text)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .top) {
                SuggestPopover(model: model, compact: compact)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }
}

struct SuggestPopover: View {
    @ObservedObject var model: PadModel
    let compact: Bool

    var body: some View {
        let s = model.state?.suggestions ?? RemoteSuggestions(cards: [], note: "")
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("¿Y ahora?").font(.lg(size: compact ? 15 : 18, weight: .bold))
                Spacer()
                Text(s.note).font(.lg(size: compact ? 11 : 12)).foregroundColor(PadColor.secondary).lgFit()
            }
            ScrollView {
                SuggestCards(suggestions: s, horizontal: false, font: compact ? 12 : 15) { model.send($0) }
            }
        }
        .padding(compact ? 10 : 14)
        .frame(width: compact ? 360 : 460)
        .frame(maxHeight: compact ? 320 : 640)
        .background(PadColor.background)
        .foregroundColor(PadColor.text)
    }
}

/// Modo Autónomo: el índice de parecidos se hace en el iPad, solo con lo copiado del Mac, y se
/// pone al día (solo lo nuevo) cada vez que se abre una sesión.
enum SuggestLocal {
    static func attach(_ session: SessionController) {
        let library = session.suggest.library
            ?? SampleLibrary(indexURL: SampleIndex.defaultURL, sessionDirs: [LocalStore.sessionsDir], folders: [])
        if session.suggest.library == nil { session.suggest.library = library }
        library.start(workers: 1)
    }
}
