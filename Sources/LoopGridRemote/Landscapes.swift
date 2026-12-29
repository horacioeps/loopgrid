import Foundation

/// LANDSCAPES: snapshots of what has played (which clip on each track) and the transitions between them,
/// with their score. Computed by whoever plays (the Mac in Remote, the iPad in Standalone) and sent in
/// `RemoteState.landscapes`. Compact: each landscape only gives each track's scene; the name
/// and waveform of that cell are already in `RemoteState.slots`.
///
/// Commands: `param("scape/launch", id)` launches it (like a scene), `param("scape/star", id)`
/// adds or removes the manual star and `param("scape/forget", id)` forgets it. JOURNEY: `scape/travel/…`
/// (see `RemoteTravel`).
public struct RemoteLandscapes: Codable, Sendable, Equatable {
    public struct Scape: Codable, Sendable, Equatable, Identifiable {
        public var id: Int
        /// Sequence number (1, 2, 3…): the one shown on the thumbnail.
        public var number: Int
        /// Scene playing on each track: -1 silent, -2 the clip is no longer in the session.
        public var scenes: [Int]
        /// AUTO stars (0 = none).
        public var stars: Int
        /// Star set by hand on the landscape.
        public var favorite: Bool?
        public var bpm: Double
        public var key: String
        /// Tracks with some effect on (8-bit mask).
        public var fx: Int?
        /// Energy level ×10 (0-100), for the time × energy view. Optional: an older Mac doesn't send it.
        public var energy: Int?
        /// Where it comes from, if it's a ready-made one: «Estribillo», «Calma»… Optional: an older Mac doesn't send it.
        public var title: String?

        enum CodingKeys: String, CodingKey {
            case id, number = "n", scenes = "sc", stars = "st", favorite = "fav", bpm, key = "k", fx, energy = "e", title = "t"
        }

        public init(id: Int, number: Int, scenes: [Int], stars: Int, favorite: Bool?, bpm: Double, key: String, fx: Int?,
                    energy: Int? = nil, title: String? = nil) {
            self.title = title
            self.energy = energy
            self.id = id
            self.number = number
            self.scenes = scenes
            self.stars = stars
            self.favorite = favorite
            self.bpm = bpm
            self.key = key
            self.fx = fx
        }

        public var isFavorite: Bool { favorite ?? false }
        /// Among the best: manual star or 4★ or more in AUTO.
        public var isBest: Bool { isFavorite || stars >= 4 }
        public var trackCount: Int { scenes.filter { $0 != -1 }.count }
    }

    /// A transition: lived (went from `a` to `b`) or possible between two nearby landscapes.
    public struct Link: Codable, Sendable, Equatable, Identifiable {
        public var a: Int
        public var b: Int
        /// 0...100
        public var score: Int
        /// Times it went from `a` to `b` (0 = possible, not lived).
        public var lived: Int
        /// Score of each part, 0-100 (see `Part`); -1 if it couldn't be measured.
        public var parts: [Int]
        /// Data for the reason sentence (see `Fact`).
        public var facts: [Int]

        enum CodingKeys: String, CodingKey { case a, b, score = "s", lived = "n", parts = "p", facts = "f" }

        public init(a: Int, b: Int, score: Int, lived: Int, parts: [Int], facts: [Int]) {
            self.a = a
            self.b = b
            self.score = score
            self.lived = lived
            self.parts = parts
            self.facts = facts
        }

        public var id: String { "\(a)>\(b)" }

        public func part(_ p: Part) -> Int? {
            parts.indices.contains(p.rawValue) && parts[p.rawValue] >= 0 ? parts[p.rawValue] : nil
        }

        public func fact(_ f: Fact) -> Int? {
            facts.indices.contains(f.rawValue) && facts[f.rawValue] != Fact.none ? facts[f.rawValue] : nil
        }

        /// The reason in a short sentence: “Same key, the energy rises a little (+20 %), 2 tracks change…”.
        public var reason: String { RemoteLandscapes.reason(self) }
    }

    /// The parts of the score, in this order in `Link.parts`.
    public enum Part: Int, CaseIterable, Sendable {
        case key, energy, tracks, timbre, history, splice

        public var title: String {
            switch self {
            case .key: return "Key"
            case .energy: return "Energy"
            case .tracks: return "Tracks that change"
            case .timbre: return "Timbre"
            case .history: return "Played and stars"
            case .splice: return "Splice (audio)"
            }
        }
    }

