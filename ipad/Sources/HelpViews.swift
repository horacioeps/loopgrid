import LoopGridPadsUI
import SwiftUI

// AYUDA: el botón «?» de la barra de arriba abre una hoja con los temas de `HelpContent.swift`.
// La letra es la de toda la app (`LGTextScale`, `TextScale.swift` en LoopGridPadsUI): A− / A+
// de la hoja cambian la misma escala que «Aa» de la barra, y sigue también a Dynamic Type.
// Encima va `HelpScale`, un factor solo de la ayuda (1 si nunca se tocó; lo guardaban las
// versiones de antes, cuando A− / A+ solo cambiaban la ayuda).
// Pruebas y capturas: `-showhelp` la abre al arrancar; `-helpTopic auto` elige el tema;
// `-textScale 1.5` la letra de toda la app y `-helpScale 1.5` solo la de la ayuda (los dos son
// de UserDefaults, solo para ese arranque).

/// Factor extra de la letra de la ayuda, sobre la escala de toda la app. Guardado en UserDefaults.
enum HelpScale {
    static let key = "helpScale"
    static let range: ClosedRange<Double> = 0.8...2.0
    static let step = 0.1

    static var current: Double {
        let v = UserDefaults.standard.double(forKey: key)
        return v == 0 ? 1 : clamp(v)
    }

    static func clamp(_ v: Double) -> Double { min(range.upperBound, max(range.lowerBound, (v * 10).rounded() / 10)) }

    /// +1 o -1: el valor nuevo, ya guardado.
    @discardableResult
    static func change(by dir: Int) -> Double {
        let v = clamp(current + Double(dir) * step)
        UserDefaults.standard.set(v, forKey: key)
        return v
    }
}

/// «?» junto al ⓘ de la barra de arriba.
struct HelpButton: View {
    var width: CGFloat = 30
    @State private var show = ProcessInfo.processInfo.arguments.contains("-showhelp")

    var body: some View {
        TouchButton { show = true } label: {
            Image(systemName: "questionmark.circle")
                .font(.lgIcon(size: 17))
                .foregroundColor(PadColor.secondary)
                .frame(width: width, height: 40)
        }
        .accessibilityLabel("Ayuda")
        .sheet(isPresented: $show) { HelpSheet() }
    }
}

struct HelpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(HelpScale.key) private var storedScale = 1.0
    private let text = LGTextScale.shared
    @State private var selected = UserDefaults.standard.string(forKey: "helpTopic") ?? HelpContent.topics[0].id

    /// La de toda la app (con Dynamic Type) por la propia de la ayuda.
    private var scale: Double { HelpScale.clamp(storedScale == 0 ? 1 : storedScale) * text.factor }
    /// Tamaño base del texto de la ayuda (17 a 100 %).
    private var size: CGFloat { 17 * scale }

    var body: some View {
        NavigationStack {
            Group {
                if Device.isPhone {
                    phoneList
                } else {
                    HStack(spacing: 0) {
                        sidebar.frame(width: min(420, 200 + 90 * scale))
                        Divider()
                        HelpTopicView(topic: HelpContent.topic(selected) ?? HelpContent.topics[0], size: size)
                    }
                }
            }
            .background(PadColor.background)
            .navigationTitle("Ayuda")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) { scaleControls }
                ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } }
            }
        }
        .presentationSizing(.page)
    }

    /// A− · 120 % · A+: la letra de toda la app.
    private var scaleControls: some View { TextScaleControls(fixed: true) }

    /// iPad: índice a la izquierda.
    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(HelpContent.topics) { t in
                    Button { selected = t.id } label: { row(t, on: t.id == selected) }
                        .buttonStyle(.plain)
                }
            }
            .padding(10)
        }
        .background(PadColor.panel)
    }

    private func row(_ t: HelpTopic, on: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: t.symbol)
                .frame(width: size * 1.3)
                .foregroundColor(on ? PadColor.text : PadColor.secondary)
            Text(t.title).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .font(.system(size: size * 0.95, weight: on ? .semibold : .regular))
        .foregroundColor(PadColor.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(on ? Color.lgShade(0.3) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    /// iPhone: lista de temas y cada uno en su pantalla.
    private var phoneList: some View {
        List(HelpContent.topics) { t in
            NavigationLink {
                HelpTopicView(topic: t, size: size)
                    .background(PadColor.background)
                    .navigationTitle(t.title)
                    .toolbar { ToolbarItemGroup(placement: .topBarTrailing) { scaleControls } }
            } label: {
                Label(t.title, systemImage: t.symbol).font(.system(size: size))
            }
            .listRowBackground(PadColor.panel)
        }
        .scrollContentBackground(.hidden)
    }
}

/// Un tema: título, subtítulos, párrafos y viñetas, todo a la escala elegida (`size` ya escalado).
struct HelpTopicView: View {
    let topic: HelpTopic
    let size: CGFloat

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: size * 0.6) {
                Label(topic.title, systemImage: topic.symbol)
                    .font(.system(size: size * 1.6, weight: .bold))
                    .padding(.bottom, size * 0.2)
                ForEach(Array(topic.lines.enumerated()), id: \.offset) { _, line in block(line) }
            }
            .foregroundColor(PadColor.text)
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(topic.id) // otro tema: arriba del todo
    }

    @ViewBuilder private func block(_ line: String) -> some View {
        if line.hasPrefix("## ") {
            Text(String(line.dropFirst(3)))
                .font(.system(size: size * 1.15, weight: .semibold))
                .padding(.top, size * 0.5)
        } else if line.hasPrefix("• ") {
            HStack(alignment: .firstTextBaseline, spacing: size * 0.5) {
                Text("•").foregroundColor(PadColor.secondary)
                Text(Self.rich(String(line.dropFirst(2))))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: size))
            .padding(.leading, size * 0.3)
        } else {
            Text(Self.rich(line))
                .font(.system(size: size))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// **negrita** y demás Markdown de una línea.
    static func rich(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}
