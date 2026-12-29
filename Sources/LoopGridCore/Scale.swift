import Foundation

/// Scale along which each clip moves up or down (by degrees, from the session tonic).
/// `natural` is that of the session key: major or minor.
public enum ScaleKind: String, Codable, CaseIterable, Sendable {
    case natural, dorian, phrygian, lydian, mixolydian, locrian, harmonicMinor, flamenco, majorPenta, minorPenta, blues, chromatic

    public var title: String {
        switch self {
        case .natural: return "Natural"
        case .dorian: return "Dorian"
        case .phrygian: return "Phrygian"
        case .lydian: return "Lydian"
        case .mixolydian: return "Mixolydian"
        case .locrian: return "Locrian"
        case .harmonicMinor: return "Harmonic minor"
        case .flamenco: return "Flamenco"
        case .majorPenta: return "Major pentatonic"
        case .minorPenta: return "Minor pentatonic"
        case .blues: return "Blues"
        case .chromatic: return "Chromatic"
        }
    }

    /// Semitones of each degree above the tonic.
    public func intervals(for key: MusicalKey) -> [Int] {
        switch self {
        case .natural: return key.intervals
        case .dorian: return [0, 2, 3, 5, 7, 9, 10]
        case .phrygian: return [0, 1, 3, 5, 7, 8, 10]
        case .lydian: return [0, 2, 4, 6, 7, 9, 11]
        case .mixolydian: return [0, 2, 4, 5, 7, 9, 10]
        case .locrian: return [0, 1, 3, 5, 6, 8, 10]
        case .harmonicMinor: return [0, 2, 3, 5, 7, 8, 11]
        case .flamenco: return [0, 1, 4, 5, 7, 8, 10]
        case .majorPenta: return [0, 2, 4, 7, 9]
        case .minorPenta: return [0, 3, 5, 7, 10]
        case .blues: return [0, 3, 5, 6, 7, 10]
        case .chromatic: return Array(0..<12)
        }
    }

    /// Degrees a clip can be moved: one octave up or down.
    public func range(for key: MusicalKey) -> ClosedRange<Int> {
        let n = intervals(for: key).count
        return -n...n
    }

    /// Semitones for moving up (or down) `degree` degrees from the tonic: in Phrygian, +1 is one semitone.
    public func semitones(degree: Int, key: MusicalKey) -> Int {
        let s = intervals(for: key)
        let octave = Int((Double(degree) / Double(s.count)).rounded(.down))
        return s[degree - octave * s.count] + 12 * octave
    }

    /// What part (0-100) of what sounds in the clip falls in the scale if moved `semitones`.
    /// A whole chord moved by degrees can push notes out of the scale: this shows how much.
    public func fit(chroma: [Double], semitones: Int, key: MusicalKey) -> Int {
        let total = chroma.reduce(0, +)
        guard chroma.count == 12, total > 0 else { return 0 }
        let moved = KeyDetector.transpose(chroma, semitones)
        let inside = intervals(for: key).reduce(0.0) { $0 + moved[(key.tonic + $1) % 12] }
        return Int((inside / total * 100).rounded())
    }
}

extension SessionController {
    /// Semitones added by that cell's degree.
    public func degreeShift(_ id: SlotID) -> Int { scale.semitones(degree: slot(id).degree, key: key) }

    /// “+2 (+3 st) · 86% in the scale”, for the clip menu.
    public func degreeText(_ id: SlotID, degree: Int? = nil) -> String {
        let info = slot(id), d = degree ?? info.degree
        let st = scale.semitones(degree: d, key: key)
        var text = d == 0 ? "root" : "\(d > 0 ? "+" : "−")\(abs(d)) (\(st >= 0 ? "+" : "−")\(abs(st)) st)"
        if let fit = degreeFit(id, degree: d) { text += " · \(fit)% in the scale" }
        return text
    }

    /// How much of the clip stays in the scale at that degree; nil for percussion or unknown key.
    public func degreeFit(_ id: SlotID, degree: Int) -> Int? {
        let info = slot(id)
        guard let a = info.analysis, !a.percussiveByName, let k = a.key, k.tonalness >= KeyDetector.minTonalness, let plan = info.plan else { return nil }
        let base = plan.semitones - (plan.shift ?? 0)
        return scale.fit(chroma: k.chroma, semitones: base + scale.semitones(degree: degree, key: key), key: key)
    }
}
