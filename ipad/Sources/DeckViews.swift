import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

// MARK: - Two decks (Standalone mode)
//
// On the left the grid of deck A; swiping left (from the A/B bar, the track
// headers or the gaps between pads), that of B. The rest of the screen (top bar,
// mixer, PADS, LANDSCAPES…) belongs to the visible deck. At the bottom, the crossfader.

extension PadModel {
    /// The state of a deck: the visible one or the other.
    func deckState(_ d: Int) -> RemoteState? { d == decks.visible ? state : otherState }

    /// Go to page `p` (0 = A, 1 = B). If B has a song, it also switches to driving B.
    func showPage(_ p: Int) {
        guard p != page else { return }
        page = p
        localEngine?.setVisible(p)
    }

    func send(_ command: RemoteCommand, deck d: Int) {
        guard let e = localEngine else { return send(command) }
        e.send(command, deck: d)
    }

    func loadInB(_ name: String) {
        localEngine?.loadB(name) { [weak self] ok in
            guard let self, ok, page == 1 else { return }
            localEngine?.setVisible(1)
        }
    }

    func removeB() {
        page = 0
        localEngine?.removeB()
    }

    func setCrossfader(_ x: Double) { localEngine?.setCrossfader(x) }
    func setCurve(_ c: DeckPair.Curve) { localEngine?.setCurve(c) }
    func setKeyChoice(_ c: DeckPair.KeyChoice) { localEngine?.setKeyChoice(c) }
    var autoFader: AutoFader? { localEngine?.pair.auto }

    /// Saves the combination of the two decks to the hub (`mashups/<nombre>.json`, _vN if it exists).
    func savePlatos(name: String? = nil) {
        guard let e = localEngine else { return }
        platosMessage = "Saving to the hub…"
        Task { @MainActor in
            do {
                let n = try await e.savePlatos(name: name)
                platosMessage = "Saved to the hub: mashups/\(n).json"
            } catch {
                platosMessage = "Could not save: \(error.localizedDescription)"
            }
        }
    }

    /// Opens a two-deck mashup from its JSON (`mashups/<nombre>.json` with
    /// `"kind": "platos"`). For the MASHUPS list on the start screen: loads A and B
    /// (their samples download on the fly), their mix, tempo, key and crossfader, and relaunches what
    /// was playing. If nothing is open, it switches to Standalone and opens A's song first.
    /// Returns false if the JSON is not a deck mashup.
    @discardableResult
    func openPlatos(json: Data) -> Bool {
        guard PlatosMashup.isPlatos(json), let m = try? JSONDecoder().decode(PlatosMashup.self, from: json) else { return false }
        openPlatos(m)
        return true
    }

    /// For the MASHUPS list: reads its JSON from Hub/ (or downloads it from the hub) and opens it.
    static func openPlatos(info: SessionInfo, model: PadModel) {
        let ui = StartUI.shared
        guard let rel = info.hubRel else {
            ui.notice = "“\(info.name)” is a two-deck mashup, but its place on the hub is unknown."
            return
        }
        ui.notice = nil
        if let d = try? Data(contentsOf: HubLocal.hubDir.appendingPathComponent(rel)), model.openPlatos(json: d) { return }
        Task { @MainActor in
            guard let api = HubConfig.api() else { ui.notice = "The hub token is needed to download “\(info.name)”."; return }
            do {
                let d = try await api.data(rel)
                PlatosHub.cache(rel, d)
                if !model.openPlatos(json: d) { ui.notice = "“\(info.name)” is not a valid two-deck mashup." }
            } catch {
                ui.notice = "Could not download “\(info.name)”: \(error.localizedDescription)"
            }
        }
    }

    func openPlatos(_ m: PlatosMashup) {
        platosMessage = "Opening “\(m.name)”…"
        Task { @MainActor in
            if localEngine == nil {
                if mode != .standalone { mode = .standalone }
                playLocal(m.a.session.name)
                let end = Date().addingTimeInterval(60)
                while !connected, Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            guard let e = localEngine else { platosMessage = "Could not open: there is no engine"; return }
            do {
                try await e.openPlatos(m)
                platosMessage = "“\(m.name)”: A “\(m.a.session.name)” · B “\(m.b.session.name)”"
            } catch {
                platosMessage = "Could not open “\(m.name)”: \(error.localizedDescription)"
            }
        }
    }

    /// The two-deck stuff only exists in Standalone (the Mac in Remote mode has a single deck).
    var decksEnabled: Bool { localEngine != nil && !Device.isPhone }
}

/// At the top: “A: <tema>  ·  B: <tema>”. Tapping one goes to its grid; swiping too.
struct DeckStrip: View {
    @ObservedObject var model: PadModel

