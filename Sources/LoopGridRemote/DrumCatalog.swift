import Foundation

/// Lo que comparten el Mac y el iPad/iPhone para la página PADS (finger drumming):
/// las lecciones, qué pad hace de bombo o de charles en cada banco, la escala del modo
/// NOTAS y las opciones de cuantización. El motor de los pads está en `LoopGridCore`
/// (`DrumEngine`, `DrumController`); aquí solo lo que hace falta para pintar y mandar.
public enum DrumCatalog {
    public static let padCount = 16

    /// Opciones de cuantización al grabar (en tiempos; 0 = tal cual se toca).
    public static let quantizeOptions: [(value: Double, title: String)] = [
        (0, "Libre"), (1, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32"), (1.0 / 3, "1/8T"), (1.0 / 6, "1/16T"),
    ]

    /// Cada cuánto repite un pad mantenido con REPEAT.
    public static let repeatOptions: [(value: Double, title: String)] = [
        (0.5, "1/8"), (1.0 / 3, "1/8T"), (0.25, "1/16"), (1.0 / 6, "1/16T"), (0.125, "1/32"),
    ]

    public static let lengthOptions: [(value: Double, title: String)] = [(4, "1 compás"), (8, "2 compases"), (16, "4 compases")]

    public static func quantizeTitle(_ v: Double) -> String {
        quantizeOptions.first { abs($0.value - v) < 1e-6 }?.title ?? "1/16"
    }

    public static func repeatTitle(_ v: Double) -> String {
        repeatOptions.first { abs($0.value - v) < 1e-6 }?.title ?? "1/16"
    }

    /// Teclas del Mac para los 16 pads: la fila de arriba del teclado es la de arriba de los pads.
    /// Códigos físicos (no letras), así vale igual con teclado español o inglés.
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

    // MARK: - Modo NOTAS (escalas)

    /// Grados de la escala de cada pad en modo NOTAS: de abajo a la izquierda hacia arriba,
    /// cuatro grados seguidos por fila. 16 pads = dos octavas y un poco.
    public static func scaleDegree(pad: Int) -> Int { pad }

    public static func intervals(minor: Bool) -> [Int] { minor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11] }

    /// Nota MIDI que da el pad `pad` en modo NOTAS, con la tónica `tonic` (0 = Do) en la octava
    /// más cercana por debajo (o igual) del sample, más `octave` octavas.
    public static func noteMidi(pad: Int, tonic: Int, minor: Bool, samplePitch: Double?, octave: Int) -> Int {
        let base: Int
        if let p = samplePitch, p > 0 {
            let r = Int(p.rounded())
            base = r - ((r - tonic) % 12 + 12) % 12
        } else {
            base = 48 + tonic // sin altura conocida: el sample suena como la tónica (Do3 + tónica)
        }
        let iv = intervals(minor: minor)
        let d = scaleDegree(pad: pad)
        return base + 12 * octave + iv[d % 7] + 12 * (d / 7)
    }

    /// Semitonos que hay que mover el sample para que suene `midi`.
    public static func semis(toMidi midi: Int, samplePitch: Double?, tonic: Int) -> Int {
        if let p = samplePitch, p > 0 { return midi - Int(p.rounded()) }
        return midi - (48 + tonic)
    }

    public static let noteNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    public static func noteName(_ midi: Int) -> String { "\(noteNames[((midi % 12) + 12) % 12])\(midi / 12 - 1)" }

    // MARK: - Papeles de cada pad

    public enum Role: String, CaseIterable, Sendable {
        case kick, snare, clap, rim, hatClosed, hatOpen, tomLow, tomHigh, crash, ride, perc

        public var title: String {
            switch self {
            case .kick: return "bombo"
            case .snare: return "caja"
            case .clap: return "palmas"
            case .rim: return "aro"
            case .hatClosed: return "charles cerrado"
            case .hatOpen: return "charles abierto"
            case .tomLow: return "tom grave"
            case .tomHigh: return "tom agudo"
            case .crash: return "crash"
            case .ride: return "ride"
            case .perc: return "percusión"
            }
        }

        /// Dónde está en un Drum Rack de Ableton por la nota General MIDI (pad 0 = nota 36).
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

    /// El pad que hace de `role` en un banco, por el nombre de sus pads; si ninguno lo dice,
    /// el sitio de General MIDI (el de los Drum Racks de Ableton).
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
        // Sin nombre que lo diga y con el sitio de GM vacío: el primer pad con sonido.
        if gm < names.count, !names[gm].isEmpty { return gm }
        return names.firstIndex { !$0.isEmpty } ?? gm
    }

    // Lecciones: `DrumLessons.swift` (modelo y catálogo) y `DrumFingering.swift` (dedos).
}
