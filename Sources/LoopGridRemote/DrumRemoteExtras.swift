import Foundation

/// Trozos por ataques (v33): el clip armado en la parrilla, el que está troceado en los pads,
/// dónde empieza cada trozo y su forma de onda. Órdenes: `param("drums/arm/<pista>/<escena>")`
/// (1 arma, 0 desarma), `param("drums/slicearmed")` (lleva el armado a los pads) y
/// `param("drums/slice/<pista>/<escena>")` (1 por ataques, 2 en 16 partes iguales).
public struct RemoteSlices: Codable, Sendable, Equatable {
    /// [pista, escena] del clip armado.
    public var armed: [Int]?
    public var armedName: String?
    /// [pista, escena] del clip troceado ahora en los pads.
    public var source: [Int]?
    public var name: String?
    /// En partes iguales (pedido, o el clip no tiene ataques claros).
    public var even: Bool
    /// Por pad: tiempo del clip donde empieza su trozo (-1 = pad vacío).
    public var starts: [Double]
    /// Largo del clip, en tiempos.
    public var length: Double
    /// Por pad: forma de onda del trozo, 24 picos de 0 a 255 en base64 ("" = vacío).
    public var waves: [String]

    public init(armed: [Int]?, armedName: String?, source: [Int]?, name: String?, even: Bool, starts: [Double],
                length: Double, waves: [String]) {
        self.armed = armed
        self.armedName = armedName
        self.source = source
        self.name = name
        self.even = even
        self.starts = starts
        self.length = length
        self.waves = waves
    }

    public func waveBytes(_ pad: Int) -> [UInt8] {
        guard waves.indices.contains(pad), !waves[pad].isEmpty else { return [] }
        return Data(base64Encoded: waves[pad]).map(Array.init) ?? []
    }
}

/// Un golpe juzgado, para pintarlo en la lluvia.
public struct LessonMark: Codable, Sendable, Equatable {
    public enum Kind: Int, Codable, Sendable { case perfect = 0, early, late, missed, extra }
    /// Tiempo absoluto: el de la nota (acierto o sin tocar) o el del golpe (de más).
    public var beat: Double
    public var pad: Int
    public var kind: Kind
    /// Desfase del golpe en ms (negativo = pronto).
    public var ms: Int

    public init(beat: Double, pad: Int, kind: Kind, ms: Int = 0) {
        self.beat = beat
        self.pad = pad
        self.kind = kind
        self.ms = ms
    }
}

/// Mejor resultado de una lección en un día.
public struct LessonDay: Codable, Sendable, Equatable {
    public var lesson: Int
    /// "2026-11-14"
    public var day: String
    /// Mejor nota del intento (0...100), tras al menos dos vueltas.
    public var score: Int
    /// Tempo más alto con una vuelta al 90 % o más (0 = ninguna).
    public var bpm: Double
    /// Vueltas tocadas ese día.
    public var passes: Int

    public init(lesson: Int, day: String, score: Int, bpm: Double, passes: Int) {
        self.lesson = lesson
        self.day = day
        self.score = score
        self.bpm = bpm
        self.passes = passes
    }
}

/// Lo que acompaña a la lección: tempo (empieza lento y sube solo), lo juzgado para la lluvia y
/// el progreso por días. Órdenes: `param("drums/tempo")` (0 el de la sesión, 1 el de la lección)
/// y `param("drums/ramp")` (1 sube solo, 0 fijo).
public struct RemoteCoach: Codable, Sendable, Equatable {
    /// Tempo al que va ahora la lección.
    public var bpm: Double
    /// Tempo al que quiere llegar.
    public var target: Double
    /// Desde dónde sube (65 % del objetivo).
    public var floor: Double
    /// Primer tiempo (absoluto) que cuenta: la vuelta 0 empieza ahí.
    public var start: Double
    /// 0: el tempo de la sesión; 1: el de la lección.
    public var tempoMode: Int
    public var ramp: Bool
    /// Vueltas completas y nota de la última.
    public var passes: Int
    public var lastPass: Int?
    public var marks: [LessonMark]
    /// Últimos días con práctica (todas las lecciones).
    public var progress: [LessonDay]

    public init(bpm: Double, target: Double, floor: Double, start: Double, tempoMode: Int, ramp: Bool, passes: Int,
                lastPass: Int?, marks: [LessonMark], progress: [LessonDay]) {
        self.bpm = bpm
        self.target = target
        self.floor = floor
        self.start = start
        self.tempoMode = tempoMode
        self.ramp = ramp
        self.passes = passes
        self.lastPass = lastPass
        self.marks = marks
        self.progress = progress
    }
}

extension RemoteDrums {
    /// La lección en marcha, también la de reconstruir un clip troceado.
    public var currentLesson: DrumCatalog.Lesson? {
        if lesson == DrumCatalog.sliceLessonID, let s = slices {
            return DrumCatalog.sliceLesson(starts: s.starts, length: s.length, name: s.name ?? "clip", bpm: coach?.target ?? 120)
        }
        return DrumCatalog.lesson(lesson)
    }
}
