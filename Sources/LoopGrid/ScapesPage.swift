import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// LANDSCAPES page on the Mac (⌘4): the view shared with the iPad. The engine is right here:
/// commands go straight to the session.
struct ScapesPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var scapes: LandscapeRecorder

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScapesSwitch(ui: model.generateUI)
            ScapesContent(model: model, session: session, scapes: scapes, ui: model.generateUI)
                .id(model.deckIdentity)
        }
        .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
        .lgHelpArea("LANDSCAPES: the combinations of clips that have already played in this song. Click one and it plays again.")
    }
}

private struct ScapesContent: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var scapes: LandscapeRecorder
    @ObservedObject var ui: GenerateUI

    var body: some View {
        if ui.arrange { ArrangePage(model: model, session: session, arranger: session.arranger, scapes: scapes).lgManual("arreglo") } else if ui.on { GeneratePage(model: model, session: session, gen: session.generator, ui: ui).lgManual("generar") } else { played }
    }

    private var played: some View {
        LandscapesPage(scapes: scapes.remote, slots: RemoteAdapter.shortNames(RemoteAdapter.slots(session), title: model.deckTitle(model.deck) ?? ""), trackNames: session.mix.map(\.title),
                       metrics: .mac, ui: model.scapesUI) { RemoteAdapter.apply($0, to: session) }
            // The MORPHING crossfader, live from the engine.
            .environment(\.lgMorphLive) { [scapes] in scapes.travel.fader }
    }
}
