import Foundation

/// Una sesión guionizada: qué hay en cada casilla y qué botones se pulsan y cuándo.
///
/// La misma descripción se ejecuta en diferido (`LoopGrid render`), sin tarjeta
/// de sonido y más rápido que el tiempo real, o en la app de verdad
/// (`LoopGrid --scenario`), con el reloj real y grabando lo que suena.
public struct Scenario: Codable, Sendable {
    public var name: String?
    public var sampleRate: Double?
    public var bpm: Double
    public var key: String
    public var quantum: Double?
    public var seconds: Double
    public var slots: [Slot]
    public var actions: [Action]

    public struct Slot: Codable, Sendable {
        public var track: Int
        public var scene: Int
        public var file: String?
        public var synth: SynthSpec?
        public var kind: SampleKind?
        public var autoPitch: Bool?
    }

    public struct SynthSpec: Codable, Sendable {
        /// "drums" | "chords" | "tone"
        public var type: String
        public var bpm: Double?
        public var bars: Int?
        public var key: String?
        public var midi: Double?
        public var seconds: Double?
    }

    public struct Action: Codable, Sendable {
        /// Segundos desde el arranque.
        public var t: Double
        /// launch | launchScene | stop | stopAll | play | tempo | key | mute | solo | volume | master | quantum | autoPitch
        public var `do`: String
        public var track: Int?
        public var scene: Int?
        public var bpm: Double?
        public var key: String?
        public var on: Bool?
        public var db: Double?
        public var beats: Double?
        public var name: String?
    }

    /// Recorre todas las escenas de una sesión guardada, una tras otra, con su mezcla.
    public static func walkthrough(of file: SessionController.File, secondsPerScene: Double) -> Scenario {
        let scenes = Set(file.slots.map(\.scene)).sorted()
        var actions: [Action] = []
        for (t, m) in file.tracks.enumerated() {
            actions.append(Action(t: 0, do: "rename", track: t, name: m.name))
            if m.volumeDb != 0 { actions.append(Action(t: 0, do: "volume", track: t, db: m.volumeDb)) }
        }
        for (i, s) in scenes.enumerated() {
            actions.append(Action(t: Double(i) * secondsPerScene, do: "launchScene", scene: s))
        }
        actions.append(Action(t: Double(scenes.count) * secondsPerScene, do: "stopAll"))
        return Scenario(name: "sesion", sampleRate: 48000, bpm: file.bpm, key: file.key, quantum: file.quantum,
                        seconds: Double(scenes.count) * secondsPerScene + 1,
                        slots: file.slots.map { Slot(track: $0.track, scene: $0.scene, file: $0.path, kind: $0.kind,
                                                     autoPitch: $0.autoPitch) },
                        actions: actions)
    }

    public static func load(_ url: URL) throws -> Scenario {
        try JSONDecoder().decode(Scenario.self, from: Data(contentsOf: url))
    }
}

public struct LoggedEvent: Codable, Sendable {
    public var kind: String
    public var track: Int?
    public var slot: Int?
    public var beat: Double?
    public var frame: Int64?
    public var bpm: Double?
    public var reason: String?
    public var atBeat: Double?
}

public struct ScenarioReport: Codable, Sendable {
    public var name: String
    public var mode: String
    public var wav: String?
    public var trace: String?
    public var seconds: Double
    public var renderMs: Double
    public var checks: [CheckResult]
    public var events: [LoggedEvent]
    public var pass: Bool { checks.allSatisfy(\.pass) }

    public init(name: String, mode: String, wav: String?, trace: String?, seconds: Double, renderMs: Double,
                checks: [CheckResult], events: [LoggedEvent]) {
        self.name = name
        self.mode = mode
        self.wav = wav
        self.trace = trace
        self.seconds = seconds
        self.renderMs = renderMs
        self.checks = checks
        self.events = events
    }
}

