import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Colours that follow the system's light or dark mode (Mac, iPad and iPhone).
public extension Color {
    static func lg(light: Color, dark: Color) -> Color {
        #if canImport(UIKit)
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #else
        Color(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light) })
        #endif
    }

    /// A background grey designed for dark mode (0 black … 1 white) and its light counterpart:
    /// dark backgrounds turn light keeping their order (the deepest, the lightest).
    static func lgShade(_ dark: Double) -> Color {
        .lg(light: Color(white: 1 - dark * 0.75), dark: Color(white: dark))
    }

    /// Veil over a colour (waveforms, glows, stripes): white in dark mode, black in light.
    static func lgVeil(_ opacity: Double) -> Color {
        .lg(light: Color.black.opacity(opacity * 0.8), dark: Color.white.opacity(opacity))
    }

    /// What is pure white in dark mode (playheads, marks): black in light.
    static let lgInk = Color.lg(light: Color(white: 0.08), dark: .white)

    /// Track colour: in dark mode, muted (low brightness); in light, pastel with the same hue.
    /// A higher brightness in dark mode (pressed) also comes out stronger in light.
    static func lgHue(_ hue: Double, saturation: Double, brightness: Double) -> Color {
        .lg(light: Color(hue: hue, saturation: min(1, saturation * 0.85),
                         brightness: min(0.97, 0.95 - (brightness - 0.3) * 0.6)),
            dark: Color(hue: hue, saturation: saturation, brightness: brightness))
    }
}
