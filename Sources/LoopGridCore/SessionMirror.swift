import Combine
import Foundation
import LoopGridRemote

/// TOGETHER: the same song open on the Mac and on the iPad (in Standalone) at once. Each has its
/// whole session, with its clips; one sounds (`sounds`) and the other runs silent, in the same bar.
/// Whatever is touched on either one happens on both.
///
/// How: each side flattens its session into a list of values (`flat`: tempo, key, volumes,
/// effects, which clip is on each track…). When something changes **here**, only that is sent; what arrives
/// is applied and not sent back. Every second the sounding one sends the whole list, and the other fixes
/// whatever has drifted (two hands on the same knob at once: the sounding one wins).
///
/// The bar: the silent one asks 4 times a second where the music is and corrects itself,
/// nudging its tempo a little or jumping if it is far off. The two devices' clocks do not
/// need to match: the round trip is measured on each request.
public final class SessionMirror: ObservableObject {
    public enum Phase: Equatable { case off, waiting, on }

    @Published public private(set) var phase = Phase.off
    @Published public private(set) var sounds = LinkSide.pad
    @Published public private(set) var message: String?
    /// How far it is from the sounding one, in ms (on the silent one).
    @Published public private(set) var errorMs: Double?

    public let side: LinkSide
    public var session: () -> SessionController? = { nil }
    public var title: () -> String = { "" }
    public var send: (MirrorMessage) -> Void = { _ in }
    public var setSilent: (Bool) -> Void = { _ in }
    /// Opens the song the other one sends and replies which samples are missing, or why it cannot.
    public var open: (MirrorStart, @escaping (Result<[String], Refusal>) -> Void) -> Void = { _, done in done(.failure(.init("can't open it"))) }
    /// Where a sample from the other side is here (nil: it is not).
    public var locate: (String) -> String? = { _ in nil }
    /// Starts, switches sides or ends.
    public var onChange: (() -> Void)?

    public struct Refusal: Error { public let why: String; public init(_ why: String) { self.why = why } }

    private var watch: AnyCancellable?
    private var pending = false
    private var previous: [String: Double] = [:]
    /// The last thing both agreed on, per value.
    private var agreed: [String: Double] = [:]
    /// When each value was touched here: what was just touched is not overwritten by the full list.
    private var touched: [String: Date] = [:]
    private var layout: [[String?]] = []
    private var timer: Timer?
    private var tick = 0
    private var rtts: [Double] = []
    /// Waiting for the other to reply (a dropped link must not leave this halfway).
    private var waitingSince = Date()

    public init(side: LinkSide) { self.side = side }

    public var isOn: Bool { phase == .on }
    public var soundsHere: Bool { phase != .on || sounds == side }
    private var otherName: String { side == .mac ? "iPad" : "Mac" }

    // MARK: - Starting and ending

    /// Together with the song from here (and sounding here, as until now).
    public func startWithMine() {
        // Already sorted: the other opens it as is. If it sorted it, with another LoopGrid version (and another
        // intensity measure) the rows would no longer be the same.
        var file = session()?.snapshot()
        file?.autoSort = nil
        guard phase == .off, let file, let data = try? JSONEncoder().encode(file) else {
            message = "Open a song first"
            return
        }
        begin(.waiting, "Opening “\(title())” on the \(otherName)…")
        sounds = side
        send(.start(MirrorStart(title: title(), json: String(decoding: data, as: UTF8.self), sounds: side)))
    }

    /// Together with the other one's song (which is the one that sounds).
    public func startWithTheirs() {
        guard phase == .off else { return }
        begin(.waiting, "Asking the \(otherName) for the song…")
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
        watch = s.objectWillChange.merge(with: s.fine.objectWillChange).sink { [weak self] _ in self?.schedule() }
        setSilent(sounds != side)
        trace("juntos", "starts", ["title": title(), "sounds": sounds.rawValue, "side": side.rawValue])
        onChange?()
    }

