import Combine
import Foundation

/// El crossfader A ↔ B que se mueve solo, al compás. Cinco maneras: vaivén, por turnos, al azar,
/// cortes y «Que escuche», que decide según lo que suena en cada canción (reglas: graves, batería,
/// tono y energía; no es un modelo de IA).
///
/// Vive en `DeckPair` y va con su `pump()`. Lo que se mueva a mano manda hasta el siguiente grupo de
/// compases. Los cortes no salen de aquí a ojo: se le mandan al audio con su tiempo (`DeckBus`) y
/// caen en la muestra del golpe.
public final class AutoFader: ObservableObject {
    public enum Mode: String, CaseIterable, Sendable {
        case wave, turns, random, cuts, listen
        public var title: String {
            switch self {
            case .wave: return "Vaivén"
            case .turns: return "Por turnos"
            case .random: return "Al azar"
            case .cuts: return "Cortes"
            case .listen: return "Que escuche"
            }
        }
        public var help: String {
            switch self {
            case .wave: return "Vaivén: va despacio de una canción a la otra y vuelve, sin parar."
            case .turns: return "Por turnos: suena una canción entera y, en el último compás, pasa a la otra."
            case .random: return "Al azar: cada pocos compases va a un punto cualquiera, unas veces rápido y otras lento."
            case .cuts: return "Cortes: salta de golpe entre las dos, al ritmo, como un DJ. El dibujo de los saltos cambia solo."
            case .listen: return "Que escuche: mira qué suena en cada canción y decide. Si las dos llevan graves, las turna; si una no tiene batería, las junta."
            }
        }
    }

    /// Lo que suena en una canción, para decidir.
    public struct Side: Equatable, Sendable {
        public var tracks = 0
        /// Clips con muchos graves (bajo, bombo).
        public var bass = false
        public var drums = false
        /// Energía: cada clip, 1 más su densidad en escala log.
        public var energy = 0.0
        public init(tracks: Int = 0, bass: Bool = false, drums: Bool = false, energy: Double = 0) {
            self.tracks = tracks
            self.bass = bass
            self.drums = drums
            self.energy = energy
        }
    }

    public static let barChoices = [1, 2, 4, 8, 16]

