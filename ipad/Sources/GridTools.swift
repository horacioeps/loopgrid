import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// The pulse of the music on the iPad. Meters arrive about 15 times a second; in between it is
/// counted with the tempo, and network delays are corrected little by little so the bar doesn't jump.
final class BeatFollow {
    var bpm = 120.0
    var playing = false
    private var beat = 0.0
    private var at = 0.0

    func sync(_ b: Double?) { sync(b, at: ProcessInfo.processInfo.systemUptime) }

    func sync(_ b: Double?, at t: Double) {
        guard let b else { return }
        let guess = now(t), off = b - guess
        beat = abs(off) > 0.5 ? b : guess + off * 0.2
        at = t
    }

    func now(_ t: Double = ProcessInfo.processInfo.systemUptime) -> Double {
        // No news for over half a second, it stops: better still than made up.
        playing ? beat + min(0.5, max(0, t - at)) * bpm / 60 : beat
    }
}

extension RemoteGrid.Clock {
    func clip(now: Double) -> ClipClock? {
        guard let start, let length else { return nil }
        return ClipClock(now: now, start: start, length: length, loops: loops)
    }

    func wait(now: Double) -> (left: Int, fraction: Double)? {
        guard let waitFrom, let waitAt else { return nil }
        return ClipClock.wait(now: now, from: waitFrom, at: waitAt)
    }
}

/// The clip name without the song name in front, as on the Mac. Remembers done ones: drawn often.
enum ShortNames {
    private static var done: [String: String] = [:]

    static func slot(_ s: RemoteState.Slot, title: String) -> RemoteState.Slot {
        guard !s.name.isEmpty else { return s }
        let key = title + "|" + s.name
        var out = s
        if let n = done[key] {
            out.name = n
        } else {
            if done.count > 2000 { done = [:] }
            out.name = SlotInfo.shortName(s.name, title: title)
            done[key] = out.name
        }
        return out
    }
}

/// The clip's bottom bar: where it is (a tick per bar) or, in orange, what is left before it comes in.
struct ClipProgress: View {
    let playing: Bool
    let clock: RemoteGrid.Clock
    let beats: BeatFollow

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
            let now = beats.now()
            let f = playing ? clock.clip(now: now)?.fraction ?? 0 : clock.wait(now: now)?.fraction ?? 0
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(playing ? .black.opacity(0.2) : Color.lgVeil(0.12)))
                ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width * f, height: size.height)), with: .color(playing ? .black.opacity(0.7) : PadColor.queued))
                guard playing, let n = clock.length else { return }
                for b in stride(from: n > 4 ? 4.0 : 1, to: n - 0.01, by: n > 4 ? 4 : 1) {
                    ctx.fill(Path(CGRect(x: (size.width * b / n).rounded(), y: 0, width: 1, height: size.height)), with: .color(PadColor.playing))
                }
            }
        }
        .frame(height: 5)
        .padding(.horizontal, 6).padding(.bottom, 3)
        .allowsHitTesting(false)
        .accessibilityIdentifier(playing ? "avance" : "espera")
    }
}

/// The clip's second line; if playing, the current beat in front: «5/16 · 77 · Am · 4c».
struct ClipDetail: View {
    let detail: String
    let playing: Bool
    let queued: Bool
    let clock: RemoteGrid.Clock?
    let beats: BeatFollow?

    var body: some View {
        if let clock, let beats, playing || queued {
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let now = beats.now()
                if playing, let c = clock.clip(now: now) {
                    Text("\(c.beat)/\(c.total) · \(detail)")
                } else if queued, let w = clock.wait(now: now) {
                    Text("in \(w.left) · \(detail)")
                } else {
                    Text(detail)
                }
            }
        } else {
            Text(detail)
        }
    }
}

// MARK: - Filters and parts

/// A single button for the filters: says what is set and opens the panel. Fixed width: if it grew
/// with the text, the bar would switch version and close the panel.
struct FilterButton: View {
    @ObservedObject var model: PadModel
    var width: CGFloat = 104
    @State private var open = false

