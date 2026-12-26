import SwiftUI
#if os(macOS)
import AppKit
#endif

// AYUDA AL DEJAR EL RATÓN QUIETO: con el ratón unos segundos (3 de serie, `HoverHelp.delay`) encima de un
// control o de un indicador sale un globo que dice en dos líneas qué es o para qué sirve. `.lgHelp("…")` en vez de `.help("…")`: en el Mac es este globo
// (la etiqueta amarilla del sistema no sale, para no tener dos); en el iPad y el iPhone, la ayuda
// de accesibilidad de siempre.
//
// No solo botones: `.lgHelpAt` da la ayuda según el punto (un dibujo: líneas de un mapa, casillas de un
// patrón) y `.lgHelpArea`, la de una zona entera cuando debajo del ratón no hay nada más concreto.
// Manda siempre lo más interior. El botón «Ayuda» (`HoverHelp.on`) lo apaga y lo enciende.
//
// Abajo, un enlace al apartado del manual que toca (`.lgManual("apartado")` en la vista o en una de fuera).
//
// El globo es un panel que no coge el foco: las teclas siguen yendo a la parrilla. Se va al salir del
// control (da un momento para ir hasta el enlace), al pulsar, al girar la rueda o con cualquier tecla.

public extension View {
    /// `more`: datos que van debajo, en pequeño (el análisis de un clip, por ejemplo).
    @ViewBuilder func lgHelp(_ text: String, more: String? = nil) -> some View {
        #if os(macOS)
        if text.isEmpty { self } else { modifier(HoverHelpModifier(text: text, more: more)) }
        #else
        help(more.map { text + "\n" + $0 } ?? text)
        #endif
    }

    /// Apartado del manual al que lleva el enlace de los globos de aquí dentro (manda el más interior).
    @ViewBuilder func lgManual(_ topic: String) -> some View {
        #if os(macOS)
        environment(\.lgManualTopic, topic)
        #else
        self
        #endif
    }

    /// La ayuda de una zona (una página, una barra): sale donde no hay otra más concreta. Solo en el Mac.
    @ViewBuilder func lgHelpArea(_ text: String) -> some View {
        #if os(macOS)
        if text.isEmpty { self } else { modifier(HoverHelpModifier(text: text, more: nil, area: true)) }
        #else
        self
        #endif
    }

    /// La ayuda de cada punto de un dibujo. nil: nada ahí (sale la de la zona). Solo en el Mac.
    @ViewBuilder func lgHelpAt(_ at: @escaping (CGPoint) -> LGHelpText?) -> some View {
        #if os(macOS)
        modifier(HoverPointModifier(at: at))
        #else
        self
        #endif
    }
}

/// Lo que dice un globo: la frase y, debajo en pequeño, los datos.
public struct LGHelpText: Equatable {
    public var text: String
    public var more: String?
    public init(_ text: String, more: String? = nil) {
        self.text = text
        self.more = more
    }
}

#if os(macOS)
/// Cuántas ayudas hay por fuera de esta: la más honda manda, entre el ratón como entre.
private struct HelpDepthKey: EnvironmentKey { static let defaultValue = 0 }
private struct ManualTopicKey: EnvironmentKey { static let defaultValue: String? = nil }
private extension EnvironmentValues {
    var lgManualTopic: String? {
        get { self[ManualTopicKey.self] }
        set { self[ManualTopicKey.self] = newValue }
    }
    var lgHelpDepth: Int {
        get { self[HelpDepthKey.self] }
        set { self[HelpDepthKey.self] = newValue }
    }
}

private struct HoverPointModifier: ViewModifier {
    let at: (CGPoint) -> LGHelpText?
    @Environment(\.lgHelpDepth) private var depth
    @Environment(\.lgManualTopic) private var topic
    @State private var entry = HoverHelp.Entry()

    func body(content: Content) -> some View {
        let _ = entry.topic = topic
        content
            .environment(\.lgHelpDepth, depth + 1)
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): HoverHelp.shared.point(entry, at(p), depth: depth)
                case .ended: HoverHelp.shared.exit(entry)
                }
            }
            .onDisappear { HoverHelp.shared.exit(entry) }
    }
}

private struct HoverHelpModifier: ViewModifier {
    let text: String
    let more: String?
    /// Una zona: su texto no es la descripción (accesibilidad) de lo que lleva dentro.
    var area = false
    @Environment(\.lgHelpDepth) private var depth
    @Environment(\.lgManualTopic) private var topic
    /// Guarda el texto de ahora: si cambia con el ratón encima (un volumen, un BPM), sale el último.
    @State private var entry = HoverHelp.Entry()

