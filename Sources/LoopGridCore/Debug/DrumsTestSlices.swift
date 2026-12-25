import Foundation
import LoopGridRemote

/// `drums-test`, segunda parte: trozos por ataques (cortes, reconstrucción, cambio de tempo) y
/// lecciones (catálogo, dedos, subida de tempo y nota).
extension DrumsTest {
    // MARK: - Material

    /// Un golpe de prueba: 0 bombo, 1 caja, 2 charles. Ataque de 0,2 ms.
    struct Hit {
        var beat: Double
        var kind: Int
        var gain: Float
    }

    /// Loop sintético con los golpes en `hits` sobre un colchón suave (220 Hz a −34 dB), para que
    /// el silencio entre golpes no sea cero. Devuelve el audio y el fotograma de cada golpe.
    static func attackLoop(bpm: Double, beats: Double, hits: [Hit]) -> (buffer: StereoBuffer, frames: [Int]) {
        let fpb = framesPerBeat(bpm)
        let total = Int((beats * fpb).rounded())
        var out = [Float](repeating: 0, count: total)
        for i in 0..<total { out[i] = Float(sin(2 * .pi * 220 * Double(i) / sr)) * 0.02 }
        var rng = Synth.RNG(state: 99)
        let ramp = Int(0.0002 * sr)
        var frames: [Int] = []
        for h in hits {
            let s = Int((h.beat * fpb).rounded())
            frames.append(s)
            var prev: Float = 0
            let len = h.kind == 0 ? Int(0.2 * sr) : (h.kind == 1 ? Int(0.15 * sr) : Int(0.05 * sr))
            for i in 0..<len {
                let t = Double(i) / sr
                var v: Float
                switch h.kind {
                case 0:
                    let f = 50 + 100 * exp(-t * 30)
                    v = Float(sin(2 * .pi * f * t) * exp(-t * 12))
                case 1:
                    v = (rng.next() * 0.6 + Float(sin(2 * .pi * 190 * t)) * 0.3) * Float(exp(-t * 25))
                default:
                    let n = rng.next()
                    v = (n - prev) * 0.5 * Float(exp(-t * 90))
                    prev = n
                }
                let a: Float = i < ramp ? Float(i) / Float(ramp) : 1
                let k = (s + i) % total // el loop da la vuelta: la cola del último cae al principio
                out[k] += v * a * h.gain
            }
        }
        return (StereoBuffer(left: out, right: out, sampleRate: sr), frames)
    }

    /// El loop de los trozos: 12 ataques en 4 tiempos a 120 BPM, cuatro fuera de la rejilla, una
    /// nota fantasma y un flam (dos golpes a 12 ms, que tienen que quedar en un solo trozo).
    static let sliceHits: [Hit] = [
        Hit(beat: 0, kind: 0, gain: 1), Hit(beat: 0, kind: 2, gain: 0.6), Hit(beat: 0.5, kind: 2, gain: 0.6),
        Hit(beat: 0.75, kind: 1, gain: 0.3), Hit(beat: 1, kind: 1, gain: 1), Hit(beat: 1.5, kind: 2, gain: 0.6),
        Hit(beat: 1.62, kind: 0, gain: 0.8), Hit(beat: 2, kind: 0, gain: 1), Hit(beat: 2.024, kind: 1, gain: 0.9),
        Hit(beat: 2.5, kind: 2, gain: 0.6), Hit(beat: 2.83, kind: 2, gain: 0.5), Hit(beat: 3, kind: 1, gain: 1),
        Hit(beat: 3.37, kind: 0, gain: 0.7), Hit(beat: 3.75, kind: 2, gain: 0.5),
    ]

    /// Ataques distintos de `sliceHits` (lo que debería salir), en tiempos.
    static let sliceTruth: [Double] = [0, 0.5, 0.75, 1, 1.5, 1.62, 2, 2.5, 2.83, 3, 3.37, 3.75]

    static func correlation(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        return DSP.pearson(a.prefix(n).map(Double.init), b.prefix(n).map(Double.init))
    }

    /// RMS en ventanas de 2,5 ms.
    static func rmsEnvelope(_ x: [Float]) -> [Float] {
        let w = Int(0.0025 * sr)
        return stride(from: 0, to: x.count - w, by: w).map { a in
            var s: Float = 0
            for i in a..<(a + w) { s += x[i] * x[i] }
            return (s / Float(w)).squareRoot()
        }
    }

