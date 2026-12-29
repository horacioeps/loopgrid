import LoopGridRemote
import SwiftUI

/// LANDSCAPES: what has played, in thumbnails. Three views: “Next” (the current landscape in
/// the centre and its best next ones around it; tapping one launches it and moves it to the centre), “Linear”
/// (all of them, in the order they appeared) and “Net” (all in a force-directed net, like Obsidian, with
/// the 3 best transitions of each; tapping one launches it and leaves only it and its neighbours; with
/// MORPHING on, it goes to it with a crossfade and the crossfader appears). Hold a landscape: JOURNEY to it, star
/// or forget it. The same view on the Mac and the iPad; it speaks only the protocol (`RemoteLandscapes`, and
/// the waveform of each cell in `RemoteState.slots`).
/// What belongs to the LANDSCAPES screen and not to the session: the view, the filters, the Net's
/// focus, the JOURNEY panel, the “Next” trail and the landscape marked with the keyboard. The Mac
/// has its own (`AppModel.scapesUI`) to drive it from the keyboard; the iPad, the page's.
public final class LandscapesUI: ObservableObject {
    @Published public var mode: LandscapesPage.Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "scapesMode") }
    }
    @Published public var onlyBest = false
    /// In “Linear”: the open transition (its reason).
    @Published public var selected: String?
    @Published public var showTravel = false
    /// In the Net: the tapped landscape (only it and its neighbours lit).
    @Published public var focus: Int?
    /// In the Net: tapping a landscape goes to it with a crossfade (MORPHING) instead of launching it.
    @Published public var morphing = UserDefaults.standard.bool(forKey: "scapesMorph") {
        didSet { UserDefaults.standard.set(morphing, forKey: "scapesMorph") }
    }
    /// “Next”: the last ones passed through (from oldest to most recent).
    @Published public var trail: [Int] = []
    /// With the keyboard: the marked landscape (↑ ↓), which launch, star, JOURNEY and forget act on.
    @Published public var marked: Int?

    public init(mode: LandscapesPage.Mode? = nil) {
        // Stored values from before that no longer exist (“circle”, “timeEnergy”…) go back to “Next”.
        self.mode = mode ?? LandscapesPage.Mode(rawValue: UserDefaults.standard.string(forKey: "scapesMode") ?? "") ?? .next
    }

    /// The view's landscapes, in order (to mark with ↑ ↓): the centre one and its next ones,
    /// the list (with “Best only”) or all of those in the Net.
    public func visible(_ all: RemoteLandscapes) -> [Int] {
        switch mode {
        case .next:
            guard let c = all.center else { return [] }
            return [c] + all.nexts(from: c).map(\.scape)
        case .linear: return (onlyBest ? all.scapes.filter(\.isBest) : all.scapes).map(\.id)
        case .network: return all.scapes.map(\.id)
        }
    }

    /// “Go here with JOURNEY”: from the current one to `id`, and the panel opens.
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
            case .next: return "Next up"
            case .linear: return "Linear"
            case .network: return "Net"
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

    /// `ui`: the screen state, if it comes from outside (the Mac, for the keyboard). Without it, its own.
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
                Text("No landscapes yet. Songs bring theirs ready-made as soon as their clips load; in a new session they save themselves when what is playing holds for \(4) bars, when you apply a “What next?” suggestion and when you give stars in AUTO.")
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
            // MORPHING (or a journey with “Crossfade”): the crossfader while it lasts.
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

    /// With the keyboard (Mac): what to do with the marked landscape.
    @ViewBuilder private var keysLegend: some View {
        if keys.show, keys.label("scapes.launch") != nil, !scapes.scapes.isEmpty {
            HStack(spacing: 5) {
                let who = ui.marked.flatMap { scapes.scape($0) }.map { "#\($0.number)" } ?? "none"
                Text("Marked: \(who)").font(.lg(size: metrics.font - 1, weight: .semibold))
                LGKeyHint("scapes.mark-")
                LGKeyHint("scapes.mark+")
                Text("mark").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.launch").padding(.leading, 6)
                Text(morphing && mode == .network && scapes.canMorph == true ? "go with morphing" : "launch")
                    .font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.star").padding(.leading, 6)
                Text("star").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.travel").padding(.leading, 6)
                Text("JOURNEY to it").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("travel.panel").padding(.leading, 6)
                Text("JOURNEY panel").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                LGKeyHint("scapes.forget").padding(.leading, 6)
                Text("forget").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                if mode == .linear {
                    LGKeyHint("scapes.why").padding(.leading, 6)
                    Text("why the step to it").font(.lg(size: metrics.font - 1)).foregroundColor(PadsColor.secondary)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("LANDSCAPES").font(.lg(size: metrics.font + 2, weight: .bold))
                .lgHelp("A landscape is a snapshot of what is playing: which clip is on each track. Each song brings a few ready-made ones, and more are saved when something plays unchanged for 4 bars.")
            Text("\(scapes.scapes.count) landscape\(scapes.scapes.count == 1 ? "" : "s")")
                .font(.lg(size: metrics.font)).foregroundColor(PadsColor.secondary)
                .lineLimit(1)
                .lgHelp("How many landscapes are saved for this song. Other songs have their own.")
            // You like what's playing: to the grid with those clips playing.
            if let openClips, let cur = scapes.current {
                Button { openClips(cur) } label: {
                    Label("To CLIPS with this one", systemImage: "square.grid.3x3.fill")
                        .font(.lg(size: metrics.font, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(PadsColor.green.opacity(0.85)).foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .lgHelp("Takes this landscape to the grid, with its clips playing, to carry on from there.")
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
                .lgHelp("When it is on, tapping a landscape goes to it with a crossfade: 1 bar if it is similar to what is playing; if not, through a journey of in-between ones. A crossfader appears so you can move it by hand.")
            }
            if mode == .linear {
                Button { ui.onlyBest.toggle() } label: {
                    Label("Best only", systemImage: ui.onlyBest ? "star.fill" : "star")
                        .font(.lg(size: metrics.font, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(ui.onlyBest ? PadsColor.amber : PadsColor.panel)
                        .foregroundColor(ui.onlyBest ? .black : PadsColor.text)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .lgKey("scapes.best", .bottomTrailing, below: true)
                .lgHelp("Only the landscapes you starred or with 4★ or more in AUTO")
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
                    .lgHelp(m == .next ? "The current landscape and the ones that follow it best." : m == .linear ? "All the landscapes in a row, in the order they were saved." : "All the landscapes on a map, joined by the best transitions.")
                }
            }
            .fixedSize()
            .padding(2)
            .background(PadsColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .lgKey("scapes.view", .bottomTrailing, suffix: " view", below: true)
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
            return "Tap a landscape to launch it (quantized, like a scene). The score between two landscapes is for going from one to the other: tap it to see why. Press and hold a landscape to go to it with JOURNEY."
        case .next:
            return "Tap one on the right to launch it: it moves to the center and its next ones appear. The score (0-100) says how well it fits. Press and hold a landscape to go to it with JOURNEY, see the full reason, star it or forget it."
        case .network:
            if morphing && scapes.canMorph == true {
                return "MORPHING: tap a landscape to go to it with a crossfade (1 bar if it is similar to what is playing; if not, through in-between ones, one bar per step). Move the crossfader to take it by hand; let go at A to stay on A. Tap the background to see them all again."
            }
            if let f = ui.focus, let s = scapes.scape(f) {
                return "#\(s.number) is playing; around it, its neighbors with the score of each step. Tap another one to launch it. Press and hold to go to it with JOURNEY. Tap the background to see them all again."
            }
            return "Each landscape with its 3 best steps (solid: played; dashed: possible). Two fingers: zoom; drag to move around; double tap the background: see everything. Tap a landscape to see only its neighbors; press and hold it to launch it or go with JOURNEY."
        }
    }
}

// MARK: - Thumbnail

/// A landscape in small: the whole grid, each clip in its cell. In green, the ones playing;
/// the rest, dimmed with their track's colour. Large, it shows names. Drawn (not an image): looks good in light and dark.
public struct LandscapeThumb: View {
    let scape: RemoteLandscapes.Scape
    let slots: [[RemoteState.Slot]]
    let width: CGFloat
    /// 0 none, 1 current (launched, not playing yet), 2 current and playing.
    let mark: Int
    /// Marked with the keyboard (↑ ↓ on the Mac).
    var keyMarked = false
    /// Track names, for each column's help bubble.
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
                    .lgHelp("Landscape number: the order in which it was saved in this song.")
                Spacer(minLength: 0)
                if scape.stars > 0 {
                    Text("\(scape.stars)★").font(.lg(size: font - 1, weight: .semibold)).foregroundColor(PadsColor.amber)
                        .lgHelp("The stars you gave it with AUTO, from 1 to 5.")
                }
                Button(action: star) {
                    Image(systemName: scape.isFavorite ? "star.fill" : "star")
                        .font(.lgIcon(size: font, weight: .semibold))
                        .foregroundColor(scape.isFavorite ? PadsColor.amber : PadsColor.secondary)
                        .frame(width: font * 1.6, height: font * 1.4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp(scape.isFavorite ? "It is one of your best. Click: remove the star." : "Click: star it as one of the best.")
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
            Text(scape.title.map { "\($0) · \(scape.trackCount)" } ?? "\(scape.key) · \(scape.trackCount) track\(scape.trackCount == 1 ? "" : "s")")
                .font(.lg(size: font - 2)).foregroundColor(PadsColor.secondary).lineLimit(1)
                .lgHelp(scape.title.map { "Prepared by LoopGrid: \($0), with \(scape.trackCount) tracks at once, in \(scape.key)." } ?? "The key it was playing in (\(scape.key)) and how many tracks were playing at once (\(scape.trackCount) of 8).")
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
        let name = trackNames.indices.contains(t) && !trackNames[t].isEmpty ? trackNames[t] : "Track \(t + 1)"
        if sc == -2 { return "\(name): the clip that was playing here is no longer in the grid." }
        guard sc >= 0 else { return "\(name): silent in this landscape. Each column is a track and each row a scene, as in the grid." }
        let clip = slots.indices.contains(t) && slots[t].indices.contains(sc) ? " “\(slots[t][sc].name)”" : ""
        let fx = (scape.fx ?? 0) & (1 << t) != 0 ? " The dot: it was playing with an effect." : ""
        return "\(name): plays\(clip), from scene \(sc + 1). In green, the one that plays; the other clips in the grid are dimmed.\(fx)"
    }

    /// From this width on, the track and clip names fit.
    static let named: CGFloat = 380

    /// The 64 cells in a single drawing: the Net has many thumbnails at once.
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
                    // On one line: if it doesn't fit, it ends in “…”.
                    let line = name.measure(in: CGSize(width: 1000, height: h)).height
                    ctx.draw(name, in: CGRect(x: rect.minX + 4, y: rect.midY - line / 2, width: w - 6, height: line))
                }
                if on == -2 {
                    // The clip is no longer in the session: its row is unknown.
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

/// Waveform of a cell, left to right: each peak, a bar centred vertically.
struct MiniWave: Shape {
    let peaks: [UInt8]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard !peaks.isEmpty else { return p }
        let cols = max(1, min(peaks.count, Int(rect.width / 2)))
        let step = rect.width / CGFloat(cols)
        for c in 0..<cols {
            // The maximum of the peaks in this bar.
            let lo = c * peaks.count / cols, hi = max(lo + 1, (c + 1) * peaks.count / cols)
            let v = CGFloat(peaks[lo..<min(hi, peaks.count)].max() ?? 0) / 255
            let h = max(1, rect.height * v)
            p.addRect(CGRect(x: rect.minX + CGFloat(c) * step, y: rect.midY - h / 2, width: max(1, step * 0.7), height: h))
        }
        return p
    }
}

// MARK: - Note

enum ScoreColor {
    static func color(_ score: Int) -> Color {
        let h = RemoteLandscapes.hue(score)
        return .lg(light: Color(hue: h, saturation: 0.85, brightness: 0.62), dark: Color(hue: h, saturation: 0.7, brightness: 0.88))
    }
}

/// The score of a transition, in a tappable pill.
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
        .lgHelp("Score from 0 to 100: how well one landscape leads to the other.", more: link.reason)
    }
}

/// The reason for a transition: the sentence and the score of each part.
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
                Text(link.lived > 0 ? "played" : "possible (not played yet)").font(.lg(size: font)).foregroundColor(PadsColor.secondary)
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.lgIcon(size: font + 4)) }
                    .buttonStyle(.plain).foregroundColor(PadsColor.secondary)
                    .lgHelp("Closes this explanation.")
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
                            Text("not measured").font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .lgHelp("One part of the score: \(p.title.lowercased()). The fuller the bar, the better.")
                }
            }
        }
        .padding(10)
        .background(PadsColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Linear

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
                        // The transition from the previous one, if it was lived.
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

/// The thumbnail with its gestures: tap launches, the star marks and the menu forgets.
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
            .lgHelp("A landscape: clips that have played together. Click: launch it again.", more: clips)
            .contextMenu {
                Text(clips)
                LandscapeMenu(scape: scape, isCurrent: all.current == scape.id, send: send, travel: travel)
            }
    }

    /// «Batería: Groove 2 · Bajo: Walk»: what plays in the landscape.
    private var clips: String { Self.clips(scape, slots: slots, trackNames: trackNames) }

    static func clips(_ scape: RemoteLandscapes.Scape, slots: [[RemoteState.Slot]], trackNames: [String]) -> String {
        (0..<min(8, scape.scenes.count)).compactMap { t -> String? in
            let sc = scape.scenes[t]
            let name = trackNames.indices.contains(t) ? trackNames[t] : "\(t + 1)"
            if sc == -2 { return "\(name): (no longer there)" }
            guard sc >= 0, slots.indices.contains(t), slots[t].indices.contains(sc) else { return nil }
            return "\(name): \(slots[t][sc].name)"
        }.joined(separator: " · ")
    }
}

