import AVFoundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

// Search the library with normal sentences and net map by column (Standalone mode).
// Everything is computed on the iPad with its similarity index; the VPS hub library comes in
// through `LibraryHub` (LibrarySources.swift) when the hub code registers it.

/// Shared state of search, preview and the per-column map.
final class LibraryTools: ObservableObject {
    static let shared = LibraryTools()

    @Published var searchOpen = false
    /// Track whose map is open.
    @Published var columnMap: Int?
    /// What is playing in preview.
    @Published var previewPath: String?
    /// Samples downloading from the VPS.
    @Published var downloading: Set<String> = []

    /// Searches go on a separate queue: the grid doesn't notice.
    let queue = DispatchQueue(label: "loopgrid.busqueda", qos: .userInitiated)
    private var searcher: LibrarySearcher?
    private var generations: [Int] = []
    private var localSource: LocalLibrarySource?
    private var waves: [String: [UInt8]] = [:]

    /// The up-to-date searcher. The heavy part (percentiles of 20,000 samples) runs on the queue.
    func withSearcher(_ session: SessionController, _ body: @escaping (LibrarySearcher) -> Void) {
        guard let lib = session.suggest.library else { return }
        if localSource?.library !== lib { localSource = LocalLibrarySource(library: lib, label: Device.name) }
        let sources: [LibrarySource] = [localSource!]
        let gens = (sources + LibraryHub.extraSources).map(\.generation)
        if let s = searcher, gens == generations { queue.async { body(s) }; return }
        let items = LibraryHub.merged(sources)
        generations = gens
        queue.async { [weak self] in
            let s = LibrarySearcher(items: items)
            DispatchQueue.main.async { self?.searcher = s }
            body(s)
        }
    }

    /// Searches a sentence against what is playing; `done` on the main thread (query, results, ms).
    func search(_ phrase: String, track: Int, model: PadModel, count: Int = 12,
                done: @escaping (SearchQuery, [SearchResult], Int) -> Void) {
        guard let session = model.localSession else { return }
        let ctx = session.searchContext(focusTrack: track)
        let t0 = Date()
        withSearcher(session) { searcher in
            let (q, r) = searcher.search(phrase, context: ctx, count: count)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            trace("buscar", "search", ["frase": phrase, "entendido": q.understood.joined(separator: " · "),
                                         "resultados": r.count, "ms": ms, "samples": searcher.items.count])
            DispatchQueue.main.async { done(q, r, ms) }
        }
    }

    /// Similar by fingerprints to the track's clip (the playing one, or its first); `done` on the
    /// main thread (name of the reference or nil if the track is empty, results, ms).
    func similarByPrints(track: Int, model: PadModel, weights: Fingerprints.Weights, count: Int = 12,
                         done: @escaping (String?, [SearchResult], Int) -> Void) {
        guard let session = model.localSession else { return }
        let ctx = session.searchContext(focusTrack: track)
        let t0 = Date()
        withSearcher(session) { searcher in
            guard var focus = ctx.focus else { DispatchQueue.main.async { done(nil, [], 0) }; return }
            // From the old index, or just placed: measured here.
            if focus.fp == nil, let f = try? FeatureExtractor.extract(SampleSource(path: focus.path, track: focus.track)) { focus = f }
            let r = searcher.similarByPrints(to: focus, weights: weights, count: count, exclude: ctx.exclude)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            trace("buscar", "similar by fingerprints", ["pesos": weights.text, "referencia": focus.name, "resultados": r.count, "ms": ms])
            DispatchQueue.main.async { done(focus.name, r, ms) }
        }
    }

