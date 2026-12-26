import Combine
import Foundation

/// Platos C y D. Cada uno va de una de dos maneras:
///
/// - **De fondo**: suena por debajo de A y B, con su propio volumen, sin que el crossfader lo toque. Es el
///   tercer plato de ritmo para cuando A y B tienen poco; con `assist` entra y sale él solo, según lleven
///   batería o no las canciones que se oyen.
/// - **En la red**: el crossfader deja de ser una línea entre A y B y pasa a ser una red. Con tres
///   canciones es un triángulo; con cuatro, la cuarta va en el centro: así están unidas todas con todas
///   sin que ningún camino se cruce. En una esquina suena una sola; en una línea, solo sus dos; dentro de
///   un triángulo, las tres.
extension DeckPair {
    public final class Extra {
        public enum Role: String, Codable, CaseIterable, Sendable {
            case background, net
            public var title: String { self == .background ? "De fondo" : "En la red" }
        }
        public let session: SessionController
        public internal(set) var homeKey: MusicalKey
        public internal(set) var role: Role
        /// Volumen del plato cuando va de fondo.
        public internal(set) var levelDb = -3.0
        /// De fondo: que entre solo cuando lo que se oye no lleva batería.
        public internal(set) var assist = false
        /// Pistas calladas por «solo ritmo» (nil: apagado).
        public internal(set) var silenced: Set<Int>?
        public var rhythmOnly: Bool { silenced != nil }
        /// 0...1: por dónde va la entrada o la salida de `assist`.
        public internal(set) var presence = 1.0

        init(session: SessionController, homeKey: MusicalKey, role: Role) {
            self.session = session
            self.homeKey = homeKey
            self.role = role
        }
    }

    public static let letters = ["A", "B", "C", "D"]

    public func extra(_ deck: Int) -> Extra? { (2..<4).contains(deck) ? extras[deck - 2] : nil }

    public func session(_ deck: Int) -> SessionController? {
        switch deck {
        case 0: return a
        case 1: return b
        default: return extra(deck)?.session
        }
    }

    /// Platos con canción, en orden.
    public var loaded: [Int] { (0..<4).filter { session($0) != nil } }

    /// Los que están en la red.
    public var members: [Int] { loaded.filter { extra($0)?.role != .background } }

    /// Hay red: algún plato C o D está en ella (y entonces no manda el crossfader A ↔ B).
    public var netOn: Bool { extras.contains { $0?.role == .net } }

    // MARK: Cargar y quitar

