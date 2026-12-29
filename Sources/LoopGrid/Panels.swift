import AppKit
import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// What comes up over the window: a track's effects, key, quantize and session
/// (`KeyboardMap.Panel`). One at a time; while open, the keyboard is its own (its keys are
/// painted inside) and the rest dims. Esc, click outside or its button again close it.
///
/// They go inside the window, not in an AppKit popover: so keys don't depend on which
/// window has focus and `ui-snapshot --panel` paints them without showing anything.

extension View {
    /// Where a panel's button is (to bring it out next to it): `LGAnchorKey`, shared with the
    /// iPad views (the PADS kit, the lessons, JOURNEY).
    func panelAnchor(_ panel: KeyboardMap.Panel) -> some View {
        lgAnchor(panel.anchorID)
    }

    func panelChrome() -> some View {
        clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.22), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
    }
}

/// The top layer: dimmed background (click: close) and the open panel next to its button.
struct PanelLayer: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var keys = KeyboardMap.shared
    let anchors: [String: Anchor<CGRect>]

    var body: some View {
        GeometryReader { proxy in
            if let p = keys.panel, p.overlays, p.kind != .fx || model.page == .clips {
                ZStack(alignment: .topLeading) {
                    // “Menu of a clip”: without dimming, so the clip keys are visible.
                    Color.black.opacity(p == .clipPick ? 0.08 : 0.3)
                        .contentShape(Rectangle())
                        .onTapGesture { keys.panel = nil }
                    PanelPlacement(anchor: anchors[p.anchorID].map { proxy[$0] }, above: p.above) {
                        content(p).panelChrome().lgManual(Self.manual(p))
                    }
                }
            }
        }
    }

    /// The manual section of each panel.
    private static func manual(_ p: KeyboardMap.Panel) -> String {
        switch p {
        case .fx: return "efectos"
        case .tonic: return "tono"
        case .quantum: return "cuantizar"
        case .session: return "sesiones"
        case .select: return "selec"
        case .clipPick, .slot: return "menu-clip"
        case .list(.kit): return "pads"
        case .list(.lesson): return "lecciones"
        case .list(.travelFrom), .list(.travelTo): return "travesia"
        case .list(.decks): return "platos"
        case .link: return "mac-ipad"
        case .sequence: return "secuencias"
        case .share: return "compartir"
        case .tablet: return "tableta"
        case .settings: return "ajustes"
        case .outputs: return "auriculares"
        case .sample: return "samplear"
        }
    }

    @ViewBuilder private func content(_ p: KeyboardMap.Panel) -> some View {
        switch p {
        case .fx(let t): FXPanel(session: model.visibleSession, fine: model.visibleSession.fine, track: t)
        case .tonic: TonicPanel(model: model, session: model.session)
        case .quantum: QuantumPanel(session: model.session)
        case .session: SessionPanel(model: model, session: model.session)
        case .clipPick: ClipPickPanel()
        case .slot(let id): SlotPanel(model: model, session: model.visibleSession, id: id)
        case .list(let kind): ListPanel(model: model, kind: kind)
        case .link: LinkPanel(model: model, hub: model.controller, mirror: model.mirror)
        case .sequence(let t): SequencePanel(model: model, session: model.visibleSession, track: t)
        case .share: SharePanel(model: model, share: model.share)
        case .tablet: TabletPanel(model: model, tablet: model.tablet)
        case .settings: SettingsPanel(model: model, session: model.visibleSession)
        case .outputs: if let r = model.outputs { OutputsPanel(model: model, session: model.visibleSession, router: r) }
        case .sample: SamplePanel(model: model, session: model.visibleSession, mic: model.visibleSession.mic, songs: model.songs)
        case .select: EmptyView()
        }
    }
}

/// Places the panel below its button (or above, the effects one, which comes from the mixer),
/// without leaving the window. With no button in view, centered at the top.
struct PanelPlacement: Layout {
    let anchor: CGRect?
    let above: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let v = subviews.first else { return }
        let s = v.sizeThatFits(.unspecified)
        let a = anchor ?? CGRect(x: bounds.width / 2, y: 40, width: 0, height: 0)
        var x = above || anchor == nil ? a.midX - s.width / 2 : a.minX
        var y = above ? a.minY - 8 - s.height : a.maxY + 8
        // If it doesn't fit on that side, on the other.
        if !above, y + s.height > bounds.height - 8, a.minY - 8 - s.height >= 8 { y = a.minY - 8 - s.height }
        if above, y < 8, a.maxY + 8 + s.height <= bounds.height - 8 { y = a.maxY + 8 }
        x = min(max(8, x), max(8, bounds.width - s.width - 8))
        y = min(max(8, y), max(8, bounds.height - s.height - 8))
        v.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading, proposal: ProposedViewSize(s))
    }
}

