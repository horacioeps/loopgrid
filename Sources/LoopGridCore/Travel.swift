import Foundation
import LoopGridRemote

// MARK: - La búsqueda del camino

/// TRAVESÍA: el camino de paisajes de A a B, buscado como el estado de transición de una
/// reacción (NEB en ORCA). Cada transición tiene una «dificultad» = 100 − su nota; el camino
/// bueno es el que tiene la peor dificultad más baja (la barrera, minimax) y, a igualdad, la suma
/// más baja. Los nodos son A, B, los paisajes que ya existen y los intermedios que salen de
/// cambiar una pista cada vez de A hacia B (todas las combinaciones: con 8 pistas distintas, 254).
public enum TravelSearch {
    public struct Result: Sendable, Equatable {
        /// De A a B. Los intermedios nuevos llevan id negativo.
        public var path: [Landscape]
        /// `scores[i]`: nota de `path[i-1]` → `path[i]`; `scores[0]` = -1.
        public var scores: [Int]
        /// Nota del salto directo A → B.
        public var direct: Int
        /// Índice del paso más duro (el estado de transición, ‡). 0 si A y B son el mismo.
        public var barrier: Int
        /// Nodos que se han tenido en cuenta (para las trazas y las pruebas).
        public var nodes: Int
        public var barrierScore: Int { scores.indices.contains(barrier) && barrier > 0 ? scores[barrier] : 100 }
        public var generated: Int { path.filter { $0.id < 0 }.count }
    }

    /// Cuántos puntos de barrera se pueden ceder, con intensidad 1, para pasar por más energía.
    static let maxTolerance = 8.0

