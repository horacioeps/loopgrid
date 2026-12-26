import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI
import UniformTypeIdentifiers

/// Paleta: neutros que siguen el modo claro u oscuro del Mac, verde para lo que suena y ámbar para lo que espera.
enum Palette {
    static let background = Color.lgShade(0.11)
    static let panel = Color.lgShade(0.15)
    static let emptySlot = Color.lgShade(0.18)
    static let clip = Color.lgShade(0.29)
    static let clipHover = Color.lgShade(0.34)
    static let text = Color.lg(light: Color(white: 0.1), dark: Color(white: 0.92))
    static let secondary = Color.lg(light: Color(white: 0.4), dark: Color(white: 0.58))
    static let playing = Color(red: 0.38, green: 0.78, blue: 0.42)
    static let queued = Color(red: 0.95, green: 0.68, blue: 0.25)
    static let failed = Color(red: 0.85, green: 0.35, blue: 0.32)
    static let mute = Color(red: 0.95, green: 0.68, blue: 0.25)
    static let solo = Color(red: 0.36, green: 0.62, blue: 0.95)
}

/// Tamaño mínimo de una casilla. La ventana se puede agrandar: las casillas crecen a partes
/// iguales (las pilas de SwiftUI reparten el espacio entre hermanos igual de flexibles),
/// y las columnas del mezclador crecen igual que las de la parrilla.
/// El ancho no crece con la letra (en un portátil, 8 columnas ya llenan la pantalla: los nombres
/// largos se cortan); el alto sí, para que quepan las dos líneas.
let cellWidth: CGFloat = 112
var cellHeight: CGFloat { max(40, (20 * CGFloat(LGTextScale.shared.factor) + 14).rounded()) }
let gap: CGFloat = 3

/// Medida de un control a la escala de la letra (A− / A+, ⌘− / ⌘+): botones, campos y casillas
/// fijas crecen con su texto. `LGTextScale` es `@Observable`: quien lo lee en `body` se redibuja solo.
func lgs(_ v: CGFloat) -> CGFloat { (v * CGFloat(LGTextScale.shared.factor)).rounded() }

extension View {
    /// Casilla flexible: como mínimo `cellWidth` × `height`, y crece con la ventana.
    func cellFrame(height: CGFloat? = cellHeight) -> some View {
        frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity,
              minHeight: height, idealHeight: height, maxHeight: height == nil ? nil : .infinity)
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared

    init(model: AppModel) {
        self.model = model
        session = model.session
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Una fila si cabe; con la letra grande, dos (y la ventana no se sale de la pantalla).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) {
                    topLeft
                    TopBar(session: session, live: session.live, audioError: model.audioError)
                    topRight
                }
                VStack(alignment: .leading, spacing: lgs(8)) {
                    HStack(alignment: .top, spacing: 14) {
                        topLeft
                        Spacer(minLength: 0)
                        topRight
                    }
                    TopBar(session: session, live: session.live, audioError: model.audioError)
                }
                // Ventana estrecha: tres filas, sin que nada se monte encima de nada.
                VStack(alignment: .leading, spacing: lgs(8)) {
                    HStack(alignment: .top, spacing: 14) { SessionMenu(model: model).lgManual("sesiones"); PageSwitch(model: model).lgManual("paginas"); Spacer(minLength: 0) }
                    HStack(alignment: .top, spacing: 14) { SliceArmBar(model: model).lgManual("trocear"); Spacer(minLength: 0); topRight }
                    TopBar(session: session, live: session.live, audioError: model.audioError)
                }
            }
            // Qué canción se maneja: en CLIPS, debajo del mezclador; en las demás páginas, aquí arriba.
            if model.page != .clips, !model.page.isInfo {
                DeckBar(model: model, pair: model.deckPair, link: false).lgManual("platos")
            }
            if model.page == .news {
                NewsPage(news: model.news, version: MacAboutView.version + (AppInfo.built.map { " · compilada el \($0)" } ?? ""))
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
                    .lgManual("novedades")
            } else if model.page == .wiring {
                WiringPage(wiring: model.wiring).lgManual("conexiones")
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else if model.page == .manual {
                ManualPage(model: model, ui: model.manual).lgManual("ayuda")
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else if model.page == .scratch {
                ScratchPage(model: model).id(model.deckIdentity)
                    .lgHelpArea("SCRATCH: un clip que ya suena, movido como un disco. Arriba eliges la pista; en la onda grande, arrastras.")
                    .lgManual("scratch")
            } else if model.page == .scapes {
                let s = model.visibleSession
                ScapesPage(model: model, session: s, scapes: s.scapes).lgManual("paisajes")
                SuggestStrip(suggest: s.suggest, session: s).lgManual("y-ahora")
            } else if model.page == .pads {
                // Mismo hueco que la parrilla y el mezclador: la ventana no salta al cambiar.
                MacPadsPage(model: model, session: model.visibleSession).id(model.deckIdentity).lgManual("pads")
            } else {
                // DOS PLATOS: la parrilla y el mezclador son los del plato a la vista (A o B).
                let grid = model.visibleSession
                if !model.selection.isEmpty || model.selection.active || keys.panel == .select {
                    SelectionBar(model: model, session: grid).lgManual("selec")
                }
                AutoBar(auto: grid.auto, live: grid.live)
                    .contentShape(Rectangle())
                    .lgHelpArea("La fila de AUTO: LoopGrid toca solo la canción y tú lo guías con estos botones.")
                    .lgManual("auto")
                SongBar(model: model, session: grid)
                FilterBar(session: grid)
                HStack(alignment: .top, spacing: gap) {
                    ForEach(0..<SessionController.tracks, id: \.self) { t in
                        TrackColumn(model: model, session: grid, track: t, selectedScene: model.selection.scenes[t]).lgManual("clips")
                    }
                    SceneColumn(session: grid).lgManual("escenas")
                }
                .overlay {
                    // Otro plato a la vista: un marco, para no confundirlo con el A.
                    if model.deck > 0 {
                        RoundedRectangle(cornerRadius: 4).stroke(Palette.queued, lineWidth: 2).padding(-4).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    // «Cambiar por uno distinto»: qué se ha puesto o por qué no.
                    if let text = grid.dupes.notice {
                        Text(text).font(.lg(size: 12, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.background.opacity(0.95)))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.queued, lineWidth: 1))
                            .padding(.bottom, 8).allowsHitTesting(false)
                    }
                }
                MixerRow(session: grid, live: grid.live).lgManual("mezclador")
                DeckBar(model: model, pair: model.deckPair).lgManual("platos")
                SuggestStrip(suggest: grid.suggest, session: grid).lgManual("y-ahora")
            }
        }
        .padding(12)
        .background(Palette.background)
        .overlay(alignment: .bottom) { VoiceStrip(voice: model.voice) }
        // Efectos, tono, cuantizar y sesión salen encima, con sus teclas (ver `PanelLayer`).
        .overlayPreferenceValue(LGAnchorKey.self) { anchors in PanelLayer(model: model, anchors: anchors) }
        // Lo que no tenga su apartado lleva al principio.
        .lgManual("ventana")
        .navigationTitle(model.title)
        .foregroundColor(Palette.text)
        .font(.lg(size: 11))
    }

    @ViewBuilder private var topLeft: some View {
        SessionMenu(model: model).lgManual("sesiones")
        PageSwitch(model: model).lgManual("paginas")
        SliceArmBar(model: model).lgManual("trocear") // ARMAR un clip y TROCEAR (⌘T): sus trozos a los pads
    }

    @ViewBuilder private var topRight: some View {
        SuggestToggle().lgManual("y-ahora")
        VoiceButton(voice: model.voice).lgManual("voz")
        ShareButton(model: model).lgManual("compartir")
        TabletButton(tablet: model.tablet).lgManual("tableta")
        TextSizeControl().lgManual("ajustes")
        KeyHintsToggle().lgManual("teclado")
        HelpToggle().lgManual("ayuda")
        PhonesButton(model: model, session: model.visibleSession).lgManual("auriculares")
        SettingsButton(model: model).lgManual("ajustes")
        MacAboutButton().lgManual("novedades")
    }
}

