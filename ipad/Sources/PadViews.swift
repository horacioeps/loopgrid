import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

@main
struct LoopGridPadApp: App {
    @StateObject private var model = PadModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                                .statusBarHidden()
                .onAppear {
                    let args = ProcessInfo.processInfo.arguments
                    // Registro en Library/Caches/Logs/pad-<fecha>.jsonl (se saca con devicectl copy from).
                    Trace.shared.open(tag: "pad")
                    if args.contains("-autotest-standalone") || args.contains("-autotest-hub") || args.contains("-autotest-platos") { model.mode = .standalone }
                    model.start()
                    if args.contains("-autotest") { AutoTest.run(model) }
                    if args.contains("-autotest-standalone"), let host = UserDefaults.standard.string(forKey: "host") {
                        AutoTest.runStandalone(model, host: host, port: UserDefaults.standard.integer(forKey: "port"))
                    }
                    // `-autotest-hub -hub URL -hubtoken T`: contra un hub de prueba (`HubAutoTest.swift`).
                    if args.contains("-autotest-hub") { AutoTest.runHub(model) }
                    // Capturas: `-open NOMBRE` abre en Autónomo (mudo) una sesión del aparato;
                    // con `-rec`, empieza a grabar a los 4 s (● REC con su tiempo). `-grabaciones`
                    // abre la lista de grabaciones.
                    if args.contains("-grabaciones") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Recorder.shared.showList = true }
                    }
                    if let name = UserDefaults.standard.string(forKey: "open") {
                        model.mode = .standalone
                        LocalStore.whenReady { model.playLocal(name, silent: true) }
                        if args.contains("-rec") {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Recorder.shared.start() }
                        }
                    }
                    // `-autotest-platos -hub URL -hubtoken T [-shots]`: solo los dos platos (`PlatosAutoTest.swift`).
                    if args.contains("-autotest-platos") { AutoTest.runPlatos(model) }
                }
        }
    }
}

/// Paleta: neutros oscuros; el color de cada pista solo en sus clips; verde lo que suena.
enum PadColor {
    // Grises que siguen al sistema (claro u oscuro): `Adaptive.swift` en LoopGridPadsUI.
    static let background = Color.lgShade(0.07)
    static let panel = Color.lgShade(0.13)
    static let empty = Color.lgShade(0.11)
    static let text = Color.lg(light: Color(white: 0.10), dark: Color(white: 0.93))
    static let secondary = Color.lg(light: Color(white: 0.40), dark: Color(white: 0.55))
    static let playing = Color(red: 0.38, green: 0.80, blue: 0.43)
    static let queued = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let mute = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let solo = Color(red: 0.38, green: 0.64, blue: 0.98)

    /// Un tono por pista, sin verdes: el verde es "suena".
    static func hue(_ track: Int) -> Double { LoopGridPalette.hue(track) } // misma tabla que el Mac
}

struct RootView: View {
    @ObservedObject var model: PadModel

    var body: some View {
        ZStack {
            PadColor.background.ignoresSafeArea()
            if model.connected, let state = model.state {
                if Device.isPhone {
                    PhoneView(model: model, state: state)
                } else {
                    PadView(model: model, state: state)
                }
            } else {
                ConnectView(model: model)
            }
        }
        .modifier(HubSheetHost())
        // El texto sin letra propia también sigue al tamaño de letra elegido (`TextScale.swift`).
        .font(.lg(.body))
        .modifier(MashupSheetHost(model: model))
        .modifier(RecordingsSheetHost())
        .modifier(LinkSheetHost(model: model))
    }
}

// MARK: - Conexión

struct ConnectView: View {
    @ObservedObject var model: PadModel

    var body: some View {
        // Con muchas sesiones copiadas, la lista no cabe: se desplaza.
        ScrollView {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(Device.appName).font(.lg(size: Device.isPhone ? 26 : 34, weight: .bold))
            VStack(alignment: .leading, spacing: 10) {
                Text("Modo").font(.lg(.headline)).foregroundColor(PadColor.secondary)
                ForEach(PadMode.allCases) { mode in
                    Button { model.mode = mode } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: model.mode == mode ? "largecircle.fill.circle" : "circle")
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(mode.title)
                                }
                                .font(.lg(.title3))
                                Text(mode.detail).font(.lg(.subheadline)).foregroundColor(PadColor.secondary)
                            }
                        }
                    }
                    .foregroundColor(PadColor.text)
                }
            }
            if model.mode == .standalone {
                StandaloneSection(model: model)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Macs con LoopGrid en esta red").font(.lg(.headline)).foregroundColor(PadColor.secondary)
                    if model.found.isEmpty {
                        Text("Buscando… Abre LoopGrid en el Mac y conecta los dos a la misma wifi.")
                            .foregroundColor(PadColor.secondary)
                    }
                    ForEach(model.found) { mac in
                        Button { model.connect(mac.endpoint, name: mac.name) } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                Text(mac.name)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundColor(PadColor.secondary)
                            }
                            .font(.lg(.title3))
                            .padding(16)
                            .frame(maxWidth: 520)
                            .background(PadColor.panel)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .foregroundColor(PadColor.text)
                    }
                }
            }
            statusLine
            Spacer()
        }
        .padding(Device.isPhone ? 20 : 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundColor(PadColor.text)
    }

    @ViewBuilder private var statusLine: some View {
        switch model.status {
        case .failed(let e) where model.mode == .standalone: Label(e, systemImage: "exclamationmark.triangle").foregroundColor(PadColor.queued)
        case _ where model.mode == .standalone: EmptyView()
        case .connecting(let name): Label("Conectando con \(name)…", systemImage: "antenna.radiowaves.left.and.right")
        case .failed(let e): Label("No se pudo conectar: \(e)", systemImage: "exclamationmark.triangle").foregroundColor(PadColor.queued)
        case .connected(let name): Label("Conectado a \(name), esperando la sesión…", systemImage: "checkmark.circle")
        default: EmptyView()
        }
    }
}