    /// `score(x, y)`: nota 0-100 de pasar de x a y. `intensity` 0-1: con 0, lo más corto que tenga
    /// la mejor barrera; con más, se aceptan unos puntos más de barrera (nunca peor que el salto
    /// directo) para subir por el camino a un paisaje con más energía (con 1, la más alta).
    public static func find(from a: Landscape, to b: Landscape, among: [Landscape], intensity: Double,
                            score: (Landscape, Landscape) -> Int) -> Result {
        let sigA = a.signature, sigB = b.signature
        if sigA == sigB { return Result(path: [a], scores: [-1], direct: 100, barrier: 0, nodes: 1) }
        let intensity = max(0, min(1, intensity))

        // Nodos: A, los que ya existen (por id, sin repetir), los intermedios y B.
        var seen: Set<[String?]> = [sigA, sigB]
        var nodes: [Landscape] = [a]
        for s in among.sorted(by: { $0.id < $1.id }) where s.id != a.id && s.id != b.id && !seen.contains(s.signature) {
            seen.insert(s.signature)
            nodes.append(s)
        }
        let tracks = min(a.parts.count, b.parts.count)
        let diff = (0..<tracks).filter { a.parts[$0]?.path != b.parts[$0]?.path }
        if diff.count <= 10 {
            for mask in 1..<((1 << diff.count) - 1) {
                var parts = a.parts
                for (bit, t) in diff.enumerated() where mask & (1 << bit) != 0 { parts[t] = b.parts[t] }
                let sig = parts.map { $0?.path }
                guard !seen.contains(sig), parts.contains(where: { $0 != nil }) else { continue }
                seen.insert(sig)
                // Tonalidad: la del lado del que viene la mayoría de lo que cambia.
                let fromB = mask.nonzeroBitCount * 2 >= diff.count
                nodes.append(Landscape(id: -mask, parts: parts, bpm: a.bpm, key: fromB ? b.key : a.key, fx: 0, stars: 0,
                                       favorite: false, first: a.first, seen: 0, source: "travesía"))
            }
        }
        nodes.append(b)
        let n = nodes.count, target = n - 1
        let sigs = nodes.map(\.signature)
        let levels = nodes.map { LandscapeScore.level($0) }

        var cache: [Int: Int] = [:]
        func cost(_ u: Int, _ v: Int) -> Int? {
            if u == 0 && v == target { return 100 - cached(u, v) }
            var c = 0
            for (x, y) in zip(sigs[u], sigs[v]) where x != y { c += 1 }
            guard c > 0 else { return nil }
            let generated = nodes[u].id < 0 || nodes[v].id < 0
            guard c <= (generated ? 2 : 4) else { return nil }
            return 100 - cached(u, v)
        }
        func cached(_ u: Int, _ v: Int) -> Int {
            let k = u * n + v
            if let s = cache[k] { return s }
            let s = max(0, min(100, score(nodes[u], nodes[v])))
            cache[k] = s
            return s
        }

        // 1. La mejor barrera posible (camino minimax: Dijkstra con «máximo» en vez de «suma»),
        // desde A hacia todos y desde todos hacia B.
        func bottleneck(fromA: Bool) -> [Int] {
            var best = [Int](repeating: .max, count: n)
            var done = [Bool](repeating: false, count: n)
            best[fromA ? 0 : target] = 0
            while true {
                var u = -1
                for i in 0..<n where !done[i] && best[i] != .max && (u < 0 || best[i] < best[u]) { u = i }
                guard u >= 0 else { break }
                done[u] = true
                for v in 0..<n where !done[v] {
                    guard let w = fromA ? cost(u, v) : cost(v, u) else { continue }
                    let nb = max(best[u], w)
                    if nb < best[v] { best[v] = nb }
                }
            }
            return best
        }
        let fromA = bottleneck(fromA: true)
        let direct = cached(0, target)
        let optimal = fromA[target] == .max ? 100 - direct : fromA[target]
        let limit = min(100 - direct, optimal + Int((intensity * maxTolerance).rounded()))

        // 2. Entre los caminos que no pasan de esa barrera, el de menor suma: dificultad de cada
        // paso + un peaje por paso (más corto con poca intensidad).
        let stepToll = Int(((1 - intensity) * 14 + 3).rounded())
        func cheapest(_ s: Int, _ t: Int) -> [Int]? {
            var dist = [Int](repeating: .max, count: n)
            var prev = [Int](repeating: -1, count: n)
            var done = [Bool](repeating: false, count: n)
            dist[s] = 0
            while true {
                var u = -1
                for i in 0..<n where !done[i] && dist[i] != .max && (u < 0 || dist[i] < dist[u]) { u = i }
                guard u >= 0 else { break }
                done[u] = true
                if u == t { break }
                for v in 0..<n where !done[v] {
                    guard let w = cost(u, v), w <= limit else { continue }
                    let d = dist[u] + w + stepToll
                    if d < dist[v] || (d == dist[v] && u < prev[v]) {
                        dist[v] = d
                        prev[v] = u
                    }
                }
            }
            guard dist[t] != .max else { return nil }
            var idx = [t]
            while let last = idx.last, last != s { idx.append(prev[last]) }
            return idx.reversed()
        }
        var idx = cheapest(0, target) ?? [0, target]

        // 3. Intensidad: un rodeo por un paisaje con más energía (la cima del camino), sin pasar de
        // la barrera permitida. Con 1, la cima más alta posible; con 0,5, a medio camino.
        if intensity > 0.05 {
            let toB = bottleneck(fromA: false)
            let ends = max(levels[0], levels[target])
            let peak = ends + intensity * (10 - ends)
            var via = -1
            for v in 1..<target where levels[v] > ends + 0.3 && fromA[v] != .max && toB[v] != .max && max(fromA[v], toB[v]) <= limit {
                if via < 0 || abs(levels[v] - peak) < abs(levels[via] - peak) - 1e-9 { via = v }
            }
            if via > 0, let first = cheapest(0, via), let second = cheapest(via, target) { idx = first + second.dropFirst() }
        }
        let path = idx.map { nodes[$0] }
        var scores = [-1]
        for i in 1..<idx.count { scores.append(cached(idx[i - 1], idx[i])) }
        // El paso más duro: la nota más baja (a igualdad, el primero).
        var barrier = 1
        for i in 1..<scores.count where scores[i] < scores[barrier] { barrier = i }
        return Result(path: path, scores: scores, direct: direct, barrier: barrier, nodes: n)
    }
}

