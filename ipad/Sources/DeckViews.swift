import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

// MARK: - Dos platos (modo Autónomo)
//
// A la izquierda la parrilla del plato A; deslizando hacia la izquierda (desde la barra A/B, las
// cabeceras de las pistas o los huecos entre pads), la del B. El resto de la pantalla (barra de
// arriba, mezclador, PADS, PAISAJES…) es del plato a la vista. Abajo, el crossfader.

extension PadModel {
    /// El estado de un plato: el de la vista o el otro.
    func deckState(_ d: Int) -> RemoteState? { d == decks.visible ? state : otherState }

    /// Pasa a la página `p` (0 = A, 1 = B). Si el B tiene tema, también pasa a manejar el B.
    func showPage(_ p: Int) {
        guard p != page else { return }
        page = p
        localEngine?.setVisible(p)
    }

    func send(_ command: RemoteCommand, deck d: Int) {
        guard let e = localEngine else { return send(command) }
        e.send(command, deck: d)
    }

    func loadInB(_ name: String) {
        localEngine?.loadB(name) { [weak self] ok in
            guard let self, ok, page == 1 else { return }
            localEngine?.setVisible(1)
        }
    }

    func removeB() {
        page = 0
        localEngine?.removeB()
    }

    func setCrossfader(_ x: Double) { localEngine?.setCrossfader(x) }
    func setCurve(_ c: DeckPair.Curve) { localEngine?.setCurve(c) }
    func setKeyChoice(_ c: DeckPair.KeyChoice) { localEngine?.setKeyChoice(c) }

    /// Guarda la combinación de los dos platos en el hub (`mashups/<nombre>.json`, _vN si existe).
    func savePlatos(name: String? = nil) {
        guard let e = localEngine else { return }
        platosMessage = "Guardando en el hub…"
        Task { @MainActor in
            do {
                let n = try await e.savePlatos(name: name)
                platosMessage = "Guardado en el hub: mashups/\(n).json"
            } catch {
                platosMessage = "No se pudo guardar: \(error.localizedDescription)"
            }
        }
    }

    /// Abre un mashup de dos platos a partir de su JSON (`mashups/<nombre>.json` con
    /// `"kind": "platos"`). Para la lista de MASHUPS de la pantalla de inicio: carga el A y el B
    /// (sus samples bajan al vuelo), su mezcla, tempo, tonalidad y crossfader, y relanza lo que
    /// sonaba. Si no hay nada abierto, pasa a Autónomo y abre primero el tema del A.
    /// Devuelve false si el JSON no es un mashup de platos.
    @discardableResult
    func openPlatos(json: Data) -> Bool {
        guard PlatosMashup.isPlatos(json), let m = try? JSONDecoder().decode(PlatosMashup.self, from: json) else { return false }
        openPlatos(m)
        return true
    }

    /// Para la lista de MASHUPS: lee su JSON de Hub/ (o lo baja del hub si aún no está) y lo abre.
    static func openPlatos(info: SessionInfo, model: PadModel) {
        let ui = StartUI.shared
        guard let rel = info.hubRel else {
            ui.notice = "«\(info.name)» es de dos platos pero no se sabe dónde está en el hub."
            return
        }
        ui.notice = nil
        if let d = try? Data(contentsOf: HubLocal.hubDir.appendingPathComponent(rel)), model.openPlatos(json: d) { return }
        Task { @MainActor in
            guard let api = HubConfig.api() else { ui.notice = "Falta el token del hub para bajar «\(info.name)»."; return }
            do {
                let d = try await api.data(rel)
                PlatosHub.cache(rel, d)
                if !model.openPlatos(json: d) { ui.notice = "«\(info.name)» no es un mashup de dos platos válido." }
            } catch {
                ui.notice = "No se pudo bajar «\(info.name)»: \(error.localizedDescription)"
            }
        }
    }