/// Modo Autónomo: sesiones ya copiadas (tocar) y Macs de los que copiar.
struct StandaloneSection: View {
    @ObservedObject var model: PadModel

    var body: some View {
        // TEMAS, SESIONES y MASHUPS (`StartViews.swift`).
        SessionPicker(model: model)
        VStack(alignment: .leading, spacing: 10) {
            Text("Copiar sesiones y samples del Mac").font(.lg(.headline)).foregroundColor(PadColor.secondary)
            if model.usbAvailable {
                row("Mac por cable", icon: "cable.connector", trailing: "arrow.down.circle") { model.sync(from: nil, name: "el Mac") }
            }
            ForEach(model.found) { mac in
                row(mac.name, icon: "desktopcomputer", trailing: "arrow.down.circle") { model.sync(from: mac.endpoint, name: mac.name) }
            }
            if model.found.isEmpty && !model.usbAvailable {
                Text("Abre LoopGrid en el Mac (misma wifi o con el cable) para copiar lo que tenga guardado.")
                    .foregroundColor(PadColor.secondary)
            }
            if let p = model.syncProgress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).frame(maxWidth: 520)
                    Text("\(p.files)/\(p.filesTotal) · \(p.done / 1_000_000)/\(p.total / 1_000_000) MB · \(p.file)")
                        .font(.lg(.footnote)).foregroundColor(PadColor.secondary).lgFit()
                }
            }
            if let msg = model.syncMessage {
                Text(msg).font(.lg(.callout)).foregroundColor(PadColor.secondary)
            }
        }
        Button { model.showLink = true } label: {
            Label("Mac y Launch Control: tocar juntos el mismo tema…", systemImage: "link").font(.lg(.title3))
        }
        .foregroundColor(PadColor.text)
        HubSection()
    }

    private func row(_ title: String, icon: String, trailing: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon)
                Text(title)
                Spacer()
                Image(systemName: trailing).foregroundColor(PadColor.secondary)
            }
            .font(.lg(.title3))
            .padding(16)
            .frame(maxWidth: 520)
            .background(PadColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .foregroundColor(PadColor.text)
    }
}

// MARK: - Pantalla principal

struct PadView: View {
    @ObservedObject var model: PadModel
    let state: RemoteState

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 6
            // Margen de 18: las esquinas redondeadas de la pantalla del iPad se comían los bordes.
            let margin: CGFloat = 18
            let sceneW: CGFloat = 86
            let padW = (geo.size.width - 2 * margin - sceneW - 8 * gap) / 8
            let topH: CGFloat = 52, headH: CGFloat = 24, mixerH: CGFloat = 176
            // Dos platos (Autónomo): «A: tema · B: tema» arriba y, con los dos, el crossfader abajo.
            let stripH: CGFloat = model.decksEnabled ? 24 + gap : 0
            let xfH: CGFloat = model.decksEnabled && model.decks.hasB && model.gridPage ? 32 + gap : 0
            let padH = (geo.size.height - topH - headH - mixerH - 3 * gap - 2 * margin - 7 * gap - stripH - xfH) / 8
            VStack(spacing: gap) {
                TopBar(model: model, state: state, meters: model.metersModel).frame(height: topH)
                if model.decksEnabled { DeckStrip(model: model).frame(height: 24) }
                if model.drumsPage, let drums = state.drums {
                    DrumsPage(player: model.player, drums: drums, tonic: state.keyTonic, minor: state.keyMinor,
                              live: model.padsLive, metrics: .pad)
                        .frame(height: geo.size.height - topH - gap - 2 * margin - stripH)
                } else if model.scapesPage, let scapes = state.landscapes {
                    LandscapesPage(scapes: scapes, slots: RemoteAdapter.shortNames(state.slots, title: state.title), trackNames: state.tracks.map(\.name), metrics: .pad) { model.send($0) }
                        // El crossfader de MORPHING, en directo con los medidores.
                        .environment(\.lgMorphLive) { [metersModel = model.metersModel] in metersModel.meters.morph }
                        .environment(\.lgOpenClips) { id in
                            if state.landscapes?.current != id { model.send(RemoteLandscapes.launch(id)) }
                            model.scapesPage = false
                        }
                        .frame(height: geo.size.height - topH - gap - 2 * margin - stripH)
                } else {
                // Parrilla del plato A y, deslizando, la del B (`DeckViews.swift`); `state` es la del plato de cada página.
                DeckPager(model: model, width: geo.size.width - 2 * margin, height: headH + gap + 8 * padH + 7 * gap) { state in
                HStack(spacing: gap) {
                    ForEach(0..<8, id: \.self) { t in
                        Text(state.tracks[t].name)
                            .font(.lg(size: 13, weight: .semibold))
                            .lgFit()
                            .frame(width: padW, height: headH)
                            .background(PadColor.panel)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .modifier(ColumnMapTrigger(model: model, track: t)) // mantener: mapa de la columna
                    }
                    if state.auto != nil {
                    AutoHeader(model: model, state: state, width: sceneW, height: headH)
                    } else {
                    Text("Escenas").font(.lg(size: 12, weight: .semibold)).lgFit().foregroundColor(PadColor.secondary)
                        .frame(width: sceneW, height: headH)
                    }
                }
                HStack(alignment: .top, spacing: gap) {
                    ForEach(0..<8, id: \.self) { t in
                        VStack(spacing: gap) {
                            ForEach(0..<8, id: \.self) { s in
                                PadCell(slot: state.slots[t][s], hue: PadColor.hue(t),
                                        playing: state.tracks[t].playingSlot == s,
                                        queued: state.tracks[t].queuedSlot == s,
                                        stutter: model.stutterMode && !model.selectMode,
                                        selected: model.selection.contains(track: t, scene: s),
                                        action: {
                                            if model.player.armMode {
                                                model.player.arm(track: t, scene: s, drums: state.drums)
                                            } else if model.selectMode {
                                                if state.slots[t][s].status == "ready" { model.toggleSelect(track: t, scene: s) }
                                            } else if !model.scratchTap(t, s) { model.send(.launch(track: t, scene: s)) }
                                        },
                                        hold: { on in model.player.armMode ? (on ? model.player.arm(track: t, scene: s, drums: state.drums) : ())
                                                : model.send(.stutter(track: t, scene: s, on: on)) },
                                        replace: { model.send(.param(target: "dupes/replace/\(t)/\(s)", value: 1)) })
                                .frame(width: padW, height: padH)
                                .overlay(SliceArmMark(slices: state.drums?.slices, track: t, scene: s)) // armado / en PADS
                            }
                        }
                    }
                    if let auto = state.auto, auto.on {
                    AutoColumn(model: model, auto: auto, meters: model.metersModel, width: sceneW, rowH: padH, gap: gap)
                    } else {
                    VStack(spacing: gap) {
                        ForEach(0..<8, id: \.self) { s in
                            TouchButton { model.send(.launchScene(scene: s)) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill").font(.lgIcon(size: 11))
                                    Text("\(s + 1)").font(.lg(size: 15, weight: .semibold).monospacedDigit()).lgFit()
                                }
                                .frame(width: sceneW, height: padH)
                                .background(PadColor.panel)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                    }
                }
                }
                if model.selectMode {
                    SelectionPanel(model: model, state: state).frame(height: mixerH)
                } else {
                MixerRow(model: model, state: state, meters: model.metersModel, stripW: padW, sceneW: sceneW, gap: gap)
                    .frame(height: mixerH)
                }
                if xfH > 0 { CrossfaderBar(model: model).frame(height: 32) }
                }
            }
            // Ancho fijo: ningún hijo (la barra de arriba) puede ensanchar la columna. Si la barra
            // no cabía, el VStack crecía, centraba la parrilla y el mezclador más a la derecha y
            // dejaba un hueco a la izquierda (iPad de 11" en Autónomo).
            .frame(width: geo.size.width - 2 * margin, alignment: .top)
            .padding(.horizontal, margin)
            .padding(.vertical, margin)
        }
        .foregroundColor(PadColor.text)
        .fullScreenCover(isPresented: $model.showXY) { XYPadView(model: model) }
        .fullScreenCover(isPresented: $model.showScratch) { ScratchScreen(model: model) }
        .overlay(alignment: .top) { ScratchPickBanner(model: model) }
        .overlay(alignment: .bottom) { DupesNoticeBanner(text: state.dupesNotice) }
        .modifier(ColumnMapHost(model: model))
        .modifier(DeckSheets(model: model))
    }
}

