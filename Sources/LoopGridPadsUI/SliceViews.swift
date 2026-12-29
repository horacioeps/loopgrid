import LoopGridRemote
import SwiftUI

/// Arm a clip from the grid and take its slices to the pads: ARM (tapping a clip arms it
/// instead of launching it) and SLICE (the activation key). The same piece on the Mac, the iPad and
/// the iPhone; `activated` switches to the PADS page.
public struct SliceArmControls: View {
    @ObservedObject var player: DrumPlayer
    let slices: RemoteSlices?
    let height: CGFloat
    let font: CGFloat
    let compact: Bool
    let activated: () -> Void

    public init(player: DrumPlayer, slices: RemoteSlices?, height: CGFloat, font: CGFloat, compact: Bool = false,
                activated: @escaping () -> Void) {
        self.player = player
        self.slices = slices
        self.height = height
        self.font = font
        self.compact = compact
        self.activated = activated
    }

    public var body: some View {
        HStack(spacing: 2) {
            Button { player.armMode.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "scissors")
                    if !compact { Text("ARM").fontWeight(.heavy) }
                }
                .font(.lg(size: font, weight: .semibold))
                .padding(.horizontal, compact ? 8 : 10)
                .frame(height: height)
                .background(player.armMode ? PadsColor.amber : PadsColor.panel)
                .foregroundColor(player.armMode ? .black : PadsColor.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .lgHelp("ARM: the next clip you tap gets armed (it is not launched). SLICE takes its slices to the pads")
            if let name = slices?.armedName {
                Button {
                    player.activateArmed()
                    activated()
                } label: {
                    HStack(spacing: 4) {
                        Text(compact ? "SLICE" : "SLICE ▸ PADS").fontWeight(.heavy)
                        if !compact { Text(name).lgFit().frame(maxWidth: 120) }
                    }
                    .font(.lg(size: font, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: height)
                    .background(PadsColor.amber.opacity(0.85))
                    .foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp("Slices “\(name)” by its attacks onto the pads and opens PADS (⌘T on the Mac)")
            }
        }
        .fixedSize()
    }
}

/// Cell mark: armed (dashed amber border and scissors) or currently sliced onto the pads.
public struct SliceArmMark: View {
    let armed: Bool
    let inPads: Bool
    let cornerRadius: CGFloat
    let compact: Bool

    public init(slices: RemoteSlices?, track: Int, scene: Int, cornerRadius: CGFloat = 6, compact: Bool = false) {
        self.init(armed: slices?.armed == [track, scene], inPads: slices?.source == [track, scene],
                  cornerRadius: cornerRadius, compact: compact)
    }

    public init(armed: Bool, inPads: Bool, cornerRadius: CGFloat = 6, compact: Bool = false) {
        self.armed = armed
        self.inPads = inPads
        self.cornerRadius = cornerRadius
        self.compact = compact
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            if armed {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(PadsColor.amber, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                Image(systemName: "scissors")
                    .font(.lgIcon(size: compact ? 9 : 11, weight: .bold))
                    .foregroundColor(.black)
                    .padding(3)
                    .background(PadsColor.amber)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            }
            if inPads {
                Text("PADS")
                    .font(.lg(size: compact ? 7 : 8, weight: .heavy))
                    .foregroundColor(.black)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(PadsColor.green)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Waveform of a slice on its pad: symmetrical bars, from 0 to 255 per segment.
struct PadWaveShape: Shape {
    let peaks: [UInt8]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard !peaks.isEmpty else { return p }
        let w = rect.width / CGFloat(peaks.count)
        for (i, v) in peaks.enumerated() {
            // Root: the quiet parts show too.
            let h = max(1, rect.height * CGFloat((Double(v) / 255).squareRoot()))
            p.addRect(CGRect(x: rect.minX + CGFloat(i) * w, y: rect.midY - h / 2, width: max(1, w - 1), height: h))
        }
        return p
    }
}
