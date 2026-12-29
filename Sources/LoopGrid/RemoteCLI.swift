import Combine
import Foundation
import LoopGridCore
import LoopGridRemote
import Network

/// Windowless LoopGrid to test the iPad (or a fake iPad) against it.
final class HeadlessHost: RemoteHost {
    let session: SessionController
    let host: AudioHost?
    var name: String
    var remoteTitle: String { name }
    var remoteDirty: Bool { false }
    var remoteSessions: [String] { [] }
    /// The file served: what an iPad in Standalone mode can copy.
    var sessionURL: URL?
    var remoteSessionFiles: [URL] { sessionURL.map { [$0] } ?? [] }
    var remoteChanges: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
    private var pump: Timer?

    init(file: SessionController.File, name: String, silent: Bool) {
        host = try? AudioHost()
        if silent { host?.setSilent(true) }
        session = SessionController(mixer: host?.mixer ?? Mixer(sampleRate: 48000))
        session.useCache = true
        self.name = name
        session.restore(file)
        session.scapes.open(name)
        pump = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.session.pump() }
    }

    func remoteOpen(_ name: String) {}
    func remoteSave() {}
}

enum RemoteCLI {
    /// Filters, parts, sequences and clocks (`RemoteGrid`), as the iPad uses them.
    private static func gridTest(_ filled: [(Int, Int)], send: (RemoteCommand) -> Void, state: @escaping () -> RemoteState?, meter: @escaping () -> RemoteMeters?,
                                 expect: (String, Double, () -> Bool) -> Void) {
        func param(_ t: String, _ v: Double) { send(.param(target: t, value: v)) }
        func grid() -> RemoteGrid? { state()?.grid }
        guard let g = grid(), let choice = g.barsChoices.first else { expect("filters in the state", 0.1) { false }; return }
        param("filter/bars", Double(choice.bars))
        expect("bars filter: the stated number pass", 2) { grid()?.bars == choice.bars && grid()?.passCount == choice.clips }
        param("filter/level", 0)
        expect("intensity filter, added", 2) { grid()?.level == 0 && (grid()?.passCount ?? 99) <= choice.clips && grid()?.summary == "\(choice.bars) \(choice.bars == 1 ? "bar" : "bars") · soft" }
        if let part = g.parts.first {
            param("filter/clear", 0)
            param("filter/part/\(part)", 1)
            expect("part filter: only the “\(part)” ones", 2) {
                guard let s = state(), let g = s.grid, g.part == part, g.bars == nil else { return false }
                return filled.allSatisfy { g.passes(track: $0.0, scene: $0.1) == (s.slots[$0.0][$0.1].part == part) }
            }
            param("filter/part", 0)
            expect("part filter: all", 2) { grid()?.part == nil }
        }
        param("filter/bars", Double(choice.bars))
        expect("filter set again", 2) { grid()?.pass != nil }
        param("filter/clear", 0)
        expect("clear filters", 2) { grid()?.pass == nil && grid()?.summary == nil }
        let t = filled[0].0, mine = filled.filter { $0.0 == t }.map(\.1)
        if mine.count >= 2 {
            let q = RemoteGrid.Sequence(label: "\(mine[0] + 1)-\(mine[1] + 1)", bars: 1)
            param("seq/\(t)/add/\(q.label)", 1)
            expect("sequence saved", 2) { grid()?.favorites[t].contains(q) == true && grid()?.suggested[t].contains(q) == false }
            param("seq/\(t)/toggle/\(q.label)", 1)
            expect("sequence: the first step comes in", 8) { grid()?.running[t]?.sequence == q && grid()?.running[t]?.step == 0 }
            expect("sequence: moves to the second", 8) { grid()?.running[t]?.step == 1 && state()?.tracks[t].playingSlot == mine[1] }
            // A meter from after the change (they arrive apart from the state).
            var fresh: ClipClock?
            expect("clip clock: runs inside its loop", 2) {
                guard let c = grid()?.clocks[t], let a = c.start, let n = c.length, let b = meter()?.beat, b >= a else { return false }
                fresh = ClipClock(now: b, start: a, length: n, loops: c.loops)
                return n > 0 && (0...1).contains(fresh!.fraction)
            }
            param("seq/\(t)/stop", 0)
            param("seq/\(t)/remove/\(q.label)", 1)
            expect("sequence gone", 2) { grid()?.running[t] == nil && grid()?.favorites[t].contains(q) == false }
        }
    }

