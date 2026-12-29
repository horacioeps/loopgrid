import Foundation
import LoopGridCore
import LoopGridRemote

/// `link-pad SESION.json (--connect-to 127.0.0.1:47821 | --usb)`: the real Mac (windowless and
/// mute, with a simulated Launch Control) against the real iPad app, in the simulator or over the
/// cable. The app has to be in Standalone with that same session open.
enum LinkPadTest {
    static func run(_ rest: [String]) throws -> Int32 {
        guard let path = CLI.positional(rest).first else { throw CLI.usage }
        let url = URL(fileURLWithPath: path)
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-link-paisajes-\(CLI.stamp())", isDirectory: true)
        let host = HeadlessHost(file: file, name: url.deletingPathExtension().lastPathComponent, silent: true)
        let s = host.session
        let device = LinkTest.FakeDevice()
        let hub = LaunchControlHub(side: .mac, name: "Test Mac", device: device, defaults: nil)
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
            guard let fd = RemoteCLI.rawSocket(target) else { print("there is nobody at \(target)"); return 1 }
            bridge.server.adopt(RemoteLink(socket: fd, description: "test \(target)"))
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
        check("the iPad app says hello, in Standalone and with a song", until(15) { hub.bestPeer?.status?.ready == true }, hub.bestPeer?.status?.title ?? "nothing")
        _ = until(30) { !s.isBusy }
        device.plug(true)
        check("in automatic, the controller goes to the iPad by cable", until(2) { hub.controlled == .pad })
        check("LEDs and screen from the iPad", until(2) { device.led(45) != nil && device.shows(hub.bestPeer?.status?.title ?? "?") })
        let before = device.led(38)
        device.press(38)
        check("solo on the iPad: its LED comes back lit", until(2) { device.led(38) == [127, 100, 0] }, "\(before ?? []) → \(device.led(38) ?? [])")
        device.press(38)
        check("and off", until(2) { device.led(38) == before })
        var ms: [Double] = []
        for i in 0..<20 {
            let t = HostTime.now, want: [UInt8] = i % 2 == 0 ? [127, 100, 0] : [8, 8, 8]
            device.press(39)
            while HostTime.now - t < 0.5, device.led(39) != want { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
            ms.append((HostTime.now - t) * 1000)
        }
        ms.sort()
        check("from the button to its LED, round trip", ms[10] < 60, String(format: "median %.1f ms, worst %.1f ms", ms[10], ms[19]))
        mirror.startWithTheirs()
        check("TOGETHER with the iPad's song", until(10) { mirror.isOn }, mirror.message ?? "\(opened?.slots ?? 0) clips, \(opened?.missing ?? 0) missing")
        check("all the samples are there", opened.map { $0.missing == 0 && $0.slots > 0 } ?? false)
        _ = until(40) { !s.isBusy }
        let scene = (0..<SessionController.scenes).first { sc in (0..<3).allSatisfy { s.slot(SlotID(track: $0, scene: sc)).status == .ready } } ?? 0
        s.launchScene(scene)
        check("scene launched on the Mac", until(8) { s.playingSlot[0] == scene && s.playingSlot[1] == scene })
        s.setVolume(2, db: -11)
        s.setMute(1, true)
        wait(6)
        // What plays on the iPad sends its list every second: if not taken, it would be undone here.
        check("the iPad has picked up the scene, the volume and the mute", s.playingSlot[0] == scene && s.mix[2].volumeDb == -11 && s.mix[1].mute)
        check("at the same point", mirror.errorMs.map { abs($0) < 10 } ?? false, String(format: "%.1f ms", mirror.errorMs ?? .nan))
        if let shot = CLI.option(rest, "--pause") { print("pause"); fflush(stdout); wait(Double(shot) ?? 5) }
        mirror.setSounds(.mac)
        wait(3)
        check("the Mac takes over the sound and they stay together", mirror.isOn && s.playingSlot[0] == scene)
        s.setMute(1, false)
        s.stopAll()
        wait(1)
        mirror.stop()
        wait(1)
        mirror.startWithMine()
        check("TOGETHER with the Mac's song", until(15) { mirror.isOn }, mirror.message ?? "")
        wait(1)
        mirror.stop()
        wait(0.5)
        CLI.printChecks(checks)
        _ = bridge
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
