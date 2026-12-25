import LoopGridRemote
import SwiftUI

/// Vista de red sencilla para un `ClipGraph`: los clips de la columna en el círculo de dentro,
/// los candidatos de la librería fuera (los del VPS con borde a rayas), flechas con la nota de
/// cada transición. Tocar un nodo: `onTap`; mantenerlo: `onHold`; tocar la nota de una flecha:
/// su porqué abajo.
public struct ClipGraphView: View {
    let graph: ClipGraph
    let hue: Double
    let playingID: String?
    let onTap: (ClipGraph.Node) -> Void
    let onHold: (ClipGraph.Node) -> Void
    @State private var selectedEdge: String?
    @State private var selectedNode: String?
    @State private var minScore = 0

    public init(graph: ClipGraph, hue: Double, playingID: String? = nil, onTap: @escaping (ClipGraph.Node) -> Void,
                onHold: @escaping (ClipGraph.Node) -> Void) {
        self.graph = graph
        self.hue = hue
        self.playingID = playingID
        self.onTap = onTap
        self.onHold = onHold
    }

    static let ink = Color.lg(light: Color(white: 0.1), dark: Color(white: 0.92))
    static let dim = Color.lg(light: Color(white: 0.45), dark: Color(white: 0.55))
    static let panel = Color.lgShade(0.13)
    static let good = Color(red: 0.38, green: 0.80, blue: 0.43)
    static let mid = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let bad = Color(red: 0.95, green: 0.40, blue: 0.35)

    static func scoreColor(_ s: Int) -> Color { s >= 75 ? good : s >= 55 ? mid : bad }

    /// Posición de cada nodo (0...1): columna dentro, librería fuera, ordenados.
    func layout(_ size: CGSize) -> [String: CGPoint] {
        var out: [String: CGPoint] = [:]
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = min(size.width, size.height) / 2
        let inner = graph.nodes.filter { $0.group == .column }.sorted { ($0.scene ?? 0) < ($1.scene ?? 0) }
        let outer = graph.nodes.filter { $0.group != .column }.sorted { ($0.fit ?? 0) > ($1.fit ?? 0) }
        for (i, n) in inner.enumerated() {
            let a = -Double.pi / 2 + 2 * Double.pi * Double(i) / Double(max(1, inner.count))
            let rr = inner.count == 1 ? 0 : r * 0.36
            out[n.id] = CGPoint(x: c.x + rr * CGFloat(cos(a)), y: c.y + rr * CGFloat(sin(a)))
        }
        for (i, n) in outer.enumerated() {
            // Desfasados medio paso respecto a los de dentro, para que las flechas no se tapen.
            let a = -Double.pi / 2 + 2 * Double.pi * (Double(i) + 0.5) / Double(max(1, outer.count))
            out[n.id] = CGPoint(x: c.x + r * 0.82 * CGFloat(cos(a)), y: c.y + r * 0.82 * CGFloat(sin(a)))
        }
        return out
    }

    var visibleEdges: [ClipGraph.Edge] {
        graph.edges.filter { e in
            e.score >= minScore && (selectedNode == nil || e.a == selectedNode || e.b == selectedNode)
        }
    }

