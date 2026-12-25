import Foundation

public enum Mode: String, Codable, CaseIterable, Sendable {
    case major, minor
}

/// Tonalidad: tónica como clase de altura (0 = Do) y modo.
public struct MusicalKey: Codable, Hashable, Sendable {
    public var tonic: Int
    public var mode: Mode

    public init(tonic: Int, mode: Mode) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.mode = mode
    }

    static let majorNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
    static let minorNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B"]

    /// "Am", "F#m", "Eb"
    public var short: String {
        mode == .major ? Self.majorNames[tonic] : Self.minorNames[tonic] + "m"
    }

    /// Código Camelot. C mayor = 8B, A menor = 8A.
    public var camelot: String {
        let majorPc = mode == .major ? tonic : (tonic + 3) % 12
        let number = ((majorPc * 7) % 12 + 7) % 12 + 1
        return "\(number)\(mode == .major ? "B" : "A")"
    }

    public var intervals: [Int] {
        mode == .major ? [0, 2, 4, 5, 7, 9, 11] : [0, 2, 3, 5, 7, 8, 10]
    }

    /// Acepta "Am", "A min", "F#", "Ebmin", "C major", "Bbm"...
    public static func parse(_ text: String) -> MusicalKey? {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard let first = s.first, let base = "C D EF G A B".firstIndex(of: Character(first.uppercased())) else {
            return nil
        }
        var pc = "C D EF G A B".distance(from: "C D EF G A B".startIndex, to: base)
        var rest = s.dropFirst()
        if rest.first == "#" || rest.first == "s" && !rest.hasPrefix("sus") { pc += 1; rest = rest.dropFirst() }
        else if rest.first == "b" { pc -= 1; rest = rest.dropFirst() }
        let suffix = rest.trimmingCharacters(in: .whitespaces).lowercased()
        let mode: Mode
        switch suffix {
        case "", "maj", "major", "mayor", "M": mode = .major
        case "m", "min", "minor", "menor", "-": mode = .minor
        default: return nil
        }
        return MusicalKey(tonic: pc, mode: mode)
    }

    public static var all: [MusicalKey] {
        Mode.allCases.flatMap { mode in (0..<12).map { MusicalKey(tonic: $0, mode: mode) } }
    }
}

public enum NoteName {
    static let sharp = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    public static func pitchClass(_ pc: Int) -> String { sharp[((pc % 12) + 12) % 12] }

    /// 69 → "A4"
    public static func midi(_ midi: Int) -> String {
        "\(pitchClass(midi))\(midi / 12 - 1)"
    }
}

/// Lleva un intervalo en semitonos a -6...+5: el desplazamiento más corto.
public func shortestShift(_ semitones: Int) -> Int {
    var s = ((semitones % 12) + 12) % 12
    if s > 5 { s -= 12 }
    return s
}
