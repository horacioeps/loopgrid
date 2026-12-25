import AVFoundation
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

// Buscar en la librería con frases normales y mapa de red por columna (modo Autónomo).
// Todo se calcula en el iPad con su índice de parecidos; la librería del hub del VPS entra
// por `LibraryHub` (LibrarySources.swift) cuando el código del hub la registre.

/// Estado compartido de la búsqueda, la preescucha y el mapa por columna.
final class LibraryTools: ObservableObject {
    static let shared = LibraryTools()

    @Published var searchOpen = false
    /// Pista cuyo mapa está abierto.
    @Published var columnMap: Int?
    /// Lo que suena en la preescucha.
    @Published var previewPath: String?
    /// Muestras bajando del VPS.
    @Published var downloading: Set<String> = []

    /// Las búsquedas van en una cola aparte: la parrilla no se entera.
    let queue = DispatchQueue(label: "loopgrid.busqueda", qos: .userInitiated)
    private var searcher: LibrarySearcher?
    private var generations: [Int] = []
    private var localSource: LocalLibrarySource?
    private var waves: [String: [UInt8]] = [:]

    /// El buscador al día. Lo pesado (percentiles de 20.000 samples) se hace en la cola.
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

    /// Busca una frase con lo que suena; `done` en el hilo principal (consulta, resultados, ms).
    func search(_ phrase: String, track: Int, model: PadModel, count: Int = 12,
                done: @escaping (SearchQuery, [SearchResult], Int) -> Void) {
        guard let session = model.localSession else { return }
        let ctx = session.searchContext(focusTrack: track)
        let t0 = Date()
        withSearcher(session) { searcher in
            let (q, r) = searcher.search(phrase, context: ctx, count: count)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            trace("buscar", "búsqueda", ["frase": phrase, "entendido": q.understood.joined(separator: " · "),
                                         "resultados": r.count, "ms": ms, "samples": searcher.items.count])
            DispatchQueue.main.async { done(q, r, ms) }
        }
    }

    /// Parecidos por huellas al clip de la pista (el que suena, o su primero); `done` en el hilo
    /// principal (nombre de la referencia o nil si la pista está vacía, resultados, ms).
    func similarByPrints(track: Int, model: PadModel, weights: Fingerprints.Weights, count: Int = 12,
                         done: @escaping (String?, [SearchResult], Int) -> Void) {
        guard let session = model.localSession else { return }
        let ctx = session.searchContext(focusTrack: track)
        let t0 = Date()
        withSearcher(session) { searcher in
            guard var focus = ctx.focus else { DispatchQueue.main.async { done(nil, [], 0) }; return }
            // Del índice antiguo, o recién puesto: se mide aquí.
            if focus.fp == nil, let f = try? FeatureExtractor.extract(SampleSource(path: focus.path, track: focus.track)) { focus = f }
            let r = searcher.similarByPrints(to: focus, weights: weights, count: count, exclude: ctx.exclude)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            trace("buscar", "parecidos por huellas", ["pesos": weights.text, "referencia": focus.name, "resultados": r.count, "ms": ms])
            DispatchQueue.main.async { done(focus.name, r, ms) }
        }
    }

