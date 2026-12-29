import Foundation

/// LANDSCAPES remote for the iPad 2 (iOS 6, app «Paisajes mini» from the repo Apps Mac OS).
///
/// The iPad 2 can't handle the full state (grid, waveforms, all the transitions)
/// nor the “Next” computation. So whoever is playing (the iPad Pro in Standalone, or the Mac)
/// sends it the view ready made: the center landscape, its 5 best next ones with score, word and
/// reason, and the trail. The iPad 2 only draws and sends `param("scape/…")` commands.
///
/// It is the same protocol (JSON, one message per line, TCP), but on another port and with another
/// Bonjour service, so that the usual remotes don't take it for a Mac:
///
///     → {"hello":{"_0":{"version":1,"role":"ipad","name":"iPad","mode":"scapes"}}}
///     → {"scapes":{"_0":{ …RemoteScapeView… }}}        every time it changes
///     → {"meters":{"_0":{"sixteenth":12,"peaksDb":[],"masterDb":-9,"load":0}}}   every sixteenth
///     ← {"command":{"_0":{"param":{"target":"scape/launch","value":7}}}}
///     ← {"ping":{"_0":1764340000.5}}                    and the reply is {"pong":…}
public enum ScapeRemote {
    public static let serviceType = "_loopgrid-scapes._tcp"
    public static let port: UInt16 = 47_822
    public static let mode = "scapes"

    /// The only thing the landscapes remote can ask for: landscapes, play and stop all.
    public static func allowed(_ c: RemoteCommand) -> Bool {
        switch c {
        case .param(let target, _): return target.hasPrefix("scape/")
        case .play, .stopAll: return true
        default: return false
        }
    }
}

/// The “Next” view in small, ready to draw.
public struct RemoteScapeView: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public var id: Int
        /// The number that is shown (“#12”).
        public var number: Int
        public var stars: Int
        public var favorite: Bool
        /// 0...100, or nil if not measured.
        public var energy: Int?
        public var tracks: Int
        public var bpm: Double
        public var key: String
        /// Only on the next ones: transition score (0...100), short word, full sentence and
        /// whether it has ever been done.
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
    /// The center one is playing (if not, it is the last one saved).
    public var sounding: Bool
    /// Landscapes saved in the session.
    public var total: Int
    public var current: Item?
    public var nexts: [Item]
    /// How we got here, from oldest to most recent.
    public var trail: [Item]
    /// All the others, from most recent to oldest (at most `allLimit`), to jump
    /// to any of them even if it isn't a good next one (or the center one has none).
    public var others: [Item] = []
    public static let allLimit = 40
    /// The “Net”: all placed and their 3 best steps. Set by `ScapeHost` (with the saved
    /// layout, which is only redone if the landscapes or the steps change).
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

/// The LANDSCAPES “Net” already laid out, to draw it without any computing (like the iPad Pro's
/// `LandscapeGraph`): each landscape with its place in world units (the box measures `w × h`,
/// centered on `x, y`), color by order (the index in `nodes`: blue first, red last) and, for
/// each one, its 3 best steps.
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
        /// Already done (solid line); if not, possible (dashed).
        public var l: Bool
    }

    public var w: Int
    public var h: Int
    public var nodes: [Node]
    public var edges: [Edge]

    public static let nodeW = 100.0, nodeH = 78.0

    /// Layout key: it only changes if the landscapes or which steps are drawn change.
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

    /// No cache (tests): lay out and assemble.
    public static func build(_ l: RemoteLandscapes) -> RemoteScapeNet {
        let e = l.netLinks(perNode: 3)
        return make(l, edges: e, positions: layout(l, e))
    }
}

/// The side that plays: opens the landscapes remote port, sends it the view when it changes
/// and passes its commands to `onCommand` (on the main thread). Used by the iPad Pro and the Mac.
public final class ScapeHost: @unchecked Sendable {
    public let server = RemoteServer()
    public var onCommand: ((RemoteCommand) -> Void)?
    /// The current state, for the remote that has just connected.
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

    /// `port` 0: any free one (tests). `advertise`: announce itself over Bonjour with that name.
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
                self?.onLog?("landscape controller: command not allowed", ["command": "\(c)"])
                return
            }
            self?.onCommand?(c)
        }
        try server.start(port: port, advertise: advertise ? name : nil, type: ScapeRemote.serviceType)
    }

    public func stop() { server.stop() }

    public var clients: Int { server.links.count }

    /// Each new state of whoever is playing (nil: no session open).
    public func update(_ s: RemoteState?) {
        let v = view(s)
        guard v != last else { return }
        last = v
        server.broadcast(.scapes(v))
    }

    /// The view with its Net; the layout (about 25 ms with 150) is only redone if needed.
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

    /// Meters: the remote only needs the pulse, one per sixteenth and without per-track peaks.
    public func meters(_ m: RemoteMeters) {
        guard m.sixteenth != lastSixteenth else { return }
        lastSixteenth = m.sixteenth
        var small = RemoteMeters(sixteenth: m.sixteenth, peaksDb: [], masterDb: m.masterDb, load: 0)
        small.morph = m.morph
        server.broadcast(.meters(small))
    }
}
