import Foundation

/// Auto impro: LoopGrid toca solo una sesión.
///
/// Va por frases de 8 compases. Cada frase tiene una intensidad objetivo (0...1) que sale de
/// una curva intro → subida → pico → break → subida → pico… con algo de azar. La intensidad
/// decide cuántas pistas suenan y qué clips: con poca, pocas pistas y clips poco densos;
/// con mucha, todas y los más densos. Batería y bajo son la base: entran en la subida y salen
/// en el break. A mitad de frase cambia un clip (variación) y, al final de algunas frases,
/// hace un STUTTER, reverse o tape stop en la batería para anunciar el cambio.
///
/// Se le puede guiar en directo (`nudge`, `hold`, `changeNow`, `drop`, `breakdown`) y puntuar
/// lo que suena (`rate`): las estrellas se guardan por clip y por pareja (`ImproMemory`) y
/// pesan al elegir. No junta dos clips con muchos graves (bombo + bajo): cambia uno por otro
/// más ligero de su pista o, si no hay, lo deja fuera esa frase.
/// Todo depende de `seed` y de lo aprendido: misma sesión, misma semilla y mismas estrellas,
/// misma impro.
public final class Improviser {
    public enum Role: String, Codable, Sendable { case drums, bass, voice, melodic }

    public struct Candidate: Codable, Sendable {
        public var track: Int
        public var scene: Int
        public var name: String
        /// 0...1 dentro de su pista: ataques por tiempo relativos a los demás clips de la pista.
        public var density: Double
        /// Clave para lo aprendido (`ImproMemory.key`).
        public var key: String
        /// Parte de la energía por debajo de 200 Hz (la misma medida que la nota de `ImproRender`).
        public var low: Double
        /// Energía media del clip (RMS²), para estimar los graves de la mezcla.
        public var energy: Double
    }

    public enum Section: String, Codable, Sendable { case intro, build, peak, breakdown, outro }

    /// Una decisión, para el informe y para aprender de las estrellas.
    public struct Event: Codable, Sendable {
        public var bar: Int
        public var kind: String
        public var detail: String
        public var section: String
        public var intensity: Double
    }

    /// Compases por frase: 8, y con «Más despacio» 16 o 32 (los cambios llegan la mitad o la cuarta parte de veces).
    public private(set) var barsPerPhrase = 8
    /// PROBAR: solo los clips mejor puntuados, y antes los cambios entre ellos que aún no se han puntuado.
    public private(set) var exploring = false
    private var lastMoves: [(from: String, to: String)] = []
    private var previousMoves: [(from: String, to: String)] = []
    public private(set) var section = Section.intro
    public private(set) var intensity = 0.25
    public private(set) var events: [Event] = []
    /// Lo que suena ahora: escena por pista (nil = callada).
    public private(set) var active: [Int?]
    /// Frases empezadas (0 = la primera) y compás en que suena la actual.
    public private(set) var phrase = -1
    public private(set) var phraseBar = 0
    /// Sección de la primera frase. Si AUTO entra con música sonando, no empieza en intro.
    public var firstSection = Section.intro
    /// Estrellas aprendidas (las de antes y las de esta impro).
    public private(set) var memory: ImproMemory
    /// Pistas en manos de quien toca: AUTO no las toca hasta este compás (ver `takeOver`).
    public private(set) var lockedUntil = [Int](repeating: 0, count: SessionController.tracks)
    /// No juntar dos clips con muchos graves.
    public var avoidLowClash = true
    /// Un clip con más de esta parte de su energía por debajo de 200 Hz es "grave".
    public var heavyLow = 0.55
    /// Mezcla con más graves que esto (estimado): se quita o cambia un clip grave.
    public var maxMixLow = 0.6
    /// La próxima frase repite la combinación actual.
    public private(set) var holdNext = false
    /// Compás del último `tick`.
    public private(set) var currentBar = 0
    /// Lo que sonaba antes del último cambio y el compás en que entra el cambio: las estrellas
    /// puestas antes de ese compás son para lo de antes.
    private var previous: [Int?] = []
    private var changeBar = 0

