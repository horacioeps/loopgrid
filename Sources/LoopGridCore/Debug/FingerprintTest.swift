import Foundation

/// Pruebas de las huellas (`fp-test`): casos con la respuesta conocida, sintéticos y con loops de verdad.
public enum FingerprintTest {
    static let sr = 44_100.0

    // MARK: - Material sintético

    /// Batería con un patrón (posiciones en semicorcheas de 1 compás) y un kit (0 o 1).
    static func drums(kick: [Int], snare: [Int], hat: [Int], kit: Int, bpm: Double = 120, bars: Int = 2) -> StereoBuffer {
        let step = 60 / bpm / 4 * sr
        let total = Int((Double(bars * 16) * step).rounded())
        var out = [Float](repeating: 0, count: total)
        var rng = Synth.RNG(state: UInt64(7 + kit))
        func add(_ start: Int, _ seconds: Double, _ f: (Int, Double) -> Float) {
            for i in 0..<Int(seconds * sr) where start + i < total {
                let ramp: Float = i < 44 ? Float(i) / 44 : 1
                out[start + i] += ramp * f(i, Double(i) / sr)
            }
        }
        for bar in 0..<bars {
            for s in 0..<16 {
                let at = Int((Double(bar * 16 + s) * step).rounded())
                if kick.contains(s) {
                    if kit == 0 {
                        add(at, 0.18) { _, t in Float(sin(2 * .pi * (50 + 100 * exp(-t * 30)) * t) * exp(-t * 14)) * 0.9 }
                    } else {
                        // Bombo de 808 largo y grave, con clic.
                        add(at, 0.45) { _, t in Float(sin(2 * .pi * (42 + 160 * exp(-t * 60)) * t) * exp(-t * 6)) * 0.8 }
                    }
                }
                if snare.contains(s) {
                    if kit == 0 {
                        add(at, 0.15) { _, t in (rng.next() * 0.5 + Float(sin(2 * .pi * 190 * t)) * 0.3) * Float(exp(-t * 25)) }
                    } else {
                        // Palmada: tres ráfagas de ruido brillante.
                        var prev: Float = 0
                        add(at, 0.12) { _, t in
                            let n = rng.next(), hp = n - prev
                            prev = n
                            let burst = t < 0.03 ? Float(0.6 + 0.4 * cos(2 * .pi * t / 0.01)) : 1
                            return hp * 0.45 * burst * Float(exp(-t * 30))
                        }
                    }
                }
                if hat.contains(s) {
                    if kit == 0 {
                        var prev: Float = 0
                        add(at, 0.04) { _, t in
                            let n = rng.next(), hp = n - prev
                            prev = n
                            return hp * 0.25 * Float(exp(-t * 90))
                        }
                    } else {
                        // Charles metálico: cuadradas desafinadas.
                        add(at, 0.07) { _, t in
                            var v = 0.0
                            for f in [3140.0, 4430, 5870, 7210] { v += sin(2 * .pi * f * t) > 0 ? 1 : -1 }
                            return Float(v / 4 * 0.3 * exp(-t * 60))
                        }
                    }
                }
            }
        }
        return StereoBuffer(left: out, right: out, sampleRate: sr)
    }

    static let rockKick = [0, 8], rockSnare = [4, 12], rockHat = [0, 2, 4, 6, 8, 10, 12, 14]
    static let otherKick = [3, 10], otherSnare = [6, 14], otherHat = [1, 3, 5, 7, 9, 11, 13, 15]

    static func mix(_ a: StereoBuffer, _ b: StereoBuffer) -> StereoBuffer {
        let n = min(a.frames, b.frames)
        return StereoBuffer(left: (0..<n).map { a.left[$0] + b.left[$0] }, right: (0..<n).map { a.right[$0] + b.right[$0] },
                            sampleRate: a.sampleRate)
    }

    static func gain(_ b: StereoBuffer, _ db: Double) -> StereoBuffer {
        let g = Float(pow(10, db / 20))
        return StereoBuffer(left: b.left.map { $0 * g }, right: b.right.map { $0 * g }, sampleRate: b.sampleRate)
    }

    /// EQ: graves +6 dB por debajo de ~200 Hz y agudos −6 dB por encima de ~3 kHz (filtros de un polo).
    static func eq(_ b: StereoBuffer) -> StereoBuffer {
        func ch(_ x: [Float]) -> [Float] {
            let aLow = Float(exp(-2 * .pi * 200 / b.sampleRate)), aHigh = Float(exp(-2 * .pi * 3000 / b.sampleRate))
            var low: Float = 0, lp3k: Float = 0
            return x.map { v in
                low = (1 - aLow) * v + aLow * low
                lp3k = (1 - aHigh) * v + aHigh * lp3k
                let high = v - lp3k
                return v + 1.0 * low - 0.5 * high
            }
        }
        return StereoBuffer(left: ch(b.left), right: ch(b.right), sampleRate: b.sampleRate)
    }

