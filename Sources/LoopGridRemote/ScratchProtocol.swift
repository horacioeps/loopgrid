import Foundation

/// Superficie de SCRATCH: el clip elegido, para pintarlo (`RemoteState.scratch`).
public struct RemoteScratch: Codable, Sendable, Equatable {
    public var track: Int
    public var scene: Int
    public var name: String
    /// Forma de onda fina: `ScratchWave.points` picos de 0 a 255, en base64.
    public var wave: String
    /// Largo en tiempos (0 en un golpe suelto) y en segundos al tempo de ahora.
    public var beats: Double
    public var seconds: Double
    /// El clip suena en su pista (el cabezal avanza solo cuando no hay dedo).
    public var playing: Bool

    public init(track: Int, scene: Int, name: String, wave: String, beats: Double, seconds: Double, playing: Bool) {
        self.track = track
        self.scene = scene
        self.name = name
        self.wave = wave
        self.beats = beats
        self.seconds = seconds
        self.playing = playing
    }

    public var waveBytes: [UInt8] { Data(base64Encoded: wave).map(Array.init) ?? [] }
}

public enum ScratchWave {
    /// Picos de la forma de onda fina: con 1 compás en pantalla y un clip de 8, 64 por compás.
    public static let points = 2048
}

/// Órdenes de la superficie de SCRATCH.
///
/// El dedo no manda posiciones absolutas, sino cuánto ha movido el disco desde que lo tocó
/// (`d`, en fracciones del clip, positivo = hacia delante): así, al tocar, el disco se queda
/// donde estaba y no salta. Cada muestra lleva la hora del aparato que la manda (`t`, segundos
/// de su reloj): el motor la reproduce con un retraso fijo (`delay`) y une los puntos con rectas,
/// de modo que lo que llega a trompicones por la red suena con el ritmo del dedo.
public enum ScratchCommand: Codable, Sendable, Equatable {
    /// Elegir el clip (abre la superficie; aún no cambia lo que suena).
    case arm(track: Int, scene: Int)
    /// Dedo en el disco: se para en ~12 ms. `fader` 0...1 (el corte del eje Y).
    case grab(t: Double, fader: Double, delay: Double)
    case move(t: Double, d: Double, fader: Double)
    /// Al soltar, vuelve con un fundido a lo que suena debajo, que siguió a tempo.
    case release(t: Double)
    /// El corte sin dedo en el disco (botón CORTE con la otra mano): al momento.
    case fader(Double)
    case disarm
}
