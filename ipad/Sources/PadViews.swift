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
                    // Log in Library/Caches/Logs/pad-<fecha>.jsonl (retrieved with devicectl copy from).
                    Trace.shared.open(tag: "pad")
                    if args.contains("-autotest-standalone") || args.contains("-autotest-hub") || args.contains("-autotest-platos") { model.mode = .standalone }
                    model.start()
                    if args.contains("-autotest") { AutoTest.run(model) }
                    if args.contains("-autotest-standalone"), let host = UserDefaults.standard.string(forKey: "host") {
                        AutoTest.runStandalone(model, host: host, port: UserDefaults.standard.integer(forKey: "port"))
                    }
                    // `-autotest-hub -hub URL -hubtoken T`: against a test hub (`HubAutoTest.swift`).
                    if args.contains("-autotest-hub") { AutoTest.runHub(model) }
                    // Screenshots: `-open NOMBRE` opens in Standalone (muted) a session on the device;
                    // with `-rec`, it starts recording after 4 s (● REC with its time). `-grabaciones`
                    // opens the list of recordings.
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
                    // `-autotest-platos -hub URL -hubtoken T [-shots]`: only the two decks (`PlatosAutoTest.swift`).
                    if args.contains("-autotest-platos") { AutoTest.runPlatos(model) }
                }
        }
    }
}

/// Palette: dark neutrals; each track's colour only on its clips; green for what's playing.
enum PadColor {
    // Greys that follow the system (light or dark): `Adaptive.swift` in LoopGridPadsUI.
    static let background = Color.lgShade(0.07)
    static let panel = Color.lgShade(0.13)
    static let empty = Color.lgShade(0.11)
    static let text = Color.lg(light: Color(white: 0.10), dark: Color(white: 0.93))
    static let secondary = Color.lg(light: Color(white: 0.40), dark: Color(white: 0.55))
    static let playing = Color(red: 0.38, green: 0.80, blue: 0.43)
    static let queued = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let mute = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let solo = Color(red: 0.38, green: 0.64, blue: 0.98)

    /// One hue per track, with no greens: green means "playing".
    static func hue(_ track: Int) -> Double { LoopGridPalette.hue(track) } // same table as the Mac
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
        // Text without its own font also follows the chosen text size (`TextScale.swift`).
        .font(.lg(.body))
        .modifier(MashupSheetHost(model: model))
        .modifier(RecordingsSheetHost())
        .modifier(LinkSheetHost(model: model))
    }
}

// MARK: - Connection

struct ConnectView: View {
    @ObservedObject var model: PadModel

