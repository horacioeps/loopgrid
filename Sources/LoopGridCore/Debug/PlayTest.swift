import Foundation

/// `play-test`: tono por grados, secuencias por columna, fundido entre dos clips, paisajes generados,
/// partes de la canción, AUTO más despacio y PROBAR. Lo que suena se mide en el render en diferido.
public enum PlayTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ detail: String = "", value: Double? = nil, limit: String? = nil) {
            out.append(CheckResult(n, pass: ok, value: value, limit: limit, detail))
        }
        let dir = outDir.appendingPathComponent("tocar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedDir = LandscapeRecorder.directory, savedImpro = ImproMemory.directory
        LandscapeRecorder.directory = dir.appendingPathComponent("paisajes-\(UUID().uuidString)", isDirectory: true)
        ImproMemory.directory = dir.appendingPathComponent("impro-\(UUID().uuidString)", isDirectory: true)
        defer { LandscapeRecorder.directory = savedDir; ImproMemory.directory = savedImpro }

        // 1. Escalas: semitonos de cada grado.
        let am = MusicalKey.parse("Am")!, c = MusicalKey.parse("C")!
        let cases: [(ScaleKind, MusicalKey, Int, Int)] = [
            (.natural, am, 2, 3), (.natural, c, 2, 4), (.phrygian, am, 1, 1), (.dorian, am, 5, 9), (.natural, am, 7, 12),
            (.natural, am, -1, -2), (.phrygian, am, -7, -12), (.minorPenta, am, 6, 15), (.minorPenta, am, -5, -12), (.chromatic, c, -3, -3), (.lydian, c, 3, 6),
        ]
        let bad = cases.filter { $0.0.semitones(degree: $0.2, key: $0.1) != $0.3 }
        check("grados → semitonos", bad.isEmpty, bad.isEmpty ? "\(cases.count) casos" : "\(bad.map { "\($0.0) \($0.2)" })")

        // Sesión: pista 0, cuatro senos; 1 batería; 2 bajo; 3 acordes.
        let hz = [220.0, 330.0, 440.0, 554.0]
        var files: [(String, StereoBuffer, Int)] = hz.enumerated().map { ("seno \($0.offset + 1) 120 bpm 1c", TravelTest.pad([$0.element], seconds: 2, sampleRate: sr), 0) }
        files.append(("Batería 1 120 bpm 1c", Synth.drums(bpm: 120, bars: 1, sampleRate: sr), 1))
        files.append(("Batería 2 120 bpm 2c", Synth.drums(bpm: 120, bars: 2, sampleRate: sr), 1))
        files.append(("Bajo 1 120 bpm Am 2c", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: false, sampleRate: sr), 2))
        files.append(("Bajo 2 120 bpm Am 2c", SimilarTest.bassLine(key: am, bpm: 120, bars: 2, busy: true, sampleRate: sr), 2))
        files.append(("Teclas 1 120 bpm Am 4c", Synth.chords(key: am, bpm: 120, bars: 4, sampleRate: sr), 3))
        files.append(("Teclas 2 120 bpm Em 4c", Synth.chords(key: MusicalKey.parse("Em")!, bpm: 120, bars: 4, sampleRate: sr), 3))
        var slots: [SessionController.File.SlotEntry] = [], next = [Int](repeating: 0, count: 8)
        for (name, b, t) in files {
            let u = dir.appendingPathComponent(name + ".wav")
            try? AudioIO.writeWAV(b, to: u)
            slots.append(.init(track: t, scene: next[t], path: u.path, kind: .loop, autoPitch: false))
            next[t] += 1
        }
        let structure = SongStructure(song: "prueba", duration: 60, sections: [.init(name: "intro", start: 0, end: 10), .init(name: "estribillo", start: 10, end: 60)],
                                      clips: ["seno 1 120 bpm 1c.wav": "intro", "seno 2 120 bpm 1c.wav": "estribillo", "seno 3 120 bpm 1c.wav": "estribillo",
                                              "Batería 1 120 bpm 1c.wav": "estribillo"])
        try? JSONEncoder().encode(structure).write(to: dir.appendingPathComponent(SongStructure.fileName))
        SongStructure.forget()
        let names = ["Lead", "Batería", "Bajo", "Teclas"].map { TrackMix(name: $0) } + (4..<8).map { TrackMix(name: "\($0 + 1)") }
        // Cuantización de 1/4: las secuencias no pueden depender de ella.
        let file = SessionController.File(bpm: 120, key: "Am", quantum: 1, masterDb: 0, tracks: names, slots: slots)
        func make(_ f: SessionController.File) -> SessionController {
            let s = SessionController(mixer: Mixer(sampleRate: sr, bpm: 120), synchronous: true)
            s.restore(f)
            for t in 0..<8 { for k in 0..<Mixer.effectSlots { s.setEffect(t, slot: k, kind: .none) } }
            s.scapes.persist = false
            s.auto.learning = false
            s.scapes.open("tocar")
            return s
        }
        /// Toca y devuelve lo que sale (izquierda).
        func play(_ s: SessionController, beats: Double, each: (() -> Void)? = nil) -> [Float] {
            var x: [Float] = []
            var l = [Float](repeating: 0, count: 480), r = l
            for _ in 0..<Int((beats * 60 / s.bpm * sr / 480).rounded()) {
                l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in s.mixer.render(frames: 480, left: a.baseAddress!, right: b.baseAddress!) } }
                s.pump()
                each?()
                x += l
            }
            return x
        }
        let beat = Int(sr / 2)
        func id(_ t: Int, _ s: Int) -> SlotID { SlotID(track: t, scene: s) }

        // 2. El grado se oye: el seno de 220 Hz subido 1 grado en frigia suena a 233,1.
        do {
            let s = make(file)
            s.setScale(.phrygian)
            s.setDegree(1, for: id(0, 0))
            s.launch(id(0, 0))
            let x = play(s, beats: 8)
            let r = 2 * beat..<6 * beat
            let up = MorphTest.amp(x, r, 220 * pow(2, 1.0 / 12)), old = MorphTest.amp(x, r, 220)
            check("+1 grado en frigia suena un semitono arriba", up > 0.03 && up > 20 * old, "233 Hz \(MorphTest.db(up)) dB, 220 Hz \(MorphTest.db(old)) dB")
            s.setScale(.natural)
            let y = play(s, beats: 8)
            let two = MorphTest.amp(y, r, 220 * pow(2, 2.0 / 12))
            check("al cambiar la escala, el mismo grado se recoloca sonando", two > 0.03, "247 Hz \(MorphTest.db(two)) dB")
            s.setDegree(0, for: id(0, 0))
            check("grado 0: el plan de siempre", s.slot(id(0, 0)).plan?.shift == nil && s.slot(id(0, 0)).plan?.semitones == 0)
            s.setDegree(99, for: id(0, 0))
            check("como mucho, una octava", s.slot(id(0, 0)).degree == 7, "\(s.slot(id(0, 0)).degree)")
            s.setDegree(3, for: id(3, 0))
            check("con el ajuste automático encendido se suman los dos", {
                s.setAutoPitch(true, for: id(3, 1))
                let base = s.slot(id(3, 1)).plan!.semitones
                s.setDegree(2, for: id(3, 1))
                return s.slot(id(3, 1)).plan!.semitones == base + 3
            }())
            let fits = (0...6).map { s.degreeFit(id(3, 0), degree: $0) ?? 0 }
            check("acordes: se dice cuánto queda en la escala, y en su sitio es donde más", fits[0] > 75 && fits[0] == fits.max(), "grados 0-6: \(fits)")
            // Guardar y abrir.
            s.setScale(.dorian)
            s.sequences.add(ColumnSequence(steps: [0, 0, 2, 3], bars: 2), track: 0)
            let f = s.snapshot()
            check("grados, escala y secuencias se guardan con la sesión", SessionController.roundTrip(f, sampleRate: sr).normalized() == f.normalized()
                  && f.scale == .dorian && f.slots.contains { $0.degree == 3 } && f.sequences?[0].first?.label == "1-1-3-4")
            let plain = make(file).snapshot()
            check("sin usar nada de esto, la sesión se guarda como antes", plain.scale == nil && plain.sequences == nil && plain.slots.allSatisfy { $0.degree == nil })
        }

        // 3. Secuencias: 1-1-3-4 con loops de un compás, medida en el sonido compás a compás.
        do {
            let s = make(file)
            check("«1134» y «1-1-3-4» son la misma", ColumnSequence(text: "1134") == ColumnSequence(text: "1-1-3-4") && ColumnSequence(text: "9") == nil)
            var starts: [(Int, Double)] = []
            s.onEvent = { if case .clipStarted(0, let sl, let b, _) = $0 { starts.append((sl, b)) } }
            s.sequences.start(ColumnSequence(text: "1134")!, track: 0)
            let x = play(s, beats: 32)
            let heard = (0..<8).map { bar -> Int in
                let r = (bar * 4 * beat + beat)..<(bar * 4 * beat + 3 * beat)
                return hz.indices.max { MorphTest.amp(x, r, hz[$0]) < MorphTest.amp(x, r, hz[$1]) }! + 1
            }
            check("la secuencia 1-1-3-4 suena en orden y da la vuelta", heard == [1, 1, 3, 4, 1, 1, 3, 4], "\(heard)")
            let off = starts.map { abs($0.1 / 4 - ($0.1 / 4).rounded()) }.max() ?? 1
            check("cada paso cae en su compás, con cuantización de 1/4", off < 1e-6, "\(starts.map { "\($0.0 + 1)@\($0.1)" })", value: off, limit: "0")
            s.launch(id(0, 1))
            _ = play(s, beats: 8)
            check("lanzar otro clip a mano quita la secuencia", s.sequences.running[0] == nil && s.playingSlot[0] == 1)
            s.sequences.start(ColumnSequence(text: "13", bars: 2)!, track: 0)
            starts = []
            _ = play(s, beats: 24)
            let gaps = zip(starts, starts.dropFirst()).map { $1.1 - $0.1 }
            check("a 2 compases por paso", gaps.count >= 2 && gaps.allSatisfy { abs($0 - 8) < 1e-6 }, "\(gaps)")
            s.sequences.add(ColumnSequence(text: "14")!, track: 0)
            s.stopAll()
            _ = play(s, beats: 1)
            check("parar todo la quita", s.sequences.running.allSatisfy { $0 == nil })
            let before = s.slot(id(0, 3)).path
            _ = s.sortByDensity(tracks: [0])
            let q = s.sequences.favorites[0][0]
            check("al ordenar la columna, las favoritas siguen a sus clips", s.slot(id(0, q.steps[1])).path == before, q.label)
            s.suggest.refresh()
            let sg = s.sequences.suggestions(0)
            check("sugiere secuencias con clips que existen", (1...3).contains(sg.count) && sg.allSatisfy { $0.steps.allSatisfy { s.slot(id(0, $0)).status == .ready } },
                  sg.map(\.label).joined(separator: ", "))
        }

        // 4. Fundido entre dos clips de una columna.
        do {
            let s = make(file)
            s.launch(id(0, 0))
            s.launch(id(1, 0))
            s.setMute(1, true)
            _ = play(s, beats: 7)
            var xs: [Double] = []
            let ok = s.clipMorph.morph(to: id(0, 2), bars: 4)
            let path = s.clipMorph.state?.path ?? []
            let y = play(s, beats: 20) { if let v = s.clipMorph.state?.x { xs.append(v) } }
            check("el fundido arranca y avanza", ok && xs.count > 10 && zip(xs, xs.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 }, "camino \(path.map { $0 + 1 })")
            // Empieza en el tiempo 8 (1 después de `y`), dura 16.
            let mid = 1 * beat + 8 * beat
            if path.count == 2 {
                let r = mid - beat / 2..<mid + beat / 2
                let a = MorphTest.amp(y, r, 220), b = MorphTest.amp(y, r, 440)
                check("a la mitad suenan los dos por igual", a > 0.02 && abs(MorphTest.db(a / b)) < 1.5, "\(MorphTest.db(a)) y \(MorphTest.db(b)) dB")
            }
            let e = 18 * beat..<20 * beat
            check("al final, solo el destino", MorphTest.amp(y, e, 440) > 0.03 && MorphTest.amp(y, e, 220) < 1e-3 && s.playingSlot[0] == 2 && s.clipMorph.state == nil,
                  "440 Hz \(MorphTest.db(MorphTest.amp(y, e, 440))) dB, 220 Hz \(MorphTest.db(MorphTest.amp(y, e, 220))) dB")
            let clicks = Checks.clicks(StereoBuffer(left: y, right: y, sampleRate: sr)).count
            check("sin chasquidos", clicks == 0, value: Double(clicks), limit: "0")
            check("las demás pistas ni se enteran", s.playingSlot[1] == 0)
            // A mano: a la mitad se queda, y al soltar llega.
            s.clipMorph.morph(to: id(0, 1), bars: 4)
            s.clipMorph.setPosition(0.5)
            _ = play(s, beats: 24)
            check("a mano se queda donde se deja", s.clipMorph.state.map { $0.manual && abs($0.x - 0.5) < 0.02 } ?? false, "\(String(describing: s.clipMorph.state?.x))")
            s.clipMorph.release()
            _ = play(s, beats: 24)
            check("al soltar, llega al destino", s.clipMorph.state == nil && s.playingSlot[0] == 1)
        }

        // 5. Generar paisajes y caminos.
        do {
            let s = make(file)
            let g = s.generator
            g.seed = 7
            g.generate(.all)
            let first = g.items
            check("genera paisajes de varios tipos", first.count >= 5 && Set(first.map(\.kind)).count >= 3, "\(first.map { "\($0.kind.title) \($0.score)" })")
            check("todos sus clips están en la parrilla", first.allSatisfy { !s.scapes.scenes($0.scape).contains(-2) })
            check("de mejor a peor y sin repetir", zip(first, first.dropFirst()).allSatisfy { $0.score >= $1.score }
                  && Set(first.map { $0.scape.parts.map { $0?.path ?? "" }.joined() }).count == first.count)
            g.generate(.all)
            check("misma semilla, mismos paisajes", g.items.map(\.score) == first.map(\.score))
            g.generate(.groove)
            check("«Groove» lleva siempre batería", !g.items.isEmpty && g.items.allSatisfy { $0.scape.parts[1] != nil })
            g.generate(.calm)
            check("«Calma» no lleva batería", !g.items.isEmpty && g.items.allSatisfy { $0.scape.parts[1] == nil })
            g.generate(.all)
            g.minScore = first[2].score
            check("el filtro por nota quita los de menos", g.visible.allSatisfy { $0.score >= g.minScore } && g.visible.count < g.items.count)
            g.minScore = 0
            g.findRoutes()
            check("propone caminos", !g.routes.isEmpty, g.routes.map { "\($0.title) \($0.path.count) pasos, peor \($0.worst)" }.joined(separator: "; "))
            if let up = g.routes.first(where: { $0.title == "Subida" }) {
                let e = up.path.map { LandscapeScore.level($0) }
                check("«Subida» sube de energía en cada paso", zip(e, e.dropFirst()).allSatisfy { $1 > $0 }, "\(e.map { MorphTest.f1($0) })")
            }
            if let r = g.routes.first {
                g.routeBars = 2
                g.launch(.init(scape: r.path[0], kind: .all, score: 0, why: ""))
                _ = play(s, beats: 8)
                let ok = g.play(r)
                _ = play(s, beats: Double(r.path.count * 8 + 24))
                let want = s.scapes.scenes(r.path[r.path.count - 1]).map { $0 >= 0 ? $0 : nil }
                check("el camino se toca entero y acaba en el último", ok && s.playingSlot == want && !s.scapes.travel.playing, "\(s.playingSlot.map { $0 ?? -1 })")
            }
            let n = s.scapes.scapes.count, item = g.items[0]
            let saved = g.save(item)
            check("guardar uno lo pasa a PAISAJES", s.scapes.scapes.contains { $0.id == saved } && s.scapes.scapes.count <= n + 1 && !g.items.contains(item))
        }

        // 6. Partes de la canción.
        do {
            let s = make(file)
            check("partes que hay en la parrilla", s.songSections == ["intro", "estribillo"], "\(s.songSections)")
            s.launch(id(3, 0))
            _ = play(s, beats: 2)
            s.launchSection("estribillo")
            _ = play(s, beats: 6)
            check("lanzar el estribillo: sus clips y nada más", s.playingSlot[0] == 1 && s.playingSlot[1] == 0 && s.playingSlot[3] == nil, "\(s.playingSlot.map { $0 ?? -1 })")
            s.launchSection("estribillo")
            _ = play(s, beats: 4)
            check("otra vez: el siguiente clip del estribillo", s.playingSlot[0] == 2 && s.playingSlot[1] == 0)
        }

        // 7. AUTO más despacio y PROBAR.
        do {
            var changes: [Int: Int] = [:]
            for bars in [8, 32] {
                let s = make(file)
                s.auto.seed = 11
                s.auto.start()
                while s.auto.barsPerPhrase != bars { s.auto.slower() }
                var n = 0
                s.onEvent = { if case .clipStarted = $0 { n += 1 } }
                _ = play(s, beats: 256)
                changes[bars] = n
            }
            check("más despacio: menos cambios en 64 compases", changes[32]! * 2 < changes[8]!, "\(changes[8]!) con frases de 8, \(changes[32]!) con frases de 32")
            let s = make(file)
            var m = ImproMemory()
            for k in ["seno 1 120 bpm 1c", "seno 4 120 bpm 1c"] { m.rate(5, keys: [k]) }
            let im = Improviser(session: s, seed: 3, memory: m)
            im.setExploring(true)
            var heard = Set<Int>()
            for b in 0..<512 { im.tick(beat: b); if let x = im.sounding[0] { heard.insert(x) } }
            check("PROBAR: solo los clips con buenas estrellas, donde los hay", heard == [0, 3], "\(heard.sorted().map { $0 + 1 })")
            im.rate(5)
            var mv = ImproMemory()
            mv.rate(5, moves: [("a", "b")])
            check("las estrellas también puntúan el cambio", mv.moveWeight("a", "b") > 1 && mv.moveWeight("b", "a") == 1 && mv.tried("a", "b"))
            let old = try? JSONDecoder().decode(ImproMemory.self, from: Data(#"{"clips":{"x":{"sum":5,"count":1}},"pairs":{}}"#.utf8))
            check("lo aprendido antes se sigue leyendo", old?.clips["x"]?.count == 1)
        }
        return out
    }
}