public enum ScenarioRunner {
    /// Sintetiza los slots `synth` a WAV en `dir` y devuelve las rutas reales de cada slot.
    public static func materialize(_ sc: Scenario, dir: URL, sampleRate: Double) throws -> [(Scenario.Slot, URL)] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try sc.slots.map { slot in
            if let f = slot.file {
                return (slot, URL(fileURLWithPath: (f as NSString).expandingTildeInPath))
            }
            guard let s = slot.synth else { throw NSError(domain: "scenario", code: 1, userInfo: [NSLocalizedDescriptionKey: "slot sin file ni synth"]) }
            let buffer: StereoBuffer
            let name: String
            switch s.type {
            case "drums":
                buffer = Synth.drums(bpm: s.bpm ?? 120, bars: s.bars ?? 2, sampleRate: sampleRate)
                name = "synth-drums-\(fmt(s.bpm ?? 120))bpm"
            case "chords":
                let k = MusicalKey.parse(s.key ?? "C") ?? MusicalKey(tonic: 0, mode: .major)
                buffer = Synth.chords(key: k, bpm: s.bpm ?? 120, bars: s.bars ?? 4, sampleRate: sampleRate)
                name = "synth-chords-\(k.short)-\(fmt(s.bpm ?? 120))bpm"
            case "tone":
                buffer = Synth.tone(midi: s.midi ?? 60, seconds: s.seconds ?? 1, sampleRate: sampleRate)
                name = "synth-tone-\(s.midi ?? 60)"
            default:
                throw NSError(domain: "scenario", code: 2, userInfo: [NSLocalizedDescriptionKey: "synth desconocido: \(s.type)"])
            }
            let url = dir.appendingPathComponent("\(name)-t\(slot.track)s\(slot.scene).wav")
            try AudioIO.writeWAV(buffer, to: url)
            return (slot, url)
        }
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(v) }

    public static func apply(_ a: Scenario.Action, to session: SessionController) {
        trace("scenario", "acción", ["t": a.t, "do": a.do])
        switch a.do {
        case "launch": session.launch(SlotID(track: a.track ?? 0, scene: a.scene ?? 0))
        case "launchScene": session.launchScene(a.scene ?? 0)
        case "stop": session.stopTrack(a.track ?? 0)
        case "stopAll": session.stopAll()
        case "play": session.play()
        case "tempo": session.setBpm(a.bpm ?? session.bpm)
        case "key": if let k = MusicalKey.parse(a.key ?? "") { session.setKey(k) }
        case "mute": session.setMute(a.track ?? 0, a.on ?? true)
        case "solo": session.setSolo(a.track ?? 0, a.on ?? true)
        case "volume": session.setVolume(a.track ?? 0, db: a.db ?? 0)
        case "master": session.setMaster(db: a.db ?? 0)
        case "quantum": session.setQuantum(a.beats ?? 4)
        case "rename": session.renameTrack(a.track ?? 0, a.name ?? "")
        case "autoPitch": session.setAutoPitch(a.on ?? true, for: SlotID(track: a.track ?? 0, scene: a.scene ?? 0))
        default: trace("error", "acción desconocida", ["do": a.do])
        }
    }

    public static func loggedEvent(_ e: MixerEvent) -> LoggedEvent? {
        switch e {
        case .transportStarted(let f): return LoggedEvent(kind: "transportStarted", frame: f)
        case .transportStopped(let f, let b): return LoggedEvent(kind: "transportStopped", beat: b, frame: f)
        case .launchQueued(let t, let s, let at, let now): return LoggedEvent(kind: "launchQueued", track: t, slot: s, beat: now, atBeat: at)
        case .stopQueued(let t, let at, let now): return LoggedEvent(kind: "stopQueued", track: t, beat: now, atBeat: at)
        case .clipStarted(let t, let s, let b, let f): return LoggedEvent(kind: "clipStarted", track: t, slot: s, beat: b, frame: f)
        case .clipStopped(let t, let s, let b, let f, let r):
            return LoggedEvent(kind: "clipStopped", track: t, slot: s, beat: b, frame: f, reason: "\(r)")
        case .clipSwapped(let t, let s, let b, let f): return LoggedEvent(kind: "clipSwapped", track: t, slot: s, beat: b, frame: f)
        case .loopWrapped(let t, let s, let b, let f): return LoggedEvent(kind: "loopWrapped", track: t, slot: s, beat: b, frame: f)
        case .tempoChanged(let bpm, let b, let f): return LoggedEvent(kind: "tempoChanged", beat: b, frame: f, bpm: bpm)
        case .slotsRemapped(let t): return LoggedEvent(kind: "slotsRemapped", track: t)
        case .queueCleared(let t): return LoggedEvent(kind: "queueCleared", track: t)
        case .meters, .stats, .drumHit, .morphMoved, .morphEnded, .phonesEnded: return nil
        }
    }

    /// Ejecuta el escenario en diferido y lo comprueba todo.
    public static func runOffline(_ sc: Scenario, outDir: URL, dumpClips: Bool = false) throws -> ScenarioReport {
        let sr = sc.sampleRate ?? 48000
        let name = sc.name ?? "escenario"
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let mixer = Mixer(sampleRate: sr, bpm: sc.bpm)
        let session = SessionController(mixer: mixer, synchronous: true)
        var events: [LoggedEvent] = []
        session.onEvent = { e in if let l = loggedEvent(e) { events.append(l) } }
        session.setBpm(sc.bpm)
        if let k = MusicalKey.parse(sc.key) { session.setKey(k) }
        if let q = sc.quantum { session.setQuantum(q) }

        let slots = try materialize(sc, dir: outDir.appendingPathComponent("synth"), sampleRate: sr)
        for (slot, url) in slots {
            session.load(url, into: SlotID(track: slot.track, scene: slot.scene), kindOverride: slot.kind,
                         autoPitch: slot.autoPitch ?? true)
        }
        var checks: [CheckResult] = []
        for (slot, _) in slots {
            let id = SlotID(track: slot.track, scene: slot.scene)
            let info = session.slot(id)
            checks.append(CheckResult("carga \(slot.track),\(slot.scene)", pass: info.status == .ready,
                                      info.status == .ready ? info.name : (info.error ?? "\(info.status)")))
        }

        // Bucle de tiempo virtual: acciones a su hora, bloques de 512 como una tarjeta real.
        let block = 512
        let totalFrames = Int(sc.seconds * sr)
        var mix = StereoBuffer(frames: totalFrames, sampleRate: sr)
        let actions = sc.actions.sorted { $0.t < $1.t }
        var next = 0
        var rendered = 0
        let (_, renderMs) = measureMs {
            mix.left.withUnsafeMutableBufferPointer { l in
                mix.right.withUnsafeMutableBufferPointer { r in
                    while rendered < totalFrames {
                        let now = Double(rendered) / sr
                        while next < actions.count, actions[next].t <= now {
                            apply(actions[next], to: session)
                            next += 1
                        }
                        let n = min(block, totalFrames - rendered)
                        mixer.render(frames: n, left: l.baseAddress! + rendered, right: r.baseAddress! + rendered)
                        session.pump()
                        rendered += n
                    }
                }
            }
        }

        let wav = outDir.appendingPathComponent("\(name).wav")
        try AudioIO.writeWAV(mix, to: wav)

        // Comprobaciones de los clips tal como quedaron (al tempo y tonalidad finales).
        for (slot, _) in slots {
            let id = SlotID(track: slot.track, scene: slot.scene)
            let info = session.slot(id)
            guard let plan = info.plan, let analysis = info.analysis,
                  let source = session.sourceBuffer(id), let clip = session.clipBuffer(id) else { continue }
            let warped = clip.stereo(sampleRate: sr)
            checks += Checks.warpedClip(source: source, warped: warped, plan: plan, sourceAnalysis: analysis,
                                        label: "clip \(slot.track),\(slot.scene) \(info.name)")
            if dumpClips {
                try? AudioIO.writeWAV(warped, to: outDir.appendingPathComponent("clip-t\(slot.track)s\(slot.scene).wav"))
            }
        }

        checks += eventChecks(events, quantum: sc.quantum ?? 4)
        checks += mixChecks(mix)

        Trace.shared.flush()
        return ScenarioReport(name: name, mode: "offline", wav: wav.path, trace: Trace.shared.fileURL?.path,
                              seconds: sc.seconds, renderMs: renderMs, checks: checks, events: events)
    }

    public static func eventChecks(_ events: [LoggedEvent], quantum: Double) -> [CheckResult] {
        var out: [CheckResult] = []
        let starts = events.filter { $0.kind == "clipStarted" }
        if quantum > 0 {
            let off = starts.filter { e in
                let b = e.beat ?? 0
                return abs(b / quantum - (b / quantum).rounded()) > 1e-6
            }
            out.append(CheckResult("lanzamientos en compás", pass: off.isEmpty, value: Double(off.count), limit: "0",
                                   "\(starts.count) arranques; fuera de la rejilla: \(off.map { "pista \($0.track ?? -1) beat \($0.beat ?? 0)" })"))
        }
        // Cada lanzamiento en cola debe arrancar en el beat prometido.
        let queued = events.filter { $0.kind == "launchQueued" }
        var broken: [String] = []
        for q in queued {
            let started = starts.first { $0.track == q.track && $0.slot == q.slot && abs(($0.beat ?? -1) - (q.atBeat ?? -2)) < 1e-6 }
            let superseded = events.contains { e in
                (e.kind == "launchQueued" || e.kind == "stopQueued" || e.kind == "transportStopped")
                    && (e.track == q.track || e.kind == "transportStopped")
                    && (e.beat ?? 0) >= (q.beat ?? 0) && (e.beat ?? 0) < (q.atBeat ?? 0) && !(e.kind == "launchQueued" && e.slot == q.slot && e.atBeat == q.atBeat)
            }
            if started == nil && !superseded { broken.append("pista \(q.track ?? -1) slot \(q.slot ?? -1) beat \(q.atBeat ?? 0)") }
        }
        out.append(CheckResult("lanzamientos cumplidos", pass: broken.isEmpty, value: Double(broken.count), limit: "0",
                               broken.isEmpty ? "\(queued.count) en cola, todos arrancaron a su hora" : "no arrancaron: \(broken)"))
        return out
    }

    public static func mixChecks(_ mix: StereoBuffer) -> [CheckResult] {
        let lv = Checks.levels(mix)
        let clicks = Checks.clicks(mix)
        return [
            CheckResult("mezcla: NaN", pass: lv.nan == 0, value: Double(lv.nan), limit: "0", "muestras no finitas"),
            CheckResult("mezcla: saturación", pass: lv.clipped == 0, value: Double(lv.clipped), limit: "0",
                        "pico \(String(format: "%.3f", lv.peak))"),
            CheckResult("mezcla: chasquidos", pass: clicks.count == 0, value: Double(clicks.count), limit: "0",
                        "segundos: \(clicks.timesSec)"),
            CheckResult("mezcla: no muda", pass: lv.peak > 0.01, value: lv.peak, limit: "> 0.01", "pico de la mezcla"),
        ]
    }
}

extension ClipBuffer {
    public func stereo(sampleRate: Double) -> StereoBuffer {
        StereoBuffer(left: Array(UnsafeBufferPointer(start: left, count: frames)),
                     right: Array(UnsafeBufferPointer(start: right, count: frames)), sampleRate: sampleRate)
    }
}
