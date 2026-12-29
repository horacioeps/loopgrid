import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

// TEXT SIZE: a single factor for all the app's text (iPad, iPhone and the views
// shared with the Mac). Chosen with A− / A+ (“Aa” in the top bar, or in Help), it goes
// from 80 % to 200 % and is remembered in UserDefaults («textScale»). It is multiplied by the
// system text size (Settings › Display › Text Size), capped so that the grid
// still fits.
//
// In views: `.font(.lg(size: 13, weight: .semibold))` instead of `.font(.system(size: 13…))`,
// `.font(.lg(.headline))` instead of `.font(.headline)` and `.lgIcon(size:)` for icons (they grow
// less: they live in fixed-size buttons). `LGTextScale` is `@Observable`: any view that
// asks for a `.lg` font redraws itself when the scale changes, without losing its state.
// Tests and screenshots: `-textScale 1.5` (UserDefaults, for that launch only).

@Observable
public final class LGTextScale: @unchecked Sendable {
    public static let shared = LGTextScale()
    public static let key = "textScale"
    public static let range: ClosedRange<Double> = 0.8...2.0
    public static let step = 0.1
    /// How much the system size can move it: beyond that, the 8×8 grid can't cope.
    static let systemRange: ClosedRange<Double> = 0.85...1.35

    /// The one chosen with A− / A+ (1 = 100 %).
    public private(set) var user: Double
    /// System text size (Dynamic Type), 1 at the normal size.
    public private(set) var system: Double = 1

    /// The factor applied to all text.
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

    /// Rounds to 5 % and keeps it within range; 0 (not saved) is 100 %.
    public static func clamp(_ v: Double) -> Double {
        v == 0 || !v.isFinite ? 1 : min(range.upperBound, max(range.lowerBound, (v * 20).rounded() / 20))
    }

    /// Sets the scale and saves it.
    public func set(_ v: Double) {
        user = Self.clamp(v)
        UserDefaults.standard.set(user, forKey: Self.key)
    }

    /// A+ (+1) or A− (-1): the new value, already saved.
    @discardableResult
    public func change(by dir: Int) -> Double {
        set(user + Double(dir) * Self.step)
        return user
    }

    /// “120 %”
    public var percentText: String { "\(Int((user * 100).rounded()))%" }

    #if os(iOS)
    private static func systemFactor() -> Double {
        let traits = UITraitCollection(preferredContentSizeCategory: UIApplication.shared.preferredContentSizeCategory)
        let v = Double(UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits) / 100)
        return min(systemRange.upperBound, max(systemRange.lowerBound, v))
    }
    #endif
}

public extension Font {
    /// Like `.system(size:weight:design:)`, but at the chosen text scale.
    static func lg(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * LGTextScale.shared.factor, weight: weight, design: design)
    }

    /// Like `.headline`, `.callout`…, at the chosen scale (with the iOS size at normal).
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

    /// Button icons: they grow with the text, but at most 30 %, because their buttons
    /// have a fixed size.
    static func lgIcon(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let f = LGTextScale.shared.factor
        return .system(size: size * min(1.3, max(0.85, f)), weight: weight)
    }
}

public extension View {
    /// Text in a fixed-size space (pads, mixer, bar): with large text, it first
    /// shrinks (at most down to the size it would have at 100 %) and then truncates with “…”; it never
    /// pushes or overflows. At 100 % it behaves like `lineLimit(lines).minimumScaleFactor(min)`.
    /// `keep`: don't shrink below that fraction of the chosen size (names in a row, so
    /// that some don't come out big and others small): truncates earlier with “…”.
    func lgFit(lines: Int = 1, min: CGFloat = 1, keep: CGFloat = 0) -> some View {
        let f = LGTextScale.shared.factor
        return lineLimit(lines).minimumScaleFactor(Swift.max(0.2, keep, Swift.min(1, min / f)))
    }
}
