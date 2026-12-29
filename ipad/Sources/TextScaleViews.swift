import LoopGridPadsUI
import SwiftUI

// TEXT SIZE for the whole app (`LGTextScale`, in `TextScale.swift` of LoopGridPadsUI).
// "Aa" in the top bar (iPad), "Text size" in the session menu (iPad and iPhone) and
// A− / A+ in Help: all three change the same scale, 80% to 200%, and it is remembered.
// Tests: `-showtextsize` opens the panel at startup.

/// A− · 120% · A+. `fixed`: with fixed-size text (system toolbars), so
/// that the buttons don't grow when pressed.
struct TextScaleControls: View {
    var fixed = false
    private let text = LGTextScale.shared

    var body: some View {
        HStack(spacing: 4) {
            Button { text.change(by: -1) } label: {
                Text("A−").font(font(15, .semibold)).frame(minWidth: 36, minHeight: 32)
            }
            .disabled(text.user <= LGTextScale.range.lowerBound)
            .accessibilityLabel("Smaller text")
            Text(text.percentText)
                .font(font(13).monospacedDigit())
                .foregroundColor(PadColor.secondary)
                .frame(minWidth: 46)
            Button { text.change(by: 1) } label: {
                Text("A+").font(font(19, .semibold)).frame(minWidth: 36, minHeight: 32)
            }
            .disabled(text.user >= LGTextScale.range.upperBound)
            .accessibilityLabel("Larger text")
        }
    }

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        fixed ? .system(size: size, weight: weight) : .lg(size: size, weight: weight)
    }
}

/// The panel: A− / A+, a slider to jump straight there, "100%" and a sample.
struct TextScalePanel: View {
    private let text = LGTextScale.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Text size").font(.system(size: 17, weight: .semibold))
            HStack(spacing: 10) {
                TextScaleControls(fixed: true)
                Spacer(minLength: 8)
                Button("100 %") { text.set(1) }
                    .font(.system(size: 15))
                    .disabled(text.user == 1)
            }
            Slider(value: Binding(get: { text.user }, set: { text.set($0) }),
                   in: LGTextScale.range, step: LGTextScale.step) {
                Text("Text size")
            } minimumValueLabel: {
                Text("A").font(.system(size: 12))
            } maximumValueLabel: {
                Text("A").font(.system(size: 22))
            }
            // The sample is at the chosen scale: so you see what changes before closing.
            VStack(alignment: .leading, spacing: 2) {
                Text("Kick 808 · Dirty bass").font(.lg(size: 13, weight: .semibold))
                Text("4 bars · 124 BPM").font(.lg(size: 10)).foregroundColor(PadColor.secondary)
            }
            .lineLimit(1)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PadColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text("Changes all the text in the app: clips, mixer, bar, LANDSCAPES, PADS, help… Where it does not fit, it shrinks or is cut off with “…”.")
                .font(.system(size: 12))
                .foregroundColor(PadColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 330)
        .foregroundColor(PadColor.text)
        .background(PadColor.background)
    }
}

/// "Aa" next to "?" and ⓘ in the iPad's top bar.
struct TextScaleButton: View {
    var width: CGFloat = 30
    @State private var show = ProcessInfo.processInfo.arguments.contains("-showtextsize")

    var body: some View {
        TouchButton { show = true } label: {
            Text("Aa")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(PadColor.secondary)
                .frame(width: width, height: 40)
        }
        .accessibilityLabel("Text size")
        .modifier(TextScalePopover(show: $show))
    }
}

/// The panel in a popover, on the iPhone too (without taking the whole screen).
struct TextScalePopover: ViewModifier {
    @Binding var show: Bool

    func body(content: Content) -> some View {
        content.popover(isPresented: $show, arrowEdge: .top) {
            TextScalePanel().presentationCompactAdaptation(.popover)
        }
    }
}

/// For the AutoTest: width of a text with `.lg` font as actually drawn (grows with scale).
@MainActor
enum TextScaleProbe {
    static func width() -> CGFloat {
        let r = ImageRenderer(content: Text("Kick 808 · Bass").font(.lg(size: 20)).fixedSize())
        r.scale = 1
        return r.uiImage?.size.width ?? 0
    }
}