    /// El mismo loop subido `st` semitonos con el TimePitch del sistema (lo que hace LoopGrid al transponer).
    static func transpose(_ b: StereoBuffer, semitones st: Int, bpm: Double, beats: Double) throws -> StereoBuffer {
        let plan = WarpPlan(kind: .loop, targetBpm: bpm, targetKey: MusicalKey(tonic: 0, mode: .major), sourceBpm: bpm,
                            beats: beats, sourceFrames: b.frames, outFrames: b.frames, rate: 1, semitones: st,
                            cents: Double(st * 100), pitchReason: "fp-test")
        return try Warper.render(source: b, plan: plan)
    }

    static func fp(_ b: StereoBuffer, bpm: Double = 120, beats: Double? = nil) -> Fingerprints {
        Fingerprints.compute(b.mono, sampleRate: b.sampleRate, bpm: bpm, beats: beats ?? b.duration * bpm / 60)
    }

    static func f2(_ v: Double) -> String { String(format: "%.2f", v) }

    static func line(_ m: Fingerprints.Match) -> String {
        "ritmo \(f2(m.rhythm)) (bits \(f2(m.rhythmBits)), conteos \(f2(m.rhythmCounts))) · timbre \(f2(m.timbre)) · "
            + "armonía \(f2(m.harmony)) (\(m.shift >= 0 ? "+" : "")\(m.shift) st, sin transponer \(f2(m.harmonySameKey))) · "
            + "dinámica \(f2(m.dynamics)) · exacto \(f2(m.exact)) (\(Int((m.exactBits * 100).rounded())) % bits)"
    }

    // MARK: - Pruebas

