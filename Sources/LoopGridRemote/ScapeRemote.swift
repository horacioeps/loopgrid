import Foundation

/// Mando de PAISAJES para el iPad 2 (iOS 6, app «Paisajes mini» del repo Apps Mac OS).
///
/// El iPad 2 no puede con el estado completo (parrilla, formas de onda, todas las transiciones)
/// ni con la cuenta de «Siguientes». Así que quien suena (el iPad Pro en Autónomo, o el Mac) le
/// manda la vista ya hecha: el paisaje del centro, sus 5 mejores siguientes con nota, palabra y
/// porqué, y el rastro. El iPad 2 solo pinta y manda órdenes `param("scape/…")`.
///
/// Es el mismo protocolo (JSON, un mensaje por línea, TCP), pero en otro puerto y con otro
/// servicio Bonjour, para que los mandos de siempre no lo tomen por un Mac:
///
///     → {"hello":{"_0":{"version":1,"role":"ipad","name":"iPad","mode":"scapes"}}}
///     → {"scapes":{"_0":{ …RemoteScapeView… }}}        cada vez que cambia
///     → {"meters":{"_0":{"sixteenth":12,"peaksDb":[],"masterDb":-9,"load":0}}}   cada semicorchea
///     ← {"command":{"_0":{"param":{"target":"scape/launch","value":7}}}}
///     ← {"ping":{"_0":1764340000.5}}                    y se contesta {"pong":…}
public enum ScapeRemote {
    public static let serviceType = "_loopgrid-scapes._tcp"
    public static let port: UInt16 = 47_822
    public static let mode = "scapes"

    /// Lo único que el mando de paisajes puede pedir: paisajes, play y parar todo.
    public static func allowed(_ c: RemoteCommand) -> Bool {
        switch c {
        case .param(let target, _): return target.hasPrefix("scape/")
        case .play, .stopAll: return true
        default: return false
        }
    }
}

/// La vista «Siguientes» en pequeño, lista para pintar.
public struct RemoteScapeView: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var id: Int
        /// El número que se ve («#12»).
        public var number: Int
        public var stars: Int
        public var favorite: Bool
        /// 0...100, o nil si no se midió.
        public var energy: Int?
        public var tracks: Int
        public var bpm: Double
        public var key: String
        /// Solo en los siguientes: nota de la transición (0...100), palabra corta, frase entera y
        /// si ya se hizo alguna vez.
        public var score: Int?
        public var word: String?
        public var reason: String?
        public var lived: Bool?
    }

    public var version = 1
    public var title: String
    public var bpm: Double
    public var key: String
    public var playing: Bool
    /// El del centro está sonando (si no, es el último guardado).
    public var sounding: Bool
    /// Paisajes guardados en la sesión.
    public var total: Int
    public var current: Item?
    public var nexts: [Item]
    /// Por dónde se llegó, del más antiguo al más reciente.
    public var trail: [Item]
    /// Todos los demás, de los más recientes a los más antiguos (como mucho `allLimit`), para saltar
    /// a cualquiera aunque no sea un buen siguiente (o el del centro no tenga ninguno).
    public var others: [Item] = []
    public static let allLimit = 40
    /// La «Red»: todos colocados y sus 3 mejores pasos. La pone `ScapeHost` (con la disposición
    /// guardada, que solo se rehace si cambian los paisajes o los pasos).
    public var net: RemoteScapeNet? = nil

    public static let keyNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    public init(_ s: RemoteState?, limit: Int = 5) {
        title = s?.title ?? ""
        bpm = s?.bpm ?? 0
        let t = s.map { (($0.keyTonic % 12) + 12) % 12 } ?? 0
        key = s.map { Self.keyNames[t] + ($0.keyMinor ? "m" : "") } ?? ""
        playing = s?.playing ?? false
        let l = s?.landscapes
        sounding = l?.sounding ?? false
        total = l?.scapes.count ?? 0
        guard let l, let c = l.center, let cs = l.scape(c) else {
            current = nil
            nexts = []
            trail = []
            others = (l?.scapes ?? []).reversed().prefix(Self.allLimit).map(Self.item)
            return
        }
        current = Self.item(cs)
        nexts = l.nexts(from: c, limit: limit).compactMap { n in
            guard let sc = l.scape(n.scape) else { return nil }
            var it = Self.item(sc)
            it.score = n.link.score
            it.word = n.word
            it.reason = n.link.reason
            it.lived = n.link.lived > 0
            return it
        }
        trail = l.trail(to: c).compactMap { l.scape($0).map(Self.item) }
        others = l.scapes.reversed().filter { $0.id != c }.prefix(Self.allLimit).map(Self.item)
    }

    static func item(_ s: RemoteLandscapes.Scape) -> Item {
        Item(id: s.id, number: s.number, stars: s.stars, favorite: s.isFavorite, energy: s.energy,
             tracks: s.trackCount, bpm: s.bpm, key: s.key)
    }
}

/// La «Red» de PAISAJES ya colocada, para pintarla sin hacer cuentas (como `LandscapeGraph` del
/// iPad Pro): cada paisaje con su sitio en unidades de mundo (la caja mide `w × h`, centrada en
/// `x, y`), color por orden (el índice en `nodes`: azul el primero, rojo el último) y de cada uno
/// sus 3 mejores pasos.
public struct RemoteScapeNet: Codable, Sendable, Equatable {
    public struct Node: Codable, Sendable, Equatable {
        public var id: Int
        public var n: Int
        public var st: Int
        public var fav: Bool
        public var x: Int
        public var y: Int
    }

