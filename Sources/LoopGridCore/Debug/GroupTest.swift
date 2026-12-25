import Foundation
import LoopGridRemote

/// SELEC medido: varias casillas a la vez, por el mismo camino que la app (`applyGroup`).
/// Cuatro loops distintos de 2 compases a 120 BPM en las pistas 1-4, escena 1.
extension EffectsTest {
    static func groupChecks() -> [CheckResult] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("loopgrid-selec-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var rng = Synth.RNG(state: 11)
        let hiss = (0..<Int(4 * sr)).map { _ in rng.next() * 0.2 }
        let sources: [(String, StereoBuffer)] = [
            ("drums 120 bpm.wav", Synth.drums(bpm: 120, bars: 2, sampleRate: sr)),
            ("chords 120 bpm Am.wav", Synth.chords(key: MusicalKey.parse("Am")!, bpm: 120, bars: 2, sampleRate: sr)),
            ("chords 120 bpm Eb.wav", Synth.chords(key: MusicalKey.parse("Eb")!, bpm: 120, bars: 2, sampleRate: sr)),
            ("noise 120 bpm.wav", StereoBuffer(left: hiss, right: hiss, sampleRate: sr)),
        ]
        var files: [URL] = []
        for (name, b) in sources {
            let url = dir.appendingPathComponent(name)
            guard (try? AudioIO.writeWAV(b, to: url)) != nil else {
                return [CheckResult("SELEC: preparar loops", pass: false, "no se pudo escribir \(url.path)")]
            }
            files.append(url)
        }
        let all = (0..<4).map { GroupCommand.Cell(track: $0, scene: 0) }

        /// Una sesión nueva con los cuatro loops. Bloques de 10 ms; `at` dice qué hacer antes de cada bloque.
        struct Pass {
            var out: [Float] = []
            var events: [MixerEvent] = []
            var session: SessionController
        }
        func run(blocks: Int, volumes: [Double] = [0, 0, 0, 0], master: Double = -12,
                 _ at: (Int, SessionController) -> Void) -> Pass {
            let s = SessionController(mixer: Mixer(sampleRate: sr), synchronous: true)
            s.setMaster(db: master)
            for (t, url) in files.enumerated() {
                s.load(url, into: SlotID(track: t, scene: 0), kindOverride: .loop, autoPitch: false)
                s.setVolume(t, db: volumes[t])
            }
            var pass = Pass(session: s)
            s.onEvent = { pass.events.append($0) }
            var l = [Float](repeating: 0, count: 480), r = l
            for b in 0..<blocks {
                at(b, s)
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    s.mixer.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                pass.out += l
                s.pump()
            }
            return pass
        }
        var out: [CheckResult] = []
        let probe = run(blocks: 1) { _, _ in }.session
        let beats = (0..<4).map { probe.clipBuffer(SlotID(track: $0, scene: 0))?.beats ?? -1 }
        out.append(CheckResult("SELEC: cuatro loops listos", pass: beats.allSatisfy { $0 == 8 }, value: beats.min(),
                               limit: "8 tiempos cada uno", "tiempos: \(beats)"))
        guard beats.allSatisfy({ $0 == 8 }) else { return out }

        // 1. Lanzar juntas: con la pista 1 sonando desde el tiempo 0, a mitad de compás se lanzan
        // las otras tres; tienen que arrancar las tres en la misma muestra, la del compás siguiente.
        let launch = run(blocks: 50 + 430) { b, s in
            if b == 50 { s.launch(SlotID(track: 0, scene: 0)) }
            if b == 50 + 130 { s.applyGroup(GroupCommand(.launch, Array(all[1...]))) }
            if b == 50 + 230 { s.applyGroup(GroupCommand(.stop, Array(all[0...2]))) }
        }
        var starts: [Int: Int64] = [:], stops: [Int: Int64] = [:]
        var t0Frame: Int64 = -1
        for e in launch.events {
            if case .clipStarted(let t, _, _, let f) = e { if t == 0 { t0Frame = f } else { starts[t] = f } }
            if case .clipStopped(let t, _, _, let f, let reason) = e, reason == .stopped { stops[t] = f }
        }
        let bar = Int64(2 * sr)
        let startSet = Set(starts.values)
        out.append(CheckResult("SELEC: lanzar juntas, alineadas", pass: starts.count == 3 && startSet == [t0Frame + bar],
                               value: Double((startSet.max() ?? 0) - (startSet.min() ?? 0)), limit: "0 muestras entre pistas",
                               "pistas 2-4 lanzadas a 1,3 s del compás: arrancan en \(starts.sorted { $0.key < $1.key }.map { $0.value - t0Frame }) "
                                   + "muestras (compás = \(bar))"))
        // A los 2,3 s (tiempo 4,6) se paran juntas las pistas 1-3 en el compás siguiente (tiempo 8); la 4 sigue.
        let stopSet = Set(stops.values)
        out.append(CheckResult("SELEC: parar juntas, en su compás", pass: stops.count == 3 && stopSet == [t0Frame + 2 * bar]
                                   && stops[3] == nil && launch.session.playingSlot[3] == 0,
                               value: Double((stopSet.max() ?? 0) - (stopSet.min() ?? 0)), limit: "0 muestras, en el compás",
                               "paradas en \(stops.sorted { $0.key < $1.key }.map { $0.value - t0Frame }); la pista 4 sigue"))

        // 2. Variación en las cuatro a la vez. El master va a -12 dB para que la suma sea lineal:
        // lo que cambia el grupo tiene que ser la suma exacta de lo que cambia cada pista sola con
        // su pad (el stutter de siempre) en la misma muestra. Si una pista empezara un bloque
        // tarde, la diferencia saltaría (el control lo comprueba).
        let pressAt = 50 + 101, releaseAt = 50 + 250, blocks = 450
        func perform(_ mode: PerformMode, division: Double, single: Int? = nil, late: Int? = nil) -> [Float] {
            run(blocks: blocks) { b, s in
                if b == 0 { s.setPerformMode(mode); s.setStutterDivision(division) }
                if b == 50 { s.applyGroup(GroupCommand(.launch, all)) }
                if let k = single {
                    if b == pressAt + (late == k ? 1 : 0) { s.stutter(SlotID(track: k, scene: 0), on: true) }
                    if b == releaseAt { s.stutter(SlotID(track: k, scene: 0), on: false) }
                } else {
                    if b == pressAt { s.applyGroup(GroupCommand(.perform, all)) }
                    if b == releaseAt { s.applyGroup(GroupCommand(.release, all)) }
                }
            }.out
        }
        let normal = run(blocks: blocks) { b, s in if b == 50 { s.applyGroup(GroupCommand(.launch, all)) } }.out
        func firstChange(_ x: [Float]) -> Int { x.indices.first { abs(x[$0] - normal[$0]) > 1e-6 } ?? -1 }
        var normalJump: Float = 0
        for i in 1..<normal.count { normalJump = max(normalJump, abs(normal[i] - normal[i - 1])) }
        let press = pressAt * 480, release = releaseAt * 480

        for (mode, div, label) in [(PerformMode.stutter, 0.25, "stutter 1/16"), (.backwards, 0.5, "reordenar al revés 1/8"),
                                   (.halfTime, 0.25, "half-time")] {
            let group = perform(mode, division: div)
            let singles = (0..<4).map { perform(mode, division: div, single: $0) }
            func residual(_ parts: [[Float]]) -> Double {
                var worst = 0.0, size = 0.0
                for i in 0..<normal.count {
                    let g = Double(group[i] - normal[i])
                    let sum = parts.reduce(0.0) { $0 + Double($1[i] - normal[i]) }
                    worst = max(worst, abs(g - sum))
                    size = max(size, abs(g))
                }
                return worst / max(size, 1e-9)
            }
            let res = residual(singles)
            let onsets = singles.map(firstChange)
            out.append(CheckResult("SELEC: \(label) en 4 pistas, misma muestra", pass: res < 1e-4,
                                   value: res, limit: "< 1e-4 de diferencia",
                                   "grupo = suma de las 4 pistas con su pad; primer cambio de cada una a \(onsets.map { $0 - press }) muestras de la pulsación"))
            if mode == .stutter {
                // Control: la misma suma con una pista un bloque (10 ms) tarde tiene que suspender.
                var shifted = singles
                shifted[2] = perform(mode, division: div, single: 2, late: 2)
                let bad = residual(shifted)
                out.append(CheckResult("SELEC: control, una pista 10 ms tarde se nota", pass: bad > 0.05, value: bad, limit: "> 0.05",
                                       "la misma comparación con la pista 3 pulsada un bloque después"))
            }
            // Al quitar la variación: sin clics y, pasado el fundido, igual que si no se hubiera tocado.
            var jump: Float = 0
            for i in (press - 960)..<(release + 4800) { jump = max(jump, abs(group[i] - group[i - 1])) }
            let after = (release + 2400)..<normal.count
            let back = after.map { Double(abs(group[$0] - normal[$0])) }.max() ?? 1
            out.append(CheckResult("SELEC: \(label), al quitarla vuelve a tempo sin clic", pass: back < 1e-5 && jump <= normalJump * 1.5 + 0.02,
                                   value: back, limit: "< 1e-5 a partir de 50 ms, salto como el loop",
                                   String(format: "salto máximo %.3f (loop sin tocar %.3f)", jump, normalJump)))
        }

        // FIJO: con la variación enganchada, cambiar el tamaño cambia las cuatro pistas a la vez.
        do {
            let fixed = run(blocks: blocks) { b, s in
                if b == 50 { s.applyGroup(GroupCommand(.launch, all)) }
                if b == pressAt { s.applyGroup(GroupCommand(.perform, all)) }
                if b == pressAt + 60 { s.setStutterDivision(0.125) }
                if b == releaseAt { s.applyGroup(GroupCommand(.release, all)) }
            }.out
            let singles = (0..<4).map { k in
                run(blocks: blocks) { b, s in
                    if b == 50 { s.applyGroup(GroupCommand(.launch, all)) }
                    if b == pressAt { s.stutter(SlotID(track: k, scene: 0), on: true) }
                    if b == pressAt + 60 { s.setStutterDivision(0.125) }
                    if b == releaseAt { s.stutter(SlotID(track: k, scene: 0), on: false) }
                }.out
            }
            var worst = 0.0, size = 0.0
            for i in 0..<normal.count {
                let g = Double(fixed[i] - normal[i])
                worst = max(worst, abs(g - singles.reduce(0.0) { $0 + Double($1[i] - normal[i]) }))
                size = max(size, abs(g))
            }
            out.append(CheckResult("SELEC: FIJO y cambio de tamaño, las 4 a la vez", pass: worst / max(size, 1e-9) < 1e-4,
                                   value: worst / max(size, 1e-9), limit: "< 1e-4", "de 1/16 a 1/32 a mitad, con la variación enganchada"))
        }

        // 3. Efecto: el mismo en las pistas del grupo, en el hueco que ya lo tiene o en uno libre.
        do {
            let s = run(blocks: 1) { _, _ in }.session
            s.applyGroup(GroupCommand(.effect, [all[0], all[2]], kind: EffectKind.filter.rawValue, amount: 0.6, slot: 2,
                                      avoid: EffectKind.phaser.rawValue))
            s.applyGroup(GroupCommand(.effect, [all[0], all[2]], kind: EffectKind.phaser.rawValue, amount: 0.3, slot: 1,
                                      avoid: EffectKind.filter.rawValue))
            s.applyGroup(GroupCommand(.effect, [all[2]], kind: EffectKind.chorus.rawValue, amount: 0.9, slot: 2,
                                      avoid: EffectKind.reverb.rawValue))
            let e = s.effects
            let ok = e[0][0] == EffectSetting(kind: .filter, amount: 0.6) && e[2][0] == EffectSetting(kind: .filter, amount: 0.6)
                && e[0][1] == EffectSetting(kind: .phaser, amount: 0.3) && e[2][1].kind == .chorus
                && e[2][2] == EffectSetting(kind: .reverb, amount: 0) && e[1] == EffectSetting.defaults
            out.append(CheckResult("SELEC: efecto en los huecos de cada pista", pass: ok,
                                   "pista 1: \(e[0].map { "\($0.kind.title) \($0.amount)" }); pista 3: \(e[2].map { "\($0.kind.title) \($0.amount)" }); "
                                       + "la 2, sin tocar"))
        }
        do {
            // Filtro a tope en el grupo (pistas 1 y 4): sin agudos en esas, la 3 igual.
            func lone(_ t: Int, filtered: Bool) -> [Float] {
                var v = [-60.0, -60, -60, -60]
                v[t] = 0
                return run(blocks: 200, volumes: v) { b, s in
                    if b == 0, filtered {
                        s.applyGroup(GroupCommand(.effect, [all[0], all[3]], kind: EffectKind.filter.rawValue, amount: 1, slot: 2))
                    }
                    if b == 50 { s.applyGroup(GroupCommand(.launch, all)) }
                }.out
            }
            func hf(_ x: [Float]) -> Double { db(band(x, from: Int(0.8 * sr), lo: 2000, hi: 20000)) }
            let cut4 = hf(lone(3, filtered: true)) - hf(lone(3, filtered: false))
            let cut1 = hf(lone(0, filtered: true)) - hf(lone(0, filtered: false))
            let same3 = hf(lone(2, filtered: true)) - hf(lone(2, filtered: false))
            out.append(CheckResult("SELEC: filtro de grupo a tope", pass: cut4 < -25 && cut1 < -15 && abs(same3) < 0.01, value: cut4,
                                   limit: "< -25 dB (ruido), < -15 dB (batería), fuera del grupo igual",
                                   String(format: "agudos: pista 4 %.1f dB, pista 1 %.1f dB, pista 3 (fuera) %+.2f dB", cut4, cut1, same3)))
        }

        // 4. La selección (igual en el Mac y en el iPad) y su orden por la red.
        var sel = GroupSelection()
        _ = sel.toggle(track: 0, scene: 2)
        _ = sel.toggle(track: 3, scene: 1)
        _ = sel.toggle(track: 0, scene: 5) // misma pista: mueve la marca
        let held = sel.hold(true)
        let addWhileHeld = sel.toggle(track: 5, scene: 0)
        let latch = sel.setLatched(true)
        let releaseHeld = sel.hold(false)
        let unlatch = sel.setLatched(false)
        let cleared = sel.clear()
        let selOK = held == [GroupCommand(.perform, [.init(track: 0, scene: 5), .init(track: 3, scene: 1)])]
            && addWhileHeld == [GroupCommand(.perform, [.init(track: 5, scene: 0)])] && latch.isEmpty && releaseHeld.isEmpty
            && unlatch == [GroupCommand(.release, [.init(track: 0, scene: 5), .init(track: 3, scene: 1), .init(track: 5, scene: 0)])]
            && cleared.isEmpty && sel.isEmpty
        out.append(CheckResult("SELEC: marcar, VARIAR y FIJO", pass: selOK,
                               "una casilla por pista; con FIJO, soltar VARIAR no la quita; quitar FIJO, sí"))
        let msg = RemoteMessage.command(.group(GroupCommand(.effect, all, kind: 7, amount: 0.25, slot: 2, avoid: 3)))
        let back = msg.encoded().flatMap { RemoteMessage.decode($0.dropLast()) }
        out.append(CheckResult("SELEC: orden por la red", pass: back == msg, "\(msg.encoded()?.count ?? 0) bytes"))
        return out
    }
}
