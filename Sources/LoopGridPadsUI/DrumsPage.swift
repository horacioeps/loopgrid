import LoopGridRemote
import SwiftUI

/// Tamaños de la página PADS en cada aparato.
public struct DrumsMetrics {
    /// Letra base de los controles.
    public var font: CGFloat
    /// Alto de botones y menús.
    public var control: CGFloat
    public var gap: CGFloat
    public var spacing: CGFloat
    /// Parte del ancho que pueden ocupar los pads (son cuadrados: manda el alto si es menor).
    public var padShare: CGFloat
    /// Letras del teclado en cada pad (Mac).
    public var showKeys: Bool
    /// iPhone: textos cortos.
    public var compact: Bool

    public init(font: CGFloat, control: CGFloat, gap: CGFloat, spacing: CGFloat, padShare: CGFloat, showKeys: Bool, compact: Bool) {
        self.font = font
        self.control = control
        self.gap = gap
        self.spacing = spacing
        self.padShare = padShare
        self.showKeys = showKeys
        self.compact = compact
    }

    public static let mac = DrumsMetrics(font: 12, control: 26, gap: 6, spacing: 16, padShare: 0.45, showKeys: true, compact: false)
    public static let pad = DrumsMetrics(font: 14, control: 38, gap: 7, spacing: 14, padShare: 0.62, showKeys: false, compact: false)
    public static let phone = DrumsMetrics(font: 11, control: 30, gap: 5, spacing: 8, padShare: 0.46, showKeys: false, compact: true)
}

enum PadsColor {
    static let panel = Color.lgShade(0.15)
    static let empty = Color.lgShade(0.10)
    static let text = Color.lg(light: Color(white: 0.10), dark: Color(white: 0.93))
    static let secondary = Color.lg(light: Color(white: 0.40), dark: Color(white: 0.56))
    static let rec = Color(red: 0.92, green: 0.27, blue: 0.25)
    static let amber = Color(red: 0.98, green: 0.70, blue: 0.25)
    static let green = Color(red: 0.38, green: 0.80, blue: 0.43)
    static let step = Color(red: 0.98, green: 0.62, blue: 0.22)
    /// Dedos de la lección: mano izquierda azul, derecha rosa.
    static let leftHand = Color(red: 0.45, green: 0.72, blue: 1.0)
    static let rightHand = Color(red: 1.0, green: 0.55, blue: 0.75)

    /// Un color por familia de sonido: bombos rojos, cajas y palmas amarillas, charles cian…
    static func hue(_ name: String, index: Int) -> Double? {
        let n = name.lowercased()
        if n.isEmpty { return nil }
        if n.hasPrefix("trozo") { return Double(index) / 16 * 0.8 }
        if n.contains("kick") || n.contains("bass drum") || n.contains("bombo") || n.hasPrefix("bd") { return 0.01 }
        if n.contains("snare") || n.contains("caja") || n.contains("clap") || n.contains("palma") || n.contains("rim") || n.contains("aro") || n.contains("snap") { return 0.12 }
        if n.contains("hat") || n.contains("charles") || n.contains("shaker") || n.contains("maraca") { return 0.50 }
        if n.contains("tom") || n.contains("conga") || n.contains("bongo") { return 0.76 }
        if n.contains("crash") || n.contains("ride") || n.contains("cymbal") || n.contains("cymb") { return 0.60 }
        return 0.88
    }
}

/// La página PADS entera: 16 pads a la izquierda; banco, grabación, edición, el patrón en pasos
/// y la lección a la derecha. La misma vista en el Mac, el iPad y el iPhone.
public struct DrumsPage: View {
    @ObservedObject var player: DrumPlayer
    let drums: RemoteDrums
    let tonic: Int
    let minor: Bool
    let live: PadsLive
    let m: DrumsMetrics

    public init(player: DrumPlayer, drums: RemoteDrums, tonic: Int, minor: Bool, live: PadsLive, metrics: DrumsMetrics) {
        self.player = player
        self.drums = drums
        self.tonic = tonic
        self.minor = minor
        self.live = live
        m = metrics
    }

