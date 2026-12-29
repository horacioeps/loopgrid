import AppKit
import LoopGridCore
import LoopGridRemote
import Network

/// `tablet-test [SESION.json]`: the tablet as Remote, over the real network (a connection to this same Mac):
/// the code, the origin, the commands and what is drawn. `tablet-serve SESION.json [--port N] [--seconds S]`:
/// leaves it running, silent, to open the page with a browser.
enum TabletTest {
    static func load(_ rest: [String]) -> AppModel {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-tablet-test-\(CLI.stamp())")
        let path = CLI.positional(rest).first ?? (NSHomeDirectory() + "/Music/LoopGrid/Sesiones/night-drive (v2).json")
        let model = AppModel(options: LaunchOptions(["--open", path, "--silent", "--offscreen"]))
        model.tablet.remember = false
        let end = Date().addingTimeInterval(120)
        repeat { pump(0.2) } while model.session.isBusy && Date() < end
        return model
    }

    static func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    static func serve(_ rest: [String]) -> Int32 {
        func opt(_ n: String) -> String? { rest.firstIndex(of: n).flatMap { rest.indices.contains($0 + 1) ? rest[$0 + 1] : nil } }
        let m = load(rest)
        if let b = opt("--deck-b") { m.loadB(URL(fileURLWithPath: b)) }
        if let c = opt("--deck-c") { m.loadExtra(2, URL(fileURLWithPath: c), role: .net) }
        m.tablet.setOn(true, port: UInt16(opt("--port") ?? "") ?? 0)
        pump(0.5)
        print("port \(m.tablet.port) code \(m.tablet.code)")
        fflush(stdout)
        pump(Double(opt("--seconds") ?? "") ?? 300)
        return 0
    }

    static func run(_ rest: [String]) -> Int32 {
        var fails = 0, total = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            total += 1
            if !ok { fails += 1 }
            print("\(ok ? "PASS" : "FAIL")  tablet: \(name)\(detail.isEmpty ? "" : "  · \(detail)")")
        }
        let model = load(rest), t = model.tablet, s = model.session
        check("off by default in tests", !t.on)
        t.setOn(true, port: 0)
        var until = Date().addingTimeInterval(5)
        while t.port == 0 && Date() < until { pump(0.05) }
        check("it listens and has a 4-digit code", t.port > 0 && t.code.count == 4, "port \(t.port)")
        let base = "127.0.0.1:\(t.port)"