    public struct Edge: Codable, Sendable, Equatable {
        public var a: Int
        public var b: Int
        /// Nota 0...100.
        public var s: Int
        /// Ya se hizo (línea llena); si no, posible (a rayas).
        public var l: Bool
    }

    public var w: Int
    public var h: Int
    public var nodes: [Node]
    public var edges: [Edge]

    public static let nodeW = 100.0, nodeH = 78.0

    /// Clave de la disposición: cambia solo si cambian los paisajes o qué pasos se dibujan.
    static func layoutKey(_ l: RemoteLandscapes, _ edges: [RemoteLandscapes.Link]) -> String {
        var key = ""
        for s in l.scapes { key += "\(s.id)," }
        key += "|"
        for e in edges {
            let lived: Int = e.lived > 0 ? 1 : 0
            key += "\(e.a)-\(e.b)-\(lived),"
        }
        return key
    }

    static func layout(_ l: RemoteLandscapes, _ edges: [RemoteLandscapes.Link]) -> [Int: GraphLayout.Point] {
        let index = Dictionary(uniqueKeysWithValues: l.scapes.enumerated().map { ($1.id, $0) })
        let springs = edges.compactMap { e -> GraphLayout.Spring? in
            guard let a = index[e.a], let b = index[e.b] else { return nil }
            return GraphLayout.Spring(a: a, b: b, weight: e.lived > 0 ? 2 : 1)
        }
        let p = GraphLayout.force(count: l.scapes.count, springs: springs, w: nodeW, h: nodeH)
        var out: [Int: GraphLayout.Point] = [:]
        for (i, s) in l.scapes.enumerated() where i < p.count { out[s.id] = p[i] }
        return out
    }

    static func make(_ l: RemoteLandscapes, edges: [RemoteLandscapes.Link], positions: [Int: GraphLayout.Point]) -> RemoteScapeNet {
        RemoteScapeNet(
            w: Int(nodeW), h: Int(nodeH),
            nodes: l.scapes.map { s in
                let p: GraphLayout.Point = positions[s.id] ?? GraphLayout.Point(x: 0, y: 0)
                let x = Int(p.x.rounded()), y = Int(p.y.rounded())
                return Node(id: s.id, n: s.number, st: s.stars, fav: s.isFavorite, x: x, y: y)
            },
            edges: edges.map { (e: RemoteLandscapes.Link) -> Edge in Edge(a: e.a, b: e.b, s: e.score, l: e.lived > 0) })
    }

    /// Sin caché (pruebas): coloca y monta.
    public static func build(_ l: RemoteLandscapes) -> RemoteScapeNet {
        let e = l.netLinks(perNode: 3)
        return make(l, edges: e, positions: layout(l, e))
    }
}

/// El lado de quien suena: abre el puerto del mando de paisajes, le manda la vista cuando cambia
/// y le pasa sus órdenes a `onCommand` (en el hilo principal). Lo usan el iPad Pro y el Mac.
public final class ScapeHost: @unchecked Sendable {
    public let server = RemoteServer()
    public var onCommand: ((RemoteCommand) -> Void)?
    /// El estado de ahora, para el mando que se acaba de conectar.
    public var current: (() -> RemoteState?)?
    public var onLog: ((String, [String: Any]) -> Void)? {
        didSet { server.onLog = onLog }
    }
    private var last: RemoteScapeView?
    private var lastSixteenth = -1
    private var layoutKey = ""
    private var positions: [Int: GraphLayout.Point] = [:]
    private var hostName = ""

    public init() {}

    /// `port` 0: cualquiera libre (pruebas). `advertise`: anunciarse por Bonjour con ese nombre.
    public func start(name: String, port: UInt16 = ScapeRemote.port, advertise: Bool = true) throws {
        hostName = name
        server.onConnect = { [weak self] link in
            guard let self else { return }
            link.send(.hello(RemoteHello(role: "host", name: hostName, mode: ScapeRemote.mode)))
            if let current { last = view(current()) }
            link.send(.scapes(last ?? RemoteScapeView(nil)))
        }
        server.onCommand = { [weak self] c, _ in
            guard ScapeRemote.allowed(c) else {
                self?.onLog?("mando de paisajes: orden no permitida", ["command": "\(c)"])
                return
            }
            self?.onCommand?(c)
        }
        try server.start(port: port, advertise: advertise ? name : nil, type: ScapeRemote.serviceType)
    }

    public func stop() { server.stop() }

    public var clients: Int { server.links.count }

    /// Cada estado nuevo de quien suena (nil: no hay sesión abierta).
    public func update(_ s: RemoteState?) {
        let v = view(s)
        guard v != last else { return }
        last = v
        server.broadcast(.scapes(v))
    }

    /// La vista con su Red; la disposición (unos 25 ms con 150) solo se rehace si hace falta.
    func view(_ s: RemoteState?) -> RemoteScapeView {
        var v = RemoteScapeView(s)
        guard let l = s?.landscapes, !l.scapes.isEmpty else { return v }
        let edges = l.netLinks(perNode: 3)
        let key = RemoteScapeNet.layoutKey(l, edges)
        if key != layoutKey {
            layoutKey = key
            positions = RemoteScapeNet.layout(l, edges)
        }
        v.net = RemoteScapeNet.make(l, edges: edges, positions: positions)
        return v
    }

    /// Medidores: al mando solo le sirve el pulso, uno por semicorchea y sin picos por pista.
    public func meters(_ m: RemoteMeters) {
        guard m.sixteenth != lastSixteenth else { return }
        lastSixteenth = m.sixteenth
        var small = RemoteMeters(sixteenth: m.sixteenth, peaksDb: [], masterDb: m.masterDb, load: 0)
        small.morph = m.morph
        server.broadcast(.meters(small))
    }
}
