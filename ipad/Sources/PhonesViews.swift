import LoopGridCore
import LoopGridRemote
import SwiftUI

// Headphones and clones on the iPad.

/// Last column of SELECT: listen to the marked clip in the headphones, and its clones (real or which one). Making
/// new clones needs the Mac: the button only shows when the one that plays is a Mac.
struct ClipColumn: View {
    @ObservedObject var model: PadModel
    let state: RemoteState

    var body: some View {
        let cells = model.selection.cells
        let slots = cells.map { state.slots[$0.track][$0.scene] }
        let labels = slots.compactMap(\.variants).first ?? []
        VStack(spacing: 5) {
            let one = cells.count == 1 && slots[0].status == "ready" ? cells[0] : nil
            let on = one.map { state.listening == [$0.track, $0.scene] } ?? false
            button("LISTEN", icon: "headphones", on: on) {
                if let c = one { model.send(.param(target: "clip/\(c.track)/\(c.scene)/listen", value: on ? 0 : 1)) }
            }
            .disabled(one == nil).opacity(one == nil ? 0.4 : 1)
            .accessibilityIdentifier("listen")
            if labels.count > 1 {
                ForEach(Array(labels.enumerated()), id: \.offset) { i, name in
                    let now = slots.allSatisfy { $0.variants == nil || $0.variant == i }
                    TouchButton {
                        for (c, s) in zip(cells, slots) where s.variants.map({ i < $0.count }) == true {
                            model.send(.param(target: "clip/\(c.track)/\(c.scene)/variant", value: Double(i)))
                        }
                    } label: {
                        Text(EnglishNames.clone(name)).font(.lg(size: 12, weight: now ? .heavy : .semibold)).lgFit(min: 0.7)
                            .frame(width: 118, height: 27)
                            .background(now ? PadColor.queued : PadColor.panel)
                            .foregroundColor(now ? .black : PadColor.text)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .accessibilityIdentifier("clone-\(i)")
                }
            } else if slots.contains(where: { $0.clone == "busy" }) {
                HStack(spacing: 6) { ProgressView(); Text("Cloning…").font(.lg(size: 13, weight: .semibold)) }
                    .frame(width: 118, height: 40)
            } else if slots.contains(where: { $0.clone == "can" }) {
                button("CLONE", icon: "square.on.square") {
                    for (c, s) in zip(cells, slots) where s.clone == "can" {
                        model.send(.param(target: "clip/\(c.track)/\(c.scene)/clone", value: 1))
                    }
                }
                .accessibilityIdentifier("clone")
            }
        }
        .frame(width: 118)
    }

    private func button(_ title: String, icon: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        TouchButton(action: action) {
            Label(title, systemImage: icon).font(.lg(size: 13, weight: .bold)).lgFit()
                .frame(width: 118, height: 40)
                .background(on ? PadColor.solo : PadColor.panel)
                .foregroundColor(on ? .black : PadColor.text)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// How the device's only output is used, remembered between songs.
enum PhonesSettings {
    static var split: Bool {
        get { UserDefaults.standard.bool(forKey: "phonesSplit") }
        set { UserDefaults.standard.set(newValue, forKey: "phonesSplit") }
    }
    static var volume: Double {
        get { UserDefaults.standard.object(forKey: "phonesVolume") as? Double ?? 0.8 }
        set { UserDefaults.standard.set(newValue, forKey: "phonesVolume") }
    }
}

extension LocalEngine {
    func applyPhones() {
        host?.phones.setVolume(Float(PhonesSettings.volume * PhonesSettings.volume))
        host?.setSplit(PhonesSettings.split)
    }
}

/// Which columns go to the headphones; in Standalone, also the split cable and its volume.
struct PhonesSheet: View {
    @ObservedObject var model: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var split = PhonesSettings.split
    @State private var volume = PhonesSettings.volume

    static func menuTitle(_ model: PadModel) -> String {
        let n = (0...1).compactMap { model.deckState($0)?.phones?.filter { $0 }.count }.reduce(0, +)
        return n == 0 ? "Headphones…" : "Headphones (\(n) \(n == 1 ? "column" : "columns"))…"
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.mode == .standalone {
                    Section {
                        Toggle("DJ split cable", isOn: $split)
                            .onChange(of: split) { _, on in
                                PhonesSettings.split = on
                                model.localEngine?.applyPhones()
                            }
                        HStack {
                            Text("Headphone volume")
                            Slider(value: $volume, in: 0...1)
                                .onChange(of: volume) { _, v in
                                    PhonesSettings.volume = v
                                    model.localEngine?.applyPhones()
                                }
                            Text("\(Int((volume * 100).rounded()))%").monospacedDigit().frame(width: 52, alignment: .trailing)
                        }
                        .disabled(!split)
                    } header: { Text("Output") } footer: {
                        Text("The \(Device.name) has a single output. With a DJ split cable, the left side goes to the speakers and the right side to your headphones, both in mono. Without the cable, leave it off: everything plays together, in stereo. ● REC always records the stereo mix, without what you hear in the headphones.")
                    }
                } else {
                    Section { Text("The sound goes to the headphones chosen on the Mac, in its Headphones panel.").foregroundColor(.secondary) }
                }
                ForEach(0..<2, id: \.self) { d in
                    if let st = model.deckState(d), let on = st.phones {
                        Section {
                            ForEach(0..<8, id: \.self) { t in
                                Toggle("\(t + 1) · \(st.tracks[t].name)", isOn: Binding(
                                    get: { on[t] }, set: { model.send(.param(target: "phones/\(t)", value: $0 ? 1 : 0), deck: d) }))
                            }
                        } header: { Text("Only in the headphones · deck \(d == 0 ? "A" : "B")") }
                    }
                }
                if !Device.isPhone { Section {
                    Text("To hear one clip before launching it: SELECT, tap the clip and press LISTEN.").foregroundColor(.secondary)
                } }
            }
            .navigationTitle("Headphones")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}