    public var body: some View {
        GeometryReader { geo in
            let side = max(120, min(geo.size.height, geo.size.width * m.padShare))
            HStack(alignment: .top, spacing: m.spacing) {
                PadGrid(player: player, drums: drums, tonic: tonic, minor: minor, live: live, m: m)
                    .frame(width: side, height: side)
                VStack(alignment: .leading, spacing: m.gap) {
                    // Los controles fluyen en filas según el ancho: en el Mac caben en tres, en el iPad en más.
                    Flow(spacing: m.gap) {
                        soundRow
                        recordRow
                        editRow
                    }
                    if player.rain, let lesson = drums.currentLesson {
                        LessonRain(drums: drums, lesson: lesson, live: live, m: m)
                            .lgHelp("Lluvia: cada nota cae hacia la raya; tócala cuando llegue. Verde, a tiempo; ámbar, pronto o tarde; rojo, fallada.")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        StepGrid(player: player, drums: drums, live: live, m: m)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    LessonBar(player: player, drums: drums, m: m).lgManual("lecciones")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .font(.lg(size: m.font))
        .foregroundColor(PadsColor.text)
        .tint(PadsColor.amber)
        .onDisappear { player.releaseAll() }
        .onAppear { player.param("open") } // carga el banco si aún no hay ninguno
    }

    // MARK: - Filas de controles

    @ViewBuilder private var soundRow: some View {
        Group {
            Menu {
                Section("Bancos") {
                    ForEach(Array(drums.kits.enumerated()), id: \.offset) { i, name in
                        Button { player.param("kit", Double(i)) } label: {
                            if name == drums.kit { Label(name, systemImage: "checkmark") } else { Text(name) }
                        }
                    }
                }
                if let a = drums.slices?.armed, a.count == 2, let name = drums.slices?.armedName {
                    Button("Trocear el clip armado: \(name)") { player.activateArmed() }
                }
                if !drums.sliceSources.isEmpty {
                    Menu("Trocear un clip por sus ataques") {
                        ForEach(drums.sliceSources, id: \.self) { s in
                            Button("\(s.track + 1)·\(s.scene + 1)  \(s.name)") { player.param("slice/\(s.track)/\(s.scene)", 1) }
                        }
                    }
                    Menu("Trocear un clip en 16 partes iguales") {
                        ForEach(drums.sliceSources, id: \.self) { s in
                            Button("\(s.track + 1)·\(s.scene + 1)  \(s.name)") { player.param("slice/\(s.track)/\(s.scene)", 2) }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if drums.loading { ProgressView().controlSize(.small) }
                    Text(drums.kit).lgFit().truncationMode(.tail)
                    Image(systemName: "chevron.down").font(.lgIcon(size: m.font * 0.75, weight: .semibold))
                }
                .font(.lg(size: m.font + 1, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: m.control)
                .background(PadsColor.panel)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .lgAnchor("pads.kit")
            .lgKeyBeside("pads.kit")
            .lgHelp("Banco de sonidos: bancos sacados de los Drum Racks de Ableton, o los trozos de un clip de la parrilla")

            Seg(options: [m.compact ? "BAT" : "BATERÍA", "NOTAS"], selected: player.mode == .kit ? 0 : 1, m: m) {
                player.mode = $0 == 0 ? .kit : .notes
            }
            .lgKeyBeside("pads.mode")
            .lgHelp("BATERÍA: un sonido por pad. NOTAS: el sonido de un pad en la escala de la sesión")

            if player.mode == .notes {
                Menu {
                    ForEach(0..<DrumCatalog.padCount, id: \.self) { i in
                        if !drums.pads[i].isEmpty { Button("\(i + 1) · \(drums.pads[i])") { player.notesPad = i } }
                    }
                } label: {
                    Text(drums.pads.indices.contains(player.notesPad) ? drums.pads[player.notesPad] : "—")
                        .lgFit().frame(maxWidth: m.compact ? 70 : 140)
                        .padding(.horizontal, 8).frame(height: m.control).background(PadsColor.panel)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .lgKeysBeside([("pads.sound-", "◀"), ("pads.sound+", "▶")])
                .lgHelp("Con qué sonido del banco tocas las notas.")
                Chip(title: "−", m: m) { player.octave = max(-3, player.octave - 1) }
                    .lgKeyBeside("pads.octave-")
                    .lgHelp("Baja los pads una octava: más grave.")
                Text("oct \(player.octave >= 0 ? "+" : "")\(player.octave)").foregroundColor(PadsColor.secondary).fixedSize()
                    .lgHelp("La octava de los pads: 0 es la normal; más, agudo; menos, grave.")
                Chip(title: "+", m: m) { player.octave = min(3, player.octave + 1) }
                    .lgKeyBeside("pads.octave+")
                    .lgHelp("Sube los pads una octava: más agudo.")
            }
            if !m.compact {
                HStack(spacing: 4) {
                    Image(systemName: "speaker.wave.2").foregroundColor(PadsColor.secondary)
                    Slider(value: Binding(get: { drums.volumeDb }, set: { player.param("volume", ($0 * 2).rounded() / 2) }), in: -40...6)
                        .frame(width: m.control * 3.2)
                }
                .frame(height: m.control)
                .lgKeysBeside([("pads.volume-", "−"), ("pads.volume+", "+")])
                .lgHelp("Volumen de los pads: \(Int(drums.volumeDb.rounded())) dB")
            }
        }
    }

    @ViewBuilder private var recordRow: some View {
        Group {
            Chip(title: m.compact ? "●" : "● REC", on: drums.recording, onColor: PadsColor.rec, m: m, wide: true) {
                player.param("record", drums.recording ? 0 : 1)
            }
            .lgKeyBeside("pads.rec")
            .lgHelp("Grabar en bucle encima de lo que hay (cada vuelta se puede deshacer)")
            Chip(systemImage: "metronome", on: drums.metronome, m: m) { player.param("metronome", drums.metronome ? 0 : 1) }
                .lgKeyBeside("pads.metronome")
                .lgHelp("Metrónomo: un clic que marca los tiempos.")
            Picker2(title: m.compact ? "Q" : "Cuantizar", value: DrumCatalog.quantizeTitle(drums.quantize), m: m,
                    options: DrumCatalog.quantizeOptions.map { o in (o.title, { player.param("quantize", o.value) }) })
                .lgKeyBeside("pads.quantize")
                .lgHelp("Coloca a tiempo lo que grabas, en la rejilla elegida. Libre: se queda tal cual.")
            HStack(spacing: 4) {
                Text("Swing").foregroundColor(PadsColor.secondary)
                Slider(value: Binding(get: { drums.swing }, set: { player.param("swing", ($0 * 20).rounded() / 20) }), in: 0...1)
                    .frame(width: m.control * (m.compact ? 2.2 : 2.8))
                Text("\(Int((drums.swing * 100).rounded()))%").monospacedDigit().frame(width: m.font * 3, alignment: .leading)
            }
            .frame(height: m.control)
            .lgKeysBeside([("pads.swing-", "−"), ("pads.swing+", "+")])
            .lgHelp("Swing: retrasa una de cada dos semicorcheas para que el ritmo se balancee.")
            Picker2(title: m.compact ? "" : "Largo", value: DrumCatalog.lengthOptions.first { $0.value == drums.length }?.title ?? "",
                    m: m, options: DrumCatalog.lengthOptions.map { o in (o.title, { player.param("length", o.value) }) })
                .lgKeyBeside("pads.length")
                .lgHelp("Cuántos compases dura el patrón antes de repetirse.")
        }
    }

    @ViewBuilder private var editRow: some View {
        Group {
            if let loop = drums.holdLoop {
                Chip(title: "LOOP", on: loop && !player.repeatOn, onColor: PadsColor.amber, m: m) { player.toggleLoop(drums) }
                    .lgKeyBeside("pads.loop")
                    .lgHelp("LOOP: con un pad mantenido, su sonido se repite entero, de principio a fin, hasta que sueltes. Se enciende solo al trocear un clip.")
            }
            Chip(title: "REPEAT", on: player.repeatOn, onColor: PadsColor.amber, m: m) { player.repeatOn.toggle() }
                .lgKeyBeside("pads.repeat")
                .lgHelp("REPEAT: con un pad mantenido, el golpe se repite solo al ritmo elegido al lado.")
            Picker2(title: "", value: DrumCatalog.repeatTitle(drums.repeatDivision), m: m,
                    options: DrumCatalog.repeatOptions.map { o in (o.title, { player.param("repeat", o.value) }) })
                .lgKeyBeside("pads.repeatDiv")
                .lgHelp("A qué velocidad repite REPEAT.")
            Chip(systemImage: "arrow.uturn.backward", m: m, enabled: drums.canUndo) { player.param("undo") }
                .lgKeyBeside("pads.undo")
                .lgHelp("Deshacer (cada vuelta grabada es un paso)")
            Chip(title: m.compact ? "Borrar" : "Borrar todo", m: m, enabled: drums.noteCount > 0) { player.param("clear") }
                .lgKeyBeside("pads.clear")
                .lgHelp("Borra todo el patrón grabado.")
            Chip(title: m.compact ? "Borrar pad" : "Borrar pad…", on: player.eraseOn, onColor: PadsColor.rec, m: m) { player.eraseOn.toggle() }
                .lgKeyBeside("pads.erasePad")
                .lgHelp("Encendido: tocar un pad borra todas sus notas")
            if !m.compact {
                Chip(title: "Cuantizar todo", m: m, enabled: drums.noteCount > 0 && drums.quantize > 0) { player.param("requantize") }
                    .lgKeyBeside("pads.requantize")
                    .lgHelp("Lleva a la rejilla todas las notas ya grabadas.")
                Chip(title: "×2", m: m, enabled: drums.length < 16) { player.param("duplicate") }
                    .lgKeyBeside("pads.double")
                    .lgHelp("Duplicar: el patrón pasa a durar el doble con lo grabado copiado")
            }
            Text("\(drums.noteCount) notas").foregroundColor(PadsColor.secondary).monospacedDigit().fixedSize()
                .frame(height: m.control)
                .lgHelp("Cuántos golpes hay grabados en el patrón.")
        }
    }
}

// MARK: - Pads

struct PadGrid: View {
    @ObservedObject var player: DrumPlayer
    let drums: RemoteDrums
    let tonic: Int
    let minor: Bool
    @ObservedObject var live: PadsLive
    let m: DrumsMetrics

    var body: some View {
        // Guía de la lección: los pads del siguiente paso se encienden en ámbar. La vuelta de la
        // lección empieza en `coach.start`. Encima de cada pad, qué mano y qué dedo.
        let lesson = drums.currentLesson
        let masks = lesson?.stepMasks(names: drums.pads) ?? []
        let off = Int(((drums.coach?.start ?? 0) * 4).rounded())
        let now = masks.isEmpty || !live.playing ? -1 : ((live.sixteenth - off) % masks.count + masks.count) % masks.count
        let next = now < 0 ? 0 : masks[(now + 1) % masks.count]
        let cur = now < 0 ? 0 : masks[now]
        let fingers = lesson.map { DrumCatalog.fingering($0, names: drums.pads, bpm: drums.coach?.target) } ?? [:]
        VStack(spacing: m.gap) {
            ForEach((0..<4).reversed(), id: \.self) { row in
                HStack(spacing: m.gap) {
                    ForEach(0..<4, id: \.self) { col in
                        let i = row * 4 + col
                        pad(i, guide: next & (1 << i) != 0 ? 1 : (cur & (1 << i) != 0 ? 0.35 : 0), finger: fingers[i])
                    }
                }
            }
        }
    }

    @ViewBuilder private func pad(_ i: Int, guide: Double, finger: DrumCatalog.Finger?) -> some View {
        let name = drums.pads.indices.contains(i) ? drums.pads[i] : ""
        if player.mode == .notes {
            let midi = player.noteMidi(i, drums: drums, tonic: tonic, minor: minor)
            let root = DrumCatalog.scaleDegree(pad: i) % 7 == 0
            DrumPadView(title: DrumCatalog.noteName(midi), subtitle: root ? "tónica" : nil, key: m.showKeys ? DrumCatalog.keyLabels[i] : nil,
                        hue: root ? 0.58 : nil, empty: false, guide: 0, erase: player.eraseOn, pressed: player.down.contains(i),
                        light: live.lights[player.notesPad], m: m) { player.press(i, isDown: $0, drums: drums, tonic: tonic, minor: minor) }
                .lgHelp("Nota \(DrumCatalog.noteName(midi))\(root ? ", la tónica (la nota principal del tono)" : ""), con el sonido elegido. Clic o tecla \(DrumCatalog.keyLabels[i]): tocarla.")
        } else {
            DrumPadView(title: name.isEmpty ? "" : name, subtitle: nil, key: m.showKeys ? DrumCatalog.keyLabels[i] : nil,
                        hue: PadsColor.hue(name, index: i), empty: name.isEmpty, guide: guide, erase: player.eraseOn,
                        pressed: player.down.contains(i), light: live.lights[i], m: m, finger: finger,
                        wave: drums.slices?.waveBytes(i) ?? []) {
                player.press(i, isDown: $0, drums: drums, tonic: tonic, minor: minor)
            }
            .lgHelp(name.isEmpty ? "Pad vacío: este banco no tiene sonido aquí." : "Pad «\(name)». Clic o tecla \(DrumCatalog.keyLabels[i]): tocarlo. Con REC encendido, se graba."
                    + (finger.map { " Lección: \($0.title)." } ?? ""))
        }
    }
}

struct DrumPadView: View {
    let title: String
    let subtitle: String?
    let key: String?
    let hue: Double?
    let empty: Bool
    /// 0 nada; 1 toca ahora (siguiente semicorchea); entre medias, toca en esta.
    let guide: Double
    let erase: Bool
    let pressed: Bool
    @ObservedObject var light: PadLight
    let m: DrumsMetrics
    /// Lección: qué mano y qué dedo.
    var finger: DrumCatalog.Finger? = nil
    /// Trozo de un clip: su forma de onda.
    var wave: [UInt8] = []
    let onPress: (Bool) -> Void
    @State private var glow = 0.0
    @State private var touching = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8).fill(fill)
            if !wave.isEmpty {
                PadWaveShape(peaks: wave).fill(Color.lgVeil(0.16))
                    .padding(.horizontal, 6).padding(.top, m.compact ? 16 : 24).padding(.bottom, 6)
            }
            RoundedRectangle(cornerRadius: 8).fill(Color.lgVeil(glow * 0.55))
            if let finger {
                Text(m.compact ? finger.shortTitle : finger.title)
                    .font(.lg(size: max(8, m.font * 0.8), weight: .bold))
                    .foregroundColor(.black)
                    .lgFit(min: 0.6)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(finger.hand == .left ? PadsColor.leftHand : PadsColor.rightHand)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(m.compact ? 3 : 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.lg(size: m.font, weight: .semibold)).lgFit(lines: 2, min: 0.7)
                if let subtitle { Text(subtitle).font(.lg(size: m.font * 0.8)).foregroundColor(PadsColor.secondary) }
            }
            .foregroundColor(PadsColor.text.opacity(empty ? 0.3 : 1))
            .padding(m.compact ? 5 : 8)
            if let key {
                Text(key).font(.lg(size: m.font * 0.85, weight: .medium).monospaced())
                    .foregroundColor(PadsColor.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(6)
            }
            if guide > 0 {
                RoundedRectangle(cornerRadius: 8).stroke(PadsColor.amber.opacity(guide), lineWidth: guide >= 1 ? 4 : 2)
            }
            if erase { RoundedRectangle(cornerRadius: 8).stroke(PadsColor.rec.opacity(0.6), lineWidth: 1.5) }
        }
        .scaleEffect(pressed ? 0.97 : 1)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if !touching {
                    touching = true
                    onPress(true)
                }
            }
            .onEnded { _ in
                touching = false
                onPress(false)
            })
        .onChange(of: light.count) { _, _ in
            glow = 1
            withAnimation(.easeOut(duration: 0.22)) { glow = 0 }
        }
    }

    private var fill: Color {
        if empty { return PadsColor.empty }
        guard let hue else { return Color.lgShade(pressed ? 0.34 : 0.22) }
        return Color.lgHue(hue, saturation: 0.45, brightness: pressed ? 0.55 : 0.38)
    }
}

// MARK: - Patrón en pasos

/// El patrón grabado, una fila por pad (el 1 abajo) y una columna por semicorchea. Tocar una
/// casilla pone o quita la nota. Con lección, sus notas salen como casillas huecas.
struct StepGrid: View {
    @ObservedObject var player: DrumPlayer
    let drums: RemoteDrums
    @ObservedObject var live: PadsLive
    let m: DrumsMetrics
    @ObservedObject private var keys = LGKeys.shared

    var body: some View {
        let _ = LGTextScale.shared.factor // el Canvas pinta letra .lg: que se redibuje al cambiarla
        let rows = (0..<DrumCatalog.padCount).filter { p in !drums.pads[p].isEmpty || drums.steps.contains { $0 & (1 << p) != 0 } }
        let steps = max(1, drums.steps.count)
        let lesson = drums.currentLesson?.stepMasks(names: drums.pads) ?? []
        // La vuelta de la lección empieza en `coach.start` (no siempre en el 1 del patrón).
        let lessonOff = Int(((drums.coach?.start ?? 0) * 4).rounded())
        let labelW: CGFloat = m.compact ? 52 : 92
        GeometryReader { geo in
            let rowH = min(m.control * 0.7, geo.size.height / CGFloat(max(1, rows.count)))
            let cellW = (geo.size.width - labelW) / CGFloat(steps)
            let playhead = live.playing ? live.sixteenth % steps : -1
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(PadsColor.empty))
                for (r, pad) in rows.reversed().enumerated() {
                    let y = CGFloat(r) * rowH
                    let name = drums.pads[pad].isEmpty ? "\(pad + 1)" : drums.pads[pad]
                    ctx.draw(Text(name).font(.lg(size: max(8, min(m.font - 1, rowH * 0.7)))).foregroundColor(PadsColor.secondary),
                             in: CGRect(x: 4, y: y, width: labelW - 6, height: rowH))
                    for s in 0..<steps {
                        let rect = CGRect(x: labelW + CGFloat(s) * cellW + 0.5, y: y + 1, width: max(1, cellW - 1), height: max(1, rowH - 2))
                        let beatShade = (s / 4) % 2 == 0 ? 0.17 : 0.13
                        ctx.fill(Path(rect), with: .color(Color.lgShade(s == playhead ? 0.28 : beatShade)))
                        if drums.steps[s] & (1 << pad) != 0 {
                            ctx.fill(Path(rect.insetBy(dx: min(2, cellW * 0.15), dy: 2)), with: .color(PadsColor.step))
                        } else if !lesson.isEmpty, lesson[((s - lessonOff) % lesson.count + lesson.count) % lesson.count] & (1 << pad) != 0 {
                            ctx.stroke(Path(rect.insetBy(dx: min(2.5, cellW * 0.2), dy: 2.5)), with: .color(PadsColor.amber.opacity(0.7)), lineWidth: 1.2)
                        }
                    }
                }
                // Compases.
                for b in stride(from: 16, to: steps, by: 16) {
                    let x = labelW + CGFloat(b) * cellW
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: CGFloat(rows.count) * rowH)), with: .color(PadsColor.secondary.opacity(0.6)))
                }
                // La casilla marcada con el teclado del Mac (⌥ + flechas, ⌥⏎ pone o quita la nota).
                if let c = keys.stepCursor, c.count == 2, let r = Array(rows.reversed()).firstIndex(of: c[0]), c[1] < steps {
                    let rect = CGRect(x: labelW + CGFloat(c[1]) * cellW, y: CGFloat(r) * rowH, width: cellW, height: rowH)
                    ctx.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2), with: .color(Color.lgInk), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { v in
                let s = Int((v.location.x - labelW) / cellW)
                let r = Int(v.location.y / rowH)
                guard s >= 0, s < steps, r >= 0, r < rows.count else { return }
                player.param("step/\(s)/\(rows.reversed()[r])")
            })
            .lgHelpAt { p in
                let r = Int(p.y / rowH)
                guard r >= 0, r < rows.count, p.y >= 0 else {
                    return LGHelpText("El patrón: aquí sale lo que grabas, una fila por sonido. Se repite en bucle.")
                }
                let pad = rows.reversed()[r]
                let name = drums.pads[pad].isEmpty ? "pad \(pad + 1)" : drums.pads[pad]
                let s = Int(((p.x - labelW) / cellW).rounded(.down))
                guard s >= 0, s < steps else { return LGHelpText("La fila de «\(name)»: cada casilla encendida es un golpe.") }
                return LGHelpText("«\(name)», compás \(s / 16 + 1), tiempo \(s / 4 % 4 + 1), golpe \(s % 4 + 1) de 4. "
                                  + (drums.steps[s] & (1 << pad) != 0 ? "Suena aquí. Clic: quitarlo." : "Vacío. Clic: que suene aquí."))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                ForEach(["pads.stepLeft", "pads.stepRight", "pads.stepUp", "pads.stepDown"], id: \.self) { LGKeyHint($0) }
                LGKeyHint("pads.stepToggle", suffix: " nota")
            }
            .padding(3)
        }
    }
}

