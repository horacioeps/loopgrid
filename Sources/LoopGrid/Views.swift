import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI
import UniformTypeIdentifiers

/// Palette: neutrals that follow the Mac's light or dark mode, green for what plays and amber for what waits.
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

/// Minimum size of a cell. The window can be enlarged: the cells grow in equal
/// parts (SwiftUI stacks share the space among equally flexible siblings),
/// and the mixer columns grow the same as the grid's.
/// Width does not grow with the text (on a laptop, 8 columns already fill the screen: long
/// names are cut); height does, so that both lines fit.
let cellWidth: CGFloat = 112
var cellHeight: CGFloat { max(40, (20 * CGFloat(LGTextScale.shared.factor) + 14).rounded()) }
let gap: CGFloat = 3

/// Size of a control at the text scale (A− / A+, ⌘− / ⌘+): buttons, fields and fixed
/// cells grow with their text. `LGTextScale` is `@Observable`: whoever reads it in `body` redraws itself.
func lgs(_ v: CGFloat) -> CGFloat { (v * CGFloat(LGTextScale.shared.factor)).rounded() }

extension View {
    /// Flexible cell: at least `cellWidth` × `height`, and grows with the window.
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
            // One row if it fits; with large text, two (and the window stays within the screen).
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
                // Narrow window: three rows, with nothing overlapping anything.
                VStack(alignment: .leading, spacing: lgs(8)) {
                    HStack(alignment: .top, spacing: 14) { SessionMenu(model: model).lgManual("sesiones"); PageSwitch(model: model).lgManual("paginas"); Spacer(minLength: 0) }
                    HStack(alignment: .top, spacing: 14) { SliceArmBar(model: model).lgManual("trocear"); Spacer(minLength: 0); topRight }
                    TopBar(session: session, live: session.live, audioError: model.audioError)
                }
            }
            // Which song is being handled: in CLIPS, below the mixer; on the other pages, up here.
            if model.page != .clips, !model.page.isInfo {
                DeckBar(model: model, pair: model.deckPair, link: false).lgManual("platos")
            }
            if model.page == .news {
                NewsPage(news: model.news, version: MacAboutView.version + (AppInfo.built.map { " · built on \($0)" } ?? ""))
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
                    .lgManual("novedades")
            } else if model.page == .wiring {
                WiringPage(wiring: model.wiring).lgManual("conexiones")
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else if model.page == .library {
                LibraryPage(model: model, lib: model.library).lgManual("libreria")
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else if model.page == .manual {
                ManualPage(model: model, ui: model.manual).lgManual("ayuda")
                    .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            } else if model.page == .scratch {
                ScratchPage(model: model).id(model.deckIdentity)
                    .lgHelpArea("SCRATCH: a clip that's already playing, moved like a record. Choose the track at the top; drag on the big waveform.")
                    .lgManual("scratch")
            } else if model.page == .scapes {
                let s = model.visibleSession
                ScapesPage(model: model, session: s, scapes: s.scapes).lgManual("paisajes")
                SuggestStrip(suggest: s.suggest, session: s).lgManual("y-ahora")
            } else if model.page == .pads {
                // Same space as the grid and the mixer: the window does not jump when switching.
                MacPadsPage(model: model, session: model.visibleSession).id(model.deckIdentity).lgManual("pads")
            } else {
                // TWO DECKS: the grid and the mixer are those of the deck in view (A or B).
                let grid = model.visibleSession
                if !model.selection.isEmpty || model.selection.active || keys.panel == .select {
                    SelectionBar(model: model, session: grid).lgManual("selec")
                }
                AutoBar(auto: grid.auto, live: grid.live)
                    .contentShape(Rectangle())
                    .lgHelpArea("The AUTO row: LoopGrid plays the song by itself and you guide it with these buttons.")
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
                    // Another deck in view: a frame, so as not to confuse it with A.
                    if model.deck > 0 {
                        RoundedRectangle(cornerRadius: 4).stroke(Palette.queued, lineWidth: 2).padding(-4).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    // "Swap for a different one": what was put in or why not.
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
        // Effects, key, quantize and session appear on top, with their keys (see `PanelLayer`).
        .overlayPreferenceValue(LGAnchorKey.self) { anchors in PanelLayer(model: model, anchors: anchors) }
        // Whatever has no section of its own leads to the start.
        .lgManual("ventana")
        .navigationTitle(model.title)
        .foregroundColor(Palette.text)
        .font(.lg(size: 11))
    }

    @ViewBuilder private var topLeft: some View {
        SessionMenu(model: model).lgManual("sesiones")
        PageSwitch(model: model).lgManual("paginas")
        SliceArmBar(model: model).lgManual("trocear") // ARM a clip and SLICE (⌘T): its slices to the pads
    }

    @ViewBuilder private var topRight: some View {
        SuggestToggle().lgManual("y-ahora")
        VoiceButton(voice: model.voice).lgManual("voz")
        SampleButton(model: model, mic: model.visibleSession.mic).lgManual("samplear")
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

/// PADS of the chosen deck: looks at that session (its pads, its pattern, its key).
struct MacPadsPage: View {
    let model: AppModel
    @ObservedObject var session: SessionController

    var body: some View {
        DrumsPage(player: model.player, drums: RemoteAdapter.drums(session), tonic: session.key.tonic,
                  minor: session.key.mode == .minor, live: model.padsLive, metrics: .mac)
            .frame(minWidth: 8 * cellWidth + 7 * gap + 60, minHeight: 9 * cellHeight + 8 * gap + 150)
            .lgHelpArea("PADS: on the left, 16 pads to play the drums; on the right, the controls and the pattern you record.")
    }
}

/// A− / A+: the text size of the whole window (from 80 % to 200 %; also ⌘− / ⌘+ and ⌘0).
struct TextSizeControl: View {
    private var scale: LGTextScale { LGTextScale.shared }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Button { scale.change(by: -1) } label: { Text("A−").font(.lg(size: 10, weight: .bold)) }
                .buttonStyle(BarButtonStyle())
                .disabled(scale.user <= LGTextScale.range.lowerBound)
                .lgHelp("Smaller text (⌘−)")
                .keyHintBelow(.textSmaller)
            Text(scale.percentText)
                .font(.lg(size: 10).monospacedDigit())
                .foregroundColor(Palette.secondary)
                .fixedSize()
                .barRow()
                .onTapGesture(count: 2) { scale.set(1) }
                .lgHelp("Text size (double-click or ⌘0: 100%)")
            Button { scale.change(by: 1) } label: { Text("A+").font(.lg(size: 13, weight: .bold)) }
                .buttonStyle(BarButtonStyle())
                .disabled(scale.user >= LGTextScale.range.upperBound)
                .lgHelp("Larger text (⌘+)")
                .keyHintBelow(.textBigger)
        }
    }
}

// MARK: - Top bar

/// Like a segmented Picker, but with scaled text (AppKit's don't grow with A+).
struct SegmentedLG<T: Hashable>: View {
    let items: [(String, T)]
    @Binding var selection: T
    var size: CGFloat = 12
    /// What each option is (help tooltip).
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

/// CLIPS (grid and mixer), PADS (finger drumming), SCRATCH, LANDSCAPES, LIBRARY (⌘8), WHAT'S NEW, CONNECTIONS and MANUAL. ⌘1 to ⌘7.
struct PageSwitch: View {
    @ObservedObject var model: AppModel

    var body: some View {
        picker
            .keyHintsBelow([.page(-1), .page(1)])
    }

    private var picker: some View {
        SegmentedLG(items: [("CLIPS", .clips), ("PADS", .pads), ("SCRATCH", .scratch), ("LANDSCAPES", .scapes), ("LIBRARY", .library), ("WHAT'S NEW", .news), ("CONNECTIONS", .wiring), ("MANUAL", .manual)],
                    selection: Binding(get: { model.page }, set: { $0 == .manual ? model.openManual() : (model.page = $0) }), help: ControlHelp.page)
        .background {
            Button("") { model.page = .clips }.keyboardShortcut("1").hidden()
            Button("") { model.page = .pads }.keyboardShortcut("2").hidden()
            Button("") { model.page = .scratch }.keyboardShortcut("3").hidden()
            Button("") { model.page = .scapes }.keyboardShortcut("4").hidden()
            Button("") { model.page = .library }.keyboardShortcut("8").hidden()
            Button("") { model.page = .news }.keyboardShortcut("5").hidden()
            Button("") { model.page = .wiring }.keyboardShortcut("6").hidden()
            Button("") { model.openManual() }.keyboardShortcut("7").hidden()
        }
    }
}

/// The session name, top left: opens the session panel (`SessionPanel`).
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
        .lgHelp("Session: new, open, save and the ones saved in ~/Music/LoopGrid/Sesiones (also ⌘N, ⌘O, ⌘S)")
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
                    .lgHelp("Play: starts the clock. Whatever you launch starts playing (⏎)")
                    .keyHintBelow(.play)
                Button { AppModel.shared?.deckPair.stopBoth() ?? session.stopAll() } label: { Image(systemName: "stop.fill").font(.lg(size: 13)) }
                    .buttonStyle(BarButtonStyle())
                    .lgHelp("Stops all tracks and the clock (space)")
                    .keyboardShortcut(.space, modifiers: [])
                    .keyHintBelow(.stopAll)
            }
            .lgManual("lanzar")

            HStack(alignment: .top, spacing: 4) {
                Text("BPM").foregroundColor(Palette.secondary).fixedSize().barRow()
                    .lgHelp("BPM: beats per minute, how fast the music goes. Applies to both songs.")
                TextField("", text: $bpmText)
                    .textFieldStyle(.plain)
                    .font(.lg(size: 12, weight: .medium).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .frame(width: lgs(50), height: barHeight)
                    .background(Palette.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .focused($bpmFocused)
                    .onSubmit { commitBpm() }
                    .lgHelp("Session tempo, in beats per minute. Type a number and ⏎: all clips adjust.")
                HStack(alignment: .top, spacing: 2) {
                    Button { session.setBpm(session.bpm.rounded(.up) - 1) } label: { Text("−").font(.lg(size: 13, weight: .semibold)) }
                        .buttonStyle(BarButtonStyle())
                        .lgHelp("Slower: lowers the tempo 1 BPM (− key)")
                        .keyHintBelow(.bpm(-1))
                    Button { session.setBpm(session.bpm.rounded(.down) + 1) } label: { Text("+").font(.lg(size: 13, weight: .semibold)) }
                        .buttonStyle(BarButtonStyle())
                        .lgHelp("Faster: raises the tempo 1 BPM (+ key)")
                        .keyHintBelow(.bpm(1))
                }
            }
            .onAppear {
                bpmText = format(session.bpm)
                // macOS focuses the first text field on open; we don't want that here.
                DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
            }
            .onChange(of: session.bpm) { _, v in bpmText = format(v) }
            .lgManual("tempo")

            HStack(alignment: .top, spacing: 4) {
                Text("Key").foregroundColor(Palette.secondary).fixedSize().barRow()
                    .lgHelp("Key: the note song A is in. Song B's is chosen in the deck bar.")
                PanelButton(panel: .tonic, title: NoteName.pitchClass(session.key.tonic) + (session.scale == .natural ? "" : " · \(session.scale.title)"), weight: .semibold)
                    .lgHelp("Session key: the clips are transposed to play in it. Click: choose the note and the scale.")
                    .keyHintsBelow([.tonic(-1), .tonic(1)])
                SegmentedLG(items: [("major", Mode.major), ("minor", Mode.minor)],
                            selection: Binding(get: { session.key.mode },
                                               set: { session.setKey(MusicalKey(tonic: session.key.tonic, mode: $0)) }),
                            help: { $0 == .major ? "Major key: usually sounds happier." : "Minor key: usually sounds darker or sadder." })
                    .keyHintBelow(.mode)
            }
            .lgManual("tono")

            HStack(alignment: .top, spacing: 4) {
                Text("Quantize").foregroundColor(Palette.secondary).fixedSize().barRow()
                    .lgHelp("Quantize: what you launch waits for this point of the bar to come in on time.")
                PanelButton(panel: .quantum, title: Self.quantumTitle(session.quantum))
                    .lgHelp("Quantize: which point of the bar what you launch waits for, to come in on time.")
                    .keyHintBelow(.quantum)
            }
            .lgManual("cuantizar")

            Spacer()

            if let audioError {
                Text("no audio: \(audioError)").foregroundColor(Palette.failed).barRow()
            }
            PositionLabel(live: live, playing: session.transportPlaying).barRow()
                .lgHelp("Where the music is: bar, beat and sixteenth note.")
            LoadLabel(live: live).barRow()
        }
        .buttonStyle(.borderless)
    }

    static func quantumTitle(_ q: Double) -> String {
        switch q {
        case 0: return "none"
        case 1: return "1/4"
        case 2: return "1/2"
        case 4: return "1 bar"
        case 8: return "2 bars"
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

/// Only these small views observe what changes many times per second.
struct PositionLabel: View {
    @ObservedObject var live: LiveState
    let playing: Bool

    var body: some View {
        let s = live.sixteenth
        Color.clear.frame(width: lgs(70), height: lgs(17)).overlay(alignment: .trailing) {
            Text("\(s / 16 + 1).\(s / 4 % 4 + 1).\(s % 4 + 1)")
                .font(.lg(size: 13, weight: .medium).monospacedDigit()).lineLimit(1).fixedSize()
                .foregroundColor(playing ? Palette.text : Palette.secondary)
        }
    }
}

struct LoadLabel: View {
    @ObservedObject var live: LiveState

    var body: some View {
        Color.clear.frame(width: lgs(58), height: lgs(13)).overlay(alignment: .trailing) {
            Text("CPU \(live.loadPct)%")
                .font(.lg(size: 10).monospacedDigit()).lineLimit(1).fixedSize()
                .foregroundColor(live.loadPct > 70 ? Palette.failed : Palette.secondary)
        }
        .contentShape(Rectangle())
            .lgHelp("How hard the sound is for the Mac. Above 70% it turns red and there may be dropouts.")
    }
}

// MARK: - Grid

struct TrackColumn: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    let track: Int
    var selectedScene: Int? = nil
    @State private var editingName = false

    /// By double click, right click or from a clip's menu (↓ … N).
    private var renamingBinding: Binding<Bool> {
        Binding(get: { editingName || keys.renaming == track },
                set: { v in
                    editingName = v
                    if !v, keys.renaming == track { keys.renaming = nil }
                })
    }

    var body: some View {
        VStack(spacing: gap) {
            Text(session.mix[track].title)
                .font(.lg(size: 11, weight: .semibold))
                .frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity, minHeight: lgs(18), maxHeight: lgs(18))
                .background(Palette.panel)
                .onTapGesture(count: 2) { editingName = true }
                .lgHelp("Track name. Below, its clips" + (session.autoSort ? ", from less to more intensity: soft at the top, loud at the bottom." : ".") + " Double-click: change the name. Right-click: sort the column.")
                .lgManual("orden")
                .contextMenu {
                    Button("Rename…") { editingName = true }
                    Button("Sort from soft (top) to loud (bottom)") { session.sortByDensity(tracks: [track]) }
                }
                .popover(isPresented: renamingBinding) {
                    RenameField(name: session.mix[track].title) { if $0 != session.mix[track].title { session.renameTrack(track, $0) }; renamingBinding.wrappedValue = false }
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
        TextField("Name", text: $name).onSubmit { commit(name) }.frame(width: lgs(140)).padding(8)
    }
}

/// What a cell draws. Equatable: only the cell that changes is redrawn.
struct CellModel: Equatable {
    var status: SlotStatus
    var name: String
    var detail: String
    /// The clip's analysis: goes in small print below the help.
    var tooltip: String?
    var playing: Bool
    var queued: Bool
    var kindOverride: SampleKind?
    var autoPitch: Bool
    var hasFile: Bool
    var wave: [UInt8]
    /// Armed to be sliced to the pads, or currently sliced on them.
    var armed = false
    var inPads = false
    /// Near duplicate of an earlier clip in the column (≈).
    var nearDuplicate: NearDuplicates.Mark?
    /// Real or clone: which one is playing and how many versions there are.
    var variant: (index: Int, label: String)? { variantIndex.map { ($0, variantLabels[$0]) } }
    var variantIndex: Int?
    var variantLabels: [String] = []
    /// Length in beats, for the progress bar; and stated in bars and seconds.
    var beats = 0.0
    var length: String?
    /// Dimmed by the filters.
    var filtered = false
    /// Heard on its own in the headphones.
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
        if info.degree != 0 { detail = "\(info.degree > 0 ? "+" : "−")\(abs(info.degree))° · " + detail }
        if info.status == .ready, let p = info.homePath, let part = SongStructure.section(path: p) { detail += " · " + EnglishNames.part(part) }
        tooltip = nil
        if info.status == .ready, let n = session.lengthBeats(id) {
            beats = n
            let s = String(format: "%.1f s at %.5g BPM", n * 60 / session.bpm, session.bpm)
            let bars = n / 4
            let whole = info.plan?.kind == .loop
            let compases = bars == bars.rounded() ? " (\(Int(bars)) \(bars == 1 ? "bar" : "bars"))" : ""
            length = whole ? "Lasts \(Int(n)) beats\(compases), \(s)" : "Lasts \(s)"
        }
        if let plan = info.plan, let a = info.analysis {
            // Brief: the rest is in "Copy analysis (JSON)" and in "Show in Finder".
            let kind = [plan.kind == .loop ? "Loop" : "One-shot",
                        a.tempo.map { String(format: "%.1f BPM", $0.bpm) + ($0.beats.map { ", \($0) beats" } ?? "") },
                        a.key.map { "key \($0.key.short)" } ?? a.pitch.map { "note \($0.note)" }]
            let density = a.notesPerBeat.map { "\n" + String(format: "Intensity: level %.1f LUFS and %.1f notes per beat", a.loudness ?? -99, $0) } ?? ""
            let real = info.variantIndex.map { ($0 == 0 ? "\nReal or clone: the real one is playing; clones, " + info.variants.dropFirst().map { "“\(VariantMark.title($0.label))”" }.joined(separator: ", ") : "\nReal or clone: “\(VariantMark.title(info.variants[$0].label))” is playing; the real one is “\(SlotInfo.shortName((info.variants[0].path as NSString).lastPathComponent, title: title))”") } ?? "\nReal or clone: the real sound; this clip has no clones"
            let duration = length.map { "\n" + $0 } ?? ""
            tooltip = kind.compactMap { $0 }.joined(separator: " · ") + duration + "\nMatching: \(plan.pitchReason)" + density + real
            if info.provisional {
                tooltip? += "\nStill being prepared: the original plays, at tempo but without changing pitch."
            }
        }
    }
}

extension CellModel {
    /// What the cell is and what clicking does.
    var helpText: String {
        switch status {
        case .empty: return "Empty cell. Click: choose an audio file. You can also drag one from the Finder."
        case .loading: return "“\(name)” is loading."
        case .failed: return "“\(name)” could not be loaded. Click: choose another audio file."
        case .ready:
            return "“\(name)”" + (playing ? ", playing." : ".") + " Click: launch it in time; it replaces whatever is playing in its column. Right-click: more options." + (filtered ? " Dimmed by the filters." : "")
        }
    }
}

struct SlotCell: View, Equatable {
    let model: CellModel
    let id: SlotID
    let app: AppModel
    var selected = false
    /// The text scale: with it in ==, the cell redraws when it changes.
    var scale = LGTextScale.shared.factor
    /// The deck in view: with it in ==, the cell redraws on deck change (and its clicks go to the other).
    var deck = 0
    @State private var hover = false
    @State private var dropTarget = false

    static func == (a: SlotCell, b: SlotCell) -> Bool {
        a.model == b.model && a.id == b.id && a.selected == b.selected && a.scale == b.scale && a.deck == b.deck
    }

    @ViewBuilder private var progress: some View {
        if model.status == .ready, model.beats > 0 {
            ClipProgressBar(session: app.visibleSession, id: id, beats: model.beats, playing: model.playing, queued: model.queued)
                .padding(.top, 3).contentShape(Rectangle()) // it is thin: more room for the mouse
                .lgHelp(ClipProgressBar.help(playing: model.playing, queued: model.queued), more: model.length)
                .lgManual("avance")
        }
    }

    /// The drawn cell; in `body`, what it does with the mouse.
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
        // Above the progress bar.
        .overlay(alignment: .bottomTrailing) { KeyHint(.clip(track: id.track, scene: id.scene)).padding(2).padding(.bottom, lgs(4)) }
    }

    var body: some View {
        let session = app.visibleSession
        face
        // For the keyboard's "clip menu": it appears attached to the cell.
        .lgAnchor("slot.\(id.track).\(id.scene)")
        .overlay(alignment: .topTrailing) {
            if let m = model.nearDuplicate {
                Text("≈").font(.lg(size: 10, weight: .bold)).foregroundColor(.black)
                    .padding(.horizontal, 3).background(RoundedRectangle(cornerRadius: 2).fill(Palette.queued)).padding(2)
                    .lgHelp("Near duplicate of scene \(m.of + 1) (\(m.pct)%): right-click → Swap for a different one")
                    .lgManual("parecidos")
            }
        }
        .overlay(alignment: .topTrailing) {
            // Real ↔ clone: its own click, which does not launch the clip.
            if let v = model.variant {
                Button { app.visibleSession.cycleVariant(id) } label: {
                    Text(VariantMark.short(v.label)).font(.lg(size: 8, weight: .heavy)).foregroundColor(.black)
                        .padding(.horizontal, 4).frame(height: lgs(14))
                        .background(RoundedRectangle(cornerRadius: 3).fill(VariantMark.color(v.index)))
                        .padding(EdgeInsets(top: 2, leading: 8, bottom: 6, trailing: model.nearDuplicate == nil ? 2 : 18))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp("Playing: " + VariantMark.help(v.label) + " Click: move to the next one, without losing the beat. Right-click the clip: choose which.")
                .lgManual("clones")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Hear it before launching: only with the mouse over, or while it plays in them.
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
                .accessibilityLabel("Listen in the headphones")
                .lgHelp(ControlHelp.text("slot.listen"))
                .lgManual("auriculares")
            }
        }
        .opacity(model.filtered && !model.listening && !model.playing && !model.queued ? 0.28 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            // ⌘-click or ⇧-click: mark for SELECT.
            if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty, model.status == .ready {
                app.toggleSelect(id)
                return
            }
            // ⌥click or ARM mode: arms the clip to slice it to the pads (does not launch it).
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
            Button("Load sample…") { app.chooseAudio(for: id) }
            if model.status == .ready {
                Button(model.listening ? "Stop listening to it in the headphones" : "Listen only in the headphones") { app.toggleListen(id) }
                Button("Scratch") { app.openScratch(id) }
                Button("Fade what's playing into this one") { session.clipMorph.morph(to: id) }
                Button("Up one scale degree") { session.setDegree(session.slot(id).degree + 1, for: id) }
                Button("Down one scale degree") { session.setDegree(session.slot(id).degree - 1, for: id) }
            }
            if model.variantLabels.count > 1 {
                Picker("Real or clone: \(VariantMark.title(model.variantLabels[model.variantIndex ?? 0]))", selection: Binding(get: { model.variantIndex ?? 0 }, set: { session.setVariant($0, for: id) })) {
                    ForEach(Array(model.variantLabels.enumerated()), id: \.offset) { Text(VariantMark.title($1)).tag($0) }
                }
            }
            if model.variantLabels.count <= 1, model.status == .ready {
                if case .no = session.cloner.ability(id) {} else {
                    Button("Clone this clip") { session.cloner.clone(id) }
                }
            }
            if let m = model.nearDuplicate {
                Divider()
                Text("Similar to scene \(m.of + 1) (\(m.pct)%)")
                Button("Swap for a different one") { session.dupes.replace(id) }
            }
            if model.hasFile {
                Divider()
                Picker("Type", selection: Binding(get: { model.kindOverride }, set: { session.setKindOverride($0, for: id) })) {
                    Text("Automatic").tag(SampleKind?.none)
                    Text("Loop").tag(SampleKind?.some(.loop))
                    Text("One-shot").tag(SampleKind?.some(.oneShot))
                }
                Toggle("Match key automatically", isOn: Binding(get: { model.autoPitch },
                                                                     set: { session.setAutoPitch($0, for: id) }))
                Divider()
                Button("Show in Finder") {
                    if let p = session.slot(id).path { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                }
                Button("Copy analysis (JSON)") { copyAnalysis(session) }
                Divider()
                Button(model.armed ? "Disarm" : "Arm to slice on the pads (⌥click)") { session.drums.toggleArm(id) }
                    .disabled(model.status != .ready)
                Divider()
                Button("Empty cell") { session.clear(id) }
            }
        }
    }

    /// The same colors as the iPad: the track's hue on clips, green for what plays.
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

/// "5/16 · 12 left · loop 2", before the usual. Redraws by itself, without the cell.
struct ClipCountText: View {
    let session: SessionController
    @ObservedObject var live: LiveState
    let id: SlotID
    let detail: String

    var body: some View {
        // The space does not depend on the text: it changes four times per beat and must not relayout the grid.
        Color.clear.overlay(alignment: .leading) {
            Text(Self.count(session, id).map { "\($0) · \(detail)" } ?? detail).lineLimit(1)
        }
        .frame(maxWidth: .infinity).frame(height: lgs(12))
    }

    static func count(_ session: SessionController, _ id: SlotID) -> String? {
        let q = session.queuedSlot[id.track], wait = session.wait(track: id.track)
        guard let c = session.clock(id) else { return q == id.scene ? wait.map { "comes in in \($0.left)" } : nil }
        let at = pad(c.beat, c.total) + "/\(c.total)"
        if let wait { return at + (q == id.scene ? " · restarts in " : " · leaves in ") + "\(wait.left)" }
        guard session.slot(id).plan?.kind == .loop else { return at }
        return at + (c.left == 1 ? " · left: " : " · left: ") + pad(c.left, c.total) + " · lap \(c.lap)"
    }

    /// With the width of the largest number: the text doesn't jiggle going from 9 to 10.
    private static func pad(_ n: Int, _ top: Int) -> String {
        String(repeating: "\u{2007}", count: max(0, String(top).count - String(n).count)) + "\(n)"
    }
}

/// The clip's bottom bar: a tick per bar (per beat, if it lasts only one) and what has played.
struct ClipProgressBar: View {
    /// Times per second it moves.
    nonisolated(unsafe) static var fps = 30.0
    let session: SessionController
    let id: SlotID
    let beats: Double
    let playing: Bool
    let queued: Bool

    static func help(playing: Bool, queued: Bool) -> String {
        "Progress bar: where the clip is. Each tick is a bar, or a beat if it lasts only one."
            + (playing ? " The text shows the beat that's playing, how many are left and the lap." : queued ? " In orange, how long until it comes in." : " It fills up while playing.")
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
            Text("Scenes")
                .lgHelp("A scene is a row: it launches one clip from each track at the same time.")
                .font(.lg(size: 11, weight: .semibold))
                .foregroundColor(Palette.secondary)
                .frame(width: lgs(70), height: lgs(18))
            Text("Sequences").font(.lg(size: 9)).foregroundColor(Palette.secondary).frame(width: lgs(70), height: lgs(18))
                .lgHelp("Sequence row: several clips in a column that launch by themselves, one after another.").lgManual("secuencias")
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
                .lgHelp("Launches scene \(s + 1): this whole row at once. Empty cells stop their track.")
            }
        }
    }
}

// MARK: - Mixer

/// A track's fader and its decibels. Apart from the rest: moving it redraws only itself.
struct TrackFader: View {
    let session: SessionController
    let track: Int

    var body: some View {
        VStack(spacing: 5) {
            Color.clear.frame(height: 14)
                .overlay { TrackSlider(session: session, fine: session.fine, track: track) }
                .padding(.horizontal, 4)
            HStack(spacing: 4) {
                KeyHint(.volume(track: track, up: false), suffix: "−")
                // The space is fixed: changing the number does not remeasure the window.
                Text("-60.0 dB").font(.lg(size: 9).monospacedDigit()).lineLimit(1).hidden()
                    .overlay { DbText(fine: session.fine) { String(format: "%.1f dB", session.mix[track].volumeDb) } }
                KeyHint(.volume(track: track, up: true), suffix: "+")
            }
            .contentShape(Rectangle())
            .lgHelp("Track volume in decibels: 0 is normal; negative is lower.")
        }
    }
}

private struct TrackSlider: View {
    let session: SessionController
    @ObservedObject var fine: FineChanges
    let track: Int

    var body: some View {
        Slider(value: Binding(get: { session.mix[track].volumeDb }, set: { session.setVolume(track, db: $0) }), in: -60...6)
            .controlSize(.mini)
            .lgHelp("Track volume: \(String(format: "%.1f", session.mix[track].volumeDb)) dB (double-click: 0 dB)")
            .onTapGesture(count: 2) { session.setVolume(track, db: 0) }
    }
}

/// A written volume, which changes while the knob is moved.
private struct DbText: View {
    @ObservedObject var fine: FineChanges
    let text: () -> String

    var body: some View {
        Text(text()).font(.lg(size: 9).monospacedDigit()).foregroundColor(Palette.secondary).lineLimit(1).minimumScaleFactor(0.6)
    }
}

struct MasterFader: View {
    let session: SessionController

    var body: some View {
        VStack(spacing: 5) {
            Color.clear.frame(width: lgs(62), height: 14).overlay { MasterSlider(session: session, fine: session.fine) }
            Text("Master -60.0").font(.lg(size: 9).monospacedDigit()).lineLimit(1).hidden()
                .overlay { DbText(fine: session.fine) { String(format: "Master %.1f", session.masterDb) } }
                .contentShape(Rectangle())
                .lgHelp("Master volume in decibels: 0 is normal.")
        }
    }
}

private struct MasterSlider: View {
    let session: SessionController
    @ObservedObject var fine: FineChanges

    var body: some View {
        Slider(value: Binding(get: { session.masterDb }, set: { session.setMaster(db: $0) }), in: -60...6)
            .controlSize(.mini)
            .lgHelp("Master: the volume of everything together.")
    }
}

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
                    .lgHelp("Stops this track at the end of the bar.")

                    Meter(level: live.meters[t])
                        .padding(.horizontal, 4)
                        .padding(.vertical, 4).contentShape(Rectangle()) // the bar is very thin: more room for the mouse
                        .lgHelp("How loud this track is right now.")
                        .padding(.vertical, -4)

                    TrackFader(session: session, track: t)

                    HStack(spacing: 3) {
                        Toggle2(label: "M", on: session.mix[t].mute, color: Palette.mute) { session.setMute(t, !session.mix[t].mute) }
                            .lgHelp("M (mute): silences this track. It keeps running underneath and comes back in time.")
                        Toggle2(label: "S", on: session.mix[t].solo, color: Palette.solo) { session.setSolo(t, !session.mix[t].solo) }
                            .lgHelp("S (solo): only this track is heard, or the ones with solo on.")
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
                .lgHelpArea("The mixer for “\(session.mix[t].title)”: stop, volume, mute (M), solo (S) and effects (FX).")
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
                .lgHelp("Stops all tracks and the clock (space)")
                Meter(level: live.master)
                    .frame(width: lgs(62))
                    .padding(.vertical, 4).contentShape(Rectangle())
                    .lgHelp("How loud everything is together. Amber means too much: lower the Master.")
                    .padding(.vertical, -4)
                MasterFader(session: session)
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

/// A cell's waveform: symmetric bars, from 0 to 255 per segment.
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
        // Scale from -48 dB to 0 dB. Takes whatever width it is given; the bar is scaled instead of
        // being measured with GeometryReader, which costs on every redraw.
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


// MARK: - Effects

/// Each track's "FX" button: lights up if any effect is sounding; opens the effects panel
/// (also with ⌥ + the Z-row key of its track). The panel appears on top, in `PanelLayer`.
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
        .lgHelp("This track's effects: three at once, with one knob each. In color, one of them is active.")
        .lgManual("efectos")
        .panelAnchor(.fx(track))
    }
}

/// A track's 3 effects: a knob per slot and, beside it, the effects to choose.
/// Keyboard (with the panel open): each slot is a row, 1… / Q… / A…: on, knob − and +,
/// previous and next effect, remove. Esc closes.
struct FXPanel: View {
    @ObservedObject var session: SessionController
    @ObservedObject var fine: FineChanges
    let track: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHeader(title: "Effects · \(session.mix[track].title)")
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
                    .lgHelp(fx.on ? "Turn this effect off (the knob setting is kept)" : "Turn this effect on")
                    .overlay(alignment: .bottom) { KeyHint(.fxPower(slot)).offset(y: lgs(14)) }
                    VStack(spacing: 2) {
                        Knob(value: fx.amount, hue: fx.kind.hue, enabled: fx.kind != .none && fx.on) {
                            session.setEffectAmount(track, slot: slot, amount: $0)
                        }
                        .frame(width: lgs(52), height: lgs(52))
                        // Two keys per knob: − and + (in steps of 5; held, it repeats).
                        HStack(spacing: 3) {
                            KeyHint(.fxAmount(slot: slot, up: false), suffix: "−")
                            KeyHint(.fxAmount(slot: slot, up: true), suffix: "+")
                        }
                    }
                    // Previous / next effect (the order of the button grid, with "—" at the start).
                    VStack(spacing: 4) {
                        KeyHint(.fxKind(slot: slot, step: -1), suffix: "◀")
                        KeyHint(.fxKind(slot: slot, step: 1), suffix: "▶")
                    }
                    // 15 effects: a 5-column button grid, and "—" beside it to remove.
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
            Text("On the Launch Control: this channel's 3 knobs, from top to bottom. With Shift, the knob chooses the effect.")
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

/// Knob: drag up/down (150 points = from 0 to 1); double click, to zero.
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
        .lgHelp(enabled ? "How much effect. Drag up or down; double-click: to zero." : "Choose an effect on the right")
    }
}

/// What goes in the window.
struct LoopGridRoot: View {
    let model: AppModel
    var body: some View {
        // The size reader cuts the pass: without it, every changing number forced measuring the whole
        // window to find its minimum size, and the main thread (where the controller comes in) couldn't keep up.
        GeometryReader { geo in
            ContentView(model: model).frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .frame(minWidth: 8 * cellWidth + 7 * gap + 60 + 24, minHeight: Self.minHeight)
    }

    /// What the bars take (in three rows, narrow window), the minimum grid and the mixer; capped at the screen.
    private static var minHeight: CGFloat {
        let need = 9 * cellHeight + 8 * gap + lgs(425)
        return min(need, max(600, (NSScreen.main?.visibleFrame.height ?? need) - 32))
    }
}
