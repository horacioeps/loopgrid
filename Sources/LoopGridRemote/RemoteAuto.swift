import Foundation

/// AUTO (LoopGrid plays by itself) seen from the iPad: goes in `RemoteState.auto`. Commands go through
/// `param("auto/…")`: on (1/0), nudge (+1/-1), hold, change, drop, break and rate (1-5 stars).
public struct RemoteAuto: Codable, Sendable, Equatable {
    public var on: Bool
    /// "intro" | "build" | "peak" | "breakdown" | "outro" (`Improviser.Section`).
    public var section: String
    /// 0...1
    public var intensity: Double
    /// What has been nudged with + and − (-0.5...0.5).
    public var bias: Double
    /// Sixteenth (that of `RemoteMeters.sixteenth`) on which the phrase began: the bar within the
    /// phrase comes from the meters, without sending the whole state every bar.
    public var phraseStart: Int
    public var barsPerPhrase: Int
    /// The next phrase repeats what is playing.
    public var hold: Bool
    /// Stars given to the phrase playing (0 = none).
    public var stars: Int
    /// Tracks the player has touched by hand: AUTO leaves them alone until the end of the phrase.
    public var manual: [Bool]
    /// Short notice ("no hay loops listos").
    public var message: String?

    public init(on: Bool, section: String, intensity: Double, bias: Double, phraseStart: Int, barsPerPhrase: Int,
                hold: Bool, stars: Int, manual: [Bool], message: String? = nil) {
        self.on = on
        self.section = section
        self.intensity = intensity
        self.bias = bias
        self.phraseStart = phraseStart
        self.barsPerPhrase = barsPerPhrase
        self.hold = hold
        self.stars = stars
        self.manual = manual
        self.message = message
    }

    /// Section name for the screen.
    public static func sectionName(_ raw: String) -> String {
        ["intro": "intro", "build": "build", "peak": "peak", "breakdown": "break", "outro": "ending"][raw] ?? raw
    }

    /// Bar within the phrase (1...barsPerPhrase) from the meters' sixteenth.
    public func bar(atSixteenth s: Int) -> Int {
        max(1, min(barsPerPhrase, (s - phraseStart) / 16 + 1))
    }
}