    var body: some View {
        if let g = model.state?.grid {
            let summary = g.summary
            Button { open = true } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease").font(.lgIcon(size: 14, weight: .semibold))
                    if width > 60 { Text(summary ?? "Filters").font(.lg(size: 12, weight: .semibold)).lgFit(min: 0.6) }
                }
                .padding(.horizontal, 6)
                .frame(width: width, height: 40)
                .background(summary != nil ? PadColor.solo : PadColor.panel)
                .foregroundColor(summary != nil ? .black : PadColor.text)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(summary.map { "Filters: \($0)" } ?? "Filters")
            .accessibilityIdentifier("filtros")
            .popover(isPresented: $open, arrowEdge: .top) {
                FilterPanel(model: model).presentationCompactAdaptation(.popover)
            }
            .onAppear { if ProcessInfo.processInfo.arguments.contains("-showfilters") { open = true } }
        }
    }
}

struct FilterPanel: View {
    @ObservedObject var model: PadModel

    var body: some View {
        if let g = model.state?.grid {
            VStack(alignment: .leading, spacing: 16) {
                if !g.parts.isEmpty {
                    group("Launch a part of the song") {
                        ForEach(g.parts, id: \.self) { p in
                            chip(cap(p), icon: "play.fill", on: false) { send("section/\(p)", 1) }
                        }
                    }
                    Divider()
                }
                HStack {
                    Text("Filters").font(.lg(size: 18, weight: .bold))
                    Spacer()
                    if let n = g.passCount {
                        Text(n == 0 ? "no clip matches everything" : n == 1 ? "1 clip" : "\(n) clips")
                            .font(.lg(size: 13)).foregroundColor(n == 0 ? PadColor.queued : PadColor.secondary)
                        Button("Clear") { send("filter/clear", 0) }.font(.lg(size: 15, weight: .semibold))
                    }
                }
                if g.barsChoices.count > 1 {
                    group("Bars") {
                        chip("All", on: g.bars == nil) { send("filter/bars", 0) }
                        ForEach(g.barsChoices, id: \.bars) { b in chip("\(b.bars)", on: g.bars == b.bars) { send("filter/bars", Double(b.bars)) } }
                    }
                }
                group("Intensity") {
                    chip("All", on: g.level == nil) { send("filter/level", -1) }
                    ForEach(0..<3, id: \.self) { l in chip(RemoteGrid.levelNames[l], on: g.level == l) { send("filter/level", Double(l)) } }
                }
                if g.parts.count > 1 {
                    group("Part") {
                        chip("All", on: g.part == nil) { send("filter/part", 0) }
                        ForEach(g.parts, id: \.self) { p in chip(cap(p), on: g.part == p) { send("filter/part/\(p)", 1) } }
                    }
                }
                Text("They add up. Clips that do not match are dimmed, but you can still tap them. Scenes, parts and AUTO use only the ones that are left.")
                    .font(.lg(size: 12)).foregroundColor(PadColor.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(width: 480)
            .foregroundColor(PadColor.text)
            .background(PadColor.background)
        }
    }

    private func send(_ target: String, _ value: Double) { model.send(.param(target: target, value: value)) }
    private func cap(_ s: String) -> String { let s = EnglishNames.part(s); return s.prefix(1).uppercased() + s.dropFirst() }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.lg(size: 13, weight: .semibold)).foregroundColor(PadColor.secondary)
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { content() } }
        }
    }

    private func chip(_ title: String, icon: String? = nil, on: Bool, _ action: @escaping () -> Void) -> some View {
        ToolChip(title: title, icon: icon, on: on, tint: PadColor.solo, action: action)
    }
}

struct ToolChip: View {
    let title: String
    var icon: String? = nil
    var on = false
    var tint = PadColor.playing
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.lgIcon(size: 10)) }
                Text(title).font(.lg(size: 15, weight: on ? .bold : .medium).monospacedDigit()).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 13).frame(minWidth: 44).frame(height: 40)
            .background(on ? tint : PadColor.panel)
            .foregroundColor(on ? .black : PadColor.text)
            .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Sequences

/// Under the track name, a green stripe per step while a sequence plays: the current one lights up.
struct SequenceMark: View {
    let run: RemoteGrid.Run??

    var body: some View {
        if let r = run.flatMap({ $0 }) {
            HStack(spacing: 2) {
                ForEach(0..<r.sequence.label.split(separator: "-").count, id: \.self) { i in
                    Rectangle().fill(PadColor.playing.opacity(i == r.step ? 1 : 0.3))
                }
            }
            .frame(height: 3).padding(.horizontal, 4)
            .allowsHitTesting(false)
        }
    }
}

/// Tapping the track name opens its sequences.
struct SequenceTrigger: ViewModifier {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let track: Int
    @State private var open = false

