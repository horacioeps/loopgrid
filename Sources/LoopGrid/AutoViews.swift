import LoopGridCore
import LoopGridRemote
import LoopGridPadsUI
import SwiftUI

/// AUTO on the Mac: a row above the grid. When on, LoopGrid plays the session on its own
/// in 8-bar phrases; the meta-buttons guide it and the stars teach it what you like.
struct AutoBar: View {
    @ObservedObject var auto: AutoConductor
    let live: LiveState

    var body: some View {
        if auto.on {
            // In a single row if it fits; if not, the learning knobs below.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { button; guide; learn; Spacer(minLength: 0) }.frame(height: lgs(22))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) { button; guide; Spacer(minLength: 0) }.frame(height: lgs(22))
                    HStack(spacing: 6) { learn; Spacer(minLength: 0) }.frame(height: lgs(22))
                }
            }
        } else {
            HStack(spacing: 6) {
                button
                Text(auto.message ?? "LoopGrid plays by itself; you guide it with the buttons and give it stars")
                    .foregroundColor(auto.message == nil ? Palette.secondary : Palette.failed)
                Spacer(minLength: 0)
            }
            .frame(height: lgs(22))
        }
    }

    @ViewBuilder private var button: some View {
        Button { auto.setOn(!auto.on) } label: {
            Text("AUTO")
                .font(.lg(size: 11, weight: .heavy))
                .frame(width: lgs(52), height: lgs(20))
                .background(auto.on ? Palette.playing : Palette.panel)
                .foregroundColor(auto.on ? .black : Palette.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp("AUTO (0): LoopGrid plays the session by itself, in 8-bar phrases. Whatever you launch or stop by hand is respected until the end of the phrase. Turning it off stops nothing.")
        KeyHint(.auto)
    }

    @ViewBuilder private var guide: some View {
        AutoPhrase(auto: auto, live: live)
        meta("−", key: .autoNudge(-1), help: "Less intensity in the next phrases", lit: auto.bias < -0.01) { auto.nudge(-1) }
        meta("+", key: .autoNudge(1), help: "More intensity in the next phrases", lit: auto.bias > 0.01) { auto.nudge(1) }
        meta("Hold still", key: .autoHold, help: "The next phrase repeats what's playing (again: undo)", lit: auto.hold) { auto.holdToggle() }
        meta("Change now", key: .autoChange, help: "New phrase on the next bar", lit: false) { auto.changeNow() }
        meta("Drop", key: .autoDrop, help: "Drop: everything comes in at once on the next bar", lit: false) { auto.drop() }
        meta("Break", key: .autoBreak, help: "Break: on the next bar only the base stays, to take a breath", lit: false) { auto.breakdown() }
    }

    @ViewBuilder private var learn: some View {
        meta(auto.barsPerPhrase == 8 ? "Slower" : "Every \(auto.barsPerPhrase)", key: .ui("auto.slower"),
             help: "Changes less often: phrases of 8, 16 or 32 bars, and back to 8", lit: auto.barsPerPhrase != 8) { auto.slower() }
        meta("Try", key: .ui("auto.explore"), help: "Tries new transitions between the clips with most stars; rate them and it learns", lit: auto.exploring) { auto.exploreToggle() }
        KeyHint(.autoStar(-1), suffix: "−★")
            .padding(.leading, 6)
        Stars(value: auto.stars) { auto.rate($0) }
        KeyHint(.autoStar(1), suffix: "+★")
        if let m = auto.message { Text(m).foregroundColor(Palette.queued).lineLimit(1) }
        if auto.manual.contains(true) {
            Text("by hand: " + auto.manual.enumerated().filter(\.element).map { "\($0.offset + 1)" }.joined(separator: " "))
                .foregroundColor(Palette.queued)
                .lgHelp("Tracks you have touched: AUTO leaves them alone until the end of the phrase")
        }
    }

    private func meta(_ title: String, key: KeyboardMap.Action, help: String, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                KeyHint(key)
            }
                .font(.lg(size: 11, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minWidth: lgs(26))
                .frame(height: lgs(20))
                .background(lit ? Palette.queued : Palette.panel)
                .foregroundColor(lit ? .black : Palette.text)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp(help)
    }
}

/// Section, bar within the phrase and intensity. Only this view follows the clock.
struct AutoPhrase: View {
    @ObservedObject var auto: AutoConductor
    @ObservedObject var live: LiveState

    var body: some View {
        let bar = max(1, min(auto.barsPerPhrase, Int((live.beat - auto.phraseStartBeat) / 4) + 1))
        HStack(spacing: 6) {
            Text(RemoteAuto.sectionName(auto.section.rawValue))
                .font(.lg(size: 11, weight: .semibold))
                .frame(width: lgs(44), alignment: .leading)
            Text("\(bar)/\(auto.barsPerPhrase)")
                .font(.lg(size: 11).monospacedDigit())
                .foregroundColor(Palette.secondary)
                .frame(width: lgs(26), alignment: .leading)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(Palette.panel)
                RoundedRectangle(cornerRadius: 2).fill(Palette.playing)
                    .frame(width: lgs(60) * max(0.04, auto.intensity))
            }
            .frame(width: lgs(60), height: lgs(6))
            .lgHelp("Phrase intensity: \(Int(auto.intensity * 100))%")
        }
        .padding(.horizontal, 4)
    }
}

/// Five stars: they rate what is playing (it is saved and AUTO takes it into account).
struct Stars: View {
    let value: Int
    let rate: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Button { rate(n) } label: {
                    Image(systemName: n <= value ? "star.fill" : "star")
                        .font(.lg(size: 12))
                        .foregroundColor(n <= value ? Palette.queued : Palette.secondary)
                        .frame(width: lgs(18), height: lgs(20))
                }
                .buttonStyle(.plain)
                .lgHelp("Give \(n) star\(n == 1 ? "" : "s") to what's playing. AUTO learns from your ratings.")
            }
        }
    }
}

/// To the right of the song parts: SELECT with keyboard (⇥) and a clip's menu (↓), both with their key.
struct GridKeysButtons: View {
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        HStack(spacing: 6) {
            button("SELECT", key: "select", on: keys.panel == .select, help: "SELECT: mark several clips to launch them, stop them and add effects to them all at once. Each clip's key marks it.") {
                keys.toggle(.select)
            }
            button("Clip menu", key: "clipMenu", on: keys.panel == .clipPick, help: "A clip's right-click options, from the keyboard: press the clip's key next.") {
                keys.toggle(.clipPick)
            }
        }
    }

    private func button(_ title: String, key: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                KeyHint(.ui(key))
            }
            .font(.lg(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .frame(height: lgs(20))
            .background(on ? Palette.queued : Palette.panel)
            .foregroundColor(on ? .black : Palette.text)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .lgHelp(help)
    }
}
