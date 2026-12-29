import Combine
import SwiftUI

/// The Mac keyboard in the views shared with the iPad (PADS, SCRATCH, LANDSCAPES). Each
/// control has a name (“pads.rec”) and the Mac says which key it is (`label`); the view draws it
/// on top with `.lgKey("pads.rec")`. On the iPad nobody fills in `label` and nothing is drawn.
public final class LGKeys: ObservableObject {
    public static let shared = LGKeys()

    /// The letter of a control's key (“T”, “⇧U”, “⌥←”); nil if it has none.
    public var label: (String) -> String? = { _ in nil }
    /// Covered by an open panel: not drawn.
    public var hidden: (String) -> Bool = { _ in false }
    /// Letters in view (º on the Mac).
    @Published public var show = false
    /// The one just pressed: lights up for a moment.
    @Published public var lit: String?
    /// PADS: the pattern cell marked with the keyboard [pad, step].
    @Published public var stepCursor: [Int]?
    /// Commands for what only the view knows (the Net's zoom…).
    public let commands = PassthroughSubject<String, Never>()

    public init() {}

    /// Something changed (a panel opened): have the letters drawn again.
    public func changed() { objectWillChange.send() }
}

/// A drawn key: white text on dark grey (green if just pressed).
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
            .fixedSize() // the box, as wide as its text even if the control is narrower (“space”)
            .background(RoundedRectangle(cornerRadius: 3).fill(lit ? PadsColor.green : Color.black.opacity(0.62)))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.25), lineWidth: 0.5))
            .foregroundColor(lit ? .black : .white)
            .allowsHitTesting(false)
    }
}

/// The key of a shared control, if the Mac has given it one.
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

/// Where each control that opens a panel is (to show the panel right next to it).
public struct LGAnchorKey: PreferenceKey {
    public static let defaultValue: [String: Anchor<CGRect>] = [:]
    public static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

public extension View {
    /// The control's key in a corner (or hanging underneath, `below`), without moving it.
    func lgKey(_ id: String, _ alignment: Alignment = .bottomTrailing, suffix: String = "", below: Bool = false) -> some View {
        overlay(alignment: alignment) {
            LGKeyHint(id, suffix: suffix)
                .padding(below ? 0 : 2)
                .offset(y: below ? (10 * CGFloat(LGTextScale.shared.factor)).rounded() : 0)
        }
    }

    /// Several keys in a row hanging underneath (− and + of a knob).
    func lgKeys(_ ids: [(String, String)], _ alignment: Alignment = .bottom) -> some View {
        overlay(alignment: alignment) {
            HStack(spacing: 2) { ForEach(ids, id: \.0) { LGKeyHint($0.0, suffix: $0.1) } }
                .offset(y: (10 * CGFloat(LGTextScale.shared.factor)).rounded())
        }
    }

    /// The key beside the control (in flowing rows, so as not to cover the one below). On the iPad it takes no space.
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