// MARK: - Tocarla

/// Toca una TRAVESÍA en el motor con lo que ya hay: lanzamientos cuantizados, volumen de pista
/// y el filtro de la pista (mandos del mezclador, que ya los suaviza). Nada nuevo en el hilo de
/// audio: todo se decide aquí, en cada `pump()`, y se manda como órdenes.
public final class Traveler {
    private unowned let session: SessionController
    private unowned let recorder: LandscapeRecorder

    public private(set) var from: Int?
    public private(set) var to: Int?
    public private(set) var bars = 2
    public private(set) var intensity = 0.3
    public private(set) var interp = RemoteTravel.Interp.fade

    public struct Plan {
        public var result: TravelSearch.Result
        /// Escena de cada pista en cada paso (-1 callada, -2 ya no está).
        public var scenes: [[Int]]
        var key: String
    }

    public private(set) var plan: Plan?
    public private(set) var searching = false
    private var token = 0
    private static let queue = DispatchQueue(label: "loopgrid.travel", qos: .userInitiated)

    // Reproducción.
    public private(set) var playing = false
    private var waitingTransport = false
    /// Tiempo (en tiempos de negra) en que empieza a sonar cada paso.
    private var bounds: [Double] = []
    private var firstStep = 0
    private var stepBeats = 8.0
    private var fadeBeats = 4.0
    private var endBeat = 0.0
    /// Órdenes por mandar: cuándo, y qué (lote del paso o una pista suelta).
    private struct Send { var at: Double; var step: Int; var track: Int? }
    private var sends: [Send] = []
    private var nextSend = 0
    /// Fundidos: pista, centro (el compás del cambio).
    private struct Dip { var track: Int; var center: Double }
    private var dips: [Dip] = []
    private var dipTracks: Set<Int> = []
    private var filterSlot = [Int?](repeating: nil, count: SessionController.tracks)
    private var lastGain = [Float](repeating: -1, count: SessionController.tracks)
    private var lastFilter = [Float](repeating: -1, count: SessionController.tracks)
    public private(set) var step = 0
    public private(set) var progress = 0.0
    /// El fundido más hondo de la última travesía (0-1), para las pruebas.
    public private(set) var deepestDip = 0.0
    private var lastBar = -1

    // MORPHING / fundido cruzado (`Interp.crossfade`): lo toca el mezclador entero (`MorphBatch`);
    // aquí se manda, se sigue por sus eventos y se mueve el crossfader a mano.
    /// Compases por paso del morphing (los de la Red; la travesía normal usa `bars`).
    public private(set) var morphBars = 1
    /// La travesía en marcha va con fundido cruzado.
    public private(set) var morphRun = false
    /// La lanzó MORPHING desde la Red.
    public private(set) var morphFromRed = false
    /// Ya está en el mezclador (si A no sonaba, primero se lanza A).
    private var morphSent = false
    private var morphID = 0
    nonisolated(unsafe) private static var morphCounter = 0
    /// Pistas del último morphing: si llega otro a medias, siguen en él (para que vuelvan a su sitio).
    private var morphTracks: Set<Int> = []
    private var waitSince = 0.0
    private var sawTransport = false
    /// Dónde va el crossfader: 0 (A) … 1 (B). nil sin fundido cruzado en marcha.
    public private(set) var fader: Double?
    public private(set) var faderManual = false

    init(session: SessionController, recorder: LandscapeRecorder) {
        self.session = session
        self.recorder = recorder
    }

    // MARK: - Órdenes

