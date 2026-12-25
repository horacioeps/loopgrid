import Foundation

/// Una red genérica de clips: nodos y aristas con nota y porqué. La usa el mapa por columna
/// (`ColumnMap` en el núcleo) y la dibuja `ClipGraphView` (LoopGridPadsUI). Va aparte de
/// PAISAJES para que cualquier vista de red la pueda pintar: solo
/// hace falta leer `nodes` y `edges`. Es Codable por si un día viaja del Mac al iPad.
public struct ClipGraph: Codable, Sendable, Equatable {
    public struct Node: Codable, Sendable, Equatable, Identifiable {
        public enum Group: String, Codable, Sendable {
            /// Está en la columna (`scene` dice en qué casilla).
            case column
            /// En la librería de este aparato, fuera de la columna.
            case library
            /// En otra librería (el VPS): hay que bajarlo antes de ponerlo.
            case remote
        }

        /// La ruta del clip (o la clave del hub): identidad del nodo.
        public var id: String
        public var label: String
        public var group: Group
        public var scene: Int?
        /// Sonando ahora.
        public var playing: Bool
        /// Energía 0-10 (densidad y nivel), para colocar o colorear.
        public var level: Double
        /// «Bajo · 107 BPM · Cm»
        public var detail: String
        /// Lo bien que va con la columna, 0-100 (los candidatos); nil en los de la columna.
        public var fit: Int?
        /// Forma de onda (48 valores 0-255), si se tiene.
        public var wave: [UInt8]?

        public init(id: String, label: String, group: Group, scene: Int? = nil, playing: Bool = false, level: Double,
                    detail: String, fit: Int? = nil, wave: [UInt8]? = nil) {
            self.id = id
            self.label = label
            self.group = group
            self.scene = scene
            self.playing = playing
            self.level = level
            self.detail = detail
            self.fit = fit
            self.wave = wave
        }
    }

    /// Transición entre dos clips, con su nota pre-calculada. Dirigida: de `a` a `b`.
    public struct Edge: Codable, Sendable, Equatable, Identifiable {
        public var a: String
        public var b: String
        /// 0-100
        public var score: Int
        /// El porqué en una frase.
        public var reason: String
        /// Nota de cada parte (ver `parts` del grafo), 0-100.
        public var parts: [Int]

        public init(a: String, b: String, score: Int, reason: String, parts: [Int]) {
            self.a = a
            self.b = b
            self.score = score
            self.reason = reason
            self.parts = parts
        }

        public var id: String { "\(a)>\(b)" }
    }

    public var title: String
    public var nodes: [Node]
    public var edges: [Edge]
    /// Nombre de cada parte de la nota, en el orden de `Edge.parts`.
    public var parts: [String]

    public init(title: String, nodes: [Node], edges: [Edge], parts: [String]) {
        self.title = title
        self.nodes = nodes
        self.edges = edges
        self.parts = parts
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }
    public func edges(of id: String) -> [Edge] { edges.filter { $0.a == id || $0.b == id } }
}
