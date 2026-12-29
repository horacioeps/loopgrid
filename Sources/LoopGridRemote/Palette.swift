import Foundation

/// Colours shared by LoopGrid (Mac) and LoopGrid Pad, so they look the same.
public enum LoopGridPalette {
    /// One hue per track (0...1): eight equally spaced hues outside the greens (green is
    /// "playing"), ordered so that two neighbouring columns are very different (warm / cool):
    /// red, sky blue, yellow, violet, orange, turquoise, magenta, blue.
    public static let trackHues: [Double] = [0.0, 0.57, 0.16, 0.76, 0.08, 0.49, 0.87, 0.67]

    public static func hue(_ track: Int) -> Double { trackHues[((track % 8) + 8) % 8] }

    /// Saturation and brightness of a clip that is ready, loading or under the cursor/finger.
    public static let clipSaturation = 0.55
    public static let clipBrightness = 0.36
    public static let loadingSaturation = 0.2
    public static let loadingBrightness = 0.22
}
