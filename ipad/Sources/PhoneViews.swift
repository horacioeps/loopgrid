import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// LoopGrid Phone: the iPad screen split into two pages for the iPhone in landscape
/// (designed for the 17 Pro Max, 956×440 points). On top, a thin bar with the usual things;
/// below, the 8×8 grid with scenes (CLIPS) or the mixer (MIX). The pads, the stutter,
/// the effects and the 2D Pad are the same as on the iPad.
struct PhoneView: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    @State private var page = Page.clips

    enum Page { case clips, mix, pads }

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 4
            let sceneW: CGFloat = 44
            let topH: CGFloat = 36, headH: CGFloat = 18
            let padW = (geo.size.width - sceneW - 8 * gap) / 8
            let bodyH = geo.size.height - topH - headH - 2 * gap - 4
            let padH = (bodyH - 7 * gap) / 8
            VStack(spacing: gap) {
                PhoneTopBar(model: model, state: state, meters: model.metersModel, page: $page).frame(height: topH)
                if page == .pads, let drums = state.drums {
                    DrumsPage(player: model.player, drums: drums, tonic: state.keyTonic, minor: state.keyMinor,
                              live: model.padsLive, metrics: .phone)
                        .frame(height: bodyH + headH + gap)
                        .padding(.leading, 4)
                } else {
                HStack(spacing: gap) {
                    ForEach(0..<8, id: \.self) { t in
                        let track = state.tracks[t]
                        // In CLIPS the header stops the track (like the Push's stop row).
                        TouchButton { model.send(.stopTrack(track: t)) } label: {
                            HStack(spacing: 3) {
                                if page == .clips && track.playingSlot != nil {
                                    Image(systemName: "stop.fill").font(.lgIcon(size: 7))
                                        .foregroundColor(track.queuedSlot == -1 ? PadColor.queued : PadColor.secondary)
                                }
                                Text(track.name).lgFit()
                            }
                            .font(.lg(size: 10, weight: .semibold))
                            .frame(width: padW, height: headH)
                            .background(PadColor.panel)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .allowsHitTesting(page == .clips)
                    }
                    if page == .clips && state.auto != nil {
                    AutoHeader(model: model, state: state, width: sceneW, height: headH, compact: true)
                    } else {
                    Text(page == .clips ? "Sc." : "")
                        .font(.lg(size: 10, weight: .semibold)).foregroundColor(PadColor.secondary)
                        .frame(width: sceneW, height: headH)
                    }
                }
                if page == .clips {
                    grid(padW: padW, padH: padH, sceneW: sceneW, gap: gap)
                } else {
                    PhoneMixer(model: model, state: state, meters: model.metersModel, stripW: padW, sceneW: sceneW, gap: gap)
                        .frame(height: bodyH)
                }
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 2)
        .ignoresSafeArea(.container, edges: .bottom)
        // So that swiping from the edge (home, control centre) doesn't eat the pad touches.
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .foregroundColor(PadColor.text)
        .fullScreenCover(isPresented: $model.showXY) { XYPadView(model: model) }
        .sheet(isPresented: $model.showPhones) { PhonesSheet(model: model) }
        .fullScreenCover(isPresented: $model.showScratch) { ScratchScreen(model: model) }
        .overlay(alignment: .top) { ScratchPickBanner(model: model) }
        .overlay(alignment: .bottom) { DupesNoticeBanner(text: state.dupesNotice) }
        .onAppear {
            // Tests: `-mezcla` (or `-showfx N`, which lives in the mixer) opens MIX at startup.
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-mezcla") || args.contains("-showfx") { page = .mix }
            if args.contains("-pads") { page = .pads }
        }
    }

    private func grid(padW: CGFloat, padH: CGFloat, sceneW: CGFloat, gap: CGFloat) -> some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(0..<8, id: \.self) { t in
                VStack(spacing: gap) {
                    ForEach(0..<8, id: \.self) { s in
                        PadCell(slot: state.slots[t][s], hue: PadColor.hue(t),
                                playing: state.tracks[t].playingSlot == s,
                                queued: state.tracks[t].queuedSlot == s,
                                stutter: model.stutterMode,
                                compact: true,
                                action: {
                                    if model.player.armMode { model.player.arm(track: t, scene: s, drums: state.drums) }
                                    else if !model.scratchTap(t, s) { model.send(.launch(track: t, scene: s)) }
                                },
                                hold: { on in model.player.armMode ? (on ? model.player.arm(track: t, scene: s, drums: state.drums) : ())
                                        : model.send(.stutter(track: t, scene: s, on: on)) },
                                replace: { model.send(.param(target: "dupes/replace/\(t)/\(s)", value: 1)) })
                        .frame(width: padW, height: padH)
                        .overlay(SliceArmMark(slices: state.drums?.slices, track: t, scene: s, compact: true)) // armed / in PADS
                    }
                }
            }
            if let auto = state.auto, auto.on {
            AutoColumn(model: model, auto: auto, meters: model.metersModel, width: sceneW, rowH: padH, gap: gap, compact: true)
            } else {
            VStack(spacing: gap) {
                ForEach(0..<8, id: \.self) { s in
                    TouchButton { model.send(.launchScene(scene: s)) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill").font(.lgIcon(size: 8))
                            Text("\(s + 1)").font(.lg(size: 13, weight: .semibold).monospacedDigit())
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
}

// MARK: - Top bar

struct PhoneTopBar: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let meters: MetersModel
    @Binding var page: PhoneView.Page
    @State private var bpmDrag: Double?
    @State private var showHelp = ProcessInfo.processInfo.arguments.contains("-showhelp")
    @State private var showTextSize = ProcessInfo.processInfo.arguments.contains("-showtextsize")

    private let h: CGFloat = 34

    var body: some View {
        HStack(spacing: 7) {
            Menu {
                SessionMenuSections(model: model, sessions: state.sessions, current: state.title)
                Divider()
                Button(model.mode == .standalone ? "Save on the \(Device.name)" : "Save on the Mac") { model.send(.saveSession) }
                if model.mode == .standalone { HubMenuItems(); RecordMenuItems(withRecord: true) }
                DeckMenuItems(model: model)
                Button("Sort columns by intensity") { model.send(.sortByDensity) }
                Toggle("Always sort by intensity", isOn: Binding(
                    get: { state.autoSort ?? false },
                    set: { model.send(.param(target: "session/autosort", value: $0 ? 1 : 0)) }))
                Button("Mac and Launch Control…", systemImage: "dial.medium") { model.showLink = true }
                Button("Help", systemImage: "questionmark.circle") { showHelp = true }
                Button("Text size (\(LGTextScale.shared.percentText))…", systemImage: "textformat.size") { showTextSize = true }
                Button(model.mode == .standalone ? "Close" : "Disconnect", role: .destructive) { model.disconnect() }
            } label: {
                HStack(spacing: 4) {
                    Text(state.title + (state.dirty ? " •" : "")).lgFit()
                    Image(systemName: "chevron.down").font(.lgIcon(size: 10))
                }
                .font(.lg(size: 14, weight: .semibold))
                .foregroundColor(PadColor.text)
            }
            .frame(maxWidth: 112, alignment: .leading)
            .modifier(TextScalePopover(show: $showTextSize))

            HStack(spacing: 2) {
                let mode = PerformCatalog.entry(state.performMode ?? 0)
                TouchButton { model.stutterMode.toggle() } label: {
                    Text(mode.button).font(.lg(size: 11, weight: .heavy)).lgFit(min: 0.6)
                        .frame(width: 66, height: h)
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
                    Image(systemName: "chevron.down").font(.lgIcon(size: 11, weight: .bold))
                        .frame(width: 24, height: h)
                        .background(model.stutterMode ? PadColor.queued.opacity(0.7) : PadColor.panel)
                        .foregroundColor(model.stutterMode ? .black : PadColor.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }

            TouchButton { model.send(.play) } label: { icon("play.fill", w: 40) }
            TouchButton { model.send(.stopAll) } label: { icon("stop.fill", w: 40) }
            // ARM a grid clip and SLICE: its slices to the pads.
            if page == .clips, state.drums != nil {
                SliceArmControls(player: model.player, slices: state.drums?.slices, height: h, font: 11, compact: true) { page = .pads }
            }

            HStack(spacing: 2) {
                TouchButton { model.send(.setBpm((state.bpm - 1).rounded())) } label: { icon("minus", w: 28, size: 12) }
                Text(formatBpm(bpmDrag ?? state.bpm))
                    .font(.lg(size: 17, weight: .semibold).monospacedDigit())
                    .frame(width: 46, height: h)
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
                TouchButton { model.send(.setBpm((state.bpm + 1).rounded())) } label: { icon("plus", w: 28, size: 12) }
            }

            if model.stutterMode {
                // Sizes in view and without menus: they are changed with the pads held down.
                let current = state.stutterDivision ?? 0.25
                HStack(spacing: 1) {
                    ForEach([(2.0, "1/2"), (1.0, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32")], id: \.0) { d in
                        TouchButton { model.send(.param(target: "stutter/div", value: d.0)) } label: {
                            Text(d.1).font(.lg(size: 12, weight: d.0 == current ? .bold : .regular).monospacedDigit())
                                .frame(width: 36, height: h - 4)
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
                Menu {
                    Section("Root note") {
                        ForEach(0..<12, id: \.self) { pc in
                            Button {
                                model.send(.setKey(tonic: pc, minor: state.keyMinor))
                            } label: {
                                if pc == state.keyTonic { Label(TopBar.notes[pc], systemImage: "checkmark") } else { Text(TopBar.notes[pc]) }
                            }
                        }
                    }
                    Section("Mode") {
                        Button { model.send(.setKey(tonic: state.keyTonic, minor: false)) } label: {
                            if !state.keyMinor { Label("Major", systemImage: "checkmark") } else { Text("Major") }
                        }
                        Button { model.send(.setKey(tonic: state.keyTonic, minor: true)) } label: {
                            if state.keyMinor { Label("Minor", systemImage: "checkmark") } else { Text("Minor") }
                        }
                    }
                } label: {
                    Text(TopBar.notes[state.keyTonic] + (state.keyMinor ? "m" : ""))
                        .font(.lg(size: 15, weight: .semibold))
                        .frame(width: 46, height: h).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .foregroundColor(PadColor.text)

                Menu {
                    ForEach([(0.0, "No quantize"), (1, "1/4"), (2, "1/2"), (4, "1 bar"), (8, "2 bars")], id: \.0) { q in
                        Button(q.1) { model.send(.setQuantum(q.0)) }
                    }
                } label: {
                    Text(quantumShort(state.quantum)).font(.lg(size: 13))
                        .frame(width: 46, height: h).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .foregroundColor(PadColor.text)
            }

            Spacer(minLength: 0)
            SearchButton(model: model, compact: true)
            SuggestButton(model: model, compact: true)

            // CLIPS ↔ MIX: on the iPhone they don't fit at the same time.
            HStack(spacing: 2) {
                pageButton("CLIPS", .clips)
                pageButton("MIX", .mix)
                if state.drums != nil { pageButton("PADS", .pads) }
            }
            .padding(2)
            .background(PadColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            if !model.stutterMode {
                PhoneStatus(model: model, meters: meters, playing: state.playing)
            }
        }
        .sheet(isPresented: $showHelp) { HelpSheet() } // HELP, from the session menu
    }

    private func pageButton(_ title: String, _ p: PhoneView.Page) -> some View {
        TouchButton { page = p } label: {
            Text(title).font(.lg(size: 11, weight: page == p ? .heavy : .semibold))
                .frame(width: 54, height: h - 4)
                .background(page == p ? Color.lgShade(0.3) : Color.clear)
                .foregroundColor(page == p ? PadColor.text : PadColor.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        }
    }

    private func icon(_ name: String, w: CGFloat, size: CGFloat = 15) -> some View {
        Image(systemName: name).font(.lgIcon(size: size, weight: .semibold))
            .frame(width: w, height: h).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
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

    private func quantumShort(_ q: Double) -> String {
        switch q {
        case 0: return "free"
        case 1: return "1/4"
        case 2: return "1/2"
        case 8: return "2 bars"
        default: return "1 bar"
        }
    }
}

/// Position (bar.beat.semi) and, below, how the connection and CPU are doing.
struct PhoneStatus: View {
    @ObservedObject var model: PadModel
    @ObservedObject var meters: MetersModel
    let playing: Bool

    var body: some View {
        let s = meters.meters.sixteenth
        VStack(alignment: .trailing, spacing: 0) {
            Text("\(s / 16 + 1).\(s / 4 % 4 + 1).\(s % 4 + 1)")
                .font(.lg(size: 14, weight: .medium).monospacedDigit())
                .foregroundColor(playing ? PadColor.text : PadColor.secondary)
            HStack(spacing: 3) {
                if model.transport == "ipad" {
                    Image(systemName: Device.symbol).font(.lgIcon(size: 8))
                } else {
                    Image(systemName: model.transport == "wifi" ? "wifi" : "cable.connector")
                        .font(.lgIcon(size: 8)).foregroundColor(PadColor.playing)
                    Text(model.latencyMs.map { String(format: "%.0f ms", $0) } ?? "—")
                }
                Text("\(meters.meters.load)%")
            }
            .font(.lg(size: 9).monospacedDigit())
            .foregroundColor(PadColor.secondary)
        }
        .frame(width: 66, alignment: .trailing)
    }
}

// MARK: - Mixer

struct PhoneMixer: View {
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
                VStack(spacing: 4) {
                    TouchButton { model.send(.stopTrack(track: t)) } label: {
                        Image(systemName: "stop.fill").font(.lgIcon(size: 11))
                            .foregroundColor(track.queuedSlot == -1 ? PadColor.queued : PadColor.secondary)
                            .frame(width: stripW, height: 30).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    Fader(db: track.volumeDb, meter: MeterSource(meters: meters, track: t)) { model.send(.setVolume(track: t, db: $0)) }
                        .frame(width: stripW)
                    HStack(spacing: 4) {
                        Toggle2(label: "M", on: track.mute, color: PadColor.mute) { model.send(.setMute(track: t, on: !track.mute)) }
                        Toggle2(label: "S", on: track.solo, color: PadColor.solo) { model.send(.setSolo(track: t, on: !track.solo)) }
                    }
                    .frame(width: stripW)
                    PadFXButton(model: model, state: state, track: t)
                        .frame(width: stripW)
                }
            }
            VStack(spacing: 4) {
                TouchButton { model.send(.stopAll) } label: {
                    Image(systemName: "stop.fill").font(.lgIcon(size: 11))
                        .frame(width: sceneW, height: 30).background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 5))
                }
                Fader(db: state.masterDb, meter: MeterSource(meters: meters, track: -1)) { model.send(.setMaster(db: $0)) }
                    .frame(width: sceneW)
                Text("Master").font(.lg(size: 10, weight: .semibold)).foregroundColor(PadColor.secondary)
                    .frame(width: sceneW, height: 72)
            }
        }
    }
}