// MARK: - Lección

struct LessonBar: View {
    @ObservedObject var player: DrumPlayer
    let drums: RemoteDrums
    let m: DrumsMetrics

    var body: some View {
        let lesson = drums.currentLesson
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: m.gap) {
                Menu {
                    Button("Sin lección") { player.param("lesson", 0) }
                    if drums.slices?.source != nil, let name = drums.slices?.name {
                        Button("Reconstruir: \(name)") { player.param("lesson", Double(DrumCatalog.sliceLessonID)) }
                    }
                    ForEach(1...DrumCatalog.levels.count, id: \.self) { lv in
                        Section("Nivel \(lv) · \(DrumCatalog.levels[lv - 1])") {
                            ForEach(DrumCatalog.lessons(level: lv)) { l in
                                Button("\(l.title) · \(Int(l.bpm)) BPM") { player.param("lesson", Double(l.id)) }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "graduationcap")
                        Text(lesson?.title ?? (m.compact ? "Aprender" : "Aprender: lecciones")).lgFit()
                        Image(systemName: "chevron.down").font(.lgIcon(size: m.font * 0.75, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: m.control)
                    .background(lesson == nil ? PadsColor.panel : PadsColor.amber.opacity(0.25))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .lgAnchor("pads.lessons")
                .lgKeyBeside("pads.lessons")
                .lgHelp("Lecciones para aprender a tocar ritmos: los pads te guían y te ponen nota.")
                if lesson != nil {
                    Chip(title: drums.lessonListen ? "Escuchando" : "Escuchar", on: drums.lessonListen, onColor: PadsColor.green, m: m) {
                        player.param("listen", drums.lessonListen ? 0 : 1)
                    }
                    .lgKeyBeside("pads.listen")
                    .lgHelp("Suena la lección sola; al apagarlo, te toca (cuenta desde el compás siguiente)")
                    Chip(title: m.compact ? nil : "LLUVIA", systemImage: m.compact ? "cloud.rain" : nil, on: player.rain,
                         onColor: PadsColor.amber, m: m) { player.rain.toggle() }
                        .lgKeyBeside("pads.rain")
                        .lgHelp("Lluvia: las notas caen hacia la raya en su sitio de la rejilla; verde justa, ámbar pronto o tarde, roja fallada")
                    if let c = drums.coach { tempoMenu(c).lgKeysBeside([("pads.tempo", ""), ("pads.ramp", "")]) }
                    Chip(systemImage: "xmark", m: m) { player.param("lesson", 0) }
                        .lgKeyBeside("pads.lessonOff")
                        .lgHelp("Deja la lección.")
                    Spacer(minLength: 0)
                    if let s = drums.stats { statsView(s).lgHelp("Cómo vas en la lección: la nota, los golpes a tiempo, los que faltan y los que sobran. La media dice si te adelantas (−) o te atrasas (+).") }
                }
                Chip(systemImage: "chart.bar.xaxis", on: player.showProgress, m: m) { player.showProgress.toggle() }
                    .lgKeyBeside("pads.progress")
                    .lgHelp("Progreso por días: mejor nota y tempo alcanzado en cada lección")
                    .popover(isPresented: $player.showProgress) {
                        LessonProgressView(progress: drums.coach?.progress ?? [], current: drums.lesson, m: m)
                    }
            }
            if let lesson {
                Text(lesson.tip).foregroundColor(PadsColor.secondary).lineLimit(m.compact ? 1 : 2)
                    .font(.lg(size: m.font - 1))
                    .lgHelp("El consejo de esta lección.")
            }
        }
    }

    /// Tempo de la lección: el de ahora, hacia dónde va y cuánto le queda; el menú elige el
    /// objetivo (el de la sesión o el de la lección) y si sube solo.
    @ViewBuilder private func tempoMenu(_ c: RemoteCoach) -> some View {
        Menu {
            Section("Tempo objetivo") {
                Button { player.param("tempo", 0) } label: {
                    if c.tempoMode == 0 { Label("El de la sesión", systemImage: "checkmark") } else { Text("El de la sesión") }
                }
                Button { player.param("tempo", 1) } label: {
                    if c.tempoMode == 1 { Label("El de la lección", systemImage: "checkmark") } else { Text("El de la lección") }
                }
            }
            Button { player.param("ramp", c.ramp ? 0 : 1) } label: {
                if c.ramp { Label("Empezar al 65 % y subir solo", systemImage: "checkmark") } else { Text("Empezar al 65 % y subir solo") }
            }
        } label: {
            let span = max(1, c.target - c.floor)
            let frac = c.ramp ? max(0, min(1, (c.bpm - c.floor) / span)) : 1
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    Image(systemName: "metronome").font(.lgIcon(size: m.font * 0.8))
                    Text(c.ramp && c.bpm < c.target - 0.01 ? "\(Int(c.bpm.rounded()))→\(Int(c.target.rounded()))" : "\(Int(c.bpm.rounded()))")
                        .fontWeight(.semibold).monospacedDigit()
                }
                let w = m.control * 1.6
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.lgVeil(0.12)).frame(width: w)
                    Capsule().fill(frac >= 1 ? PadsColor.green : PadsColor.amber).frame(width: max(2, w * frac))
                }
                .frame(width: w, height: 3)
            }
            .padding(.horizontal, 8)
            .frame(height: m.control)
            .background(PadsColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .lgHelp("Tempo de la lección: empieza lento y sube 5 % cada vez que aciertas el 90 % (dos compases); si fallas mucho, baja")
    }

