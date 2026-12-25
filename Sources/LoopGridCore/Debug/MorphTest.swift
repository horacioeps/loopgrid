import Foundation
import LoopGridRemote

/// Pruebas de MORPHING (en `scapes-test`, en el selftest y solas en `morph-test`): el fundido
/// cruzado del mezclador medido en un render en diferido, con senos sostenidos (cualquier corte se
/// mide como clic y cada clip se puede oír por separado con su frecuencia): sin clics, potencia
/// estable, al final solo B y en fase, el crossfader a mano a 0,5 deja A y B a −3 dB, los
/// intermedios del camino suenan en su sitio, otro morphing a medias sale de donde iba, cortar y
/// lanzar a mano en mitad. Lo de la sesión (paisajes, travesía, protocolo) va en `session`.
public enum MorphTest {
    static let sr = 48000.0
    /// A 120 bpm y 48 kHz, un tiempo son 24 000 muestras.
    static let beat = 24000

    /// Mezclador solo, con lo que sale y los eventos.
    final class Rig {
        let m = Mixer(sampleRate: MorphTest.sr, bpm: 120)
        var l: [Float] = []
        var r: [Float] = []
        var events: [MixerEvent] = []
        var block = 480

        func run(beats: Double, each: ((Int) -> Void)? = nil) {
            let n = Int(beats * Double(MorphTest.beat))
            var bl = [Float](repeating: 0, count: 4096), br = bl
            var done = 0
            while done < n {
                let k = min(block, n - done)
                each?(l.count)
                bl.withUnsafeMutableBufferPointer { lp in
                    br.withUnsafeMutableBufferPointer { rp in m.render(frames: k, left: lp.baseAddress!, right: rp.baseAddress!) }
                }
                l += bl[0..<k]
                r += br[0..<k]
                while let e = m.events.pop() { events.append(e) }
                m.drainRetired()
                done += k
            }
        }

        var ended: [(id: Int, step: Int)] {
            events.compactMap { if case .morphEnded(let id, let s) = $0 { return (id, s) }; return nil }
        }

        /// Casillas que arrancan en la pista, en orden.
        func started(_ track: Int) -> [Int] {
            events.compactMap { if case .clipStarted(let t, let s, _, _) = $0, t == track { return s }; return nil }
        }
    }

    static func sine(_ hz: Double) -> ClipBuffer {
        ClipBuffer(TravelTest.pad([hz], seconds: 4, sampleRate: sr), isLoop: true, beats: 8, renderedBpm: 120, label: "\(Int(hz)) Hz")
    }

    /// Amplitud de un seno de `hz` en `x[range]` (con ciclos enteros en la ventana, exacta).
    static func amp(_ x: [Float], _ range: Range<Int>, _ hz: Double) -> Double {
        var re = 0.0, im = 0.0
        let w = 2 * Double.pi * hz / sr
        for i in range {
            re += Double(x[i]) * cos(w * Double(i))
            im += Double(x[i]) * sin(w * Double(i))
        }
        return 2 * (re * re + im * im).squareRoot() / Double(max(1, range.count))
    }

    static func rms(_ x: [Float], _ range: Range<Int>) -> Double {
        var s = 0.0
        for i in range { s += Double(x[i]) * Double(x[i]) }
        return (s / Double(max(1, range.count))).squareRoot()
    }

    static func db(_ x: Double) -> Double { 20 * log10(max(1e-9, x)) }

    /// Peor desviación (dB) de la potencia en ventanas de 100 ms frente a `ref`.
    static func powerSwing(_ x: [Float], from: Int, to: Int, ref: Double) -> (lo: Double, hi: Double) {
        var lo = 0.0, hi = 0.0
        var i = from
        while i + 4800 <= to {
            let d = db(rms(x, i..<(i + 4800)) / ref)
            lo = min(lo, d)
            hi = max(hi, d)
            i += 4800
        }
        return (lo, hi)
    }

    static func clicks(_ rig: Rig, from: Int) -> Checks.ClickReport {
        Checks.clicks(StereoBuffer(left: Array(rig.l[from...]), right: Array(rig.r[from...]), sampleRate: sr))
    }

    static func f1(_ x: Double) -> String { String(format: "%.1f", x).replacingOccurrences(of: ".", with: ",") }
    static func f2(_ x: Double) -> String { String(format: "%.2f", x).replacingOccurrences(of: ".", with: ",") }