    /// El mapa de una pista y el sample de cada nodo; `done` en el hilo principal.
    func columnGraph(track: Int, model: PadModel, done: @escaping (ClipGraph, [String: LibraryClip]) -> Void) {
        guard let session = model.localSession else { return }
        let input = session.columnMapInput(track: track)
        let missing = input.missing.map { s, p in (s, p, session.sourceBuffer(SlotID(track: track, scene: s))) }
        let playingScene = session.playingSlot[track]
        withSearcher(session) { searcher in
            // Los clips de la columna que no están en el índice se miden aquí (con el audio ya cargado).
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
            trace("buscar", "mapa de columna", ["pista": track, "nodos": g.nodes.count, "aristas": g.edges.count,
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

    // MARK: Preescucha

    func togglePreview(_ f: SampleFeatures, model: PadModel) {
        guard let session = model.localSession, let preview = model.localPreview else { return }
        preview.onChange = { [weak self, weak preview] in self?.previewPath = preview?.playingPath }
        if preview.playingPath == f.path { preview.stop(); return }
        guard SampleIndex.isLocal(f.path) else { return }
        preview.play(f, url: URL(fileURLWithPath: f.path), bpm: session.bpm, key: session.key,
                     beat: session.transportPlaying ? session.live.beat : nil)
    }

    func stopPreview(_ model: PadModel) { model.localPreview?.stop() }

    // MARK: Poner en la parrilla

    /// Primera casilla vacía de la pista, o nil si está llena.
    static func freeScene(_ session: SessionController, track: Int) -> Int? {
        (0..<SessionController.scenes).first { session.slot(SlotID(track: track, scene: $0)).status == .empty }
    }

    /// Lo pone en la primera casilla vacía de la pista. Si está en el VPS, lo baja antes (si el hub está).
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

    // MARK: Forma de onda de un fichero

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

// MARK: - Búsqueda

/// Lupa de la barra de arriba: solo en Autónomo (la librería está en el iPad).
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

    static let examples = ["algo que complemente a lo que suena", "bajo oscuro a 90", "batería más densa que la que suena",
                           "pad brillante en re menor", "voz femenina lenta", "lo contrario de esto", "algo parecido a esto"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(PadColor.secondary)
                // El micrófono del teclado del iPad dicta la frase: no hace falta más.
                TextField("¿Qué buscas? «bajo oscuro a 90», «algo que complemente a estas guitarras»…", text: $text)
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
                Button("Buscar", action: run).buttonStyle(.borderedProminent)
                Button("Cerrar") { tools.searchOpen = false }.buttonStyle(.bordered)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(PadColor.panel))

            HStack(spacing: 8) {
                Text("Pista de destino y de «esto»:").font(.lg(size: 13)).foregroundColor(PadColor.secondary)
                Picker("Pista", selection: $track) {
                    ForEach(0..<8, id: \.self) { t in Text("\(t + 1) · \(state.tracks[t].name)").tag(t) }
                }
                .pickerStyle(.menu)
                Button { printsOpen.toggle() } label: {
                    Label("Parecido por", systemImage: printsOpen ? "chevron.up" : "slider.horizontal.3")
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
                    Text("Prueba con:").font(.lg(size: 13)).foregroundColor(PadColor.secondary)
                    FlowChips(items: Self.examples) { text = $0; run() }
                    Text(model.localSession?.suggest.library?.status ?? "sin índice")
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
            // Destino: la pista que suena más reciente, si no la primera con algo.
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
            understood = (q.understood.isEmpty ? "nada concreto" : q.understood.joined(separator: " · ")) + " · \(ms) ms"
        }
    }

    /// Parecidos al clip de la pista elegida, con los pesos de los deslizadores.
    func runPrints() {
        guard !weights.isZero else { understood = "mueve algún deslizador"; return }
        busy = true
        focused = false
        tools.similarByPrints(track: track, model: model, weights: weights) { ref, r, ms in
            busy = false
            results = r
            placed = [:]
            understood = ref.map { "parecidos a «\($0)» por huellas · \(ms) ms" } ?? "la pista \(track + 1) está vacía"
        }
    }
}

/// «Parecido por»: un deslizador por huella (−1 distinto, 0 da igual, 1 igual) y atajos.
struct PrintWeightsPanel: View {
    @Binding var weights: Fingerprints.Weights
    let trackName: String
    let run: () -> Void

    static let presets: [(String, Fingerprints.Weights)] = [
        ("mismo ritmo, otro timbre", .sameRhythmOtherTimbre),
        ("misma armonía en cualquier tono", .sameHarmony),
        ("copias casi iguales", .copies),
        ("mismo timbre, otro ritmo", Fingerprints.Weights(rhythm: -0.5, timbre: 1)),
        ("mezcla de siempre", .standard),
    ]

    static func caption(_ v: Double) -> String {
        if abs(v) < 0.05 { return "da igual" }
        return (v > 0 ? "igual " : "distinto ") + "\(Int((abs(v) * 100).rounded())) %"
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
                Text("Compara con el clip de la pista \(trackName) (el que suena, o su primero). A la izquierda, que sea distinto.")
                    .font(.lg(size: 12)).foregroundColor(PadColor.secondary).lineLimit(2)
                Spacer()
                Button("Buscar parecidos", action: run).buttonStyle(.borderedProminent)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(PadColor.panel.opacity(0.6)))
    }
}

/// Fila de un resultado: onda, nombre, porqué, escuchar y poner.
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
                    Text(f.name).font(.lg(size: 15, weight: .semibold)).lgFit()
                    Text("\(result.fit)").font(.lg(size: 12, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5).background(Capsule().fill(PadColor.panel))
                    if !local { Text("en el VPS").font(.lg(size: 11, weight: .semibold)).foregroundColor(PadColor.solo) }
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
                    onPlaced(ok ? (local ? "puesto en \(trackName)" : "bajando…") : (local ? "\(trackName) está llena" : "el hub aún no baja"))
                } label: {
                    Text(local ? "Poner en \(track + 1)" : "Bajar y poner").font(.lg(size: 13, weight: .semibold)).frame(width: 118)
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

/// Chips que saltan de línea.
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

// MARK: - Mapa por columna

/// Pulsación larga en la cabecera de una pista: abre su mapa (solo en Autónomo).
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

/// Hoja con el mapa de la pista elegida. Va una vez en la vista de la parrilla.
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
                Text("Mapa de «\(graph?.title ?? model.state?.tracks[track].name ?? "")»").font(.lg(size: 20, weight: .bold))
                Text("sus clips dentro, candidatos de la librería fuera; la flecha va hacia donde sube la energía")
                    .font(.lg(size: 13)).foregroundColor(PadColor.secondary).lgFit()
                Spacer()
                Button("Cerrar") { tools.columnMap = nil }.buttonStyle(.bordered)
            }
            if !note.isEmpty { Text(note).font(.lg(size: 13)).foregroundColor(PadColor.playing) }
            if let graph {
                ClipGraphView(graph: graph, hue: PadColor.hue(track), playingID: tools.previewPath,
                              onTap: tap, onHold: hold)
            } else {
                Spacer()
                HStack { Spacer(); ProgressView("Calculando transiciones…"); Spacer() }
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
        guard let it = items[n.id], it.isLocal else { note = "«\(n.label)» está en el VPS: hay que bajarlo"; return }
        tools.togglePreview(it.features, model: model)
    }

    func hold(_ n: ClipGraph.Node) {
        if n.group == .column, let s = n.scene {
            model.send(.launch(track: track, scene: s))
            note = "Lanzado «\(n.label)»"
            return
        }
        guard let it = items[n.id] else { return }
        tools.stopPreview(model)
        let ok = tools.place(it, track: track, model: model)
        note = ok ? (it.isLocal ? "«\(n.label)» puesto en la columna" : "Bajando «\(n.label)» del VPS…")
                  : (it.isLocal ? "La columna está llena" : "El hub aún no puede bajarlo")
        if ok, it.isLocal { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { build() } }
    }
}

// MARK: - Pruebas (`-autotest-standalone`)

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
            ("buscar: «algo que complemente a lo que suena» da resultados", {
                model.send(.launchScene(scene: 0))
                tools.search("algo que complemente a lo que suena", track: 0, model: model) { q, r, ms in
                    results = r
                    print("BUSCAR \(ms) ms: \(q.understood.joined(separator: " · ")) → \(r.prefix(3).map(\.item.features.name))")
                }
            }, { _ in !results.isEmpty && results.allSatisfy { !$0.why.isEmpty } }),
            ("buscar: «bajo oscuro a 90» entiende tipo, tempo y rasgo", {
                results = []
                tools.search("bajo oscuro a 90", track: 0, model: model) { q, r, _ in
                    if q.roles == [.bajo], q.bpm == 90, q.traits.first?.trait == .brightness { results = r }
                }
            }, { _ in !results.isEmpty && results.allSatisfy { $0.item.features.role == .bajo } }),
            ("buscar: preescucha arranca", {
                if let f = results.first(where: \.item.isLocal)?.item.features { tools.togglePreview(f, model: model) }
            }, { _ in tools.previewPath != nil }),
            ("buscar: preescucha para", { tools.stopPreview(model) }, { _ in tools.previewPath == nil }),
            ("buscar: poner el primero en una casilla vacía", {
                placedAt = freeSlot()
                if let (t, _) = placedAt, let it = results.first(where: \.item.isLocal)?.item {
                    tools.place(it, track: t, model: model)
                }
            }, { s in placedAt.map { s.slots[$0.0][$0.1].status == "ready" } ?? true }),
            ("mapa: columna 1 con sus clips, candidatos y notas", {
                tools.columnGraph(track: 0, model: model) { g, _ in graph = g }
            }, { _ in
                guard let g = graph else { return false }
                print("MAPA \(g.title): \(g.nodes.count) nodos, \(g.edges.count) transiciones; mejor \(g.edges.first?.score ?? 0): \(g.edges.first?.reason ?? "")")
                return g.nodes.contains { $0.group == .column } && g.edges.allSatisfy { (0...100).contains($0.score) && !$0.reason.isEmpty }
            }),
            ("buscar: quitar lo puesto y parar", {
                if let (t, sc) = placedAt { model.localSession?.clear(SlotID(track: t, scene: sc)) }
                model.send(.stopAll)
            }, { s in !s.playing && (placedAt.map { s.slots[$0.0][$0.1].status == "empty" } ?? true) }),
        ]
    }
}
