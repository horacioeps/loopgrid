import LoopGridCore
import LoopGridRemote
import SwiftUI

/// Start screen (Standalone mode): SONGS, SESSIONS and MASHUPS, with search and the newest
/// on top; the same layout in the session menu; and the "Mix columns of 2 songs" editor.
/// What each thing is and where it's saved: `MashupColumns.swift`.
final class StartUI: ObservableObject {
    static let shared = StartUI()

    @Published var tab: SessionKind = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-start-tab"), i + 1 < args.count, let k = SessionKind(rawValue: args[i + 1]) { return k }
        return SessionKind(rawValue: UserDefaults.standard.string(forKey: "startTab") ?? "") ?? .tema
    }() {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "startTab") }
    }
    @Published var search = ""
    /// SONGS list: order (remembered) and genre and BPM range filters (nil = all).
    @Published var order: TemaOrder = TemaOrder(rawValue: UserDefaults.standard.string(forKey: "temaOrder") ?? "") ?? .recientes {
        didSet { UserDefaults.standard.set(order.rawValue, forKey: "temaOrder") }
    }
    @Published var genreFilter: String?
    @Published var bpmFilter: String?
    @Published var showMixer = ProcessInfo.processInfo.arguments.contains("-mezclar-columnas")
    /// Song that comes in as A when opening the editor ("Mix columns with another song…").
    var presetA: String?
    @Published var notice: String?

    func openMixer(a: String? = nil) {
        presetA = a
        showMixer = true
    }

    /// Opens a session (or a mashup of another kind, with whatever is registered in `MashupKinds`).
    static func open(_ info: SessionInfo, model: PadModel) {
        trace("open", "start: tap", ["name": info.name, "kind": info.kind.rawValue, "mashupKind": info.mashupKind ?? "",
                                        "isFile": info.isSessionFile, "connected": model.connected, "mode": "\(model.mode)"])
        if info.kind == .mashup, let k = info.mashupKind, let opener = MashupKinds.openers[k] { return opener(info, model) }
        guard info.isSessionFile || model.mode == .control else {
            shared.notice = "“\(info.name)” is a “\(MashupKinds.label(info.mashupKind))” mashup: this version cannot open it yet."
            return
        }
        open(info.name, model: model)
    }

    static func open(_ name: String, model: PadModel) {
        shared.notice = nil
        // With a session open, via the engine (saves first if there are changes); if not, opens here.
        if model.connected { model.send(.openSession(name: name)) } else { model.playLocal(name) }
    }
}

/// What shows under each name: tempo, key, where it comes from and when.
private func detail(_ s: SessionInfo, version: Bool = false) -> String {
    var parts: [String] = []
    if version, let v = SessionCatalog.songVersion(s.name) {
        parts.append("v\(v.1[0])" + (v.1.count > 1 && v.1[1] > 1 ? "_v\(v.1[1])" : ""))
    }
    if let b = s.bpm { parts.append("\(Int(b.rounded())) BPM") }
    if let k = s.key, let mk = MusicalKey.parse(k) { parts.append(mk.short + (TemaCatalog.camelotText(k).map { " (\($0))" } ?? "")) }
    if s.kind == .tema, let info = TemaCatalog.info(s.song) {
        parts.append([info.artista, info.genero].compactMap { $0 }.joined(separator: " · "))
    }
    parts.append(s.origin)
    if s.date > .distantPast {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "en_US")
        f.unitsStyle = .short
        f.dateTimeStyle = .named
        parts.append(f.localizedString(for: min(s.date, Date()), relativeTo: Date()))
    }
    return parts.joined(separator: " · ")
}

private func matches(_ s: SessionInfo, _ q: String) -> Bool {
    let q = q.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return true }
    let info = s.kind == .tema ? TemaCatalog.info(s.song) : nil
    return s.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        || [info?.genero, info?.artista, info?.album].compactMap { $0 }.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        || s.tracks.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
}

// MARK: - Start screen

struct SessionPicker: View {
    @ObservedObject var model: PadModel
    @ObservedObject var ui = StartUI.shared
    @State private var expanded: Set<String> = []

