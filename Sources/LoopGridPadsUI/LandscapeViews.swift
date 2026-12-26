import LoopGridRemote
import SwiftUI

/// PAISAJES: lo que ha sonado, en miniaturas. Tres vistas: «Siguientes» (el paisaje de ahora en
/// el centro y sus mejores siguientes alrededor; tocar uno lo lanza y pasa al centro), «Lineal»
/// (todos, en el orden en que salieron) y «Red» (todos en una red por fuerzas, como Obsidian, con
/// las 3 mejores transiciones de cada uno; tocar uno lo lanza y deja solo él y sus vecinos; con
/// MORPHING encendido, va hasta él con fundido cruzado y sale el crossfader). Mantener pulsado un paisaje: TRAVESÍA hasta él, estrella
/// u olvidarlo. La misma vista en el Mac y el iPad; habla solo el protocolo (`RemoteLandscapes`, y
/// la forma de onda de cada casilla de `RemoteState.slots`).
/// Lo que es de la pantalla de PAISAJES y no de la sesión: la vista, los filtros, el foco de la
/// Red, el panel de TRAVESÍA, el rastro de «Siguientes» y el paisaje marcado con el teclado. El Mac
/// tiene uno suyo (`AppModel.scapesUI`) para manejarlo con el teclado; el iPad, el de la página.
public final class LandscapesUI: ObservableObject {
    @Published public var mode: LandscapesPage.Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "scapesMode") }
    }
    @Published public var onlyBest = false
    /// En «Lineal»: la transición abierta (su porqué).
    @Published public var selected: String?
    @Published public var showTravel = false
    /// En la Red: el paisaje tocado (solo él y sus vecinos encendidos).
    @Published public var focus: Int?
    /// En la Red: tocar un paisaje va hasta él con fundido cruzado (MORPHING) en vez de lanzarlo.
    @Published public var morphing = UserDefaults.standard.bool(forKey: "scapesMorph") {
        didSet { UserDefaults.standard.set(morphing, forKey: "scapesMorph") }
    }
    /// «Siguientes»: los últimos por los que se pasó (del más antiguo al más reciente).
    @Published public var trail: [Int] = []
    /// Con el teclado: el paisaje marcado (↑ ↓), sobre el que actúan lanzar, estrella, TRAVESÍA y olvidar.
    @Published public var marked: Int?

    public init(mode: LandscapesPage.Mode? = nil) {
        // Lo guardado de antes que ya no existe («circle», «timeEnergy»…) vuelve a «Siguientes».
        self.mode = mode ?? LandscapesPage.Mode(rawValue: UserDefaults.standard.string(forKey: "scapesMode") ?? "") ?? .next
    }

    /// Los paisajes de la vista, en orden (para marcar con ↑ ↓): el del centro y sus siguientes,
    /// la lista (con «Solo los mejores») o todos los de la Red.
    public func visible(_ all: RemoteLandscapes) -> [Int] {
        switch mode {
        case .next:
            guard let c = all.center else { return [] }
            return [c] + all.nexts(from: c).map(\.scape)
        case .linear: return (onlyBest ? all.scapes.filter(\.isBest) : all.scapes).map(\.id)
        case .network: return all.scapes.map(\.id)
        }
    }

    /// «Ir hasta aquí con TRAVESÍA»: desde el de ahora hasta `id`, y se abre el panel.
    public func travel(to id: Int, all: RemoteLandscapes, send: (RemoteCommand) -> Void) {
        if let cur = all.center, cur != id { send(RemoteTravel.from(cur)) }
        send(RemoteTravel.to(id))
        showTravel = true
    }
}

public struct LandscapesPage: View {
    public enum Mode: String, CaseIterable, Sendable {
        case next, linear, network
        var title: String {
            switch self {
            case .next: return "Siguientes"
            case .linear: return "Lineal"
            case .network: return "Red"
            }
        }
    }

    public struct Metrics: Sendable {
        var thumb: CGFloat
        var font: CGFloat
        public static let mac = Metrics(thumb: 104, font: 12)
        public static let pad = Metrics(thumb: 118, font: 14)
    }

    let scapes: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let metrics: Metrics
    let send: (RemoteCommand) -> Void
    let external: LandscapesUI?
    @StateObject private var own: LandscapesUI

    /// `ui`: el estado de la pantalla, si es de fuera (el Mac, para el teclado). Sin él, uno propio.
    public init(scapes: RemoteLandscapes, slots: [[RemoteState.Slot]], trackNames: [String], metrics: Metrics,
                ui: LandscapesUI? = nil, send: @escaping (RemoteCommand) -> Void) {
        self.scapes = scapes
        self.slots = slots
        self.trackNames = trackNames
        self.metrics = metrics
        self.send = send
        external = ui
        let own = LandscapesUI()
        own.showTravel = scapes.travel?.playing == true && scapes.travel?.morph != true
        _own = StateObject(wrappedValue: own)
    }

    public var body: some View {
        LandscapesPageBody(scapes: scapes, slots: slots, trackNames: trackNames, metrics: metrics, send: send, ui: external ?? own)
    }
}