/// PADS del plato elegido: mira esa sesión (sus pads, su patrón, su tono).
struct MacPadsPage: View {
    let model: AppModel
    @ObservedObject var session: SessionController

    var body: some View {
        DrumsPage(player: model.player, drums: RemoteAdapter.drums(session), tonic: session.key.tonic,
                  minor: session.key.mode == .minor, live: model.padsLive, metrics: .mac)
            .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            .lgHelpArea("PADS: a la izquierda, 16 pads para tocar la batería; a la derecha, los controles y el patrón que grabas.")
    }
}

/// A− / A+: el tamaño de la letra de toda la ventana (del 80 % al 200 %; también ⌘− / ⌘+ y ⌘0).
struct TextSizeControl: View {
    private var scale: LGTextScale { LGTextScale.shared }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Button { scale.change(by: -1) } label: { Text("A−").font(.lg(size: 10, weight: .bold)) }
                .buttonStyle(BarButtonStyle())
                .disabled(scale.user <= LGTextScale.range.lowerBound)
                .lgHelp("Letra más pequeña (⌘−)")
                .keyHintBelow(.textSmaller)
            Text(scale.percentText)
                .font(.lg(size: 10).monospacedDigit())
                .foregroundColor(Palette.secondary)
                .fixedSize()
                .barRow()
                .onTapGesture(count: 2) { scale.set(1) }
                .lgHelp("Tamaño de la letra (doble clic o ⌘0: 100 %)")
            Button { scale.change(by: 1) } label: { Text("A+").font(.lg(size: 13, weight: .bold)) }
                .buttonStyle(BarButtonStyle())
                .disabled(scale.user >= LGTextScale.range.upperBound)
                .lgHelp("Letra más grande (⌘+)")
                .keyHintBelow(.textBigger)
        }
    }
}

// MARK: - Barra superior

