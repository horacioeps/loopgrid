import SwiftUI
#if os(macOS)
import AppKit
#endif

// HELP WHEN THE MOUSE STAYS STILL: with the mouse a few seconds (3 by default, `HoverHelp.delay`) over a
// control or an indicator, a bubble appears saying in two lines what it is or what it's for. `.lgHelp("…")` instead of `.help("…")`: on the Mac it's this bubble
// (the system's yellow tag does not show, so there aren't two); on the iPad and iPhone, the usual
// accessibility help.
//
// Not just buttons: `.lgHelpAt` gives help according to the point (a drawing: lines of a map, cells of a
// pattern) and `.lgHelpArea`, that of a whole area when there is nothing more specific under the mouse.
// The innermost one always wins. The “Help” button (`HoverHelp.on`) turns it off and on.
//
// At the bottom, a link to the relevant manual section (`.lgManual("apartado")` on the view or an outer one).
//
// The bubble is a panel that does not take focus: keys still go to the grid. It goes away on leaving the
// control (with a moment to reach the link), on clicking, on turning the wheel or on any key.

public extension View {
    /// `more`: data that goes underneath, in small print (a clip's analysis, for example).
    @ViewBuilder func lgHelp(_ text: String, more: String? = nil) -> some View {
        #if os(macOS)
        if text.isEmpty { self } else { modifier(HoverHelpModifier(text: text, more: more)) }
        #else
        help(more.map { text + "\n" + $0 } ?? text)
        #endif
    }

    /// Manual section that the link in bubbles inside here leads to (the innermost wins).
    @ViewBuilder func lgManual(_ topic: String) -> some View {
        #if os(macOS)
        environment(\.lgManualTopic, topic)
        #else
        self
        #endif
    }

    /// The help for an area (a page, a bar): shows where there is nothing more specific. Mac only.
    @ViewBuilder func lgHelpArea(_ text: String) -> some View {
        #if os(macOS)
        if text.isEmpty { self } else { modifier(HoverHelpModifier(text: text, more: nil, area: true)) }
        #else
        self
        #endif
    }

    /// The help for each point of a drawing. nil: nothing there (the area's shows). Mac only.
    @ViewBuilder func lgHelpAt(_ at: @escaping (CGPoint) -> LGHelpText?) -> some View {
        #if os(macOS)
        modifier(HoverPointModifier(at: at))
        #else
        self
        #endif
    }
}

/// What a bubble says: the sentence and, underneath in small print, the data.
public struct LGHelpText: Equatable {
    public var text: String
    public var more: String?
    public init(_ text: String, more: String? = nil) {
        self.text = text
        self.more = more
    }
}