    /// Escribe el loop de los trozos y lo carga en la casilla 1·1 de la sesión del `rig`.
    static func loadSliceLoop(_ rig: Rig, dir: URL) -> SlotID? {
        let (buf, _) = attackLoop(bpm: 120, beats: 4, hits: sliceHits)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("trozos prueba 120bpm.wav")
        guard (try? AudioIO.writeWAV(buf, to: url)) != nil else { return nil }
        let id = SlotID(track: 0, scene: 0)
        rig.session.load(url, into: id)
        return rig.session.slot(id).status == .ready ? id : nil
    }

    // MARK: - Trozos

    static func slicesTests(tempDir: URL) -> [CheckResult] {
        var out: [CheckResult] = []

        // T1. Los cortes caen en los ataques (un poco antes, en un cruce por cero) y el flam
        //     queda en un solo trozo.
        do {
            let (buf, _) = attackLoop(bpm: 120, beats: 4, hits: sliceHits)
            let fpb = framesPerBeat(120)
            let r = Slicer.attacks(buf.mono, sampleRate: sr, beatFrames: fpb)
            let truth = sliceTruth.map { Int(($0 * fpb).rounded()) }
            var errs: [Double] = []
            var unmatched = 0
            for t in truth {
                guard let c = r.cuts.min(by: { abs($0 - t) < abs($1 - t) }), abs(c - t) < Int(0.01 * sr) else { unmatched += 1; continue }
                errs.append(Double(c - t) / sr * 1000)
            }
            let worst = errs.map(abs).max() ?? 99
            out.append(CheckResult("trozos: cortes en los ataques", pass: !r.even && r.cuts.count == truth.count && unmatched == 0 && worst <= 2,
                                   value: worst, limit: "≤ 2 ms, \(truth.count) trozos",
                                   "\(r.cuts.count) trozos; error por ataque (ms): \(errs.map { String(format: "%+.2f", $0) }.joined(separator: " "))"))
            let flam = Int((2.024 * fpb).rounded())
            out.append(CheckResult("trozos: el flam (12 ms) no parte trozo", pass: !r.cuts.contains { abs($0 - flam) < Int(0.006 * sr) },
                                   "cortes cerca del 3: \(r.cuts.filter { abs($0 - flam) < Int(0.05 * sr) })"))
            let late = errs.filter { $0 > 0.05 }.count
            out.append(CheckResult("trozos: el corte va antes del golpe", pass: late == 0, value: Double(late), limit: "0 tarde",
                                   "media \(String(format: "%.2f", errs.reduce(0, +) / Double(max(1, errs.count)))) ms"))
        }

        // T2. Muchos golpes (fusas, fuertes y flojos alternos): como mucho 16 trozos, los fuertes.
        do {
            var hits: [Hit] = []
            for k in 0..<32 { hits.append(Hit(beat: Double(k) / 8, kind: k % 2 == 0 ? (k % 4 == 0 ? 0 : 1) : 2, gain: k % 2 == 0 ? 1 : 0.15)) }
            let (buf, frames) = attackLoop(bpm: 120, beats: 4, hits: hits)
            let r = Slicer.attacks(buf.mono, sampleRate: sr, beatFrames: framesPerBeat(120))
            let strong = stride(from: 0, to: 32, by: 2).map { frames[$0] }
            let onStrong = r.cuts.filter { c in strong.contains { abs($0 - c) < Int(0.003 * sr) } }.count
            out.append(CheckResult("trozos: como mucho 16, los golpes fuertes", pass: r.cuts.count == 16 && onStrong == 16,
                                   value: Double(onStrong), limit: "16 de 16", "\(r.cuts.count) trozos en fusas \(r.cuts.map { String(format: "%.2f", Double($0) / (framesPerBeat(120) / 8)) })"))
        }

        // T3. Sin ataques (un tono seguido): 16 partes iguales.
        do {
            let tone = Synth.tone(midi: 57, seconds: 2, sampleRate: sr)
            let r = Slicer.attacks(tone.mono, sampleRate: sr, beatFrames: framesPerBeat(120))
            out.append(CheckResult("trozos: sin ataques, partes iguales", pass: r.even && r.cuts.count == 16, "\(r.cuts.count) trozos"))
        }

        // T4. Por la sesión: armar la casilla, activar, y la lección «Reconstruir» suena como el loop.
        let dir = tempDir.appendingPathComponent("trozos-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let rig = Rig(block: 64)
            rig.mixer.send(.drumVolume(1))
            guard let id = loadSliceLoop(rig, dir: dir), let clip = rig.session.clipBuffer(id) else {
                out.append(CheckResult("trozos: cargar el loop de prueba", pass: false, "no carga"))
                return out
            }
            let d = rig.session.drums
            d.arm(id)
            let armedOK = d.armed == id && RemoteAdapter.drums(rig.session).slices?.armed == [0, 0]
            let activated = d.sliceArmed()
            let n = d.sliceStarts.filter { $0 >= 0 }.count
            out.append(CheckResult("trozos: armar y activar", pass: armedOK && activated && d.armed == nil && d.sliceSource == id && n == sliceTruth.count
                                   && d.kitName.hasPrefix(DrumKits.slicePrefix) && d.padWaves.filter { !$0.isEmpty }.count == n,
                                   "\(n) trozos, banco «\(d.kitName)», formas de onda \(d.padWaves.filter { !$0.isEmpty }.count)"))
            let starts = d.sliceStarts.filter { $0 >= 0 }
            let errBeats = zip(starts, sliceTruth).map { abs($0 - $1) }.max() ?? 9
            out.append(CheckResult("trozos: en el clip de la parrilla, en su sitio", pass: errBeats * 500 <= 3,
                                   value: errBeats * 500, limit: "≤ 3 ms", "inicios \(starts.map { String(format: "%.3f", $0) })"))

            // Demostración de la lección: los pads en el orden original, en su sitio exacto.
            d.setLessonRamp(false)
            d.startLesson(DrumCatalog.sliceLessonID)
            d.setMetronome(false)
            d.setLessonListen(true)
            let fpb = framesPerBeat(120)
            rig.render(Int(fpb * 8))
            let loop2 = Array(rig.out.left[Int(fpb * 4)..<Int(fpb * 8)])
            let orig = (0..<clip.frames).map { clip.left[$0] }
            let corr = correlation(loop2, orig)
            out.append(CheckResult("trozos: la lección en orden reconstruye el loop", pass: d.lesson == DrumCatalog.sliceLessonID && corr >= 0.99,
                                   value: corr, limit: "≥ 0,99", "correlación con el clip de la parrilla"))
        }

        // T5. Tocado con los dedos (golpes en el bloque más cercano, 8 fotogramas): nota 100 % y
        //     el audio casi igual al loop.
        do {
            let rig = Rig(block: 8)
            rig.mixer.send(.drumVolume(1))
            guard let id = loadSliceLoop(rig, dir: dir), let clip = rig.session.clipBuffer(id) else { return out }
            let d = rig.session.drums
            d.slice(id)
            d.setLessonRamp(false)
            d.startLesson(DrumCatalog.sliceLessonID) // parado: arranca y cuenta desde el tiempo 4
            d.setMetronome(false)
            let fpb = framesPerBeat(120)
            let starts = d.sliceStarts.enumerated().filter { $0.element >= 0 }
            for pass in 0..<2 {
                for (pad, b) in starts {
                    let f = Int(((4 + Double(pass) * 4 + b) * fpb / 8).rounded()) * 8
                    rig.until(f)
                    d.hit(pad: pad)
                }
            }
            // Hasta el final de la segunda vuelta (la tercera, sin tocar, aún no cuenta).
            rig.until(Int(fpb * 12) / 8 * 8)
            let s = d.stats
            let loop2 = Array(rig.out.left[Int(fpb * 8)..<Int(fpb * 12)])
            let orig = (0..<clip.frames).map { clip.left[$0] }
            // Muestra a muestra, el ruido de charles y cajas se descorrela con 1-4 muestras de
            // desfase; la envolvente (RMS en 2,5 ms) dice si el loop se oye igual.
            let corr = correlation(loop2, orig)
            let envCorr = correlation(rmsEnvelope(loop2), rmsEnvelope(orig))
            out.append(CheckResult("trozos: con los dedos, nota y sonido", pass: s.score == 100 && s.hits == 2 * starts.count && envCorr >= 0.98,
                                   value: envCorr, limit: "nota 100 %, envolvente ≥ 0,98",
                                   "nota \(s.score) %, aciertos \(s.hits), justos \(s.perfect), sin tocar \(s.missed), de más \(s.extra); "
                                       + "correlación muestra a muestra \(String(format: "%.3f", corr))"))
        }

        // T6. Cambiar el tempo: la parrilla vuelve a estirar el clip y los trozos se recortan
        //     solos en los mismos tiempos; la lección sigue sonando como el loop.
        do {
            let rig = Rig(block: 64)
            rig.mixer.send(.drumVolume(1))
            guard let id = loadSliceLoop(rig, dir: dir) else { return out }
            let d = rig.session.drums
            d.slice(id)
            let before = d.sliceStarts
            rig.session.setBpm(100)
            rig.render(64) // el siguiente `pump` ve el clip nuevo
            guard let clip = rig.session.clipBuffer(id) else { return out }
            d.setLessonRamp(false)
            d.startLesson(DrumCatalog.sliceLessonID)
            d.setMetronome(false)
            d.setLessonListen(true)
            let fpb = framesPerBeat(100)
            let start = rig.out.frames
            rig.render(Int(fpb * 8) + 64)
            // El transporte arrancó en el bloque siguiente a `start`.
            let loop2 = Array(rig.out.left[(start + Int(fpb * 4))..<(start + Int(fpb * 8))])
            let corr = correlation(loop2, (0..<clip.frames).map { clip.left[$0] })
            out.append(CheckResult("trozos: al cambiar el tempo se recortan solos",
                                   pass: d.recutCount == 1 && d.sliceStarts == before && corr >= 0.98 && abs(clip.renderedBpm - 100) < 0.01,
                                   value: corr, limit: "≥ 0,98 a 100 BPM", "recortes \(d.recutCount), clip a \(clip.renderedBpm) BPM"))
        }
        return out
    }

