import Foundation

/// The list of effects, shared by the Mac (which processes them) and the iPad (which picks them).
/// Each effect's number is what travels over the protocol and is saved in sessions:
/// that of an existing one is never changed, new ones are only added at the end.
public enum EffectCatalog {
    public struct Entry: Sendable {
        public let id: Int
        public let title: String
        /// Short text for the Launch Control screen (ASCII).
        public let short: String
        public let hue: Double
    }

    public static let all: [Entry] = [
        .init(id: 1, title: "Filter", short: "Filter LP", hue: 0.55),
        .init(id: 2, title: "Delay", short: "Delay", hue: 0.62),
        .init(id: 3, title: "Reverb", short: "Reverb", hue: 0.75),
        .init(id: 4, title: "Distortion", short: "Distortion", hue: 0.03),
        .init(id: 5, title: "Chorus", short: "Chorus", hue: 0.45),
        .init(id: 6, title: "Filter HP", short: "Filter HP", hue: 0.50),
        .init(id: 7, title: "Phaser", short: "Phaser", hue: 0.85),
        .init(id: 8, title: "Flanger", short: "Flanger", hue: 0.90),
        .init(id: 9, title: "Tremolo", short: "Tremolo", hue: 0.15),
        .init(id: 10, title: "Autopan", short: "Autopan", hue: 0.40),
        .init(id: 11, title: "Gate", short: "Gate", hue: 0.10),
        .init(id: 12, title: "Bitcrusher", short: "Bitcrusher", hue: 0.07),
        .init(id: 13, title: "Compressor", short: "Compressor", hue: 0.68),
        .init(id: 14, title: "Ring mod", short: "Ring mod", hue: 0.95),
        .init(id: 15, title: "Width", short: "Width", hue: 0.33),
    ]

    public static func entry(_ id: Int) -> Entry? { all.first { $0.id == id } }
    public static func title(_ id: Int) -> String { entry(id)?.title ?? "—" }
    public static func hue(_ id: Int) -> Double { entry(id)?.hue ?? 0 }
}
