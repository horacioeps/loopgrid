import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

// TAMAÑO DE LA LETRA: un solo factor para todo el texto de la app (iPad, iPhone y las vistas
// compartidas con el Mac). Se elige con A− / A+ («Aa» en la barra de arriba, o en la Ayuda), va
// del 80 % al 200 % y se recuerda en UserDefaults («textScale»). Se multiplica por el tamaño
// del texto del sistema (Ajustes › Pantalla › Tamaño del texto), recortado para que la parrilla
// siga cabiendo.
//
// En las vistas: `.font(.lg(size: 13, weight: .semibold))` en vez de `.font(.system(size: 13…))`,
// `.font(.lg(.headline))` en vez de `.font(.headline)` y `.lgIcon(size:)` para los iconos (crecen
// menos: viven en botones de tamaño fijo). `LGTextScale` es `@Observable`: cualquier vista que
// pida una letra `.lg` se redibuja sola al cambiar la escala, sin perder su estado.
// Pruebas y capturas: `-textScale 1.5` (UserDefaults, solo para ese arranque).

@Observable
public final class LGTextScale: @unchecked Sendable {
    public static let shared = LGTextScale()
    public static let key = "textScale"
    public static let range: ClosedRange<Double> = 0.8...2.0
    public static let step = 0.1
    /// Cuánto puede mover el tamaño del sistema: más allá, la parrilla de 8×8 no da.
    static let systemRange: ClosedRange<Double> = 0.85...1.35

    /// Lo elegido con A− / A+ (1 = 100 %).
    public private(set) var user: Double
    /// Tamaño del texto del sistema (Dynamic Type), 1 en el tamaño normal.
    public private(set) var system: Double = 1

    /// El factor que se aplica a toda la letra.
    public var factor: Double { user * system }

    private init() {
        user = Self.clamp(UserDefaults.standard.double(forKey: Self.key))
        #if os(iOS)
        system = Self.systemFactor()
        NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.system = Self.systemFactor()
        }
        #endif
    }

    /// Redondea al 5 % y lo deja dentro del margen; 0 (sin guardar) es 100 %.
    public static func clamp(_ v: Double) -> Double {
        v == 0 || !v.isFinite ? 1 : min(range.upperBound, max(range.lowerBound, (v * 20).rounded() / 20))
    }

    /// Pone la escala y la guarda.
    public func set(_ v: Double) {
        user = Self.clamp(v)
        UserDefaults.standard.set(user, forKey: Self.key)
    }

    /// A+ (+1) o A− (-1): el valor nuevo, ya guardado.
    @discardableResult
    public func change(by dir: Int) -> Double {
        set(user + Double(dir) * Self.step)
        return user
    }

    /// «120 %»
    public var percentText: String { "\(Int((user * 100).rounded())) %" }

    #if os(iOS)
    private static func systemFactor() -> Double {
        let traits = UITraitCollection(preferredContentSizeCategory: UIApplication.shared.preferredContentSizeCategory)
        let v = Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100)
        return min(systemRange.upperBound, max(systemRange.lowerBound, v))
    }
    #endif
}

public extension Font {
    /// Como `.system(size:weight:design:)`, pero a la escala de la letra elegida.
    static func lg(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * LGTextScale.shared.factor, weight: weight, design: design)
    }

    /// Como `.headline`, `.callout`…, a la escala elegida (con el tamaño de iOS en el normal).
    static func lg(_ style: Font.TextStyle) -> Font {
        let (size, weight): (CGFloat, Font.Weight) = switch style {
        case .largeTitle: (34, .regular)
        case .title: (28, .regular)
        case .title2: (22, .regular)
        case .title3: (20, .regular)
        case .headline: (17, .semibold)
        case .subheadline: (15, .regular)
        case .callout: (16, .regular)
        case .footnote: (13, .regular)
        case .caption: (12, .regular)
        case .caption2: (11, .regular)
        default: (17, .regular)
        }
        return lg(size: size, weight: weight)
    }

    /// Iconos de los botones: crecen con la letra, pero como mucho un 30 %, porque sus botones
    /// tienen el tamaño fijo.
    static func lgIcon(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let f = LGTextScale.shared.factor
        return .system(size: size * min(1.3, max(0.85, f)), weight: weight)
    }
}

public extension View {
    /// Texto en un hueco de tamaño fijo (pads, mezclador, barra): con la letra grande, primero
    /// encoge (como mucho hasta el tamaño que tendría al 100 %) y luego corta con «…»; nunca
    /// empuja ni se sale. Al 100 % se comporta como `lineLimit(lines).minimumScaleFactor(min)`.
    /// `keep`: no encoger por debajo de esa fracción del tamaño elegido (nombres en fila, para
    /// que no salgan unos grandes y otros pequeños): corta antes con «…».
    func lgFit(lines: Int = 1, min: CGFloat = 1, keep: CGFloat = 0) -> some View {
        let f = LGTextScale.shared.factor
        return lineLimit(lines).minimumScaleFactor(Swift.max(0.2, keep, Swift.min(1, min / f)))
    }
}