    /// `realFiles`: loops de verdad (si no hay, solo lo sintético).
    public static func run(realFiles: [URL], saveDir: URL? = nil, log: (String) -> Void = { print($0) }) -> [CheckResult] {
        var out: [CheckResult] = []
        func sim(_ a: Fingerprints, _ b: Fingerprints) -> Fingerprints.Match { Fingerprints.similarity(a, b) }

        // Sintético: acordes + batería.
        let drumsA = drums(kick: rockKick, snare: rockSnare, hat: rockHat, kit: 0)
        let chordsC = Synth.chords(key: MusicalKey(tonic: 0, mode: .major), bpm: 120, bars: 2, sampleRate: sr)
        let chordsEb = Synth.chords(key: MusicalKey(tonic: 3, mode: .major), bpm: 120, bars: 2, sampleRate: sr)
        let chordsAm = Synth.chords(key: MusicalKey(tonic: 9, mode: .minor), bpm: 120, bars: 2, sampleRate: sr)
        let loop = mix(drumsA, gain(chordsC, -4))
        let fLoop = fp(loop)
        let fC = fp(chordsC), fEb = fp(chordsEb), fAm = fp(chordsAm)

        let tr = sim(fC, fEb)
        log("acordes C → Eb: " + line(tr))
        out.append(CheckResult("sintético transpuesto +3: armonía alta y desplazamiento +3", pass: tr.harmony >= 0.8 && tr.shift == 3,
                               value: tr.harmony, limit: "≥ 0,80 y +3 st", "desplazamiento \(tr.shift) st; sin transponer \(f2(tr.harmonySameKey))"))
        out.append(CheckResult("sintético transpuesto +3: exacto bajo", pass: tr.exact <= 0.3, value: tr.exact, limit: "≤ 0,30",
                               "\(Int((tr.exactBits * 100).rounded())) % bits iguales"))
        let other = sim(fC, fAm)
        log("acordes C → Am (otra progresión): " + line(other))
        out.append(CheckResult("otra progresión: armonía por debajo de la transpuesta", pass: other.harmony < tr.harmony,
                               value: other.harmony, limit: "< \(f2(tr.harmony))", "C (I vi IV V) frente a Am (i iv i v)"))

        let quiet = sim(fLoop, fp(gain(loop, -12)))
        log("loop −12 dB: " + line(quiet))
        out.append(CheckResult("sintético a −12 dB: exacto alto", pass: quiet.exact >= 0.9, value: quiet.exact, limit: "≥ 0,90",
                               "\(Int((quiet.exactBits * 100).rounded())) % bits"))
        let eqd = sim(fLoop, fp(eq(loop)))
        log("loop con EQ: " + line(eqd))
        out.append(CheckResult("sintético con EQ (graves +6, agudos −6): exacto alto", pass: eqd.exact >= 0.75, value: eqd.exact,
                               limit: "≥ 0,75", "\(Int((eqd.exactBits * 100).rounded())) % bits"))
        let copy = sim(fLoop, fp(loop))
        out.append(CheckResult("copia exacta: exacto ≈ 1", pass: copy.exact >= 0.99 && copy.exactBits >= 0.999, value: copy.exactBits,
                               limit: "≥ 0,999", line(copy)))

        // Dos kits con el mismo patrón, y un patrón distinto con el mismo kit.
        let kitB = drums(kick: rockKick, snare: rockSnare, hat: rockHat, kit: 1)
        let patB = drums(kick: otherKick, snare: otherSnare, hat: otherHat, kit: 0)
        let fA = fp(drumsA), fKB = fp(kitB), fPB = fp(patB)
        if let saveDir {
            try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
            for (name, b) in [("loop", loop), ("loop-menos12dB", gain(loop, -12)), ("loop-eq", eq(loop)), ("acordes-C", chordsC),
                              ("acordes-Eb", chordsEb), ("acordes-Am", chordsAm), ("bateria-kitA", drumsA),
                              ("bateria-kitB", kitB), ("bateria-otro-patron", patB)] {
                try? AudioIO.writeWAV(b, to: saveDir.appendingPathComponent("fp-\(name) 120 bpm.wav"))
            }
            log("audios de prueba en \(saveDir.path)")
        }
        let kits = sim(fA, fKB), pats = sim(fA, fPB)
        log("mismo patrón, otro kit: " + line(kits))
        log("otro patrón, mismo kit: " + line(pats))
        out.append(CheckResult("dos kits, mismo patrón: ritmo alto", pass: kits.rhythm >= 0.7, value: kits.rhythm, limit: "≥ 0,70",
                               "Tanimoto bits \(f2(kits.rhythmBits)), conteos \(f2(kits.rhythmCounts))"))
        out.append(CheckResult("dos kits, mismo patrón: timbre bajo (menos que con el mismo kit)",
                               pass: kits.timbre <= 0.5 && kits.timbre < pats.timbre, value: kits.timbre,
                               limit: "≤ 0,50 y < \(f2(pats.timbre))", "mismo kit con otro patrón: timbre \(f2(pats.timbre))"))
        out.append(CheckResult("otro patrón: ritmo más bajo que el de los dos kits", pass: pats.rhythm < kits.rhythm - 0.2,
                               value: pats.rhythm, limit: "< \(f2(kits.rhythm - 0.2))", "bits \(f2(pats.rhythmBits))"))
        // «Mismo ritmo, otro timbre» pone el otro kit por delante del mismo kit con otro patrón.
        let w = Fingerprints.Weights.sameRhythmOtherTimbre
        let tk = Fingerprints.total(kits, w), tp = Fingerprints.total(pats, w)
        out.append(CheckResult("«mismo ritmo, otro timbre» elige el otro kit", pass: tk > tp, value: tk, limit: "> \(f2(tp))",
                               "pesos \(w.text)"))

        // Que no salgan copias donde no las hay.
        let unrelated = [sim(fLoop, fA), sim(fLoop, fPB), sim(fA, fPB), sim(fC, fA), sim(fKB, fLoop)]
        let worst = unrelated.map(\.exact).max() ?? 0
        out.append(CheckResult("sintético distinto: exacto bajo", pass: worst <= 0.3, value: worst, limit: "≤ 0,30",
                               unrelated.map { "\(Int(($0.exactBits * 100).rounded())) %" }.joined(separator: " ")))

        // Tamaño y tiempo.
        let t0 = Date()
        let reps = 10
        for _ in 0..<reps { _ = fp(loop) }
        let ms = Date().timeIntervalSince(t0) * 1000 / Double(reps)
        out.append(CheckResult("tamaño de las huellas", pass: fLoop.bytes <= 400, value: Double(fLoop.bytes), limit: "≤ 400 bytes",
                               "ritmo \(fLoop.rhythm.count) · timbre \(fLoop.timbre.count) · armonía \(fLoop.chroma.count) · "
                               + "dinámica \(fLoop.dynamics.count) · exacta \(fLoop.exact.count)"))
        out.append(CheckResult("tiempo por huella (loop de 4 s)", pass: ms < 150, value: ms, limit: "< 150 ms", "media de \(reps)"))

        out += real(realFiles, log: log)
        return out
    }

    // MARK: - Con loops de verdad