    public static func engine() -> [CheckResult] {
        var out: [CheckResult] = []
        let a = sine(220), b = sine(330), c = sine(440), d = sine(550)

        // 1. Fundido cruzado de 1 compás A → B en la pista 0.
        do {
            let rig = Rig()
            rig.block = 512
            rig.m.send(.launch(track: 0, slot: 0, clip: a))
            rig.run(beats: 8)
            let ref = rms(rig.l, (4 * beat)..<(8 * beat))
            let refAmp = amp(rig.l, (4 * beat)..<(8 * beat), 220)
            let t0 = Date()
            rig.m.send(.morph(MorphBatch(id: 1, crossfade: [.init(track: 0, slot: 1, clip: b)], beats: 4)))
            rig.run(beats: 12)
            let ms = Date().timeIntervalSince(t0) * 1000
            let swing = powerSwing(rig.l, from: 8 * beat, to: 12 * beat, ref: ref)
            let cl = clicks(rig, from: 4 * beat)
            // Al acabar: solo B, a su nivel y en fase con el compás (como si se hubiera lanzado en el 0).
            let tail = (14 * beat)..<(20 * beat)
            let aLeft = db(amp(rig.l, tail, 220) / refAmp), bLevel = db(amp(rig.l, tail, 330) / refAmp)
            var diff: Float = 0
            for i in tail { diff = max(diff, abs(rig.l[i] - b.left[i % b.frames] * 0.64)) }
            let ended = rig.ended.contains { $0.id == 1 && $0.step == 1 }
            let swapped = rig.started(0) == [0, 1]
            out.append(CheckResult("morphing: fundido cruzado de 1 compás sin clics y con la potencia estable",
                                   pass: cl.count == 0 && swing.lo > -1.5 && swing.hi < 1.5, value: max(-swing.lo, swing.hi), limit: "0 clics, ±1,5 dB",
                                   "clics \(cl.count) \(cl.timesSec.prefix(3)); potencia en ventanas de 100 ms entre \(f2(swing.lo)) y \(f2(swing.hi)) dB; render de 12 tiempos en \(f1(ms)) ms"))
            out.append(CheckResult("morphing: al acabar solo suena B, a su nivel y en fase con el compás",
                                   pass: aLeft < -60 && abs(bLevel) < 0.1 && diff < 1e-5 && ended && swapped,
                                   value: aLeft, limit: "A < −60 dB, B 0 dB, muestra a muestra < 1e-5",
                                   "A \(f1(aLeft)) dB, B \(f2(bLevel)) dB; diferencia con B lanzado en el tiempo 0: \(diff); acabó \(ended); arrancan \(rig.started(0))"))
        }

        // 2. El crossfader a mano: a 0,5, A y B a −3 dB; barrido rápido sin clics; soltado en A, vuelve a A.
        do {
            let rig = Rig()
            rig.m.send(.launch(track: 0, slot: 0, clip: a))
            rig.run(beats: 8)
            let refAmp = amp(rig.l, (4 * beat)..<(8 * beat), 220)
            // Arranca en el compás siguiente, pero el dedo manda ya.
            rig.run(beats: 1)
            rig.m.send(.morph(MorphBatch(id: 2, crossfade: [.init(track: 0, slot: 1, clip: b)], beats: 4)))
            rig.m.send(.morphPosition(0.5))
            rig.run(beats: 2)
            let w = (rig.l.count - beat)..<rig.l.count
            let la = db(amp(rig.l, w, 220) / refAmp), lb = db(amp(rig.l, w, 330) / refAmp)
            // Barrido de dedo: 0,5 → 1 → 0 en 400 ms, a 30 posiciones por segundo.
            let sweepFrom = rig.l.count
            var k = 0
            rig.run(beats: 1.6) { frame in
                let t = Double(frame - sweepFrom) / sr
                let step = Int(t * 30)
                guard step != k else { return }
                k = step
                let p = t < 0.2 ? 0.5 + t / 0.2 * 0.5 : max(0, 1 - (t - 0.2) / 0.2)
                rig.m.send(.morphPosition(p))
            }
            rig.m.send(.morphPosition(0))
            rig.run(beats: 0.5)
            rig.m.send(.morphRelease)
            rig.run(beats: 2)
            let cl = clicks(rig, from: 4 * beat)
            let tail = (rig.l.count - beat)..<rig.l.count
            let backA = db(amp(rig.l, tail, 220) / refAmp), noB = db(amp(rig.l, tail, 330) / refAmp)
            let ended = rig.ended.contains { $0.id == 2 && $0.step == 0 }
            out.append(CheckResult("crossfader a mano: a 0,5, A y B a −3 dB",
                                   pass: abs(la + 3.01) < 0.3 && abs(lb + 3.01) < 0.3, value: la, limit: "−3,0 ± 0,3 dB",
                                   "A \(f2(la)) dB, B \(f2(lb)) dB"))
            out.append(CheckResult("crossfader a mano: barrido rápido sin clics; soltado en A, se queda A",
                                   pass: cl.count == 0 && ended && abs(backA) < 0.1 && noB < -60, value: Double(cl.count), limit: "0 clics",
                                   "clics \(cl.count) \(cl.timesSec.prefix(3)); al soltar en A: A \(f2(backA)) dB, B \(f1(noB)) dB; acabó en A \(ended)"))
        }

        // 3. Un camino de 3 pasos (220 → 440 → 330), un compás por paso: el intermedio suena en su
        // sitio, la potencia no se mueve y al final solo B. Y otra pista que entra en el paso 1.
        do {
            let rig = Rig()
            rig.m.send(.launch(track: 0, slot: 0, clip: a))
            rig.run(beats: 8)
            let refAmp = amp(rig.l, (4 * beat)..<(8 * beat), 220)
            let ref = rms(rig.l, (4 * beat)..<(8 * beat))
            let path = MorphBatch(id: 3, lanes: [.init(track: 0, slots: [0, 2, 1], clips: [a, c, b])], steps: 3, stepBeats: 4)
            rig.m.send(.morph(path))
            rig.run(beats: 12)
            // Alrededor del tiempo 12 (posición 1) suena el intermedio.
            let mid = (12 * beat - 2400)..<(12 * beat + 2400)
            let m220 = db(amp(rig.l, mid, 220) / refAmp), m440 = db(amp(rig.l, mid, 440) / refAmp), m330 = db(amp(rig.l, mid, 330) / refAmp)
            let swing = powerSwing(rig.l, from: 8 * beat, to: 16 * beat, ref: ref)
            let tail = (17 * beat)..<(20 * beat)
            let endA = db(amp(rig.l, tail, 220) / refAmp), endC = db(amp(rig.l, tail, 440) / refAmp), endB = db(amp(rig.l, tail, 330) / refAmp)
            let cl = clicks(rig, from: 4 * beat)
            out.append(CheckResult("morphing por un camino: el intermedio suena en su paso, potencia estable, al final solo B",
                                   pass: m440 > -0.5 && m220 < -18 && m330 < -18 && swing.lo > -1.5 && swing.hi < 1.5
                                       && endA < -60 && endC < -60 && abs(endB) < 0.1 && cl.count == 0 && rig.started(0) == [0, 2, 1],
                                   value: m440, limit: "intermedio ≥ −0,5 dB, los otros ≤ −18 dB, ±1,5 dB",
                                   "en el paso 1: 440 Hz \(f2(m440)) dB, A \(f1(m220)) dB, B \(f1(m330)) dB; potencia \(f2(swing.lo))…\(f2(swing.hi)) dB; al final A \(f1(endA)), intermedio \(f1(endC)), B \(f2(endB)) dB; clics \(cl.count); arrancan \(rig.started(0))"))

            // Dos pistas: la 1 entra (de nada a 550 Hz) en el paso 1 y se va en el 2.
            let rig2 = Rig()
            rig2.m.send(.launch(track: 0, slot: 0, clip: a))
            rig2.run(beats: 8)
            rig2.m.send(.morph(MorphBatch(id: 4, lanes: [.init(track: 0, slots: [0, 2, 1], clips: [a, c, b]),
                                                         .init(track: 1, slots: [-1, 3, -1], clips: [nil, d, nil])], steps: 3, stepBeats: 4)))
            rig2.run(beats: 12)
            let in550 = db(amp(rig2.l, mid, 550) / refAmp), out550 = db(amp(rig2.l, tail, 550) / refAmp)
            let cl2 = clicks(rig2, from: 4 * beat)
            let stopped = rig2.events.contains { if case .clipStopped(let t, let sl, _, _, let why) = $0 { return t == 1 && sl == 3 && why == .stopped }; return false }
            out.append(CheckResult("morphing por un camino: una pista que entra y se va, a la vez que la otra cambia, sin clics",
                                   pass: in550 > -0.5 && out550 < -60 && cl2.count == 0 && rig2.started(1) == [3] && stopped,
                                   "550 Hz en el paso 1: \(f2(in550)) dB; al final \(f1(out550)) dB; clics \(cl2.count); pista 1 arranca \(rig2.started(1)), para \(stopped)"))
        }

        // 4. Otro morphing a medias (A y B a −3 dB): sale de esa mezcla hacia C, sin saltos.
        do {
            let rig = Rig()
            rig.m.send(.launch(track: 0, slot: 0, clip: a))
            rig.run(beats: 8)
            let ref = rms(rig.l, (4 * beat)..<(8 * beat))
            let refAmp = amp(rig.l, (4 * beat)..<(8 * beat), 220)
            rig.m.send(.morph(MorphBatch(id: 5, crossfade: [.init(track: 0, slot: 1, clip: b)], beats: 4)))
            rig.run(beats: 2)
            rig.m.send(.morph(MorphBatch(id: 6, crossfade: [.init(track: 0, slot: 2, clip: c)], beats: 4)))
            rig.run(beats: 12)
            let swing = powerSwing(rig.l, from: 8 * beat, to: 18 * beat, ref: ref)
            let tail = (19 * beat)..<(22 * beat)
            let endC = db(amp(rig.l, tail, 440) / refAmp), rest = max(db(amp(rig.l, tail, 220) / refAmp), db(amp(rig.l, tail, 330) / refAmp))
            let cl = clicks(rig, from: 4 * beat)
            let ends = rig.ended.map { "\($0.id):\($0.step)" }
            out.append(CheckResult("morphing: otro a medias sale de donde iba (sin clics, potencia estable) y acaba en C",
                                   pass: cl.count == 0 && swing.lo > -1.5 && swing.hi < 1.5 && abs(endC) < 0.1 && rest < -60 && ends == ["5:-1", "6:1"],
                                   "clics \(cl.count); potencia \(f2(swing.lo))…\(f2(swing.hi)) dB; al final C \(f2(endC)) dB, A y B \(f1(rest)) dB; fin \(ends)"))
        }

        // 5. Cortar a medias (se queda lo que más suena) y lanzar a mano una pista que está en el morphing.
        do {
            let rig = Rig()
            rig.m.send(.launch(track: 0, slot: 0, clip: a))
            rig.run(beats: 8)
            let refAmp = amp(rig.l, (4 * beat)..<(8 * beat), 220)
            rig.m.send(.morph(MorphBatch(id: 7, crossfade: [.init(track: 0, slot: 1, clip: b)], beats: 4)))
            rig.run(beats: 1.2)
            rig.m.send(.morphCancel)
            rig.run(beats: 3)
            let tail = (rig.l.count - beat)..<rig.l.count
            let keepA = db(amp(rig.l, tail, 220) / refAmp), goneB = db(amp(rig.l, tail, 330) / refAmp)
            // Ahora otro, y a mitad se lanza D en la pista 0 (al compás).
            rig.m.send(.morph(MorphBatch(id: 8, crossfade: [.init(track: 0, slot: 1, clip: b)], beats: 8)))
            rig.run(beats: 6)
            rig.m.send(.launch(track: 0, slot: 3, clip: d))
            rig.run(beats: 6)
            let tail2 = (rig.l.count - beat)..<rig.l.count
            let onlyD = db(amp(rig.l, tail2, 550) / refAmp)
            let others = max(db(amp(rig.l, tail2, 220) / refAmp), db(amp(rig.l, tail2, 330) / refAmp))
            let cl = clicks(rig, from: 4 * beat)
            let ends = rig.ended.map { "\($0.id):\($0.step)" }
            out.append(CheckResult("morphing: cortar a medias deja lo que más suena; lanzar a mano en mitad lo saca del morphing; sin clics",
                                   pass: abs(keepA) < 0.1 && goneB < -60 && abs(onlyD) < 0.1 && others < -60 && cl.count == 0 && ends == ["7:-1", "8:-1"],
                                   "tras cortar: A \(f2(keepA)) dB, B \(f1(goneB)) dB; tras lanzar D: D \(f2(onlyD)) dB, A y B \(f1(others)) dB; clics \(cl.count); fin \(ends)"))
        }

        // 6. Coste: 8 pistas en un camino de 4 pasos, en tiempo de cálculo por tiempo de audio.
        do {
            let rig = Rig()
            let clips = [220.0, 247, 262, 294, 330, 349, 392, 440].map { sine($0) }
            for t in 0..<8 { rig.m.send(.launch(track: t, slot: 0, clip: clips[t])) }
            rig.run(beats: 4)
            let lanes = (0..<8).map { t in MorphBatch.Lane(track: t, slots: [0, 1, 2, 3], clips: [clips[t], clips[(t + 1) % 8], clips[(t + 3) % 8], clips[(t + 5) % 8]]) }
            rig.m.send(.morph(MorphBatch(id: 9, lanes: lanes, steps: 4, stepBeats: 4)))
            let t0 = Date()
            rig.run(beats: 12.5)
            let load = Date().timeIntervalSince(t0) / 6.25
            let ended = rig.ended.contains { $0.id == 9 && $0.step == 3 }
            out.append(CheckResult("morphing: 8 pistas a la vez por 4 pasos, barato", pass: load < 0.25 && ended, value: load * 100, limit: "< 25 % (con medidas)",
                                   "\(f1(load * 100)) % del tiempo real (render en diferido, con la captura); acabó \(ended)"))
        }
        return out
    }