/// Como un Picker segmentado, pero con la letra a escala (los de AppKit no crecen con A+).
struct SegmentedLG<T: Hashable>: View {
    let items: [(String, T)]
    @Binding var selection: T
    var size: CGFloat = 12
    /// Qué es cada opción (globo de ayuda).
    var help: (T) -> String = { _ in "" }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let (title, tag) = items[i]
                Button { selection = tag } label: {
                    Text(title)
                        .font(.lg(size: size, weight: selection == tag ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, lgs(10))
                        .frame(height: lgs(22))
                        .background(RoundedRectangle(cornerRadius: 5).fill(selection == tag ? Palette.clip : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp(help(tag))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
    }
}

/// CLIPS (parrilla y mezclador), PADS (finger drumming), SCRATCH, PAISAJES, NOVEDADES, CONEXIONES y MANUAL. ⌘1 a ⌘7.
struct PageSwitch: View {
    @ObservedObject var model: AppModel

    var body: some View {
        picker
            .keyHintsBelow([.page(-1), .page(1)])
    }

    private var picker: some View {
        SegmentedLG(items: [("CLIPS", .clips), ("PADS", .pads), ("SCRATCH", .scratch), ("PAISAJES", .scapes), ("NOVEDADES", .news), ("CONEXIONES", .wiring), ("MANUAL", .manual)],
                    selection: Binding(get: { model.page }, set: { $0 == .manual ? model.openManual() : (model.page = $0) }), help: ControlHelp.page)
        .background {
            Button("") { model.page = .clips }.keyboardShortcut("1").hidden()
            Button("") { model.page = .pads }.keyboardShortcut("2").hidden()
            Button("") { model.page = .scratch }.keyboardShortcut("3").hidden()
            Button("") { model.page = .scapes }.keyboardShortcut("4").hidden()
            Button("") { model.page = .news }.keyboardShortcut("5").hidden()
            Button("") { model.page = .wiring }.keyboardShortcut("6").hidden()
            Button("") { model.openManual() }.keyboardShortcut("7").hidden()
        }
    }
}

/// El nombre de la sesión, arriba a la izquierda: abre el panel de sesión (`SessionPanel`).
struct SessionMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button { KeyboardMap.shared.toggle(.session, model: model) } label: {
            HStack(spacing: 4) {
                Text(model.title).font(.lg(size: 13, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.lg(size: 9, weight: .semibold))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .lgHelp("Sesión: nueva, abrir, guardar y las guardadas en ~/Music/LoopGrid/Sesiones (también ⌘N, ⌘O, ⌘S)")
        .onAppear { model.refreshSessions() }
        .panelAnchor(.session)
        .barItem { MenuKeyHint(text: "⌘S") }
    }
}

struct TopBar: View {
    @ObservedObject var session: SessionController
    let live: LiveState
    let audioError: String?
    @State private var bpmText = ""
    @FocusState private var bpmFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            HStack(alignment: .top, spacing: 4) {
                Button { session.play() } label: { Image(systemName: "play.fill").font(.lg(size: 13)) }
                    .buttonStyle(BarButtonStyle())
                    .lgHelp("Play: pone en marcha el compás. Lo que lances empieza a sonar (⏎)")
                    .keyHintBelow(.play)
                Button { AppModel.shared?.deckPair.stopBoth() ?? session.stopAll() } label: { Image(systemName: "stop.fill").font(.lg(size: 13)) }
                    .buttonStyle(BarButtonStyle())
                    .lgHelp("Para todas las pistas y el compás (espacio)")
                    .keyboardShortcut(.space, modifiers: [])
                    .keyHintBelow(.stopAll)
            }
            .lgManual("lanzar")

            HStack(alignment: .top, spacing: 4) {
                Text("BPM").foregroundColor(Palette.secondary).fixedSize().barRow()
                    .lgHelp("BPM: pulsaciones por minuto, lo rápido que va la música. Vale para las dos canciones.")
                TextField("", text: $bpmText)
                    .textFieldStyle(.plain)
                    .font(.lg(size: 12, weight: .medium).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: lgs(50), height: barHeight)
                    .background(Palette.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .focused($bpmFocused)
                    .onSubmit { commitBpm() }
                    .lgHelp("Tempo de la sesión, en pulsaciones por minuto. Escribe un número y ⏎: todos los clips se ajustan.")
                HStack(alignment: .top, spacing: 2) {
                    Button { session.setBpm(session.bpm.rounded(.up) - 1) } label: { Text("−").font(.lg(size: 13, weight: .semibold)) }
                        .buttonStyle(BarButtonStyle())
                        .lgHelp("Más lento: baja el tempo 1 BPM (tecla −)")
                        .keyHintBelow(.bpm(-1))
                    Button { session.setBpm(session.bpm.rounded(.down) + 1) } label: { Text("+").font(.lg(size: 13, weight: .semibold)) }
                        .buttonStyle(BarButtonStyle())
                        .lgHelp("Más rápido: sube el tempo 1 BPM (tecla +)")
                        .keyHintBelow(.bpm(1))
                }
            }
            .onAppear {
                bpmText = format(session.bpm)
                // macOS da el foco al primer campo de texto al abrir; aquí no lo queremos.
                DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
            .onChange(of: session.bpm) { _, v in bpmText = format(v) }
            .lgManual("tempo")

            HStack(alignment: .top, spacing: 4) {
                Text("Tono").foregroundColor(Palette.secondary).fixedSize().barRow()
                    .lgHelp("Tono: la nota en la que está la canción A. El de la B se elige en la barra de platos.")
                PanelButton(panel: .tonic, title: NoteName.pitchClass(session.key.tonic) + (session.scale == .natural ? "" : " · \(session.scale.title)"), weight: .semibold)
                    .lgHelp("Tono de la sesión: los clips se transponen para sonar en él. Clic: elegir la nota y la escala.")
                    .keyHintsBelow([.tonic(-1), .tonic(1)])
                SegmentedLG(items: [("mayor", Mode.major), ("menor", Mode.minor)],
                            selection: Binding(get: { session.key.mode },
                                               set: { session.setKey(MusicalKey(tonic: session.key.tonic, mode: $0)) }),
                            help: { $0 == .major ? "Tono mayor: suele sonar más alegre." : "Tono menor: suele sonar más oscuro o triste." })
                    .keyHintBelow(.mode)
            }
            .lgManual("tono")

            HStack(alignment: .top, spacing: 4) {
                Text("Cuantizar").foregroundColor(Palette.secondary).fixedSize().barRow()
                    .lgHelp("Cuantizar: lo que lanzas espera a este momento del compás para entrar a tiempo.")
                PanelButton(panel: .quantum, title: Self.quantumTitle(session.quantum))
                    .lgHelp("Cuantizar: a qué momento del compás espera lo que lanzas para entrar a tiempo.")
                    .keyHintBelow(.quantum)
            }
            .lgManual("cuantizar")

            Spacer()

            if let audioError {
                Text("sin audio: \(audioError)").foregroundColor(Palette.failed).barRow()
            }
            PositionLabel(live: live, playing: session.transportPlaying).barRow()
                .lgHelp("Por dónde va la música: compás, tiempo y semicorchea.")
            LoadLabel(live: live).barRow()
        }
        .buttonStyle(.borderless)
    }

    static func quantumTitle(_ q: Double) -> String {
        switch q {
        case 0: return "nada"
        case 1: return "1/4"
        case 2: return "1/2"
        case 4: return "1 compás"
        case 8: return "2 compases"
        default: return "\(q)"
        }
    }

    private func commitBpm() {
        if let v = Double(bpmText.replacingOccurrences(of: ",", with: ".")) { session.setBpm(v) }
        bpmText = format(session.bpm)
        bpmFocused = false
    }

    private func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v)
    }

}

/// Solo estas vistas pequeñas observan lo que cambia muchas veces por segundo.
struct PositionLabel: View {
    @ObservedObject var live: LiveState
    let playing: Bool

    var body: some View {
        let s = live.sixteenth
        Text("\(s / 16 + 1).\(s / 4 % 4 + 1).\(s % 4 + 1)")
            .font(.lg(size: 13, weight: .medium).monospacedDigit())
            .foregroundColor(playing ? Palette.text : Palette.secondary)
            .frame(width: lgs(70), alignment: .trailing)
    }
}

struct LoadLabel: View {
    @ObservedObject var live: LiveState

    var body: some View {
        Text("CPU \(live.loadPct)%")
            .font(.lg(size: 10).monospacedDigit())
            .foregroundColor(live.loadPct > 70 ? Palette.failed : Palette.secondary)
            .frame(width: lgs(58), alignment: .trailing)
            .lgHelp("Cuánto le cuesta al Mac el sonido. Si pasa del 70 % sale en rojo y puede haber cortes.")
    }
}

// MARK: - Parrilla

struct TrackColumn: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    let track: Int
    var selectedScene: Int? = nil
    @State private var editingName = false

    /// Con doble clic, clic derecho o desde el menú de un clip (↓ … N).
    private var renamingBinding: Binding<Bool> {
        Binding(get: { editingName || keys.renaming == track },
                set: { v in
                    editingName = v
                    if !v, keys.renaming == track { keys.renaming = nil }
                })
    }

    var body: some View {
        VStack(spacing: gap) {
            Text(session.mix[track].name)
                .font(.lg(size: 11, weight: .semibold))
                .frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity, minHeight: lgs(18), maxHeight: lgs(18))
                .background(Palette.panel)
                .onTapGesture(count: 2) { editingName = true }
                .lgHelp("Nombre de la pista. Debajo, sus clips" + (session.autoSort ? ", de menos a más intensidad: arriba lo suave, abajo lo fuerte." : ".") + " Doble clic: cambiar el nombre. Clic derecho: ordenar la columna.")
                .lgManual("orden")
                .contextMenu {
                    Button("Renombrar…") { editingName = true }
                    Button("Ordenar de suave (arriba) a intenso (abajo)") { session.sortByDensity(tracks: [track]) }
                }
                .popover(isPresented: renamingBinding) {
                    RenameField(name: session.mix[track].name) { session.renameTrack(track, $0); renamingBinding.wrappedValue = false }
                }
            SequenceStrip(session: session, track: track).lgManual("secuencias")
            let pass = session.filterPass()
            ForEach(0..<SessionController.scenes, id: \.self) { s in
                let id = SlotID(track: track, scene: s)
                SlotCell(model: CellModel(session: session, id: id, title: model.deckTitle(model.deck) ?? "", pass: pass), id: id, app: model, selected: selectedScene == s,
                         scale: LGTextScale.shared.factor, deck: model.deck)
                    .equatable()
            }
        }
    }
}

