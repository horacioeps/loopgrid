import Foundation

/// What the Mac and the iPad/iPhone share for the PADS page (finger drumming):
/// the lessons, which pad is kick or hat in each kit, the scale of NOTES
/// mode and the quantization options. The pad engine is in `LoopGridCore`
/// (`DrumEngine`, `DrumController`); here only what's needed to draw and send commands.
public enum DrumCatalog {
    public static let padCount = 16

    /// Quantization options when recording (in beats; 0 = exactly as played).
    public static let quantizeOptions: [(value: Double, title: String)] = [
        (0, "Free"), (1, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32"), (1.0 / 3, "1/8T"), (1.0 / 6, "1/16T"),
    ]

    /// How often a held pad repeats with REPEAT.
    public static let repeatOptions: [(value: Double, title: String)] = [
        (0.5, "1/8"), (1.0 / 3, "1/8T"), (0.25, "1/16"), (1.0 / 6, "1/16T"), (0.125, "1/32"),
    ]

    public static let lengthOptions: [(value: Double, title: String)] = [(4, "1 bar"), (8, "2 bars"), (16, "4 bars")]

    public static func quantizeTitle(_ v: Double) -> String {
        quantizeOptions.first { abs($0.value - v) < 1e-6 }?.title ?? "1/16"
    }

    public static func repeatTitle(_ v: Double) -> String {
        repeatOptions.first { abs($0.value - v) < 1e-6 }?.title ?? "1/16"
    }

    /// Mac keys for the 16 pads: the top row of the keyboard is the top row of the pads.
    /// Physical codes (not letters), so it works the same with a Spanish or English keyboard.
    ///   1 2 3 4  → pads 12-15
    ///   Q W E R  → pads 8-11
    ///   A S D F  → pads 4-7
    ///   Z X C V  → pads 0-3
    public static let keyCodes: [UInt16: Int] = [
        6: 0, 7: 1, 8: 2, 9: 3,
        0: 4, 1: 5, 2: 6, 3: 7,
        12: 8, 13: 9, 14: 10, 15: 11,
        18: 12, 19: 13, 20: 14, 21: 15,
    ]
    public static let keyLabels = ["Z", "X", "C", "V", "A", "S", "D", "F", "Q", "W", "E", "R", "1", "2", "3", "4"]

    // MARK: - NOTES mode (scales)

    /// Scale degrees of each pad in NOTES mode: from bottom left upwards,
    /// four consecutive degrees per row. 16 pads = two octaves and a bit.
    public static func scaleDegree(pad: Int) -> Int { pad }

    public static func intervals(minor: Bool) -> [Int] { minor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11] }

    /// MIDI note that pad `pad` gives in NOTES mode, with tonic `tonic` (0 = C) in the octave
    /// closest below (or equal to) the sample, plus `octave` octaves.
    public static func noteMidi(pad: Int, tonic: Int, minor: Bool, samplePitch: Double?, octave: Int) -> Int {
        let base: Int
        if let p = samplePitch, p > 0 {
            let r = Int(p.rounded())
            base = r - ((r - tonic) % 12 + 12) % 12
        } else {
            base = 48 + tonic // no known pitch: the sample sounds as the tonic (C3 + tonic)
        }
        let iv = intervals(minor: minor)
        let d = scaleDegree(pad: pad)
        return base + 12 * octave + iv[d % 7] + 12 * (d / 7)
    }

    /// Semitones the sample has to be shifted to sound `midi`.
    public static func semis(toMidi midi: Int, samplePitch: Double?, tonic: Int) -> Int {
        if let p = samplePitch, p > 0 { return midi - Int(p.rounded()) }
        return midi - (48 + tonic)
    }

    public static let noteNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    public static func noteName(_ midi: Int) -> String { "\(noteNames[((midi % 12) + 12) % 12])\(midi / 12 - 1)" }

    // MARK: - Roles of each pad

    public enum Role: String, CaseIterable, Sendable {
        case kick, snare, clap, rim, hatClosed, hatOpen, tomLow, tomHigh, crash, ride, perc

        public var title: String {
            switch self {
            case .kick: return "kick"
            case .snare: return "snare"
            case .clap: return "clap"
            case .rim: return "rim"
            case .hatClosed: return "closed hi-hat"
            case .hatOpen: return "open hi-hat"
            case .tomLow: return "low tom"
            case .tomHigh: return "high tom"
            case .crash: return "crash"
            case .ride: return "ride"
            case .perc: return "percussion"
            }
        }

        /// Where it sits in an Ableton Drum Rack by General MIDI note (pad 0 = note 36).
        var gmPad: Int {
            switch self {
            case .kick: return 0
            case .rim: return 1
            case .snare: return 2
            case .clap: return 3
            case .tomLow: return 5
            case .hatClosed: return 6
            case .tomHigh: return 11
            case .hatOpen: return 10
            case .crash: return 13
            case .ride: return 15
            case .perc: return 14
            }
        }
    }

    /// The pad that plays `role` in a kit, by the names of its pads; if none says so,
    /// the General MIDI place (that of Ableton's Drum Racks).
    public static func pad(for role: Role, names: [String]) -> Int {
        let lower = names.map { $0.lowercased() }
        func find(_ test: (String) -> Bool) -> Int? { lower.firstIndex(where: test) }
        let isHat: (String) -> Bool = { $0.contains("hat") || $0.contains("hh") || $0.contains("charles") }
        let found: Int?
        switch role {
        case .kick: found = find { $0.contains("kick") || $0.contains("bass drum") || $0.contains("bombo") || $0.hasPrefix("bd") }
        case .snare: found = find { ($0.contains("snare") || $0.contains("caja") || $0.hasPrefix("sd")) && !$0.contains("rim") }
        case .clap: found = find { $0.contains("clap") || $0.contains("palma") }
        case .rim: found = find { $0.contains("rim") || $0.contains("stick") }
        case .hatClosed: found = find { isHat($0) && !$0.contains("open") } ?? find { $0.contains("shaker") || $0.contains("maraca") }
        case .hatOpen: found = find { isHat($0) && $0.contains("open") }
        case .tomLow: found = find { $0.contains("tom") && ($0.contains("low") || $0.contains("floor")) } ?? find { $0.contains("tom") }
        case .tomHigh: found = find { $0.contains("tom") && ($0.contains("hi") || $0.contains("high")) }
        case .crash: found = find { $0.contains("crash") || $0.contains("cymbal") }
        case .ride: found = find { $0.contains("ride") }
        case .perc: found = find { $0.contains("perc") || $0.contains("conga") || $0.contains("bongo") || $0.contains("cow") }
        }
        if let f = found { return f }
        let gm = role.gmPad
        // No name saying it and the GM place empty: the first pad with a sound.
        if gm < names.count, !names[gm].isEmpty { return gm }
        return names.firstIndex { !$0.isEmpty } ?? gm
    }

    // Lessons: `DrumLessons.swift` (model and catalogue) and `DrumFingering.swift` (fingers).
}