    /// `param("scape/travel/…")`.
    func handle(_ what: String, value: Double) {
        switch what {
        case "fader":
            // Llega muchas veces por segundo: sin publicar el estado (la posición va en los medidores).
            guard morphRun, morphSent else { return }
            session.mixer.send(.morphPosition(value))
            fader = max(0, min(1, value))
            if faderManual { return }
            faderManual = true
        case "release":
            guard morphRun, morphSent else { return }
            session.mixer.send(.morphRelease)
            faderManual = false
        case "morphBars": morphBars = max(1, min(8, Int(value)))
        case "from": from = Int(value); replan()
        case "to": to = Int(value); replan()
        case "bars": bars = max(1, min(16, Int(value)))
        case "intensity": intensity = max(0, min(1, value)); replan()
        case "interp": interp = RemoteTravel.Interp(rawValue: Int(value)) ?? .fade
        case "start": start()
        case "stop": stop()
        default: trace("remote", "orden de travesía sin destino", ["what": what])
        }
        recorder.objectWillChange.send()
    }

    /// Para las pruebas y la captura: todo de una vez.
    public func configure(from: Int?, to: Int?, bars: Int? = nil, intensity: Double? = nil, interp: RemoteTravel.Interp? = nil) {
        self.from = from
        self.to = to
        if let bars { self.bars = max(1, min(16, bars)) }
        if let intensity { self.intensity = max(0, min(1, intensity)) }
        if let interp { self.interp = interp }
        replan()
        recorder.objectWillChange.send()
    }

    /// Otra sesión: sin travesía.
    func reset() {
        if playing { stop() }
        from = nil
        to = nil
        plan = nil
        searching = false
        token += 1
    }

    /// Los paisajes cambiaron: el camino se vuelve a buscar (si no está sonando).
    func scapesChanged() {
        guard !playing, from != nil, to != nil else { return }
        replan()
    }

    // MARK: - Búsqueda

    private func planKey() -> String {
        "\(from ?? -1)>\(to ?? -1)|\(Int((intensity * 100).rounded()))|" + recorder.scapes.map { "\($0.id)\($0.favorite ? "*" : "")\($0.stars)" }.joined(separator: ",")
            + "|\(recorder.moves.count)"
    }

    private func replan() {
        guard !playing else { return }
        token += 1
        guard let from, let to, let a = recorder.scapes.first(where: { $0.id == from }),
              let b = recorder.scapes.first(where: { $0.id == to }) else {
            plan = nil
            searching = false
            return
        }
        let key = planKey()
        if plan?.key == key { return }
        // Lo que no se puede tocar (algún clip ya no está en la sesión) no sirve de paso.
        let among = recorder.scapes.filter { !recorder.scenes($0).contains(-2) }
        // La nota con todo lo que sabe el grabador (vividas y empalmes), con los datos de los
        // samples copiados aquí: la búsqueda va fuera del hilo principal.
        let score = recorder.scorer()
        let intensity = intensity
        let mine = token
        let finish: (TravelSearch.Result) -> Void = { [weak self] r in
            guard let self, mine == token else { return }
            searching = false
            plan = Plan(result: r, scenes: r.path.map { self.recorder.scenes($0) }, key: key)
            trace("scapes", "travesía buscada", ["from": from, "to": to, "steps": r.path.count, "generated": r.generated,
                                                "barrier": r.barrierScore, "direct": r.direct, "nodes": r.nodes])
            recorder.objectWillChange.send()
        }
        if session.synchronous {
            finish(TravelSearch.find(from: a, to: b, among: among, intensity: intensity, score: score))
            return
        }
        searching = true
        Self.queue.async {
            let r = TravelSearch.find(from: a, to: b, among: among, intensity: intensity, score: score)
            DispatchQueue.main.async { finish(r) }
        }
    }

