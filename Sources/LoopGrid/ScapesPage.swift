import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Página PAISAJES del Mac (⌘4): la vista compartida con el iPad. El motor está aquí mismo: las
/// órdenes van directas a la sesión.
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
        .lgHelpArea("PAISAJES: las combinaciones de clips que ya han sonado en esta canción. Clic en una y vuelve a sonar.")
    }
}

private struct ScapesContent: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var scapes: LandscapeRecorder
    @ObservedObject var ui: GenerateUI

    var body: some View {
        if ui.on { GeneratePage(model: model, session: session, gen: session.generator, ui: ui).lgManual("generar") } else { played }
    }

    private var played: some View {
        LandscapesPage(scapes: scapes.remote, slots: RemoteAdapter.shortNames(RemoteAdapter.slots(session), title: model.deckTitle(model.deck) ?? ""), trackNames: session.mix.map(\.name),
                       metrics: .mac, ui: model.scapesUI) { RemoteAdapter.apply($0, to: session) }
            // El crossfader de MORPHING, en directo desde el motor.
            .environment(\.lgMorphLive) { [scapes] in scapes.travel.fader }
    }
}
