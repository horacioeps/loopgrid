import AppKit
import Combine
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// LIBRARY (⌘8): the processed songs. Their sheet, the map of which ones sound alike, and the combinations between two.
final class LibraryModel: ObservableObject {
    enum View: String, CaseIterable { case songs, map, combine }
    @Published var view = View.songs
    @Published private(set) var map = SongMap()
    @Published private(set) var sheets: [SongSheet] = []
    @Published private(set) var loading = false
    @Published var find = ""
    /// Folded name of the chosen song and of the one to combine it with (nil: the most alike; "": itself).
    @Published var chosen: String? { didSet { if chosen != oldValue { clip = nil; partner = nil; recombine() } } }
    @Published var partner: String? { didSet { if partner != oldValue { recombine() } } }
    /// Path of the clip whose nearest ones are shown.
    @Published var clip: String?
    @Published private(set) var combos: [Combos.Combo] = []
    @Published private(set) var combining = false
    @Published private(set) var target = Combos.Target(bpm: 120, key: nil)
    @Published private(set) var playing: String?
    @Published var message = ""

    private var sound: NSSound?
    private var watching = false
    private var token = 0
    private static let queue = DispatchQueue(label: "loopgrid.library", qos: .userInitiated)

    /// On opening the page: reads it once, and from then on every time the index changes.
    func appear(_ model: AppModel) {
        if !watching, let l = model.session.suggest.library {
            watching = true
            l.observe { [weak self, weak model] in if let model { self?.reload(model) } }
        }
        if map.songs.isEmpty, !loading { reload(model) }
    }

    func reload(_ model: AppModel) {
        loading = true
        let known = model.session.suggest.library?.entries ?? [], title = model.deckTitle(model.deck), paths = model.visibleSession.snapshot().slots.map(\.path)
        Self.queue.async {
            let entries = known.isEmpty ? SampleIndex.load(SampleIndex.defaultURL).entries : known
            let m = SongMap.build(entries), s = SongSheet.all(in: SampleLibrary.musicDir.appendingPathComponent("Canciones"))
            DispatchQueue.main.async { [self] in
                map = m
                sheets = s
                loading = false
                if chosen.flatMap({ m.song(named: $0) }) == nil { chosen = (m.song(session: title, paths: paths) ?? m.songs.first)?.id } else { recombine() }
            }
        }
    }

    var song: SongMap.Song? { chosen.flatMap { map.song(named: $0) } }
    /// With whom it is combined: the one asked for or, if none was, the most alike.
    var other: SongMap.Song? {
        if let partner { return partner.isEmpty ? nil : map.song(named: partner) }
        return song?.near.first.map { map.songs[$0.song] }
    }
    var songs: [SongMap.Song] {
        let f = SongMap.fold(find)
        return f.isEmpty ? map.songs : map.songs.filter { $0.id.contains(f) }
    }
    /// The sheets of the chosen song, the latest version first.
    var sheet: SongSheet? { song.flatMap { s in sheets.first { SongMap.fold($0.label) == s.id } } }

    private func recombine() {
        guard let a = song else { combos = []; return }
        token += 1
        let mine = token, m = map, b = other
        combining = true
        Self.queue.async {
            let ca = m.clips(a), t = Combos.target(ca), list = Combos.find(ca, b.map(m.clips) ?? [], to: t)
            DispatchQueue.main.async { [self] in
                guard mine == token else { return }
                target = t
                combos = list
                combining = false
            }
        }
    }

    // MARK: Listening

    func stop() { sound?.stop(); sound = nil; playing = nil }

    private func start(_ url: URL, id: String) {
        stop()
        guard let s = NSSound(contentsOf: url, byReference: true) else { message = "That file can't be played"; return }
        s.loops = false
        sound = s
        playing = id
        s.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + s.duration + 0.1) { [weak self] in if self?.sound === s { self?.stop() } }
    }

    func listen(_ path: String) { playing == path ? stop() : start(URL(fileURLWithPath: path), id: path) }

    /// The combination as it would sound in the grid, four bars, without touching what is playing.
    func listen(_ c: Combos.Combo) {
        let id = "combo.\(c.id)"
        if playing == id { stop(); return }
        let file = Combos.session([c], to: target)
        message = "Preparing it…"
        Self.queue.async {
            var parts = [Landscape.Part?](repeating: nil, count: SessionController.tracks)
            for s in file.slots { parts[s.track] = .init(path: s.path.precomposedStringWithCanonicalMapping, name: "", density: nil) }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-combo.wav")
            let r = Result { try AudioIO.writeWAV(ArrangementRender.audio(file: file, blocks: [.init(id: 1, parts: parts, bars: 4)], tail: 0.2), to: url) }
            DispatchQueue.main.async { [self] in
                switch r {
                case .success: message = ""; start(url, id: id)
                case .failure(let e): message = "Can't play it: \(e)"
                }
            }
        }
    }

    /// The best eight, saved as a new session: one per scene.
    func saveGrid() -> URL? {
        guard let a = song, !combos.isEmpty else { return nil }
        let base = other.map { "\(a.name) x \($0.name)" } ?? "\(a.name) combinations"
        let v = (1...999).first { !FileManager.default.fileExists(atPath: AppModel.sessionsDir.appendingPathComponent("\(base) (v\($0)).json").path) } ?? 999
        let url = AppModel.sessionsDir.appendingPathComponent("\(base) (v\(v)).json")
        guard let d = AppModel.encode(Combos.session(combos, to: target)), (try? d.write(to: url)) != nil else { message = "The session could not be saved"; return nil }
        return url
    }
}

