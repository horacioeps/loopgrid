import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// CONEXIONES (⌘6): a la izquierda lo que manda, en medio este Mac y a la derecha por dónde sale. En cada
/// línea, el medio, el protocolo y lo que tarda.
struct WiringPage: View {
    @ObservedObject var wiring: WiringModel
    typealias Node = WiringModel.Node

    var body: some View {
        VStack(alignment: .leading, spacing: lgs(10)) {
            HStack(spacing: 12) {
                Text("Conexiones").font(.lg(size: 15, weight: .semibold))
                Text("Lo que manda, a la izquierda; por dónde sale, a la derecha.").font(.lg(size: 12)).foregroundColor(Palette.secondary)
                Spacer(minLength: 0)
                legend
            }
            GeometryReader { g in
                ScrollView(.vertical) { diagram(width: g.size.width, least: g.size.height) }
            }
            Text("Medido: ida y vuelta de un mensaje, ahora mismo. ≈: calculado, no medido. «Del dedo al sonido» suma la ida y la salida de audio; un clip, además, espera al compás.")
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .foregroundColor(Palette.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { wiring.appear() }
        .onDisappear { wiring.disappear() }
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach([(WiringModel.Way.usb, "cable"), (.wifi, "wifi"), (.bluetooth, "Bluetooth"), (.internet, "internet"), (.local, "en el Mac")], id: \.1) { w, t in
                HStack(spacing: 4) {
                    Capsule().fill(Self.color(w)).frame(width: 14, height: 3)
                    Text(t).font(.lg(size: 11)).foregroundColor(Palette.secondary)
                }
                .lgHelp("El color de las líneas dice por dónde va la conexión: este es \(t).")
            }
        }
    }

    static func color(_ w: WiringModel.Way) -> Color {
        switch w {
        case .usb, .wired, .builtIn: return Palette.playing
        case .wifi, .network: return Palette.solo
        case .bluetooth: return Color(red: 0.72, green: 0.5, blue: 0.95)
        case .internet: return Palette.queued
        case .local: return Palette.secondary
        }
    }

    static func ms(_ v: Double) -> String { (v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)).replacingOccurrences(of: ".", with: ",") + " ms" }

    // MARK: El dibujo

    private func diagram(width: CGFloat, least: CGFloat) -> some View {
        let card = lgs(104), pitch = card + lgs(12), rows = max(wiring.map.inputs.count, wiring.map.outputs.count, 1)
        let height = max(CGFloat(rows) * pitch, least), side = width * 0.27, mid = width * 0.2, midX = width * 0.5
        func y(_ i: Int, of n: Int) -> CGFloat { height / 2 + (CGFloat(i) - CGFloat(n - 1) / 2) * pitch }
        let ins = Array(wiring.map.inputs.enumerated()), outs = Array(wiring.map.outputs.enumerated())
        return ZStack(alignment: .topLeading) {
            ForEach(ins, id: \.element.id) { i, n in
                wire(n, from: CGPoint(x: side, y: y(i, of: ins.count)), to: CGPoint(x: midX - mid / 2, y: height / 2), labelAt: CGPoint(x: side + (midX - mid / 2 - side) * 0.42, y: y(i, of: ins.count)))
            }
            ForEach(outs, id: \.element.id) { i, n in
                wire(n, from: CGPoint(x: width - side, y: y(i, of: outs.count)), to: CGPoint(x: midX + mid / 2, y: height / 2), labelAt: CGPoint(x: width - side - (midX - mid / 2 - side) * 0.42, y: y(i, of: outs.count)))
            }
            ForEach(ins, id: \.element.id) { i, n in box(n).frame(width: side, height: card).position(x: side / 2, y: y(i, of: ins.count)) }
            if ins.isEmpty {
                Text("Nada conectado. Abre LoopGrid en el iPad o el iPhone, o enciende la tableta (⇧<).")
                    .font(.lg(size: 12)).foregroundColor(Palette.secondary).frame(width: side).position(x: side / 2, y: height / 2)
            }
            mac.frame(width: mid).position(x: midX, y: height / 2)
            ForEach(outs, id: \.element.id) { i, n in box(n).frame(width: side, height: card).position(x: width - side / 2, y: y(i, of: outs.count)) }
        }
        .frame(width: width, height: height)
    }