struct LandscapesPageBody: View {
    typealias Mode = LandscapesPage.Mode
    let scapes: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let metrics: LandscapesPage.Metrics
    let send: (RemoteCommand) -> Void
    @ObservedObject var ui: LandscapesUI
    @ObservedObject private var keys = LGKeys.shared
    @Environment(\.lgOpenClips) private var openClips

    private var mode: Mode { ui.mode }
    private var morphing: Bool { ui.morphing }
    private var shown: [RemoteLandscapes.Scape] { ui.onlyBest ? scapes.scapes.filter(\.isBest) : scapes.scapes }

    private func travel(to id: Int) { ui.travel(to: id, all: scapes, send: send) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if scapes.scapes.isEmpty {
                Text("Todavía no hay paisajes. Las canciones los traen ya hechos en cuanto cargan sus clips; en una sesión nueva se guardan solos cuando lo que suena se mantiene \(4) compases, al aplicar una sugerencia de «¿Y ahora?» y al poner estrellas en AUTO.")
                    .font(.lg(size: metrics.font)).foregroundColor(PadsColor.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .multilineTextAlignment(.center)
            } else if mode == .next {
                LandscapeNextView(all: scapes, slots: slots, trackNames: trackNames, metrics: metrics, ui: ui, send: send, travel: travel(to:))
            } else if mode == .network {
                LandscapeGraph(all: scapes, slots: slots, trackNames: trackNames, metrics: metrics, focus: $ui.focus,
                               morphing: morphing && scapes.canMorph == true, marked: ui.marked, send: send, travel: travel(to:))
            } else {
                LandscapeLinear(list: shown, all: scapes, slots: slots, trackNames: trackNames, metrics: metrics,
                                selected: $ui.selected, marked: ui.marked, send: send, travel: travel(to:))
            }
            // MORPHING (o una travesía con «Crossfade»): el crossfader mientras dura.
            if let t = scapes.travel, t.playing, t.fader != nil {
                MorphFader(travel: t, all: scapes, font: metrics.font, send: send).lgManual("morphing")
            }
            if ui.showTravel && !scapes.scapes.isEmpty {
                TravelPanel(all: scapes, slots: slots, trackNames: trackNames, font: metrics.font, send: send) { ui.showTravel = false }.lgManual("travesia")
            }
            keysLegend
            footer
        }
        .foregroundColor(PadsColor.text)
    }

