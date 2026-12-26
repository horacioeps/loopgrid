import LoopGridCore
import SwiftUI

/// AURICULARES (⌃Ñ): por dónde sale lo principal, por dónde los auriculares y qué se manda a ellos.
struct PhonesButton: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        let busy = session.phonesSlot != nil || session.phonesTracks.contains(true)
        Button { keys.toggle(.outputs, model: model) } label: {
            Image(systemName: "headphones").font(.lg(size: 12)).foregroundColor(busy ? PhonesMark.color : nil)
        }
        .buttonStyle(BarButtonStyle(on: keys.panel == .outputs))
        .keyHintBelow(.ui("outputs"))
        .lgAnchor("outputs")
        .accessibilityLabel("Auriculares")
        .lgHelp("Auriculares: elige por dónde sale lo principal y por dónde lo que solo quieres oír tú. En azul, hay algo mandado a ellos.")
    }
}

enum PhonesMark {
    static let color = Color(hue: 0.55, saturation: 0.6, brightness: 1)
}

/// El de cada columna, junto a M, S y FX.
struct TrackPhonesButton: View {
    @ObservedObject var session: SessionController
    let track: Int

    var body: some View {
        let on = session.phonesTracks[track]
        Button { session.setPhones(track, !on) } label: {
            Image(systemName: "headphones").font(.lg(size: 9, weight: .semibold))
                .frame(width: lgs(23), height: lgs(18))
                .background(on ? PhonesMark.color : Palette.panel)
                .foregroundColor(on ? .black : Palette.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Columna \(track + 1) a los auriculares")
        .lgHelp("Esta columna, solo por los auriculares: deja de salir por los altavoces. Se elige el aparato en ⌃Ñ.")
        .lgManual("auriculares")
    }
}

struct OutputsPanel: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject var router: OutputRouter
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Auriculares")
            row("Altavoces: lo que oye todo el mundo") { picker("out.main", router.mainUID) { router.setMain($0) } }
            row("Auriculares: lo que solo oyes tú") { picker("out.phones", router.phonesUID) { router.setPhones($0) } }
            Text(state).font(.lg(size: 11)).foregroundColor(router.problem != nil || sameByChoice ? Palette.queued : Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Group {
                row("Volumen de los auriculares") {
                    chip("out.vol-", "−")
                    Text("\(Int((router.volume * 100).rounded())) %").font(.lg(size: 12).monospacedDigit()).frame(width: lgs(46))
                    chip("out.vol+", "+")
                }
                row("Que lleguen a la vez al oído") { chip("out.align", router.aligned ? "Sí" : "No", on: router.aligned) }
                row(wait) {
                    chip("out.trim-", "−")
                    Text("\(router.trimMs) ms").font(.lg(size: 12).monospacedDigit()).frame(width: lgs(56))
                    chip("out.trim+", "+")
                }
                .opacity(router.aligned ? 1 : 0.5)
            }
            .opacity(router.separate ? 1 : 0.5)
            Divider()
            Text("Columnas que van a los auriculares").foregroundColor(Palette.secondary)
            ForEach(0..<2, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(r * 4..<r * 4 + 4, id: \.self) { t in
                        Button { keys.perform(.ui("out.track.\(t)"), model: model) } label: {
                            HStack(spacing: 4) { Text(session.mix[t].name).lineLimit(1); Spacer(minLength: 0); KeyHint(.ui("out.track.\(t)")) }
                                .frame(maxWidth: .infinity).barChip(on: session.phonesTracks[t])
                        }
                        .buttonStyle(.plain).lgHelp(ControlHelp.text("out.track."))
                    }
                }
            }
            row("Clip suelto: " + (session.phonesSlot.map { SlotInfo.displayName(session.slot($0).name) } ?? "ninguno")) { chip("out.none", "Quitar todo") }
            Text("Para oír un clip antes de lanzarlo: pasa el ratón por él y pulsa sus auriculares, o ↓, el clip y H.")
                .font(.lg(size: 11)).foregroundColor(Palette.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.lg(size: 12))
        .padding(14)
        .frame(width: lgs(540))
        .foregroundColor(Palette.text)
        .background(Palette.background)
        .lgManual("auriculares")
    }

    /// Eligió unos auriculares, pero la salida del Mac ya es esa (pasa al conectar unos AirPods).
    private var sameByChoice: Bool { !router.phonesUID.isEmpty && router.phonesDevice != nil && router.phonesDevice == router.mainDevice }

    private var state: String {
        if let p = router.problem { return p }
        if sameByChoice { return "Las dos salidas son ahora el mismo aparato, así que todo suena junto. En «Altavoces», elige los del MacBook." }
        return router.separate ? "Van por separado." : "Las dos por el mismo aparato: todo suena junto, como siempre."
    }

    private var wait: String {
        let w = router.waitMs
        return "Ajuste a oído" + (w.main > 0 ? " (los altavoces esperan \(w.main) ms)" : w.phones > 0 ? " (los auriculares esperan \(w.phones) ms)" : "")
    }

    private func picker(_ id: String, _ uid: String, _ pick: @escaping (String) -> Void) -> some View {
        Menu {
            Button(router.name("")) { pick("") }
            Divider()
            ForEach(router.devices) { d in Button(d.name + (d.bluetooth ? " · Bluetooth" : "")) { pick(d.uid) } }
        } label: {
            HStack(spacing: 4) { Text(router.name(uid)).lineLimit(1); KeyHint(.ui(id)) }.barChip()
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .lgHelp(ControlHelp.text(id))
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            control()
        }
        .frame(height: lgs(24))
    }

    private func chip(_ id: String, _ title: String, on: Bool = false) -> some View {
        Button { keys.perform(.ui(id), model: model) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip(on: on) }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }
}

extension AppModel {
    /// Un clip suelto a la vez, sea del plato que sea.
    func toggleListen(_ id: SlotID) {
        let mine = visibleSession, same = mine.phonesSlot == id
        eachDeck { $0.listen(nil) }
        if !same { mine.listen(id) }
    }

    func performOutputs(_ id: String) {
        if let t = KeyboardMap.index(id, "out.track.") {
            visibleSession.setPhones(t, !visibleSession.phonesTracks[t])
            return
        }
        if id == "out.none" {
            eachDeck { s in
                s.listen(nil)
                for t in 0..<SessionController.tracks { s.setPhones(t, false) }
            }
            return
        }
        guard let r = outputs else { return }
        switch id {
        case "out.main": r.cycle(phones: false)
        case "out.phones": r.cycle(phones: true)
        case "out.vol-": r.setVolume(r.volume - 0.05)
        case "out.vol+": r.setVolume(r.volume + 0.05)
        case "out.align": r.setAligned(!r.aligned)
        case "out.trim-": r.setTrim(r.trimMs - 5)
        case "out.trim+": r.setTrim(r.trimMs + 5)
        default: break
        }
    }
}
