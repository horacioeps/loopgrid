import Foundation

/// A generic net of clips: nodes and edges with score and reason. Used by the per-column map
/// (`ColumnMap` in the core) and drawn by `ClipGraphView` (LoopGridPadsUI). It is kept apart from
/// LANDSCAPES so that any net view can draw it: it only
/// needs to read `nodes` and `edges`. It is Codable in case one day it travels from the Mac to the iPad.
public struct ClipGraph: Codable, Sendable, Equatable {
    public struct Node: Codable, Sendable, Equatable, Identifiable {
        public enum Group: String, Codable, Sendable {
            /// It's in the column (`scene` says which cell).
            case column
            /// In this device's library, outside the column.
            case library
            /// In another library (the VPS): must be downloaded before placing it.
            case remote
        }

        /// The clip's path (or the hub key): the node's identity.
        public var id: String
        public var label: String
        public var group: Group
        public var scene: Int?
        /// Playing now.
        public var playing: Bool
        /// Energy 0-10 (density and level), for placing or colouring.
        public var level: Double
        /// «Bajo · 107 BPM · Cm»
        public var detail: String
        /// How well it goes with the column, 0-100 (candidates); nil for those in the column.
        public var fit: Int?
        /// Waveform (48 values 0-255), if available.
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

    /// Transition between two clips, with its precomputed score. Directed: from `a` to `b`.
    public struct Edge: Codable, Sendable, Equatable, Identifiable {
        public var a: String
        public var b: String
        /// 0-100
        public var score: Int
        /// The reason in one sentence.
        public var reason: String
        /// Score of each part (see the graph's `parts`), 0-100.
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
    /// Name of each part of the score, in the order of `Edge.parts`.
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
