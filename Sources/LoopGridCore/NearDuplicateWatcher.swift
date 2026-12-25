import Foundation

/// Vigila las columnas de la sesión: marca los clips casi iguales a otro de antes en la misma
/// columna y cambia uno por otro distinto del mismo instrumento («Cambiar por uno distinto»).
public final class NearDuplicateWatcher {
    unowned let session: SessionController
    /// Huella por ruta (sale del clip que suena, ya estirado). La ruta sobrevive a ordenar columnas.
    private var prints: [String: LoopPrint] = [:]
    private var measuring: Set<String> = []
    /// [pista][escena]
    public private(set) var marks: [[NearDuplicates.Mark?]] =
        Array(repeating: Array(repeating: nil, count: SessionController.scenes), count: SessionController.tracks)
    /// Lo último que ha pasado al cambiar un clip (se borra solo a los pocos segundos).
    public private(set) var notice: String?
    private var noticeGeneration = 0
    /// Casillas buscando sustituto.
    public private(set) var replacing: Set<SlotID> = []
    /// Para las pruebas: qué se eligió en el último cambio.
    public private(set) var lastReplacement: Replacement?

    public struct Replacement: Sendable {
        public var slot: SlotID
        public var path: String?
        public var before: Double
        public var after: Double?
        public var message: String
    }

    init(session: SessionController) { self.session = session }

    public func mark(_ id: SlotID) -> NearDuplicates.Mark? { marks[id.track][id.scene] }

    func role(track t: Int) -> SampleRole {
        let path = (0..<SessionController.scenes).compactMap { session.slot(SlotID(track: t, scene: $0)).path }.first ?? ""
        return SampleRole.guess(track: session.mix[t].name, path: path)
    }

    func tonal(track t: Int) -> Bool { !role(track: t).percussive }

    // MARK: - Marcas