struct LibraryPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var lib: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: lgs(10)) {
            HStack(spacing: 8) {
                SegmentedLG(items: [("Songs", .songs), ("Map", .map), ("Combine", .combine)], selection: $lib.view, help: {
                    switch $0 {
                    case .songs: return "The sheet of each song: when it was processed, with what, and from which second each clip comes."
                    case .map: return "The songs whose clips sound most alike, close to each other."
                    case .combine: return "Clips of two songs that go well together, already searched."
                    }
                })
                KeyHint(.ui("lib.view"))
                Text(lib.loading ? "Reading the library…" : "\(lib.map.songs.count) songs · \(lib.map.entries.count.formatted(.number.locale(Locale(identifier: "en_US")))) clips").font(.lg(size: 11)).foregroundColor(Palette.secondary)
                    .lgHelp("It brings itself up to date: a song you process shows up here in a while.")
                Spacer(minLength: 0)
                Text(lib.message).font(.lg(size: 11)).foregroundColor(Palette.queued).lineLimit(1)
                if lib.playing != nil { chip("Stop listening") { lib.stop() } }
            }
            HStack(alignment: .top, spacing: lgs(14)) {
                switch lib.view {
                case .songs: list.frame(width: lgs(250)); sheet
                case .map: mapView; clips.frame(width: lgs(400))
                case .combine: list.frame(width: lgs(250)); combine
                }
            }
        }
        .foregroundColor(Palette.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { lib.appear(model) }
        .onDisappear { lib.stop() }
    }

    private func chip(_ title: String, on: Bool = false, help: String = "", _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Text(title).barChip(on: on) }.buttonStyle(.plain).lgHelp(help.isEmpty ? title : help)
    }

    private func listen(_ path: String) -> some View {
        Button { lib.listen(path) } label: { Image(systemName: lib.playing == path ? "stop.fill" : "play.fill").font(.lg(size: 9)).frame(width: lgs(20), height: lgs(18)).contentShape(Rectangle()) }
            .buttonStyle(.plain).lgHelp("Listens to this clip alone, through the Mac's output. The grid goes on.")
    }

    // MARK: Songs

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Find a song", text: $lib.find).textFieldStyle(.plain).font(.lg(size: 12)).padding(5)
                .background(RoundedRectangle(cornerRadius: 4).fill(Palette.panel)).lgHelp("Shows only the songs with these letters in their name.")
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(lib.songs) { s in
                            Button { lib.chosen = s.id } label: {
                                HStack { Text(s.name).lineLimit(1); Spacer(minLength: 0) }
                                    .font(.lg(size: 12)).padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(lib.song?.id == s.id ? Palette.clip : .clear)).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(s.id).lgHelp("Choose this song.")
                        }
                    }
                }
                .onChange(of: lib.chosen) { _, c in if let c { proxy.scrollTo(c) } }
                .onAppear { if let c = lib.chosen { proxy.scrollTo(c) } }
            }
        }
    }

    @ViewBuilder private var sheet: some View {
        if let s = lib.sheet {
            ScrollView {
                VStack(alignment: .leading, spacing: lgs(10)) {
                    HStack(spacing: 8) {
                        Text("\(s.label) \(s.version)").font(.lg(size: 17, weight: .semibold))
                        chip("Open", help: "Opens this song's session in the grid.") { model.openSong(s) }
                        chip("Folder", help: "Shows its clips in the Finder.") { NSWorkspace.shared.activateFileViewerSelecting([s.folder]) }
                    }
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 3) {
                        row("Original", s.song.isEmpty ? "not noted" : s.song)
                        row("Processed", s.date.map { $0.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Locale(identifier: "en_GB"))) } ?? "not noted")
                        row("Separated with", s.engine)
                        row("Tempo and key", [s.bpm.map { String(format: "%.1f BPM", $0) }, s.key.map { k in k + (s.keyConfidence.map { $0 < 0.6 ? " (not sure)" : "" } ?? "") }].compactMap { $0 }.joined(separator: " · "))
                        if let d = s.duration { row("Length", Self.time(d)) }
                        ForEach(s.origin, id: \.0) { row($0.0.prefix(1).uppercased() + $0.0.dropFirst(), $0.1) }
                    }
                    .font(.lg(size: 12))
                    if let d = s.duration, d > 0 { SongStrip(sheet: s, duration: d) }
                    if s.columns.isEmpty { Text("Its report does not say where each clip comes from.").foregroundColor(Palette.secondary) }
                    ForEach(s.columns) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Circle().fill(Self.color(c.name)).frame(width: lgs(8), height: lgs(8))
                                Text(c.name).font(.lg(size: 13, weight: .semibold))
                                Text("from \(c.source)").foregroundColor(Palette.secondary)
                            }
                            ForEach(c.clips) { k in
                                HStack(spacing: 8) {
                                    if c.fromSong { listen(s.folder.appendingPathComponent(k.file).path) } else { Color.clear.frame(width: lgs(20), height: 1) }
                                    Text(s.span(k).map { "\(Self.time($0.lowerBound)) – \(Self.time($0.upperBound))" } ?? "—").monospacedDigit().frame(width: lgs(96), alignment: .leading)
                                        .lgHelp("Which stretch of the original it was cut from.")
                                    Text(k.bars.map { "\(Self.number($0)) \($0 == 1 ? "bar" : "bars")" } ?? "").frame(width: lgs(52), alignment: .leading)
                                    Text(k.section ?? "").frame(width: lgs(70), alignment: .leading)
                                    Text(c.fromSong ? (k.made ?? "as it is in the song") : k.file).foregroundColor(k.made == nil ? Palette.secondary : Palette.text).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .font(.lg(size: 11))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(lib.loading ? "" : lib.song == nil ? "Choose a song." : "This song has no report: it was made before they were kept.").font(.lg(size: 13)).foregroundColor(Palette.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundColor(Palette.secondary); Text(value).textSelection(.enabled) }
    }

    static func time(_ s: Double) -> String { "\(Int(s) / 60):\(String(format: "%02d", Int(s) % 60))" }
    static func number(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }

    /// The same color for a kind of clip everywhere on the page.
    static func color(_ name: String) -> Color { color(SampleRole.from(text: name) ?? .otro) }
    static func color(_ r: SampleRole) -> Color {
        let i = Combos.columns.firstIndex { $0.roles.contains(r) } ?? 7
        return Color.lgHue(LoopGridPalette.hue(i), saturation: 0.6, brightness: 0.8)
    }

    // MARK: Map

    private var mapView: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let at = { (s: SongMap.Song) -> CGPoint in CGPoint(x: lgs(62) + s.x * (w - lgs(124)), y: lgs(16) + s.y * (h - lgs(32))) }
            ZStack {
                if let s = lib.song {
                    ForEach(s.near.prefix(5), id: \.song) { n in
                        Path { p in p.move(to: at(s)); p.addLine(to: at(lib.map.songs[n.song])) }.stroke(Palette.queued.opacity(0.6), lineWidth: max(1, CGFloat(n.score - 35) / 7))
                    }
                }
                ForEach(lib.map.songs) { s in
                    let on = lib.song?.id == s.id, near = lib.song?.near.prefix(5).contains { lib.map.songs[$0.song].id == s.id } == true
                    Button { lib.chosen = s.id } label: {
                        Text(s.name).font(.lg(size: on ? 11 : 9, weight: on || near ? .semibold : .regular)).lineLimit(1)
                            .padding(.horizontal, 4).padding(.vertical, 2).frame(maxWidth: lgs(116))
                            .background(RoundedRectangle(cornerRadius: 3).fill(on ? Palette.queued : near ? Palette.clip : Palette.panel))
                            .foregroundColor(on ? .black : near ? Palette.text : Palette.secondary)
                    }
                    .buttonStyle(.plain).position(at(s)).zIndex(on ? 2 : near ? 1 : 0)
                    .lgHelp("\(s.name). Most alike: " + s.near.prefix(4).map { "\(lib.map.songs[$0.song].name) \($0.score)" }.joined(separator: ", "))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: lgs(420))
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel.opacity(0.35)))
    }

    /// The clips of the chosen song and, under the marked one, those that sound like it in others.
    private var clips: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if let s = lib.song {
                    Text(s.name).font(.lg(size: 14, weight: .semibold))
                    Text("Click a clip to see which ones sound like it in other songs.").font(.lg(size: 11)).foregroundColor(Palette.secondary).padding(.bottom, 4)
                    ForEach(lib.map.clips(s), id: \.path) { c in
                        let on = lib.clip == c.path
                        HStack(spacing: 5) {
                            listen(c.path)
                            Circle().fill(Self.color(c.role)).frame(width: lgs(7), height: lgs(7))
                            Text(short(c, in: s.name)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(.lg(size: 11)).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(on ? Palette.clip : .clear)).contentShape(Rectangle())
                        .onTapGesture { lib.clip = on ? nil : c.path }
                        .lgHelp("Click: the clips of other songs that sound most like this one.")
                        if on {
                            ForEach(lib.map.nearest(to: c)) { m in
                                HStack(alignment: .top, spacing: 5) {
                                    listen(m.entry.path)
                                    Text("\(m.score)").monospacedDigit().frame(width: lgs(20), alignment: .trailing).lgHelp("How alike they sound, from 0 to 100.")
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text("\(m.song) · \(short(m.entry, in: m.song))").lineLimit(1)
                                        Text(m.reasons.dropFirst().prefix(3).joined(separator: ", ")).font(.lg(size: 9)).foregroundColor(Palette.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    chip("Put in grid", help: "Puts it in an empty cell of the open session, in the column of its kind if there is room.") { lib.message = model.putInGrid(m.entry) }
                                }
                                .font(.lg(size: 11)).padding(.leading, lgs(18)).padding(.vertical, 1)
                            }
                        }
                    }
                }
            }
        }
    }

    private func short(_ e: SampleFeatures, in song: String) -> String {
        let n = SlotInfo.displayName(e.name)
        let own = n.lowercased().hasPrefix(song.lowercased() + " ") ? String(n.dropFirst(song.count + 1)) : n
        // The song tools write the length as «4c» (compases).
        return own.replacingOccurrences(of: #"(?<= )1c$"#, with: "· 1 bar", options: .regularExpression)
            .replacingOccurrences(of: #"(?<= )(\d+)c$"#, with: "· $1 bars", options: .regularExpression)
    }

    // MARK: Combine

    private var combine: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let a = lib.song {
                HStack(spacing: 6) {
                    Text(a.name).font(.lg(size: 14, weight: .semibold)).lineLimit(1)
                    Text("with").foregroundColor(Palette.secondary)
                    Menu {
                        Button("Itself: only its own clips") { lib.partner = "" }
                        Section("Most alike") { ForEach(a.near, id: \.song) { n in Button("\(lib.map.songs[n.song].name) · \(n.score)") { lib.partner = lib.map.songs[n.song].id } } }
                        Section("All") { ForEach(lib.map.songs.filter { $0.id != a.id }) { s in Button(s.name) { lib.partner = s.id } } }
                    } label: { HStack(spacing: 4) { Text(lib.other?.name ?? "itself"); Image(systemName: "chevron.up.chevron.down").font(.lg(size: 8)) }.barChip() }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize().lgHelp("The song to combine it with. At first, the one most alike.")
                    Text(goal).font(.lg(size: 11)).foregroundColor(Palette.secondary)
                        .lgHelp("Everything goes to the tempo and key of the first song: LoopGrid stretches and transposes the rest.")
                    Spacer(minLength: 0)
                    chip("Open as a grid", help: "Saves a new session with the best eight, one per scene, and opens it.") { if let u = lib.saveGrid() { model.refreshSessions(); model.open(u); model.page = .clips } }
                    chip("On deck B", help: "The same, on deck B: what is playing goes on.") { if let u = lib.saveGrid() { model.refreshSessions(); if model.confirmDiscardB(), model.loadB(u) { model.page = .clips } } }
                }
            }
            if lib.combos.isEmpty { Text(lib.combining ? "Searching…" : "No combination: one of the two has no clips to use.").font(.lg(size: 12)).foregroundColor(Palette.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(lib.combos) { c in
                        HStack(alignment: .top, spacing: 8) {
                            Button { lib.listen(c) } label: { Image(systemName: lib.playing == "combo.\(c.id)" ? "stop.fill" : "play.fill").font(.lg(size: 12)).frame(width: lgs(24), height: lgs(30)).contentShape(Rectangle()) }
                                .buttonStyle(.plain).lgHelp("Listens to four bars of the combination, already at the same tempo and key.")
                            Text("\(c.score)").font(.lg(size: 15, weight: .semibold).monospacedDigit()).frame(width: lgs(32), alignment: .trailing)
                                .lgHelp("From 0 to 100: shared notes, how far they have to be stretched and transposed, a single low end and the attacks. Your ear has the last word.")
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    ForEach(c.pieces, id: \.clip.path) { p in
                                        HStack(spacing: 3) {
                                            Circle().fill(Self.color(p.clip.role)).frame(width: lgs(7), height: lgs(7))
                                            Text(pieceName(p)).lineLimit(1)
                                        }
                                        .lgHelp("\(SlotInfo.displayName(p.clip.name))" + (p.shift == 0 ? "" : ", \(p.shift > 0 ? "+" : "")\(p.shift) semitones"))
                                    }
                                }
                                .font(.lg(size: 11))
                                Text(c.why.joined(separator: " · ")).font(.lg(size: 10)).foregroundColor(Palette.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4).padding(.trailing, 6)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Palette.panel))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var goal: String { "at \(Int(lib.target.bpm.rounded())) BPM" + (lib.target.key.map { " in " + $0.short } ?? "") }

    private func pieceName(_ p: Combos.Piece) -> String {
        let song = (p.song == 0 ? lib.song : lib.other)?.name ?? ""
        // «Bass 3» is enough: tempo and key are in the bubble.
        let n = short(p.clip, in: song).replacingOccurrences(of: #"( [A-G][#b]?m?)?( · \d+ bars?)?$"#, with: "", options: .regularExpression)
        return lib.other == nil ? n : "\(n) · \(song)"
    }
}

/// The original from beginning to end, with its parts and where each clip was cut from.
private struct SongStrip: View {
    let sheet: SongSheet
    let duration: Double

    var body: some View {
        let cols = sheet.columns.filter { $0.fromSong && !$0.clips.isEmpty }
        Canvas { ctx, size in
            let k = size.width / duration
            for (i, s) in sheet.sections.enumerated() {
                let r = CGRect(x: s.start * k, y: 0, width: max(1, (s.end - s.start) * k - 1), height: lgs(15))
                ctx.fill(Path(r), with: .color(i % 2 == 0 ? Palette.clip : Palette.panel))
                if r.width > lgs(40) { ctx.draw(Text(s.name).font(.lg(size: 9)).foregroundColor(Palette.text), at: CGPoint(x: r.midX, y: r.midY)) }
            }
            for (j, c) in cols.enumerated() {
                let y = lgs(19) + CGFloat(j) * lgs(8)
                ctx.fill(Path(CGRect(x: 0, y: y + lgs(3), width: size.width, height: 1)), with: .color(Palette.panel))
                for clip in c.clips {
                    guard let span = sheet.span(clip) else { continue }
                    ctx.fill(Path(CGRect(x: span.lowerBound * k, y: y, width: max(3, (span.upperBound - span.lowerBound) * k), height: lgs(6))), with: .color(LibraryPage.color(c.name)))
                }
            }
        }
        .frame(height: lgs(19) + CGFloat(cols.count) * lgs(8))
        .lgHelp("The whole original: on top, its parts; below, a row per instrument with the stretches its clips were cut from.")
    }
}

extension AppModel {
    func openSong(_ s: SongSheet) {
        let url = Self.sessionsDir.appendingPathComponent("\(s.label) (\(s.version)).json")
        guard FileManager.default.fileExists(atPath: url.path) else { library.message = "Its session is not in the sessions folder"; return }
        open(url)
        page = .clips
    }

    /// A clip of another song, into an empty cell of the one in view. Returns what happened.
    func putInGrid(_ e: SampleFeatures) -> String {
        let s = visibleSession
        func empty(_ t: Int) -> SlotID? { (0..<SessionController.scenes).map { SlotID(track: t, scene: $0) }.first { s.slot($0).status == .empty } }
        let tracks = Array(0..<SessionController.tracks), same = tracks.filter { SampleRole.from(text: s.mix[$0].name) == e.role }
        // First its column; then one with nothing in it; then any with room.
        let free = tracks.filter { t in (0..<SessionController.scenes).allSatisfy { s.slot(SlotID(track: t, scene: $0)).status == .empty } }
        guard let id = (same + free + tracks).lazy.compactMap(empty).first else { return "There is no empty cell in this session" }
        s.load(URL(fileURLWithPath: e.path), into: id, autoPitch: !e.role.percussive)
        return "In \(s.mix[id.track].title), scene \(id.scene + 1)"
    }
}
