import LoopGridRemote
import SwiftUI

/// Where the crossfader is live (0 = A … 1 = B), read from the meters: the iPad gets it from
/// `RemoteMeters.morph` and the Mac from the engine. Without it, the view uses the state snapshot (`RemoteTravel.fader`).
private struct MorphLiveKey: EnvironmentKey { static let defaultValue: (() -> Double?)? = nil }
public extension EnvironmentValues {
    var lgMorphLive: (() -> Double?)? {
        get { self[MorphLiveKey.self] }
        set { self[MorphLiveKey.self] = newValue }
    }
}

/// MORPHING: the crossfader, like on a DJ mixer. It goes from A (left) to B (right) through
/// the steps of the path (the marks). Alone, it advances with the bars; with a finger, the crossfade follows
/// the finger instantly. Released at A it stays at A; anywhere else it carries on by itself to B.
struct MorphFader: View {
    let travel: RemoteTravel
    let all: RemoteLandscapes
    let font: CGFloat
    let send: (RemoteCommand) -> Void
    @Environment(\.lgMorphLive) private var live
    /// With the finger on it: its position (and a moment after release, until the engine's arrives).
    @State private var drag: Double?
    @State private var releasedAt: Date?
    @State private var lastSent = -1.0

    private var steps: [RemoteTravel.Step] { travel.steps }

    private func name(_ s: RemoteTravel.Step?) -> String {
        s?.scape.flatMap { all.scape($0) }.map { "#\($0.number)" } ?? "now"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 20)) { ctx in
            let pos = position(ctx.date)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Label("MORPHING", systemImage: "slider.horizontal.below.rectangle")
                        .font(.system(size: font, weight: .bold))
                        .lgHelp("Morphing: what is playing gradually turns into the landscape you have chosen.")
                    Text(status(pos)).font(.system(size: font - 1).monospacedDigit()).foregroundColor(PadsColor.secondary)
                        .lineLimit(1)
                        .lgHelp("Which step it is on, and whether it moves by itself or you move it.")
                    Spacer(minLength: 0)
                    barsPicker
                    Button { send(RemoteTravel.stop) } label: {
                        Label("Stop", systemImage: "stop.fill").font(.system(size: font - 1, weight: .semibold))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Color.lgShade(0.25)).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .lgKey("morph.stop", .bottom, below: true)
                    .lgHelp("Keeps whatever is playing loudest now")
                }
                HStack(spacing: 10) {
                    end("A", name(steps.first), on: pos < 0.5)
                        .lgKey("morph.left", .bottom, suffix: "◀", below: true)
                        .lgHelp("A: the landscape you are leaving.")
                    track(pos)
                        .lgHelp("Drag to mix by hand: on the left A plays; on the right, B. When you let go it carries on to B by itself. The dots are the steps.")
                    end("B", name(steps.last), on: pos >= 0.5)
                        .lgKey("morph.right", .bottom, suffix: "▶", below: true)
                        .lgHelp("B: the landscape you are going to.")
                }
            }
        }
        .padding(10)
        .background(PadsColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func position(_ now: Date) -> Double {
        if let d = drag {
            // Just released: the finger's until the engine's catches up (or half a second passes).
            if let r = releasedAt {
                let engine = live?() ?? travel.fader
                if now.timeIntervalSince(r) > 0.5 || engine.map({ abs($0 - d) < 0.03 }) == true {
                    DispatchQueue.main.async { drag = nil; releasedAt = nil }
                }
            }
            return d
        }
        return max(0, min(1, live?() ?? travel.fader ?? 0))
    }

    private func status(_ pos: Double) -> String {
        let n = max(2, steps.count)
        let k = min(n - 1, Int((pos * Double(n - 1)).rounded()))
        let who = drag != nil || travel.hand == true ? "by hand" : "by itself, on the beat"
        return "step \(k + 1) of \(n) · \(who)"
    }

    private func end(_ side: String, _ label: String, on: Bool) -> some View {
        VStack(spacing: 1) {
            Text(side).font(.system(size: font - 3, weight: .bold)).foregroundColor(PadsColor.secondary)
            Text(label).font(.system(size: font, weight: .bold).monospacedDigit())
        }
        .frame(minWidth: font * 3.2)
        .padding(.vertical, 3)
        .background(on ? PadsColor.green.opacity(0.85) : Color.lgShade(0.2))
        .foregroundColor(on ? .black : PadsColor.text)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// The rail with a mark per step, the part travelled in green and the knob.
    private func track(_ pos: Double) -> some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let knob = CGSize(width: max(18, font * 1.5), height: min(h, font * 2.6))
            let usable = max(1, w - knob.width)
            let n = max(2, steps.count)
            ZStack(alignment: .leading) {
                Capsule().fill(PadsColor.empty).frame(height: 8).frame(maxHeight: .infinity)
                    .padding(.horizontal, knob.width / 2)
                Capsule().fill(PadsColor.green.opacity(0.8)).frame(width: knob.width / 2 + usable * pos, height: 8)
                    .frame(maxHeight: .infinity).padding(.leading, knob.width / 2)
                ForEach(0..<n, id: \.self) { i in
                    let x = knob.width / 2 + usable * Double(i) / Double(n - 1)
                    let generated = steps.indices.contains(i) && steps[i].scape == nil
                    Circle().fill(generated ? PadsColor.secondary : PadsColor.text).frame(width: 7, height: 7)
                        .position(x: x, y: h / 2)
                    if i > 0 && i < n - 1 && n <= 12 {
                        Text(generated ? "·" : name(steps.indices.contains(i) ? steps[i] : nil))
                            .font(.system(size: font - 4, weight: .semibold).monospacedDigit())
                            .foregroundColor(PadsColor.secondary)
                            .position(x: x, y: max(6, h / 2 - knob.height / 2 - 2))
                    }
                }
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.lgInk)
                    .overlay(Rectangle().fill(PadsColor.green).frame(width: 2))
                    .frame(width: knob.width, height: knob.height)
                    .shadow(radius: 1.5)
                    .position(x: knob.width / 2 + usable * pos, y: h / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let p = max(0, min(1, (v.location.x - knob.width / 2) / usable))
                        drag = p
                        releasedAt = nil
                        if abs(p - lastSent) > 0.004 {
                            lastSent = p
                            send(RemoteTravel.fader(p))
                        }
                    }
                    .onEnded { v in
                        let p = max(0, min(1, (v.location.x - knob.width / 2) / usable))
                        drag = p
                        releasedAt = Date()
                        lastSent = -1
                        send(RemoteTravel.fader(p))
                        send(RemoteTravel.release)
                    }
            )
        }
        .frame(height: max(34, font * 3))
    }

    private var barsPicker: some View {
        let value = travel.morphBars ?? 1
        return HStack(spacing: 2) {
            ForEach(RemoteTravel.morphBarChoices, id: \.self) { b in
                Button { send(RemoteTravel.morphBars(b)) } label: {
                    Text("\(b)").font(.system(size: font - 1, weight: b == value ? .semibold : .regular).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(b == value ? Color.lgShade(0.3) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text("bars/step").font(.system(size: font - 3)).foregroundColor(PadsColor.secondary).padding(.trailing, 4)
        }
        .padding(2)
        .background(Color.lgShade(0.2))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .lgKey("morph.bars", .bottom, below: true)
        .lgHelp("Bars per step of the next morphing")
    }
}