    var body: some View {
        let all = SessionCatalog.list(model.localSessions)
        let shown = all.filter { matches($0, ui.search) }
        VStack(alignment: .leading, spacing: 12) {
            Text(model.storeInCloud ? "Sessions in iCloud Drive › LoopGrid" : "Sessions on the \(Device.name)")
                .font(.headline).foregroundColor(PadColor.secondary)
            tabs(all)
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(PadColor.secondary)
                TextField("Search by name or instrument", text: $ui.search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !ui.search.isEmpty {
                    Button { ui.search = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundColor(PadColor.secondary)
                }
            }
            .font(.body)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 10))
            if ui.tab != .sesion { mixButton }
            if ui.tab == .tema { temaControls(all.filter { $0.kind == .tema }) }
            if let n = ui.notice { Text(n).font(.callout).foregroundColor(PadColor.queued) }
            list(shown.filter { $0.kind == ui.tab }, total: all.filter { $0.kind == ui.tab }.count)
        }
        .frame(maxWidth: 640, alignment: .leading)
    }

    private func tabs(_ all: [SessionInfo]) -> some View {
        HStack(spacing: 4) {
            ForEach(SessionKind.allCases) { k in
                let n = k == .tema ? SessionCatalog.songs(all.filter { $0.kind == .tema }).count : all.filter { $0.kind == k }.count
                Button { ui.tab = k } label: {
                    HStack(spacing: 6) {
                        Text(k.title).font(.system(size: 15, weight: .heavy))
                        Text("\(n)").font(.system(size: 13, weight: .semibold)).foregroundColor(ui.tab == k ? .black.opacity(0.6) : PadColor.secondary)
                    }
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(ui.tab == k ? PadColor.playing : PadColor.panel)
                    .foregroundColor(ui.tab == k ? .black : PadColor.text)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .accessibilityIdentifier("tab-\(k.rawValue)")
            }
        }
    }

    private var mixButton: some View {
        Button { ui.openMixer() } label: {
            HStack {
                Image(systemName: "square.split.2x1")
                Text("Mix columns of 2 songs")
                Spacer()
                Image(systemName: "plus.circle").foregroundColor(PadColor.secondary)
            }
            .font(.title3).padding(16)
            .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(PadColor.playing.opacity(0.6), lineWidth: 1))
        }
        .foregroundColor(PadColor.text)
        .disabled(model.localSessions.isEmpty)
    }

    @ViewBuilder private func list(_ items: [SessionInfo], total: Int) -> some View {
        if total == 0 {
            Text(empty).foregroundColor(PadColor.secondary)
        } else if items.isEmpty {
            Text("Nothing with “\(ui.search)”.").foregroundColor(PadColor.secondary)
        } else if ui.tab == .tema {
            let songs = SessionCatalog.songs(items).filter(temaPasses)
            if songs.isEmpty { Text("No songs with those filters.").foregroundColor(PadColor.secondary) }
            ForEach(Array(ui.order.groups(songs).enumerated()), id: \.offset) { _, g in
                if let t = g.title {
                    Text("\(t.uppercased())  ·  \(g.songs.count)")
                        .font(.system(size: 13, weight: .heavy)).foregroundColor(PadColor.secondary)
                        .padding(.top, 10)
                }
                ForEach(g.songs) { song in songRow(song) }
            }
        } else {
            ForEach(items.sorted { $0.date > $1.date || $0.date == $1.date && $0.name < $1.name }) { row($0, title: $0.name) }
        }
    }

    private func temaPasses(_ s: SessionCatalog.Song) -> Bool {
        (ui.genreFilter == nil || TemaCatalog.genre(s.song) == ui.genreFilter)
            && (ui.bpmFilter == nil || TemaCatalog.bpmRange(s.latest.bpm) == ui.bpmFilter)
    }

    /// Sort by… and genre and BPM chips (only those that have songs).
    private func temaControls(_ temas: [SessionInfo]) -> some View {
        let songs = SessionCatalog.songs(temas)
        let genres = Dictionary(grouping: songs) { TemaCatalog.genre($0.song) }.mapValues(\.count)
            .sorted { $0.key == "no genre" ? false : $1.key == "no genre" ? true : $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        let bpms = TemaCatalog.bpmRanges.map(\.label).map { r in (r, songs.filter { TemaCatalog.bpmRange($0.latest.bpm) == r }.count) }.filter { $0.1 > 0 }
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("Sort").font(.footnote).foregroundColor(PadColor.secondary)
                    ForEach(TemaOrder.allCases) { o in
                        chip(o.title, on: ui.order == o) { ui.order = o }.accessibilityIdentifier("orden-\(o.rawValue)")
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("All", on: ui.genreFilter == nil) { ui.genreFilter = nil }
                    ForEach(genres, id: \.key) { g in
                        chip("\(g.key) \(g.value)", on: ui.genreFilter == g.key) { ui.genreFilter = ui.genreFilter == g.key ? nil : g.key }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("Any BPM", on: ui.bpmFilter == nil) { ui.bpmFilter = nil }
                    ForEach(bpms, id: \.0) { b in
                        chip("\(b.0) · \(b.1)", on: ui.bpmFilter == b.0) { ui.bpmFilter = ui.bpmFilter == b.0 ? nil : b.0 }
                    }
                }
            }
        }
    }

    private func chip(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 14, weight: on ? .heavy : .semibold)).lineLimit(1)
                .padding(.horizontal, 12).frame(height: 34)
                .background(on ? PadColor.playing : PadColor.panel)
                .foregroundColor(on ? .black : PadColor.text)
                .clipShape(Capsule())
        }
    }

    private func songRow(_ song: SessionCatalog.Song) -> some View {
                VStack(alignment: .leading, spacing: 6) {
                    row(song.latest, title: song.song, version: true)
                    if !song.older.isEmpty {
                        Button {
                            if expanded.contains(song.song) { expanded.remove(song.song) } else { expanded.insert(song.song) }
                        } label: {
                            Label(expanded.contains(song.song) ? "Hide earlier versions" : "\(song.older.count) \(song.older.count == 1 ? "earlier version" : "earlier versions")",
                                  systemImage: expanded.contains(song.song) ? "chevron.down" : "chevron.right")
                                .font(.footnote)
                        }
                        .foregroundColor(PadColor.secondary)
                        .padding(.leading, 16)
                        if expanded.contains(song.song) {
                            ForEach(song.older) { row($0, title: $0.name, version: true, small: true).padding(.leading, 24) }
                        }
                    }
                }
    }

    private var empty: String {
        switch ui.tab {
        case .tema: return "No songs yet. Sync with the hub (below) or copy them from the Mac."
        case .sesion: return "What you save on the \(Device.name) shows up here (with _v2, _v3…)."
        case .mashup: return "No mashups yet. Make one with “Mix columns of 2 songs”."
        }
    }

    private func row(_ s: SessionInfo, title: String, version: Bool = false, small: Bool = false) -> some View {
        Button { StartUI.open(s, model: model) } label: {
            HStack(spacing: 12) {
                Image(systemName: s.kind == .tema ? "music.note.list" : s.kind == .mashup ? "square.split.2x1" : "square.and.arrow.down")
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(small ? .body : .title3).lineLimit(1)
                    Text(detail(s, version: version)).font(.footnote).foregroundColor(PadColor.secondary).lineLimit(1)
                }
                Spacer()
                if s.kind == .mashup {
                    Text(MashupKinds.label(s.mashupKind)).font(.system(size: 11, weight: .heavy))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(PadColor.solo.opacity(0.25)).clipShape(Capsule())
                }
                Image(systemName: MashupKinds.canOpen(s) || model.mode == .control ? "play.fill" : "nosign").foregroundColor(PadColor.secondary)
            }
            .padding(small ? 12 : 16)
            .background(PadColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .foregroundColor(PadColor.text)
        .contextMenu {
            if s.kind == .tema, s.isSessionFile {
                Button { StartUI.shared.openMixer(a: s.name) } label: { Label("Mix columns with another song…", systemImage: "square.split.2x1") }
            }
        }
    }
}

