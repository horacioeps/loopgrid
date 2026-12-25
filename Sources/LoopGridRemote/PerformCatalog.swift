import Foundation

/// Lo que hace un pad mantenido con STUTTER encendido. Los números son los de `PerformMode`
/// en el núcleo; los nombres los usan el iPad y el Mac.
public enum PerformCatalog {
    public struct Entry: Sendable, Identifiable {
        public let id: Int
        public let title: String
        /// Lo que pone el botón de la barra (corto, en mayúsculas).
        public let button: String
        /// Repetir y tiempo, o reordenar.
        public let reorder: Bool
    }

    public static let all: [Entry] = [
        .init(id: 0, title: "Stutter (repetir el trozo)", button: "STUTTER", reorder: false),
        .init(id: 1, title: "Reverse (hacia atrás)", button: "REVERSE", reorder: false),
        .init(id: 2, title: "Tape stop (frenar)", button: "TAPE STOP", reorder: false),
        .init(id: 3, title: "Half-time (mitad de velocidad)", button: "HALF", reorder: false),
        .init(id: 4, title: "Gate (cortar a ritmo)", button: "GATE", reorder: false),
        .init(id: 5, title: "Al revés (último trozo primero)", button: "REORD ←", reorder: true),
        .init(id: 6, title: "Aleatorio (nuevo cada compás)", button: "REORD ?", reorder: true),
        .init(id: 7, title: "Patrón 1-1-3-4", button: "REORD 1134", reorder: true),
        .init(id: 8, title: "Cada trozo al revés", button: "REORD ⇄", reorder: true),
    ]

    public static func entry(_ id: Int) -> Entry { all.first { $0.id == id } ?? all[0] }
}
