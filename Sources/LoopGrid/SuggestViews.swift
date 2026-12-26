import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// «¿Y ahora?» en el Mac: un botón en la barra de arriba abre o cierra una tira con las
/// tarjetas bajo el mezclador. Lo abierto se recuerda entre arranques.
enum SuggestSetup {
    /// La librería de parecidos del Mac: se lee del disco y se pone al día sin prisa.
    static func attach(_ session: SessionController) {
        let library = SampleLibrary.standard()
        session.suggest.library = library
        library.start(workers: 1)
    }
}

struct SuggestToggle: View {
    @AppStorage("suggestPanel") private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: open ? "lightbulb.fill" : "lightbulb")
                Text("¿Y ahora?")
            }
            .font(.lg(size: 11, weight: .semibold))
        }
        .buttonStyle(BarButtonStyle(on: open))
        .keyHintBelow(.suggest)
        .lgHelp("¿Y ahora?: propone dos o tres ideas para seguir desde lo que suena (P).")
    }
}

struct SuggestStrip: View {
    @ObservedObject var suggest: Suggester
    let session: SessionController
    @AppStorage("suggestPanel") private var open = false
    /// Para las capturas sin ventana (`ui-snapshot --suggest`).
    static var forceOpen = false

    var body: some View {
        if open || Self.forceOpen {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("¿Y ahora?").font(.lg(size: 12, weight: .semibold))
                    Text(suggest.note).foregroundColor(Palette.secondary)
                }
                // Cada tarjeta con su tecla (⌥9 ⌥O ⌥L) y ⌥. para otros caminos.
                SuggestCards(suggestions: suggest.remote, horizontal: true, font: 12,
                             badge: { AnyView(KeyHint($0 < 0 ? .moreCards : .card($0))) }) { RemoteAdapter.apply($0, to: session) }
                    .frame(height: lgs(124))
            }
        }
    }
}