// MARK: - Session menu

/// Songs, sessions and mashups in submenus (the menu with the session name, at the top).
struct SessionMenuSections: View {
    @ObservedObject var model: PadModel
    let sessions: [String]
    var current: String = ""

    var body: some View {
        let all = SessionCatalog.list(sessions)
        let songs = SessionCatalog.songs(all.filter { $0.kind == .tema })
        let older = songs.flatMap(\.older)
        Menu("Songs (\(songs.count))") {
            ForEach(songs) { s in item(s.latest) }
            if !older.isEmpty {
                Menu("Earlier versions") { ForEach(older) { item($0) } }
            }
        }
        group(all, .sesion, "Sessions")
        group(all, .mashup, "Mashups")
        if model.mode == .standalone {
            Button { StartUI.shared.openMixer() } label: { Label("Mix columns of 2 songs…", systemImage: "square.split.2x1") }
        }
    }

    @ViewBuilder private func group(_ all: [SessionInfo], _ kind: SessionKind, _ title: String) -> some View {
        let items = all.filter { $0.kind == kind }.sorted { $0.date > $1.date || $0.date == $1.date && $0.name < $1.name }
        Menu("\(title) (\(items.count))") { ForEach(items) { item($0) } }
    }

    private func item(_ s: SessionInfo) -> some View {
        Button { StartUI.open(s, model: model) } label: {
            if s.name == current { Label(s.name, systemImage: "checkmark") } else { Text(s.name) }
        }
    }
}

