import LoopGridRemote
import SwiftUI

// MARK: - Datos

/// Un nodo de la red (en PAISAJES, un paisaje).
public struct GraphNode: Identifiable, Equatable, Sendable {
    public var id: Int
    /// Orden de aparición (0 el primero): da el color, de azul a rojo.
    public var order: Int
    /// Texto corto para cuando el nodo se ve como un punto («12»).
    public var label: String
    /// El que suena (o está lanzado): lleva un aro verde.
    public var current: Bool

    public init(id: Int, order: Int, label: String, current: Bool = false) {
        self.id = id
        self.order = order
        self.label = label
        self.current = current
    }
}

/// Una arista sin sentido: entre `a` y `b`, con su nota 0-100. Llena si se vivió; a rayas si es posible.
public struct GraphEdge: Identifiable, Equatable, Sendable {
    public var a: Int
    public var b: Int
    public var score: Int
    public var solid: Bool
    public var id: String { "\(a)-\(b)" }

    public init(a: Int, b: Int, score: Int, solid: Bool) {
        self.a = a
        self.b = b
        self.score = score
        self.solid = solid
    }
}

/// Cómo se ve un nodo ahora mismo: lo recibe quien lo pinta.
public struct GraphNodeLook {
    /// Ancho en pantalla (el alto, en proporción): crece con el zoom.
    public var width: CGFloat
    public var color: Color
}

enum GraphColors {
    /// Color de orden (azul el primero, rojo el último): más vivo en oscuro, más hondo en claro.
    static func order(_ order: Int, of count: Int, dark: Bool) -> Color {
        let h = GraphLayout.spectrumHue(order: order, count: count)
        return dark ? Color(hue: h, saturation: 0.72, brightness: 0.97) : Color(hue: h, saturation: 0.92, brightness: 0.74)
    }

    static func score(_ score: Int, dark: Bool) -> Color {
        let h = RemoteLandscapes.hue(score)
        return dark ? Color(hue: h, saturation: 0.7, brightness: 0.88) : Color(hue: h, saturation: 0.85, brightness: 0.62)
    }
}

/// Lo ya calculado, para no repetirlo al volver a la página (solo se toca desde el hilo principal).
enum GraphLayoutCache {
    nonisolated(unsafe) static var map: [String: [Int: CGPoint]] = [:]
    static func put(_ key: String, _ value: [Int: CGPoint]) {
        if map.count > 20 { map.removeAll() }
        map[key] = value
    }
}

// MARK: - La vista

/// Red por fuerzas, como el grafo de Obsidian: zoom con dos dedos (o los botones), arrastre para
/// moverse, doble toque en el fondo para verlo todo. Tocar un nodo lo enfoca: solo él y sus vecinos
/// quedan encendidos, con la nota en cada línea; tocar el fondo lo suelta. Los nodos no se pisan
/// (la disposición los separa). De cerca, cada nodo es su miniatura; de lejos, un punto con su
/// número. Las líneas van en un `Canvas`; la disposición se calcula fuera del hilo principal.
public struct NetworkGraphView<Content: View, Menu: View>: View {
    let nodes: [GraphNode]
    let edges: [GraphEdge]
    /// Tamaño del nodo con zoom 1.
    let nodeSize: CGSize
    /// Total de nodos para el color de orden.
    let orderCount: Int
    let font: CGFloat
    @Binding var focus: Int?
    let content: (GraphNode, GraphNodeLook) -> Content
    /// Lo de mantener pulsado un nodo.
    let menu: (GraphNode) -> Menu
    /// Tocar un nodo: lo enfoca y, si hay, hace esto (en PAISAJES, lanzarlo).
    let onSelect: ((Int) -> Void)?
    /// Lo que dice el globo de ayuda de un nodo y de una línea (Mac).
    let nodeHelp: (GraphNode) -> LGHelpText?
    let edgeHelp: (GraphEdge) -> LGHelpText?

    @Environment(\.colorScheme) private var scheme
    @State private var world: [Int: CGPoint] = [:]
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var viewSize: CGSize = .zero
    @State private var fitted = false
    @State private var pinchStart: (scale: CGFloat, offset: CGSize)?
    @State private var panStart: CGSize?
    @State private var computing = false

