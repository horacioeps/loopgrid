import Combine
import Foundation
import LoopGridRemote

/// JUNTOS: el mismo tema abierto en el Mac y en el iPad (en Autónomo) a la vez. Cada uno tiene su
/// sesión entera, con sus clips; suena uno (`sounds`) y el otro va en silencio, en el mismo compás.
/// Lo que se toca en cualquiera de los dos pasa en los dos.
///
/// Cómo: cada lado aplana su sesión a una lista de valores (`flat`: tempo, tonalidad, volúmenes,
/// efectos, qué clip va en cada pista…). Cuando algo cambia **aquí**, se manda solo eso; lo que llega
/// se aplica y no se devuelve. Cada segundo el que suena manda la lista entera, y el otro corrige lo
/// que se haya separado (dos manos a la vez en el mismo mando: manda el que suena).
///
/// El compás: el que va en silencio pregunta 4 veces por segundo dónde va la música y se corrige,
/// empujando un poco su tempo o saltando si está lejos. No hace falta que los relojes de los dos
/// aparatos coincidan: la ida y vuelta se mide en cada pregunta.
public final class SessionMirror: ObservableObject {
    public enum Phase: Equatable { case off, waiting, on }

    @Published public private(set) var phase = Phase.off
    @Published public private(set) var sounds = LinkSide.pad
    @Published public private(set) var message: String?
    /// Cuánto se separa del que suena, en ms (en el que va en silencio).
    @Published public private(set) var errorMs: Double?

    public let side: LinkSide
    public var session: () -> SessionController? = { nil }
    public var title: () -> String = { "" }
    public var send: (MirrorMessage) -> Void = { _ in }
    public var setSilent: (Bool) -> Void = { _ in }
    /// Abre el tema que manda el otro y contesta qué samples faltan, o por qué no se puede.
    public var open: (MirrorStart, @escaping (Result<[String], Refusal>) -> Void) -> Void = { _, done in done(.failure(.init("no se puede abrir"))) }
    /// Dónde está aquí un sample del otro lado (nil: no está).
    public var locate: (String) -> String? = { _ in nil }
    /// Empieza, cambia de lado o acaba.
    public var onChange: (() -> Void)?

    public struct Refusal: Error { public let why: String; public init(_ why: String) { self.why = why } }

    private var watch: AnyCancellable?
    private var pending = false
    private var previous: [String: Double] = [:]
    /// Lo último en lo que los dos quedaron de acuerdo, por valor.
    private var agreed: [String: Double] = [:]
    /// Cuándo se tocó aquí cada valor: lo recién tocado no lo pisa la lista entera.
    private var touched: [String: Date] = [:]
    private var layout: [[String?]] = []
    private var timer: Timer?
    private var tick = 0
    private var rtts: [Double] = []
    /// Esperando a que el otro conteste (un enlace que se cae no puede dejar esto a medias).
    private var waitingSince = Date()

    public init(side: LinkSide) { self.side = side }

    public var isOn: Bool { phase == .on }
    public var soundsHere: Bool { phase != .on || sounds == side }
    private var otherName: String { side == .mac ? "iPad" : "Mac" }

    // MARK: - Empezar y acabar

    /// Juntos con el tema de aquí (y sonando aquí, como hasta ahora).
    public func startWithMine() {
        // Ya va ordenada: el otro la abre tal cual. Si la ordenase él, con otra versión de LoopGrid (y otra medida
        // de la intensidad) las filas dejarían de ser las mismas.
        var file = session()?.snapshot()
        file?.autoSort = nil
        guard phase == .off, let file, let data = try? JSONEncoder().encode(file) else {
            message = "Abre un tema primero"
            return
        }
        begin(.waiting, "Abriendo «\(title())» en el \(otherName)…")
        sounds = side
        send(.start(MirrorStart(title: title(), json: String(decoding: data, as: UTF8.self), sounds: side)))
    }

    /// Juntos con el tema del otro (que es el que suena).
    public func startWithTheirs() {
        guard phase == .off else { return }
        begin(.waiting, "Pidiendo el tema al \(otherName)…")
        send(.ask)
    }