    func body(content: Content) -> some View {
        let _ = entry.set(text, more, depth: depth)
        let _ = entry.topic = topic
        Group { if area { content } else { content.accessibilityHint(text) } }
            .environment(\.lgHelpDepth, depth + 1)
            .onHover { $0 ? HoverHelp.shared.enter(entry) : HoverHelp.shared.exit(entry) }
            .onDisappear { HoverHelp.shared.exit(entry) }
    }
}

public final class HoverHelp: ObservableObject {
    public static let shared = HoverHelp()

    final class Entry {
        private(set) var text = ""
        private(set) var more: String?
        private(set) var depth = 0
        /// Apartado del manual.
        var topic: String?
        func set(_ t: String, _ m: String?, depth d: Int) { text = t; more = m; depth = d }
    }

    /// El botón «Ayuda»: apagada no sale ningún globo. Se recuerda entre arranques.
    @Published public var on = UserDefaults.standard.object(forKey: "hoverHelp") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(on, forKey: "hoverHelp")
            if on { restart() } else { cancel() }
        }
    }

    /// Lo que hay que esperar con el ratón encima, en segundos. Se elige en Ajustes y se recuerda.
    public static let delays: [TimeInterval] = [1, 2, 3, 4, 5, 7, 10, 15, 20, 30]
    @Published public var delay = HoverHelp.delays.contains(UserDefaults.standard.double(forKey: "hoverDelay")) ? UserDefaults.standard.double(forKey: "hoverDelay") : 3 {
        didSet {
            UserDefaults.standard.set(delay, forKey: "hoverDelay")
            restart()
        }
    }
    /// El valor siguiente (o el anterior) de la lista.
    public func changeDelay(by step: Int) {
        let i = Self.delays.firstIndex(of: delay) ?? 2
        delay = Self.delays[min(max(0, i + step), Self.delays.count - 1)]
    }

    /// El título de un apartado del manual (nil: no existe, y el globo sale sin enlace) y cómo abrirlo.
    public var manualTitle: (String) -> String? = { _ in nil }
    public var openManual: (String) -> Void = { _ in }
    /// Lo que da para ir del control al globo sin que se vaya.
    static let grace: TimeInterval = 0.45
    /// Dónde está el ratón (las pruebas ponen el suyo).
    public var mouse: () -> CGPoint = { NSEvent.mouseLocation }
    public var panelFrame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }

    /// Lo que hay bajo el ratón (un botón dentro de una fila dentro de una página): manda lo más hondo.
    private var stack: [Entry] = []
    private var top: Entry? { stack.enumerated().max { ($0.element.depth, $0.offset) < ($1.element.depth, $1.offset) }?.element }
    private var work: DispatchWorkItem?
    private var panel: NSPanel?
    private var monitor: Any?
    /// Para las pruebas: enseñarlo aunque la app no esté delante.
    public var evenInBackground = false

    /// El texto que se está enseñando y su apartado del manual.
    public private(set) var shown: String?
    public private(set) var shownTopic: String?
    /// El control del globo que se ve, y cuándo se vio por última vez el ratón en él o en el globo.
    private weak var owner: Entry?
    private var lastInside = Date()
    private var follower: Timer?
    /// Cuándo entró el ratón en lo que tiene ahora debajo.
    private var since = Date()
    /// El control que está bajo el ratón, con globo o sin él.
    public var hovered: String? { top?.text }
    public var hoveredTopic: String? { top?.topic }

    func enter(_ e: Entry) {
        let before = top
        stack.removeAll { $0 === e }
        stack.append(e)
        watch()
        if top !== before || before == nil { restart() }
    }

    /// El ratón se mueve por un dibujo: si cambia lo que tiene debajo, se vuelve a contar.
    func point(_ e: Entry, _ t: LGHelpText?, depth: Int) {
        guard let t else { return exit(e) }
        let inside = stack.contains { $0 === e }
        if inside, e.text == t.text, e.more == t.more { return }
        e.set(t.text, t.more, depth: depth)
        if owner === e { owner = nil }
        if !inside { enter(e) } else if top === e { restart() }
    }

    func exit(_ e: Entry) {
        guard let i = stack.lastIndex(where: { $0 === e }) else { return }
        let wasTop = top === e
        stack.remove(at: i)
        if wasTop { restart() }
    }

    /// Se ha pulsado algo: fuera el globo, y no vuelve hasta entrar otra vez en un control.
    public func cancel() {
        work?.cancel()
        work = nil
        hide()
    }

    /// Vuelve a contar para lo que hay ahora debajo del ratón. El globo que se vea no se toca: de quitarlo se
    /// encarga `follow`, que deja llegar hasta él.
    private func restart() {
        work?.cancel()
        work = nil
        since = Date()
        guard on, !stack.isEmpty else { return }
        schedule(delay)
    }

    private func schedule(_ wait: TimeInterval) {
        let w = DispatchWorkItem { [weak self] in self?.show() }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    private var mouseInPanel: Bool { panelFrame?.insetBy(dx: -4, dy: -4).contains(mouse()) == true && panel?.ignoresMouseEvents == false }

    /// Con el globo a la vista: se queda mientras el ratón esté en su control, en el globo o yendo del uno al otro.
    private func follow() {
        guard shown != nil else { return }
        if mouseInPanel || (owner != nil && top === owner) { lastInside = Date(); return }
        // Del control al enlace se pasa por encima de otros: hay que darle tiempo a llegar.
        guard panel?.ignoresMouseEvents == true || Date().timeIntervalSince(lastInside) > Self.grace else { return }
        hide()
        if on, !stack.isEmpty, work == nil { schedule(max(0.05, delay - Date().timeIntervalSince(since))) }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] e in
            guard let self else { return e }
            // El enlace del globo: abre el manual. En el resto del globo, el clic solo lo quita.
            if e.type == .leftMouseDown, let panel, e.window === panel {
                click(at: e.locationInWindow)
                return nil
            }
            cancel()
            return e
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancel()
        }
    }

    /// Un clic en el globo (coordenadas de su ventana, desde abajo). Devuelve si ha abierto el manual.
    @discardableResult
    public func click(at p: CGPoint) -> Bool {
        let topic = p.y <= HoverBubble.linkHeight ? shownTopic : nil
        cancel()
        if let topic { openManual(topic) }
        return topic != nil
    }

    private func hide() {
        shown = nil
        shownTopic = nil
        owner = nil
        follower?.invalidate()
        follower = nil
        panel?.orderOut(nil)
    }

    private func show() {
        work = nil
        guard on, let e = top, evenInBackground || NSApp.isActive, !mouseInPanel else { return }
        let mouse = mouse(), link = e.topic.flatMap(manualTitle)
        let p = panel ?? Self.makePanel()
        panel = p
        let host = NSHostingView(rootView: HoverBubble(text: e.text, more: e.more, link: link))
        p.ignoresMouseEvents = link == nil
        p.contentView = host
        p.appearance = NSApp.keyWindow?.effectiveAppearance
        let size = host.fittingSize
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame ?? .zero
        p.setFrame(NSRect(origin: Self.place(size, mouse: mouse, in: screen), size: size), display: true)
        p.orderFrontRegardless()
        shown = e.text
        shownTopic = link == nil ? nil : e.topic
        owner = e
        lastInside = Date()
        follower?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.follow() }
        RunLoop.main.add(t, forMode: .common)
        follower = t
    }

    /// Debajo del ratón y un poco a la derecha; si no cabe, encima, y nunca fuera de la pantalla.
    public static func place(_ size: CGSize, mouse: CGPoint, in screen: CGRect) -> CGPoint {
        let x = min(max(screen.minX + 6, mouse.x + 10), screen.maxX - size.width - 6)
        var y = mouse.y - 20 - size.height
        if y < screen.minY + 6 { y = min(mouse.y + 14, screen.maxY - size.height - 6) }
        return CGPoint(x: x, y: y)
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        return p
    }
}

