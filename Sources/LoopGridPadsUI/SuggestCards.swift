import LoopGridRemote
import SwiftUI

/// “What next?”: the cards with the ways to carry on and the button to ask for others. The same
/// view on the Mac (strip under the mixer), the iPad and the iPhone (floating window). It speaks only
/// the protocol: one tap sends `RemoteSuggestions.apply(id)`.
public struct SuggestCards: View {
    let suggestions: RemoteSuggestions
    let horizontal: Bool
    let font: CGFloat
    let send: (RemoteCommand) -> Void
    /// On the Mac: the key of each card (0, 1, 2…) and of “other paths” (-1), in a corner.
    let badge: ((Int) -> AnyView)?
    /// Card just tapped: marked for a moment to show it has done something.
    @State private var tapped: Int?

    public init(suggestions: RemoteSuggestions, horizontal: Bool, font: CGFloat = 13,
                badge: ((Int) -> AnyView)? = nil, send: @escaping (RemoteCommand) -> Void) {
        self.suggestions = suggestions
        self.horizontal = horizontal
        self.font = font
        self.badge = badge
        self.send = send
    }

    public var body: some View {
        let layout = horizontal ? AnyLayout(HStackLayout(alignment: .top, spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            if suggestions.cards.isEmpty {
                Text("Nothing to suggest yet: load clips or start something.")
                    .font(.lg(size: font)).foregroundColor(PadsColor.secondary)
                    .frame(maxWidth: .infinity, minHeight: font * 4)
            }
            ForEach(Array(suggestions.cards.enumerated()), id: \.element.id) { index, card in
                Button {
                    tapped = card.id
                    send(RemoteSuggestions.apply(card.id))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if tapped == card.id { tapped = nil } }
                } label: {
                    cardView(card)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .topTrailing) { badge?(index).padding(5) }
                .lgHelp("An idea for what to do next. Click: do it.")
            }
            Button { send(RemoteSuggestions.more) } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise").font(.lgIcon(size: font + 3, weight: .semibold))
                    Text("What next?").font(.lg(size: font, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(minWidth: font * 7, maxWidth: horizontal ? font * 7 : .infinity, minHeight: font * 4, maxHeight: .infinity)
                .background(PadsColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) { badge?(-1).padding(5) }
            .lgHelp("Looks for other ideas.")
        }
        .foregroundColor(PadsColor.text)
        .fixedSize(horizontal: false, vertical: horizontal)
    }

    static func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private func cardView(_ card: RemoteSuggestions.Card) -> some View {
        let hue = LoopGridPalette.hue(card.track)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: RemoteSuggestions.symbol(card.kind))
                .font(.lgIcon(size: font + 4, weight: .semibold))
                .foregroundColor(Color.lg(light: Color(hue: hue, saturation: 0.7, brightness: 0.5), dark: Color(hue: hue, saturation: 0.55, brightness: 0.95)))
            VStack(alignment: .leading, spacing: 3) {
                Text(card.title).font(.lg(size: font, weight: .semibold)).lineLimit(2)
                // The whole reason in view: what is missing or surplus and, underneath, energy, density,
                // key, time without change, similarity and stars. Vertically, without truncating.
                Text(card.reason).font(.lg(size: font - 1)).foregroundColor(PadsColor.text.opacity(0.85))
                    .lineLimit(horizontal ? 2 : nil).fixedSize(horizontal: false, vertical: !horizontal)
                if let detail = card.detail, !detail.isEmpty {
                    Text(Self.capitalized(detail.joined(separator: " · ")))
                        .font(.lg(size: font - 2)).foregroundColor(PadsColor.secondary)
                        .lineLimit(horizontal ? 4 : nil).fixedSize(horizontal: false, vertical: !horizontal)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(minWidth: 0, idealWidth: horizontal ? font * 24 : nil, maxWidth: .infinity, minHeight: font * 4, maxHeight: .infinity, alignment: .topLeading)
        .background(tapped == card.id ? PadsColor.green.opacity(0.35)
                    : Color.lgHue(hue, saturation: 0.35, brightness: 0.22))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}