    /// A track's map and the sample of each node; `done` on the main thread.
    func columnGraph(track: Int, model: PadModel, done: @escaping (ClipGraph, [String: LibraryClip]) -> Void) {
        guard let session = model.localSession else { return }
        let input = session.columnMapInput(track: track)
        let missing = input.missing.map { s, p in (s, p, session.sourceBuffer(SlotID(track: track, scene: s))) }
        let playingScene = session.playingSlot[track]
        withSearcher(session) { searcher in
            // The column's clips not in the index are measured here (with the audio already loaded).
            var column = input.column
            for (s, p, buf) in missing {
                let name = URL(fileURLWithPath: p).lastPathComponent
                let f = buf.map { FeatureExtractor.features($0, name: name, path: p, track: input.title) }
                    ?? (try? FeatureExtractor.extract(SampleSource(path: p, track: input.title)))
                if let f { column.append(.init(scene: s, features: f, playing: playingScene == s)) }
            }
            column.sort { $0.scene < $1.scene }
            let t0 = Date()
            let g = ColumnMap.build(title: input.title, column: column, role: input.role, items: searcher.items,
                                    bpm: input.bpm, key: input.key, exclude: input.exclude)
            trace("buscar", "column map", ["pista": track, "nodos": g.nodes.count, "aristas": g.edges.count,
                                                "ms": Int(Date().timeIntervalSince(t0) * 1000)])
            let wanted = Set(g.nodes.map(\.id))
            var byID: [String: LibraryClip] = [:]
            for it in searcher.items {
                let id: String
                if case .remote(_, let key) = it.origin { id = key } else { id = it.path }
                if wanted.contains(id) { byID[id] = it }
            }
            for c in column where byID[c.features.path] == nil { byID[c.features.path] = LibraryClip(features: c.features) }
            DispatchQueue.main.async { done(g, byID) }
        }
    }

    // MARK: Preview

    func togglePreview(_ f: SampleFeatures, model: PadModel) {
        guard let session = model.localSession, let preview = model.localPreview else { return }
        preview.onChange = { [weak self, weak preview] in self?.previewPath = preview?.playingPath }
        if preview.playingPath == f.path { preview.stop(); return }
        guard SampleIndex.isLocal(f.path) else { return }
        preview.play(f, url: URL(fileURLWithPath: f.path), bpm: session.bpm, key: session.key,
                     beat: session.transportPlaying ? session.live.beat : nil)
    }

    func stopPreview(_ model: PadModel) { model.localPreview?.stop() }

    // MARK: Put on the grid

    /// First empty cell of the track, or nil if it is full.
    static func freeScene(_ session: SessionController, track: Int) -> Int? {
        (0..<SessionController.scenes).first { session.slot(SlotID(track: track, scene: $0)).status == .empty }
    }

    /// Puts it in the first empty cell of the track. If on the VPS, downloads it first (if hub is up).
    @discardableResult
    func place(_ item: LibraryClip, track: Int, model: PadModel) -> Bool {
        guard let session = model.localSession, let scene = Self.freeScene(session, track: track) else { return false }
        if item.isLocal {
            session.load(URL(fileURLWithPath: item.path), into: SlotID(track: track, scene: scene))
            return true
        }
        guard let download = LibraryHub.download else { return false }
        downloading.insert(item.path)
        download(item) { [weak self, weak session] url in
            DispatchQueue.main.async {
                self?.downloading.remove(item.path)
                guard let url, let session, let free = Self.freeScene(session, track: track) else { return }
                session.load(url, into: SlotID(track: track, scene: free))
            }
        }
        return true
    }

    // MARK: Waveform of a file

    func wave(_ path: String, done: @escaping ([UInt8]) -> Void) {
        if let w = waves[path] { done(w); return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let w = Self.peaks(URL(fileURLWithPath: path))
            DispatchQueue.main.async {
                self?.waves[path] = w
                done(w)
            }
        }
    }

    static func peaks(_ url: URL, bins: Int = 48) -> [UInt8] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let fmt = file.processingFormat
        let frames = AVAudioFrameCount(min(file.length, AVAudioFramePosition(20 * fmt.sampleRate)))
        guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames),
              (try? file.read(into: buf, frameCount: frames)) != nil, let ch = buf.floatChannelData else { return [] }
        let n = Int(buf.frameLength)
        var out = [Float](repeating: 0, count: bins)
        for b in 0..<bins {
            var m: Float = 0
            var i = b * n / bins
            let end = (b + 1) * n / bins
            while i < end { m = max(m, abs(ch[0][i])); i += 4 }
            out[b] = m
        }
        let top = max(out.max() ?? 1, 1e-6)
        return out.map { UInt8(min(255, $0 / top * 255)) }
    }
}