    func openPlatos(_ m: PlatosMashup) {
        platosMessage = "Abriendo «\(m.name)»…"
        Task { @MainActor in
            if localEngine == nil {
                if mode != .standalone { mode = .standalone }
                playLocal(m.a.session.name)
                let end = Date().addingTimeInterval(60)
                while !connected, Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            guard let e = localEngine else { platosMessage = "No se pudo abrir: no hay motor"; return }
            do {
                try await e.openPlatos(m)
                platosMessage = "«\(m.name)»: A «\(m.a.session.name)» · B «\(m.b.session.name)»"
            } catch {
                platosMessage = "No se pudo abrir «\(m.name)»: \(error.localizedDescription)"
            }
        }
    }

    /// Lo de dos platos solo existe en Autónomo (el Mac en modo Mando tiene un solo plato).
    var decksEnabled: Bool { localEngine != nil && !Device.isPhone }
}

/// Arriba: «A: <tema>  ·  B: <tema>». Tocar uno pasa a su parrilla; deslizar también.
struct DeckStrip: View {
    @ObservedObject var model: PadModel

    var body: some View {
        let d = model.decks
        HStack(spacing: 10) {
            deck(0, title: d.titleA, key: d.keyA)
            Text("·").foregroundColor(PadColor.secondary)
            deck(1, title: d.titleB ?? d.loadingB.map { "abriendo «\($0)»…" } ?? "vacío — desliza para cargar otro tema", key: d.keyB)
            Spacer(minLength: 0)
            if d.hasB {
                Text("\(Int(d.bpm.rounded())) BPM los dos · \(d.keyChoice.title)")
                    .foregroundColor(PadColor.secondary)
            }
            StripCPU(meters: model.metersModel)
            LinkPill(model: model, hub: model.controller, mirror: model.mirror)
            HStack(spacing: 4) { HelpButton(width: 34); TextScaleButton(width: 34); AboutButton() }.frame(height: 24)
            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { i in
                    Circle().fill(model.page == i ? PadColor.text : PadColor.secondary.opacity(0.4)).frame(width: 7, height: 7)
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(PadColor.panel.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 20).onEnded { v in
            if v.translation.width < -40 { model.showPage(1) } else if v.translation.width > 40 { model.showPage(0) }
        })
    }

    private func deck(_ i: Int, title: String, key: String?) -> some View {
        Button { model.showPage(i) } label: {
            HStack(spacing: 5) {
                Text(i == 0 ? "A:" : "B:").font(.system(size: 13, weight: .heavy))
                Text(title).fontWeight(model.page == i ? .semibold : .regular)
                if let key, model.decks.hasB { Text(key).font(.system(size: 11)).foregroundColor(PadColor.secondary) }
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(model.page == i ? Color.lgShade(0.3) : Color.clear)
            .clipShape(Capsule())
            .foregroundColor(i == 1 && model.decks.titleB == nil ? PadColor.secondary : PadColor.text)
        }
        .accessibilityIdentifier("plato-\(i == 0 ? "A" : "B")")
    }
}

/// Las dos parrillas una al lado de la otra; se ve la de `model.page`. El dedo que empieza en un
/// pad toca el pad (como siempre); el que empieza fuera de los pads desliza de parrilla.
struct DeckPager<Page: View>: View {
    @ObservedObject var model: PadModel
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let page: (RemoteState) -> Page
    @GestureState private var drag: CGFloat = 0
    private let gap: CGFloat = 28

    var body: some View {
        if model.decksEnabled {
            let x = -CGFloat(model.page) * (width + gap) + drag + (model.deckPeek ? -0.42 * width : 0)
            HStack(alignment: .top, spacing: gap) {
                deck(0)
                deck(1)
            }
            .offset(x: x)
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24)
                .updating($drag) { v, s, _ in
                    guard abs(v.translation.width) > abs(v.translation.height) else { return }
                    var t = v.translation.width
                    // Tope elástico a los lados.
                    if (model.page == 0 && t > 0) || (model.page == 1 && t < 0) { t /= 4 }
                    s = t
                }
                .onEnded { v in
                    let w = v.predictedEndTranslation.width
                    if model.page == 0, w < -width / 4 { model.showPage(1) }
                    if model.page == 1, w > width / 4 { model.showPage(0) }
                })
            .animation(.spring(response: 0.35, dampingFraction: 0.88), value: model.page)
            .animation(.spring(response: 0.35, dampingFraction: 0.88), value: model.deckPeek)
        } else if let st = model.state {
            page(st)
        }
    }

