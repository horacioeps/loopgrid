import Foundation
import LoopGridRemote

extension SlotInfo {
    /// The BPM already shows on the second line: out of the name, and underscores to spaces.
    public static func displayName(_ raw: String) -> String { EnglishNames.clip(clean(raw)) }

    private static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"[ _-]*\d{2,3}(\.\d+)? ?[Bb][Pp][Mm]"#, with: "", options: .regularExpression)
        // On the iPad, each file carries the fingerprint of its path on the Mac: «Guitar 7 [73da45ca0c0cddc4f88097dc]».
        s = s.replacingOccurrences(of: #" \[[0-9a-f]{24}\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "_", with: " ")
        return s.trimmingCharacters(in: .whitespaces).isEmpty ? raw : s.trimmingCharacters(in: .whitespaces)
    }

    /// Without the leading song name, which only takes up room in the cell. `title`: the session («night-drive (v3)»).
    public static func shortName(_ raw: String, title: String) -> String {
        let n = clean(raw).precomposedStringWithCanonicalMapping, song = title.components(separatedBy: " (v")[0].precomposedStringWithCanonicalMapping
        guard song.count > 1, n.count > song.count + 1, n.hasPrefix(song + " ") else { return EnglishNames.clip(n) }
        // The key and bars already show below.
        let s = n.dropFirst(song.count + 1).replacingOccurrences(of: #"( [A-G][#b]?m?)? \d+c$"#, with: "", options: .regularExpression)
        // «Instrumental 4 (al revés)» → «Al revés · 4»: the instrument is in the column header.
        guard let r = s.range(of: #" \d+ \([^)]+\)$"#, options: .regularExpression) else { return EnglishNames.clip(s) }
        let p = s[r].dropFirst().dropLast().components(separatedBy: " (")
        let how = EnglishNames.track(p[1])
        return how.prefix(1).uppercased() + how.dropFirst() + " · " + p[0]
    }

    /// Second line of the cell: original tempo, key, transposition and bars.
    public var detail: String {
        switch status {
        case .failed: return error ?? "error"
        case .loading: return "analyzing…"
        case .empty: return ""
        case .ready: break
        }
        guard let plan, let a = analysis else { return "" }
        var text: String
        switch plan.kind {
        case .loop:
            let src = plan.sourceBpm.map { String(format: "%.0f", $0) } ?? "?"
            let key = a.key.map { $0.confidence == "baja" ? "–" : $0.key.short } ?? "–"
            let st = plan.semitones == 0 ? "" : " \(plan.semitones > 0 ? "+" : "")\(plan.semitones)"
            text = "\(src) · \(key)\(st) · \(Int(plan.beats / 4)) \(Int(plan.beats / 4) == 1 ? "bar" : "bars")"
        case .oneShot:
            let note = a.pitch.map { $0.confidence >= 0.5 ? $0.note : "–" } ?? "–"
            text = "hit · \(note)\(plan.cents == 0 ? "" : String(format: " %+.0fc", plan.cents))"
        }
        if provisional { text = "stretching… · " + text }
        return text
    }
}

/// What the Mac (for the iPad in Remote mode) and the iPad in Standalone mode share:
/// the state the iPad interface draws and the commands it sends.
public enum RemoteAdapter {
    public static func state(_ session: SessionController, title: String, dirty: Bool, sessions: [String]) -> RemoteState {
        let tracks = (0..<SessionController.tracks).map { t -> RemoteState.Track in
            let m = session.mix[t]
            return .init(name: m.title, volumeDb: m.volumeDb, mute: m.mute, solo: m.solo,
                         playingSlot: session.playingSlot[t], queuedSlot: session.queuedSlot[t])
        }
        var state = RemoteState(title: title, dirty: dirty, bpm: session.bpm,
                                keyTonic: session.key.tonic, keyMinor: session.key.mode == .minor, quantum: session.quantum,
                                masterDb: session.masterDb, playing: session.transportPlaying, tracks: tracks, slots: slots(session),
                                sessions: sessions)
        state.effects = session.effects.map {
            $0.map { RemoteState.Effect(kind: $0.kind.rawValue, amount: $0.amount, on: $0.on ? nil : false) }
        }
        state.fxPads = session.fxPads
        state.stutterDivision = session.stutterDivision
        state.performMode = session.performMode.rawValue
        state.autoSort = session.autoSort
        state.scale = session.scale.title
        state.sequences = session.sequences.running.map { $0?.sequence.label }
        state.drums = drums(session)
        state.scratch = session.scratch.remoteState()
        state.auto = autoState(session)
        state.suggestions = session.suggest.remote
        state.landscapes = session.scapes.remote
        state.dupesNotice = session.dupes.notice
        state.phones = session.phonesTracks
        state.listening = session.phonesSlot.map { [$0.track, $0.scene] }
        #if os(macOS)
        state.cloneNotice = session.cloner.lastProblem
        #endif
        state.grid = grid(session)
        return state
    }

    /// [track][scene]: name, second line, state and waveform of each cell.
    public static func slots(_ session: SessionController) -> [[RemoteState.Slot]] {
        (0..<SessionController.tracks).map { t in
            (0..<SessionController.scenes).map { s -> RemoteState.Slot in
                let id = SlotID(track: t, scene: s)
                let info = session.slot(id)
                var slot = RemoteState.Slot(name: info.status == .empty ? "" : SlotInfo.displayName(info.name), detail: info.detail,
                                            status: info.status.rawValue, wave: info.wave.map { Data($0).base64EncodedString() })
                if info.degree != 0 { slot.degree = info.degree }
                if info.variants.count > 1 { (slot.variants, slot.variant) = (info.variants.map(\.label), info.variantIndex) }
                #if os(macOS)
                if session.cloner.working.contains(id) { slot.clone = "busy" } else if case .no = session.cloner.ability(id) {} else { slot.clone = "can" }
                #endif
                if info.status == .ready { slot.part = info.homePath.flatMap { SongStructure.section(path: $0) } }
                if info.status == .ready, let m = session.dupes.mark(id) {
                    slot.nearDuplicateOf = m.of
                    slot.nearDuplicatePct = m.pct
                }
                return slot
            }
        }
    }

    /// Cells with the short name, as in the grid: «Batería 5» and not «night-drive Batería 5».
    public static func shortNames(_ slots: [[RemoteState.Slot]], title: String) -> [[RemoteState.Slot]] {
        slots.map { $0.map { s in
            var s = s
            s.name = SlotInfo.shortName(s.name, title: title)
            return s
        } }
    }

    public static func drums(_ session: SessionController) -> RemoteDrums {
        let d = session.drums
        var sources: [RemoteDrums.SliceSource] = []
        for t in 0..<SessionController.tracks {
            for s in 0..<SessionController.scenes {
                let info = session.slot(SlotID(track: t, scene: s))
                if info.status == .ready { sources.append(.init(track: t, scene: s, name: SlotInfo.displayName(info.name))) }
            }
        }
        var r = RemoteDrums(kits: d.kitNames, kit: d.kitName, pads: d.padNames, pitches: d.padPitches.map { $0 ?? -1 },
                            loading: d.loading, recording: d.recording, metronome: d.metronome, quantize: d.quantize,
                            swing: d.swing, length: d.length, volumeDb: d.volumeDb, repeatDivision: d.repeatDivision,
                            steps: d.stepMasks, noteCount: d.notes.count, canUndo: d.canUndo, sliceSources: sources,
                            lesson: d.lesson, lessonListen: d.lessonListen, stats: d.lesson == nil ? nil : d.stats)
        r.holdLoop = d.holdLoop
        r.slices = d.remoteSlices
        r.coach = d.remoteCoach
        return r
    }

    public static func meters(_ session: SessionController) -> RemoteMeters {
        let live = session.live
        var m = RemoteMeters(sixteenth: live.sixteenth, peaksDb: live.meters.map(\.db), masterDb: live.master.db, load: live.loadPct)
        let hits = session.drums.takeRemoteFlashes()
        m.drumHits = hits == 0 ? nil : hits
        m.scratchHead = session.scratch.remoteHead()
        m.morph = session.scapes.travel.fader
        m.beat = live.beat
        return m
    }

    /// Applies a command to the session. Returns false if it is for the host (open, save, sync).
    @discardableResult
    public static func apply(_ command: RemoteCommand, to s: SessionController) -> Bool {
        let ok = (0..<SessionController.tracks)
        switch command {
        case .launch(let t, let scene) where ok.contains(t): s.launch(SlotID(track: t, scene: scene))
        case .launchScene(let scene): s.launchScene(scene)
        case .stopTrack(let t) where ok.contains(t): s.stopTrack(t)
        case .stopAll: s.stopAll()
        case .play: s.play()
        case .setBpm(let v): s.setBpm(v)
        case .setKey(let tonic, let minor): s.setKey(MusicalKey(tonic: tonic, mode: minor ? .minor : .major))
        case .setQuantum(let q): s.setQuantum(q)
        case .setVolume(let t, let db) where ok.contains(t): s.setVolume(t, db: min(6, max(-60, db)))
        case .setMute(let t, let on) where ok.contains(t): s.setMute(t, on)
        case .setSolo(let t, let on) where ok.contains(t): s.setSolo(t, on)
        case .setMaster(let db): s.setMaster(db: min(6, max(-60, db)))
        case .param(let target, let value):
            // "fx/<pista>/<hueco>/kind" or ".../amount".
            let p = target.split(separator: "/")
            if p.count == 4, p[0] == "fx", let t = Int(p[1]), let slot = Int(p[2]) {
                if p[3] == "kind", let k = EffectKind(rawValue: Int(value)) { s.setEffect(t, slot: slot, kind: k) }
                if p[3] == "amount" { s.setEffectAmount(t, slot: slot, amount: value) }
                if p[3] == "on" { s.setEffectOn(t, slot: slot, on: value > 0.5) }
            } else if p.count == 3, p[0] == "fx", p[2] == "xy", let t = Int(p[1]) {
                // The pair of the 2D surface (`FXPad.code`); -1, back to the first two effects.
                if value < 0 { s.setFXPad(t, nil) } else if let pad = FXPad(code: value) { s.setFXPad(t, pad) }
            } else if target == "stutter/div" {
                s.setStutterDivision(value)
            } else if target == "perform/mode", let m = PerformMode(rawValue: Int(value)) {
                s.setPerformMode(m)
            } else if target == "session/autosort" {
                s.setAutoSort(value > 0.5)
            } else if p.first == "drums" {
                applyDrums(p.dropFirst().map(String.init), value: value, to: s)
            } else if p.first == "auto" {
                applyAuto(p.dropFirst().map(String.init), value: value, to: s)
            } else if p.first == "suggest" {
                s.suggest.handle(p.dropFirst().map(String.init), value: value)
            } else if p.count == 4, p[0] == "dupes", p[1] == "replace", let t = Int(p[2]), let sc = Int(p[3]),
                      ok.contains(t), (0..<SessionController.scenes).contains(sc) {
                // “Swap for a different one” (long press on a clip flagged with ≈).
                s.dupes.replace(SlotID(track: t, scene: sc))
            } else if p.first == "filter" {
                applyFilter(p.dropFirst().map(String.init), value: value, to: s)
            } else if p.first == "seq" {
                s.sequences.handle(p.dropFirst().map(String.init), value: value)
            } else if p.count == 2, p[0] == "section" {
                s.launchSection(String(p[1]))
            } else if target == "session/scale" {
                if ScaleKind.allCases.indices.contains(Int(value)) { s.setScale(ScaleKind.allCases[Int(value)]) }
            } else if p.count == 4, p[0] == "clip", let t = Int(p[1]), let sc = Int(p[2]), ok.contains(t), (0..<SessionController.scenes).contains(sc) {
                // "clip/<pista>/<escena>/degree" (scale degrees) or ".../morph" (crossfade bars), ".../variant" (0: the real one), ".../clone".
                if p[3] == "degree" { s.setDegree(Int(value), for: SlotID(track: t, scene: sc)) }
                if p[3] == "listen" { s.listen(value > 0.5 ? SlotID(track: t, scene: sc) : nil) }
                if p[3] == "variant" { s.setVariant(Int(value), for: SlotID(track: t, scene: sc)) }
                #if os(macOS)
                if p[3] == "clone" { s.cloner.clone(SlotID(track: t, scene: sc)) }
                #endif
                if p[3] == "morph" { s.clipMorph.morph(to: SlotID(track: t, scene: sc), bars: value >= 1 ? Int(value) : nil) }
            } else if p.count == 2, p[0] == "phones", let t = Int(p[1]), ok.contains(t) {
                s.setPhones(t, value > 0.5)
            } else if target == "scape/generate" {
                s.generator.handle(value)
            } else if p.first == "scape" {
                s.scapes.handle(p.dropFirst().map(String.init), value: value)
            } else {
                trace("remote", "parameter with no target", ["target": target, "value": value])
            }
        case .sortByDensity: s.sortByDensity()
        case .stutter(let t, let scene, let on) where ok.contains(t): s.stutter(SlotID(track: t, scene: scene), on: on)
        case .drumHit(let pad, let velocity, let semis): s.drums.hit(pad: pad, velocity: velocity, semis: semis)
        case .drumHold(let pad, let semis, let on): s.drums.hold(pad: pad, semis: semis, on: on)
        case .drumLoop(let pad, let semis, let on): s.drums.loop(pad: pad, semis: semis, on: on)
        case .group(let g): s.applyGroup(g)
        case .scratch(let c): s.scratch.apply(c)
        case .openSession, .saveSession, .syncRequest, .fetchFile:
            return false
        default:
            trace("warn", "command out of range", ["command": "\(command)"])
        }
        return true
    }

    /// `param("drums/…")`: what is changed from the PADS page.
    static func applyDrums(_ p: [String], value: Double, to s: SessionController) {
        let d = s.drums
        switch p.first ?? "" {
        case "kit":
            d.refreshKits()
            let i = Int(value)
            if d.kitNames.indices.contains(i) { d.selectKit(d.kitNames[i]) }
        case "slice" where p.count == 3:
            if let t = Int(p[1]), let sc = Int(p[2]) { d.slice(SlotID(track: t, scene: sc), even: value > 1.5) }
        case "arm" where p.count == 3:
            if let t = Int(p[1]), let sc = Int(p[2]) { d.arm(SlotID(track: t, scene: sc), value > 0.5) }
        case "slicearmed": d.sliceArmed()
        case "tempo": d.setLessonTempo(value > 0.5 ? .lesson : .session)
        case "ramp": d.setLessonRamp(value > 0.5)
        case "record": d.setRecording(value > 0.5)
        case "metronome": d.setMetronome(value > 0.5)
        case "quantize": d.setQuantize(value)
        case "swing": d.setSwing(value)
        case "length": d.setLength(value)
        case "volume": d.setVolume(db: value)
        case "repeat": d.setRepeatDivision(value)
        case "loop": d.setHoldLoop(value > 0)
        case "clear": d.clear()
        case "undo": d.undo()
        case "requantize": d.requantize()
        case "duplicate": d.duplicate()
        case "erase": d.erase(pad: Int(value))
        case "step" where p.count == 3:
            if let step = Int(p[1]), let pad = Int(p[2]) { d.toggleStep(step, pad: pad) }
        case "lesson": value >= 1 ? d.startLesson(Int(value)) : d.stopLesson()
        case "listen": d.setLessonListen(value > 0.5)
        case "open": d.ensureKit()
        default: trace("remote", "pads parameter with no target", ["target": p.joined(separator: "/"), "value": value])
        }
    }
}