    public var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let pos = layout(geo.size)
                ZStack {
                    Canvas { ctx, _ in
                        for e in visibleEdges {
                            guard let a = pos[e.a], let b = pos[e.b] else { continue }
                            let sel = e.id == selectedEdge
                            var p = Path()
                            p.move(to: a)
                            p.addLine(to: b)
                            let w = 1 + CGFloat(max(0, e.score - 40)) / 15
                            ctx.stroke(p, with: .color(Self.scoreColor(e.score).opacity(sel ? 1 : 0.55)), lineWidth: sel ? w + 2 : w)
                            // Punta de flecha a 30 pt del destino (hacia donde sube la energía).
                            let dx = b.x - a.x, dy = b.y - a.y, len = max(1, (dx * dx + dy * dy).squareRoot())
                            let ux = dx / len, uy = dy / len
                            let tip = CGPoint(x: b.x - ux * 30, y: b.y - uy * 30)
                            var head = Path()
                            head.move(to: tip)
                            head.addLine(to: CGPoint(x: tip.x - ux * 10 - uy * 6, y: tip.y - uy * 10 + ux * 6))
                            head.addLine(to: CGPoint(x: tip.x - ux * 10 + uy * 6, y: tip.y - uy * 10 - ux * 6))
                            head.closeSubpath()
                            ctx.fill(head, with: .color(Self.scoreColor(e.score).opacity(sel ? 1 : 0.7)))
                        }
                    }
                    ForEach(visibleEdges) { e in
                        if let a = pos[e.a], let b = pos[e.b] {
                            Button { selectedEdge = selectedEdge == e.id ? nil : e.id } label: {
                                Text("\(e.score)").font(.lg(size: 11, weight: .bold).monospacedDigit())
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Capsule().fill(Self.scoreColor(e.score).opacity(e.id == selectedEdge ? 1 : 0.85)))
                                    .foregroundColor(.black)
                            }
                            .buttonStyle(.plain)
                            .position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                        }
                    }
                    ForEach(graph.nodes) { n in
                        if let p = pos[n.id] { nodeView(n).position(p) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { selectedNode = nil; selectedEdge = nil }
            }
            footer
        }
    }

    @ViewBuilder func nodeView(_ n: ClipGraph.Node) -> some View {
        let isPlaying = n.id == playingID
        let fill: Color = n.group == .column ? .lgHue(hue, saturation: 0.55, brightness: n.playing ? 0.75 : 0.5)
            : Self.panel
        VStack(spacing: 2) {
            ZStack {
                Circle().fill(fill)
                if n.group == .remote {
                    Circle().strokeBorder(Self.dim, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                } else {
                    Circle().strokeBorder(n.id == selectedNode ? Self.ink : .lgHue(hue, saturation: 0.5, brightness: 0.7),
                                          lineWidth: n.id == selectedNode ? 3 : 1.5)
                }
                if isPlaying { Circle().strokeBorder(Self.good, lineWidth: 4) }
                Text(n.group == .column ? "\((n.scene ?? 0) + 1)" : n.group == .remote ? "VPS" : "\(n.fit ?? 0)")
                    .font(.lg(size: n.group == .remote ? 10 : 14, weight: .bold).monospacedDigit())
                    .foregroundColor(Self.ink)
            }
            .frame(width: 44, height: 44)
            Text(n.label).font(.lg(size: 10)).lgFit().frame(maxWidth: 110).foregroundColor(Self.ink)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            selectedNode = n.id
            selectedEdge = nil
            onTap(n)
        }
        .onLongPressGesture(minimumDuration: 0.5) { onHold(n) }
    }

    @ViewBuilder var footer: some View {
        let label = Dictionary(graph.nodes.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Solo notas ≥ \(minScore)").font(.lg(size: 12)).foregroundColor(Self.dim)
                Slider(value: Binding(get: { Double(minScore) }, set: { minScore = Int($0) }), in: 0...90, step: 5)
                    .frame(maxWidth: 220)
                Spacer()
                Text("Tocar: escuchar · Mantener: poner en la columna").font(.lg(size: 12)).foregroundColor(Self.dim)
            }
            if let id = selectedEdge, let e = graph.edges.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(label[e.a] ?? "?") → \(label[e.b] ?? "?")  ·  \(e.score)/100")
                        .font(.lg(size: 13, weight: .semibold)).lgFit()
                    Text(e.reason).font(.lg(size: 12))
                    HStack(spacing: 10) {
                        ForEach(Array(zip(graph.parts, e.parts)), id: \.0) { name, v in
                            Text("\(name) \(v)").font(.lg(size: 11).monospacedDigit()).foregroundColor(Self.dim)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Self.panel))
            } else if let id = selectedNode, let n = graph.node(id) {
                Text("\(n.label) — \(n.detail)").font(.lg(size: 12)).lineLimit(2)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Self.panel))
            }
        }
        .foregroundColor(Self.ink)
    }
}