    /// Con el teclado (Mac): qué se hace con el paisaje marcado.
    @ViewBuilder private var keysLegend: some View {
        if keys.show, keys.label("scapes.launch") != nil, !scapes.scapes.isEmpty {
            HStack(spacing: 5) {
                let who = ui.marked.flatMap { scapes.scape($0) }.map { "#\($0.number)" } ?? "ninguno"
                Text("Marcado: \(who)").font(.lg(size: metrics.font - 1, weight: .semibold))
                LGKeyHint("scapes.mark-")
                LGKeyHint("scapes.mark+")
                Text("marcar").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.launch").padding(.leading, 6)
                Text(morphing && mode == .network && scapes.canMorph == true ? "ir con morphing" : "lanzar")
                    .font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.star").padding(.leading, 6)
                Text("estrella").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.travel").padding(.leading, 6)
                Text("TRAVESÍA hasta él").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("travel.panel").padding(.leading, 6)
                Text("panel de TRAVESÍA").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.forget").padding(.leading, 6)
                Text("olvidar").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                if mode == .linear {
                    LGKeyHint("scapes.why").padding(.leading, 6)
                    Text("el porqué del paso hasta él").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("PAISAJES").font(.lg(size: metrics.font + 2, weight: .bold))
                .lgHelp("Un paisaje es una foto de lo que suena: qué clip hay en cada pista. Cada canción trae unos cuantos preparados, y se guardan más cuando algo suena igual 4 compases.")
            Text("\(scapes.scapes.count) paisaje\(scapes.scapes.count == 1 ? "" : "s")")
                .font(.lg(size: metrics.font)).foregroundColor(PadsColor.secondary)
                .lineLimit(1)
                .lgHelp("Cuántos paisajes hay guardados de esta canción. Las otras canciones tienen los suyos.")
            // Te gusta lo que suena: a la parrilla con esos clips sonando.
            if let openClips, let cur = scapes.current {
                Button { openClips(cur) } label: {
                    Label("A CLIPS con este", systemImage: "square.grid.3x3.fill")
                        .font(.lg(size: metrics.font, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(PadsColor.green.opacity(0.85)).foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .lgHelp("Lleva este paisaje a la parrilla, con sus clips sonando, para seguir desde ahí.")
            }
            Spacer(minLength: 0)
            if mode == .network && scapes.canMorph == true {
                Button { ui.morphing.toggle() } label: {
                    Label("Morphing", systemImage: morphing ? "checkmark.circle.fill" : "slider.horizontal.below.rectangle")
                        .font(.system(size: metrics.font, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(morphing ? PadsColor.green.opacity(0.85) : PadsColor.panel)
                        .foregroundColor(morphing ? .black : PadsColor.text)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .lgKey("scapes.morph", .bottomTrailing, below: true)
                .lgHelp("Encendido, tocar un paisaje va hasta él con fundido cruzado: de 1 compás si se parece a lo que suena; si no, por una travesía de intermedios. Sale un crossfader para llevarlo a mano.")
            }
            if mode == .linear {
                Button { ui.onlyBest.toggle() } label: {
                    Label("Solo los mejores", systemImage: ui.onlyBest ? "star.fill" : "star")
                        .font(.lg(size: metrics.font, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(ui.onlyBest ? PadsColor.amber : PadsColor.panel)
                        .foregroundColor(ui.onlyBest ? .black : PadsColor.text)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .lgKey("scapes.best", .bottomTrailing, below: true)
                .lgHelp("Solo los paisajes con estrella a mano o con 4★ o más en AUTO")
            }
            HStack(spacing: 2) {
                ForEach(Mode.allCases, id: \.self) { m in
                    Button {
                        ui.mode = m
                        ui.focus = nil
                    } label: {
                        Text(m.title).font(.lg(size: metrics.font + 1, weight: m == mode ? .semibold : .regular))
                            .lineLimit(1)
                            .padding(.horizontal, metrics.font)
                            .frame(height: metrics.font * 2.5)
                            .background(m == mode ? Color.lgShade(0.3) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .lgHelp(m == .next ? "El paisaje de ahora y los que mejor le siguen." : m == .linear ? "Todos los paisajes en fila, en el orden en que se guardaron." : "Todos los paisajes en un mapa, unidos por las mejores transiciones.")
                }
            }
            .fixedSize()
            .padding(2)
            .background(PadsColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .lgKey("scapes.view", .bottomTrailing, suffix: " vista", below: true)
        }
    }

    @ViewBuilder private var footer: some View {
        if mode == .linear, let id = ui.selected, let link = scapes.links.first(where: { $0.id == id }) {
            LandscapeLinkDetail(link: link, font: metrics.font) { ui.selected = nil }
        } else if !scapes.scapes.isEmpty {
            Text(footerText)
                .font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footerText: String {
        switch mode {
        case .linear:
            return "Toca un paisaje para lanzarlo (cuantizado, como una escena). La nota entre dos paisajes es la de pasar del uno al otro: tócala para ver por qué. Mantén pulsado un paisaje para ir hasta él con TRAVESÍA."
        case .next:
            return "Toca uno de la derecha para lanzarlo: pasa al centro y salen sus siguientes. La nota (0-100) dice lo bien que encaja. Mantén pulsado un paisaje para ir hasta él con TRAVESÍA, ver el porqué entero, ponerle estrella u olvidarlo."
        case .network:
            if morphing && scapes.canMorph == true {
                return "MORPHING: toca un paisaje para ir hasta él con fundido cruzado (1 compás si se parece a lo que suena; si no, por intermedios, un compás por paso). Mueve el crossfader para llevarlo a mano; suéltalo en A para quedarte en A. Toca el fondo para volver a verlos todos."
            }
            if let f = ui.focus, let s = scapes.scape(f) {
                return "#\(s.number) suena; alrededor, sus vecinos con la nota de cada paso. Toca otro para lanzarlo. Mantén pulsado para ir hasta él con TRAVESÍA. Toca el fondo para volver a verlos todos."
            }
            return "Cada paisaje con sus 3 mejores pasos (llena: vivida; a rayas: posible). Dos dedos: zoom; arrastra para moverte; doble toque en el fondo: verlo todo. Toca un paisaje para ver solo sus vecinos; mantenlo pulsado para lanzarlo o ir con TRAVESÍA."
        }
    }
}

// MARK: - Miniatura

/// Un paisaje en pequeño: la parrilla entera, con cada clip en su casilla. En verde, los que suenan;
/// los demás, apagados con el color de su pista. En grande lleva los nombres. Dibujada (no es una imagen): se ve bien en claro y oscuro.
public struct LandscapeThumb: View {
    let scape: RemoteLandscapes.Scape
    let slots: [[RemoteState.Slot]]
    let width: CGFloat
    /// 0 nada, 1 actual (lanzado, aún no suena), 2 actual y sonando.
    let mark: Int
    /// Marcado con el teclado (↑ ↓ en el Mac).
    var keyMarked = false
    /// Nombres de las pistas, para el globo de ayuda de cada columna.
    var trackNames: [String] = []
    let star: () -> Void

    public init(scape: RemoteLandscapes.Scape, slots: [[RemoteState.Slot]], width: CGFloat, mark: Int, keyMarked: Bool = false,
                trackNames: [String] = [], star: @escaping () -> Void) {
        self.scape = scape
        self.slots = slots
        self.width = width
        self.mark = mark
        self.keyMarked = keyMarked
        self.trackNames = trackNames
        self.star = star
    }

    public var height: CGFloat { Self.height(width) }
    public static let aspect: CGFloat = 0.78
    static func height(_ w: CGFloat) -> CGFloat { w * aspect }

    public var body: some View {
        let font = min(18, max(10, width / 9.5))
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text("#\(scape.number)").font(.lg(size: font, weight: .bold).monospacedDigit())
                    .lgHelp("Número del paisaje: el orden en que se guardó en esta canción.")
                Spacer(minLength: 0)
                if scape.stars > 0 {
                    Text("\(scape.stars)★").font(.lg(size: font - 1, weight: .semibold)).foregroundColor(PadsColor.amber)
                        .lgHelp("Las estrellas que le pusiste con AUTO, de 1 a 5.")
                }
                Button(action: star) {
                    Image(systemName: scape.isFavorite ? "star.fill" : "star")
                        .font(.lgIcon(size: font, weight: .semibold))
                        .foregroundColor(scape.isFavorite ? PadsColor.amber : PadsColor.secondary)
                        .frame(width: font * 1.6, height: font * 1.4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp(scape.isFavorite ? "Es de tus mejores. Clic: quitarle la estrella." : "Clic: marcarlo con una estrella, como de los mejores.")
            }
            if width >= Self.named {
                HStack(spacing: 2) {
                    ForEach(0..<8, id: \.self) { t in
                        Text(trackNames.indices.contains(t) ? trackNames[t] : "").font(.lg(size: min(12, width / 52), weight: .semibold))
                            .foregroundColor(PadsColor.secondary).lineLimit(1).frame(maxWidth: .infinity)
                    }
                }
            }
            grid.overlay(HStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { t in Color.clear.contentShape(Rectangle()).lgHelp(columnHelp(t)) }
            })
            Text(scape.title.map { "\($0) · \(scape.trackCount)" } ?? "\(scape.key) · \(scape.trackCount) pista\(scape.trackCount == 1 ? "" : "s")")
                .font(.lg(size: font - 2)).foregroundColor(PadsColor.secondary).lineLimit(1)
                .lgHelp(scape.title.map { "Preparado por LoopGrid: \($0), con \(scape.trackCount) pistas a la vez, en \(scape.key)." } ?? "El tono en el que sonaba (\(scape.key)) y cuántas pistas sonaban a la vez (\(scape.trackCount) de 8).")
        }
        .padding(5)
        .frame(width: width, height: height)
        .background(PadsColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .stroke(mark == 2 ? PadsColor.green : mark == 1 ? PadsColor.amber : Color.clear, lineWidth: 2.5))
        .overlay(RoundedRectangle(cornerRadius: 9).inset(by: -3)
            .stroke(keyMarked ? Color.lgInk : Color.clear, style: StrokeStyle(lineWidth: 2, dash: [5, 3])))
    }

    private func columnHelp(_ t: Int) -> String {
        let sc = scape.scenes.indices.contains(t) ? scape.scenes[t] : -1
        let name = trackNames.indices.contains(t) && !trackNames[t].isEmpty ? trackNames[t] : "Pista \(t + 1)"
        if sc == -2 { return "\(name): el clip que sonaba aquí ya no está en la parrilla." }
        guard sc >= 0 else { return "\(name): callada en este paisaje. Cada columna es una pista y cada fila, una escena, como en la parrilla." }
        let clip = slots.indices.contains(t) && slots[t].indices.contains(sc) ? " «\(slots[t][sc].name)»" : ""
        let fx = (scape.fx ?? 0) & (1 << t) != 0 ? " El punto: sonaba con un efecto." : ""
        return "\(name): suena\(clip), de la escena \(sc + 1). En verde, el que suena; los demás clips de la parrilla salen apagados.\(fx)"
    }

    /// Desde este ancho caben los nombres de las pistas y de los clips.
    static let named: CGFloat = 380

    /// Las 64 casillas en un solo dibujo: en la Red hay muchas miniaturas a la vez.
    private var grid: some View {
        Canvas { ctx, size in
            let gap: CGFloat = width >= Self.named ? 2 : 1
            let w = (size.width - 7 * gap) / 8, h = (size.height - 7 * gap) / 8
            let radius = min(3, h / 5)
            for t in 0..<8 {
                let x = CGFloat(t) * (w + gap)
                let on = scape.scenes.indices.contains(t) ? scape.scenes[t] : -1
                let hue = LoopGridPalette.hue(t)
                let clip = Color.lgHue(hue, saturation: LoopGridPalette.clipSaturation, brightness: LoopGridPalette.clipBrightness)
                for sc in 0..<8 {
                    let rect = CGRect(x: x, y: CGFloat(sc) * (h + gap), width: w, height: h)
                    let cell = Path(roundedRect: rect, cornerRadius: radius)
                    let slot = slots.indices.contains(t) && slots[t].indices.contains(sc) ? slots[t][sc] : nil
                    let sounds = sc == on
                    ctx.fill(cell, with: .color(PadsColor.empty))
                    if sounds {
                        ctx.fill(cell, with: .color(PadsColor.green))
                    } else if let slot, slot.status != "empty" {
                        ctx.fill(cell, with: .color(clip.opacity(0.55)))
                    } else { continue }
                    guard h >= 12, let slot else { continue }
                    ctx.fill(MiniWave(peaks: slot.waveBytes).path(in: rect.insetBy(dx: 0, dy: 2)),
                             with: .color(sounds ? Color.black.opacity(0.18) : Color.lgVeil(0.07)))
                    guard width >= Self.named else { continue }
                    let name = ctx.resolve(Text(slot.name).font(.lg(size: min(13, h * 0.42), weight: sounds ? .bold : .regular))
                        .foregroundColor(sounds ? .black : PadsColor.text.opacity(0.7)))
                    // En una línea: si no cabe, acaba en «…».
                    let line = name.measure(in: CGSize(width: 1000, height: h)).height
                    ctx.draw(name, in: CGRect(x: rect.minX + 4, y: rect.midY - line / 2, width: w - 6, height: line))
                }
                if on == -2 {
                    // El clip ya no está en la sesión: no se sabe en qué fila estaba.
                    let column = CGRect(x: x, y: 0, width: w, height: size.height).insetBy(dx: 0.5, dy: 0.5)
                    ctx.stroke(Path(roundedRect: column, cornerRadius: radius), with: .color(PadsColor.secondary),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                } else if on >= 0, (scape.fx ?? 0) & (1 << t) != 0 {
                    let d = max(2, min(6, h * 0.4))
                    ctx.fill(Path(ellipseIn: CGRect(x: x + w - d - 1, y: CGFloat(on) * (h + gap) + 1, width: d, height: d)), with: .color(.black))
                }
            }
        }
    }
}

/// Forma de onda de una casilla, de izquierda a derecha: cada pico, una barra centrada a lo alto.
struct MiniWave: Shape {
    let peaks: [UInt8]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard !peaks.isEmpty else { return p }
        let cols = max(1, min(peaks.count, Int(rect.width / 2)))
        let step = rect.width / CGFloat(cols)
        for c in 0..<cols {
            // El máximo de los picos de esta barra.
            let lo = c * peaks.count / cols, hi = max(lo + 1, (c + 1) * peaks.count / cols)
            let v = CGFloat(peaks[lo..<min(hi, peaks.count)].max() ?? 0) / 255
            let h = max(1, rect.height * v)
            p.addRect(CGRect(x: rect.minX + CGFloat(c) * step, y: rect.midY - h / 2, width: max(1, step * 0.7), height: h))
        }
        return p
    }
}

// MARK: - Nota

enum ScoreColor {
    static func color(_ score: Int) -> Color {
        let h = RemoteLandscapes.hue(score)
        return .lg(light: Color(hue: h, saturation: 0.85, brightness: 0.62), dark: Color(hue: h, saturation: 0.7, brightness: 0.88))
    }
}

/// La nota de una transición, en una pastilla que se puede tocar.
struct ScoreBadge: View {
    let link: RemoteLandscapes.Link
    let font: CGFloat
    let selected: Bool
    var arrow = false
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            Text((arrow ? "→" : "") + "\(link.score)")
                .font(.lg(size: font, weight: link.lived > 0 ? .bold : .medium).monospacedDigit())
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(ScoreColor.color(link.score).opacity(link.lived > 0 ? 1 : 0.75))
                .foregroundColor(.black)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.lgInk, lineWidth: selected ? 2 : 0))
        }
        .buttonStyle(.plain)
        .lgHelp("Nota de 0 a 100: lo bien que se pasa de un paisaje al otro.", more: link.reason)
    }
}

/// El porqué de una transición: la frase y la nota de cada parte.
struct LandscapeLinkDetail: View {
    let link: RemoteLandscapes.Link
    let font: CGFloat
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("#\(link.a) → #\(link.b)").font(.lg(size: font + 1, weight: .bold).monospacedDigit())
                Text("\(link.score)/100").font(.lg(size: font + 1, weight: .bold).monospacedDigit())
                    .foregroundColor(ScoreColor.color(link.score))
                Text(link.lived > 0 ? "vivida" : "posible (sin vivir)").font(.lg(size: font)).foregroundColor(PadsColor.secondary)
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.lgIcon(size: font + 4)) }
                    .buttonStyle(.plain).foregroundColor(PadsColor.secondary)
                    .lgHelp("Cierra esta explicación.")
            }
            Text(link.reason).font(.lg(size: font)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ForEach(RemoteLandscapes.Part.allCases, id: \.self) { p in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary).lineLimit(1)
                        if let v = link.part(p) {
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(PadsColor.empty)
                                    Capsule().fill(ScoreColor.color(v)).frame(width: g.size.width * CGFloat(v) / 100)
                                }
                            }
                            .frame(height: 6)
                        } else {
                            Text("sin medir").font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .lgHelp("Una parte de la nota: \(p.title.lowercased()). Cuanto más llena la barra, mejor.")
                }
            }
        }
        .padding(10)
        .background(PadsColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Lineal

struct LandscapeLinear: View {
    let list: [RemoteLandscapes.Scape]
    let all: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let metrics: LandscapesPage.Metrics
    @Binding var selected: String?
    var marked: Int? = nil
    let send: (RemoteCommand) -> Void
    let travel: (Int) -> Void

    var body: some View {
        let badgeW = metrics.font * 3
        ScrollViewReader { proxy in
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.thumb + badgeW + 4), spacing: 6, alignment: .leading)],
                      alignment: .leading, spacing: 10) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                    HStack(spacing: 4) {
                        // La transición desde el anterior, si se vivió.
                        Group {
                            if i > 0, let l = all.links.first(where: { $0.a == list[i - 1].id && $0.b == s.id }) {
                                ScoreBadge(link: l, font: metrics.font - 2, selected: selected == l.id, arrow: true) {
                                    selected = selected == l.id ? nil : l.id
                                }
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: badgeW)
                        LandscapeCell(scape: s, all: all, slots: slots, trackNames: trackNames, width: metrics.thumb,
                                      keyMarked: marked == s.id, send: send, travel: travel)
                    }
                    .id(s.id)
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: marked) { _, m in if let m { withAnimation { proxy.scrollTo(m, anchor: .center) } } }
        }
    }
}

/// La miniatura con sus gestos: tocar lanza, la estrella marca y el menú olvida.
struct LandscapeCell: View {
    let scape: RemoteLandscapes.Scape
    let all: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let width: CGFloat
    var keyMarked = false
    let send: (RemoteCommand) -> Void
    let travel: (Int) -> Void

    var body: some View {
        let mark = all.current == scape.id ? (all.sounding ? 2 : 1) : 0
        LandscapeThumb(scape: scape, slots: slots, width: width, mark: mark, keyMarked: keyMarked, trackNames: trackNames) { send(RemoteLandscapes.star(scape.id)) }
            .contentShape(Rectangle())
            .onTapGesture { send(RemoteLandscapes.launch(scape.id)) }
            .lgHelp("Un paisaje: clips que han sonado juntos. Clic: volver a lanzarlo.", more: clips)
            .contextMenu {
                Text(clips)
                LandscapeMenu(scape: scape, isCurrent: all.current == scape.id, send: send, travel: travel)
            }
    }

    /// «Batería: Groove 2 · Bajo: Walk»: lo que suena en el paisaje.
    private var clips: String { Self.clips(scape, slots: slots, trackNames: trackNames) }

    static func clips(_ scape: RemoteLandscapes.Scape, slots: [[RemoteState.Slot]], trackNames: [String]) -> String {
        (0..<min(8, scape.scenes.count)).compactMap { t -> String? in
            let sc = scape.scenes[t]
            let name = trackNames.indices.contains(t) ? trackNames[t] : "\(t + 1)"
            if sc == -2 { return "\(name): (ya no está)" }
            guard sc >= 0, slots.indices.contains(t), slots[t].indices.contains(sc) else { return nil }
            return "\(name): \(slots[t][sc].name)"
        }.joined(separator: " · ")
    }
}

// MARK: - Siguientes

/// El paisaje de ahora en el centro, grande, y a la derecha sus mejores siguientes (como mucho 5,
/// de mejor a peor nota) con su nota y una palabra del porqué. Tocar uno lo lanza; cuando entra,
/// pasa al centro. Arriba, el rastro de los últimos por los que se pasó (tocarlos vuelve).
struct LandscapeNextView: View {
    let all: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let metrics: LandscapesPage.Metrics
    @ObservedObject var ui: LandscapesUI
    let send: (RemoteCommand) -> Void
    let travel: (Int) -> Void
    private var trail: [Int] { ui.trail }

    var body: some View {
        if let c = all.center, let cs = all.scape(c) {
            let nexts = all.nexts(from: c)
            VStack(alignment: .leading, spacing: 10) {
                trailRow(cs)
                GeometryReader { g in
                    let f = NextLayout.frames(nexts: nexts.count, width: g.size.width, height: g.size.height,
                                              aspect: LandscapeThumb.aspect)
                    ZStack(alignment: .topLeading) {
                        connectors(f, nexts)
                        centerCard(cs, f.center)
                        ForEach(Array(nexts.enumerated()), id: \.element.scape) { i, n in
                            if let s = all.scape(n.scape) { nextCard(s, n, f.nexts[i], index: i) }
                        }
                        if nexts.isEmpty {
                            Text("Este paisaje aún no tiene siguientes con nota. Toca otro en «Lineal».")
                                .font(.lg(size: metrics.font)).foregroundColor(PadsColor.secondary)
                                .frame(width: g.size.width, alignment: .center)
                                .position(x: g.size.width / 2, y: f.center.maxY + 18)
                        }
                    }
                    .animation(.easeInOut(duration: 0.3), value: c)
                }
            }
            .onAppear { if ui.trail.isEmpty { ui.trail = Array(all.trail(to: c).suffix(3)) } }
            .onChange(of: c) { old, new in
                var t = ui.trail.filter { $0 != old && $0 != new }
                t.append(old)
                ui.trail = Array(t.suffix(3))
            }
        }
    }

    // MARK: Partes

    /// «Venías de #3 › #7 › #12 (ahora)».
    private func trailRow(_ center: RemoteLandscapes.Scape) -> some View {
        let past = trail.compactMap { all.scape($0) }
        return HStack(spacing: 6) {
            Text(past.isEmpty ? "Empiezas aquí" : "Venías de").font(.lg(size: metrics.font)).foregroundColor(PadsColor.secondary)
                .lgHelp("Los últimos paisajes por los que has pasado. Clic en uno: volver.")
            ForEach(Array(past.enumerated()), id: \.element.id) { i, s in
                Button { send(RemoteLandscapes.launch(s.id)) } label: {
                    Text("#\(s.number)").font(.lg(size: metrics.font, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 10).frame(height: metrics.font * 2.3)
                        .background(Color.lgShade(0.22))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .lgKeyBeside("scapes.trail.\(i)")
                .lgHelp("Volver a #\(s.number)")
                Image(systemName: "chevron.right").font(.lgIcon(size: metrics.font - 2, weight: .bold)).foregroundColor(PadsColor.secondary)
            }
            Text("#\(center.number)").font(.lg(size: metrics.font, weight: .bold).monospacedDigit())
                .padding(.horizontal, 10).frame(height: metrics.font * 2.3)
                .overlay(Capsule().stroke(PadsColor.green, lineWidth: 2))
                .lgHelp("El paisaje de ahora.")
            Spacer(minLength: 0)
        }
        .frame(height: metrics.font * 2.3)
    }

    /// Una línea del centro a cada siguiente: más gruesa cuanto mejor la nota. No se cruzan.
    private func connectors(_ f: NextLayout.Frames, _ nexts: [RemoteLandscapes.Next]) -> some View {
        let from = CGPoint(x: f.center.maxX, y: f.center.y + NextLayout.label + (f.center.h - NextLayout.label) / 2)
        return Canvas { ctx, _ in
            for (i, n) in nexts.enumerated() where f.nexts.indices.contains(i) {
                let b = f.nexts[i]
                let to = CGPoint(x: b.x, y: b.midY)
                var p = Path()
                p.move(to: from)
                let mid = (from.x + to.x) / 2
                p.addCurve(to: to, control1: CGPoint(x: mid, y: from.y), control2: CGPoint(x: mid, y: to.y))
                ctx.stroke(p, with: .color(ScoreColor.color(n.link.score)),
                           style: StrokeStyle(lineWidth: 1.5 + CGFloat(n.link.score) / 22, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
    }

    private func mark(_ id: Int) -> Int { all.current == id ? (all.sounding ? 2 : 1) : 0 }

    private func centerCard(_ s: RemoteLandscapes.Scape, _ b: NextLayout.Box) -> some View {
        let m = mark(s.id)
        let status = m == 2 ? "Ahora suena" : m == 1 ? "Lanzado: entra en el próximo compás" : "El último (no suena)"
        return VStack(alignment: .leading, spacing: 0) {
            Text(status).font(.lg(size: metrics.font + 1, weight: .bold))
                .foregroundColor(m == 2 ? PadsColor.green : m == 1 ? PadsColor.amber : PadsColor.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(height: NextLayout.label, alignment: .topLeading)
                .lgHelp("El paisaje grande es el de ahora. A la derecha, los que mejor le siguen.")
            LandscapeThumb(scape: s, slots: slots, width: b.w, mark: m, keyMarked: ui.marked == s.id, trackNames: trackNames) { send(RemoteLandscapes.star(s.id)) }
                .contentShape(Rectangle())
                .onTapGesture { if m != 2 { send(RemoteLandscapes.launch(s.id)) } }
                .lgHelp("El paisaje de ahora.", more: clips(s))
                .contextMenu {
                    Text(clips(s))
                    LandscapeMenu(scape: s, isCurrent: true, send: send, travel: travel)
                }
        }
        .frame(width: b.w, height: b.h, alignment: .topLeading)
        .position(x: b.x + b.w / 2, y: b.midY)
    }

    private func nextCard(_ s: RemoteLandscapes.Scape, _ n: RemoteLandscapes.Next, _ b: NextLayout.Box, index: Int) -> some View {
        let pad: CGFloat = 6
        let wide = b.w >= b.h / LandscapeThumb.aspect + 110
        let tw = wide ? min((b.h - 2 * pad) / LandscapeThumb.aspect, b.w * 0.55)
                      : max(30, min(b.w - 2 * pad, (b.h - 2 * pad - metrics.font * 1.6) / LandscapeThumb.aspect))
        let scoreSize = max(metrics.font + 2, min(34, (b.h - 2 * pad) * 0.32))
        let score = Text("\(n.link.score)").font(.lg(size: scoreSize, weight: .bold).monospacedDigit())
            .foregroundColor(ScoreColor.color(n.link.score))
        let word = Text(n.word).font(.lg(size: metrics.font, weight: .medium)).foregroundColor(PadsColor.text)
        let thumb = LandscapeThumb(scape: s, slots: slots, width: tw, mark: mark(s.id), keyMarked: ui.marked == s.id, trackNames: trackNames) { send(RemoteLandscapes.star(s.id)) }
        return Group {
            if wide {
                HStack(spacing: 10) {
                    thumb
                    VStack(alignment: .leading, spacing: 2) {
                        score.lgHelp("Nota de 0 a 100: lo bien que suena pasar del paisaje de ahora a este.", more: n.link.reason)
                        word.lineLimit(2).minimumScaleFactor(0.8).lgHelp("Lo que más pesa en la nota.", more: n.link.reason)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    thumb
                    HStack(spacing: 5) {
                        score.font(.lg(size: metrics.font + 1, weight: .bold).monospacedDigit())
                        word.font(.lg(size: metrics.font - 2)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
        }
        .padding(pad)
        .frame(width: b.w, height: b.h, alignment: .leading)
        .background(Color.lgShade(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        // Tecla: lanzarlo (y con ⇧, TRAVESÍA hasta él).
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) { LGKeyHint("scapes.next.\(index)"); LGKeyHint("scapes.nextTravel.\(index)") }.padding(4)
        }
        .contentShape(Rectangle())
        .onTapGesture { send(RemoteLandscapes.launch(s.id)) }
        .lgHelp("Un paisaje que puede seguir a este. Clic: lanzarlo.", more: n.link.reason + "\n" + clips(s))
        .contextMenu {
            Text("\(n.link.score)/100: \(n.link.reason)")
            LandscapeMenu(scape: s, isCurrent: false, send: send, travel: travel)
        }
        .position(x: b.x + b.w / 2, y: b.midY)
    }

    private func clips(_ s: RemoteLandscapes.Scape) -> String { LandscapeCell.clips(s, slots: slots, trackNames: trackNames) }
}

// MARK: - Red

/// Todos los paisajes en una red por fuerzas (`NetworkGraphView`), con las 3 mejores transiciones
/// de cada uno. Color fijo por orden de aparición (azul el primero, rojo el último, como PyMOL).
struct LandscapeGraph: View {
    let all: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let metrics: LandscapesPage.Metrics
    @Binding var focus: Int?
    /// Tocar va con fundido cruzado (MORPHING) en vez de lanzar.
    var morphing = false
    var marked: Int? = nil
    let send: (RemoteCommand) -> Void
    let travel: (Int) -> Void

    var body: some View {
        let links = all.netLinks(perNode: 3)
        let nodes = all.scapes.enumerated().map { i, s in
            GraphNode(id: s.id, order: i, label: "\(s.number)", current: all.current == s.id)
        }
        let edges = links.map { GraphEdge(a: $0.a, b: $0.b, score: $0.score, solid: $0.lived > 0) }
        let w = metrics.thumb
        NetworkGraphView(nodes: nodes, edges: edges, nodeSize: CGSize(width: w, height: LandscapeThumb.height(w)),
                         orderCount: all.scapes.count, font: metrics.font, focus: $focus) { node, look in
            if let s = all.scape(node.id) {
                let mark = all.current == s.id ? (all.sounding ? 2 : 1) : 0
                LandscapeThumb(scape: s, slots: slots, width: look.width, mark: mark, keyMarked: marked == s.id, trackNames: trackNames) { send(RemoteLandscapes.star(s.id)) }
            }
        } menu: { node in
            if let s = all.scape(node.id) {
                // Con un foco, la nota del paso desde él.
                if let f = focus, f != s.id, let l = links.first(where: { ($0.a == f && $0.b == s.id) || ($0.b == f && $0.a == s.id) }) {
                    Text("\(l.score)/100: \(l.reason)")
                }
                Text(LandscapeCell.clips(s, slots: slots, trackNames: trackNames))
                LandscapeMenu(scape: s, isCurrent: all.current == s.id, send: send, travel: travel)
            }
        } onSelect: { id in
            // Como en Siguientes: tocar lo lanza (y queda enfocado con sus vecinos). Con MORPHING, va
            // hasta él con fundido cruzado.
            send(morphing ? RemoteLandscapes.morph(id) : RemoteLandscapes.launch(id))
        } nodeHelp: { node in
            guard let s = all.scape(node.id) else { return nil }
            let now = all.current != s.id ? "" : all.sounding ? " Con borde verde: es lo que suena ahora." : " Con borde verde o ámbar: el último que has lanzado."
            return LGHelpText("Paisaje #\(s.number)\(s.title.map { " (\($0))" } ?? ""): clips que suenan juntos. Clic: \(morphing ? "ir hasta él poco a poco" : "que vuelva a sonar").\(now)",
                              more: LandscapeCell.clips(s, slots: slots, trackNames: trackNames))
        } edgeHelp: { e in
            guard let a = all.scape(e.a), let b = all.scape(e.b) else { return nil }
            let l = links.first { $0.a == e.a && $0.b == e.b }
            return LGHelpText("El paso entre #\(a.number) y #\(b.number): nota \(e.score) de 100, lo bien que suena ir de uno a otro. "
                              + (e.solid ? "Línea llena: ya lo has hecho." : "Línea a rayas: aún no lo has hecho."), more: l?.reason)
        }
    }
}

/// Volver a la parrilla CLIPS con un paisaje sonando (lo pone el iPad; en el Mac no hay otra página).
private struct OpenClipsKey: EnvironmentKey { static let defaultValue: ((Int) -> Void)? = nil }
public extension EnvironmentValues {
    var lgOpenClips: ((Int) -> Void)? {
        get { self[OpenClipsKey.self] }
        set { self[OpenClipsKey.self] = newValue }
    }
}

/// Lo que se puede hacer con un paisaje al mantenerlo pulsado (o con el botón derecho en el Mac).
struct LandscapeMenu: View {
    @Environment(\.lgOpenClips) private var openClips
    let scape: RemoteLandscapes.Scape
    let isCurrent: Bool
    let send: (RemoteCommand) -> Void
    let travel: (Int) -> Void

    var body: some View {
        Button { send(RemoteLandscapes.launch(scape.id)) } label: { Label("Lanzar", systemImage: "play.fill") }
        if let openClips {
            Button { openClips(scape.id) } label: { Label("Lanzar e ir a CLIPS", systemImage: "square.grid.3x3.fill") }
        }
        if !isCurrent {
            Button { travel(scape.id) } label: { Label("Ir hasta aquí con TRAVESÍA", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
        }
        Button { send(RemoteLandscapes.star(scape.id)) } label: {
            Label(scape.isFavorite ? "Quitar la estrella" : "Marcar como de los mejores", systemImage: "star")
        }
        Button(role: .destructive) { send(RemoteLandscapes.forget(scape.id)) } label: { Label("Olvidar este paisaje", systemImage: "trash") }
    }
}
