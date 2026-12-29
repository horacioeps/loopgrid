import LoopGridRemote
import SwiftUI

// Near-duplicate clips in a column: “≈” in the corner of the clip and its menu.

/// “≈” at the top right of a marked clip. Tapping or holding it opens the menu: which scene it
/// resembles and “Swap for a different one”. It sits on the pad (not inside its gesture): tapping
/// the “≈” doesn't launch the clip or leave the stutter stuck.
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
                .accessibilityLabel("Near duplicate of scene \(of + 1), \(pct)%")
            }
        }
    }

    @ViewBuilder private func items(of: Int, pct: Int) -> some View {
        Text("Similar to scene \(of + 1) (\(pct)%)")
        if let replace {
            Button { replace() } label: { Label("Swap for a different one", systemImage: "arrow.triangle.2.circlepath") }
        }
    }

    private var badge: some View {
        Text("≈")
            .font(.lg(size: compact ? 11 : 14, weight: .bold))
            .foregroundColor(.black)
            .frame(width: compact ? 15 : 20, height: compact ? 13 : 17)
            .background(RoundedRectangle(cornerRadius: 4).fill(PadColor.queued))
            // Touch area larger than the drawing.
            .padding(compact ? 2 : 5)
            .contentShape(Rectangle())
    }
}

/// What “Swap for a different one” says (what it put or why not), at the bottom for a few seconds.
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
