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
                    HStack(alignment: .top, spacing: 14) { SessionMenu(model: model); PageSwitch(model: model); Spacer(minLength: 0) }
                    HStack(alignment: .top, spacing: 14) { SliceArmBar(model: model); Spacer(minLength: 0); topRight }
                    TopBar(session: session, live: session.live, audioError: model.audioError)
                }
            }
            if model.page == .news {
                NewsPage(news: model.news, version: MacAboutView.version + (AppInfo.built.map { " · compilada el \($0)" } ?? ""))
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else if model.page == .scratch {
                ScratchPage(model: model)
            } else if model.page == .scapes {
                ScapesPage(model: model, session: session, scapes: session.scapes)
                SuggestStrip(suggest: session.suggest, session: session)
            } else if model.page == .pads {
                // Mismo hueco que la parrilla y el mezclador: la ventana no salta al cambiar.
                DrumsPage(player: model.player, drums: RemoteAdapter.drums(session), tonic: session.key.tonic,
                          minor: session.key.mode == .minor, live: model.padsLive, metrics: .mac)
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else {
                // DOS PLATOS: la parrilla y el mezclador son los del plato a la vista (A o B).
                let grid = model.visibleSession
                if model.deck == 0, !model.selection.isEmpty || model.selection.active || keys.panel == .select {
                    SelectionBar(model: model, session: session)
                }
                AutoBar(auto: grid.auto, live: grid.live)
                SongBar(model: model, session: grid)
                HStack(alignment: .top, spacing: gap) {
                    ForEach(0..<SessionController.tracks, id: \.self) { t in
                        TrackColumn(model: model, session: grid, track: t, selectedScene: model.deck == 0 ? model.selection.scenes[t] : nil)
                    }
                    SceneColumn(session: grid)
                }
                .overlay {
                    // Plato B a la vista: un marco, para no confundirlo con el A.
                    if model.deck == 1 {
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
                MixerRow(session: grid, live: grid.live)
                DeckBar(model: model, pair: model.deckPair)
                SuggestStrip(suggest: session.suggest, session: session)
            }
        }
        .padding(12)
        .background(Palette.background)
        .overlay(alignment: .bottom) { VoiceStrip(voice: model.voice) }
        // Efectos, tono, cuantizar y sesión salen encima, con sus teclas (ver `PanelLayer`).
        .overlayPreferenceValue(LGAnchorKey.self) { anchors in PanelLayer(model: model, anchors: anchors) }
        .navigationTitle(model.title)
        .foregroundColor(Palette.text)
        .font(.lg(size: 11))
    }

    @ViewBuilder private var topLeft: some View {
        SessionMenu(model: model)
        PageSwitch(model: model)
        SliceArmBar(model: model) // ARMAR un clip y TROCEAR (⌘T): sus trozos a los pads
    }

    @ViewBuilder private var topRight: some View {
        SuggestToggle()
        VoiceButton(voice: model.voice)
        ShareButton(model: model)
        TextSizeControl()
        KeyHintsToggle()
        MacAboutButton()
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
                .help("Letra más pequeña (⌘−)")
                .keyHintBelow(.textSmaller)
            Text(scale.percentText)
                .font(.lg(size: 10).monospacedDigit())
                .foregroundColor(Palette.secondary)
                .fixedSize()
                .barRow()
                .onTapGesture(count: 2) { scale.set(1) }
                .help("Tamaño de la letra (doble clic o ⌘0: 100 %)")
            Button { scale.change(by: 1) } label: { Text("A+").font(.lg(size: 13, weight: .bold)) }
                .buttonStyle(BarButtonStyle())
                .disabled(scale.user >= LGTextScale.range.upperBound)
                .help("Letra más grande (⌘+)")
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
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
    }
}

/// CLIPS (parrilla y mezclador), PADS (finger drumming), SCRATCH y PAISAJES. ⌘1 a ⌘5.
struct PageSwitch: View {
    @ObservedObject var model: AppModel

    var body: some View {
        picker
            .keyHintsBelow([.page(-1), .page(1)])
    }

    private var picker: some View {
        SegmentedLG(items: [("CLIPS", .clips), ("PADS", .pads), ("SCRATCH", .scratch), ("PAISAJES", .scapes), ("NOVEDADES", .news)],
                    selection: $model.page)
        .help("CLIPS: la parrilla. PADS: tocar batería con los dedos, el ratón o el teclado (Z X C V / A S D F / Q W E R / 1 2 3 4). SCRATCH: arrastrar un clip como un disco (o clic derecho en una casilla → Scratch). PAISAJES: lo que ha sonado, para volver a lanzarlo, y la nota de cada transición. NOVEDADES: lo que trae cada versión, para ir tachando lo probado")
        .background {
            Button("") { model.page = .clips }.keyboardShortcut("1").hidden()
            Button("") { model.page = .pads }.keyboardShortcut("2").hidden()
            Button("") { model.page = .scratch }.keyboardShortcut("3").hidden()
            Button("") { model.page = .scapes }.keyboardShortcut("4").hidden()
            Button("") { model.page = .news }.keyboardShortcut("5").hidden()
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
        .help("Sesión: nueva, abrir, guardar y las guardadas en ~/Music/LoopGrid/Sesiones (también ⌘N, ⌘O, ⌘S)")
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
                    .help("Arrancar el transporte (⏎)")
                    .keyHintBelow(.play)
                Button { session.stopAll() } label: { Image(systemName: "stop.fill").font(.lg(size: 13)) }
                    .buttonStyle(BarButtonStyle())
                    .help("Parar todo (espacio)")
                    .keyboardShortcut(.space, modifiers: [])
                    .keyHintBelow(.stopAll)
            }

            HStack(alignment: .top, spacing: 4) {
                Text("BPM").foregroundColor(Palette.secondary).fixedSize().barRow()
                TextField("", text: $bpmText)
                    .textFieldStyle(.plain)
                    .font(.lg(size: 12, weight: .medium).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: lgs(50), height: barHeight)
                    .background(Palette.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .focused($bpmFocused)
                    .onSubmit { commitBpm() }
                HStack(alignment: .top, spacing: 2) {
                    Button { session.setBpm(session.bpm.rounded(.up) - 1) } label: { Text("−").font(.lg(size: 13, weight: .semibold)) }
                        .buttonStyle(BarButtonStyle())
                        .help("BPM − 1 (tecla −)")
                        .keyHintBelow(.bpm(-1))
                    Button { session.setBpm(session.bpm.rounded(.down) + 1) } label: { Text("+").font(.lg(size: 13, weight: .semibold)) }
                        .buttonStyle(BarButtonStyle())
                        .help("BPM + 1 (tecla +)")
                        .keyHintBelow(.bpm(1))
                }
            }
            .onAppear {
                bpmText = format(session.bpm)
                // macOS da el foco al primer campo de texto al abrir; aquí no lo queremos.
                DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
            .onChange(of: session.bpm) { _, v in bpmText = format(v) }

            HStack(alignment: .top, spacing: 4) {
                Text("Tono").foregroundColor(Palette.secondary).fixedSize().barRow()
                PanelButton(panel: .tonic, title: NoteName.pitchClass(session.key.tonic) + (session.scale == .natural ? "" : " · \(session.scale.title)"), weight: .semibold)
                    .keyHintsBelow([.tonic(-1), .tonic(1)])
                SegmentedLG(items: [("mayor", Mode.major), ("menor", Mode.minor)],
                            selection: Binding(get: { session.key.mode },
                                               set: { session.setKey(MusicalKey(tonic: session.key.tonic, mode: $0)) }))
                    .keyHintBelow(.mode)
            }

            HStack(alignment: .top, spacing: 4) {
                Text("Cuantizar").foregroundColor(Palette.secondary).fixedSize().barRow()
                PanelButton(panel: .quantum, title: Self.quantumTitle(session.quantum))
                    .keyHintBelow(.quantum)
            }

            Spacer()

            if let audioError {
                Text("sin audio: \(audioError)").foregroundColor(Palette.failed).barRow()
            }
            PositionLabel(live: live, playing: session.transportPlaying).barRow()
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
            .help("Carga del hilo de audio en el peor bloque de los últimos 2 s")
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
                .contextMenu {
                    Button("Renombrar…") { editingName = true }
                    Button("Ordenar por densidad (menos notas arriba)") { session.sortByDensity(tracks: [track]) }
                }
                .popover(isPresented: renamingBinding) {
                    RenameField(name: session.mix[track].name) { session.renameTrack(track, $0); renamingBinding.wrappedValue = false }
                }
            SequenceStrip(session: session, track: track)
            ForEach(0..<SessionController.scenes, id: \.self) { s in
                let id = SlotID(track: track, scene: s)
                SlotCell(model: CellModel(session: session, id: id), id: id, app: model, selected: selectedScene == s,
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
    var tooltip: String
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

    init(session: SessionController, id: SlotID) {
        let info = session.slot(id)
        nearDuplicate = info.status == .ready ? session.dupes.mark(id) : nil
        armed = session.drums.armed == id
        inPads = session.drums.sliceSource == id
        status = info.status
        name = SlotInfo.displayName(info.name)
        kindOverride = info.kindOverride
        autoPitch = info.autoPitch
        hasFile = info.path != nil
        wave = info.wave ?? []
        playing = session.playingSlot[id.track] == id.scene
        queued = session.queuedSlot[id.track] == id.scene
        detail = info.detail
        if info.degree != 0 { detail = "\(info.degree > 0 ? "+" : "−")\(abs(info.degree))º · " + detail }
        if info.status == .ready, let p = info.path, let part = SongStructure.section(path: p) { detail += " · " + part }
        tooltip = info.path ?? "Casilla vacía: clic o arrastra un sample"
        if let plan = info.plan, let a = info.analysis {
            tooltip = """
            \(info.path ?? "")
            \(plan.kind == .loop ? "Loop" : "One-shot") (\(a.kindReason))
            Tempo: \(a.tempo.map { String(format: "%.2f BPM, %@, %d tiempos", $0.bpm, $0.method, $0.beats ?? 0) } ?? "—")
            Tonalidad: \(a.key.map { "\($0.key.short) (\($0.confidence), tonal \(Int(($0.tonalness * 100).rounded()))%)" } ?? "—")
            Nota: \(a.pitch.map { "\($0.note) \($0.cents)c (confianza \(String(format: "%.2f", $0.confidence)))" } ?? "—")
            Ajuste: \(plan.pitchReason)
            Velocidad ×\(String(format: "%.3f", plan.rate))
            Densidad: \(a.onsetsPerBeat.map { String(format: "%.2f ataques por tiempo", $0) } ?? "—")
            """
            if info.provisional {
                tooltip += "\nSuena el original con varispeed (sin transponer) hasta que acabe de estirarse."
            }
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

    var body: some View {
        let session = app.visibleSession
        HStack(spacing: 6) {
            if model.status == .ready {
                Image(systemName: "play.fill")
                    .font(.lg(size: 8))
                    .foregroundColor(model.playing ? Color.black.opacity(0.7) : Palette.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.status == .empty ? "" : model.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(model.detail)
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
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(SliceArmMark(armed: model.armed, inPads: model.inPads, cornerRadius: 3, compact: true))
        .keyHint(.clip(track: id.track, scene: id.scene))
        // Para el «menú de un clip» del teclado: sale pegado a la casilla.
        .lgAnchor("slot.\(id.track).\(id.scene)")
        .overlay(alignment: .topTrailing) {
            if let m = model.nearDuplicate {
                Text("≈").font(.lg(size: 10, weight: .bold)).foregroundColor(.black)
                    .padding(.horizontal, 3).background(RoundedRectangle(cornerRadius: 2).fill(Palette.queued)).padding(2)
                    .help("Casi igual a la escena \(m.of + 1) (\(m.pct) %): clic derecho → Cambiar por uno distinto")
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            // ⌘-clic o ⇧-clic: marcar para SELEC.
            if app.deck == 0, !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty, model.status == .ready {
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
        .help(model.tooltip)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTarget) { providers in
            loadDropped(providers)
            return true
        }
        .contextMenu {
            Button("Cargar sample…") { app.chooseAudio(for: id) }
            if model.status == .ready {
                Button("Scratch") { app.openScratch(id) }
                Button("Fundir lo que suena con este") { session.clipMorph.morph(to: id) }
                Button("Subir un grado en la escala") { session.setDegree(session.slot(id).degree + 1, for: id) }
                Button("Bajar un grado en la escala") { session.setDegree(session.slot(id).degree - 1, for: id) }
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

struct SceneColumn: View {
    @ObservedObject var session: SessionController

    var body: some View {
        VStack(spacing: gap) {
            Text("Escenas")
                .font(.lg(size: 11, weight: .semibold))
                .foregroundColor(Palette.secondary)
                .frame(width: lgs(70), height: lgs(18))
            Text("Secuencias").font(.lg(size: 9)).foregroundColor(Palette.secondary).frame(width: lgs(70), height: lgs(18))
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
                .help("Lanzar la escena \(s + 1) (las casillas vacías paran su pista)")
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
                    .help("Parar la pista al final del compás")

                    Meter(level: live.meters[t])
                        .padding(.horizontal, 4)

                    Slider(value: Binding(get: { session.mix[t].volumeDb }, set: { session.setVolume(t, db: $0) }),
                           in: -60...6)
                        .controlSize(.mini)
                        .padding(.horizontal, 4)
                        .help("Volumen: \(String(format: "%.1f", session.mix[t].volumeDb)) dB (doble clic: 0 dB)")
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

                    HStack(spacing: 4) {
                        Toggle2(label: "M", on: session.mix[t].mute, color: Palette.mute) { session.setMute(t, !session.mix[t].mute) }
                        Toggle2(label: "S", on: session.mix[t].solo, color: Palette.solo) { session.setSolo(t, !session.mix[t].solo) }
                        FXButton(session: session, track: t)
                    }
                    HStack(spacing: 4) {
                        KeyHint(.mute(t)).frame(width: lgs(26))
                        KeyHint(.solo(t)).frame(width: lgs(26))
                        KeyHint(.fx(t)).frame(width: lgs(26))
                    }
                }
                .frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity)
            }
            VStack(spacing: 5) {
                Button { session.stopAll() } label: {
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
                .help("Parar todo (espacio)")
                Meter(level: live.master)
                    .frame(width: lgs(62))
                Slider(value: Binding(get: { session.masterDb }, set: { session.setMaster(db: $0) }), in: -60...6)
                    .controlSize(.mini)
                    .frame(width: lgs(62))
                Text(String(format: "Master %.1f", session.masterDb))
                    .font(.lg(size: 9).monospacedDigit())
                    .foregroundColor(Palette.secondary)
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
        .help("Efectos de la pista")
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
                    .help(fx.on ? "Apagar este efecto (se guarda el mando)" : "Encender este efecto")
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
                                    }
                                }
                            }
                        }
                        Chip(title: "—", selected: fx.kind == .none, hue: nil) { session.setEffect(track, slot: slot, kind: .none) }
                            .frame(width: lgs(36))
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
        .help(enabled ? "Arrastra arriba o abajo; doble clic: a cero" : "Elige un efecto a la derecha")
    }
}
