import AppKit
import LoopGridCore
import LoopGridRemote
import LoopGridPadsUI
import SwiftUI

/// SELECT on the Mac: ⌘-click (or ⇧-click) on cells marks them, one per track; the bar that
/// appears above the grid acts on all of them at once. Esc clears.
extension AppModel {
    func toggleSelect(_ id: SlotID) {
        group(selection.toggle(track: id.track, scene: id.scene))
    }

    /// The selection's commands go to the chosen deck, by the same path as the iPad's.
    func group(_ commands: [GroupCommand]) {
        for c in commands { applyVisible(.group(c)) }
    }
}

struct SelectionBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        let keyboard = keys.panel == .select
        // In one row if it fits; if not (large text, painted keys), in two.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                selectAndPlay
                Divider().frame(height: lgs(18))
                variation
                Divider().frame(height: lgs(18))
                effects
                Spacer(minLength: 0)
                clear
            }
            .frame(height: lgs(28))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    selectAndPlay
                    Divider().frame(height: lgs(18))
                    variation
                    Spacer(minLength: 0)
                }
                .frame(height: lgs(28))
                HStack(spacing: 8) {
                    effects
                    Spacer(minLength: 0)
                    clear
                }
                .frame(height: lgs(28))
            }
        }
        .padding(.horizontal, 8)
        .background(Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Palette.queued, lineWidth: keyboard ? 1.5 : 0))
    }

    @ViewBuilder private var selectAndPlay: some View {
        let sel = model.selection
        let keyboard = keys.panel == .select
        Button { keys.toggle(.select, model: model) } label: {
            Text("SELECT · \(sel.count) \(sel.count == 1 ? "clip" : "clips")")
                .font(.lg(size: 11, weight: .bold))
                .foregroundColor(keyboard ? .black : Palette.queued)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3).fill(keyboard ? Palette.queued : Color.clear))
                .fixedSize()
        }
        .buttonStyle(.plain)
        .lgHelp(keyboard ? "With the keyboard: a clip's key marks or unmarks it (⇥ or esc to finish)"
                       : "The marked clips, to control them together. Click or ⇥: mark more with the keyboard.")
        KeyHint(.ui("select"))
        Button("Launch") { model.group(model.selection.launch()) }
            .fixedSize()
            .lgHelp("Launch together, on the same bar")
        KeyHint(.ui("sel.launch"))
        Button("Stop") { model.group(model.selection.stop()) }
            .fixedSize()
            .lgHelp("Stop their tracks on the same bar (and remove the variation)")
        KeyHint(.ui("sel.stop"))
    }

    @ViewBuilder private var variation: some View {
        MacHoldButton(title: "VARY", active: model.selection.held) { model.group(model.selection.hold($0)) }
            .fixedSize()
            .lgHelp("Press and hold: the marked clips do the chosen variation; on release they go back to normal.")
        KeyHint(.ui("sel.vary"))
        Toggle("Hold", isOn: Binding(get: { model.selection.latched }, set: { model.group(model.selection.setLatched($0)) }))
            .toggleStyle(.button)
            .fixedSize()
            .lgHelp("The variation goes on without pressing, until you remove it")
        KeyHint(.ui("sel.latch"))
        Picker("", selection: Binding(get: { session.performMode.rawValue },
                                      set: { session.setPerformMode(PerformMode(rawValue: $0) ?? .stutter) })) {
            ForEach(PerformCatalog.all) { Text($0.title).tag($0.id) }
        }
        .labelsHidden()
        .frame(width: lgs(180))
        .lgHelp("What VARY does with the clips (the same as STUTTER on the iPad).")
        KeyHint(.ui("sel.mode-"))
        KeyHint(.ui("sel.mode+"))
        Picker("", selection: Binding(get: { session.stutterDivision }, set: { session.setStutterDivision($0) })) {
            ForEach(Self.sizes, id: \.0) { Text($0.1).tag($0.0) }
        }
        .labelsHidden()
        .frame(width: lgs(64))
        .lgHelp("Size of the piece that repeats: from half a bar to a thirty-second note")
        KeyHint(.ui("sel.size"))
    }

    @ViewBuilder private var effects: some View {
        ForEach(0..<2, id: \.self) { i in
            Picker("", selection: Binding(get: { model.selection.fxKinds[i] },
                                          set: { model.group(model.selection.setEffect(i, kind: $0)) })) {
                ForEach(EffectCatalog.all, id: \.id) { Text($0.title).tag($0.id) }
            }
            .labelsHidden()
            .frame(width: lgs(96))
            .lgHelp("Effect added to all the marked tracks at once.")
            KeyHint(.ui("sel.fx\(i)"))
            Slider(value: Binding(get: { model.selection.fxAmounts[i] }, set: { model.group(model.selection.setAmount(i, $0)) }),
                   in: 0...1)
                .frame(width: lgs(76))
                .lgHelp("The same effect, with the same knob, on the marked tracks")
            KeyHint(.ui("sel.amount\(i)-"))
            KeyHint(.ui("sel.amount\(i)+"))
        }
    }

    @ViewBuilder private var clear: some View {
        Button("Clear") { model.group(model.selection.clear()) }
            .keyboardShortcut(.escape, modifiers: [])
            .fixedSize()
            .lgHelp("Unmarks all the clips.")
        if keys.panel == .select { KeyHint(.ui("sel.clear")) } else { MenuKeyHint(text: "esc") }
    }

    static let sizes: [(Double, String)] = [(2, "1/2"), (1, "1/4"), (0.5, "1/8"), (0.25, "1/16"), (0.125, "1/32")]
}

/// Button that reports press and release (the mouse held down).
struct MacHoldButton: View {
    let title: String
    let active: Bool
    let hold: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        Text(title)
            .font(.lg(size: 11, weight: .heavy))
            .padding(.horizontal, 10)
            .frame(height: lgs(20))
            .background(active ? Palette.queued : Color.lgShade(0.25))
            .foregroundColor(active ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !pressed { pressed = true; hold(true) }
                }
                .onEnded { _ in
                    pressed = false
                    hold(false)
                })
    }
}

/// Mark for a cell chosen in SELECT.
struct SelectedMark: View {
    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 3).stroke(Color.white, lineWidth: 2)
            Image(systemName: "checkmark.circle.fill")
                .font(.lg(size: 10))
                .foregroundStyle(.black, .white)
                .padding(2)
        }
        .allowsHitTesting(false)
    }
}