    var body: some View {
        let d = model.decks
        HStack(spacing: 10) {
            deck(0, title: d.titleA, key: d.keyA)
            Text("·").foregroundColor(PadColor.secondary)
            deck(1, title: d.titleB ?? d.loadingB.map { "opening “\($0)”…" } ?? "empty — swipe to load another song", key: d.keyB)
            Spacer(minLength: 0)
            if d.hasB {
                Text("\(Int(d.bpm.rounded())) BPM both · \(d.keyChoice.title)")
                    .foregroundColor(PadColor.secondary)
            }
            StripCPU(meters: model.metersModel)
            LinkPill(model: model, hub: model.controller, mirror: model.mirror)
            HStack(spacing: 4) { HelpButton(width: 34); TextScaleButton(width: 34); AboutButton() }.frame(height: 24)
            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { i in
                    Circle().fill(model.page == i ? PadColor.text : PadColor.secondary.opacity(0.4)).frame(width: 7, height: 7)
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(PadColor.panel.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 20).onEnded { v in
            if v.translation.width < -40 { model.showPage(1) } else if v.translation.width > 40 { model.showPage(0) }
        })
    }

    private func deck(_ i: Int, title: String, key: String?) -> some View {
        Button { model.showPage(i) } label: {
            HStack(spacing: 5) {
                Text(i == 0 ? "A:" : "B:").font(.system(size: 13, weight: .heavy))
                Text(title).fontWeight(model.page == i ? .semibold : .regular)
                if let key, model.decks.hasB { Text(key).font(.system(size: 11)).foregroundColor(PadColor.secondary) }
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(model.page == i ? Color.lgShade(0.3) : Color.clear)
            .clipShape(Capsule())
            .foregroundColor(i == 1 && model.decks.titleB == nil ? PadColor.secondary : PadColor.text)
        }
        .accessibilityIdentifier("plato-\(i == 0 ? "A" : "B")")
    }
}

/// The two grids side by side; the one for `model.page` is shown. A finger starting on a
/// pad plays the pad (as usual); one starting outside the pads swipes between grids.
struct DeckPager<Page: View>: View {
    @ObservedObject var model: PadModel
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let page: (RemoteState) -> Page
    @GestureState private var drag: CGFloat = 0
    private let gap: CGFloat = 28

    var body: some View {
        if model.decksEnabled {
            let x = -CGFloat(model.page) * (width + gap) + drag + (model.deckPeek ? -0.42 * width : 0)
            HStack(alignment: .top, spacing: gap) {
                deck(0)
                deck(1)
            }
            .offset(x: x)
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24)
                .updating($drag) { v, s, _ in
                    guard abs(v.translation.width) > abs(v.translation.height) else { return }
                    var t = v.translation.width
                    // Elastic stop at the sides.
                    if (model.page == 0 && t > 0) || (model.page == 1 && t < 0) { t /= 4 }
                    s = t
                }
                .onEnded { v in
                    let w = v.predictedEndTranslation.width
                    if model.page == 0, w < -width / 4 { model.showPage(1) }
                    if model.page == 1, w > width / 4 { model.showPage(0) }
                })
            .animation(.spring(response: 0.35, dampingFraction: 0.88), value: model.page)
            .animation(.spring(response: 0.35, dampingFraction: 0.88), value: model.deckPeek)
        } else if let st = model.state {
            page(st)
        }
    }