        final class Socket {
            let task: URLSessionWebSocketTask
            var got: [[String: Any]] = []
            var closed = false
            init(_ host: String, origin: String) {
                var r = URLRequest(url: URL(string: "ws://\(host)/ws")!)
                r.setValue(origin, forHTTPHeaderField: "Origin")
                task = URLSession.shared.webSocketTask(with: r)
                task.resume()
                next()
            }
            func next() {
                task.receive { [weak self] r in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        switch r {
                        case .success(.string(let x)):
                            if let o = (try? JSONSerialization.jsonObject(with: Data(x.utf8))) as? [String: Any] { self.got.append(o) }
                            self.next()
                        case .success: self.next()
                        case .failure: self.closed = true
                        }
                    }
                }
            }
            func send(_ o: [String: Any]) {
                let d = try! JSONSerialization.data(withJSONObject: o)
                task.send(.string(String(decoding: d, as: UTF8.self))) { _ in }
            }
            var state: [String: Any]? { got.last { $0["t"] as? String == "s" } }
            var noes: Int { got.filter { $0["t"] as? String == "no" }.count }
        }
        func wait(_ s: Double = 3, _ ok: () -> Bool) -> Bool {
            let e = Date().addingTimeInterval(s)
            while !ok() && Date() < e { pump(0.02) }
            return ok()
        }

        var page: String?, other = 0
        URLSession.shared.dataTask(with: URL(string: "http://\(base)/")!) { d, _, _ in DispatchQueue.main.async { page = d.map { String(decoding: $0, as: UTF8.self) } ?? "" } }.resume()
        URLSession.shared.dataTask(with: URL(string: "http://\(base)/otra")!) { _, r, _ in DispatchQueue.main.async { other = (r as? HTTPURLResponse)?.statusCode ?? -1 } }.resume()
        _ = wait { page != nil && other != 0 }
        check("it serves the page, whole, and nothing else", page == TabletPage.html && other == 404, "\(page?.utf8.count ?? 0) bytes")
        check("the page does not carry the code inside", page?.contains(t.code) == false || TabletPage.html.contains(t.code))

        let foreign = Socket(base, origin: "http://otra-web.example")
        check("another website cannot get in", wait { foreign.closed })

        let bad = Socket(base, origin: "http://" + base)
        let wrong = t.code == "0000" ? "1111" : "0000"
        s.stopAll()
        bad.send(["c": "play"])
        bad.send(["c": "code", "v": wrong])
        check("with another code, no; and without a code it controls nothing", wait { bad.noes == 1 } && !s.transportPlaying && bad.state == nil && t.clients == 0)
        for _ in 0..<4 { bad.send(["c": "code", "v": wrong]) }
        _ = wait { bad.noes == 5 }
        bad.send(["c": "code", "v": t.code])
        check("after 5 failures, not even with the right one", wait { bad.noes == 6 } && bad.state == nil && bad.got.last?["wait"] != nil)
        t.unlock()

        let k = Socket(base, origin: "http://" + base)
        k.send(["c": "code", "v": t.code])
        check("with the code, it gets in and receives the session", wait { k.state != nil } && t.clients == 1)
        let slots = k.state?["slots"] as? [[Any]] ?? []
        let names = slots.flatMap { $0 }.compactMap { ($0 as? [String: Any])?["n"] as? String }
        check("all the clips are shown", names.count == (0..<8).flatMap { t in (0..<8).map { s.slot(SlotID(track: t, scene: $0)) } }.filter { $0.status != .empty }.count,
              "\(names.count) clips, \(t.state().utf8.count) bytes")
        check("the session's scale is sent", (k.state?["scale"] as? [Int]) == s.scale.intervals(for: s.key) && (k.state?["tonic"] as? Int) == s.key.tonic)

        k.send(["c": "launch", "t": 0, "s": 0])
        check("launch a clip", wait { s.playingSlot[0] == 0 || s.queuedSlot[0] == 0 } && s.transportPlaying)
        k.send(["c": "mute", "t": 1])
        check("mute, and it shows on the tablet", wait { s.mix[1].mute } && wait { ((k.state?["tracks"] as? [[String: Any]])?[1]["m"] as? Bool) == true })
        var events: [(Int, Int)] = []
        let old = s.onEvent
        s.onEvent = { e in if case .drumHit(let p, _, let st, _, _) = e { events.append((p, st)) }; old?(e) }
        k.send(["c": "open"])
        _ = wait(10) { !s.drums.padNames.allSatisfy(\.isEmpty) }
        pump(0.5)
        k.send(["c": "hit", "p": 0])
        k.send(["c": "note", "p": 0, "n": 60])
        pump(0.5)
        let want = DrumCatalog.semis(toMidi: 60, samplePitch: s.drums.padPitches[0], tonic: s.key.tonic)
        check("play a pad and a note, with its pitch", wait { events.count >= 2 } && events[0] == (0, 0) && events[1] == (0, want), "\(events), middle C: \(want) semitones")
        k.send(["c": "tone", "i": 1, "n": 64])
        check("the keys have their own sounds", (k.state?["tones"] as? [String]) == Tones.names)
        check("the pads have names", !((k.state?["pads"] as? [String]) ?? []).allSatisfy(\.isEmpty))
        // Invalid input breaks nothing.
        for o: [String: Any] in [["c": "launch", "t": 99, "s": -1], ["c": "vol", "t": 0, "v": 1e300], ["c": "hit", "p": "x"], ["c": "deck", "d": 3], ["c": "nada"], ["x": 1]] { k.send(o) }
        k.send(["c": "ping"])
        check("meaningless commands: it stays alive", wait { k.got.contains { $0["t"] as? String == "pong" } } && s.mix[0].volumeDb <= 6 && model.deck == 0)

        // CONNECTIONS: the tablet appears with its medium and its delay, measured.
        _ = wait(6) { !(t.browsers.first?.rtts ?? []).isEmpty }
        model.wiring.refresh()
        let me = model.wiring.map.inputs.first { $0.id.hasPrefix("web-") }
        check("it shows in CONNECTIONS, with its latency measured", me?.live == true && (me?.roundTrip).map { $0 > 0 && $0 < 200 } == true && me?.way == .local, me.map { "\($0.name) · \($0.wayText) · \($0.roundTrip ?? -1) ms" } ?? "does not show")
        var padPort: UInt16 = 0
        model.openRemoteForTests { padPort = $0 }
        _ = wait(5) { padPort != 0 }
        let hellos = [RemoteHello(role: "pad", name: "Test iPad", app: "LoopGrid Pad 9.9 (1)", system: "iPadOS 26.1", model: "iPad13,4"),
                      RemoteHello(role: "pad", name: "Old iPhone", mode: "standalone"), RemoteHello(role: "claude", name: "Claude", app: "LoopGrid mcp v0")]
        let fakes = hellos.map { h -> RemoteLink in
            let l = RemoteLink.connect(to: .hostPort(host: "127.0.0.1", port: .init(rawValue: padPort)!))
            l.onState = { [weak l] st in if case .ready = st { l?.send(.hello(h)) } }
            l.onMessage = { [weak l] m in if case .ping(let t) = m { l?.send(.pong(t)) } }
            l.start()
            return l
        }
        func node(_ name: String) -> WiringModel.Node? { model.wiring.refresh(); return model.wiring.map.inputs.first { $0.name == name } }
        _ = wait(6) { node("Test iPad")?.roundTrip != nil && node("Claude")?.roundTrip != nil }
        let pad = node("Test iPad"), oldPhone = node("Old iPhone"), claude = node("Claude")
        check("the iPad shows with its version, system and latency", pad?.software == "LoopGrid Pad 9.9 (1)" && pad?.system == "iPadOS 26.1 · iPad13,4" && pad?.roundTrip != nil && pad?.plays == true, "\(pad?.roundTrip ?? -1) ms")
        check("an old app shows without a version, and Claude separately", oldPhone != nil && oldPhone?.software == nil && oldPhone?.plays == false && claude?.software == "LoopGrid mcp v0")
        fakes.forEach { $0.cancel() }
        check("when it leaves, it shows as disconnected", wait(5) { node("Test iPad")?.live != true })
        let old2 = WiringModel.browser("Mozilla/5.0 (iPad; CPU OS 6_1_3 like Mac OS X) AppleWebKit/536.26 (KHTML, like Gecko) Version/6.0 Mobile/10B329 Safari/8536.25")
        check("it recognizes the iPad 2 by its browser", old2.name == "iPad" && old2.system == "iOS 6.1.3" && old2.app == "Safari", "\(old2)")
        check("short names on the clips", SlotInfo.shortName("night-drive Batería 7 (medio tiempo) 77 bpm 2c", title: "night-drive (v4)") == "Half time · 7"
            && SlotInfo.shortName("night-drive Bajo 1 77 bpm Am 2c", title: "night-drive (v4)") == "Bass 1" && SlotInfo.shortName("US Rhodes E1", title: "night-drive (v4)") == "US Rhodes E1")

        k.send(["c": "stopAll"])
        check("stop all", wait { !s.transportPlaying })
        t.newCode()
        check("when the code changes, it is sent off", wait { k.closed && t.clients == 0 })
        t.setOn(false)
        until = Date().addingTimeInterval(0.3)
        while Date() < until { pump(0.05) }
        let late = Socket(base, origin: "http://" + base)
        check("off, there is nobody", wait(5) { late.closed })
        print("\n\(total - fails)/\(total) checks passed")
        return fails == 0 ? 0 : 1
    }
}
