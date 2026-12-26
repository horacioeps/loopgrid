import Foundation

/// `phones-test`: las dos salidas. El reparto (columna, clip suelto, plato B), medido en diferido; el paso entre
/// dos relojes que no van igual; y, con `--devices`, un segundo aparato de verdad, sin que se oiga nada.
public enum PhonesTest {
    static let sr = 48000.0

    private final class Rig {
        let mixer = Mixer(sampleRate: PhonesTest.sr, bpm: 120)
        let bus: DeckBus
        let session: SessionController
        let pair: DeckPair
        let tap = PhonesTap(sampleRate: PhonesTest.sr)
        var main: [Float] = [], phones: [Float] = []

        init(_ dir: URL) {
            bus = DeckBus(a: mixer)
            session = SessionController(mixer: mixer, synchronous: true)
            pair = DeckPair(bus: bus, a: session)
            session.setMaster(db: 0)
            Self.fill(session, dir, [220, 440])
        }

        static func fill(_ s: SessionController, _ dir: URL, _ hz: [Double]) {
            for (t, f) in hz.enumerated() {
                for k in 0..<2 {
                    let u = dir.appendingPathComponent("tono \(Int(f) * (k == 0 ? 1 : 3)) 120 bpm 1c.wav")
                    try? AudioIO.writeWAV(TravelTest.pad([f * (k == 0 ? 1 : 3)], seconds: 2, sampleRate: PhonesTest.sr), to: u)
                    s.load(u, into: SlotID(track: t, scene: k), kindOverride: .loop, autoPitch: false)
                }
                s.setVolume(t, db: -9)
            }
            s.setBpm(120)
        }

        func render(_ seconds: Double, split: Bool = true) {
            var l = [Float](repeating: 0, count: 512), r = l
            for _ in 0..<Int(seconds * PhonesTest.sr / 512) {
                var a = [Float](repeating: 0, count: 512), b = a
                l.withUnsafeMutableBufferPointer { l in r.withUnsafeMutableBufferPointer { r in a.withUnsafeMutableBufferPointer { a in b.withUnsafeMutableBufferPointer { b in
                    bus.render(frames: 512, left: l.baseAddress!, right: r.baseAddress!, phones: split ? (a.baseAddress!, b.baseAddress!) : nil)
                } } } }
                main += l
                phones += a
                pair.pump()
            }
        }

        func clear() { main = []; phones = [] }
    }

    /// Cuánto hay de esa frecuencia (amplitud).
    private static func tone(_ x: [Float], _ hz: Double) -> Double {
        var c = 0.0, s = 0.0
        for (i, v) in x.enumerated() {
            let a = 2 * .pi * hz * Double(i) / sr
            c += Double(v) * cos(a)
            s += Double(v) * sin(a)
        }
        return 2 * (c * c + s * s).squareRoot() / Double(max(1, x.count))
    }