    /// Mide lo que falte y recalcula las marcas. Barato: se llama al terminar cada tanda de cargas.
    public func refresh() {
        var todo: [(String, ClipBuffer)] = []
        var live = Set<String>()
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes {
                let id = SlotID(track: t, scene: s)
                let info = session.slot(id)
                guard info.status == .ready, let p = info.path else { continue }
                live.insert(p)
                if prints[p] == nil, !measuring.contains(p), let clip = session.clipBuffer(id) { todo.append((p, clip)) }
            }
        }
        prints = prints.filter { live.contains($0.key) }
        let sr = session.mixer.sampleRate
        if todo.isEmpty { recompute(); return }
        if session.synchronous {
            for (p, c) in todo { prints[p] = LoopPrint.make(c, sampleRate: sr) }
            recompute()
            return
        }
        todo.forEach { measuring.insert($0.0) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let done = todo.map { ($0.0, LoopPrint.make($0.1, sampleRate: sr)) }
            DispatchQueue.main.async {
                guard let self else { return }
                for (p, f) in done {
                    self.measuring.remove(p)
                    if let f { self.prints[p] = f }
                }
                self.recompute()
            }
        }
    }

    func columnPrints(_ t: Int) -> [LoopPrint?] {
        (0..<SessionController.scenes).map { s in
            let info = session.slot(SlotID(track: t, scene: s))
            guard info.status == .ready, let p = info.path else { return nil }
            return prints[p]
        }
    }

    private func recompute() {
        var out = marks
        for t in 0..<SessionController.tracks {
            out[t] = NearDuplicates.marks(columnPrints(t), tonal: tonal(track: t))
        }
        guard out != marks else { return }
        marks = out
        let list = (0..<SessionController.tracks).flatMap { t in
            (0..<SessionController.scenes).compactMap { s in out[t][s].map { "\(t),\(s)≈\($0.of) \($0.pct)%" } }
        }
        trace("dupes", "casi iguales", ["marcas": list])
        session.objectWillChange.send()
    }

    private func say(_ text: String?) {
        notice = text
        noticeGeneration += 1
        let g = noticeGeneration
        session.objectWillChange.send()
        guard text != nil, !session.synchronous else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.noticeGeneration == g else { return }
            self.notice = nil
            self.session.objectWillChange.send()
        }
    }

    // MARK: - Cambiar por uno distinto

    struct Candidate {
        var path: String
        var name: String
        /// 0 misma canción, 1 librería.
        var tier: Int
        var from: String
    }

    /// Busca un loop del mismo instrumento (primero de la misma canción, luego de la librería),
    /// compatible en tempo y tonalidad, que se parezca lo menos posible a los demás de la columna,
    /// y lo pone en la casilla. Si no hay, lo dice en `notice`.
    public func replace(_ id: SlotID) {
        let info = session.slot(id)
        guard info.status == .ready, let current = info.path else {
            say("Escena \(id.scene + 1): la casilla está vacía")
            return
        }
        guard !replacing.contains(id) else { return }
        let t = id.track
        let role = role(track: t)
        let tonal = !role.percussive
        let others: [LoopPrint] = (0..<SessionController.scenes).compactMap { s in
            s == id.scene ? nil : columnPrints(t)[s]
        }
        let before = prints[current].map { NearDuplicates.maxSimilarity($0, to: others, tonal: tonal) } ?? 1
        let candidates = self.candidates(for: id, role: role, current: current)
        guard !candidates.isEmpty else {
            let why = role == .otro
                ? "no sé qué instrumento es la pista «\(session.mix[t].name)»"
                : "no hay más loops de \(role.title.lowercased()) en la canción ni en la librería que casen en tempo y tonalidad"
            finishReplace(id, Replacement(slot: id, path: nil, before: before, after: nil, message: "No lo cambio: \(why)."))
            return
        }
        replacing.insert(id)
        say("Buscando uno distinto para la escena \(id.scene + 1)…")
        let sr = session.mixer.sampleRate
        let job: () -> (Candidate, Double)? = {
            var best: (Candidate, Double)?
            var bestTier = Int.max
            for c in candidates {
                // Lo de la canción manda: la librería solo si en la canción no hay nada claramente distinto.
                if let b = best, c.tier > bestTier, b.1 < NearDuplicates.threshold { break }
                guard let buf = try? AudioIO.load(url: URL(fileURLWithPath: c.path), targetRate: sr) else { continue }
                let a = Analyzer.analyze(buf, name: URL(fileURLWithPath: c.path).lastPathComponent)
                guard let p = LoopPrint.make(buf, analysis: a) else { continue }
                let v = NearDuplicates.maxSimilarity(p, to: others, tonal: tonal)
                if best == nil || v < best!.1 - (c.tier > bestTier ? 0.05 : 0) {
                    best = (c, v)
                    bestTier = c.tier
                }
            }
            return best
        }
        let apply: ((Candidate, Double)?) -> Void = { [weak self] best in
            guard let self else { return }
            self.replacing.remove(id)
            // Si mientras tanto cambió la casilla, no se toca.
            guard self.session.slot(id).path == current else { return }
            guard let (c, v) = best else {
                self.finishReplace(id, Replacement(slot: id, path: nil, before: before, after: nil,
                                                   message: "No lo cambio: no he podido leer ninguno de los \(candidates.count) candidatos."))
                return
            }
            guard v < before - 0.02 else {
                self.finishReplace(id, Replacement(slot: id, path: nil, before: before, after: v, message:
                    "No lo cambio: los \(candidates.count) loops de \(role.title.lowercased()) que casan se parecen tanto o más "
                    + "(el menos parecido, \(Int((v * 100).rounded())) %; ahora \(Int((before * 100).rounded())) %)."))
                return
            }
            self.session.load(URL(fileURLWithPath: c.path), into: id, autoPitch: !role.percussive)
            let pct = { (x: Double) in "\(Int((x * 100).rounded())) %" }
            self.finishReplace(id, Replacement(slot: id, path: c.path, before: before, after: v, message:
                "Escena \(id.scene + 1): «\(SlotInfo.displayName(c.name))» \(c.from). Parecido con la columna \(pct(before)) → \(pct(v))."))
        }
        if session.synchronous {
            apply(job())
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                let r = job()
                DispatchQueue.main.async { apply(r) }
            }
        }
    }

    private func finishReplace(_ id: SlotID, _ r: Replacement) {
        lastReplacement = r
        trace("dupes", "cambiar por uno distinto", ["slot": "\(id.track),\(id.scene)", "path": r.path ?? "-",
                                                    "antes": r.before, "despues": r.after ?? -1, "mensaje": r.message])
        say(r.message)
    }

    /// Candidatos en orden: misma canción (por parecido de rasgos, de más distinto a menos) y
    /// luego la librería compatible en tempo y tonalidad. Como mucho 12 + 16, para que sea rápido.
    func candidates(for id: SlotID, role: SampleRole, current: String) -> [Candidate] {
        guard role != .otro else { return [] }
        var inSession = Set<String>()
        var columnFeatures: [SampleFeatures] = []
        let lib = session.suggest.library
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes {
                guard let p = session.slot(SlotID(track: t, scene: s)).path else { continue }
                let n = p.precomposedStringWithCanonicalMapping
                inSession.insert(n)
                if t == id.track, s != id.scene, let f = lib?.entry(n) { columnFeatures.append(f) }
            }
        }
        let currentURL = URL(fileURLWithPath: current)
        let song = lib?.entry(current)?.group ?? SampleIndex.group(currentURL)
        let fm = FileManager.default
        var seen = Set<String>()
        var tier0: [(Double, Candidate)] = []
        var tier1: [(Double, Candidate)] = []
        // Lo más distinto (por rasgos) de la columna primero.
        func spread(_ f: SampleFeatures?) -> Double {
            guard let f, !columnFeatures.isEmpty else { return 0 }
            return -(columnFeatures.map { Similarity.distance($0, f, audioOnly: true) }.min() ?? 0)
        }
        // 1. La misma carpeta (las parrillas de canciones van en <canción>_vN).
        // (En el iPad todo va a una carpeta Samples: ahí manda el índice.)
        let dir = currentURL.deletingLastPathComponent()
        if SampleIndex.songName(currentURL) != nil, let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for u in files where AudioIO.supportedExtensions.contains(u.pathExtension.lowercased()) {
                let p = u.path.precomposedStringWithCanonicalMapping
                guard !inSession.contains(p), SampleRole.guess(track: nil, path: p) == role, SampleIndex.isLocal(p) else { continue }
                seen.insert(p)
                tier0.append((spread(lib?.entry(p)), Candidate(path: p, name: SampleIndex.displayName(u), tier: 0, from: "de la misma canción")))
            }
        }
        // 2. El índice: misma canción (otras versiones) y luego el resto de la librería, compatible.
        let bpm = session.bpm, key = session.key
        for e in lib?.entries ?? [] where e.role == role && e.kind == .loop {
            let p = e.path
            guard !inSession.contains(p), !seen.contains(p), SampleIndex.isLocal(p) else { continue }
            if e.group == song {
                seen.insert(p)
                tier0.append((spread(e), Candidate(path: p, name: e.name, tier: 0, from: "de la misma canción")))
                continue
            }
            if let b = e.bpm {
                let r = Similarity.tempoRelation(bpm, b)
                guard r.stretch > 0.8, r.stretch < 1.25 else { continue }
            }
            if e.tonal, !Similarity.keyRelation(key, e.musicalKey).compatible { continue }
            seen.insert(p)
            tier1.append((spread(e), Candidate(path: p, name: e.name, tier: 1, from: "de la librería («\(e.group)»)")))
        }
        tier0.sort { $0.0 < $1.0 }
        tier1.sort { $0.0 < $1.0 }
        return tier0.prefix(12).map(\.1) + tier1.prefix(16).map(\.1)
    }
}
