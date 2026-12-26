import Foundation

/// Lo nuevo de los platos C y D (de fondo y en la red) y de las versiones de un loop, por el motor de
/// verdad y medido. Va dentro de `decks-test`.
enum NetTest {
    typealias D = DecksTest
    static let sr = DecksTest.sr

    static func run(dir: URL, urlA: URL, urlB: URL) -> [CheckResult] { weights() + decks(urlA, urlB) + variants(dir) + tones() }

    static func weights() -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult("red: " + n, pass: ok, d)) }
        let three = [0, 1, 2], four = [0, 1, 2, 3]
        for m in [three, four] {
            let at = DeckPair.layout(m)
            let corners = m.allSatisfy { DeckPair.weights(at: at[$0]!, members: m) == DeckPair.only($0) }
            let lines = DeckPair.edges(m).allSatisfy { e in
                let w = DeckPair.weights(at: (at[e.0]! + at[e.1]!) / 2, members: m)
                return abs(w[e.0] - 0.5) < 1e-6 && abs(w[e.1] - 0.5) < 1e-6
            }
            check("con \(m.count), en una letra suena una y en una línea, sus dos", corners && lines, "\(DeckPair.edges(m).count) líneas")
        }
        let c = DeckPair.weights(at: SIMD2(0.5, 1.0 / 3), members: three)
        check("dentro del triángulo, las tres", c[0] > 0.2 && c[1] > 0.2 && c[2] > 0.2, "\(c.map { DecksTest.fmt($0) })")
        var worst = 0.0
        for m in [three, four] {
            for i in stride(from: -0.5, through: 1.5, by: 0.05) {
                for j in stride(from: -0.5, through: 1.5, by: 0.05) {
                    let w = DeckPair.weights(at: SIMD2(i, j), members: m)
                    worst = max(worst, abs(w.reduce(0, +) - 1), -(w.min() ?? 0))
                }
            }
        }
        check("en cualquier punto, también fuera, el reparto suma 1", worst < 1e-9)
        return out
    }

    static func decks(_ urlA: URL, _ urlB: URL) -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult("platos C y D: " + n, pass: ok, d)) }
        func db(_ x: Double) -> String { String(format: "%.2f dB", x) }
        let rig = D.Rig(), pair = rig.pair
        var fileA = D.file(bpm: 100, key: "Am", path: urlA)
        fileA.tracks[0].name = "Batería"
        rig.a.restore(fileA)
        rig.a.launchScene(0)
        rig.render(seconds: 2)
        // Lo que sale del A con otro plato delante tiene que ser igual a lo que saldría sin él.
        let twin = D.Rig()
        twin.a.restore(fileA)
        twin.a.launchScene(0)
        twin.render(seconds: 2)
        var fileC = D.file(bpm: 128, key: "C#m", path: urlB)
        for t in 0..<8 { fileC.tracks[t].name = t == 0 ? "Batería" : "Voz" }
        let c = pair.loadExtra(2, fileC, synchronous: true)
        rig.render(seconds: 1)
        twin.render(seconds: 1)
        check("cargar el C no toca lo que suena", rig.out == twin.out, zip(rig.out, twin.out).enumerated().first { $1.0 != $1.1 }.map { "muestra \($0): \($1.0) y \($1.1); mayor \(zip(rig.out, twin.out).map { abs($0 - $1) }.max()!)" } ?? "\(rig.out.count) muestras")
        check("el C va al tempo y en el tono del A", c.bpm == 100 && c.key.short == "Am" && c.slot(SlotID(track: 0, scene: 0)).status == .ready, "\(c.bpm) BPM, \(c.key.short)")

        /// El RMS de lo que añade el resto a A, un compás entero.
        func extraRms(_ seconds: Double = 2.4) -> Double {
            let from = rig.out.count
            rig.render(seconds: seconds)
            twin.render(seconds: seconds)
            let d = zip(rig.out[from...], twin.out[from...]).map { $0 - $1 }
            return D.rms(d, 0..<d.count)
        }
        var beat = Double.nan
        c.onEvent = { e in if case .clipStarted(_, _, let b, _) = e { beat = b } }
        c.launch(SlotID(track: 0, scene: 0))
        _ = extraRms(4.8)
        check("lo lanzado en el C cae en el compás del A", beat.truncatingRemainder(dividingBy: 4) == 0, "tiempo \(DecksTest.fmt(beat))")
        pair.setLevel(2, db: 0)
        _ = extraRms(0.5)
        let r0 = extraRms(4.8)
        pair.setLevel(2, db: -12)
        _ = extraRms(0.5)
        let r12 = extraRms(4.8)
        check("de fondo, con su volumen", r0 > 0.01 && abs(D.db(r12 / r0) + 12) < 0.1, "0 → −12 dB: medido \(db(D.db(r12 / r0)))")

        // Entra solo: el A son baterías, así que el fondo se va; sin A sonando, vuelve.
        pair.setAssist(2, true)
        _ = extraRms(5)
        let gone = pair.extra(2)!.presence
        rig.a.stopTrack(0); rig.a.stopTrack(1)
        rig.render(seconds: 7)
        check("«entra sola»: se va con batería y vuelve sin ella", gone == 0 && pair.extra(2)!.presence == 1, "\(gone) → \(pair.extra(2)!.presence)")
        pair.setAssist(2, false)

        // Solo ritmo.
        c.setMute(3, true)
        pair.setRhythmOnly(2, true)
        let quiet = (0..<8).map { c.mix[$0].mute }
        pair.setRhythmOnly(2, false)
        let back = (0..<8).map { c.mix[$0].mute }
        check("solo ritmo: calla lo demás y al quitarlo queda como estaba", quiet == [false] + Array(repeating: true, count: 7) && back == (0..<8).map { $0 == 3 })
        c.setMute(3, false)
        check("▶ ritmo lanza la batería", pair.nextRhythm(2) && (c.queuedSlot[0] == 0 || c.playingSlot[0] == 0))

        // La red.
        pair.setCrossfader(0)
        pair.setRole(2, .net)
        check("al entrar en la red nada cambia de golpe", pair.net == [1, 0, 0, 0] && pair.netOn && pair.members == [0, 2])
        rig.a.launchScene(0)
        rig.render(seconds: 5)
        let before = rig.out.count
        pair.setNet([0.5, 0, 0.5, 0])
        rig.render(seconds: 1)
        // −3 dB cada uno; los clics, en la entrada de la ganancia nueva.
        let g = pair.mix
        check("en mitad de una línea, −3 dB cada una", abs(D.db(Double(g[0])) + 3.01) < 0.02 && g[0] == g[2] && g[1] == 0)
        let around = D.maxCurvature(rig.out, before..<(before + 2400)), normal = D.maxCurvature(rig.out, (before - 120_000)..<before)
        check("mover la red no hace clics", around < normal * 1.2, String(format: "%.4f frente a %.4f", around, normal))
        pair.walkNet(0.5)
        check("con el teclado se llega a la siguiente", pair.net == [0, 0, 1, 0], "\(pair.net)")

        // Los cuatro, y la que se mueve sola.
        let b = rig.makeB()
        b.restore(D.file(bpm: 128, key: "C#m", path: urlB))
        let d = pair.loadExtra(3, fileA, role: .net, synchronous: true)
        b.launchScene(0); d.launchScene(0)
        pair.centerNet()
        rig.render(seconds: 3)
        check("cuatro a la vez, a un cuarto cada una", pair.members == [0, 1, 2, 3] && pair.net.allSatisfy { abs($0 - 0.25) < 1e-9 })
        let clocks = [b, c, d].map { abs($0.mixer.clock.snapshot().beat - rig.mixerA.clock.snapshot().beat) }.max()!
        check("un solo reloj para las cuatro", clocks < 1e-6, "\(clocks) tiempos")
        let t0 = Date()
        rig.render(seconds: 10)
        let load = Date().timeIntervalSince(t0) / 10
        check("cuatro canciones caben de sobra en el procesador", load < 0.3, "\(Int((load * 100).rounded())) % de un núcleo")

        let auto = pair.auto, old = (auto.mode, auto.bars)
        auto.setBars(1)
        for m in AutoFader.Mode.allCases {
            auto.setMode(m)
            pair.setNet([1, 0, 0, 0])
            auto.setOn(true)
            var seen = Set<Int>(), bad = false
            for _ in 0..<240 {
                rig.render(seconds: 0.1)
                if abs(pair.net.reduce(0, +) - 1) > 1e-6 { bad = true }
                if let i = pair.net.firstIndex(where: { $0 > 0.6 }) { seen.insert(i) }
            }
            auto.setOn(false)
            check("sola, «\(m.title)»: pasa por varias canciones", !bad && seen.count >= (m == .listen ? 1 : 2), "estuvo en \(seen.sorted().map { DeckPair.letters[$0] })")
        }
        auto.setMode(old.0)
        auto.setBars(old.1)

        rig.a.setBpm(110)
        rig.render(seconds: 1)
        check("el tempo es de todas", b.bpm == 110 && c.bpm == 110 && d.bpm == 110)

        // El mashup guarda C y D; uno viejo, sin ellos, se sigue leyendo.
        let ref = PlatosMashup.SessionRef(hub: "h", sha256: "s", name: "n")
        let deck = PlatosMashup.deck(c, ref: ref, homeKey: c.key)
        var m = PlatosMashup(name: "x", bpm: 110, keyChoice: .a, crossfader: 0, curve: .power, a: deck, b: deck)
        let plain = try? JSONDecoder().decode(PlatosMashup.self, from: m.encoded())
        (m.extras, m.net) = ([.init(index: 2, deck: deck, role: .net, levelDb: -5, assist: true)], [0.5, 0, 0.5, 0])
        let round = try? JSONDecoder().decode(PlatosMashup.self, from: m.encoded())
        check("el mashup guarda C, D y la red", round == m && plain != nil && plain?.extras == nil)

        pair.setNet([1, 0, 0, 0])
        rig.render(seconds: 1)
        let cut = rig.out.count
        pair.removeExtra(2)
        pair.removeExtra(3)
        rig.render(seconds: 1)
        let q = D.maxCurvature(rig.out, cut..<(cut + 24_000))
        check("quitar C y D sin clic", q < normal * 1.2 && !pair.netOn && pair.loaded == [0, 1], String(format: "%.4f", q))
        return out
    }

    /// El teclado: cada nota, afinada, por el mezclador.
    static func tones() -> [CheckResult] {
        let m = Mixer(sampleRate: sr, bpm: 100)
        m.send(.drumTones(Tones.kit(sampleRate: sr)))
        var l = [Float](repeating: 0, count: 512), r = l, worst = 0.0, where_ = "", peak: Float = 0, quiet: Float = 1
        for (i, name) in Tones.names.enumerated() {
            for midi in stride(from: 40, through: 88, by: 7) {
                let p = Tones.pick(i, midi: midi)
                m.send(.drumTone(index: p.index, velocity: 0.85, semis: p.semis))
                var x: [Float] = []
                for _ in 0..<280 {
                    m.render(frames: 512, left: &l, right: &r)
                    x += l
                }
                // Altura por la correlación del tramo 0,1-0,3 s, cerca del periodo que toca.
                let from = 4800, n = 9600, hz = 440 * pow(2, Double(midi - 69) / 12), t = sr / hz
                func corr(_ lag: Double) -> Double {
                    let a = Int(lag), f = Float(lag - Double(a))
                    var s = 0.0, e = 0.0, g = 0.0
                    for k in from..<(from + n) {
                        let y = x[k + a] * (1 - f) + x[k + a + 1] * f
                        s += Double(x[k] * y); e += Double(x[k] * x[k]); g += Double(y * y)
                    }
                    return s / max(1e-12, (e * g).squareRoot())
                }
                // Varios periodos juntos afinan más la medida.
                let many = Double(max(1, Int(2000 / t)))
                let cents = stride(from: -40.0, through: 40, by: 1).max { corr(t * many * pow(2, -$0 / 1200)) < corr(t * many * pow(2, -$1 / 1200)) }!
                if abs(cents) > abs(worst) { worst = cents; where_ = "\(name) \(midi)" }
                let top = x.map(abs).max()!
                peak = max(peak, top)
                quiet = min(quiet, top)
            }
        }
        return [CheckResult("teclado: las notas, afinadas", pass: abs(worst) <= 8, value: worst, limit: "± 8 cents", "la peor, \(where_)"),
                CheckResult("teclado: todas se oyen y ninguna satura", pass: quiet > 0.05 && peak < 0.95, "picos de \(quiet) a \(peak)")]
    }

    static func variants(_ dir: URL) -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult("versiones: " + n, pass: ok, d)) }
        let k = MusicalKey(tonic: 9, mode: .minor)
        let real = dir.appendingPathComponent("bajo real 100 bpm Am.wav"), like = dir.appendingPathComponent("bajo casi igual 100 bpm Am.wav")
        try? AudioIO.writeWAV(Synth.chords(key: k, bpm: 100, bars: 2, sampleRate: sr), to: real)
        try? AudioIO.writeWAV(Synth.chords(key: k, bpm: 100, bars: 2, sampleRate: sr), to: like)
        var f = D.file(bpm: 100, key: "Cm", path: real)
        f.slots = [.init(track: 0, scene: 0, path: real.path, kind: nil, autoPitch: true,
                         variants: [ClipVariant(label: "Real", path: real.path), ClipVariant(label: "Casi igual", path: like.path)])]
        let rig = D.Rig(), twin = D.Rig(), id = SlotID(track: 0, scene: 0)
        for r in [rig, twin] {
            r.a.restore(f)
            r.a.launch(id)
            r.render(seconds: 3)
        }
        let st = rig.a.slot(id).plan?.semitones
        let from = rig.out.count
        rig.a.cycleVariant(id)
        rig.render(seconds: 3)
        twin.render(seconds: 3)
        // Las dos versiones de la prueba son el mismo sonido: si entra en el mismo punto, no se nota nada.
        let diff = zip(rig.out[from...], twin.out[from...]).map { abs($0 - $1) }.max() ?? 1
        check("el cambio entra en el mismo punto y sin salto", diff < 0.001, String(format: "diferencia mayor %.5f", diff))
        check("sigue sonando, con la misma transposición", rig.a.playingSlot[0] == 0 && rig.a.slot(id).variantIndex == 1 && rig.a.slot(id).plan?.semitones == st, "\(st ?? 0) semitonos")
        check("paisajes y partes la reconocen igual", rig.a.slot(id).homePath == real.path)
        let snap = rig.a.snapshot(), again = SessionController.roundTrip(snap)
        check("se guarda con la sesión y vuelve", again.normalized() == snap.normalized() && again.slots.first?.path == like.path && again.slots.first?.variants?.count == 2)
        rig.a.setVariants("Real")
        check("todas al real de una vez", rig.a.commonVariant == "Real" && rig.a.variantLabels == ["Real", "Casi igual"])
        try? FileManager.default.removeItem(at: like)
        rig.a.cycleVariant(id)
        check("si falta el fichero, se queda la que está", rig.a.slot(id).variantIndex == 0 && rig.a.slot(id).status == .ready)
        return out
    }
}
