import Foundation

/// “What next?”: two or three ways to carry on from what is playing, computed by whoever plays
/// (the Mac in Remote mode, the iPad in Standalone). They go in `RemoteState.suggestions`; a tap
/// applies one with `param("suggest/apply", id)` and `param("suggest/more", 1)` asks for others.
public struct RemoteSuggestions: Codable, Sendable, Equatable {
    public struct Card: Codable, Sendable, Equatable, Identifiable {
        public var id: Int
        /// "arranca", "entra", "cambia", "trae" or "quita".
        public var kind: String
        public var title: String
        /// Why, in one sentence: what is missing or what is too much in what is playing.
        public var reason: String
        public var track: Int
        /// The rest of the why, in short pieces: energy, density, key, how long it has gone
        /// unchanged, similarity to what is playing, stars. No value: an older Mac.
        public var detail: [String]?

        public init(id: Int, kind: String, title: String, reason: String, track: Int, detail: [String]? = nil) {
            self.id = id
            self.kind = kind
            self.title = title
            self.reason = reason
            self.track = track
            self.detail = detail
        }
    }

    public var cards: [Card]
    /// Where the new samples come from: «1.858 samples», «indexando 120/400»…
    public var note: String

    public init(cards: [Card], note: String) {
        self.cards = cards
        self.note = note
    }

    public static func apply(_ id: Int) -> RemoteCommand { .param(target: "suggest/apply", value: Double(id)) }
    public static var more: RemoteCommand { .param(target: "suggest/more", value: 1) }

    /// Icon (SF Symbols) of each kind of path.
    public static func symbol(_ kind: String) -> String {
        switch kind {
        case "arranca": return "play.circle"
        case "entra": return "plus.circle"
        case "cambia": return "arrow.triangle.2.circlepath"
        case "trae": return "square.and.arrow.down"
        case "quita": return "minus.circle"
        default: return "lightbulb"
        }
    }
}