    // MARK: - Lecciones

    /// Reloj de prueba: avanza el `rig` bloque a bloque sabiendo en qué tiempo está (el tempo
    /// puede cambiar entre bloques: la lección lo sube).
    final class Clock {
        let rig: Rig
        var beat = 0.0
        init(_ rig: Rig) { self.rig = rig }

        /// Avanza hasta el bloque cuyo principio está más cerca de `b` y deja ahí el golpe.
        func hit(_ pad: Int, at b: Double) {
            advance(to: b)
            rig.session.drums.hit(pad: pad)
        }

        func advance(to b: Double) {
            while true {
                let step = Double(rig.block) * rig.session.bpm / 60 / DrumsTest.sr
                if beat + step / 2 >= b { return }
                rig.render(rig.block)
                beat += step
            }
        }
    }

    /// Toca `passes` vueltas de la lección `l` (desde el tiempo `start`) con lo que diga `play`
    /// para cada nota: nil = no tocarla; un número = desfase en ms.
    static func perform(_ clock: Clock, lesson l: DrumCatalog.Lesson, start: Double, passes: Int,
                        play: (Int, Int) -> Double? = { _, _ in 0 }, extra: [(beat: Double, pad: Int)] = []) {
        let names = clock.rig.session.drums.padNames
        var events: [(beat: Double, pad: Int, ms: Double)] = []
        for p in 0..<passes {
            for (i, n) in l.notes.enumerated() {
                guard let ms = play(p, i) else { continue }
                events.append((start + Double(p) * l.beats + n.beat, n.pad(names: names), ms))
            }
        }
        // El desfase en ms se pasa a tiempos con el tempo de cada momento (al llegar), y se
        // toca en el orden de los golpes (uno pronto puede ir antes que otro de su mismo tiempo).
        var all = events.map { (beat: $0.beat, pad: $0.pad, ms: $0.ms) } + extra.map { (beat: $0.beat, pad: $0.pad, ms: 0.0) }
        all.sort { $0.beat + $0.ms / 1000 < $1.beat + $1.ms / 1000 }
        for e in all {
            clock.advance(to: e.beat - 0.5)
            let b = e.beat + e.ms / 1000 * clock.rig.session.bpm / 60
            clock.hit(e.pad, at: b)
        }
    }