// MARK: - Next ones

/// The current landscape in the centre, large, and on the right its best next ones (at most 5,
/// from best to worst score) with their score and a word on why. Tapping one launches it; when it comes in,
/// it moves to the centre. At the top, the trail of the last ones passed through (tap them to go back).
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
                            Text("This landscape has no scored next ones yet. Tap another one in “Linear”.")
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

    // MARK: Parts

    /// “You came from #3 › #7 › #12 (now)”.
    private func trailRow(_ center: RemoteLandscapes.Scape) -> some View {
        let past = trail.compactMap { all.scape($0) }
        return HStack(spacing: 6) {
            Text(past.isEmpty ? "You start here" : "You came from").font(.lg(size: metrics.font)).foregroundColor(PadsColor.secondary)
                .lgHelp("The last landscapes you have been through. Click one: go back.")
            ForEach(Array(past.enumerated()), id: \.element.id) { i, s in
                Button { send(RemoteLandscapes.launch(s.id)) } label: {
                    Text("#\(s.number)").font(.lg(size: metrics.font, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 10).frame(height: metrics.font * 2.3)
                        .background(Color.lgShade(0.22))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .lgKeyBeside("scapes.trail.\(i)")
                .lgHelp("Back to #\(s.number)")
                Image(systemName: "chevron.right").font(.lgIcon(size: metrics.font - 2, weight: .bold)).foregroundColor(PadsColor.secondary)
            }
            Text("#\(center.number)").font(.lg(size: metrics.font, weight: .bold).monospacedDigit())
                .padding(.horizontal, 10).frame(height: metrics.font * 2.3)
                .overlay(Capsule().stroke(PadsColor.green, lineWidth: 2))
                .lgHelp("The current landscape.")
            Spacer(minLength: 0)
        }
        .frame(height: metrics.font * 2.3)
    }

    /// A line from the centre to each next one: thicker the better the score. They don't cross.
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
        let status = m == 2 ? "Playing now" : m == 1 ? "Launched: it comes in on the next bar" : "The last one (not playing)"
        return VStack(alignment: .leading, spacing: 0) {
            Text(status).font(.lg(size: metrics.font + 1, weight: .bold))
                .foregroundColor(m == 2 ? PadsColor.green : m == 1 ? PadsColor.amber : PadsColor.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(height: NextLayout.label, alignment: .topLeading)
                .lgHelp("The big landscape is the current one. On the right, the ones that follow it best.")
            LandscapeThumb(scape: s, slots: slots, width: b.w, mark: m, keyMarked: ui.marked == s.id, trackNames: trackNames) { send(RemoteLandscapes.star(s.id)) }
                .contentShape(Rectangle())
                .onTapGesture { if m != 2 { send(RemoteLandscapes.launch(s.id)) } }
                .lgHelp("The current landscape.", more: clips(s))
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
                        score.lgHelp("Score from 0 to 100: how good it sounds to go from the current landscape to this one.", more: n.link.reason)
                        word.lineLimit(2).minimumScaleFactor(0.8).lgHelp("What weighs most in the score.", more: n.link.reason)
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
        // Key: launch it (and with ⇧, JOURNEY to it).
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) { LGKeyHint("scapes.next.\(index)"); LGKeyHint("scapes.nextTravel.\(index)") }.padding(4)
        }
        .contentShape(Rectangle())
        .onTapGesture { send(RemoteLandscapes.launch(s.id)) }
        .lgHelp("A landscape that can follow this one. Click: launch it.", more: n.link.reason + "\n" + clips(s))
        .contextMenu {
            Text("\(n.link.score)/100: \(n.link.reason)")
            LandscapeMenu(scape: s, isCurrent: false, send: send, travel: travel)
        }
        .position(x: b.x + b.w / 2, y: b.midY)
    }

    private func clips(_ s: RemoteLandscapes.Scape) -> String { LandscapeCell.clips(s, slots: slots, trackNames: trackNames) }
}