    // MARK: - En la sesión

    /// MORPHING con la sesión de `TravelTest` (pistas 0 y 1 calladas para medir clics: sus ataques
    /// sintéticos ya los tienen). `near`: un paisaje que se parece a `a`; `b`: uno muy distinto.
    static func session(_ s: SessionController, a: Landscape, b: Landscape, nearFrom: Landscape, near: Landscape, dir: URL) -> [CheckResult] {
        var out: [CheckResult] = []
        let sc = s.scapes
        func play(_ beats: Double) { SimilarTest.play(s, beats: beats) }
        func at(_ x: Landscape) -> [Int?] { sc.scenes(x).map { $0 >= 0 ? $0 : nil } }

        /// Lanza `from` y hace morphing a `to` por el protocolo, guardando lo que suena en cada paso.
        func run(_ from: Landscape, _ to: Landscape, during: ((Double) -> Void)? = nil) -> (clicks: Int, beats: Double, seen: [[Int?]], fader: Bool, meters: Bool) {
            s.stopAll()
            play(1)
            sc.launch(from.id)
            play(8)
            s.setMute(0, true)
            s.setMute(1, true)
            let start = s.live.beat
            RemoteAdapter.apply(RemoteLandscapes.morph(to.id), to: s)
            var audio = (l: [Float](), r: [Float]())
            var seen: [[Int?]] = []
            var faderSeen = false, metersSeen = false
            var beats = 0.0
            while sc.travel.playing && beats < 64 {
                TravelTest.render(s, beats: 0.25, into: &audio)
                beats += 0.25
                during?(beats)
                if seen.last != s.playingSlot { seen.append(s.playingSlot) }
                if RemoteAdapter.state(s, title: "", dirty: false, sessions: []).landscapes?.travel?.fader != nil { faderSeen = true }
                if RemoteAdapter.meters(s).morph != nil { metersSeen = true }
            }
            TravelTest.render(s, beats: 2, into: &audio)
            s.setMute(0, false)
            s.setMute(1, false)
            let rendered = StereoBuffer(left: audio.l, right: audio.r, sampleRate: s.mixer.sampleRate)
            let cl = Checks.clicks(rendered)
            if cl.count > 0 { try? AudioIO.writeWAV(rendered, to: dir.appendingPathComponent("clics morphing \(from.id)-\(to.id).wav")) }
            return (cl.count, s.live.beat - start, seen, faderSeen, metersSeen)
        }

        // 1. Parecidos: un solo fundido cruzado de un compás.
        let r1 = run(nearFrom, near)
        let plan1 = sc.travel.plan?.scenes.count ?? 0
        out.append(CheckResult("morphing en la Red: a uno parecido, un fundido cruzado de 1 compás y queda sonando",
                               pass: plan1 == 2 && s.playingSlot == at(near) && sc.current == near.id && sc.sounding && r1.clicks == 0
                                   && r1.beats <= 9 && r1.fader && r1.meters && !sc.travel.playing,
                               value: r1.beats, limit: "2 pasos, ≤ 9 tiempos, 0 clics",
                               "\(plan1) pasos en \(f1(r1.beats)) tiempos; clics \(r1.clicks); crossfader en el estado \(r1.fader), en los medidores \(r1.meters); suena \(s.playingSlot.prefix(4).map { $0.map(String.init) ?? "-" })"))

        // 2. Muy distintos: una travesía de fundidos cruzados, pasando por los intermedios.
        let r2 = run(a, b)
        let steps = sc.travel.plan?.scenes ?? []
        let mids = steps.dropFirst().dropLast().map { $0.map { $0 >= 0 ? $0 : nil } }
        let passed = mids.allSatisfy { m in r2.seen.contains(m) }
        out.append(CheckResult("morphing en la Red: a uno muy distinto, travesía con intermedios (todos suenan) y acaba en B",
                               pass: steps.count >= 3 && passed && s.playingSlot == at(b) && sc.current == b.id && sc.sounding && r2.clicks == 0
                                   && abs(r2.beats - Double((steps.count - 1) * 4)) <= 5,
                               value: Double(steps.count), limit: "≥ 3 pasos, 0 clics",
                               "\(steps.count) pasos en \(f1(r2.beats)) tiempos; intermedios oídos \(passed) (\(mids.count)); clics \(r2.clicks); lo que sonó: \(r2.seen.count) cambios"))

        // 3. El crossfader por el protocolo: a mano a la mitad, luego a A y soltar: vuelve a A.
        var hand = false
        let r3 = run(a, b) { beats in
            if beats == 1 { RemoteAdapter.apply(RemoteTravel.fader(0.5), to: s) }
            if beats == 2 {
                hand = RemoteAdapter.state(s, title: "", dirty: false, sessions: []).landscapes?.travel?.hand == true
                RemoteAdapter.apply(RemoteTravel.fader(0), to: s)
            }
            if beats == 3 { RemoteAdapter.apply(RemoteTravel.release, to: s) }
        }
        out.append(CheckResult("crossfader por el protocolo: a mano y, soltado en A, vuelve a A",
                               pass: hand && s.playingSlot == at(a) && sc.current == a.id && !sc.travel.playing && r3.clicks == 0,
                               "a mano \(hand); suena \(s.playingSlot.prefix(4).map { $0.map(String.init) ?? "-" }), A \(at(a).prefix(4).map { $0.map(String.init) ?? "-" }); actual #\(sc.current ?? -1); \(f1(r3.beats)) tiempos; clics \(r3.clicks)"))

        // 4. Compatible: un cliente de antes lee el estado (sin los campos nuevos) y una orden
        // desconocida para el anfitrión de antes es solo un `param`.
        let old = #"{"a":1,"b":2,"bars":2,"i":0.3,"m":4,"steps":[],"on":false,"k":0,"p":0}"#
        let decoded = try? JSONDecoder().decode(RemoteTravel.self, from: Data(old.utf8))
        let fallback = RemoteTravel(from: nil, to: nil, bars: 1, intensity: 0, interp: 9, steps: [], direct: nil, barrier: nil,
                                    searching: nil, playing: false, step: 0, progress: 0).interpolation
        let cmd = RemoteLandscapes.morph(3)
        var paramOK = false
        if case .param(let target, let v) = cmd, target == "scape/morph", v == 3 { paramOK = true }
        out.append(CheckResult("morphing por el protocolo: campos opcionales, «Crossfade» = 4 y órdenes `param`",
                               pass: decoded?.interpolation == .crossfade && decoded?.fader == nil && fallback == .fade && paramOK
                                   && RemoteAdapter.state(s, title: "", dirty: false, sessions: []).landscapes?.canMorph == true,
                               "de antes: interp \(decoded?.interpolation.title ?? "-"), fader \(decoded?.fader.map { "\($0)" } ?? "nil"); desconocida → \(fallback.title); orden \(cmd)"))
        s.stopAll()
        play(1)
        return out
    }
}
