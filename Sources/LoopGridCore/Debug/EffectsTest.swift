import Foundation

/// `fx-test`: cada efecto, por el mezclador de verdad y sin tarjeta de sonido, medido.
public enum EffectsTest {
    static let sr = 48000.0

    /// Pasa `clip` por la pista 1 con un efecto y devuelve `seconds` de salida.
    static func render(_ clip: StereoBuffer, kind: EffectKind, amount: Float, seconds: Double, loop: Bool = true,
                       allTracks: Bool = false) -> (StereoBuffer, Double) {
        let m = Mixer(sampleRate: sr, bpm: 120)
        m.send(.setQuantum(0))
        m.send(.setMaster(gain: 1))
        let buffer = ClipBuffer(clip, isLoop: loop, beats: loop ? clip.duration * 2 : 0, renderedBpm: 120, label: "fx")
        let tracks = allTracks ? 0..<Mixer.trackCount : 0..<1
        for t in tracks {
            m.send(.setVolume(track: t, gain: 1))
            for slot in 0..<(allTracks ? Mixer.effectSlots : 1) {
                let k = allTracks ? [EffectKind.reverb, .delay, .chorus][slot] : kind
                m.send(.setEffect(track: t, slot: slot, kind: k))
                m.send(.setEffectAmount(track: t, slot: slot, amount: amount))
            }
        }
        // Unos bloques antes de lanzar: el mando del efecto ya está en su sitio cuando entra el audio.
        var preroll = [Float](repeating: 0, count: 2048), preR = preroll
        preroll.withUnsafeMutableBufferPointer { l in preR.withUnsafeMutableBufferPointer { r in
            m.render(frames: 2048, left: l.baseAddress!, right: r.baseAddress!)
        } }
        for t in tracks { m.send(.launch(track: t, slot: 0, clip: buffer)) }
        let total = Int(seconds * sr)
        var out = StereoBuffer(frames: total, sampleRate: sr)
        var done = 0
        let (_, ms) = measureMs {
            out.left.withUnsafeMutableBufferPointer { l in
                out.right.withUnsafeMutableBufferPointer { r in
                    while done < total {
                        let n = min(512, total - done)
                        m.render(frames: n, left: l.baseAddress! + done, right: r.baseAddress! + done)
                        done += n
                        while m.events.pop() != nil {}
                        m.drainRetired()
                    }
                }
            }
        }
        return (out, ms)
    }

    static func rms(_ x: [Float], _ r: Range<Int>) -> Double {
        let s = x[r.clamped(to: 0..<x.count)]
        guard !s.isEmpty else { return 0 }
        return (s.reduce(0) { $0 + Double($1 * $1) } / Double(s.count)).squareRoot()
    }

    static func db(_ v: Double) -> Double { 20 * log10(max(v, 1e-12)) }

    /// Energía de la banda [lo, hi) Hz en el tramo, por FFT.
    static func band(_ x: [Float], from start: Int, lo: Double, hi: Double) -> Double {
        let n = 16384
        let fft = RealFFT(size: n)
        var mags = [Float](repeating: 0, count: n / 2)
        fft.magnitudes(x, offset: start, into: &mags)
        let b0 = Int(lo / sr * Double(n)), b1 = min(n / 2, Int(hi / sr * Double(n)))
        return (b0..<b1).reduce(0) { $0 + Double(mags[$1] * mags[$1]) }
    }