#if os(macOS)
/// How many helps there are outside this one: the deepest wins, however the mouse enters.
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
    /// An area: its text is not the (accessibility) description of what it holds.
    var area = false
    @Environment(\.lgHelpDepth) private var depth
    @Environment(\.lgManualTopic) private var topic
    /// Stores the current text: if it changes with the mouse on it (a volume, a BPM), the latest shows.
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
        /// Manual section.
        var topic: String?
        func set(_ t: String, _ m: String?, depth d: Int) { text = t; more = m; depth = d }
    }

    /// The “Help” button: when off, no bubble shows. It is remembered between launches.
    @Published public var on = UserDefaults.standard.object(forKey: "hoverHelp") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(on, forKey: "hoverHelp")
            if on { restart() } else { cancel() }
        }
    }

    /// How long to wait with the mouse on top, in seconds. Chosen in Settings and remembered.
    public static let delays: [TimeInterval] = [1, 2, 3, 4, 5, 7, 10, 15, 20, 30]
    @Published public var delay = HoverHelp.delays.contains(UserDefaults.standard.double(forKey: "hoverDelay")) ? UserDefaults.standard.double(forKey: "hoverDelay") : 3 {
        didSet {
            UserDefaults.standard.set(delay, forKey: "hoverDelay")
            restart()
        }
    }
    /// The next (or previous) value in the list.
    public func changeDelay(by step: Int) {
        let i = Self.delays.firstIndex(of: delay) ?? 2
        delay = Self.delays[min(max(0, i + step), Self.delays.count - 1)]
    }

    /// The title of a manual section (nil: doesn't exist, and the bubble has no link) and how to open it.
    public var manualTitle: (String) -> String? = { _ in nil }
    public var openManual: (String) -> Void = { _ in }
    /// Time allowed to go from the control to the bubble without it going away.
    static let grace: TimeInterval = 0.45
    /// Where the mouse is (tests set their own).
    public var mouse: () -> CGPoint = { NSEvent.mouseLocation }
    public var panelFrame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }

    /// What is under the mouse (a button in a row inside a page): the deepest wins.
    private var stack: [Entry] = []
    private var top: Entry? { stack.enumerated().max { ($0.element.depth, $0.offset) < ($1.element.depth, $1.offset) }?.element }
    private var work: DispatchWorkItem?
    private var panel: NSPanel?
    private var monitor: Any?
    /// For tests: show it even if the app is not in front.
    public var evenInBackground = false

    /// The text being shown and its manual section.
    public private(set) var shown: String?
    public private(set) var shownTopic: String?
    /// The control of the visible bubble, and when the mouse was last seen on it or on the bubble.
    private weak var owner: Entry?
    private var lastInside = Date()
    private var follower: Timer?
    /// When the mouse entered what is now under it.
    private var since = Date()
    /// The control under the mouse, with or without a bubble.
    public var hovered: String? { top?.text }
    public var hoveredTopic: String? { top?.topic }

    func enter(_ e: Entry) {
        let before = top
        stack.removeAll { $0 === e }
        stack.append(e)
        watch()
        if top !== before || before == nil { restart() }
    }

    /// The mouse moves over a drawing: if what is under it changes, counting starts again.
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

    /// Something was clicked: bubble gone, and it won't return until a control is entered again.
    public func cancel() {
        work?.cancel()
        work = nil
        hide()
    }

    /// Counts again for what is now under the mouse. A visible bubble is left alone: removing it is
    /// up to `follow`, which lets you reach it.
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

    /// With the bubble visible: it stays while the mouse is on its control, on the bubble or moving between them.
    private func follow() {
        guard shown != nil else { return }
        if mouseInPanel || (owner != nil && top === owner) { lastInside = Date(); return }
        // Going from the control to the link passes over others: it must be given time to get there.
        guard panel?.ignoresMouseEvents == true || Date().timeIntervalSince(lastInside) > Self.grace else { return }
        hide()
        if on, !stack.isEmpty, work == nil { schedule(max(0.05, delay - Date().timeIntervalSince(since))) }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] e in
            guard let self else { return e }
            // The bubble's link: opens the manual. On the rest of the bubble, a click only dismisses it.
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

    /// A click on the bubble (its window's coordinates, from the bottom). Returns whether it opened the manual.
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

    /// Below the mouse and a little to the right; if it doesn't fit, above, and never off screen.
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

/// The bubble. Public for the screenshots (`ui-snapshot`).
public struct HoverBubble: View {
    let text: String
    let more: String?
    /// The manual section that explains it in full.
    let link: String?

    public init(text: String, more: String? = nil, link: String? = nil) {
        self.text = text
        self.more = more
        self.link = link
    }

    /// The bottom strip where a click opens the manual.
    static var linkHeight: CGFloat { 30 * CGFloat(LGTextScale.shared.factor) }

    public var body: some View {
        // The width, measured: a short text gives a small bubble and a long one wraps.
        let f = CGFloat(LGTextScale.shared.factor)
        let width = min(300 * f, max(Self.width(text, 12.5 * f), more.map { Self.width($0, 10 * f) } ?? 0, link.map { Self.width("Read more in the manual: \($0) ›", 11.5 * f) } ?? 0))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.circle.fill").foregroundColor(PadsColor.amber).font(.lgIcon(size: 13))
            VStack(alignment: .leading, spacing: 5) {
                Text(text).font(.lg(size: 12.5))
                if let more { Text(more).font(.lg(size: 10)).foregroundColor(PadsColor.secondary) }
                if let link {
                    (Text("Read more in the manual: ") + Text(link).underline() + Text(" ›"))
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
