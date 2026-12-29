import Foundation

/// JOURNEY: go from landscape A to B along a path of landscapes (the existing ones and, if needed,
/// new ones that change one track at a time from A towards B). The path is searched like the
/// transition state of a reaction (NEB in ORCA): the one whose worst transition is least bad (the
/// “barrier”) and, on a tie, the lowest sum. It is computed and played by whoever plays (the Mac
/// in Remote, the iPad in Standalone) and travels in `RemoteLandscapes.travel` (optional: an older
/// Mac or iPad neither sends it nor reads it).
///
/// Commands (`param`): `scape/travel/from` and `scape/travel/to` (landscape id), `scape/travel/bars`
/// (bars per step), `scape/travel/intensity` (0-1), `scape/travel/interp` (`Interp`),
/// `scape/travel/start` and `scape/travel/stop`.
///
/// MORPHING (optional, an older Mac or iPad doesn't know it and does nothing): `scape/morph` (in
/// `RemoteLandscapes`) goes to the landscape with a crossfade or with a journey of crossfades;
/// `scape/travel/fader` (0-1) moves the crossfader along the path by hand, `scape/travel/release`
/// lets go of it and `scape/travel/morphBars` is the bars per step of the morphing. The live
/// position goes in `RemoteMeters.morph`.
public struct RemoteTravel: Codable, Sendable, Equatable {
    /// How one step moves on to the next.
    public enum Interp: Int, CaseIterable, Sendable {
        /// Everything at once, on the bar (like launching a scene).
        case cut
        /// The tracks that change turn down before the bar and come back up after.
        case fade
        /// The tracks that change close the filter before the bar and open it after.
        case filter
        /// The tracks that change come in one by one, spread along the step.
        case stagger
        /// A real crossfade: on each track that changes, the outgoing clip and the incoming one play
        /// together during the whole step (constant power), like a DJ's crossfader. An older client
        /// that doesn't know it shows it as “Fade”.
        case crossfade

        public var title: String {
            switch self {
            case .cut: return "Cut"
            case .fade: return "Fade"
            case .filter: return "Filter"
            case .stagger: return "Track by track"
            case .crossfade: return "Crossfade"
            }
        }
    }

    /// A step of the path: a landscape that plays for `bars` bars.
    public struct Step: Codable, Sendable, Equatable {
        /// Landscape id if it already existed; nil if it is a new one, made for the path.
        public var scape: Int?
        /// Scene of each track (-1 silent), as in `Scape.scenes`.
        public var scenes: [Int]
        /// Score (0-100) of the transition that arrives at this step; -1 on the first.
        public var score: Int
        /// Energy level ×10 (0-100).
        public var energy: Int

        enum CodingKeys: String, CodingKey { case scape = "id", scenes = "sc", score = "s", energy = "e" }

        public init(scape: Int?, scenes: [Int], score: Int, energy: Int) {
            self.scape = scape
            self.scenes = scenes
            self.score = score
            self.energy = energy
        }
    }

    public var from: Int?
    public var to: Int?
    /// Bars per step (speed).
    public var bars: Int
    /// 0 = as direct as possible; 1 = a detour through landscapes with more energy is allowed.
    public var intensity: Double
    public var interp: Int
    /// The path, from A (first) to B (last). Empty if A or B is missing, or while searching.
    public var steps: [Step]
    /// Score of the direct jump from A to B, for comparison.
    public var direct: Int?
    /// Index (in `steps`) of the hardest step: the “transition state” (‡).
    public var barrier: Int?
    public var searching: Bool?
    public var playing: Bool
    /// Step that is playing (index in `steps`).
    public var step: Int
    /// 0-1 of the whole route.
    public var progress: Double
    /// With a crossfade (`Interp.crossfade`) running: where the crossfader is, 0 (A) … 1 (B).
    /// nil without it. It is the state snapshot; live, `RemoteMeters.morph`.
    public var fader: Double?
    /// The crossfader is being moved by hand (finger on it).
    public var hand: Bool?
    /// The journey was launched by MORPHING (tapping a landscape in the Net with Morphing on).
    public var morph: Bool?
    /// Bars per step of MORPHING (1 by default).
    public var morphBars: Int?

    enum CodingKeys: String, CodingKey {
        case from = "a", to = "b", bars, intensity = "i", interp = "m", steps, direct = "d", barrier = "ts", searching = "q",
             playing = "on", step = "k", progress = "p", fader = "x", hand = "h", morph = "mo", morphBars = "mb"
    }

    public init(from: Int?, to: Int?, bars: Int, intensity: Double, interp: Int, steps: [Step], direct: Int?, barrier: Int?,
                searching: Bool?, playing: Bool, step: Int, progress: Double, fader: Double? = nil, hand: Bool? = nil,
                morph: Bool? = nil, morphBars: Int? = nil) {
        self.fader = fader
        self.hand = hand
        self.morph = morph
        self.morphBars = morphBars
        self.from = from
        self.to = to
        self.bars = bars
        self.intensity = intensity
        self.interp = interp
        self.steps = steps
        self.direct = direct
        self.barrier = barrier
        self.searching = searching
        self.playing = playing
        self.step = step
        self.progress = progress
    }

    public var interpolation: Interp { Interp(rawValue: interp) ?? .fade }
    /// The score of the hardest step (the barrier of the path).
    public var barrierScore: Int? { barrier.flatMap { steps.indices.contains($0) ? steps[$0].score : nil } }

    public static func from(_ id: Int) -> RemoteCommand { .param(target: "scape/travel/from", value: Double(id)) }
    public static func to(_ id: Int) -> RemoteCommand { .param(target: "scape/travel/to", value: Double(id)) }
    public static func bars(_ n: Int) -> RemoteCommand { .param(target: "scape/travel/bars", value: Double(n)) }
    public static func intensity(_ v: Double) -> RemoteCommand { .param(target: "scape/travel/intensity", value: v) }
    public static func interp(_ i: Interp) -> RemoteCommand { .param(target: "scape/travel/interp", value: Double(i.rawValue)) }
    public static var start: RemoteCommand { .param(target: "scape/travel/start", value: 1) }
    public static var stop: RemoteCommand { .param(target: "scape/travel/stop", value: 1) }
    /// MORPHING: the crossfader by hand (0 = A … 1 = B) and release (at A goes back to A; else goes on).
    public static func fader(_ v: Double) -> RemoteCommand { .param(target: "scape/travel/fader", value: max(0, min(1, v))) }
    public static var release: RemoteCommand { .param(target: "scape/travel/release", value: 1) }
    public static func morphBars(_ n: Int) -> RemoteCommand { .param(target: "scape/travel/morphBars", value: Double(n)) }
    /// Bars per step offered for the morphing.
    public static let morphBarChoices = [1, 2, 4]
    /// Bars per step offered.
    public static let barChoices = [1, 2, 4, 8]
}