struct RenameField: View {
    @State var name: String
    let commit: (String) -> Void
    var body: some View {
        TextField("Nombre", text: $name).onSubmit { commit(name) }.frame(width: lgs(140)).padding(8)
    }
}

/// Lo que pinta una casilla. Equatable: solo se redibuja la casilla que cambia.
struct CellModel: Equatable {
    var status: SlotStatus
    var name: String
    var detail: String
    /// El análisis del clip: va en pequeño debajo de la ayuda.
    var tooltip: String?
    var playing: Bool
    var queued: Bool
    var kindOverride: SampleKind?
    var autoPitch: Bool
    var hasFile: Bool
    var wave: [UInt8]
    /// Armada para trocear en los pads, o troceada ahora en ellos.
    var armed = false
    var inPads = false
    /// Casi igual a otro clip de antes en la columna (≈).
    var nearDuplicate: NearDuplicates.Mark?
    /// Real o imitado: cuál suena y cuántas versiones hay.
    var variant: (index: Int, label: String)? { variantIndex.map { ($0, variantLabels[$0]) } }
    var variantIndex: Int?
    var variantLabels: [String] = []
    /// Largo en tiempos, para la barra de avance; y dicho en compases y segundos.
    var beats = 0.0
    var length: String?
    /// Apagada por los filtros.
    var filtered = false
    /// Se escucha suelto en los auriculares.
    var listening = false

    init(session: SessionController, id: SlotID, title: String = "", pass: Set<SlotID>? = nil) {
        let info = session.slot(id)
        nearDuplicate = info.status == .ready ? session.dupes.mark(id) : nil
        armed = session.drums.armed == id
        inPads = session.drums.sliceSource == id
        status = info.status
        filtered = info.status == .ready && !(pass?.contains(id) ?? true)
        listening = session.phonesSlot == id
        variantIndex = info.variantIndex
        variantLabels = info.variants.count > 1 ? info.variants.map(\.label) : []
        name = SlotInfo.shortName(info.name, title: title)
        kindOverride = info.kindOverride
        autoPitch = info.autoPitch
        hasFile = info.path != nil
        wave = info.wave ?? []
        playing = session.playingSlot[id.track] == id.scene
        queued = session.queuedSlot[id.track] == id.scene
        detail = info.detail
        if info.degree != 0 { detail = "\(info.degree > 0 ? "+" : "−")\(abs(info.degree))º · " + detail }
        if info.status == .ready, let p = info.homePath, let part = SongStructure.section(path: p) { detail += " · " + part }
        tooltip = nil
        if info.status == .ready, let n = session.lengthBeats(id) {
            beats = n
            let s = String(format: "%.1f s a %.5g BPM", n * 60 / session.bpm, session.bpm).replacingOccurrences(of: ".", with: ",")
            let bars = n / 4
            let whole = info.plan?.kind == .loop
            let compases = bars == bars.rounded() ? " (\(Int(bars)) \(bars == 1 ? "compás" : "compases"))" : ""
            length = whole ? "Dura \(Int(n)) tiempos\(compases), \(s)" : "Dura \(s)"
        }
        if let plan = info.plan, let a = info.analysis {
            // Breve: lo demás está en «Copiar análisis (JSON)» y en «Mostrar en el Finder».
            let kind = [plan.kind == .loop ? "Loop" : "One-shot",
                        a.tempo.map { String(format: "%.1f BPM", $0.bpm).replacingOccurrences(of: ".", with: ",") + ($0.beats.map { ", \($0) tiempos" } ?? "") },
                        a.key.map { "tono \($0.key.short)" } ?? a.pitch.map { "nota \($0.note)" }]
            let density = a.notesPerBeat.map { "\n" + String(format: "Intensidad: nivel %.1f LUFS y %.1f notas por tiempo", a.loudness ?? -99, $0).replacingOccurrences(of: ".", with: ",") } ?? ""
            let real = info.variantIndex.map { ($0 == 0 ? "\nReal o clon: suena el real; clones, " + info.variants.dropFirst().map { "«\(VariantMark.title($0.label))»" }.joined(separator: ", ") : "\nReal o clon: suena «\(VariantMark.title(info.variants[$0].label))»; el real es «\(SlotInfo.shortName((info.variants[0].path as NSString).lastPathComponent, title: title))»") } ?? "\nReal o clon: el sonido real; este clip no tiene clones"
            let duration = length.map { "\n" + $0 } ?? ""
            tooltip = kind.compactMap { $0 }.joined(separator: " · ") + duration + "\nAjuste: \(plan.pitchReason)" + density + real
            if info.provisional {
                tooltip? += "\nAún se está preparando: suena el original, a tempo pero sin cambiar de tono."
            }
        }
    }
}

extension CellModel {
    /// Qué es la casilla y qué hace el clic.
    var helpText: String {
        switch status {
        case .empty: return "Casilla vacía. Clic: elegir un audio. También puedes arrastrar uno desde el Finder."
        case .loading: return "«\(name)» se está cargando."
        case .failed: return "No se ha podido cargar «\(name)». Clic: elegir otro audio."
        case .ready:
            return "«\(name)»" + (playing ? ", sonando." : ".") + " Clic: lanzarlo a compás; sustituye al que suene en su columna. Clic derecho: más opciones." + (filtered ? " Apagado por los filtros." : "")
        }
    }
}

