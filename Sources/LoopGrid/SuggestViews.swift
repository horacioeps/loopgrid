import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// "What next?" on the Mac: a button in the top bar opens or closes a strip with the
/// cards under the mixer. What is open is remembered between launches.
enum SuggestSetup {
    /// The Mac's similarity library: read from disk and brought up to date at leisure.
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
                Text("What next?")
            }
            .font(.lg(size: 11, weight: .semibold))
        }
        .buttonStyle(BarButtonStyle(on: open))
        .keyHintBelow(.suggest)
        .lgHelp("What next?: suggests two or three ideas to go on from what's playing (P).")
    }
}

struct SuggestStrip: View {
    @ObservedObject var suggest: Suggester
    let session: SessionController
    @AppStorage("suggestPanel") private var open = false
    /// For windowless captures (`ui-snapshot --suggest`).
    static var forceOpen = false

    var body: some View {
        if open || Self.forceOpen {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("What next?").font(.lg(size: 12, weight: .semibold))
                    Text(suggest.note).foregroundColor(Palette.secondary)
                }
                // Each card with its key (⌥9 ⌥O ⌥L) and ⌥. for other paths.
                SuggestCards(suggestions: suggest.remote, horizontal: true, font: 12,
                             badge: { AnyView(KeyHint($0 < 0 ? .moreCards : .card($0))) }) { RemoteAdapter.apply($0, to: session) }
                    .frame(height: lgs(124))
            }
        }
    }
}