    @ViewBuilder private func deck(_ d: Int) -> some View {
        Group {
            if let st = model.deckState(d) {
                VStack(spacing: 6) { page(st) }
            } else {
                LoadDeckPanel(model: model)
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }
}

/// Deck B empty: “Load song in B” with the list of songs and sessions.
struct LoadDeckPanel: View {
    @ObservedObject var model: PadModel
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Deck B").font(.system(size: 26, weight: .bold))
                Text("another song at the same time as “\(model.decks.titleA)”, at its tempo and in its bar")
                    .font(.system(size: 15)).foregroundColor(PadColor.secondary)
                Spacer()
                Button { model.showPlatos = true } label: {
                    Label("Two-deck mashups…", systemImage: "square.stack.3d.up")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 38)
                        .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .foregroundColor(PadColor.text)
            }
            if let l = model.decks.loadingB {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Opening “\(l)” in deck B\(model.decks.message.map { " — \($0)" } ?? "")…")
                }
                .font(.system(size: 15))
            } else if let m = model.decks.message {
                Label(m, systemImage: "exclamationmark.triangle").foregroundColor(PadColor.queued)
            }
            Menu {
                ForEach(model.localSessions.filter { $0 != model.decks.titleA }, id: \.self) { name in
                    Button(name) { model.loadInB(name) }
                }
            } label: {
                Label("Load song in B", systemImage: "plus.rectangle.on.rectangle")
                    .font(.system(size: 18, weight: .semibold))
                    .padding(.horizontal, 18).frame(height: 48)
                    .background(PadColor.playing).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityIdentifier("cargar-B")
            Text("Songs and sessions").font(.headline).foregroundColor(PadColor.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(model.localSessions.filter { $0 != model.decks.titleA }, id: \.self) { name in
                        TouchButton { model.loadInB(name) } label: {
                            HStack {
                                Image(systemName: "music.note.list").foregroundColor(PadColor.secondary)
                                Text(name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 15))
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PadColor.empty.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .foregroundColor(PadColor.text)
    }
}

/// At the bottom, with a song on each deck: A↔B crossfader, curve, key and the Mix view.
struct CrossfaderBar: View {
    @ObservedObject var model: PadModel
    /// Inside the Mix view the button to open it isn't needed.
    var mixButton = true

    var body: some View {
        let d = model.decks
        HStack(spacing: 10) {
            Text("A").font(.system(size: 15, weight: .heavy))
            Crossfader(value: d.crossfader) { model.setCrossfader($0) }
                .frame(maxWidth: 520)
            Text("B").font(.system(size: 15, weight: .heavy))
            Menu {
                ForEach(DeckPair.Curve.allCases, id: \.self) { c in
                    Button { model.setCurve(c) } label: {
                        if c == d.curve { Label(curveTitle(c), systemImage: "checkmark") } else { Text(curveTitle(c)) }
                    }
                }
            } label: { chip("Curve: \(d.curve.title)") }
            KeyChoiceMenu(model: model) { chip("\($0)") }
            AutoFaderMenu(model: model) { chip(d.autoOn ? "Auto: \(d.autoMode.title)" : "Auto: off", icon: "arrow.left.arrow.right", on: d.autoOn) }
            if mixButton {
                Button { model.showDeckMix = true } label: { chip("Mix A·B", icon: "slider.vertical.3") }
                    .accessibilityIdentifier("mezcla")
            }
            Spacer(minLength: 0)
            if let m = d.autoOn ? d.autoWhy : model.platosMessage {
                Text(m).font(.system(size: 12)).foregroundColor(PadColor.secondary).lineLimit(1)
            }
        }
        .foregroundColor(PadColor.text)
    }

    private func curveTitle(_ c: DeckPair.Curve) -> String {
        c == .power ? "Soft (constant power, −3 dB in the center)" : "Cut (both at full level up to the edge)"
    }

    private func chip(_ t: String, icon: String? = nil, on: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon) }
            Text(t)
        }
        .font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
        .padding(.horizontal, 10).frame(height: 32)
        .background(on ? PadColor.queued : PadColor.panel).foregroundColor(on ? .black : PadColor.text)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// The automatic crossfader: on or off, how it moves and every how many bars.
struct AutoFaderMenu<Label: View>: View {
    @ObservedObject var model: PadModel
    @ViewBuilder let label: () -> Label

    var body: some View {
        let d = model.decks
        Menu {
            Toggle("Automatic crossfader", isOn: Binding(get: { d.autoOn }, set: { model.autoFader?.setOn($0) }))
            Section("How it moves") {
                ForEach(AutoFader.Mode.allCases, id: \.self) { m in
                    Button { model.autoFader?.setMode(m) } label: {
                        if m == d.autoMode { SwiftUI.Label(m.title, systemImage: "checkmark") } else { Text(m.title) }
                        Text(m.help)
                    }
                }
            }
            Section("Decides every") {
                ForEach(AutoFader.barChoices, id: \.self) { b in
                    Button { model.autoFader?.setBars(b) } label: {
                        let t = b == 1 ? "1 bar" : "\(b) bars"
                        if b == d.autoBars { SwiftUI.Label(t, systemImage: "checkmark") } else { Text(t) }
                    }
                }
            }
        } label: { label() }
        .accessibilityIdentifier("crossfader-solo")
    }
}

/// “Key of A / of B / in between”, with the resulting key in each case.
struct KeyChoiceMenu<Label: View>: View {
    @ObservedObject var model: PadModel
    @ViewBuilder let label: (String) -> Label

    var body: some View {
        let d = model.decks
        Menu {
            ForEach(DeckPair.KeyChoice.allCases, id: \.self) { c in
                Button { model.setKeyChoice(c) } label: {
                    let t = "\(c.title)\(detail(c))"
                    if c == d.keyChoice { SwiftUI.Label(t, systemImage: "checkmark") } else { Text(t) }
                }
            }
        } label: { label("Key: \(d.keyChoice.title.replacingOccurrences(of: "Key of ", with: "")) (\(d.keyA))") }
    }

    private func detail(_ c: DeckPair.KeyChoice) -> String {
        let d = model.decks
        switch c {
        case .a: return " (\(d.homeKeyA): B is transposed)"
        case .b: return d.homeKeyB.map { " (\($0): A is transposed)" } ?? ""
        case .middle: return " (both move toward each other)"
        }
    }
}

/// Horizontal crossfader: drag moves it, double tap leaves it centered (with a center magnet).
struct Crossfader: View {
    let value: Double
    let change: (Double) -> Void
    @State private var local: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, knob: CGFloat = 34
            let v = local ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(PadColor.panel).frame(height: 8)
                Rectangle().fill(PadColor.secondary.opacity(0.6)).frame(width: 2, height: 16).offset(x: w / 2 - 1)
                RoundedRectangle(cornerRadius: 5).fill(Color.lgShade(0.55))
                    .frame(width: knob, height: 26)
                    .overlay(Rectangle().fill(PadColor.background).frame(width: 2, height: 16))
                    .offset(x: CGFloat(v) * (w - knob))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    var x = Double((g.location.x - knob / 2) / (w - knob))
                    x = min(1, max(0, x))
                    if abs(x - 0.5) < 0.025 { x = 0.5 }
                    local = x
                    change(x)
                }
                .onEnded { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { local = nil } })
            .simultaneousGesture(TapGesture(count: 2).onEnded { change(0.5) })
        }
        .frame(height: 32)
        .accessibilityIdentifier("crossfader")
    }
}