    private func begin(_ p: Phase, _ text: String?) {
        phase = p
        message = text
        waitingSince = Date()
        errorMs = nil
        if timer == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.everyQuarter() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func goOn(_ text: String?) {
        begin(.on, text)
        guard let s = session() else { return }
        previous = Self.flat(s)
        agreed = previous
        touched = [:]
        layout = Self.layout(s)
        watch = s.objectWillChange.sink { [weak self] _ in self?.schedule() }
        setSilent(sounds != side)
        trace("juntos", "empieza", ["title": title(), "sounds": sounds.rawValue, "side": side.rawValue])
        onChange?()
    }

    /// Acaba: sigue sonando el que sonaba; el otro se para y vuelve a tener sonido.
    public func stop(_ why: String? = nil, tell: Bool = true) {
        guard phase != .off else { return }
        let was = phase
        phase = .off
        message = why
        timer?.invalidate()
        timer = nil
        watch = nil
        errorMs = nil
        if was == .on {
            if sounds != side {
                session()?.stopAll()
                session()?.mixer.send(.setNudge(1))
            }
            // Que las voces que se paran no asomen al volver el sonido.
            let quiet = sounds != side
            DispatchQueue.main.asyncAfter(deadline: .now() + (quiet ? 0.3 : 0)) { [weak self] in
                if self?.phase == .off { self?.setSilent(false) }
            }
        }
        if tell { send(.stop(why ?? "")) }
        trace("juntos", "acaba", ["why": why ?? "", "side": side.rawValue])
        onChange?()
    }

    /// Cuál suena: el Mac o el iPad.
    public func setSounds(_ to: LinkSide, tell: Bool = true) {
        guard phase == .on, to != sounds else { return }
        sounds = to
        errorMs = nil
        session()?.mixer.send(.setNudge(1))
        setSilent(to != side)
        if tell { send(.sounds(to)) }
        trace("juntos", "suena", ["sounds": to.rawValue, "side": side.rawValue])
        onChange?()
    }

    // MARK: - Lo que llega

    public func receive(_ m: MirrorMessage) {
        switch m {
        case .ask:
            guard phase == .off else { send(.refused("ya está en Juntos")); return }
            guard session() != nil else { send(.refused("no hay ningún tema abierto en el \(side == .mac ? "Mac" : "iPad")")); return }
            startWithMine()
        case .start(let st):
            guard phase != .on else { send(.refused("ya está en Juntos")); return }
            begin(.waiting, "Abriendo «\(st.title)»…")
            open(st) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let missing):
                    sounds = st.sounds
                    send(.accepted(missing: missing))
                    goOn(missing.isEmpty ? nil : Self.missingText(missing, here: side))
                case .failure(let e):
                    stop(e.why, tell: false)
                    send(.refused(e.why))
                }
            }
        case .accepted(let missing):
            guard phase == .waiting else { return }
            goOn(missing.isEmpty ? nil : Self.missingText(missing, here: side.other))
        case .refused(let why):
            if phase == .waiting { stop(why, tell: false) }
        case .stop(let why):
            stop(why.isEmpty ? "Juntos terminado desde el \(otherName)" : why, tell: false)
        case .sounds(let to):
            setSounds(to, tell: false)
        case .set(let values):
            guard phase == .on, let s = session() else { return }
            for (k, v) in values { agreed[k] = v }
            apply(values, to: s)
        case .full(let values):
            guard phase == .on, sounds != side, let s = session() else { return }
            let now = Self.flat(s), recent = Date().addingTimeInterval(-0.8)
            let fix = values.filter { k, v in now[k] != v && (touched[k] ?? .distantPast) < recent }
            guard !fix.isEmpty else { return }
            for (k, v) in fix { agreed[k] = v; touched[k] = Date() }
            apply(fix, to: s)
        case .slot(let t, let sc, let clip):
            guard phase == .on, let s = session(), (0..<SessionController.tracks).contains(t), (0..<SessionController.scenes).contains(sc) else { return }
            let id = SlotID(track: t, scene: sc)
            if let clip {
                guard let path = locate(clip.path) else {
                    message = Self.missingText([(clip.path as NSString).lastPathComponent], here: side)
                    return
                }
                layout[t][sc] = SampleIdentity.id(clip.path)
                s.load(URL(fileURLWithPath: path), into: id, kindOverride: clip.kind.flatMap(SampleKind.init), autoPitch: clip.autoPitch)
            } else {
                layout[t][sc] = nil
                if s.slot(id).status != .empty { s.clear(id) }
            }
        case .sort(let t):
            guard phase == .on, let s = session(), (0..<SessionController.tracks).contains(t) else { return }
            s.sortByDensity(tracks: [t])
            layout = Self.layout(s)
        case .command(let c):
            if phase == .on, let s = session() { RemoteAdapter.apply(c, to: s) }
        case .clockAsk(let t):
            guard phase == .on, let s = session() else { return }
            let c = s.mixer.clock.snapshot()
            send(.clock(MirrorClock(asked: t, beat: c.beat(at: HostTime.now), bpm: c.bpm, playing: c.playing,
                                    starts: (0..<SessionController.tracks).map { s.playingSlot[$0] == nil ? nil : s.startBeats[$0] })))
        case .clock(let c):
            follow(c)
        }
    }

    /// Lo que se toca aquí y dura un momento (pads, scratch, stutter): también en el otro.
    public func forward(_ c: RemoteCommand) {
        guard phase == .on else { return }
        switch c {
        case .drumHit, .drumHold, .drumLoop, .scratch, .stutter, .group: send(.command(c))
        default: break
        }
    }

    static func missingText(_ names: [String], here: LinkSide) -> String {
        let n = names.count == 1 ? "Falta un clip" : "Faltan \(names.count) clips"
        return "\(n) en el \(here == .mac ? "Mac" : "iPad"): \(names.prefix(2).joined(separator: ", "))\(names.count > 2 ? "…" : "")"
    }

    // MARK: - Valores

    /// Escena que suena o va a sonar en la pista; -1, nada.
    static func going(_ s: SessionController, _ t: Int) -> Int { s.queuedSlot[t] ?? s.playingSlot[t] ?? -1 }

    public static func flat(_ s: SessionController) -> [String: Double] {
        var f: [String: Double] = [
            "bpm": s.bpm, "key": Double(s.key.tonic) + (s.key.mode == .minor ? 100 : 0), "quantum": s.quantum,
            "master": s.masterDb, "run": s.transportPlaying ? 1 : 0, "div": s.stutterDivision,
            "perform": Double(s.performMode.rawValue),
        ]
        for t in 0..<SessionController.tracks {
            f["vol/\(t)"] = s.mix[t].volumeDb
            f["mute/\(t)"] = s.mix[t].mute ? 1 : 0
            f["solo/\(t)"] = s.mix[t].solo ? 1 : 0
            f["go/\(t)"] = Double(going(s, t))
            for (i, e) in s.effects[t].enumerated() {
                f["fx/\(t)/\(i)/a-kind"] = Double(e.kind.rawValue)
                f["fx/\(t)/\(i)/amount"] = e.amount
                f["fx/\(t)/\(i)/on"] = e.on ? 1 : 0
            }
        }
        return f
    }

    private func apply(_ values: [String: Double], to s: SessionController) {
        let stopped = values["run"] == 0 && s.transportPlaying
        if stopped { s.stopAll() }
        var launched = false
        // En orden alfabético: el tipo de efecto antes que su mando; los lanzamientos, con el tempo ya puesto.
        for (k, v) in values.sorted(by: { $0.key < $1.key }) {
            let p = k.split(separator: "/").map(String.init)
            let t = p.count > 1 ? Int(p[1]) ?? -1 : 0
            guard (0..<SessionController.tracks).contains(t) else { continue }
            switch p[0] {
            case "bpm": s.setBpm(v)
            case "key": s.setKey(MusicalKey(tonic: Int(v) % 100, mode: v >= 100 ? .minor : .major))
            case "quantum": if s.quantum != v { s.setQuantum(v) }
            case "master": if s.masterDb != v { s.setMaster(db: v) }
            case "div": s.setStutterDivision(v)
            case "perform": if let m = PerformMode(rawValue: Int(v)) { s.setPerformMode(m) }
            case "vol": if s.mix[t].volumeDb != v { s.setVolume(t, db: v) }
            case "mute": if s.mix[t].mute != (v > 0.5) { s.setMute(t, v > 0.5) }
            case "solo": if s.mix[t].solo != (v > 0.5) { s.setSolo(t, v > 0.5) }
            case "fx":
                guard p.count == 4, let slot = Int(p[2]) else { continue }
                switch p[3] {
                case "a-kind": if let e = EffectKind(rawValue: Int(v)) { s.setEffect(t, slot: slot, kind: e) }
                case "amount": s.setEffectAmount(t, slot: slot, amount: v)
                default: s.setEffectOn(t, slot: slot, on: v > 0.5)
                }
            case "go" where !stopped:
                let scene = Int(v)
                guard Self.going(s, t) != scene else { continue }
                if scene < 0 { s.stopTrack(t) } else if scene < SessionController.scenes, s.slot(SlotID(track: t, scene: scene)).status == .ready {
                    s.launch(SlotID(track: t, scene: scene))
                    launched = true
                }
            default: break
            }
        }
        // Lanzar ya arranca el transporte en el tiempo 0; un play antes haría esperar un compás.
        if values["run"] == 1, !launched, !s.transportPlaying { s.play() }
    }

    static func layout(_ s: SessionController) -> [[String?]] {
        (0..<SessionController.tracks).map { t in
            (0..<SessionController.scenes).map { s.slot(SlotID(track: t, scene: $0)).path.map(SampleIdentity.id) }
        }
    }

    /// Los cambios llegan a ráfagas y `objectWillChange` va antes del cambio: se mira al acabar la vuelta.
    private func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.compare()
        }
    }

    /// Qué ha cambiado aquí (y no porque lo mandara el otro).
    private func compare() {
        guard phase == .on, let s = session() else { return }
        let now = Self.flat(s)
        var out: [String: Double] = [:]
        for (k, v) in now where previous[k] != v && agreed[k] != v {
            out[k] = v
            agreed[k] = v
            touched[k] = Date()
        }
        previous = now
        compareLayout(s)
        if !out.isEmpty { send(.set(out)) }
    }

    private func compareLayout(_ s: SessionController) {
        let now = Self.layout(s)
        guard now != layout else { return }
        for t in 0..<SessionController.tracks where now[t] != layout[t] {
            let before = layout[t]
            if now[t].compactMap({ $0 }).sorted() == before.compactMap({ $0 }).sorted() {
                send(.sort(track: t))
                continue
            }
            for sc in 0..<SessionController.scenes where now[t][sc] != before[sc] {
                let info = s.slot(SlotID(track: t, scene: sc))
                send(.slot(track: t, scene: sc, clip: info.path.map { MirrorClip(path: $0, kind: info.kindOverride?.rawValue, autoPitch: info.autoPitch) }))
            }
        }
        layout = now
    }

    // MARK: - El compás

    private func everyQuarter() {
        tick += 1
        if phase == .waiting {
            if Date().timeIntervalSince(waitingSince) > 60 { stop("el \(otherName) no contesta") }
            return
        }
        guard phase == .on, let s = session() else { return }
        if sounds == side {
            if tick % 4 == 0 { send(.full(Self.flat(s))) }
        } else {
            send(.clockAsk(HostTime.now))
        }
    }

    private func follow(_ c: MirrorClock) {
        guard phase == .on, sounds != side, let s = session() else { return }
        let now = HostTime.now, rtt = now - c.asked
        // Una respuesta lenta no sirve para medir (la wifi tiene picos): se espera a otra.
        rtts = (rtts + [rtt]).suffix(20)
        guard rtt < max(0.004, (rtts.min() ?? rtt) * 2.5), c.playing else { return }
        let theirs = c.beat + rtt / 2 * c.bpm / 60
        let mine = s.mixer.clock.snapshot()
        let e = mine.beat(at: now) - theirs
        if !mine.playing || abs(e) > 0.5 {
            s.mixer.send(.seek(beat: theirs, hostTime: HostTime.ticks(now)))
            errorMs = nil
            trace("juntos", "salto al compás del otro", ["beat": theirs, "error": mine.playing ? e : -1])
        } else {
            // La mitad de lo que falta, en el próximo cuarto de segundo, sin pasar de ±8 %.
            let push = max(-0.08, min(0.08, e * 60 / c.bpm / 0.25 * 0.5))
            s.mixer.send(.setNudge(c.bpm * (1 - push) / s.bpm))
            errorMs = e * 60 / c.bpm * 1000
            if tick % 20 == 0 { trace("juntos", "compás", ["errorMs": errorMs ?? 0, "rttMs": rtt * 1000]) }
        }
        for t in 0..<min(SessionController.tracks, c.starts.count) {
            if let b = c.starts[t], s.playingSlot[t] != nil, s.queuedSlot[t] == nil, abs((s.startBeats[t] ?? b) - b) > 0.001 { s.alignStart(t, to: b) }
        }
    }
}
