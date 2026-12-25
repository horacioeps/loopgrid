import Foundation

/// Pruebas de AUTO (auto impro en directo) y de lo que aprende de las estrellas. Van en `selftest`.
///
/// Material sintético: batería (bombo en cada tiempo, grave), una "top" sin bombo (ligera),
/// un bajo sostenido en La1 (grave) y cuatro progresiones de acordes. Lo aprendido se escribe
/// en una carpeta temporal, nunca en Application Support.
public enum ImproTest {
    public static func run(outDir: URL, sampleRate sr: Double = 48000) throws -> [CheckResult] {
        var out: [CheckResult] = []
        let dir = outDir.appendingPathComponent("auto")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let savedDir = ImproMemory.directory
        ImproMemory.directory = dir.appendingPathComponent("aprendido", isDirectory: true)
        defer { ImproMemory.directory = savedDir }

        let file = try material(dir: dir, sampleRate: sr)

        // 1. Las estrellas cambian la elección (y con las mismas estrellas y semilla, todo se repite).
        do {
            let probe = Sim(file: file, sampleRate: sr)
            let teclas = Improviser(session: probe.session, seed: 1).allCandidates[2]
            guard teclas.count == 4 else {
                out.append(CheckResult("auto: material de prueba", pass: false, "\(teclas.count) clips de teclas listos (4 esperados)"))
                return out
            }
            let liked = teclas[1], disliked = teclas[2]
            var memory = ImproMemory()
            for _ in 0..<6 { memory.rate(5, keys: [liked.key]); memory.rate(1, keys: [disliked.key]) }
            func shares(_ m: ImproMemory) -> (liked: Double, disliked: Double, events: [String]) {
                var l = 0, d = 0, n = 0
                var events: [String] = []
                for seed in 1...6 as ClosedRange<UInt64> {
                    let sim = Sim(file: file, sampleRate: sr)
                    let impro = Improviser(session: sim.session, seed: seed, memory: m)
                    impro.avoidLowClash = false
                    sim.offline(impro, bars: 64) { _ in
                        guard let s = impro.active[2] else { return }
                        n += 1
                        if s == liked.scene { l += 1 }
                        if s == disliked.scene { d += 1 }
                    }
                    events += impro.events.map(\.detail)
                }
                return (Double(l) / Double(max(1, n)), Double(d) / Double(max(1, n)), events)
            }
            let neutral = shares(ImproMemory()), learned = shares(memory), again = shares(memory)
            out.append(CheckResult("auto: 5★ sube un clip", pass: learned.liked > neutral.liked + 0.1, value: learned.liked,
                                   limit: "> \(String(format: "%.2f", neutral.liked + 0.1))",
                                   "«\(liked.name)» suena \(Int(neutral.liked * 100)) % → \(Int(learned.liked * 100)) % de los compases con teclas"))
            out.append(CheckResult("auto: 1★ baja otro", pass: learned.disliked < neutral.disliked * 0.6, value: learned.disliked,
                                   limit: "< \(String(format: "%.2f", neutral.disliked * 0.6))",
                                   "«\(disliked.name)» \(Int(neutral.disliked * 100)) % → \(Int(learned.disliked * 100)) %"))
            out.append(CheckResult("auto: mismas estrellas y semilla, misma impro", pass: learned.events == again.events && learned.events != neutral.events,
                                   "\(learned.events.count) decisiones en 6 semillas"))
        }

        // 2. Graves: batería con bombo + bajo no suenan juntos; la batería pasa a la "top".
        do {
            func count(_ avoid: Bool) -> (both: Int, drums: Int, low: Double, heavy: Double) {
                var both = 0, drums = 0, low = 0.0, bars = 0, heavyLow = 0.0
                for seed in 1...4 as ClosedRange<UInt64> {
                    let sim = Sim(file: file, sampleRate: sr)
                    let impro = Improviser(session: sim.session, seed: seed)
                    // Que el bombo sintético y el bajo cuenten como graves y la top no.
                    let c = impro.allCandidates
                    impro.heavyLow = min(c[0].map(\.low).max() ?? 1, c[1].map(\.low).max() ?? 1) - 0.05
                    heavyLow = impro.heavyLow
                    impro.avoidLowClash = avoid
                    sim.offline(impro, bars: 64) { _ in
                        let a = impro.active
                        let heavyDrums = a[0].map { s in (c[0].first { $0.scene == s }?.low ?? 0) >= impro.heavyLow } ?? false
                        if heavyDrums && a[1] != nil && impro.mixLow(a) > impro.maxMixLow { both += 1 }
                        if a[0] != nil { drums += 1 }
                        low += impro.mixLow(a)
                        bars += 1
                    }
                }
                return (both, drums, low / Double(max(1, bars)), heavyLow)
            }
            let before = count(false), after = count(true)
            out.append(CheckResult("auto: no junta bombo y bajo", pass: before.both > 0 && after.both == 0, value: Double(after.both), limit: "0",
                                   "compases con los dos (grave ≥ \(String(format: "%.2f", after.heavy))): \(before.both) → \(after.both); "
                                       + "graves medios \(String(format: "%.2f", before.low)) → \(String(format: "%.2f", after.low))"))
            out.append(CheckResult("auto: sin perder la batería", pass: Double(after.drums) > 0.7 * Double(before.drums),
                                   value: Double(after.drums), limit: "> 70 % de \(before.drums)",
                                   "compases con batería: \(before.drums) → \(after.drums) (la top entra cuando suena el bajo)"))
        }

        // 3. El conductor en directo: arranca el transporte, avanza frases con él, respeta lo tocado
        //    a mano, guarda estrellas y registro, y se apaga al parar.
        do {
            let sim = Sim(file: file, sampleRate: sr)
            let s = sim.session, auto = s.auto
            auto.seed = 3
            s.setQuantum(2)
            var starts: [Double] = []
            s.onEvent = { if case .clipStarted(_, _, let beat, _) = $0 { starts.append(beat) } }
            auto.start()
            sim.advance(beats: 0.5)
            out.append(CheckResult("auto en directo: arranca el transporte", pass: auto.on && s.transportPlaying && s.quantum == 4,
                                   "on \(auto.on), transporte \(s.transportPlaying), cuantizar \(s.quantum)"))
            sim.advance(beats: 4 * 17 - 0.5) // hasta el compás 18 (tiempo 68)
            let phrases = auto.improviser?.phrase ?? -1
            out.append(CheckResult("auto en directo: frases con el transporte", pass: phrases == 2 && auto.phraseStartBeat == 64,
                                   value: Double(phrases), limit: "2 (compases 1, 9 y 17)",
                                   "frase \(phrases), empieza en el tiempo \(auto.phraseStartBeat), sección \(auto.section)"))
            let offGrid = starts.filter { abs($0 / 4 - ($0 / 4).rounded()) > 1e-6 }
            out.append(CheckResult("auto en directo: todo entra a compás", pass: !starts.isEmpty && offGrid.isEmpty,
                                   "\(starts.count) arranques, \(offGrid.count) fuera de compás"))

            // A mano a mitad del compás 18: entra en el 19 y la pista queda en manos de quien toca
            // hasta el final de la frase (compás 24); en el 25 vuelve a AUTO.
            sim.advance(beats: 2.3)
            let mine = ((auto.improviser?.active[2] ?? -1) + 1) % 4
            s.launch(SlotID(track: 2, scene: mine))
            sim.advance(beats: 0.2)
            let lockedNow = auto.manual[2]
            var kept = true
            for _ in 0..<25 {
                sim.advance(beats: 1)
                if s.live.beat >= 76.5 && s.live.beat < 96 && s.playingSlot[2] != mine { kept = false }
            }
            out.append(CheckResult("auto en directo: respeta lo lanzado a mano", pass: lockedNow && kept,
                                   "a mano \(lockedNow), lo tuyo suena del compás 19 al 24: \(kept)"))
            sim.advance(beats: 4 * 2) // compás 26 (tiempo 103)
            out.append(CheckResult("auto en directo: la pista vuelve a AUTO en la frase siguiente", pass: !auto.manual[2],
                                   "a mano \(auto.manual[2]) en el tiempo \(Int(s.live.beat))"))

            // Estrellas: se guardan al momento, y el registro las lleva.
            auto.rate(5)
            let keys = auto.improviser?.soundingKeys() ?? []
            sim.advance(beats: 4)
            ImproMemory.flush()
            let saved = ImproMemory.load()
            out.append(CheckResult("auto en directo: estrellas guardadas", pass: !keys.isEmpty && keys.allSatisfy { saved.clips[$0]?.count == 1 },
                                   "\(keys.count) clips con 5★ en \(ImproMemory.directory.lastPathComponent)/aprendido.json"))

            s.stopAll()
            sim.advance(beats: 0.5)
            ImproMemory.flush()
            let log = auto.currentLogURL.flatMap { try? JSONDecoder().decode(ImproLog.self, from: Data(contentsOf: $0)) }
            out.append(CheckResult("auto en directo: parar el transporte apaga AUTO", pass: !auto.on && s.quantum == 2,
                                   "on \(auto.on), cuantizar \(s.quantum) (era 2)"))
            let rated = log?.phrases.contains { $0.stars == [5] } ?? false
            let manual = log?.phrases.contains { $0.commands.contains { $0.hasPrefix("a mano") } } ?? false
            out.append(CheckResult("auto en directo: registro frase a frase", pass: (log?.phrases.count ?? 0) >= 3 && rated && manual,
                                   "\(log?.phrases.count ?? 0) frases, estrellas \(rated), a mano \(manual): \(auto.currentLogURL?.lastPathComponent ?? "-")"))
        }

        // 4. Encender con música sonando: adopta lo que suena y entra en el compás siguiente.
        do {
            let sim = Sim(file: file, sampleRate: sr)
            let s = sim.session, auto = s.auto
            auto.seed = 9
            auto.learning = false
            s.launch(SlotID(track: 0, scene: 0))
            s.launch(SlotID(track: 1, scene: 0))
            sim.advance(beats: 5.3)
            var starts: [(Int, Double)] = []
            s.onEvent = { if case .clipStarted(let t, _, let beat, _) = $0 { starts.append((t, beat)) } }
            auto.start()
            let adopted = auto.improviser?.active[0] == 0 || auto.improviser?.active[1] == 0
            let first = auto.improviser?.section
            sim.advance(beats: 4)
            out.append(CheckResult("auto con música: entra en el compás siguiente", pass: auto.phraseStartBeat == 8 && starts.allSatisfy { $0.1 == 8 } && adopted && first != .intro,
                                   "frase en el tiempo \(auto.phraseStartBeat), arranques \(starts.map { "\($0.0 + 1)@\($0.1)" }), primera sección \(first.map { "\($0)" } ?? "-")"))
            auto.stop()
            sim.advance(beats: 1)
            out.append(CheckResult("auto con música: apagar no para nada", pass: !auto.on && s.playingSlot.contains { $0 != nil },
                                   "\(s.playingSlot.compactMap { $0 }.count) pistas siguen sonando"))
        }
        return out
    }

