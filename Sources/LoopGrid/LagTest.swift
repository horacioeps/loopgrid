import AppKit
import LoopGridCore
import SwiftUI

/// `lag-test [SESION.json] [--seconds 6] [--page clips|pads|scapes] [--sample FICHERO]`: how long it takes to obey a
/// Launch Control fader with the window painting and eight clips playing (unheard). The controller's messages come
/// in on the main thread, the one that paints: if painting is costly, the controller stutters.
enum LagTest {
    static func run(_ rest: [String]) -> Int32 {
        func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-lag-test-\(CLI.stamp())")
        let path = CLI.positional(rest).first ?? (NSHomeDirectory() + "/Music/LoopGrid/Sesiones/night-drive (v4).json")
        let seconds = CLI.option(rest, "--seconds").flatMap(Double.init) ?? 6
        let model = AppModel(options: LaunchOptions(["--open", path, "--silent", "--offscreen"]))
        let end = Date().addingTimeInterval(120)
        repeat { pump(0.2) } while model.session.isBusy && Date() < end
        let size = CGSize(width: 1500, height: 900)
        let host = NSHostingView(rootView: LoopGridRoot(model: model).environment(\.controlActiveState, .key))
        let window = OffscreenWindow(contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                                     styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        pump(1)
        switch CLI.option(rest, "--page") {
        case "pads": model.page = .pads
        case "scapes": model.page = .scapes
        default: break
        }

        /// 100 messages per second, like a moving fader. How long each one waits, in ms.
        func measure(_ name: String, moving: Bool) -> [Double] {
            var waits: [Double] = []
            let device = LaunchControlXL3(session: model.session, title: { "test" })
            device.sink = { _ in }
            let inbox = MidiInbox()
            let n = Int(seconds * 100), done = DispatchSemaphore(value: 0)
            let c0 = clock()
            let wall = Date()
            // `--sample FICHERO`: where the time goes while the fader is moved.
            var sampler: Process?
            if moving, let out = CLI.option(rest, "--sample") {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "3", "-file", out]
                try? p.run()
                sampler = p
            }
            DispatchQueue.global(qos: .userInteractive).async {
                for i in 0..<n {
                    let sent = DispatchTime.now().uptimeNanoseconds
                    DispatchQueue.main.async { waits.append(Double(DispatchTime.now().uptimeNanoseconds - sent) / 1e6) }
                    if moving { inbox.add([[0xBF, 5, UInt8(64 + 40 * sin(Double(i) / 20))]]) { device.handle($0) } }
                    usleep(10_000)
                }
                done.signal()
            }
            while done.wait(timeout: .now()) == .timedOut { pump(0.05) }
            sampler?.waitUntilExit()
            pump(0.3)
            waits.sort()
            let cpu = Double(clock() - c0) / Double(CLOCKS_PER_SEC) / Date().timeIntervalSince(wall) * 100
            func p(_ q: Double) -> Double { waits[min(waits.count - 1, Int(Double(waits.count) * q))] }
            print(String(format: "%@: median %.1f ms · p95 %.1f · worst %.1f · CPU %.0f %%", name, p(0.5), p(0.95), waits.last ?? 0, cpu))
            return [p(0.5), p(0.95), waits.last ?? 0]
        }
        _ = measure("stopped, fader still", moving: false)
        model.session.launchScene(0)
        pump(4)
        let playing = model.session.playingSlot.compactMap { $0 }.count
        print("\(playing) clips playing")
        _ = measure("playing, fader still", moving: false)
        let m = measure("playing, fader moving", moving: true)
        // What it costs to prepare what is sent to the iPad: done on the same thread, on each change.
        let t0 = Date()
        for _ in 0..<100 { _ = RemoteAdapter.state(model.session, title: "test", dirty: false, sessions: []) }
        print(String(format: "state for the iPad: %.2f ms each time", Date().timeIntervalSince(t0) * 10))
        let ok = playing > 0 && m[1] < 30
        print("\(ok ? "PASS" : "FAIL")  the controller does not wait for the screen (p95 < 30 ms)")
        return ok ? 0 : 1
    }
}
