import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Colores que siguen el modo claro u oscuro del sistema (Mac, iPad e iPhone).
public extension Color {
    static func lg(light: Color, dark: Color) -> Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #else
        Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light) })
        #endif
    }

    /// Un gris de fondo pensado para el oscuro (0 negro … 1 blanco) y su pareja en claro:
    /// los fondos oscuros pasan a claros conservando el orden (lo más hondo, lo más claro).
    static func lgShade(_ dark: Double) -> Color {
        .lg(light: Color(white: 1 - dark * 0.75), dark: Color(white: dark))
    }

    /// Velo encima de un color (formas de onda, brillos, rayas): blanco en oscuro, negro en claro.
    static func lgVeil(_ opacity: Double) -> Color {
        .lg(light: Color.black.opacity(opacity * 0.8), dark: Color.white.opacity(opacity))
    }

    /// Lo que en oscuro es blanco puro (cabezales, marcas): negro en claro.
    static let lgInk = Color.lg(light: Color(white: 0.08), dark: .white)

    /// Color de pista: en oscuro, apagado (brillo bajo); en claro, pastel con el mismo tono.
    /// Un brillo más alto en oscuro (pulsado) sale más subido también en claro.
    static func lgHue(_ hue: Double, saturation: Double, brightness: Double) -> Color {
        .lg(light: Color(hue: hue, saturation: min(1, saturation * 0.85),
                         brightness: min(0.97, 0.95 - (brightness - 0.3) * 0.6)),
            dark: Color(hue: hue, saturation: saturation, brightness: brightness))
    }
}