    private let session: SessionController
    private var rng: UInt64
    private var roles: [Role] = []
    private var candidates: [[Candidate]] = []
    private var plan: [Section] = []
    private var forceChange = false
    private var bias = 0.0
    private var performing: SlotID?
    /// Master de la sesión al empezar: con más pistas sonando, se baja desde aquí. Si quien toca
    /// mueve el master, su valor pasa a ser la base.
    private var baseMasterDb: Double
    private var lastMasterSet: Double?
    /// Graves medidos de cada clip (por `ClipBuffer.id`): no se vuelven a medir.
    private var lowCache: [Int: (low: Double, energy: Double)] = [:]

    public init(session: SessionController, seed: UInt64, memory: ImproMemory = ImproMemory()) {
        self.session = session
        self.memory = memory
        rng = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        active = [Int?](repeating: nil, count: SessionController.tracks)
        baseMasterDb = session.masterDb
        scan()
    }

    // MARK: - Lo que hay en la sesión

    /// Papel de cada pista (por su nombre o por sus clips) y clips listos con su densidad relativa.
    public func scan() {
        roles = (0..<SessionController.tracks).map { t in
            let name = session.mix[t].name.lowercased()
            if ["bater", "drum", "perc", "kick", "top"].contains(where: name.contains) { return .drums }
            if ["bajo", "bass", "sub"].contains(where: name.contains) { return .bass }
            if ["voz", "voc", "voice", "vox"].contains(where: name.contains) { return .voice }
            let percussive = (0..<SessionController.scenes).compactMap { session.slot(SlotID(track: t, scene: $0)).analysis }
                .filter { $0.percussiveByName }.count
            return percussive >= 2 ? .drums : .melodic
        }
        let pass = session.filterPass()
        candidates = (0..<SessionController.tracks).map { t in
            let ready = (0..<SessionController.scenes).compactMap { s -> (Int, SlotInfo, Double)? in
                let info = session.slot(SlotID(track: t, scene: s))
                guard info.status == .ready, info.plan?.kind == .loop, pass?.contains(SlotID(track: t, scene: s)) ?? true else { return nil }
                return (s, info, info.analysis?.onsetsPerBeat ?? 1)
            }
            let sorted = ready.map(\.2).sorted()
            return ready.map { s, info, d in
                let rank = sorted.count > 1 ? Double(sorted.firstIndex(of: d) ?? 0) / Double(sorted.count - 1) : 0.5
                let lows = measureLow(SlotID(track: t, scene: s))
                return Candidate(track: t, scene: s, name: SlotInfo.displayName(info.name), density: rank,
                                 key: ImproMemory.key(info.name), low: lows.low, energy: lows.energy)
            }
        }
    }

    public var tracksWithClips: [Int] { (0..<SessionController.tracks).filter { !candidates[$0].isEmpty } }
    public var allCandidates: [[Candidate]] { candidates }
    public func role(_ t: Int) -> Role { roles[t] }

    /// Graves del clip tal como suena (ya estirado): filtro de un polo a 200 Hz, como la nota.
    private func measureLow(_ id: SlotID) -> (low: Double, energy: Double) {
        guard let clip = session.clipBuffer(id) else { return (0, 0) }
        if let v = lowCache[clip.id] { return v }
        let a = Float(1 - exp(-2 * Double.pi * 200 / session.mixer.sampleRate))
        var lp: Float = 0, sum = 0.0, low = 0.0
        for i in 0..<clip.frames {
            let m = (clip.left[i] + clip.right[i]) / 2
            lp += a * (m - lp)
            sum += Double(m * m)
            low += Double(lp * lp)
        }
        let v = (low: sum > 1e-12 ? min(1, low / sum) : 0, energy: sum / Double(max(1, clip.frames)))
        lowCache[clip.id] = v
        return v
    }

    // MARK: - Mando en directo

    /// Más (+1) o menos (-1) intensidad para las próximas frases.
    public func nudge(_ direction: Int) {
        bias = max(-0.5, min(0.5, bias + 0.15 * Double(direction)))
        log("mando", direction > 0 ? "+ intensidad" : "- intensidad")
    }

    /// Más despacio: frases de 8 → 16 → 32 compases, y otra vez 8.
    public func slower() { setPace(barsPerPhrase >= 32 ? 8 : barsPerPhrase * 2) }