// MARK: - Search

/// Magnifier on the top bar: only in Standalone (the library is on the iPad).
struct SearchButton: View {
    @ObservedObject var model: PadModel
    @ObservedObject var tools = LibraryTools.shared
    var compact = false

    var body: some View {
        if model.localSession != nil {
            Button { tools.searchOpen = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.lgIcon(size: compact ? 15 : 18, weight: .semibold))
                    .frame(width: compact ? 36 : 48, height: compact ? 30 : 40)
                    .background(tools.searchOpen ? PadColor.queued : PadColor.panel)
                    .foregroundColor(tools.searchOpen ? .black : PadColor.text)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("buscar")
            .sheet(isPresented: $tools.searchOpen, onDismiss: { tools.stopPreview(model) }) {
                if let state = model.state { SearchPanel(model: model, state: state) }
            }
        }
    }
}

struct SearchPanel: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    @ObservedObject var tools = LibraryTools.shared
    @State private var text = ""
    @State private var results: [SearchResult] = []
    @State private var understood = ""
    @State private var busy = false
    @State private var track = 0
    @State private var placed: [String: String] = [:]
    @State private var printsOpen = false
    @State private var weights = Fingerprints.Weights.standard
    @FocusState private var focused: Bool

    static let examples = ["something that complements what is playing", "dark bass at 90", "denser drums than what is playing",
                           "bright pad in D minor", "slow female vocals", "the opposite of this", "something similar to this"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(PadColor.secondary)
                // The iPad keyboard microphone dictates the sentence: nothing more is needed.
                TextField("What are you looking for? “dark bass at 90”, “something that complements these guitars”…", text: $text)
                    .textFieldStyle(.plain)
                    .font(.lg(size: 17))
                    .focused($focused)
                    .submitLabel(.search)
                    .onSubmit(run)
                    .autocorrectionDisabled()
                if !text.isEmpty {
                    Button { text = ""; results = []; understood = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundColor(PadColor.secondary)
                }
                Button("Search", action: run).buttonStyle(.borderedProminent)
                Button("Close") { tools.searchOpen = false }.buttonStyle(.bordered)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(PadColor.panel))

            HStack(spacing: 8) {
                Text("Target track, and “this”:").font(.lg(size: 13)).foregroundColor(PadColor.secondary)
                Picker("Track", selection: $track) {
                    ForEach(0..<8, id: \.self) { t in Text("\(t + 1) · \(state.tracks[t].name)").tag(t) }
                }
                .pickerStyle(.menu)
                Button { printsOpen.toggle() } label: {
                    Label("Similar in", systemImage: printsOpen ? "chevron.up" : "slider.horizontal.3")
                        .font(.lg(size: 13, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("parecido-por")
                Spacer()
                if busy { ProgressView() }
                Text(understood).font(.lg(size: 13)).foregroundColor(PadColor.secondary).lgFit()
            }

            if printsOpen {
                PrintWeightsPanel(weights: $weights, trackName: "\(track + 1) · \(state.tracks[track].name)", run: runPrints)
            }

            if results.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Try:").font(.lg(size: 13)).foregroundColor(PadColor.secondary)
                    FlowChips(items: Self.examples) { text = $0; run() }
                    Text(model.localSession?.suggest.library?.status ?? "no index")
                        .font(.lg(size: 12)).foregroundColor(PadColor.secondary)
                }
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                            ResultRow(result: r, track: track, trackName: state.tracks[track].name, model: model,
                                      placed: placed[r.item.path]) { msg in placed[r.item.path] = msg }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(PadColor.background)
        .foregroundColor(PadColor.text)
        .onAppear {
            // Target: the most recently playing track, otherwise the first with something.
            if let s = model.localSession {
                track = (0..<8).last { s.playingSlot[$0] != nil } ?? 0
            }
            focused = true
        }
    }

    func run() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true
        tools.search(text, track: track, model: model) { q, r, ms in
            busy = false
            results = r
            placed = [:]
            understood = (q.understood.isEmpty ? "nothing specific" : q.understood.joined(separator: " · ")) + " · \(ms) ms"
        }
    }

    /// Similar to the clip of the chosen track, with the sliders' weights.
    func runPrints() {
        guard !weights.isZero else { understood = "move a slider"; return }
        busy = true
        focused = false
        tools.similarByPrints(track: track, model: model, weights: weights) { ref, r, ms in
            busy = false
            results = r
            placed = [:]
            understood = ref.map { "similar to “\($0)” by fingerprints · \(ms) ms" } ?? "track \(track + 1) is empty"
        }
    }
}