    static func lessonTests() -> [CheckResult] {
        var out: [CheckResult] = []
        let synth = DrumKits.synth(sampleRate: sr).names

        // L1. Catálogo: 25-30 lecciones por niveles, todas válidas con el banco sintético (pads
        //     que existen, notas dentro del compás, rejillas conocidas, sin notas repetidas).
        do {
            let ls = DrumCatalog.lessons
            var bad: [String] = []
            for l in ls { for p in l.problems(names: synth) { bad.append("\(l.id) \(l.title): \(p)") } }
            let ids = Set(ls.map(\.id))
            let perLevel = (1...DrumCatalog.levels.count).map { DrumCatalog.lessons(level: $0).count }
            let triplets = ls.filter { $0.divisions.contains { abs($0 - 1.0 / 6) < 1e-9 || abs($0 - 1.0 / 3) < 1e-9 } }.count
            out.append(CheckResult("lecciones: todas válidas", pass: bad.isEmpty && ids.count == ls.count && (25...30).contains(ls.count)
                                   && perLevel.allSatisfy { $0 >= 3 } && triplets >= 3,
                                   value: Double(ls.count), limit: "25-30, ≥ 3 por nivel",
                                   bad.isEmpty ? "por nivel \(perLevel), con tresillos \(triplets)" : bad.prefix(6).joined(separator: "; ")))
        }

        // L2. Dedos: cada pad de cada lección tiene mano y dedo, y dos golpes a la vez nunca
        //     piden el mismo dedo de la misma mano.
        do {
            var bad: [String] = []
            for l in DrumCatalog.lessons {
                let f = DrumCatalog.fingering(l, names: synth)
                var at: [Int: [Int]] = [:]
                for n in l.notes {
                    let p = n.pad(names: synth)
                    if f[p] == nil { bad.append("\(l.id): pad \(p + 1) sin dedo") }
                    at[Int((n.beat * 1000).rounded()), default: []].append(p)
                }
                for (_, pads) in at where pads.count > 1 {
                    let used = pads.compactMap { f[$0] }.map { "\($0.hand)\($0.finger)" }
                    if Set(used).count < used.count { bad.append("\(l.id): \(used) a la vez") }
                }
            }
            let rock = DrumCatalog.fingering(DrumCatalog.lesson(3)!, names: synth)
            let hat = DrumCatalog.pad(for: .hatClosed, names: synth), kick = DrumCatalog.pad(for: .kick, names: synth)
            out.append(CheckResult("lecciones: un dedo por pad, sin choques", pass: bad.isEmpty && rock[hat]?.hand == .right && rock[kick]?.hand == .left,
                                   bad.isEmpty ? "rock: charles \(rock[hat]?.title ?? "–"), bombo \(rock[kick]?.title ?? "–")" : bad.prefix(5).joined(separator: "; ")))
        }

        // L3. Subida de tempo: con la sesión a 120 BPM, la lección empieza al 65 % (78) y, tocada
        //     perfecta, sube de 6 en 6 hasta 120; tocada mal (nada), baja; al salir, 120 otra vez.
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            d.setLessonTempo(.session)
            d.setLessonRamp(true)
            d.startLesson(3) // parado: arranca, cuenta desde el tiempo 4
            d.setMetronome(false)
            let startBpm = rig.session.bpm
            let clock = Clock(rig)
            let l = DrumCatalog.lesson(3)!
            var seen: [Double] = [startBpm]
            for p in 0..<18 {
                perform(clock, lesson: l, start: 4 + Double(p) * 4, passes: 1)
                if seen.last != rig.session.bpm { seen.append(rig.session.bpm) }
            }
            clock.advance(to: 4 + 18 * 4 + 0.5)
            if seen.last != rig.session.bpm { seen.append(rig.session.bpm) }
            let top = rig.session.bpm
            let coach = RemoteAdapter.drums(rig.session).coach
            out.append(CheckResult("lecciones: el tempo empieza lento y sube", pass: startBpm == 78 && top == 120 && seen == [78, 84, 90, 96, 102, 108, 114, 120]
                                   && coach?.bpm == 120 && coach?.target == 120,
                                   value: top, limit: "78 → 120", "tempos \(seen.map { Int($0) }), vueltas \(d.passes), nota \(d.stats.score) %"))
            // Cuatro vueltas sin tocar: baja dos escalones.
            clock.advance(to: 4 + 22 * 4 + 0.5)
            let down = rig.session.bpm
            d.stopLesson()
            out.append(CheckResult("lecciones: si va mal, baja; al salir, el tempo de antes", pass: down == 108 && rig.session.bpm == 120,
                                   value: down, limit: "108 y luego 120", "tras 4 vueltas sin tocar \(down), al salir \(rig.session.bpm)"))
            let today = d.progress.first { $0.lesson == 3 && $0.day == DrumController.dayString() }
            out.append(CheckResult("lecciones: progreso del día", pass: today?.bpm == 120 && (today?.passes ?? 0) >= 20 && (today?.score ?? 0) >= 90,
                                   "hoy: nota \(today?.score ?? -1) %, tempo \(today?.bpm ?? -1), vueltas \(today?.passes ?? -1)"))
        }

