import Foundation
import LoopGridRemote

/// `link-test`: un Mac y un iPad simulados, cada uno con su motor sonando en tiempo real, unidos por
/// un enlace con retraso (cable o wifi con picos) que pasa todo por JSON. Se comprueba a quién maneja
/// el Launch Control en cada combinación y que JUNTOS lleva a los dos lo que se toca en uno, en el
/// mismo compás (midiendo el audio de los dos).
public enum LinkTest {
    static let sr = 48000.0
    static let block = 512

    /// El aparato, simulado: se le pulsan cosas y se apunta lo que se le manda.
    public final class FakeDevice: LaunchControlDevice {
        public var connected = false
        public var onInput: (([UInt8]) -> Void)?
        public var onChange: (() -> Void)?
        public var sent: [[UInt8]] = []
        public init() {}
        public func start() {}
        public func stop() {}
        public func send(_ bytes: [UInt8]) { sent.append(bytes) }
        public func plug(_ on: Bool) { connected = on; onChange?() }
        public func cc(_ ch: UInt8, _ n: UInt8, _ v: UInt8) { onInput?([0xB0 | (ch - 1), n, v]) }
        public func press(_ n: UInt8) { cc(1, n, 127); cc(1, n, 0) }
        public func led(_ i: UInt8) -> [UInt8]? { sent.last { $0.count == 13 && $0[7] == 0x53 && $0[8] == i }.map { Array($0[9...11]) } }
        public func shows(_ text: String) -> Bool {
            let t = LaunchControlXL3.ascii(text)
            return sent.contains { m in m.count > 9 && m[6] == 0x06 && Array(m[9..<(m.count - 1)]) == t }
        }
    }

    /// Un aparato: motor en su hilo (bloques a su hora, como una tarjeta de sonido), mando y JUNTOS.
    final class Machine: @unchecked Sendable {
        let side: LinkSide
        let mixer = Mixer(sampleRate: LinkTest.sr, bpm: 120)
        let pair: DeckPair
        let device = FakeDevice()
        let hub: LaunchControlHub
        let mirror: SessionMirror
        var silent = false
        var samples: [String: String] = [:]
        var name = "Tema"
        private let lock = NSLock()
        private var audio: [Float] = []
        /// Hora de la primera muestra de `audio`.
        private(set) var t0 = 0.0
        private var running = true

        init(_ side: LinkSide) {
            self.side = side
            pair = DeckPair(bus: DeckBus(a: mixer), a: SessionController(mixer: mixer, synchronous: true))
            hub = LaunchControlHub(side: side, name: side.rawValue, device: device, defaults: nil)
            mirror = SessionMirror(side: side)
            hub.session = { [unowned self] d in name.isEmpty ? nil : d == .b ? pair.b ?? pair.a : pair.a }
            hub.hasB = { [unowned self] in pair.b != nil }
            hub.title = { [unowned self] in name }
            mirror.session = { [unowned self] in name.isEmpty ? nil : pair.a }
            mirror.title = { [unowned self] in name }
            mirror.setSilent = { [unowned self] in silent = $0 }
            mirror.onChange = { [unowned self] in hub.together = mirror.isOn ? mirror.sounds : nil }
            mirror.locate = { [unowned self] in samples[SampleIdentity.id($0)] }
            mirror.open = { [unowned self] st, done in
                guard var f = try? JSONDecoder().decode(SessionController.File.self, from: Data(st.json.utf8)) else { done(.failure(.init("json"))); return }
                var missing: [String] = []
                f.slots = f.slots.compactMap { e in
                    guard let p = samples[SampleIdentity.id(e.path)] else { missing.append((e.path as NSString).lastPathComponent); return nil }
                    var e = e
                    e.path = p
                    return e
                }
                for t in 0..<8 { for s in 0..<8 where pair.a.slot(SlotID(track: t, scene: s)).status != .empty { pair.a.clear(SlotID(track: t, scene: s)) } }
                pair.a.restore(f)
                name = st.title
                done(.success(missing))
            }
        }

