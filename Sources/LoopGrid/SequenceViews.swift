import LoopGridCore
import SwiftUI

/// Above each column: its favorite sequences, those LoopGrid suggests (dimmer) and "+" to
/// make a new one (⌃1…⌃8). While a fade between two clips of the column lasts, its crossfader.
struct SequenceStrip: View {
    @ObservedObject var session: SessionController
    let track: Int

    var body: some View {
        HStack(spacing: 2) {
            if let m = session.clipMorph.state, m.track == track {
                Text("\(m.path[0] + 1)").font(.lg(size: 9).monospacedDigit())
                Slider(value: Binding(get: { m.x }, set: { session.clipMorph.setPosition($0) }), in: 0...1) { editing in
                    if !editing { session.clipMorph.release() }
                }
                .controlSize(.mini)
                .lgHelp("Fade from scene \(m.path[0] + 1) to \(m.target + 1)\(m.bridge.map { ", through \($0 + 1)" } ?? ""). Move it by hand; when you let go it carries on by itself")
                Text("\(m.target + 1)").font(.lg(size: 9).monospacedDigit())
                Button { session.clipMorph.cancel() } label: { Image(systemName: "xmark").font(.lg(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).foregroundColor(Palette.secondary).lgHelp("Cancels the fade.")
            } else {
                let seq = session.sequences, mine = seq.favorites[track], run = seq.running[track]
                let extra = seq.suggestions(track).filter { !mine.contains($0) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        // The one playing goes first: that way it is always visible.
                        if let r = run { chip(r.sequence, run: r, saved: mine.contains(r.sequence)) }
                        ForEach(mine.filter { $0 != run?.sequence }, id: \.self) { chip($0, run: nil, saved: true) }
                        ForEach(extra.filter { $0 != run?.sequence }, id: \.self) { chip($0, run: nil, saved: false) }
                    }
                }
                Spacer(minLength: 0)
                Button { KeyboardMap.shared.openSequence(track, session: session) } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "plus").font(.lg(size: 8, weight: .bold))
                        KeyHint(.ui("seq.open.\(track)"))
                    }
                    .frame(minWidth: lgs(16), minHeight: lgs(16)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundColor(Palette.secondary)
                .lgHelp("Sequences of this column: make one, save it or play it")
            }
        }
        .padding(.horizontal, 2)
        .frame(minWidth: cellWidth, idealWidth: cellWidth, maxWidth: .infinity, minHeight: lgs(18), maxHeight: lgs(18))
        .lgAnchor("seq.\(track)")
    }