        // L4. Nota: tres vueltas perfectas del breakbeat (dos compases) dan 100 %.
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            d.setLessonTempo(.lesson)
            d.setLessonRamp(false)
            d.startLesson(8)
            d.setMetronome(false)
            let l = DrumCatalog.lesson(8)!
            let clock = Clock(rig)
            perform(clock, lesson: l, start: 4, passes: 3)
            // Hasta el final de la tercera vuelta: sus notas ya están juzgadas, las de la cuarta
            // aún no (y la tercera se cierra cuando pasa el margen de 120 ms).
            clock.advance(to: 4 + 3 * l.beats)
            let s = d.stats
            let n = l.notes.count * 3
            out.append(CheckResult("lecciones: nota de una vuelta perfecta", pass: rig.session.bpm == 100 && s.hits == n && s.perfect == n && s.missed == 0
                                   && s.extra == 0 && s.score == 100 && d.passes == 2 && d.lastPassScore == 100,
                                   value: Double(s.score), limit: "100 %", "\(s.hits)/\(n) aciertos, \(d.passes) vueltas a \(Int(rig.session.bpm)) BPM"))
            d.stopLesson()
        }

        // L5. Nota con errores conocidos: 5 notas sin tocar, 4 tarde (+40 ms), 2 pronto (−40 ms)
        //     y 3 golpes de más en un pad que no toca (el crash).
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            d.setLessonTempo(.lesson)
            d.setLessonRamp(false)
            d.startLesson(8)
            d.setMetronome(false)
            let l = DrumCatalog.lesson(8)!
            let clock = Clock(rig)
            let skip: Set<Int> = [1, 7, 12, 20, 28], lateSet: Set<Int> = [3, 9, 15, 25], earlySet: Set<Int> = [5, 18]
            let crash = DrumCatalog.pad(for: .crash, names: d.padNames)
            perform(clock, lesson: l, start: 4, passes: 2, play: { p, i in
                guard p == 1 else { return 0 }
                if skip.contains(i) { return nil }
                if lateSet.contains(i) { return 40 }
                if earlySet.contains(i) { return -40 }
                return 0
            }, extra: [(12.375, crash), (14.875, crash), (19.1, crash)])
            clock.advance(to: 4 + 2 * l.beats)
            let s = d.stats
            let n = l.notes.count * 2
            let wantHits = n - 5
            let want = Int((Double(wantHits) / Double(wantHits + 5 + 3) * 100).rounded())
            let kinds = Dictionary(grouping: d.marks, by: \.kind).mapValues(\.count)
            out.append(CheckResult("lecciones: nota con errores", pass: s.hits == wantHits && s.missed == 5 && s.extra == 3 && s.late == 4
                                   && s.early == 2 && s.score == want && kinds[.missed] == 5 && kinds[.extra] == 3,
                                   value: Double(s.score), limit: "= \(want) %",
                                   "aciertos \(s.hits), sin tocar \(s.missed), de más \(s.extra), tarde \(s.late), pronto \(s.early), media \(s.meanMs) ms"))
            d.stopLesson()
        }
        return out
    }
}