// MARK: - Net

/// All the landscapes in a force-directed net (`NetworkGraphView`), with the 3 best transitions
/// of each. Fixed colour by order of appearance (first one blue, last one red, like PyMOL).
struct LandscapeGraph: View {
    let all: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let metrics: LandscapesPage.Metrics
    @Binding var focus: Int?
    /// Tapping goes with a crossfade (MORPHING) instead of launching.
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
                // With a focus, the score of the step from it.
                if let f = focus, f != s.id, let l = links.first(where: { ($0.a == f && $0.b == s.id) || ($0.b == f && $0.a == s.id) }) {
                    Text("\(l.score)/100: \(l.reason)")
                }
                Text(LandscapeCell.clips(s, slots: slots, trackNames: trackNames))
                LandscapeMenu(scape: s, isCurrent: all.current == s.id, send: send, travel: travel)
            }
        } onSelect: { id in
            // As in Next: tapping launches it (and it gets focused with its neighbours). With MORPHING, it
            // goes to it with a crossfade.
            send(morphing ? RemoteLandscapes.morph(id) : RemoteLandscapes.launch(id))
        } nodeHelp: { node in
            guard let s = all.scape(node.id) else { return nil }
            let now = all.current != s.id ? "" : all.sounding ? " Green border: it is what is playing now." : " Green or amber border: the last one you launched."
            return LGHelpText("Landscape #\(s.number)\(s.title.map { " (\($0))" } ?? ""): clips that play together. Click: \(morphing ? "go to it little by little" : "play it again").\(now)",
                              more: LandscapeCell.clips(s, slots: slots, trackNames: trackNames))
        } edgeHelp: { e in
            guard let a = all.scape(e.a), let b = all.scape(e.b) else { return nil }
            let l = links.first { $0.a == e.a && $0.b == e.b }
            return LGHelpText("The step between #\(a.number) and #\(b.number): score \(e.score) out of 100, how good it sounds to go from one to the other. "
                              + (e.solid ? "Solid line: you have already done it." : "Dashed line: you haven't done it yet."), more: l?.reason)
        }
    }
}