    @ViewBuilder private func statsView(_ s: RemoteDrums.LessonStats) -> some View {
        let mean = s.hits == 0 ? "" : String(format: "%+.0f ms", s.meanMs)
        HStack(spacing: 8) {
            let started = s.hits + s.missed + s.extra > 0
            Text(started ? "\(s.score) %" : "— %").font(.lg(size: m.font + 3, weight: .bold).monospacedDigit())
                .foregroundColor(!started ? PadsColor.secondary : (s.score >= 90 ? PadsColor.green : (s.score >= 60 ? PadsColor.amber : PadsColor.rec)))
            if m.compact {
                Text("✓\(s.hits) ✗\(s.missed + s.extra) \(mean)").monospacedDigit().foregroundColor(PadsColor.secondary)
            } else {
                Text("\(s.hits) bien (\(s.perfect) justas, \(s.early) pronto, \(s.late) tarde) · \(s.missed) sin tocar · \(s.extra) de más · media \(mean) · racha \(s.streak)")
                    .monospacedDigit().foregroundColor(PadsColor.secondary).lgFit(min: 0.7)
            }
        }
    }
}

// MARK: - Piezas

struct Chip: View {
    var title: String? = nil
    var systemImage: String? = nil
    var on = false
    var onColor = PadsColor.amber
    let m: DrumsMetrics
    var wide = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage { Image(systemName: systemImage) } else { Text(title ?? "").fontWeight(.semibold) }
            }
            .lgFit()
            .padding(.horizontal, m.compact ? 7 : 10)
            .frame(minWidth: m.control * (wide ? 1.8 : 1), minHeight: m.control, maxHeight: m.control)
            .background(on ? onColor : PadsColor.panel)
            .foregroundColor(on ? .black : (enabled ? PadsColor.text : PadsColor.secondary.opacity(0.6)))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .fixedSize()
    }
}