    func body(content: Content) -> some View {
        if state.grid != nil {
            content
                .contentShape(Rectangle())
                .onTapGesture { open = true }
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("secuencias-\(track)")
                .popover(isPresented: $open, arrowEdge: .top) {
                    SequencePanel(model: model, track: track).presentationCompactAdaptation(.popover)
                }
                .onAppear { if UserDefaults.standard.string(forKey: "showseq") == "\(track + 1)" { open = true } }
        } else {
            content
        }
    }
}

struct SequencePanel: View {
    @ObservedObject var model: PadModel
    let track: Int
    @State private var draft: [Int] = []
    @State private var bars = 0

    private static let choices = [(0, "One pass"), (1, "1 bar"), (2, "2"), (4, "4"), (8, "8")]

    var body: some View {
        if let s = model.state, let g = s.grid {
            let run = g.running[track], label = draft.map { "\($0 + 1)" }.joined(separator: "-")
            let mine = RemoteGrid.Sequence(label: label, bars: bars)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Sequences · \(s.tracks[track].name)").font(.lg(size: 18, weight: .bold)).lgFit()
                    Spacer()
                    if run != nil { ToolChip(title: "Stop following it", icon: "stop.fill") { send("stop", nil) } }
                }
                list("Favorites", g.favorites[track], run, saved: true)
                list("Suggested: the ones that link best", g.suggested[track], run, saved: false)
                Divider()
                Text("Make one: tap the scenes in order").font(.lg(size: 13, weight: .semibold)).foregroundColor(PadColor.secondary)
                HStack(spacing: 5) {
                    ForEach(0..<8, id: \.self) { sc in
                        let ready = s.slots[track][sc].status == "ready"
                        ToolChip(title: "\(sc + 1)") { if draft.count < ColumnSequencer.maxSteps { draft.append(sc) } }
                            .disabled(!ready).opacity(ready ? 1 : 0.3)
                    }
                }
                HStack {
                    Text(draft.isEmpty ? "at least two steps" : label)
                        .font(.lg(size: 20, weight: .semibold).monospacedDigit()).lgFit(min: 0.5)
                        .foregroundColor(draft.isEmpty ? PadColor.secondary : PadColor.text)
                    Spacer()
                    Button { if !draft.isEmpty { draft.removeLast() } } label: { Image(systemName: "delete.left").font(.lgIcon(size: 20)).frame(width: 44, height: 40) }
                        .buttonStyle(.plain).disabled(draft.isEmpty).accessibilityLabel("Delete the last step")
                }
                HStack(spacing: 5) {
                    Text("Each step").font(.lg(size: 13)).foregroundColor(PadColor.secondary)
                    ForEach(Self.choices, id: \.0) { c in ToolChip(title: c.1, on: bars == c.0, tint: PadColor.solo) { bars = c.0 } }
                }
                HStack(spacing: 8) {
                    ToolChip(title: "Play", icon: "play.fill", on: run?.sequence == mine) { send("toggle", mine) }
                    ToolChip(title: "Save to favorites", icon: "star") { send("add", mine) }
                }
                .disabled(draft.count < 2).opacity(draft.count < 2 ? 0.4 : 1)
            }
            .padding(18)
            .frame(width: 500)
            .foregroundColor(PadColor.text)
            .background(PadColor.background)
        }
    }

    @ViewBuilder private func list(_ title: String, _ all: [RemoteGrid.Sequence], _ run: RemoteGrid.Run?, saved: Bool) -> some View {
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.lg(size: 13, weight: .semibold)).foregroundColor(PadColor.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(all, id: \.self) { q in
                            HStack(spacing: 0) {
                                ToolChip(title: q.label + (q.bars > 0 ? " (\(q.bars) bar)" : ""), on: run?.sequence == q) { send("toggle", q) }
                                Button { send(saved ? "remove" : "add", q) } label: {
                                    Image(systemName: saved ? "star.fill" : "star").font(.lgIcon(size: 14)).frame(width: 34, height: 40)
                                        .foregroundColor(saved ? PadColor.queued : PadColor.secondary).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityLabel(saved ? "Remove from favorites" : "Save to favorites")
                            }
                        }
                    }
                }
            }
        }
    }

    private func send(_ what: String, _ q: RemoteGrid.Sequence?) {
        model.send(.param(target: "seq/\(track)/\(what)" + (q.map { "/" + $0.label } ?? ""), value: Double(q?.bars ?? 0)))
    }
}