/// “Similar by”: a slider per fingerprint (−1 different, 0 don't care, 1 same) and shortcuts.
struct PrintWeightsPanel: View {
    @Binding var weights: Fingerprints.Weights
    let trackName: String
    let run: () -> Void

    static let presets: [(String, Fingerprints.Weights)] = [
        ("same rhythm, other timbre", .sameRhythmOtherTimbre),
        ("same harmony in any key", .sameHarmony),
        ("near-identical copies", .copies),
        ("same timbre, other rhythm", Fingerprints.Weights(rhythm: -0.5, timbre: 1)),
        ("the usual mix", .standard),
    ]

    static func caption(_ v: Double) -> String {
        if abs(v) < 0.05 { return "any" }
        return (v > 0 ? "same " : "different ") + "\(Int((abs(v) * 100).rounded()))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) {
                ForEach(Self.presets, id: \.0) { name, w in
                    Button { weights = w; run() } label: {
                        Text(name).font(.lg(size: 12, weight: weights == w ? .bold : .regular)).lgFit()
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(weights == w ? PadColor.queued.opacity(0.5) : PadColor.panel))
                    }
                    .buttonStyle(.plain)
                }
            } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], alignment: .leading, spacing: 4) {
                ForEach(Fingerprints.Kind.allCases, id: \.self) { k in
                    HStack(spacing: 8) {
                        Text(k.title).font(.lg(size: 13, weight: .semibold)).frame(width: 72, alignment: .leading)
                        Slider(value: Binding(get: { weights[k] }, set: { weights[k] = ($0 * 20).rounded() / 20 }), in: -1...1)
                            .accessibilityIdentifier("peso-\(k.rawValue)")
                        Text(Self.caption(weights[k])).font(.lg(size: 12).monospacedDigit())
                            .foregroundColor(weights[k] < -0.04 ? PadColor.solo : PadColor.secondary)
                            .frame(width: 86, alignment: .trailing)
                    }
                }
            }
            HStack {
                Text("Compares with the clip on track \(trackName) (the one playing, or its first). To the left means different.")
                    .font(.lg(size: 12)).foregroundColor(PadColor.secondary).lineLimit(2)
                Spacer()
                Button("Find similar", action: run).buttonStyle(.borderedProminent)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(PadColor.panel.opacity(0.6)))
    }
}

/// A result row: waveform, name, why, listen and place.
struct ResultRow: View {
    let result: SearchResult
    let track: Int
    let trackName: String
    @ObservedObject var model: PadModel
    let placed: String?
    let onPlaced: (String) -> Void
    @ObservedObject var tools = LibraryTools.shared
    @State private var wave: [UInt8] = []