/// Panel title, and on the right close (with its key, esc).
struct PanelHeader: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.lg(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 16)
            KeyHint(.closePanel)
            Button { KeyboardMap.shared.panel = nil } label: {
                Image(systemName: "xmark").font(.lg(size: 10, weight: .bold)).foregroundColor(Palette.secondary)
            }
            .buttonStyle(.plain)
            .lgHelp("Close (esc)")
        }
    }
}

/// Top bar button that opens a panel (key, quantize): the value and the little arrow.
struct PanelButton: View {
    @ObservedObject private var keys = KeyboardMap.shared
    let panel: KeyboardMap.Panel
    let title: String
    var weight: Font.Weight = .medium

    var body: some View {
        Button { keys.toggle(panel) } label: {
            HStack(spacing: 4) {
                Text(title).font(.lg(size: 12, weight: weight)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.lg(size: 9))
            }
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(keys.panel == panel ? Palette.clip : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .panelAnchor(panel)
    }
}

/// Key: the 12 notes on the number row (1 = C … ¡ = B), as on the keyboard.
struct TonicPanel: View {
    let model: AppModel
    @ObservedObject var session: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Key")
            HStack(spacing: 4) {
                ForEach(0..<12, id: \.self) { pc in
                    VStack(spacing: 4) {
                        Chip(title: NoteName.pitchClass(pc), selected: session.key.tonic == pc, hue: nil) {
                            session.setKey(MusicalKey(tonic: pc, mode: session.key.mode))
                            KeyboardMap.shared.panel = nil
                        }
                        .frame(width: lgs(44))
                        .lgHelp("Sets the session to \(NoteName.pitchClass(pc)): the clips are transposed to that key.")
                        KeyHint(.pickTonic(pc))
                    }
                }
            }
            Text("Scale each clip moves up or down along (clip menu, + and −)").font(.lg(size: 11)).foregroundColor(Palette.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(lgs(138)), spacing: 4), count: 4), spacing: 6) {
                ForEach(Array(ScaleKind.allCases.enumerated()), id: \.offset) { i, k in
                    HStack(spacing: 4) {
                        Chip(title: k.title, selected: session.scale == k, hue: nil) { model.eachDeck { $0.setScale(k) } }
                            .lgHelp("The \(k.title.lowercased()) scale: the notes a clip moves through when you raise or lower it by degrees.")
                        KeyHint(.ui("scale.\(i)")).frame(width: lgs(18))
                    }
                }
            }
        }
        .padding(14)
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }
}

/// Quantize: when what is launched comes in (1 = none … 5 = 2 bars).
struct QuantumPanel: View {
    @ObservedObject var session: SessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(title: "Quantize")
            HStack(spacing: 4) {
                ForEach(KeyboardMap.quanta.indices, id: \.self) { i in
                    let q = KeyboardMap.quanta[i]
                    VStack(spacing: 4) {
                        Chip(title: TopBar.quantumTitle(q), selected: session.quantum == q, hue: nil) {
                            session.setQuantum(q)
                            KeyboardMap.shared.panel = nil
                        }
                        .frame(width: lgs(90))
                        .lgHelp(ControlHelp.quantum(q))
                        KeyHint(.pickQuantum(i))
                    }
                }
            }
        }
        .padding(14)
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }
}