    var body: some View {
        // With many copied sessions, the list doesn't fit: it scrolls.
        ScrollView {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text(Device.appName).font(.lg(size: Device.isPhone ? 26 : 34, weight: .bold))
            VStack(alignment: .leading, spacing: 10) {
                Text("Mode").font(.lg(.headline)).foregroundColor(PadColor.secondary)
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
                    Text("Macs with LoopGrid on this network").font(.lg(.headline)).foregroundColor(PadColor.secondary)
                    if model.found.isEmpty {
                        Text("Searching… Open LoopGrid on the Mac and connect both to the same Wi-Fi.")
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
        case .connecting(let name): Label("Connecting to \(name)…", systemImage: "antenna.radiowaves.left.and.right")
        case .failed(let e): Label("Could not connect: \(e)", systemImage: "exclamationmark.triangle").foregroundColor(PadColor.queued)
        case .connected(let name): Label("Connected to \(name), waiting for the session…", systemImage: "checkmark.circle")
        default: EmptyView()
        }
    }
}

/// Standalone mode: sessions already copied (tap) and Macs to copy from.
struct StandaloneSection: View {
    @ObservedObject var model: PadModel

    var body: some View {
        // SONGS, SESSIONS and MASHUPS (`StartViews.swift`).
        SessionPicker(model: model)
        VStack(alignment: .leading, spacing: 10) {
            Text("Copy sessions and samples from the Mac").font(.lg(.headline)).foregroundColor(PadColor.secondary)
            if model.usbAvailable {
                row("Mac by cable", icon: "cable.connector", trailing: "arrow.down.circle") { model.sync(from: nil, name: "the Mac") }
            }
            ForEach(model.found) { mac in
                row(mac.name, icon: "desktopcomputer", trailing: "arrow.down.circle") { model.sync(from: mac.endpoint, name: mac.name) }
            }
            if model.found.isEmpty && !model.usbAvailable {
                Text("Open LoopGrid on the Mac (same Wi-Fi or with the cable) to copy what it has saved.")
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
            Label("Mac and Launch Control: play the same song together…", systemImage: "link").font(.lg(.title3))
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

// MARK: - Main screen

struct PadView: View {
    @ObservedObject var model: PadModel
    let state: RemoteState

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 6
            // Margin of 18: the iPad screen's rounded corners were eating the edges.
            let margin: CGFloat = 18
            let sceneW: CGFloat = 86
            let padW = (geo.size.width - 2 * margin - sceneW - 8 * gap) / 8
            let topH: CGFloat = 52, headH: CGFloat = 24, mixerH: CGFloat = 176
            // Two decks (Standalone): "A: song · B: song" on top and, with both, the crossfader below.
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
                        // The MORPHING crossfader, live with the meters.
                        .environment(\.lgMorphLive) { [metersModel = model.metersModel] in metersModel.meters.morph }
                        .environment(\.lgOpenClips) { id in
                            if state.landscapes?.current != id { model.send(RemoteLandscapes.launch(id)) }
                            model.scapesPage = false
                        }
                        .frame(height: geo.size.height - topH - gap - 2 * margin - stripH)
                } else {
                // Deck A's grid and, by swiping, deck B's (`DeckViews.swift`); `state` is each page's deck's.
                DeckPager(model: model, width: geo.size.width - 2 * margin, height: headH + gap + 8 * padH + 7 * gap) { state in
                HStack(spacing: gap) {
                    ForEach(0..<8, id: \.self) { t in
                        Text(state.tracks[t].name)
                            .font(.lg(size: 13, weight: .semibold))
                            .lgFit()
                            .frame(width: padW, height: headH)
                            .background(PadColor.panel)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(alignment: .bottom) { SequenceMark(run: state.grid?.running[t]) }
                            .modifier(ColumnMapTrigger(model: model, track: t)) // hold: map of the column
                            .modifier(SequenceTrigger(model: model, state: state, track: t)) // tap: sequences
                    }
                    if state.auto != nil {
                    AutoHeader(model: model, state: state, width: sceneW, height: headH)
                    } else {
                    Text("Scenes").font(.lg(size: 12, weight: .semibold)).lgFit().foregroundColor(PadColor.secondary)
                        .frame(width: sceneW, height: headH)
                    }
                }
                HStack(alignment: .top, spacing: gap) {
                    ForEach(0..<8, id: \.self) { t in
                        VStack(spacing: gap) {
                            ForEach(0..<8, id: \.self) { s in
                                PadCell(slot: ShortNames.slot(state.slots[t][s], title: state.title), hue: PadColor.hue(t),
                                        playing: state.tracks[t].playingSlot == s,
                                        queued: state.tracks[t].queuedSlot == s,
                                        stutter: model.stutterMode && !model.selectMode,
                                        selected: model.selection.contains(track: t, scene: s),
                                        dimmed: state.grid?.passes(track: t, scene: s) == false,
                                        clock: state.grid?.clocks[t], beats: model.beatClock,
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
                                .overlay(SliceArmMark(slices: state.drums?.slices, track: t, scene: s)) // armed / in PADS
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
            // Fixed width: no child (the top bar) can widen the column. If the bar
            // didn't fit, the VStack grew, centred the grid and mixer further right and
            // left a gap on the left (11" iPad in Standalone).
            .frame(width: geo.size.width - 2 * margin, alignment: .top)
            .padding(.horizontal, margin)
            .padding(.vertical, margin)
        }
        .foregroundColor(PadColor.text)
        .fullScreenCover(isPresented: $model.showXY) { XYPadView(model: model) }
        .fullScreenCover(isPresented: $model.showScratch) { ScratchScreen(model: model) }
        .overlay(alignment: .top) { ScratchPickBanner(model: model) }
        .overlay(alignment: .bottom) { DupesNoticeBanner(text: state.cloneNotice ?? state.dupesNotice) }
        .modifier(ColumnMapHost(model: model))
        .modifier(DeckSheets(model: model))
    }
}

/// Press and hold: reports touch down and release (the stutter lasts as long as the finger).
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

/// Waveform of a clip: symmetrical bars, 0 to 255 per segment.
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

/// Fires on touch, not on release: with fingers, the difference shows.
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
    /// Doesn't pass the filters: dimmed, but it can be launched.
    var dimmed = false
    /// Where its track is (nil: unknown) and the beat the bar moves with.
    var clock: RemoteGrid.Clock? = nil
    var beats: BeatFollow? = nil
    let action: () -> Void
    let hold: (Bool) -> Void
    /// "Swap for a different one" if the clip is marked as a near duplicate (≈).
    var replace: (() -> Void)? = nil

    var body: some View {
        Group {
            if stutter && slot.status == "ready" {
                HoldButton(hold: hold) { content }
            } else {
                TouchButton(action: action) { content }
            }
        }
        .opacity(dimmed && !playing && !queued && slot.status != "empty" ? 0.28 : 1)
        .modifier(NearDuplicateMenu(slot: slot, compact: compact, replace: replace))
    }

    private var content: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(fill)
            if slot.status == "ready" {
                WaveShape(peaks: slot.waveBytes)
                    .fill(playing ? Color.black.opacity(0.18) : Color.lgVeil(0.12))
                    .padding(.horizontal, compact ? 4 : 6)
                    // With large text, the waveform moves down so it doesn't run over the text.
                    .padding(.top, (compact ? 19 : 34) * min(1.5, max(1, LGTextScale.shared.factor)))
                    .padding(.bottom, compact ? 4 : 6)
            }
            if slot.status != "empty" {
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.status == "loading" ? "analyzing…" : slot.name)
                        .font(.lg(size: compact ? 11 : 13, weight: .semibold))
                        .lgFit(keep: 0.85)
                    // On the iPhone there's no room for the second line: the waveform says more.
                    if !compact {
                        ClipDetail(detail: slot.detail, playing: playing, queued: queued, clock: clock, beats: beats)
                            .font(.lg(size: 10).monospacedDigit())
                            .foregroundColor(playing ? Color.black.opacity(0.65) : PadColor.secondary)
                            .lgFit(keep: 0.85)
                    }
                }
                .foregroundColor(playing ? .black : PadColor.text)
                .padding(.horizontal, compact ? 5 : 8)
                .padding(.top, compact ? 4 : 7)
            }
            if let clock, let beats, playing || queued {
                ClipProgress(playing: playing, clock: clock, beats: beats).frame(maxHeight: .infinity, alignment: .bottom)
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

/// Border that blinks while the clip waits for its bar.
struct QueuedBorder: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            let on = Int(ctx.date.timeIntervalSinceReferenceDate * 4) % 2 == 0
            RoundedRectangle(cornerRadius: 6).stroke(PadColor.queued.opacity(on ? 1 : 0.25), lineWidth: 2.5)
        }
    }
}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let meters: MetersModel
    @State private var bpmDrag: Double?
    @State private var showTextSize = false

    // If the whole bar doesn't fit (11" iPad, Standalone with FOLLOW and search, screen zoom,
    // Stage Manager…), the compact one appears (less spacing, no bar counter) and then the
    // narrow one (narrower buttons, same controls). If even that doesn't fit, it scrolls sideways.
    // The bar must never be wider than the grid: see the fixed width in PadView.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false, tight: false)
            row(compact: true, tight: false)
            row(compact: true, tight: true)
            ScrollView(.horizontal, showsIndicators: false) { row(compact: true, tight: true) }
        }
        // Outside the bar's variants: "Text size…" in the session menu.
        .modifier(TextScalePopover(show: $showTextSize))
    }

    @ViewBuilder private func row(compact: Bool, tight: Bool) -> some View {
        HStack(spacing: tight ? 3 : compact ? 6 : 12) {
            Menu {
                SessionMenuSections(model: model, sessions: state.sessions, current: state.title)
                Divider()
                Button(model.mode == .standalone ? "Save on the \(Device.name)" : "Save on the Mac") { model.send(.saveSession) }
                if model.mode == .standalone { HubMenuItems(); RecordMenuItems() }
                DeckMenuItems(model: model)
                Button("Sort columns by intensity") { model.send(.sortByDensity) }
                Toggle("Always sort by intensity", isOn: Binding(
                    get: { state.autoSort ?? false },
                    set: { model.send(.param(target: "session/autosort", value: $0 ? 1 : 0)) }))
                Button("Mac and Launch Control…", systemImage: "dial.medium") { model.showLink = true }
                Button("Text size (\(LGTextScale.shared.percentText))…", systemImage: "textformat.size") { showTextSize = true }
                Button(model.mode == .standalone ? "Close" : "Disconnect", role: .destructive) { model.disconnect() }
            } label: {
                HStack(spacing: 6) {
                    Text(state.title + (state.dirty ? " — edited" : "")).lgFit()
                    Image(systemName: "chevron.down").font(.lgIcon(size: 12))
                }
                .font(.lg(size: 17, weight: .semibold))
                .foregroundColor(PadColor.text)
            }
            .frame(maxWidth: tight ? 70 : compact ? 90 : 150, alignment: .leading)

            // CLIPS (grid and mixer) ↔ PADS (finger drumming, if the Mac knows about pads) ↔ SCRATCH
            // (full screen, with what's playing; with nothing playing, the track is picked inside) ↔
            // LANDSCAPES (what has played, if the Mac knows about landscapes).
            let pages = ["CLIPS"] + (state.drums != nil ? ["PADS"] : []) + ["SCRATCH"] + (state.landscapes != nil ? ["LANDSCAPES"] : [])
            let current = model.showScratch ? "SCRATCH" : model.drumsPage ? "PADS" : model.scapesPage ? "LANDSCAPES" : "CLIPS"
            Segmented(options: pages, selected: pages.firstIndex(of: current) ?? 0,
                      width: tight ? (pages.count > 3 ? 46 : 54) : (pages.count > 3 ? 56 : 62)) { i in
                switch pages[i] {
                case "SCRATCH": model.openScratchPlaying()
                case "PADS": model.drumsPage = true; model.scapesPage = false
                case "LANDSCAPES": model.scapesPage = true; model.drumsPage = false
                default: model.drumsPage = false; model.scapesPage = false
                }
            }
            if state.drums != nil {
                // ARM a grid clip and SLICE: its slices to the pads.
                if model.gridPage {
                    SliceArmControls(player: model.player, slices: state.drums?.slices, height: 40, font: 13, compact: true) {
                        model.drumsPage = true
                    }
                }
            }

            if model.gridPage {
            HStack(spacing: 2) {
                // The button says what a held pad will do; the arrow picks the effect (and turns it on).
                let mode = PerformCatalog.entry(state.performMode ?? 0)
                TouchButton { model.stutterMode.toggle() } label: {
                    Text(mode.button).font(.lg(size: 12, weight: .heavy)).lgFit(min: 0.7)
                        .frame(width: tight ? 78 : 96, height: 40)
                        .background(model.stutterMode ? PadColor.queued : PadColor.panel)
                        .foregroundColor(model.stutterMode ? .black : PadColor.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                Menu {
                    Section("Repeat and time") {
                        ForEach(PerformCatalog.all.filter { !$0.reorder }) { e in modeButton(e, current: mode.id) }
                    }
                    Section("Reorder") {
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
            // With STUTTER, its sizes take up the bar: here, just the icon.
            FilterButton(model: model, width: tight ? (model.stutterMode ? 44 : 80) : compact ? 84 : 104)
            }

            HStack(spacing: tight ? 4 : 12) {
                TouchButton { model.send(.play) } label: { icon("play.fill", width: tight ? 42 : 52) }
                TouchButton { model.send(.stopAll) } label: { icon("stop.fill", width: tight ? 42 : 52) }
                // ● REC: records what's playing (Standalone only: in Remote the Mac plays).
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
                            // Drag: 1 BPM every 8 points, horizontally or vertically.
                            let d = (g.translation.width - g.translation.height) / 8
                            bpmDrag = min(220, max(40, (state.bpm + d).rounded()))
                        }
                        .onEnded { _ in
                            if let v = bpmDrag { model.send(.setBpm(v)) }
                            bpmDrag = nil
                        })
                TouchButton { model.send(.setBpm((state.bpm + 1).rounded())) } label: { small("plus", width: tight ? 30 : 36) }
            }
            // FOLLOW: listen to the music around and fall in with its rhythm (Standalone only).
            if model.mode == .standalone { FollowButton(follow: model.follow, compact: compact) }

            if model.stutterMode && model.gridPage {
                // Slice size in view and without menus: changed with the other hand while
                // the fingers stay on the pads (a menu would cancel those touches).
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
            // Key in a single button ("D minor"): tonic and mode in the same menu, so that the
            // bar fits on the 11" iPad.
            Menu {
                Picker("Mode", selection: Binding(get: { state.keyMinor }, set: { model.send(.setKey(tonic: state.keyTonic, minor: $0)) })) {
                    Text("major").tag(false)
                    Text("minor").tag(true)
                }
                Divider()
                ForEach(0..<12, id: \.self) { pc in
                    Button(Self.notes[pc]) { model.send(.setKey(tonic: pc, minor: state.keyMinor)) }
                }
            } label: {
                Text("\(Self.notes[state.keyTonic]) \(state.keyMinor ? "minor" : "major")")
                    .font(.lg(size: 15, weight: .semibold)).lgFit().fixedSize()
                    .padding(.horizontal, 10).frame(height: 40).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .foregroundColor(PadColor.text)

            if !model.drumsPage {
            Menu {
                ForEach([(0.0, "No quantize"), (1, "1/4"), (2, "1/2"), (4, "1 bar"), (8, "2 bars")], id: \.0) { q in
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
            // In Standalone, the connection and "? Aa ⓘ" go in the deck strip (`DeckStrip`): here they
            // didn't fit on an 11" iPad and ended up off screen.
            if !model.decksEnabled {
                TouchButton { model.showLink = true } label: { ConnectionBadge(model: model, meters: meters, narrow: tight) }
                    .accessibilityLabel("Mac and Launch Control")
                // "?" help, "Aa" text size, ⓘ version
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
        case 0: return "Free"
        case 1: return "1/4"
        case 2: return "1/2"
        case 8: return "2 bars"
        default: return "1 bar"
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
    /// Narrow bar: just the icon and "CPU n%", without "Standalone" or the device name.
    var narrow = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if model.transport == "ipad" {
                if narrow { Image(systemName: Device.symbol) } else {
                    Label("Standalone", systemImage: Device.symbol).labelStyle(.titleAndIcon)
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

// MARK: - Mixer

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
                    Text("Stop all").font(.lg(size: 12, weight: .semibold)).lgFit()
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

/// Relative vertical fader, like the Push encoders: dragging from any point
/// doesn't jump to the finger, it moves from where it was. Tapping the value sets it to 0 dB.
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
                        // At most 40 sends per second; the last one always goes out on release.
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

    /// Fader scale: the last 30 dB take up 80% of the travel, as on a mixing desk.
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


// MARK: - Effects

/// The effects come from the catalogue shared with the Mac (`EffectCatalog`).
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
        // Straight to the 2D surface; the panel only if the track does not have two effects to move.
        TouchButton { if !model.openXY(track) { open = true } } label: {
            Text("FX").font(.lg(size: 13, weight: .bold)).lgFit()
                .frame(maxWidth: .infinity).frame(height: 34)
                .background(active ? Color(hue: PadColor.hue(track), saturation: 0.5, brightness: 0.75) : PadColor.panel)
                .foregroundColor(active ? .black : PadColor.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .modifier(FXPresentation(open: $open) { PadFXPanel(model: model, track: track) })
        .onAppear {
            // Tests: `-showfx N` opens track N's panel at startup, to screenshot it.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-showfx"), i + 1 < args.count, Int(args[i + 1]) == track + 1 { open = true }
        }
    }
}

/// iPad: popover next to the button. iPhone: full screen (a popover doesn't fit in height
/// and the Pro Max in landscape doesn't turn it into a sheet by itself).
struct FXPresentation<Panel: View>: ViewModifier {
    @Binding var open: Bool
    var edge = Edge.bottom
    @ViewBuilder let panel: () -> Panel

    func body(content: Content) -> some View {
        if Device.isPhone {
            content.fullScreenCover(isPresented: $open, content: panel)
        } else {
            content.popover(isPresented: $open, arrowEdge: edge, content: panel)
        }
    }
}

/// A track's 3 effects: one knob per slot and, beside them, the effects to choose.
struct PadFXPanel: View {
    @ObservedObject var model: PadModel
    let track: Int
    /// Opened from the 2D surface: closing it is enough to go back there.
    var onSurface = false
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
        let pad = model.fxPad(track)
        return VStack(alignment: .leading, spacing: compact ? 10 : 18) {
            HStack {
                Text("Effects · \(model.state?.tracks[track].name ?? "")").font(.lg(size: 18, weight: .semibold))
                Spacer()
                if !onSurface {
                    TouchButton(action: openSurface) {
                        Text("2D surface").font(.lg(size: 16, weight: .semibold))
                            .padding(.horizontal, 16).frame(height: 36)
                            .background(pad == nil ? PadColor.panel : PadColor.solo)
                            .foregroundColor(pad == nil ? PadColor.secondary : .black)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .disabled(pad == nil)
                }
                if compact {
                    TouchButton { dismiss() } label: {
                        Text("Done").font(.lg(size: 16, weight: .semibold))
                            .padding(.horizontal, 16).frame(height: 36).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            ForEach(0..<3, id: \.self) { slot in
                let e = slot < fx.count ? fx[slot] : RemoteState.Effect(kind: 0, amount: 0)
                let ref = FXSlotRef(track: track, slot: slot)
                let axis = pad?.x == ref ? "X" : pad?.y == ref ? "Y" : nil
                HStack(alignment: .center, spacing: compact ? 10 : 16) {
                    VStack(spacing: compact ? 6 : 8) {
                        TouchButton { model.send(.param(target: "fx/\(track)/\(slot)/on", value: e.isOn ? 0 : 1)) } label: {
                            Image(systemName: "power").font(.lgIcon(size: 16, weight: .bold))
                                .frame(width: 44, height: compact ? 30 : 34)
                                .background(e.isOn ? Color(hue: EffectCatalog.hue(e.kind), saturation: 0.5, brightness: 0.8) : PadColor.panel)
                                .foregroundColor(e.isOn ? .black : PadColor.secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        TouchButton { pick(ref, in: pad) } label: {
                            Text(axis ?? "2D").font(.lg(size: 13, weight: .heavy))
                                .frame(width: 44, height: compact ? 30 : 34)
                                .background(axis != nil ? PadColor.solo : PadColor.panel)
                                .foregroundColor(axis != nil ? .black : PadColor.secondary)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .disabled(pad == nil || e.kind == 0)
                    }
                    PadKnob(value: e.amount, hue: EffectCatalog.hue(e.kind), enabled: e.kind != 0 && e.isOn) {
                        model.send(.param(target: "fx/\(track)/\(slot)/amount", value: $0))
                    }
                    .frame(width: compact ? 62 : 72, height: compact ? 62 : 72)
                    // 15 effects: a 5-column grid, and "—" beside it.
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
            Text("Drag a knob up or down; tap its number for zero. ⏻ turns the effect on or off. X and Y are the two on the 2D surface: tap 2D to put that effect on it, or X or Y to swap them.")
                .font(.lg(size: 12))
                .foregroundColor(PadColor.secondary)
        }
        .padding(compact ? 16 : 24)
        .foregroundColor(PadColor.text)
        .background(PadColor.background)
            }

    /// An effect on the surface: tapping it swaps X and Y. One that is not: it takes the place of Y.
    private func pick(_ ref: FXSlotRef, in pad: FXPad?) {
        guard let pad else { return }
        model.setFXPad(track, pad.x == ref || pad.y == ref ? FXPad(x: pad.y, y: pad.x) : pad.setting(ref, onX: false))
    }

    /// First the panel goes (on the iPhone it is full screen and takes longer), then the surface comes.
    private func openSurface() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + (compact ? 0.6 : 0.35)) { _ = model.openXY(track) }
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

/// 2D surface: the X effect with the finger across and the Y effect with the finger up and down, at once.
struct XYPadView: View {
    @ObservedObject var model: PadModel
    @State private var local: CGPoint?
    @State private var lastSent = Date.distantPast
    @State private var panel = false

    var body: some View {
        let track = model.xyTrack
        // nil if an effect was removed in the panel: the surface waits until there are two again.
        let pad = model.fxPad(track)
        let refs = pad.map { [$0.x, $0.y] } ?? []
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: Device.isPhone ? 8 : 16) {
                TouchButton { model.showXY = false } label: {
                    Label("Back", systemImage: "chevron.left").font(.lg(size: 17, weight: .semibold)).lgFit()
                        .padding(.horizontal, 14).frame(height: 44).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                ForEach(Array(refs.enumerated()), id: \.offset) { i, r in axis(r, onX: i == 0, pad: pad, track: track) }
                Spacer(minLength: 0)
                TouchButton { panel = true } label: {
                    Label("Effects", systemImage: "slider.horizontal.3").font(.lg(size: 17, weight: .semibold)).lgFit()
                        .padding(.horizontal, 14).frame(height: 44).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .modifier(FXPresentation(open: $panel, edge: .top) { PadFXPanel(model: model, track: track, onSurface: true) })
            }
            GeometryReader { geo in
                // The dot (44 in diameter) doesn't go over the edges: travel inset by 22 points.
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
                    if refs.isEmpty {
                        Text("Choose at least two effects in Effects").font(.lg(size: 17)).foregroundColor(PadColor.secondary)
                    }
                    Circle().fill(PadColor.solo)
                        .frame(width: 44, height: 44)
                        .opacity(refs.isEmpty ? 0 : 1)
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
        .padding(Device.isPhone ? 12 : 24)
        .foregroundColor(PadColor.text)
        .background(PadColor.background.ignoresSafeArea())
                .statusBarHidden()
    }

    private func value(_ r: FXSlotRef) -> RemoteState.Effect {
        model.state?.effects.flatMap { r.track < $0.count && r.slot < $0[r.track].count ? $0[r.track][r.slot] : nil } ?? .init(kind: 0, amount: 0)
    }

    /// One axis: ⏻ and, next to it, the effect it moves. Tapping the name lists the others.
    private func axis(_ r: FXSlotRef, onX: Bool, pad: FXPad?, track: Int) -> some View {
        let e = value(r)
        let color = e.isOn ? Color(hue: EffectCatalog.hue(e.kind), saturation: 0.5, brightness: 0.8) : PadColor.panel
        return HStack(spacing: 2) {
            TouchButton { model.send(.param(target: "fx/\(r.track)/\(r.slot)/on", value: e.isOn ? 0 : 1)) } label: {
                Image(systemName: "power").font(.lgIcon(size: 15, weight: .semibold)).frame(width: 44, height: 44).background(color)
            }
            Menu {
                choices(track, onX: onX, pad: pad, current: r)
                Menu("Other tracks") {
                    ForEach((0..<8).filter { $0 != track }, id: \.self) { t in
                        Menu(name(t)) { choices(t, onX: onX, pad: pad, current: r) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text("\(onX ? "X" : "Y") · \(name(r.track)) · \(EffectCatalog.title(e.kind)) \(Int((e.amount * 100).rounded()))%").lgFit()
                    Image(systemName: "chevron.down").font(.lgIcon(size: 11, weight: .bold))
                }
                .font(.lg(size: 15, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 44).background(color)
            }
        }
        .foregroundColor(e.isOn ? .black : PadColor.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func choices(_ t: Int, onX: Bool, pad: FXPad?, current: FXSlotRef) -> some View {
        ForEach((0..<3).map { FXSlotRef(track: t, slot: $0) }.filter { value($0).kind != 0 }, id: \.self) { r in
            Button {
                if let pad { model.setFXPad(model.xyTrack, pad.setting(r, onX: onX)) }
            } label: {
                if r == current { Label(EffectCatalog.title(value(r).kind), systemImage: "checkmark") } else { Text(EffectCatalog.title(value(r).kind)) }
            }
        }
    }

    private func name(_ t: Int) -> String {
        model.state.flatMap { $0.tracks.indices.contains(t) ? $0.tracks[t].name : nil } ?? "\(t + 1)"
    }

    private func send(_ p: CGPoint, _ refs: [FXSlotRef]) {
        if let a = refs.first { model.send(.param(target: "fx/\(a.track)/\(a.slot)/amount", value: Double(p.x))) }
        if refs.count > 1 { model.send(.param(target: "fx/\(refs[1].track)/\(refs[1].slot)/amount", value: Double(p.y))) }
    }
}

/// Relative knob: drag up/down (200 points = from 0 to 1). Follows the finger instantly.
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
