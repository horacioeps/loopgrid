import LoopGridRemote
import SwiftUI

// Clips casi iguales en una columna: «≈» en la esquina del clip y su menú.

/// «≈» arriba a la derecha de un clip marcado. Tocarlo o mantenerlo abre el menú: a qué escena se
/// parece y «Cambiar por uno distinto». Va encima del pad (no dentro de su gesto): tocar el «≈» no
/// lanza el clip ni deja el stutter enganchado.
struct NearDuplicateMenu: ViewModifier {
    let slot: RemoteState.Slot
    let compact: Bool
    let replace: (() -> Void)?

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if slot.status == "ready", let of = slot.nearDuplicateOf {
                let pct = slot.nearDuplicatePct ?? 0
                Menu {
                    items(of: of, pct: pct)
                } label: {
                    badge
                }
                .contextMenu { items(of: of, pct: pct) }
                .accessibilityIdentifier("casi-igual")
                .accessibilityLabel("Casi igual a la escena \(of + 1), \(pct) %")
            }
        }
    }

    @ViewBuilder private func items(of: Int, pct: Int) -> some View {
        Text("Se parece a la escena \(of + 1) (\(pct) %)")
        if let replace {
            Button { replace() } label: { Label("Cambiar por uno distinto", systemImage: "arrow.triangle.2.circlepath") }
        }
    }

    private var badge: some View {
        Text("≈")
            .font(.lg(size: compact ? 11 : 14, weight: .bold))
            .foregroundColor(.black)
            .frame(width: compact ? 15 : 20, height: compact ? 13 : 17)
            .background(RoundedRectangle(cornerRadius: 4).fill(PadColor.queued))
            // Zona de toque mayor que el dibujo.
            .padding(compact ? 2 : 5)
            .contentShape(Rectangle())
    }
}

/// Lo que dice «Cambiar por uno distinto» (qué ha puesto o por qué no), abajo y unos segundos.
struct DupesNoticeBanner: View {
    let text: String?

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.lg(size: Device.isPhone ? 12 : 14, weight: .semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(PadColor.panel))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PadColor.queued, lineWidth: 1.5))
                .padding(.horizontal, 40).padding(.bottom, Device.isPhone ? 8 : 24)
                .allowsHitTesting(false)
                .accessibilityIdentifier("aviso-casi-iguales")
        }
    }
}