    @Published public private(set) var on = false
    @Published public private(set) var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "autoFaderMode") ?? "") ?? .listen
    /// Cada cuántos compases decide.
    @Published public private(set) var bars = barChoices.first { $0 == UserDefaults.standard.integer(forKey: "autoFaderBars") } ?? 4
    /// Qué está haciendo, en una frase.
    @Published public private(set) var why = ""

    /// 0..<1. Las pruebas ponen uno fijo.
    public var random: () -> Double = { Double.random(in: 0..<1) }
    /// Las pruebas no tocan los ajustes.
    public var remember = true

    private unowned let pair: DeckPair
    /// Un movimiento: de `from` a `to` entre dos tiempos.
    private struct Move { var start, end, from, to: Double }
    private var move: Move?
    private var next: Double?
    private var last = 0.0
    /// El último lado al que fue (0 A, 1 B).
    private var side = 0.0
    private var pattern: [Double] = []
    private var cued = -1.0
    /// En la red: el movimiento es de un reparto a otro, y se recuerda cuánto hace que se pasó por cada canción.
    private struct NetMove { var start, end: Double; var from, to: [Double] }
    private var netMove: NetMove?
    private var netPattern: [Int] = []
    private var visited = [0.0, 0, 0, 0]

    init(pair: DeckPair) { self.pair = pair }

    // MARK: Mandos

    public func setOn(_ v: Bool) {
        guard v != on else { return }
        on = v
        restart()
        trace("platos", "crossfader solo", ["on": v, "mode": mode.rawValue, "bars": bars])
    }

    public func setMode(_ m: Mode) {
        mode = m
        if remember { UserDefaults.standard.set(m.rawValue, forKey: "autoFaderMode") }
        restart()
    }

    public func setBars(_ b: Int) {
        bars = b
        if remember { UserDefaults.standard.set(b, forKey: "autoFaderBars") }
        restart()
    }

    private func restart() {
        move = nil
        next = nil
        cued = -1
        pattern = []
        netMove = nil
        netPattern = []
        visited = [0, 0, 0, 0]
        pair.bus.cancelCue()
        why = on ? "empieza en el próximo compás" : ""
    }

    /// Se pasó de crossfader a red, o al revés.
    func changedRoute() { if on { restart() } }

    /// Movido a mano: se queda ahí hasta que toque decidir otra vez.
    func touched() {
        guard on else { return }
        move = nil
        pattern = []
        netMove = nil
        netPattern = []
        pair.bus.cancelCue()
        let p = Double(bars * 4)
        next = ((last / p).rounded(.down) + 1) * p
        why = "a mano hasta el próximo cambio"
    }

    // MARK: Marcha

    func tick(now: Double, playing: Bool) {
        guard on, pair.b != nil || pair.netOn else { return }
        guard playing else {
            if next != nil { restart() }
            last = 0
            return
        }
        // El transporte volvió a empezar.
        if now < last - 1 { restart() }
        last = now
        let p = Double(bars * 4)
        guard let n = next else {
            // Entra en un compás.
            next = now < 0.25 ? 0 : (now / 4).rounded(.up) * 4
            return tickPlan(now, p)
        }
        // Un cuelgue de la pantalla: a lo que toque ahora.
        if now > n + p { next = (now / 4).rounded(.up) * 4 }
        tickPlan(now, p)
    }

    private func tickPlan(_ now: Double, _ p: Double) {
        if pair.netOn { return tickNet(now, p) }
        if mode == .cuts { return tickCuts(now, p) }
        if let n = next, now >= n {
            plan(at: n, period: p)
            // A la rejilla de grupos, aunque se empezara a mitad de uno.
            next = ((n / p).rounded(.down) + 1) * p
        }
        guard let m = move, now >= m.start else { return }
        let k = m.end > m.start ? min(1, (now - m.start) / (m.end - m.start)) : 1
        pair.autoSet(m.from + (m.to - m.from) * (0.5 - 0.5 * cos(k * .pi)))
        if k >= 1 { move = nil }
    }

    private func plan(at n: Double, period p: Double) {
        let x = pair.crossfader
        let end = ((n / p).rounded(.down) + 1) * p
        func go(_ to: Double, _ start: Double, _ stop: Double) {
            move = Move(start: start, end: stop, from: x, to: to)
            if to != 0.5 { side = to }
        }
        let other = x < 0.5 ? 1.0 : x > 0.5 ? 0.0 : 1 - side
        switch mode {
        case .wave:
            go(other, n, end)
            why = other == 1 ? "va hacia B" : "va hacia A"
        case .turns:
            // Primero, entero a un lado; después, el cambio en el último compás del grupo.
            if x > 0.001, x < 0.999 {
                go(x < 0.5 ? 0 : 1, n, min(end, n + 4))
                why = "coge sitio en \(x < 0.5 ? "A" : "B")"
            } else {
                go(other, max(n, end - min(4, p / 2)), end)
                why = "suena \(other == 1 ? "A" : "B"); luego, \(other == 1 ? "B" : "A")"
            }
        case .random:
            let spots = [0, 0.25, 0.5, 0.75, 1].filter { abs($0 - x) > 0.1 }
            let to = spots[min(spots.count - 1, Int(random() * Double(spots.count)))]
            let lengths = [1, 4, p / 2, p].map { min($0, end - n) }
            let len = lengths[min(3, Int(random() * 4))]
            go(to, n, n + len)
            why = "va a \(Self.spot(to)) en \(len < 4 ? "un golpe" : len == 4 ? "1 compás" : "\(Int(len / 4)) compases")"
        case .listen:
            let d = Self.decide(a: pair.listenA(), b: pair.listenB(), at: x, side: side, sameKey: pair.keysMatch)
            go(d.to, n, min(end, n + max(4, p / 2)))
            why = d.why
        case .cuts: break
        }
    }

    private static func spot(_ x: Double) -> String {
        x <= 0.01 ? "A" : x >= 0.99 ? "B" : x == 0.5 ? "el centro" : x < 0.5 ? "casi A" : "casi B"
    }

    /// Un dibujo de 8 golpes que se repite; cambia cada `bars` compases. El siguiente corte se manda
    /// al audio medio tiempo antes, con su tiempo exacto.
    private func tickCuts(_ now: Double, _ p: Double) {
        guard let n = next else { return }
        let ahead = (now + 0.5).rounded(.down)
        guard ahead >= n else { return }
        if ahead > cued {
            cued = ahead
            let at = Int(ahead) % 8
            if pattern.isEmpty || ahead.truncatingRemainder(dividingBy: p) == 0 { pattern = newPattern() }
            let to = pattern[at]
            pair.cue(to, at: ahead)
            move = Move(start: ahead, end: ahead, from: to, to: to)
            why = "cortes: " + pattern.map { $0 == 0 ? "A" : "B" }.joined()
        }
        if let m = move, now >= m.start {
            pair.autoSet(m.to)
            side = m.to
            move = nil
        }
        // Lo de después de tocar a mano: `next` ya pasó, que no vuelva a frenar.
        if now >= n { next = now }
    }

    private func newPattern() -> [Double] {
        // Empieza en una canción, con uno a cuatro golpes de la otra en la segunda mitad de cada grupo de 4.
        let base = random() < 0.5 ? 0.0 : 1.0
        var out = Array(repeating: base, count: 8)
        for i in [2, 3, 5, 6, 7] where random() < 0.5 { out[i] = 1 - base }
        if !out.contains(1 - base) { out[7] = 1 - base }
        return out
    }

    // MARK: La red

    private func tickNet(_ now: Double, _ p: Double) {
        guard pair.members.count > 1 else { why = "en la red solo hay una canción"; return }
        if mode == .cuts { return tickNetCuts(now, p) }
        if let n = next, now >= n {
            planNet(at: n, period: p)
            next = ((n / p).rounded(.down) + 1) * p
        }
        guard let m = netMove, now >= m.start else { return }
        let k = m.end > m.start ? min(1, (now - m.start) / (m.end - m.start)) : 1
        let s = 0.5 - 0.5 * cos(k * .pi)
        pair.autoNet(k >= 1 ? m.to : zip(m.from, m.to).map { $0 + ($1 - $0) * s })
        if k >= 1 { netMove = nil }
    }

    private func planNet(at n: Double, period p: Double) {
        let m = pair.members, w = pair.net, L = DeckPair.letters
        let end = ((n / p).rounded(.down) + 1) * p
        // La que más suena ahora.
        let here = m.max { w[$0] < w[$1] } ?? m[0]
        visited[here] = n + 1
        func go(_ to: [Double], _ start: Double, _ stop: Double) { netMove = NetMove(start: start, end: stop, from: w, to: to) }
        func pick(_ list: [Int]) -> Int { list[min(list.count - 1, Int(random() * Double(list.count)))] }
        let after = m[((m.firstIndex(of: here) ?? 0) + 1) % m.count]
        let alone = w[here] > 0.999
        switch mode {
        case .wave:
            go(DeckPair.only(after), n, end)
            why = "va hacia \(L[after])"
        case .turns:
            if alone {
                go(DeckPair.only(after), max(n, end - min(4, p / 2)), end)
                why = "suena \(L[here]); luego, \(L[after])"
            } else {
                go(DeckPair.only(here), n, min(end, n + 4))
                why = "coge sitio en \(L[here])"
            }
        case .random:
            // A una canción o, una de cada tres veces, a mitad de camino entre dos.
            let to = pick(m.filter { $0 != here })
            let half = random() < 0.34
            let len = min([1, 4, p / 2, p][min(3, Int(random() * 4))], end - n)
            go(half ? (0..<4).map { $0 == here || $0 == to ? 0.5 : 0 } : DeckPair.only(to), n, n + len)
            why = half ? "entre \(L[here]) y \(L[to])" : "va a \(L[to])"
        case .listen:
            let side = { (d: Int) in self.pair.session(d).map(DeckPair.listen) ?? Side() }
            // Con quién: con la que ya va a medias; si no, la que hace más que no suena, entre las que tienen algo puesto.
            let partner = m.filter { $0 != here && w[$0] > 0.2 }.max { w[$0] < w[$1] }
            let others = m.filter { $0 != here && side($0).tracks > 0 }
            guard let to = partner ?? others.min(by: { visited[$0] < visited[$1] }) else {
                go(DeckPair.only(here), n, min(end, n + 4))
                why = "en las demás no suena nada: \(L[here])"
                return
            }
            let same = DeckPair.majorPc(pair.session(here)!.key) == DeckPair.majorPc(pair.session(to)!.key)
            let d = Self.decide(a: side(here), b: side(to), at: partner == nil ? 0 : 0.5, side: 0, sameKey: same, names: (L[here], L[to]))
            var goal = [0.0, 0, 0, 0]
            goal[here] = 1 - d.to
            goal[to] = d.to
            go(goal, n, min(end, n + max(4, p / 2)))
            why = d.why
        case .cuts: break
        }
    }

    private func tickNetCuts(_ now: Double, _ p: Double) {
        guard let n = next else { return }
        let m = pair.members
        let ahead = (now + 0.5).rounded(.down)
        guard ahead >= n else { return }
        if ahead > cued {
            cued = ahead
            if netPattern.isEmpty || ahead.truncatingRemainder(dividingBy: p) == 0 || !netPattern.allSatisfy(m.contains) {
                // Una de base y las demás salpicadas, sin tocar los golpes fuertes.
                let base = m[min(m.count - 1, Int(random() * Double(m.count)))], rest = m.filter { $0 != base }
                netPattern = (0..<8).map { [0, 1, 4].contains($0) || random() < 0.5 ? base : rest[min(rest.count - 1, Int(random() * Double(rest.count)))] }
                if !netPattern.contains(where: { $0 != base }) { netPattern[7] = rest[0] }
            }
            let to = DeckPair.only(netPattern[Int(ahead) % 8])
            pair.cueNet(to, at: ahead)
            netMove = NetMove(start: ahead, end: ahead, from: to, to: to)
            why = "cortes: " + netPattern.map { DeckPair.letters[$0] }.joined()
        }
        if let mv = netMove, now >= mv.start {
            pair.autoNet(mv.to)
            netMove = nil
        }
        if now >= n { next = now }
    }

    // MARK: Que escuche

    /// Dónde poner el crossfader según lo que suena. `side`: el último lado entero en el que estuvo.
    public static func decide(a: Side, b: Side, at x: Double, side: Double, sameKey: Bool,
                              names: (a: String, b: String) = ("A", "B")) -> (to: Double, why: String) {
        if a.tracks == 0 && b.tracks == 0 { return (x, "no suena nada en ninguna") }
        if b.tracks == 0 { return (0, "en \(names.b) no suena nada: \(names.a)") }
        if a.tracks == 0 { return (1, "en \(names.a) no suena nada: \(names.b)") }
        let turn = x < 0.35 ? 1.0 : x > 0.65 ? 0.0 : 1 - side
        let name = turn == 1 ? names.b : names.a
        if a.bass && b.bass { return (turn, "\(names.a) y \(names.b) llevan graves: una cada vez, ahora \(name)") }
        if !sameKey { return (turn, "están en tonos distintos: una cada vez, ahora \(name)") }
        // Si ya van juntas, que respire: la que tiene más fuerza, sola un rato.
        if x > 0.35 && x < 0.65 {
            let strong = a.energy == b.energy ? turn : a.energy > b.energy ? 0.0 : 1.0
            return (strong, "ahora sola la que más fuerza tiene: \(strong == 1 ? names.b : names.a)")
        }
        if a.drums != b.drums { return (0.5, "juntas: la batería de \(a.drums ? names.a : names.b) sostiene a la otra") }
        if a.tracks + b.tracks <= 6 { return (0.5, "juntas: suenan pocas pistas y caben") }
        return (turn, "hay mucho sonando: una cada vez, ahora \(name)")
    }
}

