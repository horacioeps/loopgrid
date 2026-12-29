import LoopGridCore
import SwiftUI

/// HEADPHONES (⌃Ñ): where the main goes out, where the headphones and what is sent to them.
struct PhonesButton: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        let busy = session.phonesSlot != nil || session.phonesTracks.contains(true)
        Button { keys.toggle(.outputs, model: model) } label: {
            Image(systemName: "headphones").font(.lg(size: 12)).foregroundColor(busy ? PhonesMark.color : nil)
        }
        .buttonStyle(BarButtonStyle(on: keys.panel == .outputs))
        .keyHintBelow(.ui("outputs"))
        .lgAnchor("outputs")
        .accessibilityLabel("Headphones")
        .lgHelp("Headphones: choose where the main sound comes out and where the sound only you want to hear does. Blue means something is being sent to them.")
    }
}

enum PhonesMark {
    static let color = Color(hue: 0.55, saturation: 0.6, brightness: 1)
}

/// Each column's one, next to M, S and FX.
struct TrackPhonesButton: View {
    @ObservedObject var session: SessionController
    let track: Int

    var body: some View {
        let on = session.phonesTracks[track]
        Button { session.setPhones(track, !on) } label: {
            Image(systemName: "headphones").font(.lg(size: 9, weight: .semibold))
                .frame(width: lgs(23), height: lgs(18))
                .background(on ? PhonesMark.color : Palette.panel)
                .foregroundColor(on ? .black : Palette.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Column \(track + 1) to the headphones")
        .lgHelp("This column, only in the headphones: it stops coming out of the speakers. Choose the device in ⌃Ñ.")
        .lgManual("auriculares")
    }
}

struct OutputsPanel: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var router: OutputRouter
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Headphones")
            row("Speakers: what everyone hears") { picker("out.main", router.mainUID) { router.setMain($0) } }
            row("Headphones: what only you hear") { picker("out.phones", router.phonesUID) { router.setPhones($0) } }
            Text(state).font(.lg(size: 11)).foregroundColor(router.problem != nil || sameByChoice ? Palette.queued : Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Group {
                row("Headphone volume") {
                    chip("out.vol-", "−")
                    Text("\(Int((router.volume * 100).rounded()))%").font(.lg(size: 12).monospacedDigit()).frame(width: lgs(46))
                    chip("out.vol+", "+")
                }
                row("Reach your ears at the same time") { chip("out.align", router.aligned ? "Yes" : "No", on: router.aligned) }
                row(wait) {
                    chip("out.trim-", "−")
                    Text("\(router.trimMs) ms").font(.lg(size: 12).monospacedDigit()).frame(width: lgs(56))
                    chip("out.trim+", "+")
                }
                .opacity(router.aligned ? 1 : 0.5)
            }
            .opacity(router.separate ? 1 : 0.5)
            Divider()
            Text("Columns sent to the headphones").foregroundColor(Palette.secondary)
            ForEach(0..<2, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(r * 4..<r * 4 + 4, id: \.self) { t in
                        Button { keys.perform(.ui("out.track.\(t)"), model: model) } label: {
                            HStack(spacing: 4) { Text(session.mix[t].title).lineLimit(1); Spacer(minLength: 0); KeyHint(.ui("out.track.\(t)")) }
                                .frame(maxWidth: .infinity).barChip(on: session.phonesTracks[t])
                        }
                        .buttonStyle(.plain).lgHelp(ControlHelp.text("out.track."))
                    }
                }
            }
            row("Single clip: " + (session.phonesSlot.map { SlotInfo.displayName(session.slot($0).name) } ?? "none")) { chip("out.none", "Remove all") }
            Text("To hear a clip before launching it: hover over it and press its headphones, or ↓, the clip and H.")
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.lg(size: 12))
        .padding(14)
        .frame(width: lgs(540))
        .foregroundColor(Palette.text)
        .background(Palette.background)
        .lgManual("auriculares")
    }

    /// Chose some headphones, but the Mac output is already them (happens on connecting AirPods).
    private var sameByChoice: Bool { !router.phonesUID.isEmpty && router.phonesDevice != nil && router.phonesDevice == router.mainDevice }

    private var state: String {
        if let p = router.problem { return p }
        if sameByChoice { return "Both outputs are now the same device, so everything plays together. Under “Speakers”, choose the MacBook's." }
        return router.separate ? "They are separate." : "Both on the same device: everything plays together, as always."
    }

    private var wait: String {
        let w = router.waitMs
        return "Adjust by ear" + (w.main > 0 ? " (the speakers wait \(w.main) ms)" : w.phones > 0 ? " (the headphones wait \(w.phones) ms)" : "")
    }

    private func picker(_ id: String, _ uid: String, _ pick: @escaping (String) -> Void) -> some View {
        Menu {
            Button(router.name("")) { pick("") }
            Divider()
            ForEach(router.devices) { d in Button(d.name + (d.bluetooth ? " · Bluetooth" : "")) { pick(d.uid) } }
        } label: {
            HStack(spacing: 4) { Text(router.name(uid)).lineLimit(1); KeyHint(.ui(id)) }.barChip()
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .lgHelp(ControlHelp.text(id))
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            control()
        }
        .frame(height: lgs(24))
    }

    private func chip(_ id: String, _ title: String, on: Bool = false) -> some View {
        Button { keys.perform(.ui(id), model: model) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip(on: on) }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }
}

extension AppModel {
    /// One single clip at a time, from whichever deck.
    func toggleListen(_ id: SlotID) {
        let mine = visibleSession, same = mine.phonesSlot == id
        eachDeck { $0.listen(nil) }
        if !same { mine.listen(id) }
    }

    func performOutputs(_ id: String) {
        if let t = KeyboardMap.index(id, "out.track.") {
            visibleSession.setPhones(t, !visibleSession.phonesTracks[t])
            return
        }
        if id == "out.none" {
            eachDeck { s in
                s.listen(nil)
                for t in 0..<SessionController.tracks { s.setPhones(t, false) }
            }
            return
        }
        guard let r = outputs else { return }
        switch id {
        case "out.main": r.cycle(phones: false)
        case "out.phones": r.cycle(phones: true)
        case "out.vol-": r.setVolume(r.volume - 0.05)
        case "out.vol+": r.setVolume(r.volume + 0.05)
        case "out.align": r.setAligned(!r.aligned)
        case "out.trim-": r.setTrim(r.trimMs - 5)
        case "out.trim+": r.setTrim(r.trimMs + 5)
        default: break
        }
    }
}