    var body: some View {
        let f = result.item.features
        let local = result.item.isLocal
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.lgHue(PadColor.hue(track), saturation: 0.5, brightness: 0.35))
                WaveShape(peaks: wave).fill(Color.lgVeil(0.75)).padding(4)
            }
            .frame(width: 96, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(EnglishNames.clip(f.name)).font(.lg(size: 15, weight: .semibold)).lgFit()
                    Text("\(result.fit)").font(.lg(size: 12, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5).background(Capsule().fill(PadColor.panel))
                    if !local { Text("on the VPS").font(.lg(size: 11, weight: .semibold)).foregroundColor(PadColor.solo) }
                }
                Text(result.why).font(.lg(size: 12)).foregroundColor(PadColor.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if local {
                Button { tools.togglePreview(f, model: model) } label: {
                    Image(systemName: tools.previewPath == f.path ? "stop.fill" : "play.fill")
                        .frame(width: 40, height: 36)
                }
                .buttonStyle(.bordered)
            }
            if let placed {
                Text(placed).font(.lg(size: 12)).foregroundColor(PadColor.playing).frame(width: 130)
            } else {
                Button {
                    let ok = tools.place(result.item, track: track, model: model)
                    onPlaced(ok ? (local ? "put in \(trackName)" : "downloading…") : (local ? "\(trackName) is full" : "the hub cannot download yet"))
                } label: {
                    Text(local ? "Put in \(track + 1)" : "Download and put").font(.lg(size: 13, weight: .semibold)).frame(width: 118)
                }
                .buttonStyle(.bordered)
                .disabled(!local && LibraryHub.download == nil)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(PadColor.panel.opacity(0.6)))
        .onAppear { if local { tools.wave(f.path) { wave = $0 } } }
    }
}

/// Chips that wrap onto new lines.
struct FlowChips: View {
    let items: [String]
    let action: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { s in
                Button { action(s) } label: {
                    Text("«\(s)»").font(.lg(size: 13)).lgFit()
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(PadColor.panel))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Map by column

/// Long press on a track header: opens its map (Standalone only).
struct ColumnMapTrigger: ViewModifier {
    @ObservedObject var model: PadModel
    let track: Int

    func body(content: Content) -> some View {
        if model.localSession != nil {
            content
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.45) { LibraryTools.shared.columnMap = track }
                .accessibilityIdentifier("mapa-\(track)")
        } else {
            content
        }
    }
}

/// Sheet with the map of the chosen track. It goes once in the grid view.
struct ColumnMapHost: ViewModifier {
    @ObservedObject var model: PadModel
    @ObservedObject var tools = LibraryTools.shared

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { tools.columnMap.map { ColumnRef(track: $0) } },
                                    set: { tools.columnMap = $0?.track }),
                      onDismiss: { tools.stopPreview(model) }) { ref in
            ColumnMapSheet(model: model, track: ref.track)
        }
    }

    struct ColumnRef: Identifiable { var track: Int; var id: Int { track } }
}

struct ColumnMapSheet: View {
    @ObservedObject var model: PadModel
    let track: Int
    @ObservedObject var tools = LibraryTools.shared
    @State private var graph: ClipGraph?
    @State private var items: [String: LibraryClip] = [:]
    @State private var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Map of “\(graph?.title ?? model.state?.tracks[track].name ?? "")”").font(.lg(size: 20, weight: .bold))
                Text("its clips inside, library candidates outside; the arrow points to where the energy rises")
                    .font(.lg(size: 13)).foregroundColor(PadColor.secondary).lgFit()
                Spacer()
                Button("Close") { tools.columnMap = nil }.buttonStyle(.bordered)
            }
            if !note.isEmpty { Text(note).font(.lg(size: 13)).foregroundColor(PadColor.playing) }
            if let graph {
                ClipGraphView(graph: graph, hue: PadColor.hue(track), playingID: tools.previewPath,
                              onTap: tap, onHold: hold)
            } else {
                Spacer()
                HStack { Spacer(); ProgressView("Computing transitions…"); Spacer() }
                Spacer()
            }
        }
        .padding(16)
        .background(PadColor.background)
        .foregroundColor(PadColor.text)
        .onAppear(perform: build)
    }

    func build() {
        tools.columnGraph(track: track, model: model) { g, byID in
            graph = g
            items = byID
        }
    }

    func tap(_ n: ClipGraph.Node) {
        guard let it = items[n.id], it.isLocal else { note = "“\(n.label)” is on the VPS: it has to be downloaded"; return }
        tools.togglePreview(it.features, model: model)
    }

    func hold(_ n: ClipGraph.Node) {
        if n.group == .column, let s = n.scene {
            model.send(.launch(track: track, scene: s))
            note = "Launched “\(n.label)”"
            return
        }
        guard let it = items[n.id] else { return }
        tools.stopPreview(model)
        let ok = tools.place(it, track: track, model: model)
        note = ok ? (it.isLocal ? "“\(n.label)” put in the column" : "Downloading “\(n.label)” from the VPS…")
                  : (it.isLocal ? "The column is full" : "The hub cannot download it yet")
        if ok, it.isLocal { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { build() } }
    }
}