struct Seg: View {
    let options: [String]
    let selected: Int
    let m: DrumsMetrics
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                Button { pick(i) } label: {
                    Text(options[i]).fontWeight(i == selected ? .bold : .regular)
                        .padding(.horizontal, m.compact ? 6 : 10)
                        .frame(height: m.control - 4)
                        .background(i == selected ? Color.lgShade(0.32) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(PadsColor.panel)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

/// Menú pequeño con el valor a la vista.
struct Picker2: View {
    let title: String
    let value: String
    let m: DrumsMetrics
    let options: [(String, () -> Void)]

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button(options[i].0) { options[i].1() }
            }
        } label: {
            HStack(spacing: 4) {
                if !title.isEmpty { Text(title).foregroundColor(PadsColor.secondary) }
                Text(value).fontWeight(.semibold).monospacedDigit()
                Image(systemName: "chevron.down").font(.lgIcon(size: m.font * 0.7, weight: .semibold)).foregroundColor(PadsColor.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: m.control)
            .background(PadsColor.panel)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// Coloca las vistas en fila y salta de línea cuando no caben (como texto).
struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let w = rows.map { $0.width }.max() ?? 0
        let h = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].items.isEmpty {
                rows.append(Row())
            }
            var r = rows[rows.count - 1]
            r.width = r.items.isEmpty ? size.width : r.width + spacing + size.width
            r.height = max(r.height, size.height)
            r.items.append(i)
            rows[rows.count - 1] = r
        }
        return rows
    }
}
