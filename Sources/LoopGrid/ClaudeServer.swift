import Foundation
import LoopGridCore
import LoopGridRemote
import Network

/// `LoopGrid mcp`: MCP server over standard input and output so that Claude can control the LoopGrid
/// open on this Mac. It talks to it over the same connection as the iPad in Remote, always locally.
///
///     claude mcp add loopgrid -- /Applications/LoopGrid.app/Contents/MacOS/LoopGrid mcp
enum ClaudeServer {
    /// Where the app listens: it writes it itself on opening.
    static var portFile: URL { AppModel.supportDir.appendingPathComponent("puerto.json") }
    struct Where: Codable { var port: UInt16; var pid: Int32 }

    static func publish(port: UInt16) {
        try? FileManager.default.createDirectory(at: AppModel.supportDir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Where(port: port, pid: getpid())).write(to: portFile, options: .atomic)
    }

    struct Failure: Error { let text: String }

    static func run(_ rest: [String]) -> Int32 {
        let client = Client(port: CLI.option(rest, "--port").flatMap { UInt16($0) })
        Thread.detachNewThread {
            while let line = readLine() {
                guard let data = line.data(using: .utf8), let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                // In the loop and not on the main queue: inside it the app's messages would not arrive.
                let done = DispatchSemaphore(value: 0)
                RunLoop.main.perform {
                    if let r = answer(msg, client) { write(r) }
                    done.signal()
                }
                done.wait()
            }
            exit(0)
        }
        RunLoop.main.run()
        return 0
    }

    private static func write(_ r: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        d.append(10)
        FileHandle.standardOutput.write(d)
    }