    public func setPace(_ bars: Int) {
        guard [8, 16, 32].contains(bars), bars != barsPerPhrase else { return }
        barsPerPhrase = bars
        log("mando", "frases de \(bars) compases")
    }

    public func setExploring(_ on: Bool) {
        guard on != exploring else { return }
        exploring = on
        log("mando", on ? "probar transiciones" : "probar no")
    }

    /// Cuánto se ha empujado la intensidad (-0,5...0,5).
    public var intensityBias: Double { bias }

    /// La próxima frase repite la combinación actual (otra pulsación lo deshace).
    public func hold() { holdNext.toggle(); log("mando", holdNext ? "quieto" : "quieto no") }

    /// Cambia en el próximo compás, sin esperar al final de la frase.
    public func changeNow() { forceChange = true; log("mando", "cambia ya") }

    /// Todo a la vez en el próximo compás.
    public func drop() { plan.insert(.peak, at: 0); forceChange = true; bias = max(bias, 0.2); log("mando", "drop") }

    /// Se queda la base en el próximo compás.
    public func breakdown() { plan.insert(.breakdown, at: 0); forceChange = true; log("mando", "break") }

    /// Estrellas (1-5) para lo que suena: cada clip y cada pareja ganan o pierden peso.
    /// Devuelve las claves puntuadas.
    @discardableResult
    public func rate(_ stars: Int) -> [String] {
        let keys = soundingKeys()
        memory.rate(stars, keys: keys)
        memory.rate(stars, moves: currentBar < changeBar ? previousMoves : lastMoves)
        let names = sounding.enumerated().compactMap { t, s in s.map { s in candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)" } }
        log("estrellas", "\(stars)★ " + names.joined(separator: " + "))
        return keys
    }

    /// Claves de lo que suena, en orden de pista.
    public func soundingKeys() -> [String] {
        sounding.enumerated().compactMap { t, s in s.flatMap { s in candidates[t].first { $0.scene == s }?.key } }
    }

    /// Lo que se oye ahora: `active` es lo pedido, que entra en el compás del cambio.
    public var sounding: [Int?] { currentBar < changeBar && !previous.isEmpty ? previous : active }

    /// quien toca lanzó (o paró, con `scene` nil) un clip a mano en el tiempo `beat`: esa pista
    /// queda en sus manos hasta el final de la frase (o de la siguiente, si quedaban menos de
    /// 4 compases). Luego AUTO la vuelve a llevar, partiendo de lo que suene.
    public func takeOver(track t: Int, scene: Int?, beat: Int) {
        let bar = max(0, beat) / 4
        var end = (bar / barsPerPhrase + 1) * barsPerPhrase
        if end - bar < barsPerPhrase / 2 { end += barsPerPhrase }
        lockedUntil[t] = end
        active[t] = scene
        if performing?.track == t { performing = nil }
        log("a mano", "\(session.mix[t].name): \(scene.map { s in candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)" } ?? "parada") hasta el compás \(end + 1)", bar: bar)
    }

    public func isLocked(_ t: Int, bar: Int) -> Bool { lockedUntil[t] > bar }

    /// Lo que ya suena al encender AUTO (y por dónde empezar la primera frase).
    public func adopt(_ playing: [Int?]) {
        active = playing
        let n = playing.compactMap { $0 }.count, total = max(1, tracksWithClips.count)
        let f = Double(n) / Double(total)
        firstSection = f >= 0.6 ? .peak : (f >= 0.3 ? .build : .intro)
    }

    /// Una pista se reordenó (orden por densidad): las escenas cambian de número.
    public func resync(_ playing: [Int?]) {
        scan()
        active = playing
    }

    /// Al apagar AUTO: suelta el efecto de anuncio y devuelve el master a su sitio. Lo que suena sigue.
    public func release() {
        if let id = performing { session.stutter(id, on: false); performing = nil }
        if let last = lastMasterSet, abs(session.masterDb - last) < 0.05 { session.setMaster(db: baseMasterDb) }
        lastMasterSet = nil
    }

    // MARK: - El reloj

