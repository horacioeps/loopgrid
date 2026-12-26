import AppKit
import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// `help-test [SESION.json] [--png GLOBO.png]`: el globo de ayuda. Pinta la ventana fuera de la pantalla,
/// le pasa un ratón simulado (el de verdad no se mueve) y mira qué controles tienen ayuda y cuándo sale.
/// AppKit devuelve a la pantalla las ventanas que se enseñan fuera; esta se queda donde se la pone.
private final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    /// Para SwiftUI está a la vista y delante: si no, no hace caso del ratón.
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var isKeyWindow: Bool { true }
}

enum HelpTest {
    static func run(_ rest: [String]) -> Int32 {
        var fails = 0, total = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            total += 1
            if !ok { fails += 1 }
            print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  · \(detail)")")
        }
        func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-help-test-\(CLI.stamp())")
        let path = CLI.positional(rest).first ?? (NSHomeDirectory() + "/Music/LoopGrid/Sesiones/night-drive (v2).json")
        let model = AppModel(options: LaunchOptions(["--open", path, "--silent", "--offscreen"]))
        let end = Date().addingTimeInterval(120)
        repeat { pump(0.2) } while model.session.isBusy && Date() < end

        // AUTO encendido (sin guardar lo que aprende) para que salgan sus botones, y una casilla vacía: solo en memoria.
        model.session.auto.learning = false
        model.session.auto.start()
        model.session.clear(SlotID(track: 7, scene: 7))
        let help = HoverHelp.shared
        help.evenInBackground = true
        let size = CGSize(width: 1500, height: 900)
        let host = NSHostingView(rootView: ContentView(model: model).environment(\.controlActiveState, .key))
        let window = OffscreenWindow(contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.acceptsMouseMovedEvents = true
        // Transparente y sin ratón: no se ve ni estorba a lo que se esté haciendo en el Mac.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        pump(1)
        // SwiftUI solo sigue al ratón después de verlo entrar en la ventana.
        if let e = NSEvent.enterExitEvent(with: .mouseEntered, location: NSPoint(x: 2, y: 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: host.trackingAreas.first.map { unsafeBitCast($0, to: Int.self) } ?? 0, userData: nil) {
            host.mouseEntered(with: e)
        }

        /// El ratón, en un punto de la ventana (y hacia abajo, como en la captura).
        func move(_ x: CGFloat, _ y: CGFloat) {
            let p = CGPoint(x: x, y: host.bounds.height - y)
            guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            host.mouseMoved(with: e)
        }
        /// Recorre la ventana entera y apunta cada ayuda distinta y dónde está.
        /// Las ayudas que no llevan a ningún apartado del manual, en el último recorrido.
        var badTopics: Set<String> = []
        func sweep() -> [String: CGPoint] {
            var found: [String: CGPoint] = [:]
            badTopics = []
            for y in stride(from: CGFloat(6), to: host.bounds.height, by: 10) {
                for x in stride(from: CGFloat(6), to: host.bounds.width, by: 17) {
                    move(x, y)
                    if let h = help.hovered, found[h] == nil {
                        found[h] = CGPoint(x: x, y: y)
                        if help.hoveredTopic.flatMap(ManualBook.shared.section) == nil { badTopics.insert("\(help.hoveredTopic ?? "sin apartado"): \(h.prefix(50))") }
                    }
                }
                pump(0.001)
            }
            return found
        }
        help.mouse = { CGPoint(x: -20_000, y: -20_000) }

        // El manual: sin apartados repetidos ni vacíos, y con todos los que pide el código.
        let book = ManualBook.shared, ids = book.sections.map(\.id)
        check("manual: se lee, con índice y sin apartados repetidos", book.chapters.count > 10 && Set(ids).count == ids.count, "\(book.chapters.count) capítulos, \(ids.count) apartados")
        let empty = book.sections.filter { $0.blocks.isEmpty }.map(\.id)
        check("manual: ningún apartado vacío", empty.isEmpty, "\(empty)")

        let pages: [(String, AppModel.Page, [String])] = [
            ("CLIPS", .clips, ["Play:", "Para todas", "Tempo de la sesión", "Más lento", "Tono de la sesión", "Cuantizar:", "M (mute)", "S (solo)",
                               "Efectos de esta pista", "Lanza la escena 1", "Para esta pista", "Master", "AUTO (0)", "Drop", "Clic: lanzarlo", "Casilla vacía",
                               "PAISAJES:", "NOVEDADES:", "CONEXIONES:", "Comparte", "Órdenes por voz", "Letra más grande"]),
            ("PADS", .pads, ["Banco de sonidos", "Metrónomo", "Swing", "REPEAT", "LOOP", "Borra todo", "Lecciones"]),
            ("PAISAJES", .scapes, ["Combinaciones nuevas", "Todos los paisajes en un mapa", "Ayuda encendida", "Canción A:"]),
            ("NOVEDADES", .news, ["Marcar como probado", "Marca o desmarca"]),
            ("CONEXIONES", .wiring, ["Este Mac:", "Por aquí sale", "El color de las líneas"]),
            ("MANUAL", .manual, ["Va al apartado", "Busca palabras", "Vuelve a la página"]),
        ]
        var where_: [String: CGPoint] = [:]
        for (name, page, want) in pages {
            model.page = page
            pump(0.6)
            let f = sweep()
            if page == .clips { where_ = f }
            let missing = want.filter { w in !f.keys.contains { $0.contains(w) } }
            check("\(name): los controles tienen ayuda", missing.isEmpty, missing.isEmpty ? "\(f.count) ayudas distintas" : "faltan \(missing) de \(f.count)")
            let bad = badTopics.sorted()
            check("\(name): cada globo lleva a un apartado del manual", bad.isEmpty, bad.prefix(4).joined(separator: " | "))
            if rest.contains("--list") { f.keys.sorted().forEach { print("      \($0)") } }
        }
        model.page = .clips
        pump(0.6)

        // Los indicadores, no solo los botones; y con clones, su selector.
        let signs = ["Tono: la nota", "Cuantizar: lo que lanzas espera", "Por dónde va la música", "Cuánto le cuesta al Mac", "Lo fuerte que suena", "Barra de avance", "Filtro por compases", "Filtros: elige", "Filtro por intensidad", "Solo lo más suave", "Las partes de la canción", "Una escena es una fila",
                     "La fila de AUTO"] + (model.session.variantLabels.isEmpty ? [] : ["Los clips con etiqueta de color", "Real: el sonido", "Clon casi igual:", "Clon parecido:", "Clon libre:", "Suena: "])
        let silent = signs.filter { w in !where_.keys.contains { $0.contains(w) } }
        check("CLIPS: los letreros y medidores también se explican", silent.isEmpty, silent.isEmpty ? "\(signs.count)" : "faltan \(silent)")

        // Los paneles: cada fila con lo suyo.
        for (name, panel, want) in [("sesión", KeyboardMap.Panel.session, ["Empieza una sesión", "Ordena una vez", "Abre esta sesión"]),
                                    ("menú de un clip", .slot(SlotID(track: 0, scene: 0)), ["Elige un fichero", "Quita el clip", "Sube el clip"]),
                                    ("efectos", .fx(0), ["Reverb:", "Cuánto efecto", "Quita el efecto"]),
                                    ("compartir", .share, ["Sube el vídeo", "El vídeo sale vertical"]),
                                    ("auriculares", .outputs, ["Por dónde sale lo principal", "Manda esta columna", "los altavoces lo esperan", "Sube el volumen de los auriculares"]),
                                    ("ajustes", .settings, ["El globo tarda más", "Letra más grande", "siempre de menos a más intensidad"])] {
            KeyboardMap.shared.panel = panel
            pump(0.5)
            let f = sweep()
            let missing = want.filter { w in !f.keys.contains { $0.contains(w) } }
            check("Panel \(name): cada fila tiene ayuda", missing.isEmpty, missing.isEmpty ? "" : "faltan \(missing)")
            check("Panel \(name): cada globo lleva a un apartado del manual", badTopics.isEmpty, badTopics.sorted().prefix(4).joined(separator: " | "))
            if rest.contains("--list") { f.keys.sorted().forEach { print("      \($0)") } }
        }
        KeyboardMap.shared.panel = nil
        pump(0.4)

        // La Red de PAISAJES: no solo los botones, también los paisajes, las líneas, la leyenda y el fondo.
        let s = model.session, mode = model.scapesUI.mode
        for scene in 0..<4 {
            for t in 0...scene where s.slot(SlotID(track: t, scene: scene)).status == .ready { s.launch(SlotID(track: t, scene: scene)) }
            let until = Date().addingTimeInterval(8)
            repeat { pump(0.1) } while (!s.queuedSlot.allSatisfy { $0 == nil } || s.playingSlot[0] != scene) && Date() < until
            s.scapes.captureNow()
        }
        model.scapesUI.mode = .network
        model.page = .scapes
        pump(2.5)
        let red = sweep()
        let want = ["El paso entre #", "Paisaje #", "El mapa.", "Línea llena", "El color de cada marco"]
        let none = want.filter { w in !red.keys.contains { $0.contains(w) } }
        check("Red: paisajes, líneas, leyenda y fondo se explican", none.isEmpty, none.isEmpty ? "\(red.count) ayudas distintas" : "faltan \(none) de \(red.count)")
        model.scapesUI.mode = mode
        model.page = .clips
        pump(0.6)

        // El botón «Ayuda»: apagada no sale nada; al encenderla, vuelve.
        let wasOn = help.on, delayBefore = help.delay
        help.delay = 3
        defer { help.delay = delayBefore }
        help.on = false
        if let m = where_.first(where: { $0.key.hasPrefix("M (mute)") })?.value {
            move(2, 2); pump(0.1); move(m.x, m.y); pump(3.4)
            check("ayuda apagada: no sale ningún globo", help.shown == nil, help.shown ?? "")
        }
        help.on = true
        defer { help.on = wasOn }

        // Cuándo sale y cuándo se va.
        guard let mute = where_.first(where: { $0.key.hasPrefix("M (mute)") })?.value,
              let clip = where_.first(where: { $0.key.contains("Clic: lanzarlo") })?.value else {
            print("sin controles donde probar el tiempo")
            return 1
        }
        move(2, 2); pump(0.1)
        move(mute.x, mute.y)
        pump(2.6); let early = help.shown
        pump(0.7); let late = help.shown
        check("sale a los 3 s, no antes", early == nil && late?.hasPrefix("M (mute)") == true, late ?? "nada")
        check("el globo no coge el foco", NSApp.windows.filter { $0 is NSPanel && $0.isVisible }.allSatisfy { !$0.isKeyWindow })
        // Hacia el enlace: se pasa por encima de otro control y el globo espera; dentro, se queda.
        move(clip.x, clip.y); pump(0.25)
        check("camino del enlace, el globo espera", help.shown?.hasPrefix("M (mute)") == true)
        let frame = help.panelFrame ?? .zero
        help.mouse = { CGPoint(x: frame.midX, y: frame.minY + 12) }
        pump(3.5)
        check("con el ratón en el globo, se queda (y no sale el de debajo)", help.shown?.hasPrefix("M (mute)") == true && help.shownTopic == "mezclador", help.shown ?? "nada")
        let opened = help.click(at: CGPoint(x: 40, y: 12))
        check("el enlace abre el manual por su apartado", opened && model.page == .manual && model.manual.at == "mezclador" && help.shown == nil)
        pump(0.5)
        model.performManual("manual.back")
        check("y «Volver» deja donde estaba", model.page == .clips)
        help.mouse = { CGPoint(x: -20_000, y: -20_000) }
        pump(0.5)
        move(2, 2); pump(0.1); move(mute.x, mute.y); pump(3.3)
        check("clic en el globo fuera del enlace: solo se quita", help.shown != nil && !help.click(at: CGPoint(x: 40, y: 60)) && help.shown == nil && model.page == .clips)
        // La espera, la que se elija.
        help.delay = 5
        move(2, 2); pump(0.1); move(mute.x, mute.y); pump(4.5)
        let at4 = help.shown; pump(0.9)
        check("con 5 s en Ajustes, sale a los 5", at4 == nil && help.shown != nil)
        help.changeDelay(by: 1); let up = help.delay; help.changeDelay(by: -1); help.changeDelay(by: -1); help.changeDelay(by: -1)
        check("− y + cambian la espera y se recuerda", up == 7 && help.delay == 3 && UserDefaults.standard.double(forKey: "hoverDelay") == 3, "\(up) \(help.delay)")
        move(2, 2); pump(0.6); move(mute.x, mute.y); pump(3.3)
        move(clip.x, clip.y); pump(0.8)
        check("al ir a otro control, se va", help.shown == nil)
        pump(3.2)
        check("y a los 3 s sale el del otro", help.shown?.contains("Clic: lanzarlo") == true, help.shown ?? "nada")
        help.cancel(); pump(3.3)
        check("al pulsar se va y no vuelve hasta entrar otra vez", help.shown == nil)
        move(2, 2); pump(0.1); move(mute.x, mute.y); pump(1); move(2, 2); pump(2.6)
        check("si el ratón pasa de largo, no sale", help.shown == nil)

        // Nunca fuera de la pantalla.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900), bubble = CGSize(width: 330, height: 120)
        let out = [CGPoint(x: 0, y: 0), CGPoint(x: 1440, y: 0), CGPoint(x: 0, y: 900), CGPoint(x: 1440, y: 900), CGPoint(x: 700, y: 60)]
            .filter { !screen.contains(CGRect(origin: HoverHelp.place(bubble, mouse: $0, in: screen), size: bubble)) }
        check("cabe en la pantalla desde cualquier esquina", out.isEmpty, "\(out)")

        if let png = CLI.option(rest, "--png") {
            let cell = CellModel(session: model.session, id: SlotID(track: 0, scene: 0))
            let v = NSHostingView(rootView: VStack(alignment: .leading, spacing: 14) {
                HoverBubble(text: "M (mute): calla esta pista. Sigue corriendo por debajo y vuelve a tiempo.", link: "El mezclador")
                HoverBubble(text: cell.helpText, more: cell.tooltip, link: "La parrilla")
            }.padding(20).background(Palette.background))
            v.appearance = NSAppearance(named: .darkAqua)
            v.frame = NSRect(origin: .zero, size: v.fittingSize)
            v.layoutSubtreeIfNeeded()
            if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))
            }
        }
        window.orderOut(nil)
        print("\(total - fails)/\(total) comprobaciones")
        return fails == 0 ? 0 : 1
    }
}
