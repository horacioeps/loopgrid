import LoopGridCore
import SwiftUI

/// Encima de cada columna: sus secuencias favoritas, las que sugiere LoopGrid (más apagadas) y «+» para
/// hacer una nueva (⌃1…⌃8). Mientras dura un fundido entre dos clips de la columna, su crossfader.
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
                .lgHelp("Fundido de la escena \(m.path[0] + 1) a la \(m.target + 1)\(m.bridge.map { ", pasando por la \($0 + 1)" } ?? ""). Muévelo a mano; al soltarlo sigue solo")
                Text("\(m.target + 1)").font(.lg(size: 9).monospacedDigit())
                Button { session.clipMorph.cancel() } label: { Image(systemName: "xmark").font(.lg(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).foregroundColor(Palette.secondary).lgHelp("Cancela el fundido.")
            } else {
                let seq = session.sequences, mine = seq.favorites[track], run = seq.running[track]
                let extra = seq.suggestions(track).filter { !mine.contains($0) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        // La que suena, delante: así se ve siempre.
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
                .lgHelp("Secuencias de esta columna: hacer una, guardarla o tocarla")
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
        .lgHelp((saved ? "Favorita" : "Sugerida") + ": escenas \(s.label), \(SequencePanel.barsTitle(s.bars)). Clic: tocarla o quitarla")
        .contextMenu {
            Button(saved ? "Quitar de favoritas" : "Guardar en favoritas") {
                saved ? session.sequences.remove(s, track: track) : session.sequences.add(s, track: track)
            }
        }
    }
}

/// «1-1-3-4», con el paso que suena subrayado.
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

/// El panel de una columna: se teclea la secuencia (1-8), se escucha (⏎) y se guarda (G).
struct SequencePanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    let track: Int

    static let barChoices = [0, 1, 2, 4, 8]
    static func barsTitle(_ b: Int) -> String { b == 0 ? "una vuelta de cada clip" : b == 1 ? "1 compás por paso" : "\(b) compases por paso" }

    var body: some View {
        let seq = session.sequences, draft = keys.draft, run = seq.running[track]
        let saved = draft.map { seq.favorites[track].contains($0) } ?? false
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Secuencia · \(session.mix[track].name)")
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
                    .lgHelp(ready ? "Añade a la secuencia «\(SlotInfo.displayName(session.slot(SlotID(track: track, scene: s)).name))», el clip de la escena \(s + 1)." : "La escena \(s + 1) está vacía en esta columna.")
                }
            }
            HStack(spacing: 8) {
                Text(keys.seqDraft.isEmpty ? "Pulsa las escenas en orden (mínimo dos)" : keys.seqDraft.map { "\($0 + 1)" }.joined(separator: " - "))
                    .font(.lg(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundColor(keys.seqDraft.isEmpty ? Palette.secondary : Palette.text)
                Spacer(minLength: 0)
                button("seq.back", "Borrar último", enabled: !keys.seqDraft.isEmpty)
            }
            .padding(.horizontal, 8).frame(height: lgs(30))
            .background(RoundedRectangle(cornerRadius: 4).fill(Palette.panel))
            HStack(spacing: 8) {
                button("seq.play", run != nil && run?.sequence == draft ? "Dejar de seguirla" : "Tocar", enabled: draft != nil, on: run != nil && run?.sequence == draft)
                button("seq.save", saved ? "Quitar de favoritas" : "Guardar en favoritas", enabled: draft != nil, on: saved)
            }
            HStack(spacing: 8) {
                Text("Cada paso dura").font(.lg(size: 11)).foregroundColor(Palette.secondary)
                button("seq.bars", Self.barsTitle(keys.seqBars))
            }
            list("Favoritas", seq.favorites[track], "seq.fav.")
            list("Sugeridas (las mejores transiciones de la columna)", seq.suggestions(track), "seq.sug.")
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
    /// Lo que se está escribiendo en el panel de secuencias, si ya vale (dos pasos o más).
    var draft: ColumnSequence? { seqDraft.count >= 2 ? ColumnSequence(steps: seqDraft, bars: seqBars) : nil }

    /// Se abre con la que suena en la columna, para cambiarla; si no suena ninguna, en blanco.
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