    /// Llamar una vez por tiempo, justo después de que empiece (`beat` entero desde el principio).
    /// Las órdenes salen ahora y el mezclador las cuadra al compás siguiente.
    public func tick(beat: Int) {
        let bar = beat / 4, inBar = beat % 4
        let inPhrase = bar % barsPerPhrase
        currentBar = bar
        // Fin de frase: efecto de anuncio en el último tiempo, y se suelta al empezar la siguiente.
        if inBar == 0, let id = performing {
            session.stutter(id, on: false)
            performing = nil
        }
        if inBar == 3, inPhrase == barsPerPhrase - 1 || forceChange { announce(bar: bar) }
        guard inBar == 0 else { return }
        if bar == 0 { startPhrase(bar: 0); return }
        if forceChange {
            forceChange = false
            startPhrase(bar: bar)
        } else if inPhrase == barsPerPhrase - 1 {
            startPhrase(bar: bar + 1)
        } else if inPhrase == barsPerPhrase / 2 - 1 {
            vary(bar: bar + 1)
        }
    }

    // MARK: - Frases

    private func nextSection() -> Section {
        if plan.isEmpty {
            // Arco de unas 8 frases (64 compases, ~2 min a 120 BPM); luego otro, distinto.
            plan = [.build, .peak, .peak, .breakdown, .build, .peak, .breakdown]
            if random() < 0.4 { plan.insert(.build, at: 4) }
            if random() < 0.3 { plan.append(.outro) }
        }
        return plan.removeFirst()
    }

    private func startPhrase(bar: Int) {
        phrase += 1
        phraseBar = bar
        // Clips que acaban de cargar o que se han movido.
        if phrase > 0 { scan() }
        if holdNext {
            holdNext = false
            log("frase", "se repite", bar: bar)
            return
        }
        section = phrase == 0 ? firstSection : nextSection()
        let base: Double
        switch section {
        case .intro: base = 0.2
        case .build: base = 0.5
        case .peak: base = 0.92
        case .breakdown: base = 0.35
        case .outro: base = 0.25
        }
        intensity = max(0.05, min(1, base + bias + (random() - 0.5) * 0.15))
        var target = chooseSet(bar: bar)
        let fixed = fixLows(&target, bar: bar)
        apply(target: target, bar: bar, kind: "frase", note: fixed)
    }

    /// Variación a mitad de frase: otro clip en una pista que ya suena.
    private func vary(bar: Int) {
        let playing = active.enumerated().compactMap { t, s in s == nil ? nil : t }
            .filter { candidates[$0].count > 1 && !isLocked($0, bar: bar) }
        guard !playing.isEmpty, exploring || random() < 0.7 else { return }
        let t = playing[Int(random() * Double(playing.count)) % playing.count]
        var target = active
        target[t] = pick(t, avoid: active[t], with: keys(of: target, except: t))
        let fixed = fixLows(&target, bar: bar)
        apply(target: target, bar: bar, kind: "variación", note: fixed)
    }

    /// Cuántas pistas y cuáles: la intensidad manda; la base entra en la subida y sale en el break.
    /// Las pistas en manos de quien toca siguen como están y cuentan como sonando.
    private func chooseSet(bar: Int) -> [Int?] {
        let locked = (0..<SessionController.tracks).filter { isLocked($0, bar: bar) }
        let tracks = tracksWithClips.filter { !locked.contains($0) }
        var target = [Int?](repeating: nil, count: SessionController.tracks)
        for t in locked { target[t] = active[t] }
        guard !tracks.isEmpty else { return target }
        let all = tracksWithClips.count
        let busy = locked.filter { active[$0] != nil }.count
        let n = max(0, min(tracks.count, Int((1 + intensity * Double(max(0, all - 1))).rounded()) - busy))
        func priority(_ t: Int) -> Double {
            let r = roles[t]
            var p = random() * 0.6
            switch section {
            case .intro, .outro: p += r == .drums ? -1 : (r == .bass ? -0.5 : 0.5)
            case .breakdown: p += r == .drums ? -0.8 : (r == .voice ? 0.6 : 0.3)
            case .build: p += r == .drums || r == .bass ? 0.8 : 0
            case .peak: p += r == .drums || r == .bass ? 1 : 0.2
            }
            if active[t] != nil { p += 0.25 } // continuidad
            return p
        }
        // La prioridad lleva azar: se calcula una vez por pista, en orden, para que se repita igual.
        let p = Dictionary(uniqueKeysWithValues: tracks.map { ($0, priority($0)) })
        let chosen = tracks.sorted { p[$0]! > p[$1]! }.prefix(n).sorted()
        var toPick: [Int] = []
        for t in chosen {
            // Si ya suena y encaja con la intensidad, se queda (no todo cambia a la vez); lo que
            // tiene pocas estrellas se queda menos.
            if let s = active[t], let c = candidates[t].first(where: { $0.scene == s }),
               abs(c.density - intensity) < 0.35, random() < min(0.9, 0.6 * memory.clipWeight(c.key)) {
                target[t] = s
            } else {
                toPick.append(t)
            }
        }
        for t in toPick { target[t] = pick(t, avoid: active[t], with: keys(of: target, except: t)) }
        return target
    }