    private func chip(_ s: ColumnSequence, run: ColumnSequencer.Run?, saved: Bool) -> some View {
        Button { session.sequences.toggle(s, track: track) } label: {
            SequenceLabel(sequence: s, step: run?.step)
                .padding(.horizontal, 4)
                .frame(height: lgs(16))
                .background(RoundedRectangle(cornerRadius: 3).fill(run != nil ? Palette.playing : saved ? Palette.clip : Palette.panel))
                .foregroundColor(run != nil ? .black : saved ? Palette.text : Palette.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .lgHelp((saved ? "Favorite" : "Suggested") + ": scenes \(s.label), \(SequencePanel.barsTitle(s.bars)). Click: play it or remove it")
        .contextMenu {
            Button(saved ? "Remove from favorites" : "Save to favorites") {
                saved ? session.sequences.remove(s, track: track) : session.sequences.add(s, track: track)
            }
        }
    }
}

/// "1-1-3-4", with the playing step underlined.
struct SequenceLabel: View {
    let sequence: ColumnSequence
    var step: Int?

    var body: some View {
        sequence.steps.indices.reduce(Text("")) { t, i in
            t + Text(i == 0 ? "" : "-") + Text("\(sequence.steps[i] + 1)").underline(i == step).fontWeight(i == step ? .heavy : .medium)
        }
        .font(.lg(size: 10).monospacedDigit())
        .lineLimit(1)
    }
}

/// A column's panel: type the sequence (1-8), listen (⏎) and save (G).
struct SequencePanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    let track: Int

    static let barChoices = [0, 1, 2, 4, 8]
    static func barsTitle(_ b: Int) -> String { b == 0 ? "one pass of each clip" : b == 1 ? "1 bar per step" : "\(b) bars per step" }

    var body: some View {
        let seq = session.sequences, draft = keys.draft, run = seq.running[track]
        let saved = draft.map { seq.favorites[track].contains($0) } ?? false
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Sequence · \(session.mix[track].title)")
            HStack(spacing: 4) {
                ForEach(0..<SessionController.scenes, id: \.self) { s in
                    let ready = session.slot(SlotID(track: track, scene: s)).status == .ready
                    Button { act("seq.step.\(s)") } label: {
                        VStack(spacing: 2) {
                            Text("\(s + 1)").font(.lg(size: 13, weight: .semibold))
                            KeyHint(.ui("seq.step.\(s)"))
                        }
                        .frame(width: lgs(40), height: lgs(38))
                        .background(RoundedRectangle(cornerRadius: 4).fill(Palette.clip))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.35)
                    .lgHelp(ready ? "Adds to the sequence “\(SlotInfo.displayName(session.slot(SlotID(track: track, scene: s)).name))”, the clip in scene \(s + 1)." : "Scene \(s + 1) is empty in this column.")
                }
            }
            HStack(spacing: 8) {
                Text(keys.seqDraft.isEmpty ? "Press the scenes in order (at least two)" : keys.seqDraft.map { "\($0 + 1)" }.joined(separator: " - "))
                    .font(.lg(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundColor(keys.seqDraft.isEmpty ? Palette.secondary : Palette.text)
                Spacer(minLength: 0)
                button("seq.back", "Delete last", enabled: !keys.seqDraft.isEmpty)
            }
            .padding(.horizontal, 8).frame(height: lgs(30))
            .background(RoundedRectangle(cornerRadius: 4).fill(Palette.panel))
            HStack(spacing: 8) {
                button("seq.play", run != nil && run?.sequence == draft ? "Stop following it" : "Play", enabled: draft != nil, on: run != nil && run?.sequence == draft)
                button("seq.save", saved ? "Remove from favorites" : "Save to favorites", enabled: draft != nil, on: saved)
            }
            HStack(spacing: 8) {
                Text("Each step lasts").font(.lg(size: 11)).foregroundColor(Palette.secondary)
                button("seq.bars", Self.barsTitle(keys.seqBars))
            }
            list("Favorites", seq.favorites[track], "seq.fav.")
            list("Suggested (the column's best transitions)", seq.suggestions(track), "seq.sug.")
        }
        .padding(14)
        .frame(width: lgs(460))
        .foregroundColor(Palette.text)
        .background(Palette.background)
    }

    private func act(_ id: String) { keys.performSequence(id, track, session: session) }

    @ViewBuilder private func list(_ title: String, _ all: [ColumnSequence], _ prefix: String) -> some View {
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.lg(size: 11, weight: .semibold)).foregroundColor(Palette.secondary)
                HStack(spacing: 6) {
                    ForEach(Array(all.enumerated()), id: \.offset) { i, s in
                        let on = session.sequences.running[track]?.sequence == s
                        Button { act(prefix + "\(i)") } label: {
                            HStack(spacing: 4) {
                                SequenceLabel(sequence: s, step: on ? session.sequences.running[track]?.step : nil)
                                KeyHint(.ui(prefix + "\(i)"))
                            }
                            .padding(.horizontal, 6).frame(height: lgs(22))
                            .background(RoundedRectangle(cornerRadius: 4).fill(on ? Palette.playing : Palette.clip))
                            .foregroundColor(on ? .black : Palette.text)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).fixedSize()
                        .lgHelp(ControlHelp.text(prefix))
                    }
                }
            }
        }
    }

    private func button(_ id: String, _ title: String, enabled: Bool = true, on: Bool = false) -> some View {
        Button { act(id) } label: {
            HStack(spacing: 5) {
                Text(title).font(.lg(size: 11, weight: .semibold)).lineLimit(1)
                KeyHint(.ui(id))
            }
            .padding(.horizontal, 8).frame(height: lgs(24))
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? Palette.playing : Palette.panel))
            .foregroundColor(on ? .black : Palette.text)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.45).fixedSize()
        .lgHelp(ControlHelp.text(id))
    }
}

extension KeyboardMap {
    /// What is being typed in the sequence panel, if it is already valid (two steps or more).
    var draft: ColumnSequence? { seqDraft.count >= 2 ? ColumnSequence(steps: seqDraft, bars: seqBars) : nil }

    /// Opens with the one playing in the column, to change it; if none is playing, blank.
    func openSequence(_ t: Int, session: SessionController) {
        if panel == .sequence(t) { panel = nil; return }
        let r = session.sequences.running[t]?.sequence
        seqDraft = r?.steps ?? []
        seqBars = r?.bars ?? 0
        panel = .sequence(t)
    }

    func performSequence(_ id: String, _ t: Int, session: SessionController) {
        let seq = session.sequences
        func use(_ list: [ColumnSequence], _ i: Int) {
            guard list.indices.contains(i) else { return }
            seqDraft = list[i].steps
            seqBars = list[i].bars
            seq.toggle(list[i], track: t)
        }
        if let s = Self.index(id, "seq.step.") {
            guard session.slot(SlotID(track: t, scene: s)).status == .ready, seqDraft.count < ColumnSequencer.maxSteps else { return }
            seqDraft.append(s)
        } else if let i = Self.index(id, "seq.fav.") {
            use(seq.favorites[t], i)
        } else if let i = Self.index(id, "seq.sug.") {
            use(seq.suggestions(t), i)
        } else {
            switch id {
            case "seq.back": if !seqDraft.isEmpty { seqDraft.removeLast() }
            case "seq.play": if let d = draft { seq.toggle(d, track: t) }
            case "seq.save": if let d = draft { seq.favorites[t].contains(d) ? seq.remove(d, track: t) : seq.add(d, track: t) }
            case "seq.bars": seqBars = Self.cycle(SequencePanel.barChoices, current: { $0 == seqBars }) ?? 0
            default: break
            }
        }
    }
}