/// “Mix” view: the two small mixers (volume, mute and solo of each track of A and B) and
/// the crossfader. For example, to remove A's vocals and keep B's.
struct DeckMixView: View {
    @ObservedObject var model: PadModel
    @Environment(\.dismiss) private var dismiss
    private static let silent = MetersModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Mix of the two decks").font(.system(size: 24, weight: .bold))
                Spacer()
                Button("Close") { model.showDeckMix = false; dismiss() }.font(.system(size: 18, weight: .semibold))
            }
            deckRow(0)
            deckRow(1)
            HStack(spacing: 12) {
                CrossfaderBar(model: model, mixButton: false)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PadColor.background.ignoresSafeArea())
        .foregroundColor(PadColor.text)
    }

    @ViewBuilder private func deckRow(_ d: Int) -> some View {
        let title = d == 0 ? model.decks.titleA : model.decks.titleB ?? "empty"
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(d == 0 ? "A" : "B").font(.system(size: 18, weight: .heavy))
                    .frame(width: 30, height: 30).background(Color.lgShade(0.3)).clipShape(RoundedRectangle(cornerRadius: 6))
                Text(title).font(.system(size: 17, weight: .semibold))
                if let st = model.deckState(d) {
                    Text("\(st.playing ? "playing" : "stopped") · \(st.tracks.filter { $0.playingSlot != nil }.count) tracks with a clip")
                        .font(.system(size: 13)).foregroundColor(PadColor.secondary)
                }
            }
            if let st = model.deckState(d) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(0..<8, id: \.self) { t in strip(st, d: d, t: t) }
                }
                .frame(height: 230)
            } else {
                Text("No song in deck B: swipe the grid to the left and load one.")
                    .foregroundColor(PadColor.secondary).frame(height: 60)
            }
        }
        .padding(12)
        .background(PadColor.panel.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func strip(_ st: RemoteState, d: Int, t: Int) -> some View {
        let tr = st.tracks[t]
        let meters = d == model.decks.visible ? model.metersModel : Self.silent
        return VStack(spacing: 5) {
            Text(tr.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 22)
                .background(tr.playingSlot != nil ? PadColor.playing.opacity(0.35) : Color.lgHue(PadColor.hue(t), saturation: 0.35, brightness: 0.45).opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            Fader(db: tr.volumeDb, meter: MeterSource(meters: meters, track: t)) { model.send(.setVolume(track: t, db: $0), deck: d) }
            HStack(spacing: 5) {
                Toggle2(label: "M", on: tr.mute, color: PadColor.mute) { model.send(.setMute(track: t, on: !tr.mute), deck: d) }
                Toggle2(label: "S", on: tr.solo, color: PadColor.solo) { model.send(.setSolo(track: t, on: !tr.solo), deck: d) }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Session menu: the two-deck entries and the headphones.
struct DeckMenuItems: View {
    @ObservedObject var model: PadModel

    var body: some View {
        if model.decksEnabled {
            Divider()
            if model.decks.hasB {
                Button("Save two-deck mashup to the hub") { model.savePlatos() }
                Button("Mix of the two decks…") { model.showDeckMix = true }
                Button("Remove the song from deck B", role: .destructive) { model.removeB() }
            } else {
                Button("Load another song in deck B…") { model.showPage(1) }
            }
            Button("Two-deck mashups…") { model.showPlatos = true }
        }
        // An older Mac has no headphones to offer.
        if model.deckState(0)?.phones != nil {
            Button(PhonesSheet.menuTitle(model), systemImage: "headphones") { model.showPhones = true }
        }
    }
}

/// Sheet for two-deck mashups: save the current one and open one from the hub.
struct PlatosSheet: View {
    @ObservedObject var model: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var list: [PlatosHub.Listed] = []
    @State private var loading = false
    @State private var error: String?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.decks.hasB {
                        TextField("Name", text: $name)
                        Button("Save to the hub") {
                            model.savePlatos(name: name.isEmpty ? nil : name)
                            dismiss()
                        }
                    } else {
                        Text("Load a song in deck B to save the combination.").foregroundColor(.secondary)
                    }
                } header: { Text("Save “A + B”") } footer: {
                    Text("It is saved on the hub (mashups/<name>.json): both songs, the tempo, the key, the crossfader, the mix of each deck and what is playing. It never overwrites: if the name exists, you get _v2, _v3…")
                }
                Section {
                    if loading { ProgressView() }
                    if let error { Text(error).foregroundColor(.orange) }
                    if !loading && list.isEmpty && error == nil { Text("There are none on the hub yet.").foregroundColor(.secondary) }
                    ForEach(list) { item in
                        Button {
                            model.openPlatos(item.mashup)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).font(.headline)
                                Text("A: \(item.mashup.a.session.name)  ·  B: \(item.mashup.b.session.name)  ·  \(Int(item.mashup.bpm.rounded())) BPM · \(item.mashup.keyChoice.title)")
                                    .font(.subheadline).foregroundColor(.secondary)
                            }
                        }
                    }
                } header: { Text("On the hub") }
            }
            .navigationTitle("Two-deck mashups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .task { await reload() }
        .onAppear { if name.isEmpty, let b = model.decks.titleB { name = "\(model.decks.titleA) + \(b)" } }
    }

    private func reload() async {
        guard let api = HubConfig.api() else { error = "The hub token is missing."; return }
        loading = true
        defer { loading = false }
        do { list = try await PlatosHub.list(api: api); error = nil } catch { self.error = error.localizedDescription }
    }
}

/// Sheets for the two decks: they go once on the main screen.
struct DeckSheets: ViewModifier {
    @ObservedObject var model: PadModel

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $model.showDeckMix) { DeckMixView(model: model) }
            .sheet(isPresented: $model.showPlatos) { PlatosSheet(model: model) }
            .sheet(isPresented: $model.showPhones) { PhonesSheet(model: model) }
    }
}