    /// Batería, top, bajo y cuatro progresiones a 100 BPM en Sol.
    public static func material(dir: URL, sampleRate sr: Double) throws -> SessionController.File {
        func wav(_ name: String, _ b: StereoBuffer) throws -> String {
            let u = dir.appendingPathComponent(name)
            try AudioIO.writeWAV(b, to: u)
            return u.path
        }
        // Top: solo charles en corcheas (ruido con paso alto tosco), sin bombo.
        let frames = Int(2 * 4 * 60.0 / 100 * sr)
        var top = [Float](repeating: 0, count: frames)
        var seed: UInt32 = 7
        for k in 0..<16 {
            let start = k * frames / 16
            var prev: Float = 0
            for i in 0..<Int(0.05 * sr) where start + i < frames {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let n = Float(seed >> 8) / Float(1 << 24) * 2 - 1
                top[start + i] = (n - prev) * 0.3 * Float(exp(-Double(i) / sr * 60))
                prev = n
            }
        }
        var tracks = (0..<8).map { TrackMix(name: "\($0 + 1)") }
        tracks[0].name = "Batería"
        tracks[1].name = "Bajo"
        tracks[2].name = "Teclas"
        var slots: [SessionController.File.SlotEntry] = [
            .init(track: 0, scene: 0, path: try wav("bateria 100 bpm.wav", Synth.drums(bpm: 100, bars: 2, sampleRate: sr)), kind: .loop, autoPitch: true),
            .init(track: 0, scene: 1, path: try wav("top 100 bpm.wav", StereoBuffer(left: top, right: top, sampleRate: sr)), kind: .loop, autoPitch: true),
            .init(track: 1, scene: 0, path: try wav("bajo 100 bpm G.wav", Synth.tone(midi: 31, seconds: 4.8, sampleRate: sr)), kind: .loop, autoPitch: false),
        ]
        for (i, k) in ["G", "C", "Em", "D"].enumerated() {
            let b = Synth.chords(key: MusicalKey.parse(k)!, bpm: 100, bars: 2, sampleRate: sr)
            slots.append(.init(track: 2, scene: i, path: try wav("teclas \(i + 1) 100 bpm \(k).wav", b), kind: .loop, autoPitch: false))
        }
        return SessionController.File(bpm: 100, key: "G", quantum: 4, masterDb: -3, tracks: tracks, slots: slots)
    }