/// Mantener pulsado: avisa al tocar y al soltar (el stutter dura lo que dura el dedo).
struct HoldButton<Label: View>: View {
    let hold: (Bool) -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .opacity(pressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !pressed {
                        pressed = true
                        hold(true)
                    }
                }
                .onEnded { _ in
                    pressed = false
                    hold(false)
                })
    }
}

/// Forma de onda de un clip: barras simétricas, de 0 a 255 por tramo.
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

/// Dispara al tocar, no al soltar: con los dedos, la diferencia se nota.
struct TouchButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .opacity(pressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !pressed {
                        pressed = true
                        action()
                    }
                }
                .onEnded { _ in pressed = false })
    }
}

struct PadCell: View {
    let slot: RemoteState.Slot
    let hue: Double
    let playing: Bool
    let queued: Bool
    let stutter: Bool
    var compact = false
    var selected = false
    let action: () -> Void
    let hold: (Bool) -> Void
    /// «Cambiar por uno distinto» si el clip está marcado como casi igual (≈).
    var replace: (() -> Void)? = nil

    var body: some View {
        Group {
            if stutter && slot.status == "ready" {
                HoldButton(hold: hold) { content }
            } else {
                TouchButton(action: action) { content }
            }
        }
        .modifier(NearDuplicateMenu(slot: slot, compact: compact, replace: replace))
    }

    private var content: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(fill)
            if slot.status == "ready" {
                WaveShape(peaks: slot.waveBytes)
                    .fill(playing ? Color.black.opacity(0.18) : Color.lgVeil(0.12))
                    .padding(.horizontal, compact ? 4 : 6)
                    // Con letra grande, la onda baja para no pasar por encima del texto.
                    .padding(.top, (compact ? 19 : 34) * min(1.5, max(1, LGTextScale.shared.factor)))
                    .padding(.bottom, compact ? 4 : 6)
            }
            if slot.status != "empty" {
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.status == "loading" ? "analizando…" : slot.name)
                        .font(.lg(size: compact ? 11 : 13, weight: .semibold))
                        .lgFit(keep: 0.85)
                    // En el iPhone no cabe la segunda línea: la forma de onda dice más.
                    if !compact {
                        Text(slot.detail)
                            .font(.lg(size: 10).monospacedDigit())
                            .foregroundColor(playing ? Color.black.opacity(0.65) : PadColor.secondary)
                            .lgFit(keep: 0.85)
                    }
                }
                .foregroundColor(playing ? .black : PadColor.text)
                .padding(.horizontal, compact ? 5 : 8)
                .padding(.top, compact ? 4 : 7)
            }
            if queued { QueuedBorder() }
            if stutter && slot.status == "ready" {
                RoundedRectangle(cornerRadius: 6).stroke(PadColor.queued.opacity(0.5), lineWidth: 1)
            }
            if selected { SelectedPadMark() }
        }
    }

    private var fill: Color {
        switch slot.status {
        case "ready": return playing ? PadColor.playing
            : Color.lgHue(hue, saturation: LoopGridPalette.clipSaturation, brightness: LoopGridPalette.clipBrightness)
        case "loading": return Color.lgHue(hue, saturation: LoopGridPalette.loadingSaturation, brightness: LoopGridPalette.loadingBrightness)
        case "failed": return Color.lg(light: Color(red: 0.96, green: 0.74, blue: 0.72), dark: Color(red: 0.45, green: 0.15, blue: 0.14))
        default: return PadColor.empty
        }
    }
}

