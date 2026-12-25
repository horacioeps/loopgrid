import Foundation

/// AUTO (LoopGrid toca solo) visto desde el iPad: va en `RemoteState.auto`. Las órdenes van por
/// `param("auto/…")`: on (1/0), nudge (+1/-1), hold, change, drop, break y rate (1-5 estrellas).
public struct RemoteAuto: Codable, Sendable, Equatable {
    public var on: Bool
    /// "intro" | "build" | "peak" | "breakdown" | "outro" (`Improviser.Section`).
    public var section: String
    /// 0...1
    public var intensity: Double
    /// Lo que se ha empujado con + y − (-0,5...0,5).
    public var bias: Double
    /// Semicorchea (la de `RemoteMeters.sixteenth`) en que empezó la frase: el compás dentro de la
    /// frase sale de los medidores, sin mandar el estado entero en cada compás.
    public var phraseStart: Int
    public var barsPerPhrase: Int
    /// La próxima frase repite lo que suena.
    public var hold: Bool
    /// Estrellas puestas a la frase que suena (0 = ninguna).
    public var stars: Int
    /// Pistas que quien toca ha tocado a mano: AUTO las respeta hasta el final de la frase.
    public var manual: [Bool]
    /// Aviso corto ("no hay loops listos").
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

    /// Nombre de la sección para la pantalla.
    public static func sectionName(_ raw: String) -> String {
        ["intro": "intro", "build": "subida", "peak": "pico", "breakdown": "break", "outro": "final"][raw] ?? raw
    }

    /// Compás dentro de la frase (1...barsPerPhrase) a partir de la semicorchea de los medidores.
    public func bar(atSixteenth s: Int) -> Int {
        max(1, min(barsPerPhrase, (s - phraseStart) / 16 + 1))
    }
}