// MARK: - Tests (`-autotest-standalone`)

extension AutoTest {
    static func librarySteps(_ model: PadModel) -> [(String, () -> Void, (RemoteState) -> Bool)] {
        let tools = LibraryTools.shared
        var results: [SearchResult] = []
        var graph: ClipGraph?
        var placedAt: (Int, Int)?
        func freeSlot() -> (Int, Int)? {
            guard let s = model.localSession else { return nil }
            for t in 0..<8 { if let sc = LibraryTools.freeScene(s, track: t) { return (t, sc) } }
            return nil
        }
        return [
            // With the session just copied, the index takes a while: searching earlier gives nothing.
            ("search: the index is up to date", {}, { _ in
                guard let l = model.localSession?.suggest.library else { return false }
                return !l.updating && !l.entries.isEmpty
            }),
            // What is already on the grid isn't offered: two basses are removed, which stay in the library.
            ("search: two basses out of the grid", {
                for sc in 6...7 { model.localSession?.clear(SlotID(track: 1, scene: sc)) }
            }, { s in s.slots[1][6].status == "empty" && s.slots[1][7].status == "empty" }),
            ("search: “something that complements what is playing” gives results", {
                model.send(.launchScene(scene: 0))
                tools.search("something that complements what is playing", track: 0, model: model) { q, r, ms in
                    results = r
                    print("SEARCH \(ms) ms: \(q.understood.joined(separator: " · ")) → \(r.prefix(3).map(\.item.features.name))")
                }
            }, { _ in !results.isEmpty && results.allSatisfy { !$0.why.isEmpty } }),
            ("search: “dark bass at 90” understands type, tempo and trait", {
                results = []
                tools.search("dark bass at 90", track: 0, model: model) { q, r, _ in
                    if q.roles == [.bajo], q.bpm == 90, q.traits.first?.trait == .brightness { results = r }
                }
            }, { _ in !results.isEmpty && results.allSatisfy { $0.item.features.role == .bajo } }),
            ("search: preview starts", {
                if let f = results.first(where: \.item.isLocal)?.item.features { tools.togglePreview(f, model: model) }
            }, { _ in tools.previewPath != nil }),
            ("search: preview stops", { tools.stopPreview(model) }, { _ in tools.previewPath == nil }),
            ("search: put the first one in an empty cell", {
                placedAt = freeSlot()
                if let (t, _) = placedAt, let it = results.first(where: \.item.isLocal)?.item {
                    tools.place(it, track: t, model: model)
                }
            }, { s in placedAt.map { s.slots[$0.0][$0.1].status == "ready" } ?? true }),
            ("map: column 1 with its clips, candidates and scores", {
                tools.columnGraph(track: 0, model: model) { g, _ in graph = g }
            }, { _ in
                guard let g = graph else { return false }
                print("MAP \(g.title): \(g.nodes.count) nodes, \(g.edges.count) transitions; best \(g.edges.first?.score ?? 0): \(g.edges.first?.reason ?? "")")
                return g.nodes.contains { $0.group == .column } && g.edges.allSatisfy { (0...100).contains($0.score) && !$0.reason.isEmpty }
            }),
            ("search: remove what was put and stop", {
                if let (t, sc) = placedAt { model.localSession?.clear(SlotID(track: t, scene: sc)) }
                model.send(.stopAll)
            }, { s in !s.playing && (placedAt.map { s.slots[$0.0][$0.1].status == "empty" } ?? true) }),
        ]
    }
}