extension DeckPair {
    func listenA() -> AutoFader.Side { Self.listen(a) }
    func listenB() -> AutoFader.Side { b.map(Self.listen) ?? .init() }

    /// Tono igual o relativo tal como suenan ahora (ya transpuestos).
    var keysMatch: Bool { b.map { Self.majorPc(a.key) == Self.majorPc($0.key) } ?? true }

    static func listen(_ s: SessionController) -> AutoFader.Side {
        var out = AutoFader.Side()
        let solo = s.mix.contains { $0.solo }
        for t in 0..<SessionController.tracks {
            guard let sc = s.playingSlot[t], sc >= 0, !s.mix[t].mute, !solo || s.mix[t].solo, s.mix[t].volumeDb > -40 else { continue }
            let info = s.slot(SlotID(track: t, scene: sc))
            guard let path = info.homePath else { continue }
            let f = s.suggest.features(path)
            let name = s.mix[t].name.folding(options: .diacriticInsensitive, locale: nil).lowercased()
            out.tracks += 1
            if f?.role == .bateria || f?.role == .percusion || name.contains("bater") || name.contains("drum") { out.drums = true }
            if f?.role == .bajo || (f?.bass ?? 0) > 0.45 || name.contains("bajo") || name.contains("bass") { out.bass = true }
            out.energy += 1 + log2(1 + max(0, info.analysis?.onsetsPerBeat ?? f?.density ?? 1))
        }
        return out
    }
}