    public init(nodes: [GraphNode], edges: [GraphEdge], nodeSize: CGSize, orderCount: Int? = nil, font: CGFloat,
                focus: Binding<Int?>, @ViewBuilder content: @escaping (GraphNode, GraphNodeLook) -> Content,
                @ViewBuilder menu: @escaping (GraphNode) -> Menu, onSelect: ((Int) -> Void)? = nil,
                nodeHelp: @escaping (GraphNode) -> LGHelpText? = { _ in nil }, edgeHelp: @escaping (GraphEdge) -> LGHelpText? = { _ in nil }) {
        self.nodes = nodes
        self.edges = edges
        self.nodeSize = nodeSize
        self.orderCount = orderCount ?? ((nodes.map(\.order).max() ?? 0) + 1)
        self.font = font
        _focus = focus
        self.content = content
        self.menu = menu
        self.onSelect = onSelect
        self.nodeHelp = nodeHelp
        self.edgeHelp = edgeHelp
    }

    private var dark: Bool { scheme == .dark }
    /// De lejos, los nodos son puntos.
    private var dots: Bool { nodeSize.width * scale < 60 }
    /// Diámetro del punto: cabe en el hueco del nodo (así tampoco se pisan), entre 8 y 30.
    private var dotSize: CGFloat { max(8, min(30, nodeSize.height * scale * 0.95)) }

    private var layoutKey: String {
        nodes.map { "\($0.id)" }.joined(separator: ",") + "|" + edges.map { "\($0.id)\($0.solid ? "v" : "")" }.joined(separator: ",")
            + "|\(Int(nodeSize.width))x\(Int(nodeSize.height))"
    }

    private var neighbours: Set<Int>? {
        guard let focus else { return nil }
        var s: Set<Int> = [focus]
        for e in edges where e.a == focus || e.b == focus { s.insert(e.a); s.insert(e.b) }
        return s
    }