/// The editor sheet hangs from the root: it opens from the start screen or from the menu.
struct MashupSheetHost: ViewModifier {
    @ObservedObject var model: PadModel
    @ObservedObject var ui = StartUI.shared

    func body(content: Content) -> some View {
        content.sheet(isPresented: $ui.showMixer) {
            // Large sheet: the 8 columns fit without much scrolling.
            MashupColumnsSheet(model: model, presetA: ui.presetA).presentationSizing(.page)
        }
    }
}

// MARK: - Mix columns of 2 songs

struct MashupColumnsSheet: View {
    @ObservedObject var model: PadModel
    @Environment(\.dismiss) private var dismiss
    let temas: [SessionInfo]
    @State private var a = ""
    @State private var b = ""
    @State private var src: [MashupSource] = []
    @State private var cols: [MashupColumn] = []
    @State private var bpm = 120.0
    @State private var key = "C"
    @State private var label = ""
    @State private var busy = false
    @State private var error: String?

    private static let colors = [Color(red: 0.40, green: 0.66, blue: 0.98), Color(red: 0.98, green: 0.62, blue: 0.30)]

    init(model: PadModel, presetA: String?) {
        self.model = model
        let all = SessionCatalog.list(LocalStore.sessionNames).filter(\.isSessionFile)
        // First the latest versions of each song (newest on top) and then the rest.
        let songs = SessionCatalog.songs(all.filter { $0.kind == .tema })
        temas = songs.map(\.latest) + songs.flatMap(\.older)
            + all.filter { $0.kind != .tema }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let first = presetA.flatMap { p in temas.first { $0.name == p } } ?? temas.first
        _a = State(initialValue: first?.name ?? "")
        _b = State(initialValue: temas.first { $0.name != first?.name && $0.kind == .tema }?.name ?? temas.first { $0.name != first?.name }?.name ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    temaPicker("A", $a, 0)
                    temaPicker("B", $b, 1)
                    Button { swap(&a, &b); reload() } label: { Label("Swap A and B", systemImage: "arrow.up.arrow.down") }
                } header: { Text("Songs") } footer: {
                    Text("Proposal: A provides the drums and bass; B, the vocals. Only one bass, so the low end does not pile up.")
                }
                if src.count == 2 {
                    columnsSection
                    Section {
                        Stepper(value: $bpm, in: 40...220, step: 1) {
                            Text("\(Int(bpm)) BPM").font(.title3.monospacedDigit())
                        }
                        HStack(spacing: 8) {
                            chip("A \(Int(src[0].bpm.rounded()))") { bpm = src[0].bpm.rounded() }
                            chip("In between \(Int(MashupColumns.middleBpm(src[0].bpm, src[1].bpm)))") { bpm = MashupColumns.middleBpm(src[0].bpm, src[1].bpm) }
                            chip("B \(Int(src[1].bpm.rounded()))") { bpm = src[1].bpm.rounded() }
                        }
                        Picker("Key", selection: $key) {
                            ForEach(MusicalKey.all, id: \.short) { k in Text(k.short).tag(k.short) }
                        }
                        HStack(spacing: 8) {
                            chip("A’s (\(short(src[0].key)))") { key = short(src[0].key) }
                            chip("The vocals’ (\(short(MashupColumns.voiceKey(cols, src))))") { key = short(MashupColumns.voiceKey(cols, src)) }
                            chip("B’s (\(short(src[1].key)))") { key = short(src[1].key) }
                        }
                    } header: { Text("Tempo and key") } footer: {
                        Text("LoopGrid stretches and transposes each loop by itself. The usual choice: the tempo in between and the key of the song that provides the vocals.")
                    }
                    Section {
                        TextField("Name", text: $label).autocorrectionDisabled()
                    } header: { Text("Name") } footer: {
                        Text("It is saved on the hub, in mashups/. If the name already exists you get _v2, _v3…: nothing is ever overwritten.")
                    }
                }
                if let error { Section { Text(error).foregroundColor(PadColor.queued) } }
            }
            .navigationTitle("Mix columns of 2 songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else {
                        Button("Create and open") { create() }.disabled(src.count != 2 || a == b)
                    }
                }
            }
            .onAppear { if src.isEmpty { reload() } }
        }
    }

    private func short(_ k: String) -> String { MusicalKey.parse(k)?.short ?? k }

    private func temaPicker(_ letter: String, _ sel: Binding<String>, _ i: Int) -> some View {
        Picker(selection: sel) {
            ForEach(temas) { t in Text(t.name).tag(t.name) }
        } label: {
            HStack(spacing: 8) {
                Text(letter).font(.system(size: 13, weight: .heavy)).frame(width: 24, height: 24)
                    .background(Self.colors[i]).foregroundColor(.black).clipShape(Circle())
                if src.count == 2 {
                    Text("\(Int(src[i].bpm.rounded())) BPM · \(short(src[i].key))").foregroundColor(PadColor.secondary)
                }
            }
        }
        .pickerStyle(.menu)
        .onChange(of: sel.wrappedValue) { _, _ in reload() }
    }

    private var columnsSection: some View {
        Section {
            ForEach(0..<cols.count, id: \.self) { i in
                let c = cols[i]
                let s = src[c.from]
                HStack(spacing: 10) {
                    Text("\(i + 1)").font(.system(size: 15, weight: .bold).monospacedDigit()).frame(width: 22)
                    Image(systemName: s.instrument(c.track).symbol).frame(width: 26).foregroundColor(Self.colors[c.from])
                    Text(s.instrument(c.track).label).foregroundColor(PadColor.secondary).frame(width: 110, alignment: .leading)
                    Spacer()
                    Picker("", selection: $cols[i]) {
                        ForEach(0..<2, id: \.self) { from in
                            Section("\(from == 0 ? "A" : "B") · \(src[from].name)") {
                                ForEach(src[from].tracks.indices, id: \.self) { t in
                                    Text("\(from == 0 ? "A" : "B") · \(src[from].label(t)) (\(src[from].loops[t]))").tag(MashupColumn(from: from, track: t))
                                }
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Self.colors[c.from])
                }
            }
        } header: {
            HStack {
                Text("Columns of the new grid")
                Spacer()
                Button("Automatic proposal") { cols = MashupColumns.propose(src[0], src[1]); key = short(MashupColumns.voiceKey(cols, src)) }
                    .font(.footnote)
            }
        } footer: {
            let n = MashupColumns.bassCount(cols, src)
            Text(n > 1 ? "There are \(n) basses: they usually get muddy. Better just one." : n == 0 ? "No bass." :
                    "Each column comes in whole: its 8 loops, its volume and its effects. The number in parentheses is its loops.")
                .foregroundColor(n > 1 ? PadColor.queued : PadColor.secondary)
        }
    }

    private func chip(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(text, action: action).buttonStyle(.bordered).font(.footnote)
    }

    private func reload() {
        error = nil
        guard let sa = MashupColumns.source(a), let sb = MashupColumns.source(b) else {
            src = []
            error = a.isEmpty || b.isEmpty ? "Two songs are needed on the \(Device.name)." : "One of the two songs cannot be read."
            return
        }
        src = [sa, sb]
        cols = MashupColumns.propose(sa, sb)
        bpm = MashupColumns.middleBpm(sa.bpm, sb.bpm)
        key = short(MashupColumns.voiceKey(cols, src))
        label = "\(sa.prefix) x \(sb.prefix)"
    }

    private func create() {
        busy = true
        error = nil
        let (s, c, t, k, l) = (src, cols, bpm, key, label)
        Task { @MainActor in
            do {
                let made = try await MashupColumns.create(s, cols: c, bpm: t, key: k, label: l)
                busy = false
                model.localSessions = LocalStore.sessionNames
                StartUI.shared.tab = .mashup
                dismiss()
                StartUI.open(made.name, model: model)
                if !made.uploaded {
                    HubSync.shared.message = "“\(made.name)” saved on the \(Device.name); it uploads to the hub (mashups/) as soon as there is a network."
                }
            } catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }
}
