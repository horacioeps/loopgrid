import Foundation

/// What a held pad does with STUTTER on. The numbers are those of `PerformMode`
/// in the core; the names are used by the iPad and the Mac.
public enum PerformCatalog {
    public struct Entry: Sendable, Identifiable {
        public let id: Int
        public let title: String
        /// What the bar button shows (short, in capitals).
        public let button: String
        /// Repeat and time, or reorder.
        public let reorder: Bool
    }

    public static let all: [Entry] = [
        .init(id: 0, title: "Stutter (repeat the slice)", button: "STUTTER", reorder: false),
        .init(id: 1, title: "Reverse (backwards)", button: "REVERSE", reorder: false),
        .init(id: 2, title: "Tape stop (slow to a stop)", button: "TAPE STOP", reorder: false),
        .init(id: 3, title: "Half-time (half speed)", button: "HALF", reorder: false),
        .init(id: 4, title: "Gate (chop in rhythm)", button: "GATE", reorder: false),
        .init(id: 5, title: "Backwards (last slice first)", button: "REORD ←", reorder: true),
        .init(id: 6, title: "Random (new every bar)", button: "REORD ?", reorder: true),
        .init(id: 7, title: "Pattern 1-1-3-4", button: "REORD 1134", reorder: true),
        .init(id: 8, title: "Each slice reversed", button: "REORD ⇄", reorder: true),
    ]

    public static func entry(_ id: Int) -> Entry { all.first { $0.id == id } ?? all[0] }
}
