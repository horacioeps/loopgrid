import Foundation

/// Colores compartidos por LoopGrid (Mac) y LoopGrid Pad, para que se vean igual.
public enum LoopGridPalette {
    /// Un tono por pista (0...1): ocho tonos separados por igual fuera de los verdes (el verde es
    /// "suena"), y ordenados para que dos columnas vecinas sean muy distintas (cálido / frío):
    /// rojo, celeste, amarillo, violeta, naranja, turquesa, magenta, azul.
    public static let trackHues: [Double] = [0.0, 0.57, 0.16, 0.76, 0.08, 0.49, 0.87, 0.67]

    public static func hue(_ track: Int) -> Double { trackHues[((track % 8) + 8) % 8] }

    /// Saturación y brillo de un clip listo, cargando o con el cursor/dedo encima.
    public static let clipSaturation = 0.55
    public static let clipBrightness = 0.36
    public static let loadingSaturation = 0.2
    public static let loadingBrightness = 0.22
}