    /// The sentence's data, in this order in `Link.facts`. `Fact.none` = no data.
    public enum Fact: Int, CaseIterable, Sendable {
        /// 0 same, 1 relative, 2 neighbour (fifth or fourth), 3 distant, 4 no key to clash.
        case keyRelation
        /// Semitones between the two keys (if distant).
        case semitones
        /// Energy level of A (0-10) ×10. That of B goes in `energyTo`.
        case energy
        /// Tracks that change (come in, go out or change clip).
        case changed
        /// Timbre continuity 0-100 on the tracks that change clip.
        case timbre
        /// Stars of the two landscapes ×10 (average).
        case stars
        /// Measured seam: volume jump in tenths of dB, signed.
        case spliceDb
        /// Measured seam: change in low end in %, signed.
        case spliceBass
        /// Energy level of B (0-10) ×10.
        case energyTo

        public static let none = -9999
    }

    public var scapes: [Scape]
    public var links: [Link]
    /// The current landscape: the last one that played or the one just launched.
    public var current: Int?
    /// What is playing now is exactly the current landscape.
    public var sounding: Bool
    /// JOURNEY (path from A to B and whether it is playing). Optional: an older Mac doesn't send it.
    public var travel: RemoteTravel?
    /// Whoever plays can do MORPHING (`scape/morph`). nil: an older Mac or iPad.
    public var canMorph: Bool?

    enum CodingKeys: String, CodingKey { case scapes, links, current, sounding, travel, canMorph = "mx" }

    public init(scapes: [Scape], links: [Link], current: Int?, sounding: Bool, travel: RemoteTravel? = nil, canMorph: Bool? = nil) {
        self.travel = travel
        self.canMorph = canMorph
        self.scapes = scapes
        self.links = links
        self.current = current
        self.sounding = sounding
    }

    public static func launch(_ id: Int) -> RemoteCommand { .param(target: "scape/launch", value: Double(id)) }
    public static func star(_ id: Int) -> RemoteCommand { .param(target: "scape/star", value: Double(id)) }
    public static func forget(_ id: Int) -> RemoteCommand { .param(target: "scape/forget", value: Double(id)) }
    public static func morph(_ id: Int) -> RemoteCommand { .param(target: "scape/morph", value: Double(id)) }

    public func scape(_ id: Int) -> Scape? { scapes.first { $0.id == id } }

    /// The lived transition from `a` to `b`, or the possible one between them (either direction).
    public func link(_ a: Int, _ b: Int) -> Link? {
        links.first { $0.a == a && $0.b == b } ?? links.first { $0.lived == 0 && $0.a == b && $0.b == a }
    }

    // MARK: - The reason

    static func reason(_ l: Link) -> String {
        var out: [String] = []
        switch l.fact(.keyRelation) {
        case 0: out.append("same key")
        case 1: out.append("relative key (same scale)")
        case 2: out.append("neighboring key (a fifth away)")
        case 3: out.append("distant key" + (l.fact(.semitones).map { " (\($0 > 0 ? "+" : "")\($0) st)" } ?? ""))
        case 4: out.append("nothing that clashes in key")
        default: break
        }
        if let ea = l.fact(.energy), let eb = l.fact(.energyTo) {
            let d = eb - ea
            let levels = "from \(Int((Double(ea) / 10).rounded())) to \(Int((Double(eb) / 10).rounded())) out of 10"
            switch abs(d) {
            case ..<4: out.append("the energy stays flat")
            case ..<22: out.append("the energy \(d > 0 ? "rises" : "drops") a little (\(levels))")
            case ..<35: out.append("the energy \(d > 0 ? "rises" : "drops") quite a bit (\(levels))")
            default: out.append("sudden jump in energy (\(levels))")
            }
        }
        if let c = l.fact(.changed) { out.append(c == 1 ? "1 track changes" : "\(c) tracks change") }
        if let t = l.fact(.timbre) {
            out.append(t >= 70 ? "continuous timbre" : t >= 40 ? "similar timbre" : "the color of the sound changes")
        }
        if l.lived > 0 { out.append(l.lived == 1 ? "you have played it once" : "you have played it \(l.lived) times") }
        if let s = l.fact(.stars), s > 0 { out.append(String(format: "%.1f★", Double(s) / 10)) }
        if let db = l.fact(.spliceDb) {
            let v = Double(db) / 10
            let txt = String(format: "%+.1f dB", v)
            out.append(abs(v) < 2 ? "measured splice with no jumps (\(txt))" : "measured splice: \(txt)")
        }
        if let b = l.fact(.spliceBass), abs(b) >= 30 { out.append("lows \(b > 0 ? "+" : "")\(b)%") }
        guard let first = out.first else { return "" }
        out[0] = first.prefix(1).uppercased() + first.dropFirst()
        return out.joined(separator: ", ") + "."
    }

    /// Colour of a score: hue from red (40 or less) to green (95 or more), via amber.
    public static func hue(_ score: Int) -> Double { 0.33 * max(0, min(1, Double(score - 40) / 55)) }
}