    @ViewBuilder private func deck(_ d: Int) -> some View {
        Group {
            if let st = model.deckState(d) {
                VStack(spacing: 6) { page(st) }
            } else {
                LoadDeckPanel(model: model)
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }
}

/// El plato B vacío: «Cargar tema en B» con la lista de temas y sesiones.
struct LoadDeckPanel: View {
    @ObservedObject var model: PadModel
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Plato B").font(.system(size: 26, weight: .bold))
                Text("otro tema a la vez que «\(model.decks.titleA)», a su tempo y en su compás")
                    .font(.system(size: 15)).foregroundColor(PadColor.secondary)
                Spacer()
                Button { model.showPlatos = true } label: {
                    Label("Mashups de dos platos…", systemImage: "square.stack.3d.up")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 38)
                        .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .foregroundColor(PadColor.text)
            }
            if let l = model.decks.loadingB {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Abriendo «\(l)» en el plato B\(model.decks.message.map { " — \($0)" } ?? "")…")
                }
                .font(.system(size: 15))
            } else if let m = model.decks.message {
                Label(m, systemImage: "exclamationmark.triangle").foregroundColor(PadColor.queued)
            }
            Menu {
                ForEach(model.localSessions.filter { $0 != model.decks.titleA }, id: \.self) { name in
                    Button(name) { model.loadInB(name) }
                }
            } label: {
                Label("Cargar tema en B", systemImage: "plus.rectangle.on.rectangle")
                    .font(.system(size: 18, weight: .semibold))
                    .padding(.horizontal, 18).frame(height: 48)
                    .background(PadColor.playing).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityIdentifier("cargar-B")
            Text("Temas y sesiones").font(.headline).foregroundColor(PadColor.secondary)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(model.localSessions.filter { $0 != model.decks.titleA }, id: \.self) { name in
                        TouchButton { model.loadInB(name) } label: {
                            HStack {
                                Image(systemName: "music.note.list").foregroundColor(PadColor.secondary)
                                Text(name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 15))
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PadColor.empty.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .foregroundColor(PadColor.text)
    }
}

/// Abajo, con un tema en cada plato: crossfader A↔B, curva, tonalidad y la vista Mezcla.
struct CrossfaderBar: View {
    @ObservedObject var model: PadModel
    /// Dentro de la vista Mezcla no hace falta el botón para abrirla.
    var mixButton = true

    var body: some View {
        let d = model.decks
        HStack(spacing: 10) {
            Text("A").font(.system(size: 15, weight: .heavy))
            Crossfader(value: d.crossfader) { model.setCrossfader($0) }
                .frame(maxWidth: 520)
            Text("B").font(.system(size: 15, weight: .heavy))
            Menu {
                ForEach(DeckPair.Curve.allCases, id: \.self) { c in
                    Button { model.setCurve(c) } label: {
                        if c == d.curve { Label(curveTitle(c), systemImage: "checkmark") } else { Text(curveTitle(c)) }
                    }
                }
            } label: { chip("Curva: \(d.curve.title)") }
            KeyChoiceMenu(model: model) { chip("\($0)") }
            if mixButton {
                Button { model.showDeckMix = true } label: { chip("Mezcla A·B", icon: "slider.vertical.3") }
                    .accessibilityIdentifier("mezcla")
            }
            Spacer(minLength: 0)
            if let m = model.platosMessage {
                Text(m).font(.system(size: 12)).foregroundColor(PadColor.secondary).lineLimit(1)
            }
        }
        .foregroundColor(PadColor.text)
    }

    private func curveTitle(_ c: DeckPair.Curve) -> String {
        c == .power ? "Suave (potencia constante, −3 dB en el centro)" : "Corte (los dos enteros hasta el borde)"
    }

    private func chip(_ t: String, icon: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon) }
            Text(t)
        }
        .font(.system(size: 14, weight: .semibold)).lineLimit(1).fixedSize()
        .padding(.horizontal, 10).frame(height: 32)
        .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// «Tono de A / de B / intermedio», con la tonalidad que sale en cada caso.
struct KeyChoiceMenu<Label: View>: View {
    @ObservedObject var model: PadModel
    @ViewBuilder let label: (String) -> Label

