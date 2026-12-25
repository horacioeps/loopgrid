import LoopGridPadsUI
import SwiftUI

// TAMAÑO DE LA LETRA de toda la app (`LGTextScale`, en `TextScale.swift` de LoopGridPadsUI).
// «Aa» en la barra de arriba (iPad), «Tamaño de letra» en el menú de la sesión (iPad e iPhone) y
// A− / A+ en la Ayuda: los tres cambian la misma escala, del 80 % al 200 %, y se recuerda.
// Pruebas: `-showtextsize` abre el panel al arrancar.

/// A− · 120 % · A+. `fixed`: con letra de tamaño fijo (barras de herramientas del sistema), para
/// que los botones no crezcan al pulsarlos.
struct TextScaleControls: View {
    var fixed = false
    private let text = LGTextScale.shared

    var body: some View {
        HStack(spacing: 4) {
            Button { text.change(by: -1) } label: {
                Text("A−").font(font(15, .semibold)).frame(minWidth: 36, minHeight: 32)
            }
            .disabled(text.user <= LGTextScale.range.lowerBound)
            .accessibilityLabel("Letra más pequeña")
            Text(text.percentText)
                .font(font(13).monospacedDigit())
                .foregroundColor(PadColor.secondary)
                .frame(minWidth: 46)
            Button { text.change(by: 1) } label: {
                Text("A+").font(font(19, .semibold)).frame(minWidth: 36, minHeight: 32)
            }
            .disabled(text.user >= LGTextScale.range.upperBound)
            .accessibilityLabel("Letra más grande")
        }
    }

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        fixed ? .system(size: size, weight: weight) : .lg(size: size, weight: weight)
    }
}

/// El panel: A− / A+, una barra para ir de golpe, «100 %» y una muestra.
struct TextScalePanel: View {
    private let text = LGTextScale.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tamaño de letra").font(.system(size: 17, weight: .semibold))
            HStack(spacing: 10) {
                TextScaleControls(fixed: true)
                Spacer(minLength: 8)
                Button("100 %") { text.set(1) }
                    .font(.system(size: 15))
                    .disabled(text.user == 1)
            }
            Slider(value: Binding(get: { text.user }, set: { text.set($0) }),
                   in: LGTextScale.range, step: LGTextScale.step) {
                Text("Tamaño de letra")
            } minimumValueLabel: {
                Text("A").font(.system(size: 12))
            } maximumValueLabel: {
                Text("A").font(.system(size: 22))
            }
            // La muestra va a la escala elegida: así se ve lo que cambia antes de cerrar.
            VStack(alignment: .leading, spacing: 2) {
                Text("Kick 808 · Bajo sucio").font(.lg(size: 13, weight: .semibold))
                Text("4 compases · 124 BPM").font(.lg(size: 10)).foregroundColor(PadColor.secondary)
            }
            .lineLimit(1)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PadColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text("Cambia toda la letra de la app: clips, mezclador, barra, PAISAJES, PADS, ayuda… Donde no cabe, encoge o se corta con «…».")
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

/// «Aa» junto a «?» y ⓘ en la barra de arriba del iPad.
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
        .accessibilityLabel("Tamaño de letra")
        .modifier(TextScalePopover(show: $show))
    }
}

/// El panel en un globo, también en el iPhone (sin ocupar la pantalla entera).
struct TextScalePopover: ViewModifier {
    @Binding var show: Bool

    func body(content: Content) -> some View {
        content.popover(isPresented: $show, arrowEdge: .top) {
            TextScalePanel().presentationCompactAdaptation(.popover)
        }
    }
}

/// Para el AutoTest: ancho de un texto con letra `.lg` dibujado de verdad (crece con la escala).
@MainActor
enum TextScaleProbe {
    static func width() -> CGFloat {
        let r = ImageRenderer(content: Text("Kick 808 · Bajo").font(.lg(size: 20)).fixedSize())
        r.scale = 1
        return r.uiImage?.size.width ?? 0
    }
}
