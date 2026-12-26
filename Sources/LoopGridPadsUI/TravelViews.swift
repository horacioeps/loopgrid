import LoopGridRemote
import SwiftUI

/// TRAVESÍA: elegir origen y destino, la velocidad (compases por paso), la intensidad (directo o
/// subiendo de energía) y la interpolación; ver el camino con la nota de cada paso y el más duro
/// (‡, el «estado de transición»), y tocarlo o pararlo. Habla solo el protocolo (`RemoteTravel`).
struct TravelPanel: View {
    let all: RemoteLandscapes
    let slots: [[RemoteState.Slot]]
    let trackNames: [String]
    let font: CGFloat
    let send: (RemoteCommand) -> Void
    let close: () -> Void
    @State private var intensity: Double?

    /// Color del paso más duro (‡).
    static let barrier = Color(red: 0.93, green: 0.22, blue: 0.3)

    private var travel: RemoteTravel? { all.travel }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("TRAVESÍA").font(.lg(size: font + 1, weight: .bold))
                    .lgHelp("Travesía: ir de un paisaje a otro poco a poco, pasando por otros intermedios que encajan.")
                picker(title: "Desde", id: travel?.from) { send(RemoteTravel.from($0)) }
                    .lgKey("travel.from", .bottomTrailing, below: true)
                    .lgAnchor("travel.from")
                    .lgHelp("El paisaje del que sale la travesía.")
                Image(systemName: "arrow.right").font(.lgIcon(size: font, weight: .semibold)).foregroundColor(PadsColor.secondary)
                picker(title: "Hasta", id: travel?.to) { send(RemoteTravel.to($0)) }
                    .lgKey("travel.to", .bottomTrailing, below: true)
                    .lgAnchor("travel.to")
                    .lgHelp("El paisaje al que llega la travesía.")
                summary
                Spacer(minLength: 0)
                playButton
                    .lgKey("travel.play", .bottomTrailing, below: true)
                    .lgHelp("Toca la travesía: va del primer paisaje al último pasando por los intermedios.")
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.lgIcon(size: font + 4)) }
                    .buttonStyle(.plain).foregroundColor(PadsColor.secondary)
                    .lgKey("travel.panel", .bottom, below: true)
                    .lgHelp("Cierra el panel de la travesía.")
            }
            settings
            path
            if let t = travel, t.playing {
                HStack(spacing: 8) {
                    ProgressView(value: t.progress).tint(PadsColor.green)
                    Text("paso \(t.step + 1) de \(t.steps.count)").font(.lg(size: font - 1).monospacedDigit())
                        .foregroundColor(PadsColor.secondary)
                }
                .lgHelp("Por dónde va la travesía.")
            }
        }
        .padding(10)
        .background(PadsColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Partes

    private func picker(title: String, id: Int?, choose: @escaping (Int) -> Void) -> some View {
        Menu {
            ForEach(all.scapes.reversed()) { s in
                Button("#\(s.number) · \(s.key) · \(s.trackCount) pistas\(s.isBest ? " ★" : "")") { choose(s.id) }
            }
        } label: {
            // Un solo texto: en el Mac el menú no pinta etiquetas compuestas.
            Text("\(title) " + (id.flatMap { all.scape($0) }.map { "#\($0.number)" } ?? "(elige)"))
                .font(.lg(size: font, weight: .semibold))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.lgShade(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder private var summary: some View {
        if travel?.searching == true {
            ProgressView().controlSize(.small)
            Text("buscando el camino…").font(.lg(size: font - 1)).foregroundColor(PadsColor.secondary)
        } else if let t = travel, t.steps.count > 1, let b = t.barrierScore {
            Text("\(t.steps.count - 1) paso\(t.steps.count == 2 ? "" : "s") · barrera ‡ \(b)")
                .font(.lg(size: font, weight: .semibold).monospacedDigit())
                .foregroundColor(TravelPanel.barrier)
                .lgHelp("Cuántos cambios hay hasta llegar, y la nota del más difícil (‡), de 0 a 100.")
            if let d = t.direct {
                Text(b > d ? "(directo: \(d))" : "(el directo ya es el mejor)").font(.lg(size: font - 1).monospacedDigit())
                    .foregroundColor(PadsColor.secondary)
                    .lgHelp("La nota si saltaras de golpe del primero al último.")
            }
        } else if travel?.from == nil || travel?.to == nil {
            Text("Elige origen y destino (o mantén pulsado un paisaje: «Ir hasta aquí»).").font(.lg(size: font - 1)).foregroundColor(PadsColor.secondary)
        }
    }

    private var playButton: some View {
        let on = travel?.playing == true
        let ready = (travel?.steps.count ?? 0) > 1
        return Button { send(on ? RemoteTravel.stop : RemoteTravel.start) } label: {
            Label(on ? "Parar" : "Tocar", systemImage: on ? "stop.fill" : "play.fill")
                .font(.lg(size: font, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(on ? PadsColor.rec : PadsColor.green)
                .foregroundColor(.black)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(!on && !ready)
        .opacity(!on && !ready ? 0.4 : 1)
    }

    private var settings: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Compases por paso").font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary)
                    LGKeyHint("travel.bars")
                }
                segmented(RemoteTravel.barChoices.map { ("\($0)", $0) }, value: travel?.bars ?? 2) { send(RemoteTravel.bars($0)) }
            }
            .lgHelp("Cuántos compases suena cada paso de la travesía.")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Intensidad: \(intensityText)").font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary)
                    LGKeyHint("travel.intensity-", suffix: "−")
                    LGKeyHint("travel.intensity+", suffix: "+")
                }
                Slider(value: Binding(get: { intensity ?? travel?.intensity ?? 0.3 }, set: { intensity = $0 }), in: 0...1) { editing in
                    if !editing, let v = intensity {
                        send(RemoteTravel.intensity(v))
                        intensity = nil
                    }
                }
                .frame(minWidth: 140, maxWidth: 220)
            }
            .lgHelp("Cuánto rodeo da el camino: a la izquierda va directo; a la derecha sube de energía antes de llegar.")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Interpolación").font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary)
                    LGKeyHint("travel.interp")
                }
                segmented(RemoteTravel.Interp.allCases.map { ($0.title, $0.rawValue) }, value: travel?.interp ?? 1) {
                    send(RemoteTravel.interp(RemoteTravel.Interp(rawValue: $0) ?? .fade))
                }
            }
            .lgHelp("Cómo se pasa de un paisaje al siguiente: de golpe, con volumen, con filtro, pista a pista o mezclando los dos.")
        }
        .disabled(travel?.playing == true)
    }

    private var intensityText: String {
        let v = intensity ?? travel?.intensity ?? 0.3
        return v < 0.15 ? "directo" : v < 0.6 ? "algún rodeo" : "sube de energía"
    }

    private func segmented(_ items: [(String, Int)], value: Int, pick: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.1) { title, v in
                Button { pick(v) } label: {
                    Text(title).font(.lg(size: font - 1, weight: v == value ? .semibold : .regular))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(v == value ? Color.lgShade(0.3) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color.lgShade(0.2))
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    /// El camino en fichas: cada paso con su nota, el más duro con ‡ y el que suena en verde.
    @ViewBuilder private var path: some View {
        if let t = travel, t.steps.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(t.steps.enumerated()), id: \.offset) { i, s in
                        if i > 0 {
                            let hard = t.barrier == i
                            Text((hard ? "‡ " : "→ ") + "\(s.score)")
                                .font(.lg(size: font - 2, weight: .bold).monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(hard ? TravelPanel.barrier : ScoreColor.color(s.score))
                                .foregroundColor(hard ? .white : .black)
                                .clipShape(Capsule())
                                .lgHelp(hard ? "El paso más difícil del camino, y su nota de 0 a 100." : "Nota de este paso, de 0 a 100.")
                        }
                        chip(i, s, previous: i > 0 ? t.steps[i - 1] : nil, current: t.playing && t.step == i)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func chip(_ i: Int, _ s: RemoteTravel.Step, previous: RemoteTravel.Step?, current: Bool) -> some View {
        let title = s.scape.flatMap { all.scape($0) }.map { "#\($0.number)" } ?? "nuevo"
        return VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.lg(size: font - 1, weight: .bold).monospacedDigit())
            Text(change(s, previous)).font(.lg(size: font - 3)).foregroundColor(PadsColor.secondary).lgFit()
            Text("energía \(String(format: "%.1f", Double(s.energy) / 10).replacingOccurrences(of: ".", with: ","))")
                .font(.lg(size: font - 4)).foregroundColor(PadsColor.secondary)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(s.scape == nil ? Color.lgShade(0.22) : Color.lgShade(0.28))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(current ? PadsColor.green : (s.scape == nil ? PadsColor.secondary.opacity(0.6) : Color.clear),
                                                          style: StrokeStyle(lineWidth: current ? 2.5 : 1, dash: s.scape == nil && !current ? [3, 2] : [])))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .lgHelp("Un paso de la travesía. Con borde a rayas, es una combinación nueva.", more: clips(s))
    }

    /// «+Bajo, −Pad, Teclas ↻»: lo que cambia respecto al paso anterior.
    private func change(_ s: RemoteTravel.Step, _ p: RemoteTravel.Step?) -> String {
        guard let p else { return "origen" }
        var out: [String] = []
        for t in 0..<min(s.scenes.count, p.scenes.count) where s.scenes[t] != p.scenes[t] {
            let name = trackNames.indices.contains(t) ? trackNames[t] : "\(t + 1)"
            out.append(p.scenes[t] < 0 ? "+\(name)" : s.scenes[t] < 0 ? "−\(name)" : "\(name) ↻")
        }
        return out.joined(separator: ", ")
    }

    private func clips(_ s: RemoteTravel.Step) -> String {
        (0..<min(8, s.scenes.count)).compactMap { t -> String? in
            let sc = s.scenes[t]
            guard sc >= 0, slots.indices.contains(t), slots[t].indices.contains(sc) else { return nil }
            return "\(trackNames.indices.contains(t) ? trackNames[t] : "\(t + 1)"): \(slots[t][sc].name)"
        }.joined(separator: " · ")
    }
}