    var body: some View {
        let d = model.decks
        Menu {
            ForEach(DeckPair.KeyChoice.allCases, id: \.self) { c in
                Button { model.setKeyChoice(c) } label: {
                    let t = "\(c.title)\(detail(c))"
                    if c == d.keyChoice { SwiftUI.Label(t, systemImage: "checkmark") } else { Text(t) }
                }
            }
        } label: { label("Tono: \(d.keyChoice.title.replacingOccurrences(of: "Tono de ", with: "")) (\(d.keyA))") }
    }

    private func detail(_ c: DeckPair.KeyChoice) -> String {
        let d = model.decks
        switch c {
        case .a: return " (\(d.homeKeyA): el B se transpone)"
        case .b: return d.homeKeyB.map { " (\($0): el A se transpone)" } ?? ""
        case .middle: return " (los dos se mueven hacia el otro)"
        }
    }
}

/// Crossfader horizontal: arrastrar mueve, doble toque lo deja en el centro (con imán en el centro).
struct Crossfader: View {
    let value: Double
    let change: (Double) -> Void
    @State private var local: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, knob: CGFloat = 34
            let v = local ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(PadColor.panel).frame(height: 8)
                Rectangle().fill(PadColor.secondary.opacity(0.6)).frame(width: 2, height: 16).offset(x: w / 2 - 1)
                RoundedRectangle(cornerRadius: 5).fill(Color.lgShade(0.55))
                    .frame(width: knob, height: 26)
                    .overlay(Rectangle().fill(PadColor.background).frame(width: 2, height: 16))
                    .offset(x: CGFloat(v) * (w - knob))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    var x = Double((g.location.x - knob / 2) / (w - knob))
                    x = min(1, max(0, x))
                    if abs(x - 0.5) < 0.025 { x = 0.5 }
                    local = x
                    change(x)
                }
                .onEnded { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { local = nil } })
            .simultaneousGesture(TapGesture(count: 2).onEnded { change(0.5) })
        }
        .frame(height: 32)
        .accessibilityIdentifier("crossfader")
    }
}

