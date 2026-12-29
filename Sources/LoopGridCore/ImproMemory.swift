import Foundation

/// What auto impro learns from the stars, and the log of each live impro.
///
/// Lives in Application Support/LoopGrid/Impro (on the Mac, ~/Library/Application Support; on the
/// iPad, the iPad's own), not next to the session: the sessions folder is watched and every
/// .json that appears there shows up in the menu as a session, and the iPad copies and overwrites it.
/// - aprendido.json: stars per clip and per pair of clips (valid for all sessions:
///   a loop that is liked is liked in any grid).
/// - Registros/<fecha> <sesión>.json: each impro, phrase by phrase (section, intensity, what played,
///   what the player played by hand and the stars), to test transitions later on.
public struct ImproMemory: Codable, Sendable, Equatable {
    public struct Stat: Codable, Sendable, Equatable {
        public var sum = 0.0
        public var count = 0
        public var mean: Double { count == 0 ? 3 : sum / Double(count) }
    }

    /// Clip key (see `key(_:)`) → stars.
    public var clips: [String: Stat] = [:]
    /// "clipA|clipB" (sorted) → stars of the times they played together.
    public var pairs: [String: Stat] = [:]
    /// "clipA>clipB": stars of the change from A to B on the same track. Optional: older learning lacks it.
    public var moves: [String: Stat]?

    public init() {}

    /// File name without the hash the iPad adds ("x [a1b2…]") or underscores:
    /// the same loop has the same key on the Mac and on the iPad.
    public static func key(_ name: String) -> String {
        name.replacingOccurrences(of: #" \[[0-9a-f]{8,}\]$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ").lowercased()
    }

    static func pairKey(_ a: String, _ b: String) -> String { a < b ? "\(a)|\(b)" : "\(b)|\(a)" }

    /// Weight for choosing: 1 = neutral; with 5★ it rises (up to ~2.5), with 1★ it drops (down to ~0.4).
    /// The more times rated, the more it's trusted (n/(n+1)).
    static func weight(_ s: Stat?, strength: Double) -> Double {
        guard let s, s.count > 0 else { return 1 }
        let trust = Double(s.count) / Double(s.count + 1)
        return exp(strength * (s.mean - 3) * trust)
    }

    public func clipWeight(_ key: String) -> Double { Self.weight(clips[key], strength: 0.6) }

    public func pairWeight(_ a: String, _ b: String) -> Double { Self.weight(pairs[Self.pairKey(a, b)], strength: 0.4) }

    public func moveWeight(_ from: String, _ to: String) -> Double { Self.weight(moves?["\(from)>\(to)"], strength: 0.5) }
    public func tried(_ from: String, _ to: String) -> Bool { (moves?["\(from)>\(to)"]?.count ?? 0) > 0 }
    /// Of the best rated: 4 stars or more on average.
    public func isTop(_ key: String) -> Bool { clips[key].map { $0.count > 0 && $0.mean >= 4 } ?? false }

    /// Stars for the changes that led to what's playing.
    public mutating func rate(_ stars: Int, moves list: [(from: String, to: String)]) {
        guard !list.isEmpty else { return }
        var m = moves ?? [:]
        for l in list {
            m["\(l.from)>\(l.to)", default: Stat()].sum += Double(max(1, min(5, stars)))
            m["\(l.from)>\(l.to)", default: Stat()].count += 1
        }
        moves = m
    }

    /// Stars (1-5) for what plays together: each clip and each pair.
    public mutating func rate(_ stars: Int, keys: [String]) {
        let v = Double(max(1, min(5, stars)))
        for k in keys {
            clips[k, default: Stat()].sum += v
            clips[k, default: Stat()].count += 1
        }
        for i in keys.indices {
            for j in keys.indices where j > i {
                let p = Self.pairKey(keys[i], keys[j])
                pairs[p, default: Stat()].sum += v
                pairs[p, default: Stat()].count += 1
            }
        }
    }

    // MARK: - Disk

    /// Folder for what's learned and the logs. Tests change it to a temporary one.
    nonisolated(unsafe) public static var directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LoopGrid/Impro", isDirectory: true)

    static var url: URL { directory.appendingPathComponent("aprendido.json") }
    public static var logsDirectory: URL { directory.appendingPathComponent("Registros", isDirectory: true) }

    public static func load() -> ImproMemory {
        (try? JSONDecoder().decode(ImproMemory.self, from: Data(contentsOf: url))) ?? ImproMemory()
    }

    private static let queue = DispatchQueue(label: "loopgrid.impro.memory", qos: .utility)

    /// Written off the main thread; writes go in order.
    public func save() {
        let copy = self
        Self.queue.async { Self.write(copy, to: Self.url) }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// For tests: waits for pending writes to finish.
    public static func flush() { queue.sync {} }

    static func saveLog(_ log: ImproLog, to url: URL) {
        queue.async { write(log, to: url) }
    }
}

/// Log of a live impro, phrase by phrase.
public struct ImproLog: Codable, Sendable, Equatable {
    public struct Clip: Codable, Sendable, Equatable {
        public var track: Int
        public var scene: Int
        public var name: String
        /// Launched by the player, not by AUTO.
        public var manual: Bool?
    }

    public struct Phrase: Codable, Sendable, Equatable {
        /// Bar (counted from AUTO's start) where it starts playing.
        public var bar: Int
        public var section: String
        public var intensity: Double
        public var clips: [Clip]
        /// Stars given while it played (there can be several).
        public var stars: [Int] = []
        /// Meta-button commands during the phrase ("+", "−", "hold", "drop"…).
        public var commands: [String] = []
    }

    public var session: String
    public var started: Date
    public var seed: UInt64
    public var bpm: Double
    public var key: String
    public var phrases: [Phrase] = []
}