    static func noise(_ seconds: Double) -> StereoBuffer {
        var rng = Synth.RNG(state: 3)
        let x = (0..<Int(seconds * sr)).map { _ in rng.next() * 0.3 }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    static func sine(_ hz: Double, _ seconds: Double, amp: Float = 0.5) -> StereoBuffer {
        let x = (0..<Int(seconds * sr)).map { Float(sin(2 * .pi * hz * Double($0) / sr)) * amp }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    /// Un golpe al principio de un compás de silencio: 5 ms de tono (para medir el eco) o
    /// 50 ms de ruido (para medir la cola de la reverb).
    static func burst(seconds: Double, noiseMs: Int = 0) -> StereoBuffer {
        var x = [Float](repeating: 0, count: Int(seconds * sr))
        if noiseMs > 0 {
            var rng = Synth.RNG(state: 9)
            for i in 0..<(noiseMs * 48) { x[i] = rng.next() * 0.5 }
        } else {
            for i in 0..<240 { x[i] = Float(sin(2 * .pi * 1000 * Double(i) / sr) * exp(-Double(i) / 60)) * 0.8 }
        }
        return StereoBuffer(left: x, right: x, sampleRate: sr)
    }

    static func peakIndex(_ x: [Float], _ r: Range<Int>) -> (Int, Float) {
        var best = (r.lowerBound, Float(0))
        for i in r.clamped(to: 0..<x.count) where abs(x[i]) > best.1 { best = (i, abs(x[i])) }
        return best
    }

    public static func run() -> [CheckResult] {
        var out: [CheckResult] = []

        // Filtro: ruido blanco; a tope, los agudos tienen que desaparecer.
        let n = noise(2)
        let dry = render(n, kind: .filter, amount: 0, seconds: 1.5).0
        let wet = render(n, kind: .filter, amount: 1, seconds: 1.5).0
        let cut = db(band(wet.left, from: 24000, lo: 2000, hi: 20000)) - db(band(dry.left, from: 24000, lo: 2000, hi: 20000))
        out.append(CheckResult("filtro a tope: agudos", pass: cut < -25, value: cut, limit: "< -25 dB", "energía de 2-20 kHz frente a sin filtro"))
        let half = render(n, kind: .filter, amount: 0.5, seconds: 1.5).0
        let cutHalf = db(band(half.left, from: 24000, lo: 2000, hi: 20000)) - db(band(dry.left, from: 24000, lo: 2000, hi: 20000))
        out.append(CheckResult("filtro a la mitad: entre medias", pass: cutHalf < -3 && cutHalf > cut, value: cutHalf,
                               limit: "entre 0 y el de a tope", "corte progresivo"))

        // Delay: un golpe; el eco tiene que caer a 3/4 de tiempo (0,375 s a 120 BPM).
        let b = burst(seconds: 2)
        let (d, _) = render(b, kind: .delay, amount: 1, seconds: 1.5)
        let origin = peakIndex(d.left, 0..<4800)
        let echo = peakIndex(d.left, 12000..<24000)
        let echoMs = Double(echo.0 - origin.0) / sr * 1000
        out.append(CheckResult("delay: eco a 3/16", pass: abs(echoMs - 375) < 3 && echo.1 > origin.1 * 0.2, value: echoMs,
                               limit: "375 ± 3 ms, > 20 % del golpe", "nivel del eco \(String(format: "%.0f", echo.1 / origin.1 * 100)) %"))
        let rEcho = peakIndex(d.right, 30000..<42000)
        out.append(CheckResult("delay: rebote a la derecha", pass: rEcho.1 > origin.1 * 0.1, value: Double(rEcho.0 - origin.0) / sr * 1000,
                               limit: "≈ 750 ms", "segundo eco en el canal derecho"))

        // Reverb: 50 ms de ruido; tiene que dejar cola, y la cola tiene que apagarse.
        let nb = burst(seconds: 3, noiseMs: 50)
        let (rv, _) = render(nb, kind: .reverb, amount: 1, seconds: 2)
        let (rd, _) = render(nb, kind: .reverb, amount: 0, seconds: 2)
        let hit = db(rms(rd.left, 0..<2400))
        let tailEarly = db(rms(rv.left, 16800..<40800)) - hit, tailLate = db(rms(rv.left, 64800..<88800)) - hit
        let tailDry = db(rms(rd.left, 16800..<40800)) - hit
        out.append(CheckResult("reverb: deja cola", pass: tailEarly > -40, value: tailEarly,
                               limit: "> -40 dB del golpe", "de 0,3 a 0,8 s tras el golpe (sin reverb: \(Int(tailDry)) dB)"))
        out.append(CheckResult("reverb: la cola se apaga", pass: tailLate < tailEarly - 6 && tailLate > -90, value: tailLate - tailEarly,
                               limit: "< -6 dB", "1,3-1,8 s frente a 0,3-0,8 s"))

        // Distorsión: un seno de 220 Hz; a tope tiene que salir el tercer armónico.
        let s = sine(220, 2)
        let sd = render(s, kind: .distortion, amount: 0, seconds: 1.5).0
        let sw = render(s, kind: .distortion, amount: 1, seconds: 1.5).0
        let h3Dry = db(band(sd.left, from: 24000, lo: 640, hi: 680)) - db(band(sd.left, from: 24000, lo: 200, hi: 240))
        let h3Wet = db(band(sw.left, from: 24000, lo: 640, hi: 680)) - db(band(sw.left, from: 24000, lo: 200, hi: 240))
        out.append(CheckResult("distorsión: armónicos", pass: h3Wet > -20 && h3Wet > h3Dry + 30, value: h3Wet,
                               limit: "3.er armónico > -20 dB", "sin distorsión: \(Int(h3Dry)) dB"))
        let levelChange = db(rms(sw.left, 24000..<72000)) - db(rms(sd.left, 24000..<72000))
        out.append(CheckResult("distorsión: nivel parecido", pass: abs(levelChange) < 6, value: levelChange, limit: "± 6 dB",
                               "no debe dar un salto de volumen"))

        // Chorus: un seno de 440 Hz; cambia la forma de onda pero no el nivel.
        let c = sine(440, 2)
        let cd = render(c, kind: .chorus, amount: 0, seconds: 1.5).0
        let cw = render(c, kind: .chorus, amount: 1, seconds: 1.5).0
        let diff = zip(cw.left[24000..<72000], cd.left[24000..<72000]).map { abs($0 - $1) }.max() ?? 0
        let chLevel = db(rms(cw.left, 24000..<72000)) - db(rms(cd.left, 24000..<72000))
        out.append(CheckResult("chorus: modula", pass: diff > 0.05, value: Double(diff), limit: "> 0,05", "diferencia máxima con la señal seca"))
        out.append(CheckResult("chorus: nivel parecido", pass: abs(chLevel) < 4, value: chLevel, limit: "± 4 dB", ""))

        // Filtro HP: ruido; a tope, los graves tienen que desaparecer.
        let hp = render(n, kind: .highpass, amount: 1, seconds: 1.5).0
        let lowCut = db(band(hp.left, from: 24000, lo: 30, hi: 300)) - db(band(dry.left, from: 24000, lo: 30, hi: 300))
        out.append(CheckResult("filtro HP a tope: graves", pass: lowCut < -20, value: lowCut, limit: "< -20 dB", "energía de 30-300 Hz"))

        // Trémolo: seno; el volumen tiene que latir a corcheas (4 veces por segundo a 120 BPM).
        let tr = render(sine(440, 3), kind: .tremolo, amount: 1, seconds: 2).0
        let win = 480 // 10 ms
        let envs = stride(from: 24000, to: 72000, by: win).map { rms(tr.left, $0..<($0 + win)) }
        let depth = db((envs.min() ?? 0) / max(envs.max() ?? 1, 1e-9))
        out.append(CheckResult("trémolo: late", pass: depth < -14, value: depth, limit: "< -14 dB entre valle y cresta", ""))
        var peaks = 0
        for i in 1..<(envs.count - 1) where envs[i] > envs[i - 1] && envs[i] >= envs[i + 1] && envs[i] > (envs.max() ?? 0) * 0.9 { peaks += 1 }
        out.append(CheckResult("trémolo: a corcheas", pass: (3...5).contains(peaks), value: Double(peaks), limit: "4 crestas por segundo", ""))

        // Autopan: seno; el sonido tiene que ir de un lado a otro.
        let ap = render(sine(440, 3), kind: .autopan, amount: 1, seconds: 2).0
        let sides = stride(from: 0, to: 96000 - 2400, by: 2400).map { db(rms(ap.left, $0..<($0 + 2400))) - db(rms(ap.right, $0..<($0 + 2400))) }
        let swing = (sides.max() ?? 0) - (sides.min() ?? 0)
        out.append(CheckResult("autopan: va de lado a lado", pass: swing > 20, value: swing, limit: "> 20 dB de vaivén", "diferencia izquierda-derecha"))

        // Gate: ruido; en las semicorcheas de silencio, silencio.
        let gt = render(n, kind: .gate, amount: 1, seconds: 2).0
        let sixteenth = 6000 // 1/16 a 120 BPM
        let on = (0..<6).map { rms(gt.left, ($0 * 2 * sixteenth + 1500)..<($0 * 2 * sixteenth + 4500)) }.reduce(0, +)
        let off = (0..<6).map { rms(gt.left, (($0 * 2 + 1) * sixteenth + 1500)..<(($0 * 2 + 1) * sixteenth + 4500)) }.reduce(0, +)
        out.append(CheckResult("gate: corta a semicorcheas", pass: db(off / max(on, 1e-9)) < -30, value: db(off / max(on, 1e-9)),
                               limit: "< -30 dB", "semicorcheas calladas frente a las que suenan"))

        // Bitcrusher: seno; aparece suciedad en los agudos.
        let sClean = render(sine(440, 2), kind: .bitcrusher, amount: 0, seconds: 1.5).0
        let bc = render(sine(440, 2), kind: .bitcrusher, amount: 1, seconds: 1.5).0
        let dirt = db(band(bc.left, from: 24000, lo: 3000, hi: 20000)) - db(band(sClean.left, from: 24000, lo: 3000, hi: 20000))
        out.append(CheckResult("bitcrusher: ensucia", pass: dirt > 30, value: dirt, limit: "> 30 dB más de 3-20 kHz", ""))

        // Compresor: batería; los picos tienen que acercarse a la media (menos factor de cresta).
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        func crest(_ b: StereoBuffer) -> Double { db(Double(b.left[24000..<96000].map { abs($0) }.max() ?? 0)) - db(rms(b.left, 24000..<96000)) }
        let cDry = render(drums, kind: .compressor, amount: 0, seconds: 2).0
        let cWet = render(drums, kind: .compressor, amount: 1, seconds: 2).0
        let crestDrop = crest(cWet) - crest(cDry)
        out.append(CheckResult("compresor: aplasta los picos", pass: crestDrop < -3, value: crestDrop, limit: "< -3 dB de factor de cresta", ""))

        // Ring mod: seno de 220 Hz; la fundamental tiene que bajar (se reparte en bandas laterales).
        let rm = render(sine(220, 2), kind: .ringmod, amount: 0.6, seconds: 1.5).0
        let fund = db(band(rm.left, from: 24000, lo: 200, hi: 240)) - db(band(sd.left, from: 24000, lo: 200, hi: 240))
        out.append(CheckResult("ring mod: mueve la fundamental", pass: fund < -10, value: fund, limit: "< -10 dB a 220 Hz", ""))

        // Ancho: estéreo con algo de lateral; la parte lateral tiene que subir.
        var rng = Synth.RNG(state: 5)
        let stereo: StereoBuffer = {
            let base = sine(330, 2)
            var b = base
            for i in 0..<b.frames { let x = rng.next() * 0.1; b.left[i] += x; b.right[i] -= x }
            return b
        }()
        func sideDb(_ b: StereoBuffer) -> Double { db(rms(zip(b.left, b.right).map { ($0 - $1) * 0.5 }, 24000..<72000)) }
        let wDry = render(stereo, kind: .width, amount: 0, seconds: 1.5).0
        let wWet = render(stereo, kind: .width, amount: 1, seconds: 1.5).0
        out.append(CheckResult("ancho: más lateral", pass: sideDb(wWet) - sideDb(wDry) > 3, value: sideDb(wWet) - sideDb(wDry), limit: "> 3 dB", ""))

        // Phaser y flanger: cambian el sonido sin saltos de nivel.
        for k in [EffectKind.phaser, .flanger] {
            let w = render(n, kind: k, amount: 1, seconds: 1.5).0
            let change = db(rms(zip(w.left, dry.left).map { $0 - $1 }, 24000..<72000)) - db(rms(dry.left, 24000..<72000))
            let lvl = db(rms(w.left, 24000..<72000)) - db(rms(dry.left, 24000..<72000))
            out.append(CheckResult("\(k.title): cambia el sonido", pass: change > -15 && abs(lvl) < 6, value: change,
                                   limit: "diferencia > -15 dB, nivel ± 6 dB", String(format: "nivel %+.1f dB", lvl)))
        }

        // Todos a tope con ruido: nada de NaN ni de realimentación desbocada.
        for k in EffectKind.selectable {
            let (o, _) = render(n, kind: k, amount: 1, seconds: 3)
            let lv = Checks.levels(o)
            out.append(CheckResult("\(k.title) a tope: estable", pass: lv.nan == 0 && lv.peak <= 1.0, value: lv.peak,
                                   limit: "sin NaN, pico ≤ 1", ""))
        }

        // Carga: las 24 unidades activas (8 pistas × reverb, delay y chorus).
        let (_, ms) = render(n, kind: .reverb, amount: 0.8, seconds: 10, allTracks: true)
        let load = ms / 10_000
        out.append(CheckResult("carga con 24 efectos activos", pass: load < 0.2, value: load * 100, limit: "< 20 % del tiempo real",
                               String(format: "%.0f ms para 10 s de audio", ms)))
        out += stutterChecks()
        out += performChecks()
        out += groupChecks()
        out += ScratchTest.checks()
        return out
    }

    /// Stutter: con el dedo en el pad, la pista repite la semicorchea en curso; al soltar,
    /// vuelve justo a donde iría el loop si no se hubiera tocado.
    static func stutterChecks() -> [CheckResult] {
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        let clip = ClipBuffer(drums, isLoop: true, beats: 8, renderedBpm: 120, label: "stutter")
        func play(stutterFrom: Double?, until: Double?, seconds: Double, division: (at: Double, beats: Double)? = nil) -> [Float] {
            let m = Mixer(sampleRate: sr, bpm: 120)
            m.send(.setQuantum(0))
            m.send(.setMaster(gain: 1))
            m.send(.setVolume(track: 0, gain: 1))
            m.send(.launch(track: 0, slot: 0, clip: clip))
            var out = [Float](), l = [Float](repeating: 0, count: 480), r = l
            for b in 0..<Int(seconds * sr / 480) {
                let t = Double(b * 480) / sr
                if let s0 = stutterFrom, abs(t - s0) < 1e-9 { m.send(.perform(track: 0, clip: clip)) }
                if let s1 = until, abs(t - s1) < 1e-9 { m.send(.performOff(track: 0)) }
                if let d = division, abs(t - d.at) < 1e-9 { m.send(.setPerformDivision(d.beats)) }
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    m.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out += l
                while m.events.pop() != nil {}
                m.drainRetired()
            }
            return out
        }
        let normal = play(stutterFrom: nil, until: nil, seconds: 3)
        let st = play(stutterFrom: 1.01, until: 2.0, seconds: 3)
        func corr(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Double {
            var ab = 0.0, aa = 0.0, bb = 0.0
            for (x, y) in zip(a, b) { ab += Double(x * y); aa += Double(x * x); bb += Double(y * y) }
            return ab / ((aa * bb).squareRoot() + 1e-12)
        }
        // Semicorchea a 120 BPM = 0,125 s = 6000 muestras: dos vueltas seguidas tienen que ser iguales.
        let L = Int(0.125 * sr), a = Int(1.3 * sr)
        let rep = corr(st[a..<(a + L)], st[(a + L)..<(a + 2 * L)])
        let normalRep = corr(normal[a..<(a + L)], normal[(a + L)..<(a + 2 * L)])
        let b = Int(2.1 * sr), e = Int(2.9 * sr)
        let back = corr(st[b..<e], normal[b..<e])
        var jump: Float = 0
        for i in (a + 1)..<(a + 4 * L) { jump = max(jump, abs(st[i] - st[i - 1])) }
        var normalJump: Float = 0
        for i in (a + 1)..<(a + 4 * L) { normalJump = max(normalJump, abs(normal[i] - normal[i - 1])) }
        // Con el dedo puesto, de 1/16 a 1/32: repite la fusa al momento y sin clics al cambiar.
        let ch = play(stutterFrom: 1.01, until: 2.5, seconds: 3, division: (1.5, 0.125))
        let L2 = Int(0.0625 * sr), a2 = Int(1.7 * sr)
        let rep2 = corr(ch[a2..<(a2 + L2)], ch[(a2 + L2)..<(a2 + 2 * L2)])
        var jump2: Float = 0
        for i in Int(1.45 * sr)..<Int(1.6 * sr) { jump2 = max(jump2, abs(ch[i] - ch[i - 1])) }
        return [
            CheckResult("stutter: cambiar la división con el dedo puesto", pass: rep2 > 0.99 && jump2 <= normalJump * 1.5 + 0.02,
                        value: rep2, limit: "> 0.99 y sin clics",
                        "de 1/16 a 1/32 a mitad: dos vueltas de fusa iguales; salto máximo al cambiar \(String(format: "%.3f", jump2))"),
            CheckResult("stutter: repite la semicorchea", pass: rep > 0.99, value: rep, limit: "> 0.99",
                        "correlación entre dos vueltas seguidas; sin stutter, \(String(format: "%.2f", normalRep))"),
            CheckResult("stutter: sin clics en el corte", pass: jump <= normalJump * 1.5 + 0.02, value: Double(jump),
                        limit: "como el loop normal", "salto máximo entre muestras; sin stutter \(String(format: "%.3f", normalJump))"),
            CheckResult("stutter: al soltar vuelve a tempo", pass: back > 0.999, value: back, limit: "> 0.999",
                        "igual que si no se hubiera tocado"),
        ]
    }

    /// Los otros modos de STUTTER: cada uno medido contra el loop sin tocar. Batería sintética
    /// de 2 compases a 120 BPM; el pad se pulsa a 1 s (tiempo 2) y se suelta a 3,2 s.
    static func performChecks() -> [CheckResult] {
        let drums = Synth.drums(bpm: 120, bars: 2, sampleRate: sr)
        let clip = ClipBuffer(drums, isLoop: true, beats: 8, renderedBpm: 120, label: "perform")
        func play(_ mode: PerformMode?, division: Double = 0.25) -> [Float] {
            let m = Mixer(sampleRate: sr, bpm: 120)
            m.send(.setQuantum(0))
            m.send(.setMaster(gain: 1))
            m.send(.setVolume(track: 0, gain: 1))
            m.send(.setPerformDivision(division))
            if let mode { m.send(.setPerformMode(mode)) }
            m.send(.launch(track: 0, slot: 0, clip: clip))
            var out = [Float](), l = [Float](repeating: 0, count: 480), r = l
            for b in 0..<Int(4.0 * sr / 480) {
                if mode != nil, b == 100 { m.send(.perform(track: 0, clip: clip)) }
                if mode != nil, b == 320 { m.send(.performOff(track: 0)) }
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    m.render(frames: 480, left: lp.baseAddress!, right: rp.baseAddress!)
                } }
                out += l
                while m.events.pop() != nil {}
                m.drainRetired()
            }
            return out
        }
        func corr(_ a: [Float], _ b: [Float]) -> Double {
            var ab = 0.0, aa = 0.0, bb = 0.0
            for (x, y) in zip(a, b) { ab += Double(x * y); aa += Double(x * x); bb += Double(y * y) }
            if aa < 1e-9 && bb < 1e-9 { return 1 } // los dos en silencio: iguales
            return ab / ((aa * bb).squareRoot() + 1e-12)
        }
        func rms(_ a: ArraySlice<Float>) -> Double { (a.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, a.count))).squareRoot() }
        func at(_ sec: Double) -> Int { Int((sec * sr).rounded()) }
        let normal = play(nil)
        var normalJump: Float = 0
        for i in at(1)..<at(3) { normalJump = max(normalJump, abs(normal[i] - normal[i - 1])) }
        func jump(_ x: [Float]) -> Float {
            var j: Float = 0
            for i in at(0.95)..<at(3.3) { j = max(j, abs(x[i] - x[i - 1])) }
            return j
        }
        var out: [CheckResult] = []
        let f0 = at(1)

