import LoopGridRemote
import SwiftUI

/// AUTO en el iPad y el iPhone. La cabecera de la columna de escenas es el botón AUTO; con AUTO
/// encendido, esa columna pasa a ser la de AUTO (las escenas las lanza él): estado de la frase,
/// más y menos intensidad, quieto, cambia ya, drop, break y estrellas.
/// Todo va por `param("auto/…")`, igual en Mando que en Autónomo.
struct AutoHeader: View {
    @ObservedObject var model: PadModel
    let state: RemoteState
    let width: CGFloat
    let height: CGFloat
    var compact = false

    var body: some View {
        let on = state.auto?.on ?? false
        TouchButton { model.send(.param(target: "auto/on", value: on ? 0 : 1)) } label: {
            HStack(spacing: 3) {
                if !compact { Image(systemName: on ? "wand.and.stars" : "wand.and.rays").font(.lgIcon(size: 11)) }
                Text("AUTO").font(.lg(size: compact ? 10 : 12, weight: .heavy)).lgFit()
            }
            .frame(width: width, height: height)
            .background(on ? PadColor.playing : PadColor.panel)
            .foregroundColor(on ? .black : PadColor.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}

struct AutoColumn: View {
    @ObservedObject var model: PadModel
    let auto: RemoteAuto
    let meters: MetersModel
    let width: CGFloat
    let rowH: CGFloat
    let gap: CGFloat
    var compact = false

    var body: some View {
        VStack(spacing: gap) {
            AutoStatusCell(auto: auto, meters: meters, compact: compact)
                .frame(width: width, height: rowH)
                .background(PadColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            cell(compact ? "+" : "+ intens.", lit: auto.bias > 0.01) { send("nudge", 1) }
            cell(compact ? "−" : "− intens.", lit: auto.bias < -0.01) { send("nudge", -1) }
            cell("Quieto", lit: auto.hold) { send("hold", 1) }
            cell(compact ? "Cambia" : "Cambia ya") { send("change", 1) }
            cell("Drop") { send("drop", 1) }
            cell("Break") { send("break", 1) }
            stars
                .frame(width: width, height: rowH)
                .background(PadColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func send(_ what: String, _ value: Double) {
        model.send(.param(target: "auto/\(what)", value: value))
    }

    private func cell(_ title: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        TouchButton(action: action) {
            Text(title)
                .font(.lg(size: compact ? 10 : 14, weight: .semibold))
                .lgFit(min: 0.6)
                .frame(width: width, height: rowH)
                .background(lit ? PadColor.queued : PadColor.panel)
                .foregroundColor(lit ? .black : PadColor.text)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    /// iPad: cinco estrellas tocables. iPhone (no caben): un menú con las cinco.
    @ViewBuilder private var stars: some View {
        if compact {
            Menu {
                ForEach((1...5).reversed(), id: \.self) { n in
                    Button(String(repeating: "★", count: n)) { send("rate", Double(n)) }
                }
            } label: {
                Text(auto.stars > 0 ? "\(auto.stars)★" : "☆")
                    .font(.lg(size: 12, weight: .semibold)).lgFit()
                    .foregroundColor(auto.stars > 0 ? PadColor.queued : PadColor.text)
                    .frame(width: width, height: rowH)
            }
        } else {
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { n in
                    TouchButton { send("rate", Double(n)) } label: {
                        Image(systemName: n <= auto.stars ? "star.fill" : "star")
                            .font(.lgIcon(size: 13))
                            .foregroundColor(n <= auto.stars ? PadColor.queued : PadColor.secondary)
                            .frame(width: width / 5, height: rowH)
                    }
                }
            }
        }
    }
}

/// Sección, compás dentro de la frase (de los medidores) e intensidad.
struct AutoStatusCell: View {
    let auto: RemoteAuto
    @ObservedObject var meters: MetersModel
    var compact = false

    var body: some View {
        let bar = auto.bar(atSixteenth: meters.meters.sixteenth)
        let manual = auto.manual.enumerated().filter(\.element).map { "\($0.offset + 1)" }
        VStack(spacing: compact ? 1 : 3) {
            Text(RemoteAuto.sectionName(auto.section))
                .font(.lg(size: compact ? 10 : 14, weight: .bold)).lgFit(min: 0.6)
            Text("\(bar)/\(auto.barsPerPhrase)")
                .font(.lg(size: compact ? 9 : 12).monospacedDigit())
                .foregroundColor(PadColor.secondary)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.lgShade(0.22))
                    Capsule().fill(PadColor.playing).frame(width: g.size.width * max(0.05, auto.intensity))
                }
            }
            .frame(height: compact ? 3 : 5)
            .padding(.horizontal, compact ? 4 : 8)
            if !manual.isEmpty && !compact {
                Text("a mano " + manual.joined(separator: " "))
                    .font(.lg(size: 10)).foregroundColor(PadColor.queued).lgFit(min: 0.6)
            }
        }
    }
}
