import Foundation
import LoopGridCore
import LoopGridRemote

/// `link-pad SESION.json (--connect-to 127.0.0.1:47821 | --usb)`: el Mac de verdad (sin ventana y
/// mudo, con un Launch Control simulado) contra la app del iPad de verdad, en el simulador o por el
/// cable. La app tiene que estar en Autónomo con esa misma sesión abierta.
enum LinkPadTest {
    static func run(_ rest: [String]) throws -> Int32 {
        guard let path = CLI.positional(rest).first else { throw CLI.usage }
        let url = URL(fileURLWithPath: path)
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-link-paisajes-\(CLI.stamp())", isDirectory: true)
        let host = HeadlessHost(file: file, name: url.deletingPathExtension().lastPathComponent, silent: true)
        let s = host.session
        let device = LinkTest.FakeDevice()
        let hub = LaunchControlHub(side: .mac, name: "Mac de prueba", device: device, defaults: nil)
        hub.session = { _ in s }
        hub.title = { host.name }
        let mirror = SessionMirror(side: .mac)
        mirror.session = { s }
        mirror.title = { host.name }
        mirror.send = { hub.bestPeer?.send(.mirror($0)) }
        mirror.onChange = { hub.together = mirror.isOn ? mirror.sounds : nil }
        SampleIndexByID.shared.refresh(url.deletingLastPathComponent())
        mirror.locate = { SampleIndexByID.shared.path($0) }
        var opened: (slots: Int, missing: Int)?
        mirror.open = { start, done in
            guard var f = try? JSONDecoder().decode(SessionController.File.self, from: Data(start.json.utf8)) else { done(.failure(.init("json"))); return }
            let all = f.slots.count
            f.slots = f.slots.compactMap { e in var e = e; guard let p = SampleIndexByID.shared.path(e.path) else { return nil }; e.path = p; return e }
            opened = (all, all - f.slots.count)
            s.restore(f)
            done(.success([]))
        }
        let bridge = RemoteBridge(host: host, port: 0, advertise: nil, usb: rest.contains("--usb"), controller: hub, mirror: { m, _ in mirror.receive(m) })
        if let target = CLI.option(rest, "--connect-to") {
            guard let fd = RemoteCLI.rawSocket(target) else { print("no hay nadie en \(target)"); return 1 }
            bridge.server.adopt(RemoteLink(socket: fd, description: "prueba \(target)"))
        }
        var checks: [CheckResult] = []
        func wait(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        func until(_ t: Double, _ c: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(t)
            while Date() < end { if c() { return true }; wait(0.01) }
            return c()
        }
        func check(_ n: String, _ ok: Bool, _ d: String = "") { checks.append(CheckResult(n, pass: ok, d)) }
        hub.start()
        check("la app del iPad saluda, en Autónomo y con un tema", until(15) { hub.bestPeer?.status?.ready == true }, hub.bestPeer?.status?.title ?? "nada")
        _ = until(30) { !s.isBusy }
        device.plug(true)
        check("en automático, el mando va al iPad por cable", until(2) { hub.controlled == .pad })
        check("LEDs y pantalla desde el iPad", until(2) { device.led(45) != nil && device.shows(hub.bestPeer?.status?.title ?? "?") })
        let before = device.led(38)
        device.press(38)
        check("solo en el iPad: su LED vuelve encendido", until(2) { device.led(38) == [127, 100, 0] }, "\(before ?? []) → \(device.led(38) ?? [])")
        device.press(38)
        check("y apagado", until(2) { device.led(38) == before })
        var ms: [Double] = []
        for i in 0..<20 {
            let t = HostTime.now, want: [UInt8] = i % 2 == 0 ? [127, 100, 0] : [8, 8, 8]
            device.press(39)
            while HostTime.now - t < 0.5, device.led(39) != want { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
            ms.append((HostTime.now - t) * 1000)
        }
        ms.sort()
        check("del botón a su LED, ida y vuelta", ms[10] < 60, String(format: "mediana %.1f ms, peor %.1f ms", ms[10], ms[19]))
        mirror.startWithTheirs()
        check("JUNTOS con el tema del iPad", until(10) { mirror.isOn }, mirror.message ?? "\(opened?.slots ?? 0) clips, faltan \(opened?.missing ?? 0)")
        check("están todos los samples", opened.map { $0.missing == 0 && $0.slots > 0 } ?? false)
        _ = until(40) { !s.isBusy }
        let scene = (0..<SessionController.scenes).first { sc in (0..<3).allSatisfy { s.slot(SlotID(track: $0, scene: sc)).status == .ready } } ?? 0
        s.launchScene(scene)
        check("escena lanzada en el Mac", until(8) { s.playingSlot[0] == scene && s.playingSlot[1] == scene })
        s.setVolume(2, db: -11)
        s.setMute(1, true)
        wait(6)
        // Lo que suena en el iPad manda cada segundo su lista: si no lo hubiera cogido, aquí se habría deshecho.
        check("el iPad ha cogido la escena, el volumen y el mute", s.playingSlot[0] == scene && s.mix[2].volumeDb == -11 && s.mix[1].mute)
        check("en el mismo punto", mirror.errorMs.map { abs($0) < 10 } ?? false, String(format: "%.1f ms", mirror.errorMs ?? .nan))
        if let shot = CLI.option(rest, "--pause") { print("pausa"); fflush(stdout); wait(Double(shot) ?? 5) }
        mirror.setSounds(.mac)
        wait(3)
        check("pasa a sonar el Mac y siguen juntos", mirror.isOn && s.playingSlot[0] == scene)
        s.setMute(1, false)
        s.stopAll()
        wait(1)
        mirror.stop()
        wait(1)
        mirror.startWithMine()
        check("JUNTOS con el tema del Mac", until(15) { mirror.isOn }, mirror.message ?? "")
        wait(1)
        mirror.stop()
        wait(0.5)
        CLI.printChecks(checks)
        _ = bridge
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