    /// Para las pruebas: espera a la búsqueda en curso.
    public func waitSearch() {
        Self.queue.sync {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    // MARK: - Reproducción

    @discardableResult
    public func start() -> Bool {
        if playing { stop() }
        if plan == nil || plan?.key != planKey() {
            // Sin camino listo: se busca ya, en línea.
            guard let from, let to, let a = recorder.scapes.first(where: { $0.id == from }),
                  let b = recorder.scapes.first(where: { $0.id == to }) else { return false }
            let r = TravelSearch.find(from: a, to: b, among: recorder.scapes.filter { !recorder.scenes($0).contains(-2) },
                                      intensity: intensity, score: recorder.scorer())
            plan = Plan(result: r, scenes: r.path.map { recorder.scenes($0) }, key: planKey())
            token += 1
            searching = false
        }
        guard let plan, plan.scenes.allSatisfy({ !$0.contains(-2) }) else {
            trace("warn", "travesía con clips que ya no están")
            return false
        }
        return begin(plan, interp: interp, bars: bars, fromRed: false, superseding: false)
    }

    /// MORPHING desde la Red: este camino (de lo que suena a B), con fundido cruzado y `morphBars`
    /// compases por paso. Si ya había un morphing en marcha, el nuevo sale de donde iba aquel.
    func morph(result r: TravelSearch.Result, bars: Int? = nil) -> Bool {
        let scenes = r.path.map { recorder.scenes($0) }
        guard scenes.count >= 2, scenes.allSatisfy({ !$0.contains(-2) }) else { return false }
        let superseding = playing && morphRun && morphSent
        if playing && !superseding { stop() }
        token += 1
        searching = false
        from = r.path[0].id >= 0 ? r.path[0].id : nil
        to = r.path[r.path.count - 1].id
        let p = Plan(result: r, scenes: scenes, key: "morph")
        plan = p
        return begin(p, interp: .crossfade, bars: bars ?? morphBars, fromRed: true, superseding: superseding)
    }

    private func begin(_ plan: Plan, interp: RemoteTravel.Interp, bars: Int, fromRed: Bool, superseding: Bool) -> Bool {
        let q = session.quantum
        let grid = q > 0 ? q : 4
        stepBeats = max(grid, (Double(bars * 4) / grid).rounded(.up) * grid)
        fadeBeats = min(4, stepBeats / 2)
        if interp == .crossfade { return beginMorph(plan, fromRed: fromRed, superseding: superseding) }
        morphRun = false
        fader = nil
        let n = plan.scenes.count
        let now = session.live.beat
        let soundingA = session.transportPlaying && session.queuedSlot.allSatisfy { $0 == nil }
            && (0..<SessionController.tracks).allSatisfy { (session.playingSlot[$0] ?? -1) == plan.scenes[0][$0] }
        if !session.transportPlaying {
            // Parado: A arranca ya (el transporte empieza en el tiempo 0).
            waitingTransport = true
            firstStep = 0
            bounds = (0..<n).map { Double($0) * stepBeats }
        } else {
            waitingTransport = false
            let next = ((now + 0.5) / grid).rounded(.up) * grid
            firstStep = soundingA && n > 1 ? 1 : 0
            bounds = (0..<n).map { next + Double($0 - firstStep) * stepBeats }
        }
        // Qué se manda y cuándo.
        sends = []
        dips = []
        dipTracks = []
        var tailEnd = bounds[n - 1]
        for i in firstStep..<n {
            let before = i == 0 ? (0..<SessionController.tracks).map { session.playingSlot[$0] ?? -1 } : plan.scenes[i - 1]
            let changed = (0..<SessionController.tracks).filter { plan.scenes[i][$0] != before[$0] }
            if changed.isEmpty { continue }
            let land = bounds[i]
            func sendAt(_ l: Double) -> Double { q > 0 ? l - q + 0.25 : l - 0.02 }
            if interp == .stagger && changed.count > 1 {
                // Primero lo que se va, luego lo que cambia y al final lo que entra.
                let order = changed.sorted { rank(before[$0], plan.scenes[i][$0]) < rank(before[$1], plan.scenes[i][$1]) }
                let span = max(0, stepBeats - grid)
                let sub = span <= 0 ? 0 : max(grid, (stepBeats / Double(order.count) / grid).rounded(.down) * grid)
                for (j, t) in order.enumerated() {
                    let l = land + min(span, Double(j) * sub)
                    sends.append(Send(at: sendAt(l), step: i, track: t))
                    tailEnd = max(tailEnd, l)
                }
            } else {
                sends.append(Send(at: i == 0 && waitingTransport ? -.infinity : sendAt(land), step: i, track: nil))
            }
            if (interp == .fade || interp == .filter) && !(i == 0 && waitingTransport) {
                for t in changed {
                    dips.append(Dip(track: t, center: land))
                    dipTracks.insert(t)
                }
            }
        }
        sends.sort { $0.at != $1.at ? $0.at < $1.at : ($0.track ?? -1) < ($1.track ?? -1) }
        nextSend = 0
        endBeat = tailEnd + (dips.isEmpty ? 0.25 : fadeBeats + 0.25)
        for t in 0..<SessionController.tracks {
            filterSlot[t] = interp == .filter ? session.effects[t].firstIndex { $0.kind == .filter } : nil
        }
        lastGain = lastGain.map { _ in -1 }
        lastFilter = lastFilter.map { _ in -1 }
        playing = true
        deepestDip = 0
        step = firstStep
        progress = 0
        lastBar = -1
        trace("scapes", "travesía en marcha", ["from": from ?? -1, "to": to ?? -1, "steps": n, "bars": bars,
                                               "interp": interp.title, "firstBeat": bounds[firstStep], "end": endBeat])
        tick(now: now, transport: session.transportPlaying)
        recorder.objectWillChange.send()
        return true
    }

    /// 0 se va, 1 cambia de clip, 2 entra.
    private func rank(_ before: Int, _ after: Int) -> Int { after < 0 ? 0 : before < 0 ? 2 : 1 }

    // MARK: - Fundido cruzado (MORPHING)

    private func beginMorph(_ plan: Plan, fromRed: Bool, superseding: Bool) -> Bool {
        sends = []
        dips = []
        dipTracks = []
        nextSend = 0
        if !superseding { morphTracks = [] }
        morphRun = true
        morphFromRed = fromRed
        morphSent = false
        playing = true
        waitingTransport = false
        deepestDip = 0
        step = 0
        progress = 0
        fader = 0
        faderManual = false
        lastBar = -1
        waitSince = session.live.beat
        sawTransport = session.transportPlaying
        let soundingA = session.transportPlaying && session.queuedSlot.allSatisfy { $0 == nil }
            && (0..<SessionController.tracks).allSatisfy { (session.playingSlot[$0] ?? -1) == plan.scenes[0][$0] }
        // Desde la Red se parte de lo que suena (sea o no un paisaje); en la travesía normal, de A:
        // si A no suena, primero se lanza A y el fundido cruzado empieza cuando ya suena.
        if soundingA || fromRed {
            sendMorph(plan, superseding: superseding)
        } else {
            launch(plan.scenes[0], tracks: nil)
        }
        trace("scapes", "travesía con fundido cruzado", ["from": from ?? -1, "to": to ?? -1, "steps": plan.scenes.count,
                                                        "stepBeats": stepBeats, "red": fromRed, "sent": morphSent])
        recorder.objectWillChange.send()
        return true
    }

    private func sendMorph(_ plan: Plan, superseding: Bool) {
        var lanes: [MorphBatch.Lane] = []
        var tracks: Set<Int> = []
        for t in 0..<SessionController.tracks {
            let col = plan.scenes.map { $0[t] }
            let still = col.allSatisfy { $0 == col[0] } && col[0] == (session.playingSlot[t] ?? -1) && session.queuedSlot[t] == nil
            // Lo que no cambia se queda como está (salvo si venía de otro morphing a medias).
            if still && !(superseding && morphTracks.contains(t)) { continue }
            let clips = col.map { sc -> ClipBuffer? in
                let id = SlotID(track: t, scene: max(0, sc))
                return sc >= 0 && session.slot(id).status == .ready ? session.clipBuffer(id) : nil
            }
            lanes.append(.init(track: t, slots: zip(col, clips).map { $1 == nil ? -1 : $0 }, clips: clips))
            tracks.insert(t)
        }
        morphTracks = tracks
        morphSent = true
        guard !lanes.isEmpty else {
            // Nada que cambie: ya está.
            finishMorph(plan.scenes.count - 1)
            return
        }
        Self.morphCounter += 1
        morphID = Self.morphCounter
        session.mixer.send(.morph(MorphBatch(id: morphID, lanes: lanes, steps: plan.scenes.count, stepBeats: stepBeats, minQuantum: 4)))
    }

    private func tickMorph(now: Double, transport: Bool) {
        guard let plan else { return }
        if transport { sawTransport = true }
        if !morphSent {
            if !transport {
                if sawTransport { stop() }
                return
            }
            let soundingA = session.queuedSlot.allSatisfy { $0 == nil }
                && (0..<SessionController.tracks).allSatisfy { (session.playingSlot[$0] ?? -1) == plan.scenes[0][$0] }
            if soundingA || now - waitSince > 16 { sendMorph(plan, superseding: false) }
            return
        }
        if !transport {
            stop()
            return
        }
        let bar = Int((now / 4).rounded(.down))
        if bar != lastBar {
            lastBar = bar
            recorder.objectWillChange.send()
        }
    }

    /// Eventos del mezclador (`Session.pump`): por dónde va el morphing y cuándo acaba.
    func morphEvent(_ e: MixerEvent) {
        switch e {
        case .morphMoved(let id, let x, let steps, let manual):
            guard morphRun, id == morphID else { return }
            let f = steps > 1 ? max(0, min(1, x / Double(steps - 1))) : 1
            fader = f
            progress = f
            let k = Int(x.rounded())
            if k != step || manual != faderManual {
                step = k
                faderManual = manual
                recorder.objectWillChange.send()
            }
        case .morphEnded(let id, let k):
            guard morphRun, id == morphID else { return }
            finishMorph(k)
        default:
            break
        }
    }

    /// El mezclador acabó en el paso `k`: B (el último), A (0, se soltó el crossfader en A) o cortado (-1).
    private func finishMorph(_ k: Int) {
        guard let plan else { return }
        let n = plan.scenes.count
        playing = false
        morphRun = false
        fader = nil
        faderManual = false
        if k == n - 1 {
            step = n - 1
            progress = 1
            recorder.arrived(at: plan.result.path[n - 1].id)
        } else if k == 0 {
            step = 0
            progress = 0
            let a = plan.result.path[0].id
            recorder.arrived(at: a >= 0 ? a : nil)
        }
        trace("scapes", "fundido cruzado terminado", ["step": k, "steps": n, "to": to ?? -1, "beat": session.live.beat])
        recorder.objectWillChange.send()
    }

    public func stop() {
        guard playing else { return }
        playing = false
        if morphRun {
            if morphSent { session.mixer.send(.morphCancel) }
            morphRun = false
            fader = nil
            faderManual = false
        }
        restore()
        trace("scapes", "travesía parada", ["step": step])
        recorder.objectWillChange.send()
    }

    /// Volumen y filtro de cada pista, como los tiene la sesión.
    private func restore() {
        for t in dipTracks {
            session.mixer.send(.setVolume(track: t, gain: dbToGain(session.mix[t].volumeDb)))
            if let s = filterSlot[t] {
                session.mixer.send(.setEffectAmount(track: t, slot: s, amount: Float(session.effects[t][s].effectiveAmount)))
            }
        }
        dipTracks = []
    }

    /// Cada `pump()`.
    func tick(now: Double, transport: Bool) {
        guard playing, let plan else { return }
        if morphRun { return tickMorph(now: now, transport: transport) }
        if waitingTransport {
            if nextSend < sends.count, sends[nextSend].at == -.infinity {
                launch(plan.scenes[sends[nextSend].step], tracks: nil)
                nextSend += 1
                return
            }
            // Hasta que llega el primer tiempo del transporte nuevo (el de antes puede ir muy adelante).
            guard transport, now < bounds[0] + stepBeats else { return }
            waitingTransport = false
        } else if !transport {
            // Se paró el transporte: se acaba la travesía.
            stop()
            return
        }
        while nextSend < sends.count, now >= sends[nextSend].at {
            let s = sends[nextSend]
            launch(plan.scenes[s.step], tracks: s.track.map { [$0] })
            nextSend += 1
        }
        // Fundidos.
        for t in dipTracks {
            var dip = 0.0
            for d in dips where d.track == t {
                let x = (now - d.center) / fadeBeats
                if x > -1 && x < 1 { dip = max(dip, smooth(1 - abs(x))) }
            }
            deepestDip = max(deepestDip, dip)
            let base = dbToGain(session.mix[t].volumeDb)
            if let s = filterSlot[t] {
                let baseAmount = Float(session.effects[t][s].effectiveAmount)
                // Nunca a cero del todo mientras dura: a cero el filtro deja de procesar y al volver
                // tendría que reengancharse en mitad del sonido.
                let amount = max(baseAmount, 0.001, Float(dip) * 0.85)
                let gain = base * Float(1 - 0.35 * dip)
                send(t, gain: gain, filter: (s, amount))
            } else {
                send(t, gain: base * Float(1 - dip), filter: nil)
            }
        }
        // Paso y progreso (se publican una vez por compás).
        let n = plan.scenes.count
        var k = firstStep
        for i in firstStep..<n where now >= bounds[i] { k = i }
        let total = max(1e-6, endBeat - bounds[firstStep])
        progress = max(0, min(1, (now - bounds[firstStep]) / total))
        let bar = Int((now / 4).rounded(.down))
        if k != step || bar != lastBar {
            step = k
            lastBar = bar
            recorder.objectWillChange.send()
        }
        if now >= endBeat && nextSend >= sends.count {
            playing = false
            restore()
            progress = 1
            step = n - 1
            recorder.arrived(at: plan.result.path[n - 1].id)
            trace("scapes", "travesía terminada", ["to": to ?? -1, "beat": now])
            recorder.objectWillChange.send()
        }
    }

    private func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }

    private func send(_ t: Int, gain: Float, filter: (Int, Float)?) {
        if abs(gain - lastGain[t]) > 0.001 {
            lastGain[t] = gain
            session.mixer.send(.setVolume(track: t, gain: gain))
        }
        if let (s, a) = filter, abs(a - lastFilter[t]) > 0.002 {
            lastFilter[t] = a
            session.mixer.send(.setEffectAmount(track: t, slot: s, amount: a))
        }
    }

    /// Lanza (cuantizado) las pistas de `scenes` que no suenan así ya; `tracks`: solo esas.
    private func launch(_ scenes: [Int], tracks only: [Int]?) {
        var entries: [SceneBatch.Entry] = []
        for t in only ?? Array(0..<SessionController.tracks) {
            let sc = scenes[t]
            let slot = SlotID(track: t, scene: max(0, sc))
            if sc >= 0, session.slot(slot).status == .ready, let clip = session.clipBuffer(slot) {
                if session.keepsPlaying(t, sc) { continue }
                entries.append(.init(track: t, slot: sc, clip: clip))
            } else if sc < 0, session.playingSlot[t] != nil || (session.queuedSlot[t] ?? -1) >= 0 {
                entries.append(.init(track: t, slot: -1, clip: nil))
            }
        }
        if !entries.isEmpty { session.mixer.send(.launchScene(SceneBatch(scene: -1, entries: entries))) }
    }

    // MARK: - Lo que viaja

    var remote: RemoteTravel? {
        guard from != nil || to != nil || playing else { return nil }
        var steps: [RemoteTravel.Step] = []
        if let plan {
            steps = zip(plan.result.path, zip(plan.result.scores, plan.scenes)).map { s, x in
                RemoteTravel.Step(scape: s.id >= 0 ? s.id : nil, scenes: x.1, score: x.0,
                                  energy: Int((LandscapeScore.level(s) * 10).rounded()))
            }
        }
        return RemoteTravel(from: from, to: to, bars: bars, intensity: intensity, interp: interp.rawValue, steps: steps,
                            direct: plan.map { $0.result.direct }, barrier: plan.flatMap { $0.result.path.count > 1 ? $0.result.barrier : nil },
                            searching: searching ? true : nil, playing: playing, step: step, progress: progress,
                            fader: morphRun && playing ? (fader ?? 0) : nil, hand: morphRun && faderManual ? true : nil,
                            morph: morphRun && morphFromRed ? true : nil, morphBars: morphBars)
    }
}
