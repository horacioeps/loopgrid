import Combine
import SwiftUI

/// El teclado del Mac en las vistas compartidas con el iPad (PADS, SCRATCH, PAISAJES). Cada
/// control lleva un nombre («pads.rec») y el Mac dice qué tecla es (`label`); la vista la pinta
/// encima con `.lgKey("pads.rec")`. En el iPad nadie rellena `label` y no se pinta nada.
public final class LGKeys: ObservableObject {
    public static let shared = LGKeys()

    /// La letra de la tecla de un control («T», «⇧U», «⌥←»); nil si no tiene.
    public var label: (String) -> String? = { _ in nil }
    /// Tapada por un panel abierto: no se pinta.
    public var hidden: (String) -> Bool = { _ in false }
    /// Letras a la vista (º en el Mac).
    @Published public var show = false
    /// La recién pulsada: se enciende un momento.
    @Published public var lit: String?
    /// PADS: la casilla del patrón marcada con el teclado [pad, paso].
    @Published public var stepCursor: [Int]?
    /// Órdenes para lo que solo sabe la vista (el zoom de la Red…).
    public let commands = PassthroughSubject<String, Never>()

    public init() {}

    /// Algo cambió (un panel se abrió): que se vuelvan a pintar las letras.
    public func changed() { objectWillChange.send() }
}

/// Una tecla dibujada: texto blanco sobre gris oscuro (verde si se acaba de pulsar).
public struct KeyCap: View {
    let text: String
    var lit = false

    public init(text: String, lit: Bool = false) {
        self.text = text
        self.lit = lit
    }

    public var body: some View {
        let k = CGFloat(LGTextScale.shared.factor)
        Text(text)
            .font(.lg(size: 9, weight: .bold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, (3 * k).rounded())
            .frame(minWidth: (14 * k).rounded(), minHeight: (13 * k).rounded())
            .fixedSize() // el recuadro, del ancho de su texto aunque el control sea más estrecho («espacio»)
            .background(RoundedRectangle(cornerRadius: 3).fill(lit ? PadsColor.green : Color.black.opacity(0.62)))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.25), lineWidth: 0.5))
            .foregroundColor(lit ? .black : .white)
            .allowsHitTesting(false)
    }
}

/// La tecla de un control compartido, si el Mac le ha dado una.
public struct LGKeyHint: View {
    @ObservedObject private var keys = LGKeys.shared
    let id: String
    var suffix = ""

    public init(_ id: String, suffix: String = "") {
        self.id = id
        self.suffix = suffix
    }

    public var body: some View {
        if keys.show, !keys.hidden(id), let l = keys.label(id) {
            KeyCap(text: l + suffix, lit: keys.lit == id)
        }
    }
}

/// Dónde está cada control que abre un panel (para sacarlo pegado a él).
public struct LGAnchorKey: PreferenceKey {
    public static let defaultValue: [String: Anchor<CGRect>] = [:]
    public static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

public extension View {
    /// La tecla del control en una esquina (o colgando debajo, `below`), sin moverlo.
    func lgKey(_ id: String, _ alignment: Alignment = .bottomTrailing, suffix: String = "", below: Bool = false) -> some View {
        overlay(alignment: alignment) {
            LGKeyHint(id, suffix: suffix)
                .padding(below ? 0 : 2)
                .offset(y: below ? (10 * CGFloat(LGTextScale.shared.factor)).rounded() : 0)
        }
    }

    /// Varias teclas en fila colgando debajo (− y + de un mando).
    func lgKeys(_ ids: [(String, String)], _ alignment: Alignment = .bottom) -> some View {
        overlay(alignment: alignment) {
            HStack(spacing: 2) { ForEach(ids, id: \.0) { LGKeyHint($0.0, suffix: $0.1) } }
                .offset(y: (10 * CGFloat(LGTextScale.shared.factor)).rounded())
        }
    }

    /// La tecla al lado del control (en filas que fluyen, para no pisar la de debajo). En el iPad no ocupa nada.
    func lgKeyBeside(_ id: String, suffix: String = "") -> some View {
        HStack(spacing: 3) {
            self
            LGKeyHint(id, suffix: suffix)
        }
    }

    func lgKeysBeside(_ ids: [(String, String)]) -> some View {
        HStack(spacing: 3) {
            self
            ForEach(ids, id: \.0) { LGKeyHint($0.0, suffix: $0.1) }
        }
    }

    func lgAnchor(_ id: String) -> some View {
        anchorPreference(key: LGAnchorKey.self, value: .bounds) { [id: $0] }
    }
}