    /// Una sesión en diferido que avanza como en directo: bloques de audio, `pump()` tras cada uno.
    final class Sim {
        let session: SessionController
        let mixer: Mixer
        let sr: Double
        let bpm: Double
        /// 480 muestras a 48 kHz y 100 BPM: cada tiempo cae justo al empezar un bloque.
        private let block = 480
        private let l: UnsafeMutablePointer<Float>
        private let r: UnsafeMutablePointer<Float>

        init(file: SessionController.File, sampleRate: Double) {
            sr = sampleRate
            bpm = file.bpm
            mixer = Mixer(sampleRate: sampleRate, bpm: file.bpm)
            session = SessionController(mixer: mixer, synchronous: true)
            session.useCache = true
            session.restore(file)
            l = .allocate(capacity: block)
            r = .allocate(capacity: block)
        }

        deinit {
            l.deallocate()
            r.deallocate()
        }

        func advance(beats: Double) {
            let frames = Int(beats * 60 / bpm * sr)
            var f = 0
            while f < frames {
                mixer.render(frames: block, left: l, right: r)
                session.pump()
                f += block
            }
        }

        /// El improvisador a mano, tiempo a tiempo, sin sonar: el mezclador solo procesa las
        /// órdenes (un bloque mínimo por tiempo). `bar` se llama una vez por compás con lo pedido.
        func offline(_ impro: Improviser, bars: Int, bar: (Int) -> Void) {
            for beat in 0..<(bars * 4) {
                impro.tick(beat: beat)
                if beat % 4 == 2 { bar(beat / 4) }
                mixer.render(frames: 16, left: l, right: r)
                session.pump()
            }
        }
    }
}
