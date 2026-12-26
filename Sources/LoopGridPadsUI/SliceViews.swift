import LoopGridRemote
import SwiftUI

/// Armar un clip de la parrilla y llevar sus trozos a los pads: ARMAR (tocar un clip lo arma en
/// lugar de lanzarlo) y TROCEAR (la tecla de activación). La misma pieza en el Mac, el iPad y
/// el iPhone; `activated` cambia a la página PADS.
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
                    if !compact { Text("ARMAR").fontWeight(.heavy) }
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
            .lgHelp("ARMAR: el siguiente clip que toques queda armado (no se lanza). TROCEAR lleva sus trozos a los pads")
            if let name = slices?.armedName {
                Button {
                    player.activateArmed()
                    activated()
                } label: {
                    HStack(spacing: 4) {
                        Text(compact ? "TROCEAR" : "TROCEAR ▸ PADS").fontWeight(.heavy)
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
                .lgHelp("Trocea «\(name)» por sus ataques en los pads y abre PADS (⌘T en el Mac)")
            }
        }
        .fixedSize()
    }
}

/// Marca de la casilla: armada (borde ámbar a trazos y tijeras) o troceada ahora en los pads.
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

/// Forma de onda de un trozo en su pad: barras simétricas, de 0 a 255 por tramo.
struct PadWaveShape: Shape {
    let peaks: [UInt8]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard !peaks.isEmpty else { return p }
        let w = rect.width / CGFloat(peaks.count)
        for (i, v) in peaks.enumerated() {
            // Raíz: lo flojo también se ve.
            let h = max(1, rect.height * CGFloat((Double(v) / 255).squareRoot()))
            p.addRect(CGRect(x: rect.minX + CGFloat(i) * w, y: rect.midY - h / 2, width: max(1, w - 1), height: h))
        }
        return p
    }
}