        func go() {
            t0 = HostTime.now + 0.05
            let th = Thread { [weak self] in
                var l = [Float](repeating: 0, count: LinkTest.block), r = l
                var n = 0
                while let self, self.running {
                    let due = self.t0 + Double(n * LinkTest.block) / LinkTest.sr
                    let wait = due - HostTime.now
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    // Lo que se calcula ahora sale un bloque después.
                    let out = HostTime.ticks(due + Double(LinkTest.block) / LinkTest.sr)
                    l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                        self.pair.bus.render(frames: LinkTest.block, left: lp.baseAddress!, right: rp.baseAddress!, hostTime: out)
                    } }
                    self.lock.lock()
                    self.audio.append(contentsOf: l)
                    self.lock.unlock()
                    n += 1
                }
            }
            th.qualityOfService = .userInteractive
            th.start()
        }

        func halt() { running = false }

        /// Lo que ha sonado entre dos horas.
        func heard(_ from: Double, _ to: Double) -> [Float] {
            lock.lock()
            defer { lock.unlock() }
            let t = t0 + Double(LinkTest.block) / LinkTest.sr
            let i = max(0, Int((from - t) * LinkTest.sr)), j = min(audio.count, Int((to - t) * LinkTest.sr))
            return i < j ? Array(audio[i..<j]) : []
        }
    }

    /// El enlace: JSON de ida y vuelta, con retraso, y en orden.
    final class Wire {
        var delay: () -> Double = { 0.001 }
        var transport = "usb"
        var up = false
        let mac: Machine, pad: Machine
        private var busyUntil = [Date.distantPast, Date.distantPast]
        private var queue: [[Data]] = [[], []]
        var bytes = 0

        init(_ mac: Machine, _ pad: Machine) { self.mac = mac; self.pad = pad }

        private func carry(_ m: RemoteMessage, to: Machine, _ dir: Int) {
            guard up, let data = m.encoded() else { return }
            bytes += data.count
            let at = max(Date().addingTimeInterval(delay()), busyUntil[dir])
            busyUntil[dir] = at
            let id = ObjectIdentifier(self)
            // En orden, como TCP: cada aviso entrega el primero de la cola (dos con la misma hora podían cruzarse).
            queue[dir].append(data)
            DispatchQueue.main.asyncAfter(deadline: .now() + at.timeIntervalSinceNow) { [weak self] in
                guard let self, !queue[dir].isEmpty else { return }
                let first = queue[dir].removeFirst()
                guard up, let msg = RemoteMessage.decode(Data(first.dropLast())) else { return }
                if case .launchControl(let m) = msg { to.hub.receive(m, from: id) }
                if case .mirror(let m) = msg { to.mirror.receive(m) }
            }
        }

        func connect() {
            up = true
            let id = ObjectIdentifier(self)
            mac.mirror.send = { [weak self] in guard let self else { return }; carry(.mirror($0), to: pad, 0) }
            pad.mirror.send = { [weak self] in guard let self else { return }; carry(.mirror($0), to: mac, 1) }
            mac.hub.peerUp(id, transport: { [weak self] in self?.transport ?? "" }, send: { [weak self] in guard let self else { return }; carry($0, to: pad, 0) })
            pad.hub.peerUp(id, transport: { [weak self] in self?.transport ?? "" }, send: { [weak self] in guard let self else { return }; carry($0, to: mac, 1) })
        }

        func cut() {
            up = false
            let id = ObjectIdentifier(self)
            mac.hub.peerDown(id)
            pad.hub.peerDown(id)
            for m in [mac, pad] { m.mirror.stop("cortado", tell: false) }
        }
    }

    /// Desfase entre lo que suena en los dos (ms, positivo: el segundo va tarde) y parecido.
    static func lag(_ a: [Float], _ b: [Float], maxMs: Double = 60) -> (ms: Double, r: Double) {
        let n = min(a.count, b.count), m = Int(maxMs / 1000 * sr)
        guard n > 4 * m else { return (.infinity, 0) }
        func energy(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1) * Double($1) } }
        let core = a[m..<(n - m)]
        let ea = energy(core)
        func corr(_ d: Int, _ step: Int) -> Double {
            var s = 0.0
            var i = m
            while i < n - m { s += Double(a[i]) * Double(b[i + d]); i += step }
            return s * Double(step)
        }
        var best = (-Double.infinity, 0)
        for d in stride(from: -m, through: m, by: 8) { let c = corr(d, 4); if c > best.0 { best = (c, d) } }
        let near = best.1
        best = (-.infinity, near)
        for d in max(-m, near - 10)...min(m, near + 10) { let c = corr(d, 1); if c > best.0 { best = (c, d) } }
        let eb = energy(b[(m + best.1)..<(n - m + best.1)])
        return (Double(best.1) / sr * 1000, ea > 0 && eb > 0 ? best.0 / (ea * eb).squareRoot() : 0)
    }

    public static func run() -> [CheckResult] {
        var checks: [CheckResult] = []
        func check(_ n: String, _ ok: Bool, _ d: String = "") { checks.append(CheckResult(n, pass: ok, d)) }
        let mac = Machine(.mac), pad = Machine(.pad)
        let pump = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in mac.pair.pump(); pad.pair.pump() }
        RunLoop.main.add(pump, forMode: .common)
        defer { pump.invalidate(); mac.halt(); pad.halt() }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double, _ c: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if c() { return true }; wait(0.01) }
            return c()
        }
        // Un tema con cuatro clips; en el iPad, los mismos samples con el nombre que les pone la copia.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-link-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var macPaths: [URL] = []
        do {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("pad"), withIntermediateDirectories: true)
            let clips: [(String, StereoBuffer)] = [
                ("ritmo 1", Synth.drums(bpm: 120, bars: 2, sampleRate: sr)),
                ("ritmo 2", Synth.drums(bpm: 120, bars: 1, sampleRate: sr)),
                ("acordes 1", Synth.chords(key: MusicalKey(tonic: 9, mode: .minor), bpm: 120, bars: 4, sampleRate: sr)),
                ("solo en el Mac", Synth.drums(bpm: 120, bars: 1, sampleRate: sr)),
            ]
            for (i, c) in clips.enumerated() {
                let url = dir.appendingPathComponent("\(c.0) 120 bpm.wav")
                try AudioIO.writeWAV(c.1, to: url)
                macPaths.append(url)
                let id = SampleIdentity.digest(ofMacPath: url.path)
                mac.samples[id] = url.path
                guard i < 3 else { continue }
                let copy = dir.appendingPathComponent("pad/\(c.0) 120 bpm [\(id)].wav")
                try FileManager.default.copyItem(at: url, to: copy)
                pad.samples[id] = copy.path
            }
        } catch {
            return [CheckResult("preparar samples", pass: false, "\(error)")]
        }
        let a = mac.pair.a, b = pad.pair.a
        func fill(_ s: SessionController, _ m: Machine) {
            let ids = macPaths.map { SampleIdentity.digest(ofMacPath: $0.path) }
            for (i, id) in [SlotID(track: 0, scene: 0), SlotID(track: 0, scene: 1), SlotID(track: 1, scene: 0)].enumerated() {
                s.load(URL(fileURLWithPath: m.samples[ids[i]]!), into: id)
            }
        }
        fill(b, pad)
        mac.go()
        pad.go()

        // MARK: Launch Control
        let wire = Wire(mac, pad)
        let lc = mac.device
        mac.hub.start()
        pad.hub.start()
        lc.plug(true)
        wait(0.1)
        check("sin iPad, el mando del Mac maneja el Mac", mac.hub.controlled == .mac)
        lc.cc(16, 5, 127)
        check("fader en el Mac", a.mix[0].volumeDb == 6)
        wire.connect()
        check("llega el iPad por cable con tema: en automático pasa a manejarlo", until(1) { mac.hub.controlled == .pad })
        wait(0.1)
        lc.sent = []
        lc.cc(16, 6, 0)
        wait(0.1)
        check("fader por recoger: no salta al cambiar de aparato", b.mix[1].volumeDb == 0 && lc.sent.count > 0, "\(b.mix[1].volumeDb) dB")
        for v in stride(from: UInt8(10), through: 120, by: 10) { lc.cc(16, 6, v) }
        wait(0.1)
        check("al pasar por el volumen lo coge, y maneja el iPad", b.mix[1].volumeDb > 3 && a.mix[1].volumeDb == 0, "iPad \(b.mix[1].volumeDb) dB, Mac \(a.mix[1].volumeDb) dB")
        lc.press(45)
        check("mute en el iPad, y su LED se apaga en el mando del Mac", until(0.5) { b.mix[0].mute && lc.led(45) == [0, 0, 0] } && !a.mix[0].mute)
        lc.press(45)
        check("pantalla del mando con el tema del iPad", until(0.5) { lc.shows("Tema") })
        lc.press(116)
        check("Play lanza la escena en el iPad", until(1) { b.playingSlot[0] == 0 && b.playingSlot[1] == 0 } && !a.transportPlaying)
        let t = HostTime.now
        var ms: [Double] = []
        for i in 0..<20 {
            let t1 = HostTime.now, v = 0.2 + Double(i) * 0.03
            lc.cc(16, 13, UInt8(v * 127))
            _ = until(0.2) { abs(b.effects[0][0].amount - Double(UInt8(v * 127)) / 127) < 1e-6 }
            ms.append((HostTime.now - t1) * 1000)
        }
        _ = t
        ms.sort()
        check("un knob llega al iPad en menos de 20 ms por cable", ms[10] < 20, String(format: "mediana %.1f ms (enlace de 1 ms y sondeo de 10 ms incluidos)", ms[10]))
        lc.cc(7, 63, 127); lc.press(66); lc.cc(7, 63, 0)
        check("Shift + Mute/Select: de vuelta al Mac", until(0.5) { mac.hub.controlled == .mac } && mac.hub.target == .mac)
        lc.cc(7, 63, 127); lc.press(66); lc.cc(7, 63, 0)
        check("y otra vez al iPad", until(0.5) { mac.hub.controlled == .pad } && mac.hub.target == .pad)
        wire.cut()
        wait(0.1)
        lc.press(46)
        check("elegido el iPad y sin enlace: no toca el Mac", mac.hub.controlled == nil && !a.mix[1].mute && lc.shows("iPad sin conexion"))
        mac.hub.choose(target: .auto)
        check("en automático, sin iPad vuelve al Mac", mac.hub.controlled == .mac)
        wire.transport = "wifi"
        wire.delay = { Double.random(in: 0.008...0.016) }
        wire.connect()
        wait(0.2)
        check("por wifi, el automático no salta solo al iPad", mac.hub.controlled == .mac)
        pad.hub.choose(target: .pad)
        check("elegirlo desde el iPad", until(1) { mac.hub.controlled == .pad && pad.hub.controlled == .pad })
        lc.press(38)
        check("y maneja el iPad por wifi", until(1) { b.mix[1].solo })
        lc.press(38)
        wait(0.1)
        // Al revés: el mando en el iPad.
        lc.plug(false)
        pad.device.plug(true)
        wait(0.2)
        check("enchufado al iPad, maneja el iPad", pad.hub.controlled == .pad && mac.hub.deviceSide == .pad)
        mac.hub.choose(target: .mac)
        check("elegido desde el Mac, maneja el Mac", until(1) { pad.hub.controlled == .mac })
        pad.device.press(47)
        check("mute en el Mac desde el mando del iPad", until(1) { a.mix[2].mute } && !b.mix[2].mute)
        let bMac = mac.pair.makeB(synchronous: true)
        mac.hub.changed()
        wait(0.1)
        pad.device.cc(7, 63, 127); pad.device.press(102); pad.device.cc(7, 63, 0)
        wait(0.2)
        pad.device.press(48)
        check("Shift + Track ›: plato B del Mac", until(1) { bMac.mix[3].mute } && !a.mix[3].mute)
        mac.pair.removeB()
        pad.device.plug(false)
        mac.hub.choose(target: .auto, deck: .visible)
        pad.hub.choose(target: .auto, deck: .visible)
        b.stopAll()
        wait(0.2)

        // MARK: JUNTOS, por cable
        wire.cut()
        wire.transport = "usb"
        wire.delay = { 0.001 }
        wire.connect()
        a.setMute(2, false)
        b.launch(SlotID(track: 0, scene: 0))
        wait(1.3)
        mac.mirror.startWithTheirs()
        check("JUNTOS con el tema del iPad, ya sonando", until(3) { mac.mirror.isOn && pad.mirror.isOn } && a.slot(SlotID(track: 1, scene: 0)).status == .ready)
        check("suena el iPad y el Mac calla", mac.silent && !pad.silent && mac.mirror.sounds == .pad)
        check("el Mac se engancha a lo que ya sonaba", until(5) { a.playingSlot[0] == 0 })
        a.launch(SlotID(track: 1, scene: 0))
        check("lanzar en el Mac suena en el iPad", until(4) { b.playingSlot[1] == 0 } && until(1) { a.playingSlot[1] == 0 })
        b.setVolume(0, db: -6)
        b.setKey(MusicalKey(tonic: 0, mode: .major))
        a.setMute(1, true)
        a.setEffect(0, slot: 1, kind: .filter)
        a.setEffectAmount(0, slot: 1, amount: 0.4)
        wait(0.2)
        check("volumen y tono del iPad, en el Mac", a.mix[0].volumeDb == -6 && a.key.tonic == 0)
        check("mute y efecto del Mac, en el iPad", b.mix[1].mute && b.effects[0][1].kind == .filter && b.effects[0][1].amount == 0.4)
        a.setMute(1, false)
        a.setEffect(0, slot: 1, kind: .none)
        // Los dos a la vez con el mismo fader.
        for i in 0..<30 { a.setVolume(0, db: -Double(i % 12)); b.setVolume(0, db: -Double((i * 5) % 12)); wait(0.01) }
        wait(2.5)
        check("dos manos en el mismo fader: acaban igual", a.mix[0].volumeDb == b.mix[0].volumeDb, "\(a.mix[0].volumeDb) / \(b.mix[0].volumeDb)")
        let same = SessionMirror.flat(a) == SessionMirror.flat(b)
        check("todos los valores iguales", same, same ? "" : "\(SessionMirror.flat(a).filter { SessionMirror.flat(b)[$0.key] != $0.value })")
        wait(2)
        let end = HostTime.now - 0.1
        let l1 = lag(pad.heard(end - 1.8, end), mac.heard(end - 1.8, end))
        check("por cable, el audio de los dos va en el mismo punto (< 5 ms)", abs(l1.ms) < 5 && l1.r > 0.9, String(format: "%.2f ms, parecido %.3f", l1.ms, l1.r))
        a.setBpm(126)
        wait(4)
        let end2 = HostTime.now - 0.1
        let l2 = lag(pad.heard(end2 - 1.5, end2), mac.heard(end2 - 1.5, end2))
        check("tempo cambiado en el Mac: los dos a 126 y en el mismo punto", b.bpm == 126 && abs(l2.ms) < 5 && l2.r > 0.9, String(format: "%.2f ms, parecido %.3f", l2.ms, l2.r))
        a.load(macPaths[1], into: SlotID(track: 2, scene: 3))
        check("un clip cargado en el Mac aparece en el iPad", until(2) { b.slot(SlotID(track: 2, scene: 3)).status == .ready })
        a.load(macPaths[3], into: SlotID(track: 3, scene: 0))
        wait(0.5)
        check("si el iPad no tiene ese sample, lo dice", b.slot(SlotID(track: 3, scene: 0)).status == .empty && pad.mirror.message?.contains("Falta un clip") == true, pad.mirror.message ?? "")
        check("y no se lo quita al Mac", a.slot(SlotID(track: 3, scene: 0)).status == .ready)
        a.clear(SlotID(track: 2, scene: 3))
        check("vaciar una casilla en el Mac la vacía en el iPad", until(1) { b.slot(SlotID(track: 2, scene: 3)).status == .empty })
        mac.mirror.setSounds(.mac)
        wait(0.2)
        check("pasar el sonido al Mac", pad.silent && !mac.silent && pad.mirror.sounds == .mac)
        b.stopTrack(1)
        check("parar una pista desde el iPad la para en el Mac", until(4) { a.playingSlot[1] == nil && b.playingSlot[1] == nil })
        b.stopAll()
        check("parar todo en uno para los dos", until(1) { !a.transportPlaying && !b.transportPlaying })
        a.launch(SlotID(track: 0, scene: 1))
        check("lanzar con todo parado arranca los dos", until(2) { a.playingSlot[0] == 1 && b.playingSlot[0] == 1 })
        wait(0.5)
        let bytes0 = wire.bytes
        wait(1)
        let kbs = Double(wire.bytes - bytes0) / 1000
        check("en reposo, poco tráfico", kbs < 20, String(format: "%.1f kB/s", kbs))

        // MARK: Por wifi, con picos
        check("por cable, el que sigue mide su desfase", (pad.mirror.errorMs.map { abs($0) < 5 } ?? false), "\(pad.mirror.errorMs ?? .nan) ms")
        wire.delay = { Double.random(in: 0...1) < 0.1 ? Double.random(in: 0.06...0.12) : Double.random(in: 0.008...0.016) }
        // Más de 5 s: que el que sigue olvide lo rápido que iba el cable y mida solo con la wifi.
        wait(10)
        let end3 = HostTime.now - 0.1
        let l3 = lag(mac.heard(end3 - 1.5, end3), pad.heard(end3 - 1.5, end3))
        check("por wifi con picos, en el mismo punto (< 20 ms)", abs(l3.ms) < 20 && l3.r > 0.8, String(format: "%.2f ms, parecido %.3f; él cree %.1f ms", l3.ms, l3.r, pad.mirror.errorMs ?? .nan))
        b.launch(SlotID(track: 1, scene: 0))
        check("lanzar por wifi", until(4) { a.playingSlot[1] == 0 && b.playingSlot[1] == 0 })
        wire.cut()
        wait(0.6)
        check("se corta el enlace: el que suena sigue; el otro para y recupera el sonido", a.playingSlot[0] == 1 && !mac.silent && !b.transportPlaying && !pad.silent)
        return checks
    }
}