    /// nil: a notice, which takes no reply.
    static func answer(_ msg: [String: Any], _ client: Client) -> [String: Any]? {
        guard let id = msg["id"], !(id is NSNull) else { return nil }
        func ok(_ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        let params = msg["params"] as? [String: Any] ?? [:]
        switch msg["method"] as? String {
        case "initialize":
            return ok(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "loopgrid", "version": AppInfo.version],
                       "instructions": "LoopGrid is a grid of 8 tracks by 8 scenes of loops that play at the same time, in time and in key. "
                           + "Start with “estado”. Tracks and scenes are numbered from 1. Whatever is launched comes in on the next bar."])
        case "ping": return ok([:])
        case "tools/list": return ok(["tools": tools])
        case "tools/call":
            do {
                let text = try call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:], client)
                return ok(["content": [["type": "text", "text": text]]])
            } catch {
                return ok(["content": [["type": "text", "text": (error as? Failure)?.text ?? "\(error)"]], "isError": true])
            }
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "unknown method"]]
        }
    }

    // MARK: - Tools

    private static func tool(_ name: String, _ text: String, _ props: [String: [String: Any]] = [:], _ required: [String] = []) -> [String: Any] {
        ["name": name, "description": text, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }
    private static func int(_ text: String, _ a: Int, _ b: Int) -> [String: Any] { ["type": "integer", "minimum": a, "maximum": b, "description": text] }
    private static func choice(_ text: String, _ all: [String]) -> [String: Any] { ["type": "string", "enum": all, "description": text] }
    private static let track = int("Track, from 1 to 8", 1, 8), scene = int("Scene, from 1 to 8", 1, 8)
    private static let autoActions = ["encender", "apagar", "mas_intensidad", "menos_intensidad", "quieto", "cambia_ya", "drop", "break", "mas_despacio", "probar"]

    static let tools: [[String: Any]] = [
        tool("estado", "What's in the grid and what's playing: tempo, key, scale, tracks, clips and landscapes."),
        tool("lanzar", "Launches clips at the same time (one per track), a whole scene or a part of the song.",
             ["clips": ["type": "array", "description": "Clips to launch", "items": ["type": "object", "properties": ["pista": track, "escena": scene], "required": ["pista", "escena"]]],
              "escena": scene, "parte": choice("Part of the song (estrofa: verse, estribillo: chorus, puente: bridge, parte: section, final: ending)", SongStructure.order)]),
        tool("parar", "Stops one track or, without a track, everything.", ["pista": track]),
        tool("ajustar", "Changes the tempo, key, scale or master volume. Only what you specify.",
             ["bpm": ["type": "number", "minimum": 40, "maximum": 220], "tonica": int("Tonic: 0 = C … 11 = B", 0, 11),
              "modo": choice("mayor: major; menor: minor", ["mayor", "menor"]), "escala": choice("Scale the clips move along", ScaleKind.allCases.map(\.title)),
              "volumen": ["type": "number", "minimum": -60, "maximum": 6, "description": "Master volume in dB"]]),
        tool("pista", "Volume, mute and solo of a track.",
             ["pista": track, "volumen": ["type": "number", "minimum": -60, "maximum": 6, "description": "dB"], "silencio": ["type": "boolean"], "solo": ["type": "boolean"]], ["pista"]),
        tool("grado", "Moves a clip up or down by scale degrees (0: its original place).", ["pista": track, "escena": scene, "grado": int("From -12 to 12", -12, 12)], ["pista", "escena", "grado"]),
        tool("fundir", "Gradually fades the clip playing on a track into another one on the same track.",
             ["pista": track, "escena": scene, "compases": int("How many bars it lasts", 1, 64)], ["pista", "escena"]),
        tool("secuencia", "Makes a track play its clips in order, looping around (for example 1,1,3,4), or removes the sequence.",
             ["pista": track, "accion": choice("What to do (tocar: play, quitar: remove, guardar: save)", ["tocar", "quitar", "guardar"]),
              "pasos": ["type": "array", "items": scene, "description": "Scenes in order, two or more"], "compases": int("Bars per step; 0: one pass of each clip", 0, 16)],
             ["pista", "accion"]),
        tool("auto", "AUTO: LoopGrid plays the session by itself; these actions guide it.",
             ["accion": choice("What to do (encender: turn on, apagar: turn off, mas_intensidad/menos_intensidad: more/less intensity, quieto: hold still, cambia_ya: change now, mas_despacio: slower, probar: try new transitions)", autoActions), "estrellas": int("Rating for what's playing", 1, 5)]),
        tool("paisaje", "Launches a landscape again (a combination that has already played), by its number.", ["numero": int("Landscape number", 1, 1_000_000)], ["numero"]),
    ]

    static func call(_ name: String, _ a: [String: Any], _ client: Client) throws -> String {
        guard tools.contains(where: { $0["name"] as? String == name }) else { throw Failure(text: "There is no tool called “\(name)”") }
        let s = try client.current()
        func number(_ k: String, _ r: ClosedRange<Double>) throws -> Double? {
            guard let v = a[k] else { return nil }
            guard let n = (v as? NSNumber)?.doubleValue, r.contains(n) else { throw Failure(text: "“\(k)” must be a number from \(Int(r.lowerBound)) to \(Int(r.upperBound))") }
            return n
        }
        func whole(_ k: String, _ r: ClosedRange<Double>) throws -> Int? { try number(k, r).map { Int($0) } }
        func need(_ k: String, _ r: ClosedRange<Double> = 1...8) throws -> Int {
            guard let v = try whole(k, r) else { throw Failure(text: "“\(k)” is missing") }
            return v
        }
        /// The clip, if loaded.
        func clip(_ t: Int, _ e: Int) throws {
            guard s.slots[t - 1][e - 1].status == "ready" else { throw Failure(text: "There is no clip ready at track \(t), scene \(e)") }
        }
        var out: [RemoteCommand] = []
        switch name {
        case "estado": return describe(s)
        case "lanzar":
            for c in a["clips"] as? [[String: Any]] ?? [] {
                guard let t = (c["pista"] as? NSNumber)?.intValue, let e = (c["escena"] as? NSNumber)?.intValue, (1...8).contains(t), (1...8).contains(e) else {
                    throw Failure(text: "Each clip needs “pista” and “escena”, from 1 to 8")
                }
                try clip(t, e)
                out.append(.launch(track: t - 1, scene: e - 1))
            }
            if let e = try whole("escena", 1...8) { out.append(.launchScene(scene: e - 1)) }
            if let p = a["parte"] as? String {
                guard s.slots.joined().contains(where: { $0.part == p }) else { throw Failure(text: "There are no “\(p)” clips in the grid") }
                out.append(.param(target: "section/\(p)", value: 1))
            }
        case "parar": out.append(try whole("pista", 1...8).map { .stopTrack(track: $0 - 1) } ?? .stopAll)
        case "ajustar":
            if let v = try number("bpm", 40...220) { out.append(.setBpm(v)) }
            let mode = a["modo"] as? String
            if a["tonica"] != nil || mode != nil {
                out.append(.setKey(tonic: try whole("tonica", 0...11) ?? s.keyTonic, minor: mode.map { $0 == "menor" } ?? s.keyMinor))
            }
            if let e = a["escala"] as? String {
                guard let i = ScaleKind.allCases.firstIndex(where: { $0.title == e || $0.rawValue == e }) else { throw Failure(text: "Unknown scale “\(e)”") }
                out.append(.param(target: "session/scale", value: Double(i)))
            }
            if let v = try number("volumen", -60...6) { out.append(.setMaster(db: v)) }
        case "pista":
            let t = try need("pista") - 1
            if let v = try number("volumen", -60...6) { out.append(.setVolume(track: t, db: v)) }
            if let v = a["silencio"] as? Bool { out.append(.setMute(track: t, on: v)) }
            if let v = a["solo"] as? Bool { out.append(.setSolo(track: t, on: v)) }
        case "grado":
            let t = try need("pista"), e = try need("escena")
            try clip(t, e)
            out.append(.param(target: "clip/\(t - 1)/\(e - 1)/degree", value: Double(try need("grado", -12...12))))
        case "fundir":
            let t = try need("pista"), e = try need("escena")
            try clip(t, e)
            out.append(.param(target: "clip/\(t - 1)/\(e - 1)/morph", value: Double(try whole("compases", 1...64) ?? 8)))
        case "secuencia":
            let t = try need("pista") - 1
            if a["accion"] as? String == "quitar" { out.append(.param(target: "seq/\(t)/stop", value: 0)); break }
            let steps = (a["pasos"] as? [NSNumber] ?? []).map(\.intValue)
            guard steps.count >= 2, steps.allSatisfy({ (1...8).contains($0) }) else { throw Failure(text: "“pasos” needs two or more scenes, from 1 to 8") }
            for e in steps { try clip(t + 1, e) }
            let text = steps.map(String.init).joined(separator: "-"), bars = Double(try whole("compases", 0...16) ?? 0)
            guard let action = ["tocar": "toggle", "guardar": "add"][a["accion"] as? String ?? ""] else { throw Failure(text: "“accion”: tocar, quitar or guardar") }
            // “toggle” would remove it if it is already playing.
            if action == "toggle" { out.append(.param(target: "seq/\(t)/stop", value: 0)) }
            out.append(.param(target: "seq/\(t)/\(action)/\(text)", value: bars))
        case "auto":
            let on = s.auto?.on ?? false
            if let x = a["accion"] as? String {
                let map: [String: (String, Double)] = ["encender": ("on", 1), "apagar": ("on", 0), "mas_intensidad": ("nudge", 1), "menos_intensidad": ("nudge", -1),
                                                       "quieto": ("hold", 1), "cambia_ya": ("change", 1), "drop": ("drop", 1), "break": ("break", 1),
                                                       "mas_despacio": ("slower", 1), "probar": ("explore", 1)]
                guard let m = map[x] else { throw Failure(text: "“accion”: " + autoActions.joined(separator: ", ")) }
                guard on || m.0 == "on" else { throw Failure(text: "AUTO is off: turn it on first") }
                out.append(.param(target: "auto/\(m.0)", value: m.1))
            }
            if let n = try whole("estrellas", 1...5) { out.append(.param(target: "auto/rate", value: Double(n))) }
        case "paisaje":
            let n = try need("numero", 1...1_000_000)
            guard let p = s.landscapes?.scapes.first(where: { $0.number == n }) else { throw Failure(text: "There is no landscape \(n)") }
            out.append(RemoteLandscapes.launch(p.id))
        default: break
        }
        guard !out.isEmpty else { throw Failure(text: "You haven't said what to do") }
        return "Done.\n" + describe(try client.send(out), short: true)
    }

    static func describe(_ s: RemoteState, short: Bool = false) -> String {
        let notes = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        var l = ["“\(s.title)” · \(s.bpm.formatted()) BPM · \(notes[s.keyTonic]) \(s.keyMinor ? "minor" : "major")"
                 + (s.scale.map { " · scale \($0)" } ?? "") + " · \(s.playing ? "playing" : "stopped") · AUTO \(s.auto?.on == true ? "on" : "off")"]
        for (t, x) in s.tracks.enumerated() {
            var line = "Track \(t + 1) \(x.name) (\(String(format: "%.1f", x.volumeDb)) dB\(x.mute ? ", muted" : "")\(x.solo ? ", solo" : "")): "
            func name(_ e: Int) -> String {
                let c = s.slots[t][e]
                return "\(e + 1) \(c.name)" + (c.part.map { " [\(EnglishNames.part($0))]" } ?? "") + (c.degree.map { " (\($0 > 0 ? "+" : "")\($0) degrees)" } ?? "")
            }
            line += x.playingSlot.map { $0 >= 0 ? "playing \(name($0))" : "silent" } ?? "silent"
            if let q = x.queuedSlot { line += q < 0 ? "; about to stop" : "; queued \(name(q))" }
            if let q = s.sequences, q.indices.contains(t), let r = q[t] { line += "; sequence \(r)" }
            if !short { line += "\n  clips: " + s.slots[t].indices.filter { s.slots[t][$0].status == "ready" }.map(name).joined(separator: " | ") }
            l.append(line)
        }
        if !short, let p = s.landscapes?.scapes, !p.isEmpty {
            l.append("Landscapes: " + p.suffix(30).map { "\($0.number)\($0.isBest ? "★" : "")" }.joined(separator: " "))
        }
        return l.joined(separator: "\n")
    }

    // MARK: - The connection

    /// All on the main thread: waits let the loop run, which is where messages arrive.
    final class Client {
        private let fixed: UInt16?
        private var link: RemoteLink?
        private var state: RemoteState?
        private var down = true

        init(port: UInt16?) { fixed = port }

        private func wait(_ seconds: Double, _ ok: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !ok(), Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
            return ok()
        }

        func current() throws -> RemoteState {
            if !down, let s = state { return s }
            link?.cancel()
            state = nil
            let closed = Failure(text: "LoopGrid isn't open on this Mac (v45 or later is needed)")
            var port = fixed
            if port == nil, let d = try? Data(contentsOf: ClaudeServer.portFile), let w = try? JSONDecoder().decode(Where.self, from: d), kill(w.pid, 0) == 0 { port = w.port }
            guard let port, let p = NWEndpoint.Port(rawValue: port) else { throw closed }
            let l = RemoteLink.connect(to: .hostPort(host: "127.0.0.1", port: p))
            l.onState = { [weak self] s in
                switch s {
                case .ready: self?.link?.send(.hello(RemoteHello(role: "claude", name: "Claude", app: "LoopGrid mcp \(AppInfo.version)")))
                case .failed, .cancelled, .waiting: self?.down = true
                default: break
                }
            }
            l.onMessage = { [weak self] m in
                if case .state(let s) = m { self?.state = s }
                if case .ping(let t) = m { self?.link?.send(.pong(t)) }
            }
            link = l
            down = false
            l.start()
            guard wait(5, { state != nil || down }), let s = state, !down else { down = true; throw closed }
            return s
        }

        func send(_ all: [RemoteCommand]) throws -> RemoteState {
            _ = try current()
            for c in all { link?.send(.command(c)) }
            // The state afterwards: the app sends it as soon as something changes.
            _ = wait(0.4) { false }
            guard let s = state, !down else { throw Failure(text: "The connection with LoopGrid was lost") }
            return s
        }
    }
}