    /// El clip de la pista cuya densidad se parece más a la intensidad, con azar y con lo
    /// aprendido: estrellas del clip y de cada pareja con lo que ya va a sonar.
    private func pick(_ t: Int, avoid: Int?, with others: [String], among: [Candidate]? = nil) -> Int? {
        var pool = among ?? candidates[t]
        let from = candidate(t, avoid ?? active[t])?.key
        if exploring {
            // Con dos o más bien puntuados en la pista, solo esos (lo que suena cuenta como salida, no como destino).
            let top = pool.filter { memory.isTop($0.key) }
            if top.contains(where: { $0.scene != avoid }) { pool = top }
        }
        let options = pool.filter { $0.scene != avoid || pool.count == 1 }
        guard !options.isEmpty else { return nil }
        let scored = options.map { c -> (Int, Double) in
            let fit = 1 - abs(c.density - intensity)
            var w = memory.clipWeight(c.key)
            for o in others { w *= memory.pairWeight(c.key, o) }
            if let from, from != c.key {
                w *= memory.moveWeight(from, c.key)
                if exploring, !memory.tried(from, c.key) { w *= 2 }
            }
            return (c.scene, (0.3 + fit) * w * (0.6 + 0.8 * random()))
        }
        return scored.max { $0.1 < $1.1 }?.0
    }

    private func keys(of target: [Int?], except: Int) -> [String] {
        target.enumerated().compactMap { t, s in
            guard t != except, let s else { return nil }
            return candidates[t].first { $0.scene == s }?.key
        }
    }

    private func candidate(_ t: Int, _ s: Int?) -> Candidate? {
        guard let s else { return nil }
        return candidates[t].first { $0.scene == s }
    }

    /// Ganancia de la pista tal como se oye (fader, mute y solo), al cuadrado.
    private func audibleGain(_ t: Int) -> Double {
        let m = session.mix[t]
        let anySolo = session.mix.contains { $0.solo }
        if m.mute || (anySolo && !m.solo) { return 0 }
        let g = pow(10, m.volumeDb / 20)
        return g * g
    }

    /// Parte de graves estimada de la mezcla: suma de la energía grave de cada clip sobre la total.
    public func mixLow(_ target: [Int?]) -> Double {
        var low = 0.0, all = 0.0
        for t in 0..<target.count {
            guard let c = candidate(t, target[t]) else { continue }
            let e = c.energy * audibleGain(t)
            low += c.low * e
            all += e
        }
        return all > 0 ? low / all : 0
    }

