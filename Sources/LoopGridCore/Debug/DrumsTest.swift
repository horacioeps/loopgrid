import Foundation
import LoopGridRemote

/// `drums-test` (y dentro del `selftest`): la página PADS por el mezclador de verdad, sin tarjeta
/// de sonido y midiendo el audio: cuándo suena cada golpe, el patrón grabado, la cuantización,
/// el swing, el choke, REPEAT, los trozos y la nota de las lecciones. Con `outDir`, además,
/// escribe WAV de cada lección tocada con un banco de Ableton para oírlo.
public enum DrumsTest {
    static let sr = 48000.0

    /// Banco de prueba: cada pad es un clic de una muestra con su número de pad como altura,
    /// así se sabe qué pad suena y en qué muestra exacta.
    static func clickKit() -> DrumKitBuffer {
        let bufs: [StereoBuffer?] = (0..<16).map { i in
            var b = StereoBuffer(frames: 2400, sampleRate: sr)
            b.left[0] = Float(i + 1) / 16
            b.right[0] = Float(i + 1) / 16
            return b
        }
        var chokes = [Int](repeating: 0, count: 16)
        chokes[6] = 1
        chokes[10] = 1
        return DrumKitBuffer(name: "clics", buffers: bufs, names: (0..<16).map { "pad \($0)" }, chokes: chokes,
                             semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16), pitched: false)
    }

    /// Mezclador + sesión en diferido. `render(frames)` avanza y bombea los eventos.
    final class Rig {
        let mixer = Mixer(sampleRate: DrumsTest.sr, bpm: 120)
        let session: SessionController
        var out = StereoBuffer(frames: 0, sampleRate: DrumsTest.sr)
        var hits: [(pad: Int, beat: Double, live: Bool, frame: Int)] = []
        let block: Int

        init(block: Int = 64) {
            self.block = block
            session = SessionController(mixer: mixer, synchronous: true)
            session.setQuantum(0)
            session.setMaster(db: 0)
            session.onEvent = { [unowned self] e in
                if case .drumHit(let pad, _, _, let beat, let live) = e { hits.append((pad, beat, live, out.frames)) }
            }
        }

        func render(_ frames: Int) {
            var l = [Float](repeating: 0, count: block), r = l
            var done = 0
            while done < frames {
                let n = min(block, frames - done)
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    mixer.render(frames: n, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out.left += l[0..<n]
                out.right += r[0..<n]
                done += n
                session.pump()
            }
        }

        /// Avanza hasta el fotograma `f` (múltiplo del bloque).
        func until(_ f: Int) { if f > out.frames { render(f - out.frames) } }

        /// Fotogramas donde empieza cada clic (muestra no nula tras silencio) y su valor.
        func clicks(from: Int = 0) -> [(frame: Int, value: Float)] {
            var r: [(Int, Float)] = []
            var i = from
            while i < out.frames {
                if abs(out.left[i]) > 1e-4 {
                    r.append((i, out.left[i]))
                    i += 2000 // los clics duran 2400 de silencio
                } else { i += 1 }
            }
            return r
        }
    }

    static func framesPerBeat(_ bpm: Double = 120) -> Double { 60 / bpm * sr }

    public static func run(outDir: URL? = nil) -> [CheckResult] {
        var out: [CheckResult] = []
        let fpb = framesPerBeat()

        // 1. Un golpe del dedo suena al principio del bloque siguiente, entero y sin retraso.
        do {
            let rig = Rig()
            // Con un banco ya cargado, el golpe no carga el de serie encima de los clics (el de
            // serie es el último elegido: la prueba salía distinta según cuál fuera).
            rig.session.drums.selectKit(DrumKits.synthName)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            rig.render(640)
            rig.session.drums.hit(pad: 2, velocity: 1)
            rig.render(4800)
            let c = rig.clicks()
            out.append(CheckResult("pads: golpe suena en el bloque siguiente", pass: c.first?.frame == 640, value: Double(c.first?.frame ?? -1),
                                   limit: "= 640", "clics \(c.map(\.frame))"))
        }

        // 2. Patrón grabado a mano (pasos): suena justo en la rejilla, vuelta tras vuelta.
        do {
            let rig = Rig(block: 512)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            for step in [0, 4, 8, 12] { d.toggleStep(step, pad: 0) }
            d.toggleStep(6, pad: 3)
            rig.session.play()
            rig.render(Int(fpb * 8) - 100)
            let c = rig.clicks().map(\.frame)
            let expected = [0, 1, 1.5, 2, 3, 4, 5, 5.5, 6, 7].map { Int(($0 * fpb).rounded()) }
            let err = zip(c, expected).map { abs($0 - $1) }.max() ?? 99
            out.append(CheckResult("pads: patrón en la rejilla (2 vueltas)", pass: c.count == expected.count && err <= 1,
                                   value: Double(err), limit: "≤ 1 fotograma", "\(c.count) clics, esperados \(expected.count)"))
        }

        // 3. Grabar con cuantización a 1/16: un golpe 20 ms pronto se graba en su sitio, no suena
        //    dos veces en la misma vuelta y en la siguiente cae en la rejilla.
        do {
            let rig = Rig()
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            d.setQuantize(0.25)
            d.setRecording(true) // arranca el transporte
            let early = Int((1.0 * fpb - 0.020 * sr) / 64) * 64 // ~20 ms antes del tiempo 2
            rig.until(early)
            d.hit(pad: 5, velocity: 1)
            rig.render(Int(fpb * 4.5))
            let c = rig.clicks().map(\.frame)
            let note = d.notes.first
            out.append(CheckResult("pads: grabado cuantizado a 1/16", pass: d.notes.count == 1 && note?.pos == 1.0 && note?.pad == 5,
                                   value: note?.pos, limit: "pos 1.0", "notas \(d.notes)"))
            let pad5 = rig.hits.filter { $0.pad == 5 }
            let secondPass = pad5.filter { !$0.live }.map(\.beat)
            out.append(CheckResult("pads: sin doble golpe al grabar pronto", pass: pad5.count == 2 && secondPass == [5.0],
                                   "golpes del pad 5: \(pad5.map { ($0.live ? "dedo " : "patrón ") + String(format: "%.3f", $0.beat) }); clics \(c.count)"))
            d.setRecording(false)
            d.undo()
            out.append(CheckResult("pads: deshacer quita la vuelta grabada", pass: d.notes.isEmpty, "notas \(d.notes.count)"))
        }

        // 3b. Pulsar REC con todo parado y tocar enseguida (lo que hace un dedo): el golpe se graba,
        //     aunque llegue adelantado al primer tiempo (por la red), en el principio del patrón.
        do {
            let rig = Rig()
            rig.mixer.send(.drumKit(clickKit()))
            let d = rig.session.drums
            d.toggleStep(4, pad: 2)
            d.setRecording(true)
            d.hit(pad: 0, velocity: 0.9, latencyMs: 8)
            rig.render(Int(fpb * 0.6))
            d.hit(pad: 6, velocity: 0.9)
            rig.render(Int(fpb))
            let pos = d.notes.map { "\($0.pad)@\($0.pos)" }
            out.append(CheckResult("pads: REC desde parado y golpe enseguida", pass: d.notes.count == 3 && d.recording,
                                   "notas \(pos), grabando \(d.recording)"))
            d.setRecording(false)
            d.undo()
            out.append(CheckResult("pads: deshacer quita los dos golpes de la vuelta", pass: d.notes.count == 1, "notas \(d.notes.count)"))
        }

        // 4. Swing: las semicorcheas pares se retrasan swing × 1/12 de tiempo.
        do {
            let rig = Rig(block: 512)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            d.toggleStep(0, pad: 0)
            d.toggleStep(1, pad: 0)
            d.setSwing(0.5)
            rig.session.play()
            rig.render(Int(fpb) + 10)
            let c = rig.clicks().map(\.frame)
            let want = Int(((0.25 + 0.5 * 0.25 / 3) * fpb).rounded())
            out.append(CheckResult("pads: swing 50 %", pass: c.count == 2 && abs(c[1] - want) <= 1, value: Double(c.count == 2 ? c[1] : -1),
                                   limit: "\(want) ± 1", "clics \(c)"))
        }

        // 5. Choke: el charles cerrado corta el abierto en ~6 ms.
        do {
            let m = Mixer(sampleRate: sr)
            m.send(.drumVolume(1))
            m.send(.setMaster(gain: 1))
            var tone = StereoBuffer(frames: Int(sr), sampleRate: sr)
            for i in 0..<tone.frames { tone.left[i] = Float(sin(Double(i) * 0.05)) * 0.5; tone.right[i] = tone.left[i] }
            var bufs = [StereoBuffer?](repeating: nil, count: 16)
            bufs[10] = tone
            bufs[6] = StereoBuffer(frames: 10, sampleRate: sr) // cerrado: silencio corto
            var chokes = [Int](repeating: 0, count: 16)
            chokes[6] = 1
            chokes[10] = 1
            m.send(.drumKit(DrumKitBuffer(name: "choke", buffers: bufs, names: Array(repeating: "x", count: 16), chokes: chokes,
                                          semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16), pitched: false)))
            var l = [Float](repeating: 0, count: 4800), r = l
            m.send(.drumHit(pad: 10, velocity: 1, semis: 0, early: 0))
            l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in m.render(frames: 4800, left: a.baseAddress!, right: b.baseAddress!) } }
            let before = l[2000..<4800].map(abs).max() ?? 0
            m.send(.drumHit(pad: 6, velocity: 1, semis: 0, early: 0))
            l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in m.render(frames: 4800, left: a.baseAddress!, right: b.baseAddress!) } }
            let after = l[Int(0.008 * sr)..<4800].map(abs).max() ?? 1
            out.append(CheckResult("pads: choke del charles", pass: before > 0.1 && after < 1e-4, value: Double(after), limit: "< 1e-4 a 8 ms",
                                   "abierto antes \(before)"))
        }

        // 6. REPEAT: un pad mantenido suena cada 1/16 en la rejilla.
        do {
            let rig = Rig(block: 256)
            rig.mixer.send(.drumKit(clickKit()))
            rig.mixer.send(.drumVolume(1))
            let d = rig.session.drums
            d.setRepeatDivision(0.25)
            rig.session.play()
            rig.until(Int(fpb * 0.6) / 256 * 256)
            d.hold(pad: 1, on: true)
            rig.until(Int(fpb * 1.6) / 256 * 256)
            d.hold(pad: 1, on: false)
            rig.render(Int(fpb))
            let rep = rig.hits.filter { $0.pad == 1 }.map(\.beat)
            out.append(CheckResult("pads: REPEAT a 1/16", pass: rep == [0.75, 1.0, 1.25, 1.5], "golpes en \(rep)"))
        }

        // 6 bis. LOOP: un pad mantenido suena entero, vuelve a empezar en la muestra justa y calla al soltar.
        do {
            func toneRig(_ block: Int) -> Rig {
                let rig = Rig(block: block)
                var bufs = [StereoBuffer?](repeating: nil, count: 16)
                // Un clic al principio y otro en la última muestra: así se ve que no se come ninguna.
                var b = StereoBuffer(frames: 5000, sampleRate: sr)
                b.left[0] = 0.5; b.left[4999] = 0.25
                b.right = b.left
                bufs[1] = b
                rig.mixer.send(.drumKit(DrumKitBuffer(name: "loop", buffers: bufs, names: Array(repeating: "x", count: 16), chokes: Array(repeating: 1, count: 16),
                                                      semis: Array(repeating: 0, count: 16), gains: Array(repeating: 1, count: 16), pitched: false)))
                rig.mixer.send(.drumVolume(1))
                rig.render(block * 40)
                return rig
            }
            var ok = true, seen = ""
            for block in [64, 256, 512] {
                let rig = toneRig(block), t0 = rig.out.frames
                rig.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: true))
                rig.render(5000 * 4 / block * block)
                rig.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: false))
                let t1 = rig.out.frames
                rig.render(block * 40)
                let c = (t0..<rig.out.frames).filter { abs(rig.out.left[$0]) > 1e-4 }.map { $0 - t0 }
                ok = ok && Array(c.prefix(6)) == [0, 4999, 5000, 9999, 10000, 14999] && !c.contains { $0 > t1 - t0 + 400 } && rig.hits.filter { $0.pad == 1 }.count >= 3
                seen = "\(c.prefix(12))"
            }
            out.append(CheckResult("pads: LOOP repite de principio a fin, muestra a muestra, y calla al soltar", pass: ok, seen))
            let tap = toneRig(256), t0 = tap.out.frames
            tap.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: true))
            tap.render(512)
            tap.mixer.send(.drumLoop(pad: 1, velocity: 1, semis: 0, on: false))
            tap.render(256 * 60)
            let c = (t0..<tap.out.frames).filter { abs(tap.out.left[$0]) > 1e-4 }.map { $0 - t0 }
            out.append(CheckResult("pads: LOOP con un toque corto suena una vez y entero", pass: c.first == 0 && !c.contains { $0 >= 5000 } && tap.hits.count == 1, "\(c.prefix(12))"))
        }

        // 7. Trozos: 16 partes que juntas son el clip entero.
        do {
            var loop = StereoBuffer(frames: Int(fpb * 4), sampleRate: sr)
            for i in 0..<loop.frames { loop.left[i] = 0.3; loop.right[i] = 0.3 }
            let clip = ClipBuffer(loop, isLoop: true, beats: 4, renderedBpm: 120, label: "loop")
            let k = DrumKits.slices(of: clip, name: "loop", sampleRate: sr)
            let total = k.pads.compactMap { $0?.frames }.reduce(0, +)
            out.append(CheckResult("pads: 16 trozos del clip", pass: k.pads.compactMap { $0 }.count == 16 && total == loop.frames,
                                   value: Double(total), limit: "= \(loop.frames)", "trozo 1: \(k.pads[0]?.frames ?? 0) fotogramas"))
        }

        // 8. Lección: tocar justo da 100 %; 40 ms tarde cuenta como tarde; lo que no se toca, fallo.
        do {
            let rig = Rig(block: 64)
            let d = rig.session.drums
            d.selectKit(DrumKits.synthName)
            // Al tempo de la lección y sin subida (la subida se prueba en `lessonTests`).
            d.setLessonTempo(.lesson)
            d.setLessonRamp(false)
            d.startLesson(1) // bombo a negras, 90 BPM, arranca el transporte; cuenta desde el compás 2
            let f90 = framesPerBeat(90)
            let kick = DrumCatalog.pad(for: .kick, names: d.padNames)
            func hitAt(_ beat: Double) {
                rig.until(Int((beat * f90 / 64).rounded()) * 64)
                d.hit(pad: kick)
            }
            for b in 4..<8 { hitAt(Double(b)) }      // compás 2: justo
            for b in 8..<12 { hitAt(Double(b) + 0.06) } // compás 3: ~40 ms tarde
            rig.until(Int(16.1 * f90))               // compás 4: nada
            let s = d.stats
            out.append(CheckResult("pads: lección, aciertos y tarde", pass: s.hits == 8 && s.perfect == 4 && s.late == 4 && s.extra == 0,
                                   value: Double(s.hits), limit: "8 aciertos, 4 justos, 4 tarde",
                                   "aciertos \(s.hits), justos \(s.perfect), pronto \(s.early), tarde \(s.late), sobran \(s.extra), media \(s.meanMs) ms"))
            out.append(CheckResult("pads: lección, notas sin tocar", pass: s.missed == 4, value: Double(s.missed), limit: "= 4",
                                   "nota \(s.score) %"))
            d.stopLesson()
        }

        // 9. Metrónomo: un clic por tiempo, el primero del compás más agudo.
        do {
            let rig = Rig(block: 512)
            rig.session.drums.setMetronome(true)
            rig.session.play()
            rig.render(Int(fpb * 4) + 600)
            var starts: [Int] = []
            var i = 0
            while i < rig.out.frames {
                if abs(rig.out.left[i]) > 1e-3 { starts.append(i); i += Int(0.05 * sr) } else { i += 1 }
            }
            let want = (0...4).map { Int((Double($0) * fpb).rounded()) }
            out.append(CheckResult("pads: metrónomo a negras", pass: starts.count == 5 && zip(starts, want).allSatisfy { abs($0 - $1) <= 2 },
                                   "clics en \(starts)"))
        }

        // 10. Banco sintético: 16 pads con sonido y el bombo con altura grave.
        do {
            let k = DrumKits.synth(sampleRate: sr)
            let n = k.pads.compactMap { $0 }.count
            out.append(CheckResult("pads: banco sintético", pass: n == 16, value: Double(n), limit: "= 16",
                                   "alturas: \(k.pitches.prefix(4).map { $0.map { String(format: "%.1f", $0) } ?? "–" })"))
        }

        // 11. Bancos de Ableton (si están importados): se leen, y cada lección suena con ellos (WAV).
        if let outDir {
            let names = DrumKits.names().filter { $0 != DrumKits.synthName }
            if names.isEmpty {
                out.append(CheckResult("pads: bancos de Ableton", pass: true, "no hay bancos en \(DrumKits.directory.path) (scripts/kits_from_ableton.py)"))
            }
            var bad: [String] = []
            for name in names {
                guard let k = try? DrumKits.load(name, sampleRate: sr) else { bad.append(name); continue }
                if k.pads.compactMap({ $0 }).count < 8 { bad.append(name) }
            }
            if !names.isEmpty {
                out.append(CheckResult("pads: bancos de Ableton legibles", pass: bad.isEmpty, value: Double(names.count - bad.count),
                                       limit: "\(names.count)", bad.isEmpty ? "todos" : "fallan \(bad)"))
            }
            let kitName = names.first { $0 == "808 Core Kit" } ?? names.first ?? DrumKits.synthName
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            var written = 0
            var peaks: [String] = []
            for lesson in DrumCatalog.lessons {
                let m = Mixer(sampleRate: sr, bpm: lesson.bpm)
                let s = SessionController(mixer: m, synchronous: true)
                s.setBpm(lesson.bpm)
                s.setMaster(db: 0)
                s.drums.selectKit(kitName)
                s.drums.setLessonTempo(.lesson)
                s.drums.setLessonRamp(false)
                s.drums.startLesson(lesson.id)
                s.drums.setLessonListen(true)
                s.drums.setMetronome(false)
                let total = Int(lesson.beats * 2 * framesPerBeat(lesson.bpm)) + Int(sr)
                var buf = StereoBuffer(frames: total, sampleRate: sr)
                buf.left.withUnsafeMutableBufferPointer { l in buf.right.withUnsafeMutableBufferPointer { r in
                    var done = 0
                    while done < total {
                        let n = min(512, total - done)
                        m.render(frames: n, left: l.baseAddress! + done, right: r.baseAddress! + done)
                        done += n
                        s.pump()
                    }
                } }
                let peak = max(buf.left.map(abs).max() ?? 0, buf.right.map(abs).max() ?? 0)
                peaks.append(String(format: "%.2f", peak))
                let safeName = lesson.title.replacingOccurrences(of: "/", with: "-")
                let file = "\(kitName) - \(String(format: "%02d", lesson.id)) \(safeName).wav"
                if (try? AudioIO.writeWAV(buf, to: outDir.appendingPathComponent(file))) != nil, peak > 0.05 {
                    written += 1
                }
            }
            out.append(CheckResult("pads: lecciones suenan con \(kitName)", pass: written == DrumCatalog.lessons.count,
                                   value: Double(written), limit: "= \(DrumCatalog.lessons.count)",
                                   "picos \(peaks.joined(separator: " ")) → \(outDir.path)"))
        }

        // 12. Trozos por ataques y lecciones (v33): `DrumsTestSlices.swift`.
        out += slicesTests(tempDir: FileManager.default.temporaryDirectory)
        out += lessonTests()
        return out
    }
}