/// Borde que parpadea mientras el clip espera a su compás.
struct QueuedBorder: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let on = Int(ctx.date.timeIntervalSinceReferenceDate * 4) % 2 == 0
            RoundedRectangle(cornerRadius: 6).stroke(PadColor.queued.opacity(on ? 1 : 0.25), lineWidth: 2.5)
        }
    }
}

// MARK: - Barra superior

struct TopBar: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let meters: MetersModel
    @State private var bpmDrag: Double?
    @State private var showTextSize = false

    // Si la barra entera no cabe (iPad de 11", Autónomo con SEGUIR y la lupa, zoom de pantalla,
    // Stage Manager…), sale la compacta (menos hueco, sin el contador de compás) y luego la
    // estrecha (botones más estrechos, los mismos controles). Si ni esa cabe, se desliza de lado.
    // La barra nunca debe ser más ancha que la parrilla: ver el ancho fijo en PadView.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false, tight: false)
            row(compact: true, tight: false)
            row(compact: true, tight: true)
            ScrollView(.horizontal, showsIndicators: false) { row(compact: true, tight: true) }
        }
        // Fuera de las versiones de la barra: «Tamaño de letra…» del menú de la sesión.
        .modifier(TextScalePopover(show: $showTextSize))
    }

    @ViewBuilder private func row(compact: Bool, tight: Bool) -> some View {
        HStack(spacing: tight ? 3 : compact ? 6 : 12) {
            Menu {
                SessionMenuSections(model: model, sessions: state.sessions, current: state.title)
                Divider()
                Button(model.mode == .standalone ? "Guardar en el \(Device.name)" : "Guardar en el Mac") { model.send(.saveSession) }
                if model.mode == .standalone { HubMenuItems(); RecordMenuItems() }
                DeckMenuItems(model: model)
                Button("Ordenar columnas por intensidad") { model.send(.sortByDensity) }
                Toggle("Ordenar siempre por intensidad", isOn: Binding(
                    get: { state.autoSort ?? false },
                    set: { model.send(.param(target: "session/autosort", value: $0 ? 1 : 0)) }))
                Button("Mac y Launch Control…", systemImage: "dial.medium") { model.showLink = true }
                Button("Tamaño de letra (\(LGTextScale.shared.percentText))…", systemImage: "textformat.size") { showTextSize = true }
                Button(model.mode == .standalone ? "Cerrar" : "Desconectar", role: .destructive) { model.disconnect() }
            } label: {
                HStack(spacing: 6) {
                    Text(state.title + (state.dirty ? " — editada" : "")).lgFit()
                    Image(systemName: "chevron.down").font(.lgIcon(size: 12))
                }
                .font(.lg(size: 17, weight: .semibold))
                .foregroundColor(PadColor.text)
            }
            .frame(maxWidth: tight ? 70 : compact ? 90 : 150, alignment: .leading)

            // CLIPS (parrilla y mezclador) ↔ PADS (finger drumming, si el Mac sabe de pads) ↔ SCRATCH
            // (a pantalla completa, con lo que suena; sin nada sonando, se elige la pista dentro) ↔
            // PAISAJES (lo que ha sonado, si el Mac sabe de paisajes).
            let pages = ["CLIPS"] + (state.drums != nil ? ["PADS"] : []) + ["SCRATCH"] + (state.landscapes != nil ? ["PAISAJES"] : [])
            let current = model.showScratch ? "SCRATCH" : model.drumsPage ? "PADS" : model.scapesPage ? "PAISAJES" : "CLIPS"
            Segmented(options: pages, selected: pages.firstIndex(of: current) ?? 0,
                      width: tight ? (pages.count > 3 ? 46 : 54) : (pages.count > 3 ? 56 : 62)) { i in
                switch pages[i] {
                case "SCRATCH": model.openScratchPlaying()
                case "PADS": model.drumsPage = true; model.scapesPage = false
                case "PAISAJES": model.scapesPage = true; model.drumsPage = false
                default: model.drumsPage = false; model.scapesPage = false
                }
            }
            if state.drums != nil {
                // ARMAR un clip de la parrilla y TROCEAR: sus trozos a los pads.
                if model.gridPage {
                    SliceArmControls(player: model.player, slices: state.drums?.slices, height: 40, font: 13, compact: true) {
                        model.drumsPage = true
                    }
                }
            }

            if model.gridPage {
            HStack(spacing: 2) {
                // El botón dice qué hará un pad mantenido; la flecha elige el efecto (y lo enciende).
                let mode = PerformCatalog.entry(state.performMode ?? 0)
                TouchButton { model.stutterMode.toggle() } label: {
                    Text(mode.button).font(.lg(size: 12, weight: .heavy)).lgFit(min: 0.7)
                        .frame(width: tight ? 78 : 96, height: 40)
                        .background(model.stutterMode ? PadColor.queued : PadColor.panel)
                        .foregroundColor(model.stutterMode ? .black : PadColor.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                Menu {
                    Section("Repetir y tiempo") {
                        ForEach(PerformCatalog.all.filter { !$0.reorder }) { e in modeButton(e, current: mode.id) }
                    }
                    Section("Reordenar") {
                        ForEach(PerformCatalog.all.filter(\.reorder)) { e in modeButton(e, current: mode.id) }
                    }
                    ScratchMenuSection(model: model)
                } label: {
                    Image(systemName: "chevron.down").font(.lgIcon(size: 13, weight: .bold))
                        .frame(width: 30, height: 40)
                        .background(model.stutterMode ? PadColor.queued.opacity(0.7) : PadColor.panel)
                        .foregroundColor(model.stutterMode ? .black : PadColor.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            SelectButton(model: model, width: tight ? 62 : 74)
            }

            HStack(spacing: tight ? 4 : 12) {
                TouchButton { model.send(.play) } label: { icon("play.fill", width: tight ? 42 : 52) }
                TouchButton { model.send(.stopAll) } label: { icon("stop.fill", width: tight ? 42 : 52) }
                // ● REC: graba lo que suena (solo en Autónomo: en Mando suena el Mac).
                if model.mode == .standalone { RecordButton(width: tight ? 50 : compact ? 62 : 70) }
            }

            HStack(spacing: tight ? 2 : 6) {
                TouchButton { model.send(.setBpm((state.bpm - 1).rounded())) } label: { small("minus", width: tight ? 30 : 36) }
                Text(formatBpm(bpmDrag ?? state.bpm))
                    .font(.lg(size: 20, weight: .semibold).monospacedDigit())
                    .lgFit()
                    .frame(width: tight ? 58 : 70, height: 40)
                    .background(PadColor.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .gesture(DragGesture(minimumDistance: 4)
                        .onChanged { g in
                            // Arrastrar: 1 BPM cada 8 puntos, en horizontal o en vertical.
                            let d = (g.translation.width - g.translation.height) / 8
                            bpmDrag = min(220, max(40, (state.bpm + d).rounded()))
                        }
                        .onEnded { _ in
                            if let v = bpmDrag { model.send(.setBpm(v)) }
                            bpmDrag = nil
                        })
                TouchButton { model.send(.setBpm((state.bpm + 1).rounded())) } label: { small("plus", width: tight ? 30 : 36) }
            }
            // SEGUIR: escuchar la música de alrededor y ponerse a su ritmo (solo en Autónomo).
            if model.mode == .standalone { FollowButton(follow: model.follow, compact: compact) }

            if model.stutterMode && model.gridPage {
                // Tamaño del trozo a la vista y sin menús: se cambia con la otra mano mientras
                // los dedos siguen en los pads (un menú cancelaría esos toques).
                let current = state.stutterDivision ?? 0.25
                HStack(spacing: 2) {
                    ForEach([(2.0, "1/2"), (1.0, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32")], id: \.0) { d in
                        TouchButton { model.send(.param(target: "stutter/div", value: d.0)) } label: {
                            Text(d.1).font(.lg(size: 15, weight: d.0 == current ? .bold : .regular).monospacedDigit()).lgFit()
                                .frame(width: 54, height: 36)
                                .background(d.0 == current ? PadColor.queued : Color.clear)
                                .foregroundColor(d.0 == current ? .black : PadColor.text)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                .padding(2)
                .background(PadColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            } else {
            // Tonalidad en un solo botón («D menor»): tónica y modo en el mismo menú, para que la
            // barra quepa en el iPad de 11".
            Menu {
                Picker("Modo", selection: Binding(get: { state.keyMinor }, set: { model.send(.setKey(tonic: state.keyTonic, minor: $0)) })) {
                    Text("mayor").tag(false)
                    Text("menor").tag(true)
                }
                Divider()
                ForEach(0..<12, id: \.self) { pc in
                    Button(Self.notes[pc]) { model.send(.setKey(tonic: pc, minor: state.keyMinor)) }
                }
            } label: {
                Text("\(Self.notes[state.keyTonic]) \(state.keyMinor ? "menor" : "mayor")")
                    .font(.lg(size: 15, weight: .semibold)).lgFit().fixedSize()
                    .padding(.horizontal, 10).frame(height: 40).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .foregroundColor(PadColor.text)

            if !model.drumsPage {
            Menu {
                ForEach([(0.0, "Sin cuantizar"), (1, "1/4"), (2, "1/2"), (4, "1 compás"), (8, "2 compases")], id: \.0) { q in
                    Button(q.1) { model.send(.setQuantum(q.0)) }
                }
            } label: {
                Text(quantumName(state.quantum)).font(.lg(size: 15)).lgFit().fixedSize()
                    .padding(.horizontal, 10).frame(height: 40).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .foregroundColor(PadColor.text)
            }
            }

            Spacer(minLength: 0)
            SearchButton(model: model)
            SuggestButton(model: model)
            if !compact { Position(meters: meters, playing: state.playing) }
            // En Autónomo, la conexión y «? Aa ⓘ» van en la tira de los platos (`DeckStrip`): aquí no
            // cabían en un iPad de 11" y quedaban fuera de la pantalla.
            if !model.decksEnabled {
                TouchButton { model.showLink = true } label: { ConnectionBadge(model: model, meters: meters, narrow: tight) }
                    .accessibilityLabel("Mac y Launch Control")
                // «?» ayuda, «Aa» tamaño de letra, ⓘ versión
                HStack(spacing: 0) { HelpButton(width: tight ? 24 : 30); TextScaleButton(width: tight ? 26 : 30); AboutButton() }
            }
        }
    }

    static let notes = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    private func icon(_ name: String, width: CGFloat = 52) -> some View {
        Image(systemName: name).font(.lgIcon(size: 18))
            .frame(width: width, height: 40).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func small(_ name: String, width: CGFloat = 36) -> some View {
        Image(systemName: name).font(.lgIcon(size: 14, weight: .semibold))
            .frame(width: width, height: 40).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func modeButton(_ e: PerformCatalog.Entry, current: Int) -> some View {
        Button {
            model.send(.param(target: "perform/mode", value: Double(e.id)))
            model.stutterMode = true
        } label: {
            if e.id == current { Label(e.title, systemImage: "checkmark") } else { Text(e.title) }
        }
    }

    private func formatBpm(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }

    private func quantumName(_ q: Double) -> String {
        switch q {
        case 0: return "Libre"
        case 1: return "1/4"
        case 2: return "1/2"
        case 8: return "2 comp."
        default: return "1 comp."
        }
    }
}

struct Segmented: View {
    let options: [String]
    let selected: Int
    var width: CGFloat = 64
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                TouchButton { pick(i) } label: {
                    Text(options[i]).font(.lg(size: 14, weight: i == selected ? .semibold : .regular))
                        .lgFit(min: 0.6)
                        .frame(width: width, height: 36)
                        .background(i == selected ? Color.lgShade(0.3) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
            }
        }
        .padding(2)
        .background(PadColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

struct Position: View {
    @ObservedObject var meters: MetersModel
    let playing: Bool

    var body: some View {
        let s = meters.meters.sixteenth
        Text("\(s / 16 + 1).\(s / 4 % 4 + 1).\(s % 4 + 1)")
            .font(.lg(size: 20, weight: .medium).monospacedDigit())
            .lgFit()
            .foregroundColor(playing ? PadColor.text : PadColor.secondary)
            .frame(width: 84, alignment: .trailing)
    }
}

struct ConnectionBadge: View {
    @ObservedObject var model: PadModel
    @ObservedObject var meters: MetersModel
    /// Barra estrecha: solo el icono y «CPU n%», sin «Autónomo» ni el nombre del aparato.
    var narrow = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if model.transport == "ipad" {
                if narrow { Image(systemName: Device.symbol) } else {
                    Label("Autónomo", systemImage: Device.symbol).labelStyle(.titleAndIcon)
                }
                Text(narrow ? "CPU \(meters.meters.load)%" : "CPU \(Device.name) \(meters.meters.load)%").monospacedDigit()
            } else {
                HStack(spacing: 5) {
                    Image(systemName: model.transport == "wifi" ? "wifi" : "cable.connector")
                        .font(.lgIcon(size: 10)).foregroundColor(PadColor.playing)
                    Text(model.latencyMs.map { String(format: "%.0f ms", $0) } ?? "—").monospacedDigit()
                }
                Text(narrow ? "CPU \(meters.meters.load)%" : "CPU Mac \(meters.meters.load)%").monospacedDigit()
            }
        }
        .font(.lg(size: 11))
        .foregroundColor(PadColor.secondary)
        .lgFit()
        .frame(width: narrow ? 52 : 84, alignment: .trailing)
    }
}

// MARK: - Mezclador

struct MixerRow: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let meters: MetersModel
    let stripW: CGFloat
    let sceneW: CGFloat
    let gap: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(0..<8, id: \.self) { t in
                let track = state.tracks[t]
                VStack(spacing: 6) {
                    TouchButton { model.send(.stopTrack(track: t)) } label: {
                        Image(systemName: "stop.fill").font(.lgIcon(size: 12))
                            .foregroundColor(track.queuedSlot == -1 ? PadColor.queued : PadColor.secondary)
                            .frame(width: stripW, height: 30).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    Fader(db: track.volumeDb, meter: MeterSource(meters: meters, track: t)) { model.send(.setVolume(track: t, db: $0)) }
                        .frame(width: stripW)
                    HStack(spacing: 6) {
                        Toggle2(label: "M", on: track.mute, color: PadColor.mute) { model.send(.setMute(track: t, on: !track.mute)) }
                        Toggle2(label: "S", on: track.solo, color: PadColor.solo) { model.send(.setSolo(track: t, on: !track.solo)) }
                        PadFXButton(model: model, state: state, track: t)
                    }
                }
            }
            VStack(spacing: 6) {
                TouchButton { model.send(.stopAll) } label: {
                    Text("Parar todo").font(.lg(size: 12, weight: .semibold)).lgFit()
                        .frame(width: sceneW, height: 30).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 5))
                }
                Fader(db: state.masterDb, meter: MeterSource(meters: meters, track: -1)) { model.send(.setMaster(db: $0)) }
                    .frame(width: sceneW)
                Text("Master").font(.lg(size: 12)).lgFit().foregroundColor(PadColor.secondary).frame(height: 34)
            }
        }
    }
}

struct Toggle2: View {
    let label: String
    let on: Bool
    let color: Color
    let action: () -> Void

    var body: some View {
        TouchButton(action: action) {
            Text(label).font(.lg(size: 15, weight: .bold)).lgFit()
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(on ? color : PadColor.panel)
                .foregroundColor(on ? .black : PadColor.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }
}

struct MeterSource {
    let meters: MetersModel
    /// -1: master
    let track: Int
}

/// Fader vertical relativo, como los encoders del Push: arrastrar desde cualquier punto
/// no salta al dedo, mueve desde donde estaba. Tocar el valor lo deja en 0 dB.
struct Fader: View {
    let db: Double
    let meter: MeterSource
    let change: (Double) -> Void
    @State private var startPos: Double?
    @State private var local: Double?
    @State private var lastSent = Date.distantPast

    var body: some View {
        let value = local ?? db
        VStack(spacing: 2) {
            GeometryReader { geo in
                let h = geo.size.height
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 5).fill(PadColor.panel)
                    RoundedRectangle(cornerRadius: 5).fill(Color.lgShade(0.28))
                        .frame(height: max(4, h * Self.position(value)))
                    HStack {
                        Spacer()
                        Meter(source: meter).frame(width: 5).padding(.vertical, 3).padding(.trailing, 4)
                    }
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let start = startPos ?? Self.position(db)
                        startPos = start
                        let p = min(1, max(0, start - g.translation.height / h))
                        let v = (Self.db(p) * 2).rounded() / 2
                        local = v
                        // Como mucho 40 envíos por segundo; el último siempre sale al soltar.
                        if Date().timeIntervalSince(lastSent) > 0.025 {
                            lastSent = Date()
                            change(v)
                        }
                    }
                    .onEnded { _ in
                        if let v = local { change(v) }
                        startPos = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { local = nil }
                    })
            }
            Text(value <= -60 ? "-∞" : String(format: "%.1f dB", value))
                .font(.lg(size: 11).monospacedDigit())
                .lgFit()
                .foregroundColor(PadColor.secondary)
                .frame(height: 14 * min(1.6, max(1, LGTextScale.shared.factor)))
                .onTapGesture { change(0) }
        }
    }

    /// Escala del fader: los últimos 30 dB ocupan el 80 % del recorrido, como en una mesa.
    static func position(_ db: Double) -> Double {
        if db <= -60 { return 0 }
        if db < -24 { return (db + 60) / 36 * 0.2 }
        return 0.2 + (min(db, 6) + 24) / 30 * 0.8
    }

    static func db(_ p: Double) -> Double {
        if p <= 0.001 { return -60 }
        if p < 0.2 { return p / 0.2 * 36 - 60 }
        return (p - 0.2) / 0.8 * 30 - 24
    }
}

struct Meter: View {
    @ObservedObject var meters: MetersModel
    let track: Int

    init(source: MeterSource) {
        meters = source.meters
        track = source.track
    }

    var body: some View {
        let db = track < 0 ? meters.meters.masterDb : (track < meters.meters.peaksDb.count ? meters.meters.peaksDb[track] : -60)
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.lgShade(0.2))
                Capsule().fill(db >= -2 ? PadColor.queued : PadColor.playing)
                    .frame(height: geo.size.height * max(0, min(1, Double(db + 48) / 48)))
            }
        }
    }
}


// MARK: - Efectos

/// Los efectos salen del catálogo compartido con el Mac (`EffectCatalog`).
enum PadEffects {
    static var selectable: [EffectCatalog.Entry] { EffectCatalog.all }
}

struct PadFXButton: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let track: Int
    @State private var open = false

    var body: some View {
        let fx = state.effects?[track] ?? []
        let active = fx.contains { $0.kind != 0 && $0.amount > 0 && $0.isOn }
        TouchButton { open = true } label: {
            Text("FX").font(.lg(size: 13, weight: .bold)).lgFit()
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(active ? Color(hue: PadColor.hue(track), saturation: 0.5, brightness: 0.75) : PadColor.panel)
                .foregroundColor(active ? .black : PadColor.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .modifier(FXPresentation(open: $open) { PadFXPanel(model: model, track: track) })
        .onChange(of: model.xySelection.count) { _, n in if n == 2 { open = false } }
        .onAppear {
            // Pruebas: `-showfx N` abre el panel de la pista N al arrancar, para capturarlo.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-showfx"), i + 1 < args.count, Int(args[i + 1]) == track + 1 { open = true }
        }
    }
}

/// iPad: popover junto al botón. iPhone: pantalla completa (un popover no cabe a lo alto
/// y el Pro Max en horizontal no lo convierte solo en hoja).
struct FXPresentation<Panel: View>: ViewModifier {
    @Binding var open: Bool
    @ViewBuilder let panel: () -> Panel

    func body(content: Content) -> some View {
        if Device.isPhone {
            content.fullScreenCover(isPresented: $open, content: panel)
        } else {
            content.popover(isPresented: $open, arrowEdge: .bottom, content: panel)
        }
    }
}

/// Los 3 efectos de una pista: un knob por hueco y, al lado, los efectos para elegir.
struct PadFXPanel: View {
    @ObservedObject var model: PadModel
    let track: Int
    @Environment(\.dismiss) private var dismiss
    private let compact = Device.isPhone

    var body: some View {
        if compact {
            ScrollView { panel }
                .background(PadColor.background.ignoresSafeArea())
                                .statusBarHidden()
        } else {
            panel
        }
    }

    private var panel: some View {
        let fx = model.state?.effects?[track] ?? []
        return VStack(alignment: .leading, spacing: compact ? 10 : 18) {
            HStack {
                Text("Efectos · \(model.state?.tracks[track].name ?? "")").font(.lg(size: 18, weight: .semibold))
                if compact {
                    Spacer()
                    TouchButton { dismiss() } label: {
                        Text("Listo").font(.lg(size: 16, weight: .semibold))
                            .padding(.horizontal, 16).frame(height: 36).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            ForEach(0..<3, id: \.self) { slot in
                let e = slot < fx.count ? fx[slot] : RemoteState.Effect(kind: 0, amount: 0)
                let ref = PadModel.FXRef(track: track, slot: slot)
                let xy = model.xySelection.firstIndex(of: ref)
                HStack(alignment: .center, spacing: compact ? 10 : 16) {
                    VStack(spacing: compact ? 6 : 8) {
                        TouchButton { model.send(.param(target: "fx/\(track)/\(slot)/on", value: e.isOn ? 0 : 1)) } label: {
                            Image(systemName: "power").font(.lgIcon(size: 16, weight: .bold))
                                .frame(width: 44, height: compact ? 30 : 34)
                                .background(e.isOn ? Color(hue: EffectCatalog.hue(e.kind), saturation: 0.5, brightness: 0.8) : PadColor.panel)
                                .foregroundColor(e.isOn ? .black : PadColor.secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        TouchButton { model.toggleXY(ref) } label: {
                            Text(xy.map { $0 == 0 ? "X" : "Y" } ?? "2D").font(.lg(size: 13, weight: .heavy))
                                .frame(width: 44, height: compact ? 30 : 34)
                                .background(xy != nil ? PadColor.solo : PadColor.panel)
                                .foregroundColor(xy != nil ? .black : PadColor.secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    PadKnob(value: e.amount, hue: EffectCatalog.hue(e.kind), enabled: e.kind != 0 && e.isOn) {
                        model.send(.param(target: "fx/\(track)/\(slot)/amount", value: $0))
                    }
                    .frame(width: compact ? 62 : 72, height: compact ? 62 : 72)
                    // 15 efectos: rejilla de 5 columnas, y "—" al lado.
                    let options = PadEffects.selectable
                    VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                        ForEach(0..<((options.count + 4) / 5), id: \.self) { row in
                            HStack(spacing: compact ? 4 : 6) {
                                ForEach(options[(row * 5)..<min(options.count, row * 5 + 5)], id: \.id) { k in
                                    chip(k.title, selected: k.id == e.kind, hue: k.hue) {
                                        model.send(.param(target: "fx/\(track)/\(slot)/kind", value: Double(k.id)))
                                    }
                                }
                            }
                        }
                    }
                    chip("—", selected: e.kind == 0, hue: nil) {
                        model.send(.param(target: "fx/\(track)/\(slot)/kind", value: 0))
                    }
                }
            }
            Text("Arrastra el knob arriba o abajo; toca el número para dejarlo a cero. ⏻ enciende o apaga el efecto; 2D lo lleva al Pad 2D (con dos elegidos, sale el pad).")
                .font(.lg(size: 12))
                .foregroundColor(PadColor.secondary)
        }
        .padding(compact ? 16 : 24)
        .foregroundColor(PadColor.text)
        .background(PadColor.background)
            }

    private func chip(_ title: String, selected: Bool, hue: Double?, action: @escaping () -> Void) -> some View {
        TouchButton(action: action) {
            Text(title)
                .font(.lg(size: compact ? 13 : 14, weight: selected ? .semibold : .regular))
                .lgFit(min: 0.8)
                .frame(width: compact ? 88 : 96, height: compact ? 32 : 38)
                .background(selected ? (hue.map { Color(hue: $0, saturation: 0.5, brightness: 0.8) } ?? Color.lgShade(0.4)) : PadColor.panel)
                .foregroundColor(selected ? .black : PadColor.text)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Pad 2D: el efecto X con el dedo en horizontal y el Y en vertical, a la vez.
struct XYPadView: View {
    @ObservedObject var model: PadModel
    @State private var local: CGPoint?
    @State private var lastSent = Date.distantPast

    var body: some View {
        let refs = model.xySelection
        let fx = model.state?.effects
        let value = { (r: PadModel.FXRef) -> RemoteState.Effect in
            fx.flatMap { r.track < $0.count && r.slot < $0[r.track].count ? $0[r.track][r.slot] : nil } ?? .init(kind: 0, amount: 0)
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                TouchButton { model.closeXY() } label: {
                    Label("Volver", systemImage: "chevron.left").font(.lg(size: 17, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 44).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                ForEach(Array(refs.enumerated()), id: \.offset) { i, r in
                    let e = value(r)
                    TouchButton { model.send(.param(target: "fx/\(r.track)/\(r.slot)/on", value: e.isOn ? 0 : 1)) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "power")
                            Text("\(i == 0 ? "X" : "Y") · \(model.state?.tracks[r.track].name ?? "") · \(EffectCatalog.title(e.kind)) \(Int((e.amount * 100).rounded()))%")
                        }
                        .font(.lg(size: 15, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 44)
                        .background(e.isOn ? Color(hue: EffectCatalog.hue(e.kind), saturation: 0.5, brightness: 0.8) : PadColor.panel)
                        .foregroundColor(e.isOn ? .black : PadColor.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                Spacer()
            }
            GeometryReader { geo in
                // El punto (44 de diámetro) no se sale por los bordes: recorrido 22 puntos hacia dentro.
                let inset: CGFloat = 22
                let size = CGSize(width: geo.size.width - 2 * inset, height: geo.size.height - 2 * inset)
                let x = local?.x ?? CGFloat(refs.first.map { value($0).amount } ?? 0)
                let y = local?.y ?? CGFloat(refs.count > 1 ? value(refs[1]).amount : 0)
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(PadColor.panel).padding(-inset)
                    Path { p in
                        for k in 1..<4 {
                            let f = CGFloat(k) / 4
                            p.move(to: CGPoint(x: size.width * f, y: 0)); p.addLine(to: CGPoint(x: size.width * f, y: size.height))
                            p.move(to: CGPoint(x: 0, y: size.height * f)); p.addLine(to: CGPoint(x: size.width, y: size.height * f))
                        }
                    }
                    .stroke(Color.lgVeil(0.06), lineWidth: 1)
                    Path { p in
                        p.move(to: CGPoint(x: x * size.width, y: 0)); p.addLine(to: CGPoint(x: x * size.width, y: size.height))
                        p.move(to: CGPoint(x: 0, y: (1 - y) * size.height)); p.addLine(to: CGPoint(x: size.width, y: (1 - y) * size.height))
                    }
                    .stroke(PadColor.solo.opacity(0.35), lineWidth: 1.5)
                    Circle().fill(PadColor.solo)
                        .frame(width: 44, height: 44)
                        .position(x: x * size.width, y: (1 - y) * size.height)
                }
                .frame(width: size.width, height: size.height)
                .offset(x: inset, y: inset)
                .contentShape(Rectangle().inset(by: -inset))
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let p = CGPoint(x: min(1, max(0, g.location.x / size.width)), y: min(1, max(0, 1 - g.location.y / size.height)))
                        local = p
                        if Date().timeIntervalSince(lastSent) > 0.025 {
                            lastSent = Date()
                            send(p, refs)
                        }
                    }
                    .onEnded { _ in
                        if let p = local { send(p, refs) }
                        local = nil
                    })
            }
        }
        .padding(24)
        .foregroundColor(PadColor.text)
        .background(PadColor.background.ignoresSafeArea())
                .statusBarHidden()
    }

    private func send(_ p: CGPoint, _ refs: [PadModel.FXRef]) {
        if let a = refs.first { model.send(.param(target: "fx/\(a.track)/\(a.slot)/amount", value: Double(p.x))) }
        if refs.count > 1 { model.send(.param(target: "fx/\(refs[1].track)/\(refs[1].slot)/amount", value: Double(p.y))) }
    }
}

/// Knob relativo: arrastrar arriba/abajo (200 puntos = de 0 a 1). Sigue al dedo al momento.
struct PadKnob: View {
    let value: Double
    let hue: Double
    let enabled: Bool
    let change: (Double) -> Void
    @State private var start: Double?
    @State private var local: Double?
    @State private var lastSent = Date.distantPast

    var body: some View {
        let v = local ?? value
        let color = enabled ? Color(hue: hue, saturation: 0.55, brightness: 0.9) : PadColor.secondary
        ZStack {
            Circle().trim(from: 0, to: 0.75)
                .stroke(PadColor.panel, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: 0.75 * v)
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(135))
            Text("\(Int((v * 100).rounded()))")
                .font(.lg(size: 17, weight: .semibold).monospacedDigit())
                .onTapGesture { if enabled { change(0) } }
        }
        .padding(5)
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.45)
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { g in
                guard enabled else { return }
                let s = start ?? value
                start = s
                let nv = min(1, max(0, s - g.translation.height / 200))
                local = nv
                if Date().timeIntervalSince(lastSent) > 0.03 {
                    lastSent = Date()
                    change(nv)
                }
            }
            .onEnded { _ in
                if let l = local { change(l) }
                start = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { local = nil }
            })
    }
}