    /// Abre `file` en el plato C (2) o D (3), al tempo y en el tono del A.
    @discardableResult
    public func loadExtra(_ deck: Int, _ file: SessionController.File, role: Extra.Role? = nil, synchronous: Bool = false) -> SessionController {
        precondition((2..<4).contains(deck))
        let home = MusicalKey.parse(file.key) ?? a.key
        var f = file
        f.bpm = a.bpm
        f.key = Self.key(like: home, at: a.key).short
        let e: Extra
        if let old = extras[deck - 2] {
            e = old
            e.homeKey = home
            setRhythmOnly(deck, false)
            e.session.stopAll()
            for t in 0..<SessionController.tracks {
                for sc in 0..<SessionController.scenes where e.session.slot(SlotID(track: t, scene: sc)).status != .empty {
                    e.session.clear(SlotID(track: t, scene: sc))
                }
            }
        } else {
            let m = Mixer(sampleRate: a.mixer.sampleRate, bpm: a.bpm)
            bus.attach(m, deck: deck)
            let s = SessionController(mixer: m, synchronous: synchronous)
            s.useCache = a.useCache
            e = Extra(session: s, homeKey: home, role: .background)
            // El tempo es de todos, como con el B.
            s.$bpm.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak s] _ in
                guard let self, let s, extras[deck - 2]?.session === s, abs(s.bpm - a.bpm) > 0.001 else { return }
                a.setBpm(s.bpm)
            }.store(in: &extraSubscriptions[deck - 2])
        }
        let was = netOn
        if let role { e.role = role }
        e.session.restore(f)
        extras[deck - 2] = e
        startNet(was)
        membersChanged()
        trace("platos", "tema en el plato \(Self.letters[deck])", ["clips": f.slots.count, "role": e.role.rawValue, "key": f.key])
        return e.session
    }

    public func removeExtra(_ deck: Int) {
        guard let e = extra(deck) else { return }
        e.session.stopAll()
        e.session.auto.stop(reason: "plato quitado")
        bus.detach(deck: deck)
        leaving.append(e.session)
        extraSubscriptions[deck - 2] = []
        extras[deck - 2] = nil
        membersChanged()
        if !netOn, b == nil { auto.setOn(false) }
        trace("platos", "plato \(Self.letters[deck]) quitado")
    }

    /// Los platos C y D van siempre en el tono en que suena el A.
    func followKey(_ k: MusicalKey) {
        for e in extras.compactMap({ $0 }) { e.session.setKey(Self.key(like: e.homeKey, at: k)) }
    }

    /// La tonalidad de un tema (mayor o menor, como es él) que cuadra con `k`.
    static func key(like home: MusicalKey, at k: MusicalKey) -> MusicalKey {
        let pc = majorPc(k)
        return MusicalKey(tonic: ((home.mode == .minor ? pc - 3 : pc) % 12 + 12) % 12, mode: home.mode)
    }

    // MARK: De fondo

    public func setRole(_ deck: Int, _ role: Extra.Role) {
        guard let e = extra(deck), e.role != role else { return }
        let was = netOn
        objectWillChange.send()
        e.role = role
        e.presence = 1
        startNet(was)
        membersChanged()
        auto.changedRoute()
        trace("platos", "papel del plato \(Self.letters[deck])", ["role": role.rawValue])
    }

    /// Al estrenar la red, se empieza donde estaba el crossfader: nada cambia de golpe.
    private func startNet(_ was: Bool) {
        if !was, netOn { net = [1 - (b == nil ? 0 : crossfader), b == nil ? 0 : crossfader, 0, 0] }
    }

    public func setLevel(_ deck: Int, db: Double) {
        guard let e = extra(deck) else { return }
        objectWillChange.send()
        e.levelDb = min(6, max(-40, db))
        applyGains()
    }

    public func setAssist(_ deck: Int, _ on: Bool) {
        guard let e = extra(deck), e.assist != on else { return }
        objectWillChange.send()
        e.assist = on
        if !on { e.presence = 1 }
        applyGains()
    }

    /// Pistas de ritmo de un plato: por su nombre o, si no lo dice, por lo que son sus clips.
    static func rhythmTracks(_ s: SessionController) -> [Int] {
        (0..<SessionController.tracks).filter { t in
            let name = s.mix[t].name.folding(options: .diacriticInsensitive, locale: nil).lowercased()
            if ["bater", "drum", "percu", "ritmo", "beat"].contains(where: name.contains) { return true }
            if ["bajo", "bass", "voz", "vocal", "guitar", "tecla", "resto", "pad", "instrumental"].contains(where: name.contains) { return false }
            let roles = (0..<SessionController.scenes).compactMap { s.slot(SlotID(track: t, scene: $0)).homePath.flatMap { s.suggest.features($0)?.role } }
            return !roles.isEmpty && roles.filter(\.percussive).count * 2 > roles.count
        }
    }

    /// Solo ritmo: calla lo que no es batería ni percusión. Al apagarlo, vuelve lo que calló (y nada más).
    @discardableResult
    public func setRhythmOnly(_ deck: Int, _ on: Bool) -> Bool {
        guard let e = extra(deck), e.rhythmOnly != on else { return true }
        let s = e.session
        if on {
            let keep = Self.rhythmTracks(s)
            guard !keep.isEmpty else { return false }
            let quiet = Set((0..<SessionController.tracks).filter { !keep.contains($0) && !s.mix[$0].mute })
            objectWillChange.send()
            quiet.forEach { s.setMute($0, true) }
            e.silenced = quiet
        } else {
            objectWillChange.send()
            e.silenced?.forEach { s.setMute($0, false) }
            e.silenced = nil
        }
        return true
    }

    /// Lanza el siguiente loop de ritmo de ese plato. Devuelve false si no tiene ninguno.
    @discardableResult
    public func nextRhythm(_ deck: Int) -> Bool {
        guard let s = session(deck) else { return false }
        for t in Self.rhythmTracks(s) {
            let ready = (0..<SessionController.scenes).filter { s.slot(SlotID(track: t, scene: $0)).status == .ready }
            guard !ready.isEmpty else { continue }
            let now = s.queuedSlot[t].flatMap { $0 >= 0 ? $0 : nil } ?? s.playingSlot[t]
            let at = now.flatMap { ready.firstIndex(of: $0) }.map { ($0 + 1) % ready.count } ?? 0
            s.launch(SlotID(track: t, scene: ready[at]))
            return true
        }
        return false
    }

    /// Alguna de las canciones que se oyen (sin contar las de fondo) lleva batería.
    var drumsHeard: Bool {
        let g = mix
        return members.contains { d in g[d] > 0.3 && (session(d).map { Self.listen($0).drums } ?? false) }
    }

    /// La entrada y la salida de `assist`: un compás de fundido.
    func tickExtras(now: Double, playing: Bool) {
        guard extras.contains(where: { $0?.role == .background && $0?.assist == true }) else { assistBeat = nil; return }
        let step = min(1, max(0, now - (assistBeat ?? now)) / 4)
        assistBeat = now
        guard playing, step > 0 else { return }
        let goal = drumsHeard ? 0.0 : 1.0
        var moved = false
        for e in extras.compactMap({ $0 }) where e.role == .background && e.assist && e.presence != goal {
            e.presence = goal > e.presence ? min(goal, e.presence + step) : max(goal, e.presence - step)
            moved = true
            if e.presence == goal { objectWillChange.send() }
        }
        if moved { applyGains() }
    }

    // MARK: La red

    /// Dónde está cada plato de la red, en un cuadro de 1 × 1 (la y, hacia abajo).
    public static func layout(_ members: [Int]) -> [Int: SIMD2<Double>] {
        let spots: [SIMD2<Double>]
        switch members.count {
        case 0, 1: spots = [SIMD2(0.5, 0.5)]
        case 2: spots = [SIMD2(0, 0.5), SIMD2(1, 0.5)]
        case 3: spots = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0.5, 1)]
        default: spots = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0.5, 1), SIMD2(0.5, 0.36)]
        }
        return Dictionary(uniqueKeysWithValues: zip(members, spots))
    }

    /// Los caminos: todas con todas.
    public static func edges(_ members: [Int]) -> [(Int, Int)] {
        members.enumerated().flatMap { i, m in members.dropFirst(i + 1).map { (m, $0) } }
    }

    /// Cuánto suena cada plato con el punto en `p`: con imán en las esquinas y en las líneas.
    public static func weights(at p: SIMD2<Double>, members: [Int]) -> [Double] {
        var out = [0.0, 0, 0, 0]
        let spot = layout(members)
        guard members.count > 1 else { out[members.first ?? 0] = 1; return out }
        if members.count == 2 {
            let x = min(1, max(0, p.x))
            (out[members[0]], out[members[1]]) = (1 - x, x)
            return snapped(out)
        }
        // El triángulo que lo contiene (o el que menos lejos queda), en coordenadas baricéntricas.
        let faces: [[Int]] = members.count == 3 ? [members]
            : [[members[0], members[1], members[3]], [members[1], members[2], members[3]], [members[0], members[2], members[3]]]
        var best: (out: Double, w: [Double], f: [Int])?
        for f in faces {
            let a = spot[f[0]]!, b = spot[f[1]]!, c = spot[f[2]]!
            let det = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
            let u = ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / det
            let v = ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / det
            let w = [u, v, 1 - u - v]
            let off = -min(0, w.min()!)
            if best == nil || off < best!.out { best = (off, w, f) }
        }
        for (d, w) in zip(best!.f, best!.w) { out[d] = max(0, w) }
        return snapped(out)
    }

    /// Lo que apenas suena, fuera; y que sumen 1.
    static func snapped(_ w: [Double]) -> [Double] {
        if let i = w.firstIndex(where: { $0 > 0.94 * w.reduce(0, +) }) { return w.indices.map { $0 == i ? 1 : 0 } }
        let kept = w.map { $0 < 0.05 ? 0 : $0 }, sum = kept.reduce(0, +)
        return sum > 0 ? kept.map { $0 / sum } : [1, 0, 0, 0]
    }

    /// Dónde pintar el punto.
    public var netPoint: SIMD2<Double> {
        let spot = Self.layout(members)
        return members.reduce(SIMD2(0, 0)) { $0 + (spot[$1] ?? SIMD2(0.5, 0.5)) * net[$1] }
    }

    /// A mano: manda sobre la que se mueve sola hasta su próximo cambio.
    public func setNet(_ w: [Double]) {
        auto.touched()
        autoNet(w)
    }

    public func setNet(point p: SIMD2<Double>) { setNet(Self.weights(at: p, members: members)) }

    func autoNet(_ w: [Double]) {
        guard w != net else { return }
        net = w
        applyGains()
    }

    static func only(_ d: Int) -> [Double] { (0..<4).map { $0 == d ? 1 : 0 } }

    /// Con el teclado: un paso por el camino hacia la canción siguiente (o la anterior), y así por toda la red.
    public func walkNet(_ step: Double) {
        let m = members
        guard m.count > 1 else { return }
        // En qué camino entre dos seguidas está: «i + fracción».
        var pos = 0.0, best = -1.0
        for i in m.indices {
            let j = (i + 1) % m.count, sum = net[m[i]] + net[m[j]]
            if sum > best + 1e-9 { best = sum; pos = Double(i) + net[m[j]] / max(sum, 1e-9) }
        }
        let n = Double(m.count)
        var p = (((pos + step) * 20).rounded() / 20).truncatingRemainder(dividingBy: n)
        if p < 0 { p += n }
        let i = Int(p) % m.count, f = p - p.rounded(.down)
        var w = [0.0, 0, 0, 0]
        w[m[i]] += 1 - f
        w[m[(i + 1) % m.count]] += f
        setNet(w)
    }

    /// Todas a la vez.
    public func centerNet() {
        let m = members
        setNet((0..<4).map { m.contains($0) ? 1 / Double(max(1, m.count)) : 0 })
    }

    /// Entró o salió una canción, o cambió de papel: el reparto, solo entre las que quedan.
    func membersChanged() {
        let m = members
        var w = (0..<4).map { m.contains($0) ? net[$0] : 0 }
        let sum = w.reduce(0, +)
        w = sum > 0.01 ? w.map { $0 / sum } : Self.only(m.first ?? 0)
        if w != net { net = w }
        applyGains()
    }

    // MARK: Ganancias

    /// Ganancia de cada plato con el crossfader, la red y los fondos como están.
    var mix: DeckBus.Gains { gains(net: net) }

    func gains(net w: [Double]) -> DeckBus.Gains {
        var g = DeckBus.Gains(1, 0, 0, 0)
        if netOn {
            for d in 0..<4 {
                // Potencia constante, o enteras hasta que toca irse (corte).
                g[d] = !members.contains(d) ? 0 : curve == .power ? Float(w[d].squareRoot()) : Float(min(1, w[d] * 2))
            }
        } else if b != nil {
            let x = Self.gains(crossfader, curve: curve)
            (g[0], g[1]) = (x.a, x.b)
        }
        for d in 2..<4 {
            if let e = extra(d), e.role == .background { g[d] = dbToGain(e.levelDb) * Float(sin(e.presence * .pi / 2)) }
        }
        return g
    }

    /// Un corte de la red en ese tiempo exacto.
    func cueNet(_ w: [Double], at beat: Double) { bus.cue(gains(net: w), at: beat) }
}