    private func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + offset.width, y: p.y * scale + offset.height) }

    private var orderOf: [Int: Int] { Dictionary(nodes.map { ($0.id, $0.order) }, uniquingKeysWith: { a, _ in a }) }

    private func color(_ id: Int, _ order: [Int: Int]) -> Color {
        GraphColors.order(order[id] ?? 0, of: orderCount, dark: dark)
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                PadsColor.empty.opacity(0.35)
                Canvas { ctx, size in drawEdges(&ctx, size: size) }
                    .contentShape(Rectangle())
                    .gesture(tapGestures)
                    .lgHelpAt { p in
                        edge(at: p).flatMap(edgeHelp) ?? LGHelpText("El mapa. Arrastra para moverte, pellizca con dos dedos para acercarte y haz doble clic en el fondo para verlo todo.")
                    }
                nodeLayer(size: geo.size)
                if computing && world.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(Rectangle())
            // Arrastrar o pellizcar en cualquier sitio (también encima de un nodo) mueve la red.
            .simultaneousGesture(panGesture.simultaneously(with: zoomGesture))
            .clipped()
            .overlay(alignment: .bottomLeading) { legend.padding(8) }
            .overlay(alignment: .topTrailing) {
                // Debajo de los botones, sus teclas en el Mac (alejar, acercar, verlo todo).
                VStack(alignment: .trailing, spacing: 3) {
                    zoomButtons
                    HStack(spacing: 2) { LGKeyHint("scapes.zoomOut"); LGKeyHint("scapes.zoomIn"); LGKeyHint("scapes.all") }
                }
                .padding(8)
            }
            .onAppear { viewSize = geo.size }
            .onChange(of: geo.size) { _, s in
                viewSize = s
                if fitted { fit() }
            }
            .task(id: layoutKey) { await relayout() }
            .onChange(of: focus) { _, _ in withAnimation(.easeInOut(duration: 0.3)) { fit() } }
            // El teclado del Mac: acercar, alejar y verlo todo (`LGKeys.commands`).
            .onReceive(LGKeys.shared.commands) { c in
                let mid = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
                switch c {
                case "graph.zoomIn": withAnimation(.easeOut(duration: 0.2)) { zoom(by: 1.4, around: mid) }
                case "graph.zoomOut": withAnimation(.easeOut(duration: 0.2)) { zoom(by: 1 / 1.4, around: mid) }
                case "graph.all": if focus != nil { focus = nil } else { withAnimation(.easeOut(duration: 0.25)) { fit() } }
                default: break
                }
            }
        }
    }

    // MARK: - Disposición

    private func relayout() async {
        let key = layoutKey
        if let hit = GraphLayoutCache.map[key] {
            apply(hit)
            return
        }
        computing = true
        let ids = nodes.map(\.id)
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let springs = edges.compactMap { e -> GraphLayout.Spring? in
            guard let a = index[e.a], let b = index[e.b] else { return nil }
            return GraphLayout.Spring(a: a, b: b, weight: e.solid ? 2 : 1)
        }
        let w = Double(nodeSize.width), h = Double(nodeSize.height)
        let points = await Task.detached(priority: .userInitiated) {
            GraphLayout.force(count: ids.count, springs: springs, w: w, h: h)
        }.value
        guard !Task.isCancelled else { return }
        var out: [Int: CGPoint] = [:]
        for (i, id) in ids.enumerated() where i < points.count { out[id] = CGPoint(x: points[i].x, y: points[i].y) }
        GraphLayoutCache.put(key, out)
        computing = false
        apply(out)
    }

    private func apply(_ positions: [Int: CGPoint]) {
        world = positions
        if !fitted {
            fit()
            fitted = true
        }
    }

    /// Todo a la vista; con un foco, solo él y sus vecinos (de cerca, sin pasar de tamaño real).
    private func fit() {
        let ids = neighbours
        let pts = ids.map { $0.compactMap { world[$0] } } ?? Array(world.values)
        guard !pts.isEmpty, viewSize.width > 10, viewSize.height > 10 else { return }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let minX = xs.min()! - nodeSize.width * 0.6, maxX = xs.max()! + nodeSize.width * 0.6
        let minY = ys.min()! - nodeSize.height * 0.6, maxY = ys.max()! + nodeSize.height * 0.6
        let s = min(viewSize.width / max(1, maxX - minX), viewSize.height / max(1, maxY - minY))
        scale = max(0.03, min(ids == nil ? 1.6 : 1, s))
        // Con foco: ese paisaje en el centro del mapa (los vecinos alrededor, a la escala que quepan).
        let c = focus.flatMap { world[$0] } ?? CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        if focus != nil, let p = focus.flatMap({ world[$0] }) {
            let half = max(abs(p.x - minX), abs(maxX - p.x)) * 2, halfY = max(abs(p.y - minY), abs(maxY - p.y)) * 2
            scale = max(0.03, min(1, viewSize.width / max(1, half), viewSize.height / max(1, halfY)))
        }
        offset = CGSize(width: viewSize.width / 2 - c.x * scale, height: viewSize.height / 2 - c.y * scale)
    }

    private func zoom(by f: CGFloat, around anchor: CGPoint) {
        let s = max(0.03, min(3, scale * f))
        let k = s / scale
        offset = CGSize(width: anchor.x - (anchor.x - offset.width) * k, height: anchor.y - (anchor.y - offset.height) * k)
        scale = s
    }

    // MARK: - Gestos

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { v in
                if pinchStart != nil { return }
                let start = panStart ?? offset
                if panStart == nil { panStart = offset }
                offset = CGSize(width: start.width + v.translation.width, height: start.height + v.translation.height)
            }
            .onEnded { _ in panStart = nil }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let start = pinchStart ?? (scale, offset)
                if pinchStart == nil { pinchStart = (scale, offset) }
                let s = max(0.03, min(3, start.scale * v.magnification))
                let k = s / start.scale
                let a = v.startLocation
                offset = CGSize(width: a.x - (a.x - start.offset.width) * k, height: a.y - (a.y - start.offset.height) * k)
                scale = s
            }
            .onEnded { _ in
                pinchStart = nil
                panStart = nil
            }
    }

    private var tapGestures: some Gesture {
        TapGesture(count: 2).onEnded { if focus != nil { focus = nil } else { withAnimation(.easeOut(duration: 0.25)) { fit() } } }
            .exclusively(before: TapGesture().onEnded { if focus != nil { focus = nil } })
    }

    // MARK: - Líneas

    /// Radio que tapa el nodo en pantalla (para que la línea empiece en su borde).
    private var nodeRadius: CGFloat { dots ? dotSize / 2 + 1 : min(nodeSize.width, nodeSize.height) * scale * 0.5 }

    private func drawEdges(_ ctx: inout GraphicsContext, size: CGSize) {
        let view = CGRect(origin: .zero, size: size).insetBy(dx: -60, dy: -60)
        let near = neighbours
        let order = orderOf
        let lineScale = max(0.6, min(1.6, scale.squareRoot()))
        var labels: [(CGPoint, GraphEdge)] = []
        // Primero las apagadas, encima las del foco.
        let sorted = edges.sorted { e1, e2 in
            let i1 = focus.map { e1.a == $0 || e1.b == $0 } ?? false, i2 = focus.map { e2.a == $0 || e2.b == $0 } ?? false
            return i1 != i2 ? !i1 : e1.score < e2.score
        }
        for e in sorted {
            guard let wa = world[e.a], let wb = world[e.b] else { continue }
            let pa = screen(wa), pb = screen(wb)
            if !view.intersects(CGRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y), width: abs(pa.x - pb.x) + 1, height: abs(pa.y - pb.y) + 1)) { continue }
            let dx = pb.x - pa.x, dy = pb.y - pa.y
            let len = hypot(dx, dy)
            guard len > nodeRadius * 2.2 else { continue }
            let s = CGPoint(x: pa.x + dx / len * nodeRadius, y: pa.y + dy / len * nodeRadius)
            let t = CGPoint(x: pb.x - dx / len * nodeRadius, y: pb.y - dy / len * nodeRadius)
            let incident = focus.map { e.a == $0 || e.b == $0 } ?? false
            let dimmed = near != nil && !incident
            var path = Path()
            path.move(to: s)
            path.addLine(to: t)
            let width = (1 + CGFloat(max(0, e.score - 30)) / 70 * 4 + (e.solid ? 0.6 : 0)) * lineScale * (incident ? 1.4 : 1)
            var layer = ctx
            layer.opacity = dimmed ? 0.06 : incident ? 1 : e.solid ? 0.85 : 0.5
            layer.stroke(path, with: .linearGradient(Gradient(colors: [color(e.a, order), color(e.b, order)]), startPoint: s, endPoint: t),
                         style: StrokeStyle(lineWidth: width, lineCap: .round, dash: e.solid ? [] : [6 * lineScale, 5 * lineScale]))
            if incident || (near == nil && scale >= 0.7) { labels.append((CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2), e)) }
        }
        // Las notas encima.
        for (p, e) in labels {
            let text = "\(e.score)"
            let w = font * 0.62 * CGFloat(text.count) + 10, h = font * 1.25
            let r = CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
            let capsule = Path(roundedRect: r, cornerRadius: h / 2)
            ctx.fill(capsule, with: .color(dark ? Color(white: 0.13) : Color(white: 0.97)))
            ctx.stroke(capsule, with: .color(GraphColors.score(e.score, dark: dark)), lineWidth: 1.5)
            ctx.draw(Text(text).font(.lg(size: font - 2, weight: e.solid ? .bold : .medium).monospacedDigit())
                .foregroundColor(dark ? .white : .black), at: p)
        }
    }

    /// La línea que pasa por ese punto (o la nota que lleva encima), si se ve.
    private func edge(at p: CGPoint) -> GraphEdge? {
        var best: (GraphEdge, CGFloat)?
        for e in edges {
            if let focus, e.a != focus, e.b != focus { continue }
            guard let wa = world[e.a], let wb = world[e.b] else { continue }
            let a = screen(wa), b = screen(wb)
            let dx = b.x - a.x, dy = b.y - a.y, len2 = max(1, dx * dx + dy * dy)
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
            var d = hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
            if hypot(p.x - (a.x + b.x) / 2, p.y - (a.y + b.y) / 2) < font { d = 0 }
            if d <= 8, best.map({ d < $0.1 }) ?? true { best = (e, d) }
        }
        return best?.0
    }

    // MARK: - Nodos

    @ViewBuilder private func nodeLayer(size: CGSize) -> some View {
        let near = neighbours
        let order = orderOf
        let view = CGRect(origin: .zero, size: size).insetBy(dx: -nodeSize.width * scale, dy: -nodeSize.height * scale)
        let w = nodeSize.width * scale
        // Los del foco, encima.
        let list = near.map { n in nodes.filter { !n.contains($0.id) } + nodes.filter { n.contains($0.id) } } ?? nodes
        ForEach(list) { n in
            if let wp = world[n.id] {
                let p = screen(wp)
                if view.contains(p) {
                    let dimmed = near.map { !$0.contains(n.id) } ?? false
                    nodeView(n, GraphNodeLook(width: w, color: color(n.id, order)))
                        .opacity(dimmed ? 0.14 : 1)
                        .lgHelp(nodeHelp(n)?.text ?? "", more: nodeHelp(n)?.more)
                        .onTapGesture {
                            if let onSelect {
                                onSelect(n.id)
                                withAnimation(.easeOut(duration: 0.15)) { focus = n.id }
                            } else {
                                withAnimation(.easeOut(duration: 0.15)) { focus = focus == n.id ? nil : n.id }
                            }
                        }
                        .contextMenu { menu(n) }
                        .position(p)
                }
            }
        }
    }

    @ViewBuilder private func nodeView(_ n: GraphNode, _ look: GraphNodeLook) -> some View {
        let focused = focus == n.id
        if dots {
            let s = dotSize * (focused ? 1.25 : 1)
            ZStack {
                Circle().fill(look.color)
                Circle().stroke(n.current ? PadsColor.green : (dark ? Color.black : Color.white),
                                lineWidth: n.current ? 3 : focused ? 2.5 : 1)
                if s >= 18 {
                    Text(n.label).font(.lg(size: min(s * 0.42, font), weight: .bold).monospacedDigit())
                        .foregroundColor(.black).minimumScaleFactor(0.6).lineLimit(1)
                        .padding(.horizontal, 2)
                }
            }
            .frame(width: s, height: s)
            .overlay { if n.current { BlinkRing(circle: true) } }
            .contentShape(Circle().inset(by: -6))
        } else {
            content(n, look)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(look.color, lineWidth: focused ? 4 : 2.5).padding(-2.5))
                .overlay { if n.current { BlinkRing(circle: false).padding(-6) } }
        }
    }

    // MARK: - Leyenda y zoom

    private var legend: some View {
        HStack(spacing: 6) {
            Text("1.º").font(.lg(size: font - 3, weight: .semibold))
                .lgHelp("Azul: el primero que sonó.")
            LinearGradient(colors: (0..<7).map { GraphColors.order($0, of: 7, dark: dark) }, startPoint: .leading, endPoint: .trailing)
                .frame(width: 80, height: 8).clipShape(Capsule())
                .lgHelp("El color de cada marco dice cuándo salió: del azul, el primero, al rojo, el último.")
            Text("último").font(.lg(size: font - 3, weight: .semibold))
                .lgHelp("Rojo: el último que salió.")
            Text("· grosor = nota").font(.lg(size: font - 3, weight: .semibold))
                .lgHelp("Cuanto más gruesa es la línea, mejor suena el paso de un paisaje al otro.")
            Text("· llena = vivida").font(.lg(size: font - 3, weight: .semibold))
                .lgHelp("Línea llena: ya has pasado de uno a otro. Línea a rayas: aún no, pero encajarían.")
        }
        .foregroundColor(PadsColor.secondary)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(PadsColor.panel.opacity(0.92))
        .clipShape(Capsule())
    }

    private var zoomButtons: some View {
        HStack(spacing: 2) {
            ForEach([("minus.magnifyingglass", 1 / 1.4), ("plus.magnifyingglass", 1.4)], id: \.0) { icon, f in
                Button { withAnimation(.easeOut(duration: 0.2)) { zoom(by: f, around: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)) } } label: {
                    Image(systemName: icon).font(.lgIcon(size: font, weight: .semibold)).frame(width: font * 2.4, height: font * 2.2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp(f < 1 ? "Aleja el mapa." : "Acerca el mapa.")
            }
            Button { if focus != nil { focus = nil } else { withAnimation(.easeOut(duration: 0.25)) { fit() } } } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass").font(.lgIcon(size: font, weight: .semibold))
                    .frame(width: font * 2.4, height: font * 2.2).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lgHelp("Verlo todo (o doble toque en el fondo)")
        }
        .foregroundColor(PadsColor.text)
        .padding(2)
        .background(PadsColor.panel.opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}


/// Borde que parpadea: el paisaje que está sonando.
struct BlinkRing: View {
    let circle: Bool
    @State private var on = false

    var body: some View {
        Group {
            if circle {
                Circle().stroke(PadsColor.green, lineWidth: 4).padding(-4)
            } else {
                RoundedRectangle(cornerRadius: 10).stroke(PadsColor.green, lineWidth: 5)
            }
        }
        .opacity(on ? 1 : 0.1)
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { on = true } }
    }
}