/// El globo. Pública para las capturas (`ui-snapshot`).
public struct HoverBubble: View {
    let text: String
    let more: String?
    /// El apartado del manual que lo cuenta entero.
    let link: String?

    public init(text: String, more: String? = nil, link: String? = nil) {
        self.text = text
        self.more = more
        self.link = link
    }

    /// La franja de abajo donde el clic abre el manual.
    static var linkHeight: CGFloat { 30 * CGFloat(LGTextScale.shared.factor) }

    public var body: some View {
        // El ancho, medido: un texto corto da un globo pequeño y uno largo salta de línea.
        let f = CGFloat(LGTextScale.shared.factor)
        let width = min(300 * f, max(Self.width(text, 12.5 * f), more.map { Self.width($0, 10 * f) } ?? 0, link.map { Self.width("Leer más en el manual: \($0) ›", 11.5 * f) } ?? 0))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.circle.fill").foregroundColor(PadsColor.amber).font(.lgIcon(size: 13))
            VStack(alignment: .leading, spacing: 5) {
                Text(text).font(.lg(size: 12.5))
                if let more { Text(more).font(.lg(size: 10)).foregroundColor(PadsColor.secondary) }
                if let link {
                    (Text("Leer más en el manual: ") + Text(link).underline() + Text(" ›"))
                        .font(.lg(size: 11.5, weight: .semibold)).foregroundColor(PadsColor.amber).padding(.top, 2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .leading)
        }
        .foregroundColor(PadsColor.text)
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.lgShade(0.2)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.lgVeil(0.22), lineWidth: 1))
    }

    private static func width(_ s: String, _ size: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size)
        return s.split(separator: "\n").map { (String($0) as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 2 }.max() ?? 0
    }
}
#endif
