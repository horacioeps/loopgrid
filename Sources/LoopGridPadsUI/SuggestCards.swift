import LoopGridRemote
import SwiftUI

/// «¿Y ahora?»: las tarjetas con los caminos para seguir y el botón para pedir otras. La misma
/// vista en el Mac (tira bajo el mezclador), el iPad y el iPhone (ventana flotante). Habla solo
/// el protocolo: un toque manda `RemoteSuggestions.apply(id)`.
public struct SuggestCards: View {
    let suggestions: RemoteSuggestions
    let horizontal: Bool
    let font: CGFloat
    let send: (RemoteCommand) -> Void
    /// En el Mac: la tecla de cada tarjeta (0, 1, 2…) y la de «otros caminos» (-1), en una esquina.
    let badge: ((Int) -> AnyView)?
    /// Tarjeta recién tocada: se marca un momento para que se vea que ha hecho algo.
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
                Text("Nada que sugerir todavía: carga clips o arranca algo.")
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
                .lgHelp("Una idea para seguir. Clic: hacerla.")
            }
            Button { send(RemoteSuggestions.more) } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise").font(.lgIcon(size: font + 3, weight: .semibold))
                    Text("¿Y ahora?").font(.lg(size: font, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(minWidth: font * 7, maxWidth: horizontal ? font * 7 : .infinity, minHeight: font * 4, maxHeight: .infinity)
                .background(PadsColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) { badge?(-1).padding(5) }
            .lgHelp("Busca otras ideas.")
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
                // El porqué entero a la vista: qué falta o sobra y, debajo, energía, densidad,
                // tonalidad, tiempo sin cambiar, parecido y estrellas. En vertical, sin cortar.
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