    /// TCP socket connected to "host:port", like the one usbmuxd returns.
    static func rawSocket(_ target: String) -> Int32? {
        let parts = target.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]) else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, String(parts[0]), &addr.sin_addr)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if ok != 0 { close(fd); return nil }
        return fd
    }

    /// `serve SESION.json [--port N] [--seconds S] [--silent] [--advertise]`
    static func serve(_ rest: [String]) throws -> Int32 {
        guard let path = CLI.positional(rest).first else { throw CLI.usage }
        let url = URL(fileURLWithPath: path)
        let file = try JSONDecoder().decode(SessionController.File.self, from: Data(contentsOf: url))
        // Test server: AUTO saves stars and logs in a temporary folder.
        ImproMemory.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-serve-impro", isDirectory: true)
        // And LANDSCAPES, also in a temporary one (they start from zero in each test).
        // (`--scapes-dir DIR`: the ones in that folder, to test the landscape Remote with ready-made landscapes.)
        LandscapeRecorder.directory = CLI.option(rest, "--scapes-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-serve-paisajes-\(CLI.stamp())", isDirectory: true)
        // Clones asked for by a test client stay out of the library too.
        Cloner.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-serve-clones", isDirectory: true)
        let host = HeadlessHost(file: file, name: url.deletingPathExtension().lastPathComponent,
                                silent: rest.contains("--silent"))
        host.sessionURL = url
        let port = UInt16(CLI.option(rest, "--port") ?? "") ?? RemoteProtocol.defaultPort
        let bridge = RemoteBridge(host: host, port: port,
                                  advertise: rest.contains("--advertise") ? "LoopGrid (test)" : nil,
                                  usb: rest.contains("--usb"),
                                  scapePort: CLI.option(rest, "--scapes-port").flatMap { UInt16($0) },
                                  scapeName: rest.contains("--advertise-scapes") ? "LoopGrid (test)" : nil)
        // Plays usbmuxd in tests: the Mac opens the channel to the port on the iPad's cable.
        if let target = CLI.option(rest, "--connect-to"), let fd = rawSocket(target) {
            bridge.server.adopt(RemoteLink(socket: fd, description: "test \(target)"))
        }
        let seconds = Double(CLI.option(rest, "--seconds") ?? "0") ?? 0
        print("serving “\(host.name)” on port \(port)\(seconds > 0 ? " for \(Int(seconds)) s" : "")")
        let end = seconds > 0 ? Date().addingTimeInterval(seconds) : Date.distantFuture
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        _ = bridge
        return 0
    }

    /// A fake iPad: connects, taps everything and checks that the state responds.
    static func test(_ rest: [String]) throws -> Int32 {
        let port = UInt16(CLI.option(rest, "--port") ?? "") ?? RemoteProtocol.defaultPort
        // --raw-socket: the same path as the USB cable (an already connected descriptor).
        let link: RemoteLink
        if rest.contains("--raw-socket"), let fd = rawSocket("127.0.0.1:\(port)") {
            link = RemoteLink(socket: fd, description: "raw socket")
        } else {
            link = RemoteLink.connect(to: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        }
        var state: RemoteState?
        var meters: [RemoteMeters] = []
        var rtts: [Double] = []
        var ready = false
        var manifest: SyncManifest?
        var chunks: [FileChunk] = []
        link.onState = { s in if case .ready = s { ready = true } }
        link.onMessage = { msg in
            switch msg {
            case .state(let s): state = s
            case .meters(let m): meters.append(m)
            case .pong(let t): rtts.append((Date().timeIntervalSince1970 - t) * 1000)
            case .syncManifest(let m): manifest = m
            case .fileChunk(let c): chunks.append(c)
            default: break
            }
        }
        link.start()

        var checks: [CheckResult] = []
        func wait(_ seconds: Double, until cond: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if cond() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return cond()
        }
        func expect(_ name: String, within: Double = 2, _ detail: @autoclosure () -> String = "", _ cond: () -> Bool) {
            let t0 = Date()
            let ok = wait(within, until: cond)
            let ms = Date().timeIntervalSince(t0) * 1000
            checks.append(CheckResult(name, pass: ok, value: ms, limit: "< \(Int(within * 1000)) ms", ok ? "\(Int(ms)) ms" : "never arrived: \(detail())"))
        }
        func send(_ c: RemoteCommand) { link.send(.command(c)) }

        expect("connection", within: 5) { ready }
        link.send(.hello(RemoteHello(role: "pad", name: "Fake iPad")))
        expect("initial state", within: 5) { state != nil }
        expect("everything loaded", within: 120, "\(state?.slots.flatMap { $0 }.filter { $0.status == "loading" }.count ?? -1) loading") {
            state.map { !$0.slots.flatMap { $0 }.contains { $0.status == "loading" } } ?? false
        }
        guard let first = state else { CLI.printChecks(checks); return 1 }
        let filled = (0..<8).flatMap { t in (0..<8).map { (t, $0) } }.filter { first.slots[$0.0][$0.1].status == "ready" }
        let scene = filled.map(\.1).min() ?? 0

        for _ in 0..<20 {
            link.send(.ping(Date().timeIntervalSince1970))
            _ = wait(0.05) { false }
        }
        _ = wait(1) { rtts.count >= 20 }
        let sorted = rtts.sorted()
        let median = sorted.isEmpty ? .nan : sorted[sorted.count / 2]
        checks.append(CheckResult("round-trip latency", pass: median < 15, value: median, limit: "< 15 ms",
                                  "median of \(rtts.count) pings, max \(String(format: "%.1f", sorted.last ?? .nan)) ms"))

        send(.setVolume(track: 0, db: -12))
        expect("volume") { state?.tracks[0].volumeDb == -12 }
        send(.setMute(track: 1, on: true))
        expect("mute") { state?.tracks[1].mute == true }
        send(.setMute(track: 1, on: false))
        expect("unmute") { state?.tracks[1].mute == false }
        send(.setSolo(track: 2, on: true))
        expect("solo") { state?.tracks[2].solo == true }
        send(.setSolo(track: 2, on: false))
        expect("unsolo") { state?.tracks[2].solo == false }
        send(.setMaster(db: -2))
        expect("master") { state?.masterDb == -2 }
        send(.setQuantum(2))
        expect("quantize") { state?.quantum == 2 }
        send(.setQuantum(4))
        let bpm = (first.bpm + 3).rounded()
        send(.setBpm(bpm))
        expect("tempo") { state?.bpm == bpm }
        send(.setKey(tonic: (first.keyTonic + 2) % 12, minor: !first.keyMinor))
        expect("key") { state?.keyTonic == (first.keyTonic + 2) % 12 && state?.keyMinor == !first.keyMinor }
        // Back to how it was, so as not to make the re-warp do extra work.
        send(.setKey(tonic: first.keyTonic, minor: first.keyMinor))
        send(.setBpm(first.bpm))
        expect("back to the original tempo and key") { state?.bpm == first.bpm && state?.keyTonic == first.keyTonic }

        send(.launchScene(scene: scene))
        let inScene = filled.filter { $0.1 == scene }.map(\.0)
        expect("launch scene \(scene + 1)", within: 6, "\(state?.tracks.map { $0.playingSlot ?? -9 } ?? [])") {
            state?.playing == true && inScene.allSatisfy { state?.tracks[$0].playingSlot == scene }
        }
        meters.removeAll()
        _ = wait(1.0) { false }
        let sixteenths = Set(meters.map(\.sixteenth))
        checks.append(CheckResult("meters while playing", pass: meters.count >= 10 && sixteenths.count >= 4,
                                  value: Double(meters.count), limit: "≥ 10/s", "\(meters.count) messages, \(sixteenths.count) different positions"))
        if let other = filled.first(where: { $0.1 != scene }) {
            send(.launch(track: other.0, scene: other.1))
            expect("launch cell \(other.0 + 1),\(other.1 + 1) (queued)", within: 1) {
                state?.tracks[other.0].queuedSlot == other.1 || state?.tracks[other.0].playingSlot == other.1
            }
            expect("and it starts on its bar", within: 6) { state?.tracks[other.0].playingSlot == other.1 }
            send(.stopTrack(track: other.0))
            expect("stop track", within: 6) { state?.tracks[other.0].playingSlot == nil }
        }
        gridTest(filled, send: send, state: { state }, meter: { meters.last }) { name, within, cond in expect(name, within: within, "", cond) }
        groupTest(filled, send: send, state: { state }) { name, within, cond in expect(name, within: within, "", cond) }
        // SCRATCH: choose what plays on a track, fine waveform, playhead in the meters,
        // a timestamped gesture and exit.
        if let t = state?.tracks.firstIndex(where: { $0.playingSlot != nil }), let sc = state?.tracks[t].playingSlot {
            send(.scratch(.arm(track: t, scene: sc)))
            expect("scratch: clip chosen with its waveform", within: 2,
                   "\(state?.scratch.map { "track \($0.track), \($0.waveBytes.count) peaks, playing \($0.playing)" } ?? "no clip")") {
                state?.scratch?.track == t && state?.scratch?.waveBytes.count == ScratchWave.points && state?.scratch?.playing == true
            }
            meters.removeAll()
            _ = wait(0.5) { false }
            let heads = meters.compactMap(\.scratchHead)
            checks.append(CheckResult("scratch: the playhead arrives in the meters", pass: heads.count >= 5 && Set(heads).count >= 3,
                                      value: Double(heads.count), limit: "≥ 5 in 0.5 s", "\(Set(heads).count) different positions"))
            let t0 = Date().timeIntervalSince1970
            send(.scratch(.grab(t: t0, fader: 1, delay: 0.03)))
            for k in 1...30 {
                send(.scratch(.move(t: t0 + Double(k) / 120, d: -0.002 * Double(k), fader: 1)))
                _ = wait(1.0 / 120) { false }
            }
            send(.scratch(.release(t: t0 + 0.26)))
            send(.scratch(.disarm))
            expect("scratch: on leaving, no clip is chosen anymore", within: 2) { state != nil && state?.scratch == nil }
        }
        send(.param(target: "track/0/efecto/futuro", value: 0.5))
        send(.stopAll)
        expect("stop all", within: 2) { state?.playing == false }

        // AUTO over the protocol (the same as the iPad does).
        send(.param(target: "auto/on", value: 1))
        expect("AUTO: turning on starts", within: 3) { state?.auto?.on == true && state?.playing == true }
        send(.param(target: "auto/nudge", value: 1))
        expect("AUTO: more intensity") { (state?.auto?.bias ?? 0) > 0 }
        send(.param(target: "auto/hold", value: 1))
        expect("AUTO: hold still") { state?.auto?.hold == true }
        send(.param(target: "auto/rate", value: 4))
        expect("AUTO: 4 stars") { state?.auto?.stars == 4 }
        send(.param(target: "auto/on", value: 0))
        expect("AUTO: turning off doesn't stop the music") { state?.auto?.on == false && state?.playing == true }
        send(.stopAll)
        expect("stop all after AUTO", within: 2) { state?.playing == false }
        // "What next?": they arrive in the state, others are requested and one tap applies one.
        expect("suggestions in the state", within: 3) { (state?.suggestions?.cards.count ?? 0) >= 2 }
        if let before = state?.suggestions?.cards.map(\.id) {
            send(RemoteSuggestions.more)
            expect("“What next?” brings others", within: 3) { Set(state?.suggestions?.cards.map(\.id) ?? []) != Set(before) }
        }
        if let c = state?.suggestions?.cards.first {
            send(RemoteSuggestions.apply(c.id))
            expect("apply a suggestion: \(c.title)", within: 6) {
                guard let t = state?.tracks[c.track] else { return false }
                return c.kind == "quita" ? t.playingSlot == nil : (t.playingSlot != nil || (t.queuedSlot ?? -1) >= 0)
            }
            send(.stopAll)
            expect("stop after the suggestion", within: 3) { state?.playing == false }
        }

        // LANDSCAPES: they arrive in the state; applying a suggestion saves what was before and what comes out;
        // launching one leaves exactly its clips playing; star by hand.
        expect("landscapes in the state", within: 3) { state?.landscapes != nil }
        expect("suggestions with their reason (two parts)", within: 3) {
            (state?.suggestions?.cards ?? []).contains { !$0.reason.isEmpty && !($0.detail ?? []).isEmpty }
        }
        let scapesBefore = state?.landscapes?.scapes.count ?? 0
        send(.launchScene(scene: scene))
        expect("landscapes: the scene plays", within: 6) { inScene.allSatisfy { state?.tracks[$0].playingSlot == scene } }
        // More than one bar playing, at the session tempo (at 77 BPM, one is 3.1 s).
        _ = wait(1.5 * 240 / max(40, state?.bpm ?? 120)) { false }
        if let c = state?.suggestions?.cards.first {
            send(RemoteSuggestions.apply(c.id))
            expect("landscapes: applying “\(c.title)” saves what was playing and what comes out", within: 8,
                   "\(state?.landscapes?.scapes.count ?? -1) landscapes") {
                (state?.landscapes?.scapes.count ?? 0) >= scapesBefore + 2 && state?.landscapes?.sounding == true
            }
        }
        if let l = state?.landscapes, let first = l.scapes.first, l.scapes.count >= 2 {
            expect("landscapes: played transition with score and reason", within: 2) {
                state?.landscapes?.links.contains { $0.lived > 0 && (0...100).contains($0.score) && !$0.reason.isEmpty } ?? false
            }
            send(RemoteLandscapes.launch(first.id))
            expect("landscapes: launching the first one leaves exactly its clips playing", within: 6,
                   "\(state?.tracks.map { $0.playingSlot ?? -1 } ?? []) against \(first.scenes)") {
                guard let s = state else { return false }
                return s.landscapes?.current == first.id && (0..<8).allSatisfy { t in
                    s.tracks[t].playingSlot == (first.scenes[t] >= 0 ? first.scenes[t] : nil) }
            }
            send(RemoteLandscapes.star(first.id))
            expect("landscapes: star by hand") { state?.landscapes?.scape(first.id)?.isFavorite == true }
            let bytes = (try? JSONEncoder().encode(state?.landscapes)).map(\.count) ?? 0
            checks.append(CheckResult("landscapes: size in the state", pass: bytes < 4000, value: Double(bytes), limit: "< 4000 B",
                                      "\(bytes) B with \(state?.landscapes?.scapes.count ?? 0) landscapes and \(state?.landscapes?.links.count ?? 0) transitions"))
        }
        send(.stopAll)
        expect("stop after the landscapes", within: 3) { state?.playing == false }

        // Standalone mode: list of what can be copied, and a whole sample, slice by slice.
        send(.syncRequest)
        expect("list for Standalone mode", within: 3) { manifest != nil }
        if let file = manifest?.files.max(by: { $0.size < $1.size }) {
            var copy = Data()
            let t0 = Date()
            while copy.count < file.size {
                chunks.removeAll()
                send(.fetchFile(path: file.path, offset: copy.count))
                guard wait(3, until: { !chunks.isEmpty }), let c = chunks.first, c.offset == copy.count, !c.data.isEmpty else { break }
                copy.append(c.data)
            }
            let secs = Date().timeIntervalSince(t0)
            let same = copy == (try? Data(contentsOf: URL(fileURLWithPath: file.path)))
            checks.append(CheckResult("copy the largest sample", pass: same, value: Double(copy.count) / 1e6 / max(secs, 1e-3),
                                      limit: "identical", String(format: "%.1f MB in %.2f s; %d sessions and %d files on the list",
                                                                 Double(copy.count) / 1e6, secs, manifest?.sessions.count ?? 0,
                                                                 manifest?.files.count ?? 0)))
        }
        chunks.removeAll()
        send(.fetchFile(path: "/etc/passwd", offset: 0))
        _ = wait(0.5) { !chunks.isEmpty }
        checks.append(CheckResult("gives no files outside the list", pass: chunks.isEmpty, "/etc/passwd"))

        link.cancel()
        CLI.printChecks(checks)
        return checks.allSatisfy(\.pass) ? 0 : 1
    }
}