struct SlotCell: View, Equatable {
    let model: CellModel
    let id: SlotID
    let app: AppModel
    var selected = false
    /// La escala de la letra: con ella en ==, la casilla se redibuja al cambiarla.
    var scale = LGTextScale.shared.factor
    /// El plato a la vista: con él en ==, al cambiar de plato la casilla se redibuja (y sus clics van al otro).
    var deck = 0
    @State private var hover = false
    @State private var dropTarget = false

    static func == (a: SlotCell, b: SlotCell) -> Bool {
        a.model == b.model && a.id == b.id && a.selected == b.selected && a.scale == b.scale && a.deck == b.deck
    }

    @ViewBuilder private var progress: some View {
        if model.status == .ready, model.beats > 0 {
            ClipProgressBar(session: app.visibleSession, id: id, beats: model.beats, playing: model.playing, queued: model.queued)
                .padding(.top, 3).contentShape(Rectangle()) // es fina: más sitio para el ratón
                .lgHelp(ClipProgressBar.help(playing: model.playing, queued: model.queued), more: model.length)
                .lgManual("avance")
        }
    }

    /// La casilla pintada; en `body`, lo que hace con el ratón.
    private var face: some View {
        let session = app.visibleSession
        return HStack(spacing: 6) {
            if model.status == .ready {
                Image(systemName: "play.fill")
                    .font(.lg(size: 8))
                    .foregroundColor(model.playing ? Color.black.opacity(0.7) : Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.status == .empty ? "" : model.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Group {
                    if model.playing || model.queued {
                        ClipCountText(session: session, live: session.live, id: id, detail: model.detail)
                    } else {
                        Text(model.detail)
                    }
                }
                .font(.lg(size: 9).monospacedDigit())
                .foregroundColor(model.playing ? Color.black.opacity(0.65) : Palette.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .cellFrame()
        .foregroundColor(model.playing ? .black : Palette.text)
        .background(ZStack {
            background
            WaveShape(peaks: model.wave)
                .fill(model.playing ? Color.black.opacity(0.16) : Color.lgVeil(0.09))
                .padding(.vertical, 3)
        })
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(model.queued ? Palette.queued : (dropTarget ? Palette.text : .clear), lineWidth: 1.5)
        )
        .overlay { if selected { SelectedMark() } }
        .overlay(alignment: .bottom) { progress }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(SliceArmMark(armed: model.armed, inPads: model.inPads, cornerRadius: 3, compact: true))
        // Por encima de la barra de avance.
        .overlay(alignment: .bottomTrailing) { KeyHint(.clip(track: id.track, scene: id.scene)).padding(2).padding(.bottom, lgs(4)) }
    }

    var body: some View {
        let session = app.visibleSession
        face
        // Para el «menú de un clip» del teclado: sale pegado a la casilla.
        .lgAnchor("slot.\(id.track).\(id.scene)")
        .overlay(alignment: .topTrailing) {
            if let m = model.nearDuplicate {
                Text("≈").font(.lg(size: 10, weight: .bold)).foregroundColor(.black)
                    .padding(.horizontal, 3).background(RoundedRectangle(cornerRadius: 2).fill(Palette.queued)).padding(2)
                    .lgHelp("Casi igual a la escena \(m.of + 1) (\(m.pct) %): clic derecho → Cambiar por uno distinto")
                    .lgManual("parecidos")
            }
        }
        .overlay(alignment: .topTrailing) {
            // Real ↔ imitado: su propio clic, que no lanza el clip.
            if let v = model.variant {
                Button { app.visibleSession.cycleVariant(id) } label: {
                    Text(VariantMark.short(v.label)).font(.lg(size: 8, weight: .heavy)).foregroundColor(.black)
                        .padding(.horizontal, 4).frame(height: lgs(14))
                        .background(RoundedRectangle(cornerRadius: 3).fill(VariantMark.color(v.index)))
                        .padding(EdgeInsets(top: 2, leading: 8, bottom: 6, trailing: model.nearDuplicate == nil ? 2 : 18))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp("Suena: " + VariantMark.help(v.label) + " Clic: pasar al siguiente, sin perder el compás. Clic derecho en el clip: elegir cuál.")
                .lgManual("clones")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Escucharlo antes de lanzarlo: solo con el ratón encima, o mientras suena en ellos.
            if model.status == .ready, hover || model.listening {
                Button { app.toggleListen(id) } label: {
                    Image(systemName: "headphones").font(.lg(size: 9, weight: .bold))
                        .foregroundColor(model.listening ? .black : Palette.text)
                        .frame(width: lgs(20), height: lgs(15))
                        .background(RoundedRectangle(cornerRadius: 3).fill(model.listening ? PhonesMark.color : Palette.background.opacity(0.85)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, lgs(24)).padding(.bottom, lgs(6))
                .accessibilityLabel("Escuchar en los auriculares")
                .lgHelp(ControlHelp.text("slot.listen"))
                .lgManual("auriculares")
            }
        }
        .opacity(model.filtered && !model.listening && !model.playing && !model.queued ? 0.28 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            // ⌘-clic o ⇧-clic: marcar para SELEC.
            if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty, model.status == .ready {
                app.toggleSelect(id)
                return
            }
            // ⌥clic o modo ARMAR: arma el clip para trocearlo en los pads (no lo lanza).
            if model.status == .ready, NSEvent.modifierFlags.contains(.option) || app.player.armMode {
                app.player.armMode = false
                session.drums.toggleArm(id)
                return
            }
            switch model.status {
            case .ready: session.launch(id)
            case .empty, .failed: app.chooseAudio(for: id)
            case .loading: break
            }
        }
        .lgHelp(model.helpText, more: model.tooltip)
        .lgManual(model.status == .empty ? "cargar" : "clips")
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTarget) { providers in
            loadDropped(providers)
            return true
        }
        .contextMenu {
            Button("Cargar sample…") { app.chooseAudio(for: id) }
            if model.status == .ready {
                Button(model.listening ? "Dejar de escucharlo en los auriculares" : "Escuchar solo en los auriculares") { app.toggleListen(id) }
                Button("Scratch") { app.openScratch(id) }
                Button("Fundir lo que suena con este") { session.clipMorph.morph(to: id) }
                Button("Subir un grado en la escala") { session.setDegree(session.slot(id).degree + 1, for: id) }
                Button("Bajar un grado en la escala") { session.setDegree(session.slot(id).degree - 1, for: id) }
            }
            if model.variantLabels.count > 1 {
                Picker("Real o clon: \(VariantMark.title(model.variantLabels[model.variantIndex ?? 0]))", selection: Binding(get: { model.variantIndex ?? 0 }, set: { session.setVariant($0, for: id) })) {
                    ForEach(Array(model.variantLabels.enumerated()), id: \.offset) { Text(VariantMark.title($1)).tag($0) }
                }
            }
            if let m = model.nearDuplicate {
                Divider()
                Text("Se parece a la escena \(m.of + 1) (\(m.pct) %)")
                Button("Cambiar por uno distinto") { session.dupes.replace(id) }
            }
            if model.hasFile {
                Divider()
                Picker("Tipo", selection: Binding(get: { model.kindOverride }, set: { session.setKindOverride($0, for: id) })) {
                    Text("Automático").tag(SampleKind?.none)
                    Text("Loop").tag(SampleKind?.some(.loop))
                    Text("One-shot").tag(SampleKind?.some(.oneShot))
                }
                Toggle("Ajustar tono automáticamente", isOn: Binding(get: { model.autoPitch },
                                                                     set: { session.setAutoPitch($0, for: id) }))
                Divider()
                Button("Mostrar en el Finder") {
                    if let p = session.slot(id).path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                }
                Button("Copiar análisis (JSON)") { copyAnalysis(session) }
                Divider()
                Button(model.armed ? "Desarmar" : "Armar para trocear en los pads (⌥clic)") { session.drums.toggleArm(id) }
                    .disabled(model.status != .ready)
                Divider()
                Button("Vaciar casilla") { session.clear(id) }
            }
        }
    }

    /// Los mismos colores que el iPad: el tono de la pista en los clips, verde lo que suena.
    private var background: Color {
        let hue = LoopGridPalette.hue(id.track)
        switch model.status {
        case .empty: return hover ? Palette.clip.opacity(0.6) : Palette.emptySlot
        case .loading:
            return Color.lgHue(hue, saturation: LoopGridPalette.loadingSaturation, brightness: LoopGridPalette.loadingBrightness)
        case .failed: return Palette.failed.opacity(0.35)
        case .ready:
            if model.playing { return Palette.playing }
            return Color.lgHue(hue, saturation: LoopGridPalette.clipSaturation,
                               brightness: LoopGridPalette.clipBrightness + (hover ? 0.06 : 0))
        }
    }

    private func loadDropped(_ providers: [NSItemProvider]) {
        var urls: [(Int, URL)] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for (i, p) in providers.enumerated() {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url, AudioIO.supportedExtensions.contains(url.pathExtension.lowercased()) {
                    lock.lock(); urls.append((i, url)); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { app.place(urls.sorted { $0.0 < $1.0 }.map(\.1), from: id) }
    }

    private func copyAnalysis(_ session: SessionController) {
        let info = session.slot(id)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Dump: Encodable { let path: String?; let analysis: SampleAnalysis?; let plan: WarpPlan? }
        if let data = try? enc.encode(Dump(path: info.path, analysis: info.analysis, plan: info.plan)),
           let text = String(data: data, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// «5/16 · quedan 12 · vuelta 2», delante de lo de siempre. Se redibuja sola, sin la casilla.
struct ClipCountText: View {
    let session: SessionController
    @ObservedObject var live: LiveState
    let id: SlotID
    let detail: String

    var body: some View { Text(Self.count(session, id).map { "\($0) · \(detail)" } ?? detail) }

    static func count(_ session: SessionController, _ id: SlotID) -> String? {
        let q = session.queuedSlot[id.track], wait = session.wait(track: id.track)
        guard let c = session.clock(id) else { return q == id.scene ? wait.map { "entra en \($0.left)" } : nil }
        let at = pad(c.beat, c.total) + "/\(c.total)"
        if let wait { return at + (q == id.scene ? " · reinicia en " : " · sale en ") + "\(wait.left)" }
        guard session.slot(id).plan?.kind == .loop else { return at }
        return at + (c.left == 1 ? " · queda " : " · quedan ") + pad(c.left, c.total) + " · vuelta \(c.lap)"
    }

    /// Con el ancho del número mayor: el texto no baila al pasar de 9 a 10.
    private static func pad(_ n: Int, _ top: Int) -> String {
        String(repeating: "\u{2007}", count: max(0, String(top).count - String(n).count)) + "\(n)"
    }
}

/// La barra de abajo del clip: una rayita por compás (por tiempo, si dura uno solo) y lo que va sonando.
struct ClipProgressBar: View {
    /// Veces por segundo que se mueve.
    nonisolated(unsafe) static var fps = 30.0
    let session: SessionController
    let id: SlotID
    let beats: Double
    let playing: Bool
    let queued: Bool

    static func help(playing: Bool, queued: Bool) -> String {
        "Barra de avance: por dónde va el clip. Cada rayita es un compás, o un tiempo si dura solo uno."
            + (playing ? " El texto dice el tiempo que suena, los que quedan y la vuelta." : queued ? " En naranja, lo que falta para que entre." : " Se llena cuando suena.")
    }

    var body: some View {
        Group {
            if playing || queued {
                TimelineView(.periodic(from: .now, by: 1 / Self.fps)) { _ in
                    bar(playing ? session.clock(id)?.fraction ?? 0 : session.wait(track: id.track)?.fraction ?? 0)
                }
            } else {
                bar(0)
            }
        }
        .frame(height: lgs(4))
    }

    private func bar(_ f: Double) -> some View {
        let base = playing ? Color.black.opacity(0.22) : Color.lgVeil(0.08)
        let fill = playing ? Color.black.opacity(0.72) : Palette.queued
        let tick = playing ? Palette.playing : Color.lgVeil(0.3)
        let step = beats > 4 ? 4.0 : 1.0
        return Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width * f, height: size.height)), with: .color(fill))
            for b in stride(from: step, to: beats - 0.01, by: step) {
                ctx.fill(Path(CGRect(x: (size.width * b / beats).rounded() - 0.5, y: 0, width: 1, height: size.height)), with: .color(tick))
            }
        }
    }
}

struct SceneColumn: View {
    @ObservedObject var session: SessionController

    var body: some View {
        VStack(spacing: gap) {
            Text("Escenas")
                .lgHelp("Una escena es una fila: lanza a la vez un clip de cada pista.")
                .font(.lg(size: 11, weight: .semibold))
                .foregroundColor(Palette.secondary)
                .frame(width: lgs(70), height: lgs(18))
            Text("Secuencias").font(.lg(size: 9)).foregroundColor(Palette.secondary).frame(width: lgs(70), height: lgs(18))
                .lgHelp("Fila de secuencias: varios clips de una columna que se lanzan solos, uno detrás de otro.").lgManual("secuencias")
            ForEach(0..<SessionController.scenes, id: \.self) { s in
                Button { session.launchScene(s) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.lg(size: 8))
                        Text("\(s + 1)").monospacedDigit()
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(width: lgs(70))
                    .frame(minHeight: cellHeight, idealHeight: cellHeight, maxHeight: .infinity)
                    .background(Palette.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .keyHint(.scene(s), .trailing)
                .lgHelp("Lanza la escena \(s + 1): toda esta fila a la vez. Las casillas vacías paran su pista.")
            }
        }
    }
}

// MARK: - Mezclador

struct MixerRow: View {
    @ObservedObject var session: SessionController
    let live: LiveState

    var body: some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(0..<SessionController.tracks, id: \.self) { t in
                VStack(spacing: 5) {
                    Button { session.stopTrack(t) } label: {
                        Image(systemName: "stop.fill").font(.lg(size: 8))
                            .frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity, minHeight: lgs(18), maxHeight: lgs(18))
                            .background(Palette.panel)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(session.queuedSlot[t] == -1 ? Palette.queued : Palette.secondary)
                    .keyHint(.stopTrack(t), .trailing)
                    .lgHelp("Para esta pista al acabar el compás.")

                    Meter(level: live.meters[t])
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4).contentShape(Rectangle()) // la barra es muy fina: más sitio para el ratón
                        .lgHelp("Lo fuerte que suena esta pista ahora mismo.")
                        .padding(.vertical, -4)

                    Slider(value: Binding(get: { session.mix[t].volumeDb }, set: { session.setVolume(t, db: $0) }),
                           in: -60...6)
                        .controlSize(.mini)
                        .padding(.horizontal, 4)
                        .lgHelp("Volumen de la pista: \(String(format: "%.1f", session.mix[t].volumeDb)) dB (doble clic: 0 dB)")
                        .onTapGesture(count: 2) { session.setVolume(t, db: 0) }
                    HStack(spacing: 4) {
                        KeyHint(.volume(track: t, up: false), suffix: "−")
                        Text(String(format: "%.1f dB", session.mix[t].volumeDb))
                            .font(.lg(size: 9).monospacedDigit())
                            .foregroundColor(Palette.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        KeyHint(.volume(track: t, up: true), suffix: "+")
                    }
                    .lgHelp("Volumen de la pista en decibelios: 0 es el normal; en negativo, más bajo.")

                    HStack(spacing: 3) {
                        Toggle2(label: "M", on: session.mix[t].mute, color: Palette.mute) { session.setMute(t, !session.mix[t].mute) }
                            .lgHelp("M (mute): calla esta pista. Sigue corriendo por debajo y vuelve a tiempo.")
                        Toggle2(label: "S", on: session.mix[t].solo, color: Palette.solo) { session.setSolo(t, !session.mix[t].solo) }
                            .lgHelp("S (solo): se oye solo esta pista, o las que tengan el solo puesto.")
                        FXButton(session: session, track: t)
                        TrackPhonesButton(session: session, track: t)
                    }
                    HStack(spacing: 3) {
                        KeyHint(.mute(t)).frame(width: lgs(26))
                        KeyHint(.solo(t)).frame(width: lgs(26))
                        KeyHint(.fx(t)).frame(width: lgs(26))
                        Color.clear.frame(width: lgs(23), height: 1)
                    }
                }
                .frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity)
                .contentShape(Rectangle())
                .lgHelpArea("El mezclador de «\(session.mix[t].name)»: parar, volumen, silencio (M), solo (S) y efectos (FX).")
            }
            VStack(spacing: 5) {
                Button { AppModel.shared?.deckPair.stopBoth() ?? session.stopAll() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill").font(.lg(size: 8))
                        KeyHint(.stopAll)
                    }
                        .frame(width: lgs(70), height: lgs(18))
                        .background(Palette.panel)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .foregroundColor(Palette.secondary)
                .lgHelp("Para todas las pistas y el compás (espacio)")
                Meter(level: live.master)
                    .frame(width: lgs(62))
                    .padding(.vertical, 4).contentShape(Rectangle())
                    .lgHelp("Lo fuerte que suena todo junto. En ámbar, demasiado: baja el Master.")
                    .padding(.vertical, -4)
                Slider(value: Binding(get: { session.masterDb }, set: { session.setMaster(db: $0) }), in: -60...6)
                    .controlSize(.mini)
                    .frame(width: lgs(62))
                    .lgHelp("Master: el volumen de todo junto.")
                Text(String(format: "Master %.1f", session.masterDb))
                    .font(.lg(size: 9).monospacedDigit())
                    .foregroundColor(Palette.secondary)
                    .lgHelp("Volumen general en decibelios: 0 es el normal.")
                HStack(spacing: 4) {
                    KeyHint(.volume(track: 8, up: false), suffix: "−")
                    KeyHint(.volume(track: 8, up: true), suffix: "+")
                }
            }
            .frame(width: lgs(70))
        }
    }
}

struct Toggle2: View {
    let label: String
    let on: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.lg(size: 10, weight: .semibold))
                .frame(width: lgs(26), height: lgs(18))
                .background(on ? color : Palette.panel)
                .foregroundColor(on ? .black : Palette.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
    }
}

/// Forma de onda de una casilla: barras simétricas, de 0 a 255 por tramo.
struct WaveShape: Shape {
    let peaks: [UInt8]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard !peaks.isEmpty else { return p }
        let w = rect.width / CGFloat(peaks.count)
        for (i, v) in peaks.enumerated() {
            let h = max(1, rect.height * CGFloat(v) / 255)
            p.addRect(CGRect(x: rect.minX + CGFloat(i) * w, y: rect.midY - h / 2, width: max(1, w - 1), height: h))
        }
        return p
    }
}

struct Meter: View {
    @ObservedObject var level: MeterLevel

    var body: some View {
        // Escala de -48 dB a 0 dB. Toma el ancho que le den; la barra se escala en vez de
        // medirse con GeometryReader, que cuesta en cada redibujado.
        let fraction = max(0, min(1, CGFloat(level.db + 48) / 48))
        Rectangle()
            .fill(Palette.panel)
            .frame(height: lgs(4))
            .overlay {
                Rectangle()
                    .fill(level.db >= -2 ? Palette.queued : Palette.playing)
                    .scaleEffect(x: fraction, y: 1, anchor: .leading)
            }
    }
}


// MARK: - Efectos

/// Botón "FX" de cada pista: se ilumina si algún efecto suena; abre el panel de efectos
/// (también con ⌥ + la tecla de la fila Z de su pista). El panel sale encima, en `PanelLayer`.
struct FXButton: View {
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    let track: Int

    init(session: SessionController, track: Int) {
        self.session = session
        self.track = track
    }

    var body: some View {
        let active = session.effects[track].contains { $0.kind != .none && $0.effectiveAmount > 0 }
        let open = keys.fxTrack == track
        Button { keys.panel = open ? nil : .fx(track) } label: {
            Text("FX")
                .font(.lg(size: 10, weight: .semibold))
                .frame(width: lgs(26), height: lgs(18))
                .background(active ? Color(hue: LoopGridPalette.hue(track), saturation: 0.5, brightness: 0.7) : Palette.panel)
                .foregroundColor(active ? .black : Palette.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white, lineWidth: open ? 1.5 : 0))
        }
        .buttonStyle(.plain)
        .lgHelp("Efectos de esta pista: tres a la vez, con un mando cada uno. En color, alguno está sonando.")
        .lgManual("efectos")
        .panelAnchor(.fx(track))
    }
}

/// Los 3 efectos de una pista: un knob por hueco y, al lado, los efectos para elegir.
/// Teclado (con el panel abierto): cada hueco es una fila, 1… / Q… / A…: encender, knob − y +,
/// efecto anterior y siguiente, quitar. Esc cierra.
struct FXPanel: View {
    @ObservedObject var session: SessionController
    let track: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Efectos · \(session.mix[track].name)")
            ForEach(0..<Mixer.effectSlots, id: \.self) { slot in
                let fx = session.effects[track][slot]
                HStack(spacing: 14) {
                    Button { session.setEffectOn(track, slot: slot, on: !fx.on) } label: {
                        Image(systemName: "power")
                            .font(.lg(size: 12, weight: .bold))
                            .frame(width: lgs(26), height: lgs(26))
                            .background(fx.on ? Color(hue: fx.kind.hue, saturation: 0.5, brightness: 0.75) : Palette.panel)
                            .foregroundColor(fx.on ? .black : Palette.secondary)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .lgHelp(fx.on ? "Apagar este efecto (se guarda el mando)" : "Encender este efecto")
                    .overlay(alignment: .bottom) { KeyHint(.fxPower(slot)).offset(y: lgs(14)) }
                    VStack(spacing: 2) {
                        Knob(value: fx.amount, hue: fx.kind.hue, enabled: fx.kind != .none && fx.on) {
                            session.setEffectAmount(track, slot: slot, amount: $0)
                        }
                        .frame(width: lgs(52), height: lgs(52))
                        // Dos teclas por knob: − y + (de 5 en 5; mantenida, sigue).
                        HStack(spacing: 3) {
                            KeyHint(.fxAmount(slot: slot, up: false), suffix: "−")
                            KeyHint(.fxAmount(slot: slot, up: true), suffix: "+")
                        }
                    }
                    // Efecto anterior / siguiente (el orden de la rejilla, con «—» al principio).
                    VStack(spacing: 4) {
                        KeyHint(.fxKind(slot: slot, step: -1), suffix: "◀")
                        KeyHint(.fxKind(slot: slot, step: 1), suffix: "▶")
                    }
                    // 15 efectos: rejilla de 5 columnas, y "—" al lado para quitarlo.
                    let options = EffectKind.selectable
                    HStack(alignment: .center, spacing: 6) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(0..<((options.count + 4) / 5), id: \.self) { row in
                                HStack(spacing: 4) {
                                    ForEach(options[(row * 5)..<min(options.count, row * 5 + 5)], id: \.self) { kind in
                                        Chip(title: kind.title, selected: fx.kind == kind, hue: kind.hue) {
                                            session.setEffect(track, slot: slot, kind: kind)
                                        }
                                        .frame(width: lgs(84))
                                        .lgHelp(ControlHelp.effect(kind))
                                    }
                                }
                            }
                        }
                        Chip(title: "—", selected: fx.kind == .none, hue: nil) { session.setEffect(track, slot: slot, kind: .none) }
                            .frame(width: lgs(36))
                            .lgHelp(ControlHelp.effect(.none))
                            .overlay(alignment: .bottom) { KeyHint(.fxNone(slot)).offset(y: lgs(14)) }
                    }
                }
            }
            Text("En el Launch Control: los 3 knobs de este canal, de arriba abajo. Con Shift, el knob elige el efecto.")
                .font(.lg(size: 10))
                .foregroundColor(Palette.secondary)
        }
        .padding(16)
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let hue: Double?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.lg(size: 11, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .frame(height: lgs(24))
                .background(selected ? (hue.map { Color(hue: $0, saturation: 0.5, brightness: 0.75) } ?? Color(white: 0.4)) : Palette.panel)
                .foregroundColor(selected ? .black : Palette.text)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }
}

/// Knob: arrastrar arriba/abajo (150 puntos = de 0 a 1); doble clic, a cero.
struct Knob: View {
    let value: Double
    let hue: Double
    let enabled: Bool
    let change: (Double) -> Void
    @State private var start: Double?

    var body: some View {
        let color = enabled ? Color(hue: hue, saturation: 0.55, brightness: 0.85) : Palette.secondary
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(Palette.panel, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * value)
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(135))
            Text("\(Int((value * 100).rounded()))")
                .font(.lg(size: 12, weight: .semibold).monospacedDigit())
                .foregroundColor(enabled ? Palette.text : Palette.secondary)
        }
        .padding(4)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                let s = start ?? value
                start = s
                change(min(1, max(0, s - g.translation.height / 150)))
            }
            .onEnded { _ in start = nil })
        .onTapGesture(count: 2) { change(0) }
        .opacity(enabled ? 1 : 0.5)
        .lgHelp(enabled ? "Cuánto efecto. Arrastra arriba o abajo; doble clic: a cero." : "Elige un efecto a la derecha")
    }
}