/// Go back to the CLIPS grid with a landscape playing (set by the iPad; the Mac has no other page).
private struct OpenClipsKey: EnvironmentKey { static let defaultValue: ((Int) -> Void)? = nil }
public extension EnvironmentValues {
    var lgOpenClips: ((Int) -> Void)? {
        get { self[OpenClipsKey.self] }
        set { self[OpenClipsKey.self] = newValue }
    }
}

/// What can be done with a landscape on holding it (or with right click on the Mac).
struct LandscapeMenu: View {
    @Environment(\.lgOpenClips) private var openClips
    let scape: RemoteLandscapes.Scape
    let isCurrent: Bool
    let send: (RemoteCommand) -> Void
    let travel: (Int) -> Void

    var body: some View {
        Button { send(RemoteLandscapes.launch(scape.id)) } label: { Label("Launch", systemImage: "play.fill") }
        if let openClips {
            Button { openClips(scape.id) } label: { Label("Launch and go to CLIPS", systemImage: "square.grid.3x3.fill") }
        }
        if !isCurrent {
            Button { travel(scape.id) } label: { Label("Go here with JOURNEY", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
        }
        Button { send(RemoteLandscapes.star(scape.id)) } label: {
            Label(scape.isFavorite ? "Remove the star" : "Star as one of the best", systemImage: "star")
        }
        Button(role: .destructive) { send(RemoteLandscapes.forget(scape.id)) } label: { Label("Forget this landscape", systemImage: "trash") }
    }
}