/// Session: the old menu's items, each with its letter, and the saved ones (↑ ↓ and ⏎).
struct SessionPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader(title: "Session · \(model.title)")
            VStack(alignment: .leading, spacing: 1) {
                row(.sessionNew, "New")
                row(.sessionOpen, "Open…")
                row(.sessionSave, "Save")
                row(.sessionSaveAs, "Save as…")
                row(.sessionSort, "Sort all columns: from soft to loud")
                row(.sessionAutoSort, "Always keep them sorted", check: session.autoSort)
                row(.sessionFolder, "Show sessions folder")
                row(.ui("export.sounding"), "Export only what's playing to Ableton…", disabled: model.exporting)
                row(.sessionExport, model.exporting ? "Exporting…" : "Export to Ableton Live…", disabled: model.exporting)
            }
            Divider()
            HStack(spacing: 4) {
                Text("Saved (\(model.savedSessions.count))")
                    .font(.lg(size: 11, weight: .semibold)).foregroundColor(Palette.secondary)
                Spacer(minLength: 8)
                KeyHint(.sessionMove(-1))
                KeyHint(.sessionMove(1))
                Text("choose").font(.lg(size: 10)).foregroundColor(Palette.secondary)
                KeyHint(.sessionPick).padding(.leading, 4)
                Text("open").font(.lg(size: 10)).foregroundColor(Palette.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(model.savedSessions.enumerated()), id: \.offset) { i, url in
                            Button {
                                keys.panel = nil
                                DispatchQueue.main.async { model.open(url) }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(url.deletingPathExtension().lastPathComponent).font(.lg(size: 12)).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if url == model.currentURL {
                                        Text("open").font(.lg(size: 10)).foregroundColor(Palette.secondary)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(height: lgs(22))
                                .background(RoundedRectangle(cornerRadius: 4).fill(i == keys.sessionCursor ? Palette.clip : Color.clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .lgHelp("Opens this saved session. If there are unsaved changes, asks first.")
                            .id(i)
                        }
                    }
                }
                .frame(height: lgs(300))
                .onAppear { proxy.scrollTo(keys.sessionCursor, anchor: .center) }
                .onChange(of: keys.sessionCursor) { _, v in proxy.scrollTo(v, anchor: .center) }
            }
        }
        .padding(14)
        .frame(width: lgs(420))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private func row(_ action: KeyboardMap.Action, _ title: String, check: Bool? = nil, disabled: Bool = false) -> some View {
        Button { keys.perform(action, model: model) } label: {
            HStack(spacing: 8) {
                KeyHint(action).frame(minWidth: lgs(18), alignment: .leading)
                if let check {
                    Image(systemName: check ? "checkmark.square.fill" : "square").font(.lg(size: 11))
                }
                Text(title).font(.lg(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: lgs(22))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .lgHelp(ControlHelp.session(action))
    }
}

/// “Menu of a clip” (↓): first the clip's key; then its right-click items come up.
struct ClipPickPanel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader(title: "Clip menu")
            Text("Press the clip's key (with ⇧ for scenes 5-8): you get the same as with a right-click, each thing with its letter.")
                .font(.lg(size: 12)).foregroundColor(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: lgs(360))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }
}

/// What the right click on a cell offers, with letters.
struct SlotPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    let id: SlotID

    var body: some View {
        let info = session.slot(id)
        let ready = info.status == .ready
        let file = info.path != nil
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader(title: "\(session.mix[id.track].title) · scene \(id.scene + 1)")
            Text(info.status == .empty ? "empty" : SlotInfo.displayName(info.name))
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
                row("slot.load", "Load sample…")
                row("slot.scratch", "Scratch", enabled: ready)
                row("slot.listen", session.phonesSlot == id ? "Stop listening to it in the headphones" : "Listen only in the headphones", enabled: ready)
                if let m = session.dupes.mark(id) {
                    row("slot.distinct", "Swap for a different one (similar to scene \(m.of + 1), \(m.pct)%)")
                }
                row("slot.morph", morphTitle, enabled: ready)
                row("slot.morphBars", "Fade bars: \(session.clipMorph.bars)")
                row("slot.seq", "Column sequences…")
                Divider().padding(.vertical, 3)
                ClonesView(session: session, cloner: session.cloner, model: model, id: id)
                Divider().padding(.vertical, 3)
                HStack(spacing: 6) {
                    degree("slot.degree-", "−", file)
                    degree("slot.degree+", "+", file)
                    degree("slot.degree0", "0", file && info.degree != 0)
                    Text("Pitch in the scale: " + session.degreeText(id)).font(.lg(size: 12)).lineLimit(1).opacity(file ? 1 : 0.45)
                }
                .padding(.horizontal, 6).frame(height: lgs(24))
                row("slot.scale", "Scale: \(session.scale.title)")
                Divider().padding(.vertical, 3)
                row("slot.kind", "Type: " + kindTitle(info.kindOverride), enabled: file)
                row("slot.autoPitch", "Match key automatically", check: info.autoPitch, enabled: file)
                row("slot.finder", "Show in Finder", enabled: file)
                row("slot.copy", "Copy analysis (JSON)", enabled: file)
                row("slot.arm", session.drums.armed == id ? "Disarm" : "Arm to slice on the pads", enabled: ready)
                row("slot.mark", model.selection.contains(track: id.track, scene: id.scene) ? "Remove from SELECT" : "Mark for SELECT",
                    enabled: ready)
                row("slot.clear", "Empty cell", enabled: info.status != .empty)
                Divider().padding(.vertical, 3)
                row("slot.rename", "Rename track…")
                row("slot.sort", "Sort column: from soft (top) to loud (bottom)")
            }
        }
        .padding(14)
        .frame(width: lgs(480))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    static let morphBarChoices = [1, 2, 4, 8, 16, 32]

    /// What is going to happen on fading: direct or with a bridge.
    private var morphTitle: String {
        guard session.transportPlaying, let from = session.playingSlot[id.track] else { return "Fade into this one (nothing is playing now: it just comes in)" }
        guard from != id.scene else { return "Fade into this one (it's already playing)" }
        let via = session.clipMorph.bridge(track: id.track, from: from, to: id.scene)
        return "Fade scene \(from + 1) into this one" + (via.map { ", through scene \($0 + 1)" } ?? "")
    }

    private func degree(_ key: String, _ title: String, _ enabled: Bool) -> some View {
        Button { keys.perform(.ui(key), model: model) } label: {
            HStack(spacing: 3) { Text(title); KeyHint(.ui(key)) }.barChip()
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.45)
        .lgHelp(ControlHelp.text(key))
    }

    private func kindTitle(_ k: SampleKind?) -> String {
        switch k {
        case .none: return "automatic"
        case .some(.loop): return "loop"
        case .some(.oneShot): return "one-shot"
        }
    }

    private func row(_ key: String, _ title: String, check: Bool? = nil, enabled: Bool = true) -> some View {
        Button { keys.perform(.ui(key), model: model) } label: {
            HStack(spacing: 8) {
                KeyHint(.ui(key)).frame(minWidth: lgs(22), alignment: .leading)
                if let check { Image(systemName: check ? "checkmark.square.fill" : "square").font(.lg(size: 11)) }
                Text(title).font(.lg(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: lgs(22))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .lgHelp(ControlHelp.text(key))
    }
}

/// A list to choose with ↑ ↓ and ⏎ (or click): PADS kits, lessons, JOURNEY origin and destination.
struct ListPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var keys = KeyboardMap.shared
    @ObservedObject private var drums: DrumController
    @ObservedObject private var scapes: LandscapeRecorder
    let kind: KeyboardMap.Panel.ListKind

    init(model: AppModel, kind: KeyboardMap.Panel.ListKind) {
        self.model = model
        self.kind = kind
        drums = model.visibleSession.drums
        scapes = model.visibleSession.scapes
    }

    private var title: String {
        switch kind {
        case .kit: return "Sound kit"
        case .lesson: return "Learn: lessons"
        case .travelFrom: return "JOURNEY from"
        case .travelTo: return "JOURNEY to"
        case .decks: return "Load on deck \(DeckPair.letters[model.loadTarget])"
        }
    }

    var body: some View {
        let entries = keys.listEntries(kind, model: model)
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader(title: title)
            HStack(spacing: 4) {
                KeyHint(.ui("list.up"))
                KeyHint(.ui("list.down"))
                Text("choose").font(.lg(size: 10)).foregroundColor(Palette.secondary)
                KeyHint(.ui("list.pick")).padding(.leading, 4)
                Text("accept").font(.lg(size: 10)).foregroundColor(Palette.secondary)
                Spacer(minLength: 0)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(entries.enumerated()), id: \.offset) { i, e in
                            if e.header {
                                Text(e.title).font(.lg(size: 11, weight: .semibold)).foregroundColor(Palette.secondary)
                                    .padding(.top, 6).padding(.horizontal, 6).id(i)
                            } else {
                                Button {
                                    keys.panel = nil
                                    e.run()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "checkmark").font(.lg(size: 10, weight: .bold)).opacity(e.checked ? 1 : 0)
                                        Text(e.title).font(.lg(size: 12)).lineLimit(1)
                                        Spacer(minLength: 4)
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(height: lgs(22))
                                    .background(RoundedRectangle(cornerRadius: 4).fill(i == keys.listCursor ? Palette.clip : Color.clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(i)
                            }
                        }
                    }
                }
                .frame(height: min(lgs(340), CGFloat(entries.count) * lgs(23) + 8))
                .onAppear { proxy.scrollTo(keys.listCursor, anchor: .center) }
                .onChange(of: keys.listCursor) { _, v in proxy.scrollTo(v, anchor: .center) }
            }
        }
        .padding(14)
        .frame(width: lgs(380))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }
}