    /// No juntar dos clips con muchos graves (el bombo de un loop de batería con el bajo): si la
    /// mezcla pasa de `maxMixLow`, el clip grave que sobra se cambia por el más ligero de su pista
    /// que no sea grave; si no hay, se queda fuera. Se respeta antes el bajo y lo que está en manos
    /// de quien toca. Devuelve qué hizo, para el registro.
    private func fixLows(_ target: inout [Int?], bar: Int) -> String? {
        guard avoidLowClash else { return nil }
        var notes: [String] = []
        for _ in 0..<SessionController.tracks {
            let heavy = (0..<target.count).filter { (candidate($0, target[$0])?.low ?? 0) >= heavyLow && audibleGain($0) > 0 }
            guard heavy.count >= 2, mixLow(target) > maxMixLow else { break }
            // Se queda el que más importa: en manos de quien toca, luego el bajo, luego el que más graves aporta.
            func importance(_ t: Int) -> (Int, Double) {
                let c = candidate(t, target[t])!
                return ((isLocked(t, bar: bar) ? 2 : 0) + (roles[t] == .bass ? 1 : 0), c.low * c.energy * audibleGain(t))
            }
            let keep = heavy.max { importance($0) < importance($1) }!
            let movable = heavy.filter { $0 != keep && !isLocked($0, bar: bar) }
            guard let t = movable.max(by: { candidate($0, target[$0])!.low < candidate($1, target[$1])!.low }) else { break }
            let lighter = candidates[t].filter { $0.low < heavyLow }
            if lighter.isEmpty {
                target[t] = nil
                notes.append("fuera \(session.mix[t].name) (graves)")
            } else {
                target[t] = pick(t, avoid: nil, with: keys(of: target, except: t), among: lighter)
                notes.append("\(session.mix[t].name) más ligero (graves)")
            }
        }
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
    }

    private func apply(target: [Int?], bar: Int, kind: String, note: String? = nil) {
        var changes: [String] = []
        previous = active
        previousMoves = lastMoves
        lastMoves = []
        changeBar = bar
        for t in 0..<SessionController.tracks where target[t] != active[t] && !isLocked(t, bar: bar) {
            if let s = target[t] {
                if let a = candidate(t, active[t]), let b = candidate(t, s) { lastMoves.append((a.key, b.key)) }
                session.launch(SlotID(track: t, scene: s))
                changes.append("+\(session.mix[t].name): \(candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)")")
            } else {
                session.stopTrack(t)
                changes.append("−\(session.mix[t].name)")
            }
            active[t] = target[t]
        }
        // Si quien toca movió el master, su valor es la nueva base.
        if let last = lastMasterSet, abs(session.masterDb - last) > 0.05 {
            baseMasterDb = session.masterDb + (baseMasterDb - last)
        }
        // Margen: n pistas sin relación suman 10·log10(n) dB; a partir de 2, se baja el master eso.
        let n = Double(active.compactMap { $0 }.count)
        let db = baseMasterDb - max(0, 10 * log10(n / 2))
        session.setMaster(db: db)
        lastMasterSet = session.masterDb
        var detail = changes.isEmpty ? "sin cambios" : changes.joined(separator: ", ")
        if let note { detail += " [\(note)]" }
        log(kind, detail, bar: bar)
    }

    /// Último tiempo antes del cambio: stutter, reverse o tape stop en la batería (o en lo que suene).
    private func announce(bar: Int) {
        guard performing == nil, random() < 0.55 else { return }
        let drums = active.enumerated().compactMap { t, s in s == nil || isLocked(t, bar: bar) ? nil : t }
            .sorted { roles[$0] == .drums && roles[$1] != .drums }
        guard let t = drums.first, let s = active[t] else { return }
        let next = plan.first ?? .build
        let mode: PerformMode = next == .breakdown ? .tapeStop : (random() < 0.6 ? .stutter : .reverse)
        session.setPerformMode(mode)
        session.setStutterDivision(mode == .tapeStop ? 0.25 : (random() < 0.5 ? 0.25 : 0.125))
        let id = SlotID(track: t, scene: s)
        session.stutter(id, on: true)
        performing = id
        log("efecto", "\(mode) en \(session.mix[t].name)", bar: bar)
    }

    // MARK: - Utilidades

    public func clipName(_ t: Int) -> String {
        guard let s = active[t] else { return "" }
        return candidates[t].first { $0.scene == s }?.name ?? "\(s + 1)"
    }

    private func log(_ kind: String, _ detail: String, bar: Int? = nil) {
        events.append(Event(bar: bar ?? -1, kind: kind, detail: detail, section: section.rawValue,
                            intensity: (intensity * 100).rounded() / 100))
        trace("impro", kind, ["bar": bar ?? -1, "detail": detail, "section": section.rawValue, "intensity": intensity])
    }

    /// 0..<1, xorshift: rápido y repetible con la misma semilla.
    private func random() -> Double {
        rng ^= rng << 13
        rng ^= rng >> 7
        rng ^= rng << 17
        return Double(rng >> 11) / Double(1 << 53)
    }
}