        let rev = play(.reverse)
        let revOK = corr((at(1.05)..<at(1.45)).map { rev[$0] }, (at(1.05)..<at(1.45)).map { normal[2 * f0 - $0] })
        out.append(CheckResult("reverse: hacia atrás desde donde iba", pass: revOK > 0.98, value: revOK, limit: "> 0.98",
                               "correlación con el loop leído al revés desde la pulsación"))

        let half = play(.halfTime)
        let halfOK = corr((0..<at(0.4)).map { half[f0 + 2 * $0] }, (0..<at(0.4)).map { normal[f0 + $0] })
        out.append(CheckResult("half-time: a media velocidad", pass: halfOK > 0.95, value: halfOK, limit: "> 0.95",
                               "cada muestra a doble distancia es la del loop normal"))

        let tape = play(.tapeStop)
        let tapeTail = 20 * log10(rms(tape[at(1.55)..<at(3.1)]) / (rms(normal[at(1.55)..<at(3.1)]) + 1e-12) + 1e-12)
        let tapeStart = rms(tape[at(1.0)..<at(1.15)]) / (rms(normal[at(1.0)..<at(1.15)]) + 1e-12)
        out.append(CheckResult("tape stop: se frena y se para", pass: tapeTail < -50 && tapeStart > 0.3, value: tapeTail,
                               limit: "< -50 dB tras pararse", "parado a los 0,5 s (4 semicorcheas); al principio suena al \(Int(tapeStart * 100)) %"))

