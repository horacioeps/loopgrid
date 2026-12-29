import Foundation

/// `phones-test`: the two outputs. The routing (column, single clip, deck B), measured offline; the handoff between
/// two clocks that don't run alike; and, with `--devices`, a real second device, with nothing audible.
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

    /// How much of that frequency there is (amplitude).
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

        // Sending nothing, having the second output open doesn't change a single sample.
        let a = Rig(dir), b = Rig(dir)
        for r in [a, b] { r.session.launchScene(0) }
        a.render(3, split: true); b.render(3, split: false)
        check("with nothing sent, the main output is identical sample by sample", a.main == b.main && a.phones.allSatisfy { $0 == 0 }, "\(a.main.count) samples")

        // A column to the headphones: it is there on its own, and on the speakers, the rest.
        a.session.setPhones(0, true)
        a.render(0.5); a.clear(); a.render(2)
        let m0 = tone(a.main, 220), m1 = tone(a.main, 440), p0 = tone(a.phones, 220), p1 = tone(a.phones, 440)
        check("column 1 to the headphones: only it there and only the rest in the speakers", p0 > 0.02 && m1 > 0.02 && m0 < p0 / 500 && p1 < m1 / 500, "speakers \(f(m0)) \(f(m1)) · headphones \(f(p0)) \(f(p1))")
        a.clear(); a.render(1, split: false)
        check("with a single device, the column you sent is still heard with the rest", tone(a.main, 220) > 0.02 && tone(a.main, 440) > 0.02)
        a.session.setPhones(0, false)
        a.render(0.5); a.clear(); a.render(1)
        check("when removed, it goes back to the speakers", tone(a.main, 220) > 0.02 && tone(a.phones, 220) < 1e-4)

        // A single clip: what plays on its column doesn't change a single sample.
        let c = Rig(dir), d = Rig(dir)
        for r in [c, d] { r.session.launchScene(0); r.render(1.3) }
        c.session.listen(SlotID(track: 0, scene: 1))
        c.render(3); d.render(3)
        let heard = Array(c.phones.suffix(96000))
        check("single clip in the headphones: the speakers, identical sample by sample", c.main == d.main)
        check("single clip: it is heard, at its full volume", tone(heard, 660) > 0.05 && tone(heard, 220) < tone(heard, 660) / 500, "\(f(tone(heard, 660)))")
        check("single clip: the column doesn't count it as launched", c.session.playingSlot[0] == 0 && c.session.phonesSlot == SlotID(track: 0, scene: 1))
        // On the bar: same as if it had been launched at the start of a bar.
        let e = Rig(dir)
        e.session.launch(SlotID(track: 0, scene: 1)); e.session.setVolume(0, db: 0)
        e.render(1.3); e.render(3)
        let ref = Array(e.main.suffix(24000)), mine = Array(c.phones.suffix(24000))
        let dot = zip(ref, mine).reduce(0.0) { $0 + Double($1.0 * $1.1) }
        let n1 = ref.reduce(0.0) { $0 + Double($1 * $1) }, n2 = mine.reduce(0.0) { $0 + Double($1 * $1) }
        check("single clip: lands at the same point as when launched on the bar", dot / (n1 * n2).squareRoot() > 0.999, f(dot / (n1 * n2).squareRoot()))
        c.session.listen(nil); c.render(0.2); c.clear(); c.render(0.5)
        check("single clip: stopping silences it", c.phones.allSatisfy { $0 == 0 } && c.session.phonesSlot == nil)
        c.session.stopAll(); c.render(0.3); c.clear()
        c.session.listen(SlotID(track: 1, scene: 0)); c.render(1)
        check("single clip with everything stopped: it is heard and doesn't start the music", tone(c.phones, 440) > 0.05 && !c.session.transportPlaying && c.main.allSatisfy { $0 == 0 })
        c.session.setBpm(126); c.render(0.5); c.clear(); c.render(1)
        check("single clip: goes on after the tempo changes", (c.phones.reduce(0) { $0 + $1 * $1 } / Float(c.phones.count)).squareRoot() > 0.05, "440: \(f(tone(c.phones, 440))) · 462: \(f(tone(c.phones, 462))) · rms \((c.phones.reduce(0) { $0 + $1 * $1 } / Float(c.phones.count)).squareRoot())")
        c.session.clear(SlotID(track: 1, scene: 0)); c.render(0.2); c.clear(); c.render(0.3)
        check("single clip: when its cell is emptied, it goes quiet", c.phones.allSatisfy { $0 == 0 })

        // Deck B is heard in the headphones with the crossfader at A.
        let g = Rig(dir)
        g.session.launchScene(0); g.render(0.5)
        let sb = g.pair.makeB(synchronous: true)
        Rig.fill(sb, dir, [330])
        g.pair.setCrossfader(0)
        sb.setPhones(0, true)
        sb.launch(SlotID(track: 0, scene: 0)); g.render(3); g.clear(); g.render(1)
        check("deck B with the crossfader on A: in the headphones yes, in the speakers no", tone(g.phones, 330) > 0.02 && tone(g.main, 330) < 1e-4, "\(f(tone(g.phones, 330))) · \(f(tone(g.main, 330)))")

        // Two clocks that don't run alike: the reader goes 0.02 % faster or slower, with another block size.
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
            // A click or a gap would show as a jump bigger than those of the wave itself.
            let tail = got.suffix(Int(sr * 40)), step = zip(tail, tail.dropFirst()).map { abs($1 - $0) }.max() ?? 1
            let top = 0.5 * 2 * .pi * hz / sr * 1.01, spread = (reserve.suffix(4000).max() ?? 0) - (reserve.suffix(4000).min() ?? 0)
            check("two clocks (\(Int(ppm)) per million): 60 s without gaps or jumps", ring.underruns == 0 && Double(step) < top && spread < 400, "gaps \(ring.underruns), jump \(f(Double(step))) of \(f(top)), reserve \(ring.reserve) ± \(spread / 2)")
            check("two clocks: only the needed correction", abs((ring.ratio - 1) * 1e6 + ppm) < 100, String(format: "%.0f per million", (ring.ratio - 1) * 1e6))
        }

        // Aligning: the speakers wait what was asked, exactly.
        let t1 = Rig(dir), t2 = Rig(dir)
        t2.tap.setMainDelay(4800)
        var outs: [[Float]] = []
        for r in [t1, t2] {
            r.session.launchScene(0)
            var l = [Float](repeating: 0, count: 512), rr = l, all: [Float] = []
            for _ in 0..<200 { r.tap.render(r.bus, frames: 512, left: &l, right: &rr, hostTime: 0, recent: nil); all += l }
            outs.append(all)
        }
        check("align: the speakers wait exactly 100 ms", Array(outs[0][600..<90000]) == Array(outs[1][5400..<94800]))

        // Split cable: speakers on the left and headphones on the right, whichever node the engine asks first.
        for readFirst in [false, true] {
            let r = Rig(dir)
            r.session.launchScene(0)
            r.session.setPhones(0, true)
            r.tap.setSplit(true)
            r.tap.setVolume(1)
            var l = [Float](repeating: 0, count: 512), rr = l, a = l, b = l
            var mixL: [Float] = [], mixR: [Float] = [], spk: [Float] = [], head: [Float] = []
            for i in 0..<400 {
                if readFirst { r.tap.readSplit(&a, &b, 512) }
                r.tap.render(r.bus, frames: 512, left: &l, right: &rr, hostTime: 0, recent: nil)
                if !readFirst { r.tap.readSplit(&a, &b, 512) }
                r.pair.pump()
                if i >= 200 { mixL += l; mixR += rr; spk += a; head += b }
            }
            let what = readFirst ? "one block behind" : "same block"
            check("split cable (\(what)): left, only the speakers; right, only the headphones",
                  tone(spk, 440) > 0.02 && tone(spk, 220) < tone(head, 220) / 500 && tone(head, 220) > 0.02 && tone(head, 440) < tone(spk, 440) / 500,
                  "left \(f(tone(spk, 220))) \(f(tone(spk, 440))) · right \(f(tone(head, 220))) \(f(tone(head, 440)))")
            check("split cable (\(what)): the mix that gets recorded stays stereo, without the headphones",
                  tone(mixL, 440) > 0.02 && tone(mixR, 440) > 0.02 && tone(mixR, 220) < 1e-4)
        }
        return out
    }

    #if os(macOS)
    /// With real devices, in silence: opens the second one, measures gaps and leaves it as it was.
    public static func devices(seconds: Double) -> [CheckResult] {
        var out: [CheckResult] = []
        guard let host = try? AudioHost() else { return [CheckResult("devices", pass: false, "no audio")] }
        host.setSilent(true)
        let router = OutputRouter(host: host, defaults: nil)
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        for d in router.devices {
            let o = SystemWiring.output(d.id)
            print("      \(d.name) · \(o?.way ?? "") · \(Int(o?.sampleRate ?? 0)) Hz · \(String(format: "%.1f", o?.latencyMs ?? 0)) ms")
        }
        out.append(CheckResult("by default, both through the system output", pass: !router.separate && router.mainUID.isEmpty && router.phonesUID.isEmpty, router.name("")))
        host.setSplit(true)
        wait(0.5)
        let served = host.phones.splitTail, mixed = host.mixer.clock.snapshot().frame
        wait(1)
        out.append(CheckResult("split cable: the engine keeps asking for the mix and for the split", pass: host.phones.splitTail - served > 30000 && host.mixer.clock.snapshot().frame - mixed > 30000,
                               "\(host.phones.splitTail - served) and \(host.mixer.clock.snapshot().frame - mixed) samples in 1 s"))
        host.setSplit(false)
        for d in router.devices where d.id != router.mainDevice {
            router.setPhones(d.uid)
            wait(1.5)
            let (_, g0) = router.reserveAndGaps
            wait(seconds)
            let (r, g1) = router.reserveAndGaps
            out.append(CheckResult("headphones through “\(d.name)”: no gaps", pass: router.separate && g1 == g0 && r > 0,
                                   "\(g1 - g0) gaps in \(Int(seconds)) s, reserve \(r) samples, \(String(format: "%.0f", (host.phones.ring.ratio - 1) * 1e6)) per million, speakers wait \(router.waitMs.main) ms and headphones \(router.waitMs.phones) ms"))
        }
        if let other = router.devices.first(where: { $0.id != SystemWiring.defaultOutput }) {
            router.setPhones("")
            router.setMain(other.uid)
            wait(1)
            let b0 = host.mixer.clock.snapshot().frame
            wait(1)
            out.append(CheckResult("main through “\(other.name)” and headphones through the system output", pass: router.separate && host.engine.isRunning && host.mixer.clock.snapshot().frame > b0 + 40000, "\(host.mixer.clock.snapshot().frame - b0) samples in 1 s"))
            router.setMain("")
            wait(0.5)
            out.append(CheckResult("and back to the system output", pass: !router.separate && host.engine.isRunning, ""))
        }
        router.setPhones("no-existe")
        wait(0.3)
        out.append(CheckResult("headphones disconnected: it says so and doesn't jump to the speakers", pass: router.problem != nil && !router.separate, router.problem ?? ""))
        router.setPhones("")
        host.engine.stop()
        return out
    }
    #endif
}
