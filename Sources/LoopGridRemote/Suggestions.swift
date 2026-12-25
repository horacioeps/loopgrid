import Foundation

/// «¿Y ahora?»: dos o tres caminos para seguir con lo que suena, calculados por quien suena
/// (el Mac en modo Mando, el iPad en Autónomo). Van en `RemoteState.suggestions`; un toque
/// aplica uno con `param("suggest/apply", id)` y `param("suggest/more", 1)` pide otros.
public struct RemoteSuggestions: Codable, Sendable, Equatable {
    public struct Card: Codable, Sendable, Equatable, Identifiable {
        public var id: Int
        /// "arranca", "entra", "cambia", "trae" o "quita".
        public var kind: String
        public var title: String
        /// Por qué, en una frase: qué falta o qué sobra en lo que suena.
        public var reason: String
        public var track: Int
        /// El resto del porqué, en trozos cortos: energía, densidad, tonalidad, cuánto lleva
        /// sin cambiar, parecido con lo que suena, estrellas. Sin valor: un Mac de antes.
        public var detail: [String]?

        public init(id: Int, kind: String, title: String, reason: String, track: Int, detail: [String]? = nil) {
            self.id = id
            self.kind = kind
            self.title = title
            self.reason = reason
            self.track = track
            self.detail = detail
        }
    }

    public var cards: [Card]
    /// De dónde salen los samples nuevos: «1.858 samples», «indexando 120/400»…
    public var note: String

    public init(cards: [Card], note: String) {
        self.cards = cards
        self.note = note
    }

    public static func apply(_ id: Int) -> RemoteCommand { .param(target: "suggest/apply", value: Double(id)) }
    public static var more: RemoteCommand { .param(target: "suggest/more", value: 1) }

    /// Icono (SF Symbols) de cada tipo de camino.
    public static func symbol(_ kind: String) -> String {
        switch kind {
        case "arranca": return "play.circle"
        case "entra": return "plus.circle"
        case "cambia": return "arrow.triangle.2.circlepath"
        case "trae": return "square.and.arrow.down"
        case "quita": return "minus.circle"
        default: return "lightbulb"
        }
    }
}