    /// Sale recta de la casilla y se curva después de la etiqueta, para que las etiquetas no se pisen.
    private func wire(_ n: Node, from a: CGPoint, to b: CGPoint, labelAt l: CGPoint) -> some View {
        let c = Self.color(n.way), k = b.x > a.x ? 1.0 : -1.0, bend = CGPoint(x: l.x + k * abs(b.x - a.x) * 0.3, y: a.y), left = abs(b.x - bend.x)
        return ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: a)
                p.addLine(to: bend)
                p.addCurve(to: b, control1: CGPoint(x: bend.x + k * left * 0.6, y: a.y), control2: CGPoint(x: b.x - k * left * 0.6, y: b.y))
            }
            .stroke(c.opacity(n.live ? 0.9 : 0.35), style: StrokeStyle(lineWidth: n.live ? 2 : 1.2, dash: n.live ? [] : [4, 4]))
            VStack(spacing: 1) {
                Text(n.wayText).font(.lg(size: 11, weight: .semibold)).foregroundColor(n.live ? c : Palette.secondary)
                if n.live, let r = n.roundTrip { Text(Self.ms(r)).font(.lg(size: 13, weight: .bold).monospacedDigit()) }
                else if n.live, let e = n.estimate { Text("≈ " + Self.ms(e)).font(.lg(size: 13, weight: .bold).monospacedDigit()) }
                Text(n.protocolText.replacingOccurrences(of: ", ", with: "\n")).font(.lg(size: 9)).foregroundColor(Palette.secondary).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 4).fill(Palette.background))
            .fixedSize()
            .lgHelp(tip(n))
            .position(l)
        }
    }

    private func tip(_ n: Node) -> String {
        guard n.live else { return "Ahora no está conectado." }
        var s = "\(n.wayText), con \(n.protocolText)."
        if let r = n.roundTrip { s += " Un mensaje va y vuelve en \(Self.ms(r))" + (n.worst.map { "; uno de cada diez pasa de \(Self.ms($0))." } ?? ".") }
        if let e = n.estimate { s += n.id == "audio" ? " Del mezclador al altavoz, unos \(Self.ms(e)) según macOS." : " Unos \(Self.ms(e)), lo normal en este tipo de conexión: no está medido." }
        return s
    }

    private func box(_ n: Node) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: n.symbol).font(.lg(size: 18)).frame(width: lgs(26)).foregroundColor(n.live ? Self.color(n.way) : Palette.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(n.name).font(.lg(size: 13, weight: .semibold))
                Text(n.live || n.seen == nil ? n.role : "Desconectado · visto el \(Self.date(n.seen!))").font(.lg(size: 11)).foregroundColor(Palette.secondary)
                if let v = n.software { Text(v).font(.lg(size: 11, weight: .medium)) }
                else if n.id.hasPrefix("pad-") || n.symbol == "iphone" { Text("No dice su versión: es anterior a la 0.9.6").font(.lg(size: 11)).foregroundColor(Palette.queued) }
                if let s = n.system { Text(s).font(.lg(size: 10)).foregroundColor(Palette.secondary) }
                if let t = n.note { Text(t).font(.lg(size: 10, weight: .medium)).foregroundColor(Palette.queued) }
                if n.live, n.plays, let a = wiring.map.audioMs, let o = n.oneWay {
                    Text("Del dedo al sonido: ≈ \(Self.ms(o + a))").font(.lg(size: 10).monospacedDigit()).foregroundColor(Palette.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            if !n.live, n.seen != nil {
                Button { wiring.forget(n.id) } label: { Image(systemName: "xmark").font(.lg(size: 10)).foregroundColor(Palette.secondary).padding(3).contentShape(Rectangle()) }
                    .buttonStyle(.plain).lgHelp("Olvida este aparato. Si se vuelve a conectar, sale otra vez.")
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(n.live ? Self.color(n.way).opacity(0.5) : .clear))
        .opacity(n.live ? 1 : 0.65)
        .lgHelp(n.id == "audio" ? "Por aquí sale el sonido. Se cambia en los ajustes de sonido del Mac." : "\(n.name): \(n.role)." + (n.software.map { " \($0)." } ?? ""))
    }

    private var mac: some View {
        VStack(spacing: 4) {
            Image(systemName: "desktopcomputer").font(.lg(size: 28)).foregroundColor(Palette.playing)
            Text(Host.current().localizedName ?? "Este Mac").font(.lg(size: 14, weight: .bold)).lineLimit(1)
            Text("Aquí suena").font(.lg(size: 11)).foregroundColor(Palette.secondary)
            Text("LoopGrid \(MacAboutView.version)").font(.lg(size: 12, weight: .semibold))
            if let b = AppInfo.built { Text("compilada el \(b)").font(.lg(size: 10)).foregroundColor(Palette.secondary) }
            Text("macOS \(Self.system)").font(.lg(size: 10)).foregroundColor(Palette.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.panel))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.playing, lineWidth: 2))
        .lgHelp("Este Mac: el que hace sonar los loops. Los demás mandan en él o suenan por su cuenta.")
    }

    private static let system: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }()

    private static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "dd-MM-yyyy HH:mm"
        return f.string(from: d)
    }
}