    public static func run() -> [CheckResult] {
        var out: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { out.append(CheckResult(n, pass: ok, d)) }
        func f(_ v: Double) -> String { String(format: "%.4f", v) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-phones-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Sin mandar nada, tener la segunda salida abierta no cambia ni una muestra.
        let a = Rig(dir), b = Rig(dir)
        for r in [a, b] { r.session.launchScene(0) }
        a.render(3, split: true); b.render(3, split: false)
        check("sin mandar nada, lo principal sale igual muestra a muestra", a.main == b.main && a.phones.allSatisfy { $0 == 0 }, "\(a.main.count) muestras")

        // Una columna a los auriculares: allí está ella sola, y en los altavoces, lo demás.
        a.session.setPhones(0, true)
        a.render(0.5); a.clear(); a.render(2)
        let m0 = tone(a.main, 220), m1 = tone(a.main, 440), p0 = tone(a.phones, 220), p1 = tone(a.phones, 440)
        check("columna 1 a los auriculares: solo ella allí y solo lo demás en los altavoces", p0 > 0.02 && m1 > 0.02 && m0 < p0 / 500 && p1 < m1 / 500, "altavoces \(f(m0)) \(f(m1)) · auriculares \(f(p0)) \(f(p1))")
        a.clear(); a.render(1, split: false)
        check("con un solo aparato, la columna mandada se sigue oyendo con lo demás", tone(a.main, 220) > 0.02 && tone(a.main, 440) > 0.02)
        a.session.setPhones(0, false)
        a.render(0.5); a.clear(); a.render(1)
        check("al quitarla, vuelve a los altavoces", tone(a.main, 220) > 0.02 && tone(a.phones, 220) < 1e-4)

        // Un clip suelto: lo que suena en su columna no cambia ni una muestra.
        let c = Rig(dir), d = Rig(dir)
        for r in [c, d] { r.session.launchScene(0); r.render(1.3) }
        c.session.listen(SlotID(track: 0, scene: 1))
        c.render(3); d.render(3)
        let heard = Array(c.phones.suffix(96000))
        check("clip suelto en los auriculares: los altavoces, igual muestra a muestra", c.main == d.main)
        check("clip suelto: se oye él, a su volumen entero", tone(heard, 660) > 0.05 && tone(heard, 220) < tone(heard, 660) / 500, "\(f(tone(heard, 660)))")
        check("clip suelto: la columna no lo cuenta como lanzado", c.session.playingSlot[0] == 0 && c.session.phonesSlot == SlotID(track: 0, scene: 1))
        // A compás: igual que si se hubiera lanzado al empezar un compás.
        let e = Rig(dir)
        e.session.launch(SlotID(track: 0, scene: 1)); e.session.setVolume(0, db: 0)
        e.render(1.3); e.render(3)
        let ref = Array(e.main.suffix(24000)), mine = Array(c.phones.suffix(24000))
        let dot = zip(ref, mine).reduce(0.0) { $0 + Double($1.0 * $1.1) }
        let n1 = ref.reduce(0.0) { $0 + Double($1 * $1) }, n2 = mine.reduce(0.0) { $0 + Double($1 * $1) }
        check("clip suelto: cae en el mismo punto que lanzado a compás", dot / (n1 * n2).squareRoot() > 0.999, f(dot / (n1 * n2).squareRoot()))
        c.session.listen(nil); c.render(0.2); c.clear(); c.render(0.5)
        check("clip suelto: parar lo calla", c.phones.allSatisfy { $0 == 0 } && c.session.phonesSlot == nil)
        c.session.stopAll(); c.render(0.3); c.clear()
        c.session.listen(SlotID(track: 1, scene: 0)); c.render(1)
        check("clip suelto con todo parado: se oye y no arranca la música", tone(c.phones, 440) > 0.05 && !c.session.transportPlaying && c.main.allSatisfy { $0 == 0 })
        c.session.setBpm(126); c.render(0.5); c.clear(); c.render(1)
        check("clip suelto: sigue tras cambiar el tempo", (c.phones.reduce(0) { $0 + $1 * $1 } / Float(c.phones.count)).squareRoot() > 0.05, "440: \(f(tone(c.phones, 440))) · 462: \(f(tone(c.phones, 462))) · rms \((c.phones.reduce(0) { $0 + $1 * $1 } / Float(c.phones.count)).squareRoot())")
        c.session.clear(SlotID(track: 1, scene: 0)); c.render(0.2); c.clear(); c.render(0.3)
        check("clip suelto: al vaciar su casilla, calla", c.phones.allSatisfy { $0 == 0 })

        // El plato B se oye en los auriculares con el crossfader en A.
        let g = Rig(dir)
        g.session.launchScene(0); g.render(0.5)
        let sb = g.pair.makeB(synchronous: true)
        Rig.fill(sb, dir, [330])
        g.pair.setCrossfader(0)
        sb.setPhones(0, true)
        sb.launch(SlotID(track: 0, scene: 0)); g.render(3); g.clear(); g.render(1)
        check("plato B con el crossfader en A: en los auriculares sí, en los altavoces no", tone(g.phones, 330) > 0.02 && tone(g.main, 330) < 1e-4, "\(f(tone(g.phones, 330))) · \(f(tone(g.main, 330)))")

        // Dos relojes que no van igual: el que lee va un 0,02 % más deprisa o más despacio, con otro tamaño de bloque.
        for ppm in [-200.0, 200] {
            let ring = PhonesRing(sampleRate: sr), hz = 1000.0
            var written = 0, clock = 0.0, got: [Float] = [], reserve: [Int] = []
            var x = [Float](repeating: 0, count: 512), o = [Float](repeating: 0, count: 471), o2 = o
            let seconds = 60.0
            while Double(written) < seconds * sr {
                for i in 0..<512 { x[i] = Float(0.5 * sin(2 * .pi * hz * Double(written + i) / sr)) }
                ring.write(x, x, 512)
                written += 512
                clock += 512 * (1 + ppm / 1e6)
                while clock >= 471 {
                    clock -= 471
                    ring.read(&o, &o2, 471)
                    got += o
                    reserve.append(ring.reserve)
                }
            }
            // Un clic o un hueco saldría como un salto mayor que los de la propia onda.
            let tail = got.suffix(Int(sr * 40)), step = zip(tail, tail.dropFirst()).map { abs($1 - $0) }.max() ?? 1
            let top = 0.5 * 2 * .pi * hz / sr * 1.01, spread = (reserve.suffix(4000).max() ?? 0) - (reserve.suffix(4000).min() ?? 0)
            check("dos relojes (\(Int(ppm)) por millón): 60 s sin huecos ni saltos", ring.underruns == 0 && Double(step) < top && spread < 400, "huecos \(ring.underruns), salto \(f(Double(step))) de \(f(top)), reserva \(ring.reserve) ± \(spread / 2)")
            check("dos relojes: se corrige lo justo", abs((ring.ratio - 1) * 1e6 + ppm) < 100, String(format: "%.0f por millón", (ring.ratio - 1) * 1e6))
        }

        // Cuadrar: los altavoces esperan lo pedido, exacto.
        let t1 = Rig(dir), t2 = Rig(dir)
        t2.tap.setMainDelay(4800)
        var outs: [[Float]] = []
        for r in [t1, t2] {
            r.session.launchScene(0)
            var l = [Float](repeating: 0, count: 512), rr = l, all: [Float] = []
            for _ in 0..<200 { r.tap.render(r.bus, frames: 512, left: &l, right: &rr, hostTime: 0, recent: nil); all += l }
            outs.append(all)
        }
        check("cuadrar: los altavoces esperan 100 ms justos", Array(outs[0][600..<90000]) == Array(outs[1][5400..<94800]))
        return out
    }

    #if os(macOS)
    /// Con aparatos de verdad, en silencio: abre el segundo, mide huecos y vuelve a dejarlo como estaba.
    public static func devices(seconds: Double) -> [CheckResult] {
        var out: [CheckResult] = []
        guard let host = try? AudioHost() else { return [CheckResult("aparatos", pass: false, "sin audio")] }
        host.setSilent(true)
        let router = OutputRouter(host: host, defaults: nil)
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        for d in router.devices {
            let o = SystemWiring.output(d.id)
            print("      \(d.name) · \(o?.way ?? "") · \(Int(o?.sampleRate ?? 0)) Hz · \(String(format: "%.1f", o?.latencyMs ?? 0)) ms")
        }
        out.append(CheckResult("de serie, las dos por la del sistema", pass: !router.separate && router.mainUID.isEmpty && router.phonesUID.isEmpty, router.name("")))
        for d in router.devices where d.id != router.mainDevice {
            router.setPhones(d.uid)
            wait(1.5)
            let (_, g0) = router.reserveAndGaps
            wait(seconds)
            let (r, g1) = router.reserveAndGaps
            out.append(CheckResult("auriculares por «\(d.name)»: sin huecos", pass: router.separate && g1 == g0 && r > 0,
                                   "\(g1 - g0) huecos en \(Int(seconds)) s, reserva \(r) muestras, \(String(format: "%.0f", (host.phones.ring.ratio - 1) * 1e6)) por millón, esperan altavoces \(router.waitMs.main) ms y auriculares \(router.waitMs.phones) ms"))
        }
        if let other = router.devices.first(where: { $0.id != SystemWiring.defaultOutput }) {
            router.setPhones("")
            router.setMain(other.uid)
            wait(1)
            let b0 = host.mixer.clock.snapshot().frame
            wait(1)
            out.append(CheckResult("principal por «\(other.name)» y auriculares por la del sistema", pass: router.separate && host.engine.isRunning && host.mixer.clock.snapshot().frame > b0 + 40000, "\(host.mixer.clock.snapshot().frame - b0) muestras en 1 s"))
            router.setMain("")
            wait(0.5)
            out.append(CheckResult("y de vuelta a la del sistema", pass: !router.separate && host.engine.isRunning, ""))
        }
        router.setPhones("no-existe")
        wait(0.3)
        out.append(CheckResult("auriculares desconectados: lo dice y no salta a los altavoces", pass: router.problem != nil && !router.separate, router.problem ?? ""))
        router.setPhones("")
        host.engine.stop()
        return out
    }
    #endif
}