    /// Ends: the one that was sounding goes on; the other stops and gets its sound back.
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
            // So the voices being stopped do not peek out when the sound returns.
            let quiet = sounds != side
            DispatchQueue.main.asyncAfter(deadline: .now() + (quiet ? 0.3 : 0)) { [weak self] in
                if self?.phase == .off { self?.setSilent(false) }
            }
        }
        if tell { send(.stop(why ?? "")) }
        trace("juntos", "ends", ["why": why ?? "", "side": side.rawValue])
        onChange?()
    }

    /// Which one sounds: the Mac or the iPad.
    public func setSounds(_ to: LinkSide, tell: Bool = true) {
        guard phase == .on, to != sounds else { return }
        sounds = to
        errorMs = nil
        session()?.mixer.send(.setNudge(1))
        setSilent(to != side)
        if tell { send(.sounds(to)) }
        trace("juntos", "playing", ["sounds": to.rawValue, "side": side.rawValue])
        onChange?()
    }

    // MARK: - What arrives

    public func receive(_ m: MirrorMessage) {
        switch m {
        case .ask:
            guard phase == .off else { send(.refused("it is already in Together")); return }
            guard session() != nil else { send(.refused("no song is open on the \(side == .mac ? "Mac" : "iPad")")); return }
            startWithMine()
        case .start(let st):
            guard phase != .on else { send(.refused("it is already in Together")); return }
            begin(.waiting, "Opening “\(st.title)”…")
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
            stop(why.isEmpty ? "Together ended from the \(otherName)" : why, tell: false)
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

    /// What is touched here and lasts a moment (pads, scratch, stutter): on the other one too.
    public func forward(_ c: RemoteCommand) {
        guard phase == .on else { return }
        switch c {
        case .drumHit, .drumHold, .drumLoop, .scratch, .stutter, .group: send(.command(c))
        default: break
        }
    }

    static func missingText(_ names: [String], here: LinkSide) -> String {
        let n = names.count == 1 ? "One clip is missing" : "\(names.count) clips are missing"
        return "\(n) on the \(here == .mac ? "Mac" : "iPad"): \(names.prefix(2).joined(separator: ", "))\(names.count > 2 ? "…" : "")"
    }

    // MARK: - Values

    /// Scene playing or about to play on the track; -1, nothing.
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
            f["xy/\(t)"] = s.fxPads[t]?.code ?? -1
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
        // In alphabetical order: effect type before its knob; launches, with the tempo already set.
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
            case "xy": s.setFXPad(t, FXPad(code: v))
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
        // Launching already starts the transport at beat 0; a play before would make it wait a bar.
        if values["run"] == 1, !launched, !s.transportPlaying { s.play() }
    }

    static func layout(_ s: SessionController) -> [[String?]] {
        (0..<SessionController.tracks).map { t in
            (0..<SessionController.scenes).map { s.slot(SlotID(track: t, scene: $0)).path.map(SampleIdentity.id) }
        }
    }

    /// Changes come in bursts and `objectWillChange` fires before the change: check at the end of the run loop.
    private func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.compare()
        }
    }

    /// What has changed here (and not because the other one sent it).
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

    // MARK: - The bar

    private func everyQuarter() {
        tick += 1
        if phase == .waiting {
            if Date().timeIntervalSince(waitingSince) > 60 { stop("the \(otherName) isn't answering") }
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
        // A slow reply is useless for measuring (wifi has spikes): wait for another one.
        rtts = (rtts + [rtt]).suffix(20)
        guard rtt < max(0.004, (rtts.min() ?? rtt) * 2.5), c.playing else { return }
        let theirs = c.beat + rtt / 2 * c.bpm / 60
        let mine = s.mixer.clock.snapshot()
        let e = mine.beat(at: now) - theirs
        if !mine.playing || abs(e) > 0.5 {
            s.mixer.send(.seek(beat: theirs, hostTime: HostTime.ticks(now)))
            errorMs = nil
            trace("juntos", "jump to the other one's bar", ["beat": theirs, "error": mine.playing ? e : -1])
        } else {
            // Half of what is missing, in the next quarter second, without exceeding ±8 %.
            let push = max(-0.08, min(0.08, e * 60 / c.bpm / 0.25 * 0.5))
            s.mixer.send(.setNudge(c.bpm * (1 - push) / s.bpm))
            errorMs = e * 60 / c.bpm * 1000
            if tick % 20 == 0 { trace("juntos", "bar", ["errorMs": errorMs ?? 0, "rttMs": rtt * 1000]) }
        }
        for t in 0..<min(SessionController.tracks, c.starts.count) {
            if let b = c.starts[t], s.playingSlot[t] != nil, s.queuedSlot[t] == nil, abs((s.startBeats[t] ?? b) - b) > 0.001 { s.alignStart(t, to: b) }
        }
    }
}