/// Vista «Mezcla»: los dos mezcladores pequeños (volumen, mute y solo de cada pista de A y B) y
/// el crossfader. Para, por ejemplo, quitar la voz del A y dejar la del B.
struct DeckMixView: View {
    @ObservedObject var model: PadModel
    @Environment(\.dismiss) private var dismiss
    private static let silent = MetersModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Mezcla de los dos platos").font(.system(size: 24, weight: .bold))
                Spacer()
                Button("Cerrar") { model.showDeckMix = false; dismiss() }.font(.system(size: 18, weight: .semibold))
            }
            deckRow(0)
            deckRow(1)
            HStack(spacing: 12) {
                CrossfaderBar(model: model, mixButton: false)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PadColor.background.ignoresSafeArea())
        .foregroundColor(PadColor.text)
    }

    @ViewBuilder private func deckRow(_ d: Int) -> some View {
        let title = d == 0 ? model.decks.titleA : model.decks.titleB ?? "vacío"
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(d == 0 ? "A" : "B").font(.system(size: 18, weight: .heavy))
                    .frame(width: 30, height: 30).background(Color.lgShade(0.3)).clipShape(RoundedRectangle(cornerRadius: 6))
                Text(title).font(.system(size: 17, weight: .semibold))
                if let st = model.deckState(d) {
                    Text("\(st.playing ? "suena" : "parado") · \(st.tracks.filter { $0.playingSlot != nil }.count) pistas con clip")
                        .font(.system(size: 13)).foregroundColor(PadColor.secondary)
                }
            }
            if let st = model.deckState(d) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(0..<8, id: \.self) { t in strip(st, d: d, t: t) }
                }
                .frame(height: 230)
            } else {
                Text("Sin tema en el plato B: desliza la parrilla a la izquierda y carga uno.")
                    .foregroundColor(PadColor.secondary).frame(height: 60)
            }
        }
        .padding(12)
        .background(PadColor.panel.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func strip(_ st: RemoteState, d: Int, t: Int) -> some View {
        let tr = st.tracks[t]
        let meters = d == model.decks.visible ? model.metersModel : Self.silent
        return VStack(spacing: 5) {
            Text(tr.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: 22)
                .background(tr.playingSlot != nil ? PadColor.playing.opacity(0.35) : Color.lgHue(PadColor.hue(t), saturation: 0.35, brightness: 0.45).opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            Fader(db: tr.volumeDb, meter: MeterSource(meters: meters, track: t)) { model.send(.setVolume(track: t, db: $0), deck: d) }
            HStack(spacing: 5) {
                Toggle2(label: "M", on: tr.mute, color: PadColor.mute) { model.send(.setMute(track: t, on: !tr.mute), deck: d) }
                Toggle2(label: "S", on: tr.solo, color: PadColor.solo) { model.send(.setSolo(track: t, on: !tr.solo), deck: d) }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Menú de la sesión: lo de los dos platos.
struct DeckMenuItems: View {
    @ObservedObject var model: PadModel

    var body: some View {
        if model.decksEnabled {
            Divider()
            if model.decks.hasB {
                Button("Guardar mashup de dos platos en el hub") { model.savePlatos() }
                Button("Mezcla de los dos platos…") { model.showDeckMix = true }
                Button("Quitar el tema del plato B", role: .destructive) { model.removeB() }
            } else {
                Button("Cargar otro tema en el plato B…") { model.showPage(1) }
            }
            Button("Mashups de dos platos…") { model.showPlatos = true }
        }
    }
}

/// Hoja de los mashups de dos platos: guardar el de ahora y abrir uno del hub.
struct PlatosSheet: View {
    @ObservedObject var model: PadModel
    @Environment(\.dismiss) private var dismiss
    @State private var list: [PlatosHub.Listed] = []
    @State private var loading = false
    @State private var error: String?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.decks.hasB {
                        TextField("Nombre", text: $name)
                        Button("Guardar en el hub") {
                            model.savePlatos(name: name.isEmpty ? nil : name)
                            dismiss()
                        }
                    } else {
                        Text("Carga un tema en el plato B para guardar la combinación.").foregroundColor(.secondary)
                    }
                } header: { Text("Guardar «A + B»") } footer: {
                    Text("Se guarda en el hub (mashups/<nombre>.json): los dos temas, el tempo, la tonalidad, el crossfader, la mezcla de cada plato y lo que suena. Nunca pisa: si el nombre existe, sale _v2, _v3…")
                }
                Section {
                    if loading { ProgressView() }
                    if let error { Text(error).foregroundColor(.orange) }
                    if !loading && list.isEmpty && error == nil { Text("Todavía no hay ninguno en el hub.").foregroundColor(.secondary) }
                    ForEach(list) { item in
                        Button {
                            model.openPlatos(item.mashup)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).font(.headline)
                                Text("A: \(item.mashup.a.session.name)  ·  B: \(item.mashup.b.session.name)  ·  \(Int(item.mashup.bpm.rounded())) BPM · \(item.mashup.keyChoice.title)")
                                    .font(.subheadline).foregroundColor(.secondary)
                            }
                        }
                    }
                } header: { Text("En el hub") }
            }
            .navigationTitle("Mashups de dos platos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } } }
        }
        .task { await reload() }
        .onAppear { if name.isEmpty, let b = model.decks.titleB { name = "\(model.decks.titleA) + \(b)" } }
    }

    private func reload() async {
        guard let api = HubConfig.api() else { error = "Falta el token del hub."; return }
        loading = true
        defer { loading = false }
        do { list = try await PlatosHub.list(api: api); error = nil } catch { self.error = error.localizedDescription }
    }
}

/// Hojas de los dos platos: van una vez en la pantalla principal.
struct DeckSheets: ViewModifier {
    @ObservedObject var model: PadModel

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $model.showDeckMix) { DeckMixView(model: model) }
            .sheet(isPresented: $model.showPlatos) { PlatosSheet(model: model) }
    }
}
