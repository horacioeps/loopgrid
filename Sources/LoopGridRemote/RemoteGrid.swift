import Foundation

/// The grid things that don't fit in `RemoteState.Slot`: filters, parts, sequences and where each clip is.
/// Sent by whoever plays; an older Mac doesn't send it and the iPad hides those buttons.
public struct RemoteGrid: Codable, Sendable, Equatable {
    public struct Bars: Codable, Sendable, Equatable {
        public var bars: Int
        public var clips: Int
        public init(bars: Int, clips: Int) { self.bars = bars; self.clips = clips }
    }

    public struct Sequence: Codable, Sendable, Equatable, Hashable {
        /// «1-1-3-4»
        public var label: String
        /// Bars per step; 0: one pass of each clip.
        public var bars: Int
        public init(label: String, bars: Int) { self.label = label; self.bars = bars }
    }

    public struct Run: Codable, Sendable, Equatable {
        public var sequence: Sequence
        /// Step playing; -1: not in yet.
        public var step: Int
        public init(sequence: Sequence, step: Int) { self.sequence = sequence; self.step = step }
    }

    /// A running track: when what's playing came in, how long it lasts and what it awaits, all in beats.
    public struct Clock: Codable, Sendable, Equatable {
        public var start: Double?
        public var length: Double?
        public var loops: Bool
        public var waitFrom: Double?
        public var waitAt: Double?
        public init(start: Double?, length: Double?, loops: Bool, waitFrom: Double?, waitAt: Double?) {
            self.start = start
            self.length = length
            self.loops = loops
            self.waitFrom = waitFrom
            self.waitAt = waitAt
        }
    }

    /// Filters set (`param("filter/…")`). `level`: 0 soft, 1 medium, 2 loud.
    public var bars: Int?
    public var level: Int?
    public var part: String?
    /// What can be chosen in this song.
    public var barsChoices: [Bars]
    public var parts: [String]
    /// Per track, the scenes that pass the filters (8-bit mask). No value: no filter.
    public var pass: [Int]?
    /// Sequences of each column (`param("seq/…")`).
    public var favorites: [[Sequence]]
    public var suggested: [[Sequence]]
    public var running: [Run?]
    public var clocks: [Clock]

    public init(bars: Int?, level: Int?, part: String?, barsChoices: [Bars], parts: [String], pass: [Int]?,
                favorites: [[Sequence]], suggested: [[Sequence]], running: [Run?], clocks: [Clock]) {
        self.bars = bars
        self.level = level
        self.part = part
        self.barsChoices = barsChoices
        self.parts = parts
        self.pass = pass
        self.favorites = favorites
        self.suggested = suggested
        self.running = running
        self.clocks = clocks
    }

    public static let levelNames = ["Soft", "Medium", "Loud"]

    public func passes(track: Int, scene: Int) -> Bool {
        guard let pass, pass.indices.contains(track) else { return true }
        return pass[track] & (1 << scene) != 0
    }

    public var passCount: Int? { pass.map { $0.reduce(0) { $0 + $1.nonzeroBitCount } } }

    /// «2c · suave»; nil without filters.
    public var summary: String? {
        let all = [bars.map { "\($0) \($0 == 1 ? "bar" : "bars")" }, level.flatMap { Self.levelNames.indices.contains($0) ? Self.levelNames[$0].lowercased() : nil }, part.map(EnglishNames.part)].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " · ")
    }
}