        let gate = play(.gate)
        var onE = 0.0, offE = 0.0
        for w in 0..<8 {
            let base = 1.25 + Double(w) * 0.25
            onE += rms(gate[at(base + 0.01)..<at(base + 0.115)])
            offE += rms(gate[at(base + 0.135)..<at(base + 0.24)])
        }
        let gateDb = 20 * log10(offE / (onE + 1e-12) + 1e-12)
        out.append(CheckResult("gate: una semicorchea suena, la siguiente no", pass: gateDb < -40, value: gateDb, limit: "< -40 dB",
                               "nivel de los huecos frente a lo que suena"))

        // Reordenar: 16 trozos de 0,125 s por compás de 2 s.
        let slice = 0.125
        // Un trozo sin sus 6 ms de cada borde. Mismo largo siempre: con ruido (charles), una
        // muestra de desfase ya descorrelaciona.
        func sl(_ x: [Float], _ sec: Double) -> [Float] {
            let a = at(sec) + 288
            return (a..<(a + at(slice) - 576)).map { x[$0] }
        }
        let back = play(.backwards)
        let backOK = corr(sl(back, 10 * slice), sl(normal, 5 * slice))
        out.append(CheckResult("reordenar al revés: el trozo 11 es el 6", pass: backOK > 0.99, value: backOK, limit: "> 0.99",
                               "en un compás de 16 semicorcheas, la k suena como la 15-k"))
        let pat = play(.pattern1134)
        let patOK = (0..<4).map { corr(sl(pat, 2.5 + Double($0) * slice), sl(normal, 2.0 + Double($0) * slice)) }.min() ?? 0
        out.append(CheckResult("reordenar 1-1-3-4: el segundo cuarto repite el primero", pass: patOK > 0.99, value: patOK,
                               limit: "> 0.99", "compás 2: los trozos 5-8 suenan como los 1-4"))
        let srev = play(.sliceReverse)
        let a = at(1.25 + 0.006), b = at(1.25 + slice - 0.006), sA = at(1.25), sB = at(1.25 + slice)
        let srevOK = corr((a..<b).map { srev[$0] }, (a..<b).map { normal[sA + sB - $0] })
        out.append(CheckResult("reordenar cada trozo al revés", pass: srevOK > 0.98, value: srevOK, limit: "> 0.98",
                               "el trozo suena al revés en su sitio"))
        let shuf = play(.shuffle)
        let shufSame = corr((at(2.0)..<at(3.0)).map { shuf[$0] }, (at(2.0)..<at(3.0)).map { normal[$0] })
        let shufLevel = rms(shuf[at(2.0)..<at(3.0)]) / (rms(normal[at(2.0)..<at(3.0)]) + 1e-12)
        out.append(CheckResult("reordenar aleatorio: otro orden, mismo material", pass: shufSame < 0.9 && shufLevel > 0.5 && shufLevel < 2,
                               value: shufSame, limit: "< 0.9 de parecido y nivel parecido", "nivel \(String(format: "%.2f", shufLevel)) del normal"))

        let worst = [rev, half, tape, gate, back, pat, srev, shuf].map(jump).max() ?? 0
        out.append(CheckResult("modos de STUTTER sin clics", pass: worst <= normalJump * 1.5 + 0.02, value: Double(worst),
                               limit: "como el loop normal", "salto máximo entre muestras; normal \(String(format: "%.3f", normalJump))"))
        let backAfter = corr((at(3.3)..<at(3.9)).map { rev[$0] }, (at(3.3)..<at(3.9)).map { normal[$0] })
        out.append(CheckResult("al soltar, vuelve a tempo (reverse)", pass: backAfter > 0.999, value: backAfter, limit: "> 0.999",
                               "igual que si no se hubiera tocado"))
        return out
    }
}
