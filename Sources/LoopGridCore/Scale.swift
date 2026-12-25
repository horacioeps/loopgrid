import Foundation

/// Escala por la que se sube o baja cada clip (por grados, desde la tónica de la sesión).
/// `natural` es la de la tonalidad de la sesión: mayor o menor.
public enum ScaleKind: String, Codable, CaseIterable, Sendable {
    case natural, dorian, phrygian, lydian, mixolydian, locrian, harmonicMinor, flamenco, majorPenta, minorPenta, blues, chromatic

    public var title: String {
        switch self {
        case .natural: return "Natural"
        case .dorian: return "Dórica"
        case .phrygian: return "Frigia"
        case .lydian: return "Lidia"
        case .mixolydian: return "Mixolidia"
        case .locrian: return "Locria"
        case .harmonicMinor: return "Menor armónica"
        case .flamenco: return "Flamenca"
        case .majorPenta: return "Pentatónica mayor"
        case .minorPenta: return "Pentatónica menor"
        case .blues: return "Blues"
        case .chromatic: return "Cromática"
        }
    }

    /// Semitonos de cada grado sobre la tónica.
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

    /// Grados que se puede mover un clip: una octava arriba o abajo.
    public func range(for key: MusicalKey) -> ClosedRange<Int> {
        let n = intervals(for: key).count
        return -n...n
    }

    /// Semitonos de subir (o bajar) `degree` grados desde la tónica: en frigia, +1 es un semitono.
    public func semitones(degree: Int, key: MusicalKey) -> Int {
        let s = intervals(for: key)
        let octave = Int((Double(degree) / Double(s.count)).rounded(.down))
        return s[degree - octave * s.count] + 12 * octave
    }

    /// Qué parte (0-100) de lo que suena en el clip cae en la escala si se mueve `semitones`.
    /// Un acorde movido entero por grados puede sacar notas de la escala: aquí se ve cuánto.
    public func fit(chroma: [Double], semitones: Int, key: MusicalKey) -> Int {
        let total = chroma.reduce(0, +)
        guard chroma.count == 12, total > 0 else { return 0 }
        let moved = KeyDetector.transpose(chroma, semitones)
        let inside = intervals(for: key).reduce(0.0) { $0 + moved[(key.tonic + $1) % 12] }
        return Int((inside / total * 100).rounded())
    }
}

extension SessionController {
    /// Semitonos que añade el grado de esa casilla.
    public func degreeShift(_ id: SlotID) -> Int { scale.semitones(degree: slot(id).degree, key: key) }

    /// «+2 grados (+3 st) · 86 % en la escala», para el menú del clip.
    public func degreeText(_ id: SlotID, degree: Int? = nil) -> String {
        let info = slot(id), d = degree ?? info.degree
        let st = scale.semitones(degree: d, key: key)
        var text = d == 0 ? "tónica" : "\(d > 0 ? "+" : "−")\(abs(d)) (\(st >= 0 ? "+" : "−")\(abs(st)) st)"
        if let fit = degreeFit(id, degree: d) { text += " · \(fit) % en la escala" }
        return text
    }

    /// Cuánto del clip queda en la escala con ese grado; nil en percusión o si no se sabe su tonalidad.
    public func degreeFit(_ id: SlotID, degree: Int) -> Int? {
        let info = slot(id)
        guard let a = info.analysis, !a.percussiveByName, let k = a.key, k.tonalness >= KeyDetector.minTonalness, let plan = info.plan else { return nil }
        let base = plan.semitones - (plan.shift ?? 0)
        return scale.fit(chroma: k.chroma, semitones: base + scale.semitones(degree: degree, key: key), key: key)
    }
}
