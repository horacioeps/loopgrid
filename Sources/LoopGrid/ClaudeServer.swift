import Foundation
import LoopGridCore
import LoopGridRemote
import Network

/// `LoopGrid mcp`: servidor MCP por la entrada y la salida estándar para que Claude maneje la LoopGrid
/// abierta en este Mac. Habla con ella por la misma conexión que el iPad en Mando, siempre en local.
///
///     claude mcp add loopgrid -- /Applications/LoopGrid.app/Contents/MacOS/LoopGrid mcp
enum ClaudeServer {
    /// Dónde escucha la app: lo escribe ella al abrirse.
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
                // En el bucle y no en la cola principal: dentro de ella no llegarían los mensajes de la app.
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

    /// nil: un aviso, que no lleva respuesta.
    static func answer(_ msg: [String: Any], _ client: Client) -> [String: Any]? {
        guard let id = msg["id"], !(id is NSNull) else { return nil }
        func ok(_ r: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": r] }
        let params = msg["params"] as? [String: Any] ?? [:]
        switch msg["method"] as? String {
        case "initialize":
            return ok(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": [String: Any]()],
                       "serverInfo": ["name": "loopgrid", "version": AppInfo.version],
                       "instructions": "LoopGrid es una parrilla de 8 pistas por 8 escenas de loops que suenan a la vez, en compás y en tono. "
                           + "Empieza por «estado». Pistas y escenas se numeran desde 1. Lo que se lanza entra en el siguiente compás."])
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
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "método desconocido"]]
        }
    }

    // MARK: - Herramientas

    private static func tool(_ name: String, _ text: String, _ props: [String: [String: Any]] = [:], _ required: [String] = []) -> [String: Any] {
        ["name": name, "description": text, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }
    private static func int(_ text: String, _ a: Int, _ b: Int) -> [String: Any] { ["type": "integer", "minimum": a, "maximum": b, "description": text] }
    private static func choice(_ text: String, _ all: [String]) -> [String: Any] { ["type": "string", "enum": all, "description": text] }
    private static let track = int("Pista, de 1 a 8", 1, 8), scene = int("Escena, de 1 a 8", 1, 8)
    private static let autoActions = ["encender", "apagar", "mas_intensidad", "menos_intensidad", "quieto", "cambia_ya", "drop", "break", "mas_despacio", "probar"]

    static let tools: [[String: Any]] = [
        tool("estado", "Qué hay en la parrilla y qué suena: tempo, tono, escala, pistas, clips y paisajes."),
        tool("lanzar", "Lanza clips a la vez (uno por pista), una escena entera o una parte de la canción.",
             ["clips": ["type": "array", "description": "Clips a lanzar", "items": ["type": "object", "properties": ["pista": track, "escena": scene], "required": ["pista", "escena"]]],
              "escena": scene, "parte": choice("Parte de la canción", SongStructure.order)]),
        tool("parar", "Para una pista o, sin pista, todo.", ["pista": track]),
        tool("ajustar", "Cambia el tempo, la tonalidad, la escala o el volumen general. Solo lo que se indique.",
             ["bpm": ["type": "number", "minimum": 40, "maximum": 220], "tonica": int("Tónica: 0 = Do … 11 = Si", 0, 11),
              "modo": choice("Mayor o menor", ["mayor", "menor"]), "escala": choice("Escala por la que se mueven los clips", ScaleKind.allCases.map(\.title)),
              "volumen": ["type": "number", "minimum": -60, "maximum": 6, "description": "Volumen general en dB"]]),
        tool("pista", "Volumen, silencio y solo de una pista.",
             ["pista": track, "volumen": ["type": "number", "minimum": -60, "maximum": 6, "description": "dB"], "silencio": ["type": "boolean"], "solo": ["type": "boolean"]], ["pista"]),
        tool("grado", "Sube o baja un clip por grados de la escala (0: su sitio).", ["pista": track, "escena": scene, "grado": int("De -12 a 12", -12, 12)], ["pista", "escena", "grado"]),
        tool("fundir", "Funde poco a poco el clip que suena en una pista con otro de la misma.",
             ["pista": track, "escena": scene, "compases": int("Lo que dura", 1, 64)], ["pista", "escena"]),
        tool("secuencia", "Hace que una pista toque sus clips en orden y dando vueltas (por ejemplo 1,1,3,4), o la quita.",
             ["pista": track, "accion": choice("Qué hacer", ["tocar", "quitar", "guardar"]),
              "pasos": ["type": "array", "items": scene, "description": "Escenas en orden, dos o más"], "compases": int("Compases por paso; 0: una vuelta de cada clip", 0, 16)],
             ["pista", "accion"]),
        tool("auto", "AUTO: LoopGrid toca solo la sesión; estas acciones lo guían.",
             ["accion": choice("Qué hacer", autoActions), "estrellas": int("Nota a lo que suena", 1, 5)]),
        tool("paisaje", "Vuelve a lanzar un paisaje (una combinación que ya sonó), por su número.", ["numero": int("Número del paisaje", 1, 1_000_000)], ["numero"]),
    ]

    static func call(_ name: String, _ a: [String: Any], _ client: Client) throws -> String {
        guard tools.contains(where: { $0["name"] as? String == name }) else { throw Failure(text: "No hay ninguna herramienta «\(name)»") }
        let s = try client.current()
        func number(_ k: String, _ r: ClosedRange<Double>) throws -> Double? {
            guard let v = a[k] else { return nil }
            guard let n = (v as? NSNumber)?.doubleValue, r.contains(n) else { throw Failure(text: "«\(k)» tiene que ser un número de \(Int(r.lowerBound)) a \(Int(r.upperBound))") }
            return n
        }
        func whole(_ k: String, _ r: ClosedRange<Double>) throws -> Int? { try number(k, r).map { Int($0) } }
        func need(_ k: String, _ r: ClosedRange<Double> = 1...8) throws -> Int {
            guard let v = try whole(k, r) else { throw Failure(text: "Falta «\(k)»") }
            return v
        }
        /// El clip, si está cargado.
        func clip(_ t: Int, _ e: Int) throws {
            guard s.slots[t - 1][e - 1].status == "ready" else { throw Failure(text: "En la pista \(t), escena \(e), no hay ningún clip listo") }
        }
        var out: [RemoteCommand] = []
        switch name {
        case "estado": return describe(s)
        case "lanzar":
            for c in a["clips"] as? [[String: Any]] ?? [] {
                guard let t = (c["pista"] as? NSNumber)?.intValue, let e = (c["escena"] as? NSNumber)?.intValue, (1...8).contains(t), (1...8).contains(e) else {
                    throw Failure(text: "Cada clip lleva «pista» y «escena», de 1 a 8")
                }
                try clip(t, e)
                out.append(.launch(track: t - 1, scene: e - 1))
            }
            if let e = try whole("escena", 1...8) { out.append(.launchScene(scene: e - 1)) }
            if let p = a["parte"] as? String {
                guard s.slots.joined().contains(where: { $0.part == p }) else { throw Failure(text: "En la parrilla no hay clips de «\(p)»") }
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
                guard let i = ScaleKind.allCases.firstIndex(where: { $0.title == e }) else { throw Failure(text: "No conozco la escala «\(e)»") }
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
            guard steps.count >= 2, steps.allSatisfy({ (1...8).contains($0) }) else { throw Failure(text: "«pasos» necesita dos escenas o más, de 1 a 8") }
            for e in steps { try clip(t + 1, e) }
            let text = steps.map(String.init).joined(separator: "-"), bars = Double(try whole("compases", 0...16) ?? 0)
            guard let action = ["tocar": "toggle", "guardar": "add"][a["accion"] as? String ?? ""] else { throw Failure(text: "«accion»: tocar, quitar o guardar") }
            // «toggle» quitaría la misma si ya suena.
            if action == "toggle" { out.append(.param(target: "seq/\(t)/stop", value: 0)) }
            out.append(.param(target: "seq/\(t)/\(action)/\(text)", value: bars))
        case "auto":
            let on = s.auto?.on ?? false
            if let x = a["accion"] as? String {
                let map: [String: (String, Double)] = ["encender": ("on", 1), "apagar": ("on", 0), "mas_intensidad": ("nudge", 1), "menos_intensidad": ("nudge", -1),
                                                       "quieto": ("hold", 1), "cambia_ya": ("change", 1), "drop": ("drop", 1), "break": ("break", 1),
                                                       "mas_despacio": ("slower", 1), "probar": ("explore", 1)]
                guard let m = map[x] else { throw Failure(text: "«accion»: " + autoActions.joined(separator: ", ")) }
                guard on || m.0 == "on" else { throw Failure(text: "AUTO está apagado: enciéndelo antes") }
                out.append(.param(target: "auto/\(m.0)", value: m.1))
            }
            if let n = try whole("estrellas", 1...5) { out.append(.param(target: "auto/rate", value: Double(n))) }
        case "paisaje":
            let n = try need("numero", 1...1_000_000)
            guard let p = s.landscapes?.scapes.first(where: { $0.number == n }) else { throw Failure(text: "No hay ningún paisaje \(n)") }
            out.append(RemoteLandscapes.launch(p.id))
        default: break
        }
        guard !out.isEmpty else { throw Failure(text: "No has dicho qué hacer") }
        return "Hecho.\n" + describe(try client.send(out), short: true)
    }

    static func describe(_ s: RemoteState, short: Bool = false) -> String {
        let notes = ["Do", "Do♯", "Re", "Mi♭", "Mi", "Fa", "Fa♯", "Sol", "La♭", "La", "Si♭", "Si"]
        var l = ["«\(s.title)» · \(s.bpm.formatted()) BPM · \(notes[s.keyTonic]) \(s.keyMinor ? "menor" : "mayor")"
                 + (s.scale.map { " · escala \($0)" } ?? "") + " · \(s.playing ? "sonando" : "parada") · AUTO \(s.auto?.on == true ? "encendido" : "apagado")"]
        for (t, x) in s.tracks.enumerated() {
            var line = "Pista \(t + 1) \(x.name) (\(String(format: "%.1f", x.volumeDb)) dB\(x.mute ? ", en silencio" : "")\(x.solo ? ", solo" : "")): "
            func name(_ e: Int) -> String {
                let c = s.slots[t][e]
                return "\(e + 1) \(c.name)" + (c.part.map { " [\($0)]" } ?? "") + (c.degree.map { " (\($0 > 0 ? "+" : "")\($0) grados)" } ?? "")
            }
            line += x.playingSlot.map { $0 >= 0 ? "suena \(name($0))" : "callada" } ?? "callada"
            if let q = x.queuedSlot { line += q < 0 ? "; va a parar" : "; en cola \(name(q))" }
            if let q = s.sequences, q.indices.contains(t), let r = q[t] { line += "; secuencia \(r)" }
            if !short { line += "\n  clips: " + s.slots[t].indices.filter { s.slots[t][$0].status == "ready" }.map(name).joined(separator: " | ") }
            l.append(line)
        }
        if !short, let p = s.landscapes?.scapes, !p.isEmpty {
            l.append("Paisajes: " + p.suffix(30).map { "\($0.number)\($0.isBest ? "★" : "")" }.joined(separator: " "))
        }
        return l.joined(separator: "\n")
    }

    // MARK: - La conexión

    /// Todo en el hilo principal: las esperas dejan correr el bucle, que es por donde llegan los mensajes.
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
            let closed = Failure(text: "LoopGrid no está abierta en este Mac (hace falta la v45 o posterior)")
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
            // El estado de después: la app lo manda en cuanto cambia algo.
            _ = wait(0.4) { false }
            guard let s = state, !down else { throw Failure(text: "Se ha cortado la conexión con LoopGrid") }
            return s
        }
    }
}