    static func real(_ files: [URL], log: (String) -> Void) -> [CheckResult] {
        var out: [CheckResult] = []
        struct Item { var url: URL; var buf: StereoBuffer; var f: SampleFeatures; var ms: Double }
        var items: [Item] = []
        for url in files {
            guard let buf = try? AudioIO.load(url: url, targetRate: sr) else { continue }
            let clip = buf.frames > Int(FeatureExtractor.maxSeconds * sr) ? buf.slice(0..<Int(FeatureExtractor.maxSeconds * sr)) : buf
            let t0 = Date()
            let f = FeatureExtractor.features(clip, name: url.lastPathComponent, path: url.path, track: nil)
            let ms = Date().timeIntervalSince(t0) * 1000
            guard f.kind == .loop, f.bpm != nil, f.fp != nil else { continue }
            items.append(Item(url: url, buf: clip, f: f, ms: ms))
        }
        guard !items.isEmpty else {
            return [CheckResult("loops de verdad", pass: true, "no hay loops en la librería: solo lo sintético")]
        }
        let fpMs = items.map { it -> Double in
            let t0 = Date()
            _ = Fingerprints.compute(it.buf.mono, sampleRate: sr, bpm: it.f.bpm, beats: it.f.beats)
            return Date().timeIntervalSince(t0) * 1000
        }
        let avgAll = items.map(\.ms).reduce(0, +) / Double(items.count)
        let avgFp = fpMs.reduce(0, +) / Double(fpMs.count)
        out.append(CheckResult("loops de verdad: tiempo de las huellas", pass: avgFp < 200, value: avgFp, limit: "< 200 ms",
                               "\(items.count) loops; medida completa (análisis + espectro + huellas) \(Int(avgAll)) ms de media"))

        var copyMin = 1.0, quietMin = 1.0, eqMin = 1.0
        var trHits = 0, trN = 0, trExactMax = 0.0
        var trText: [String] = []
        for it in items {
            let f = it.f.fp!
            let bpm = it.f.bpm!, beats = it.f.beats ?? it.buf.duration * bpm / 60
            func fpOf(_ b: StereoBuffer) -> Fingerprints { Fingerprints.compute(b.mono, sampleRate: sr, bpm: bpm, beats: beats) }
            copyMin = min(copyMin, Fingerprints.similarity(f, fpOf(it.buf)).exactBits)
            quietMin = min(quietMin, Fingerprints.similarity(f, fpOf(gain(it.buf, -9))).exact)
            eqMin = min(eqMin, Fingerprints.similarity(f, fpOf(eq(it.buf))).exact)
            // Transponer solo lo que tiene armonía clara.
            if Fingerprints.isTonal(f.chroma), !it.f.role.percussive, trN < 6,
               let up = try? transpose(it.buf, semitones: 3, bpm: bpm, beats: beats) {
                let m = Fingerprints.similarity(f, fpOf(up))
                trN += 1
                if m.shift == 3, m.harmony >= 0.7 { trHits += 1 }
                trExactMax = max(trExactMax, m.exact)
                trText.append("«\(it.f.name)» \(m.shift >= 0 ? "+" : "")\(m.shift) st \(f2(m.harmony))")
                log("real transpuesto +3 «\(it.f.name)»: " + line(m))
            }
        }
        out.append(CheckResult("real: copia exacta ≈ 1", pass: copyMin >= 0.999, value: copyMin, limit: "≥ 0,999",
                               "bits iguales, el peor de \(items.count)"))
        out.append(CheckResult("real a −9 dB: exacto alto", pass: quietMin >= 0.9, value: quietMin, limit: "≥ 0,90", "el peor de \(items.count)"))
        out.append(CheckResult("real con EQ: exacto alto", pass: eqMin >= 0.7, value: eqMin, limit: "≥ 0,70", "el peor de \(items.count)"))
        if trN > 0 {
            out.append(CheckResult("real transpuesto +3: armonía alta y +3 st", pass: trHits * 3 >= trN * 2, value: Double(trHits) / Double(trN),
                                   limit: "≥ 2/3", trText.joined(separator: " · ")))
            out.append(CheckResult("real transpuesto +3: exacto bajo", pass: trExactMax <= 0.4, value: trExactMax, limit: "≤ 0,40",
                                   "el más alto de \(trN)"))
        }
        // Pares de loops distintos: casi nunca parecen copias.
        var falseCopies = 0, pairs = 0
        var exacts: [Double] = []
        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                let m = Fingerprints.similarity(items[i].f.fp!, items[j].f.fp!)
                exacts.append(m.exact)
                pairs += 1
                if m.exact >= 0.8, items[i].f.name != items[j].f.name { falseCopies += 1 }
            }
        }
        if pairs > 0 {
            exacts.sort()
            let p95 = exacts[min(exacts.count - 1, Int(Double(exacts.count) * 0.95))]
            out.append(CheckResult("real, pares distintos: exacto bajo", pass: p95 <= 0.3 && falseCopies * 50 <= pairs,
                                   value: p95, limit: "p95 ≤ 0,30", "\(pairs) pares; \(falseCopies) parecen copia (≥ 0,8)"))
        }
        return out
    }
}
