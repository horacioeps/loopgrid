import AppKit
import Carbon
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Teclado del Mac: cada control de la ventana tiene su tecla y la lleva pintada encima
/// (`KeyHint`). Teclas sueltas para lo de más uso; combinaciones (⇧, ⌥, ⌃) solo donde no llegan.
///
///     1 2 3 4 5 6 7 8 │ 9      clips de las escenas 1-4 (una columna de teclas = una pista)
///     Q W E R T Y U I │ O      y, a la derecha, lanzar la escena de esa fila.
///     A S D F G H J K │ L      Con ⇧: escenas 5-8.
///     Z X C V B N M , │ .
///
///     ⌥ + el mismo bloque: fila 1 parar pista, Q mute, A solo, Z efectos.
///     ⌃Q…⌃I / ⌃A…⌃K: volumen +3 / −3 dB (⌃O / ⌃L el master).
///     ⌃Z…⌃N: AUTO (− + Quieto, Cambia ya, Drop, Break); ⌃M / ⌃, una estrella menos / más.
///     ⏎ play · espacio parar todo · ← → página · + − BPM · ' ¡ tono · ç mayor/menor ·
///     ` cuantizar · 0 AUTO · P ¿Y ahora? · Ñ ARMAR · ´ TROCEAR · < ⓘ · º enseñar u ocultar las teclas.
///     ⌥9 ⌥O ⌥L: las tarjetas de «¿Y ahora?» (con la tira abierta); ⌥. otros caminos.
///
/// Lo que sale encima (`Panel`: efectos de una pista, tono, cuantizar, sesión) se queda con el
/// teclado mientras está abierto: sus teclas van pintadas dentro, el bloque deja de lanzar clips
/// (y sus letras se apagan) y esc lo cierra. En el de efectos, cada hueco es una fila del teclado:
///
///     1 2 3 4 5 6     hueco 1: encender/apagar · knob − · knob + · efecto anterior · siguiente · quitar
///     Q W E R T Y     hueco 2
///     A S D F G H     hueco 3
///
/// Las teclas son físicas (código de tecla): la tabla vale con cualquier distribución, y la
/// letra pintada es la de la distribución puesta (en español: Ñ, ´, ç, º…). Mientras se
/// escribe en un campo (BPM, renombrar) las teclas son del campo. En PADS, el bloque toca los pads
/// (ver `AppModel.setUpPads`).
final class KeyboardMap: ObservableObject {
    static let shared = KeyboardMap()

    enum Mod: Hashable, CaseIterable { case none, shift, option, control }

    struct Combo: Hashable {
        let mod: Mod
        let key: UInt16
    }

    enum Action: Hashable {
        case clip(track: Int, scene: Int)
        case scene(Int)
        case stopTrack(Int), mute(Int), solo(Int), fx(Int)
        /// Pista 8 = master.
        case volume(track: Int, up: Bool)
        case play, stopAll, page(Int), bpm(Int), tonic(Int), mode, quantum
        case auto, autoNudge(Int), autoHold, autoChange, autoDrop, autoBreak, autoStar(Int)
        case suggest, arm, slice, about, hints
        /// Con ⌘ (las hace el menú Ver, como en cualquier app del Mac): solo se pintan.
        case textSmaller, textBigger, textReset
        /// «¿Y ahora?»: la tarjeta N y «otros caminos».
        case card(Int), moreCards
        /// Dentro del panel de efectos (de la pista del panel abierto), por hueco.
        case fxPower(Int), fxAmount(slot: Int, up: Bool), fxKind(slot: Int, step: Int), fxNone(Int)
        /// Dentro de los paneles de tono y cuantizar.
        case pickTonic(Int), pickQuantum(Int)
        /// Dentro del panel de sesión.
        case sessionNew, sessionOpen, sessionSave, sessionSaveAs, sessionSort, sessionAutoSort, sessionFolder, sessionExport
        case sessionMove(Int), sessionPick
        case closePanel
        /// Lo demás (PADS, SCRATCH, PAISAJES, SELEC, el menú de un clip, las listas): un control con
        /// nombre, el mismo que pinta la vista compartida con `.lgKey("pads.rec")` (`KeyboardPages.swift`).
        case ui(String)

        /// Lanzar clips y escenas: con un panel abierto no hacen nada.
        var isGrid: Bool {
            switch self {
            case .clip, .scene: return true
            default: return false
            }
        }
    }

    /// Lo que sale encima de la ventana y se queda con el teclado.
    enum Panel: Hashable {
        case fx(Int), tonic, quantum, session
        /// SELEC con el teclado: las teclas de los clips los marcan (la barra de SELEC, sin capa encima).
        case select
        /// «Menú de un clip»: primero su tecla (`clipPick`), luego lo que se hace con él (`slot`).
        case clipPick, slot(SlotID)
        /// Una lista para elegir con ↑ ↓ ⏎ (bancos de PADS, lecciones, origen y destino de TRAVESÍA).
        case list(ListKind)
        /// Secuencias de una columna, y compartir un trozo.
        case sequence(Int), share
        /// La tableta (iPad viejo, móvil…) como mando, por el navegador.
        case tablet
        /// Ajustes: la ayuda, la letra, las teclas pintadas y el orden.
        case settings
        /// AURICULARES: las dos salidas y qué va por cada una.
        case outputs
        /// «Mac + iPad»: a quién maneja el Launch Control, y JUNTOS.
        case link

        enum ListKind: Hashable { case kit, lesson, travelFrom, travelTo, decks }
        enum Kind: Hashable { case fx, tonic, quantum, session, select, clipPick, slot, list, link, sequence, share, tablet, settings, outputs }
        var kind: Kind {
            switch self {
            case .fx: return .fx
            case .tonic: return .tonic
            case .quantum: return .quantum
            case .session: return .session
            case .select: return .select
            case .clipPick: return .clipPick
            case .slot: return .slot
            case .list: return .list
            case .link: return .link
            case .sequence: return .sequence
            case .share: return .share
            case .tablet: return .tablet
            case .settings: return .settings
            case .outputs: return .outputs
            }
        }

        /// El control del que cuelga (`.lgAnchor`).
        var anchorID: String {
            switch self {
            case .fx(let t): return "fx.\(t)"
            case .tonic: return "tonic"
            case .quantum: return "quantum"
            case .session: return "session"
            case .select, .clipPick: return ""
            case .slot(let id): return "slot.\(id.track).\(id.scene)"
            case .list(.kit): return "pads.kit"
            case .list(.lesson): return "pads.lessons"
            case .list(.travelFrom): return "travel.from"
            case .list(.travelTo): return "travel.to"
            case .list(.decks): return "decks"
            case .link: return "link"
            case .sequence(let t): return "seq.\(t)"
            case .share: return "share"
            case .tablet: return "tablet"
            case .settings: return "settings"
            case .outputs: return "outputs"
            }
        }

        /// Sale encima, con el resto oscurecido (SELEC no: es la barra de siempre).
        var overlays: Bool { self != .select }
        /// Las teclas de los clips siguen pintadas (y valen: marcan o eligen el clip).
        var usesGrid: Bool { self == .select || self == .clipPick }
        /// Debajo del control (o encima, si es del mezclador o de abajo de la ventana).
        var above: Bool {
            switch self {
            case .fx: return true
            default: return false
            }
        }
    }

    /// Bloque 4×8, con las mismas columnas que la parrilla.
    static let block: [[UInt16]] = [
        [18, 19, 20, 21, 23, 22, 26, 28],   // 1 2 3 4 5 6 7 8
        [12, 13, 14, 15, 17, 16, 32, 34],   // Q W E R T Y U I
        [0, 1, 2, 3, 5, 4, 38, 40],         // A S D F G H J K
        [6, 7, 8, 9, 11, 45, 46, 43],       // Z X C V B N M ,
    ]
    /// La columna de después: escenas y master (9 O L .).
    static let ninth: [UInt16] = [25, 31, 37, 47]
    /// La fila de los números entera: 1 2 3 4 5 6 7 8 9 0 ' ¡ (las 12 notas en el panel de tono).
    static let numberRow: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]
    /// La fila de debajo: Q W E R T Y U I O P ` + (las 12 escalas en el panel de tono).
    static let scaleRow: [UInt16] = [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30]
    static let escape: UInt16 = 53
    /// Las demás teclas sueltas.
    static let single: [UInt16: Action] = [
        36: .play, 76: .play, 49: .stopAll,
        123: .page(-1), 124: .page(1),
        30: .bpm(1), 44: .bpm(-1),          // + −
        27: .tonic(-1), 24: .tonic(1),      // ' ¡
        42: .mode,                           // ç
        33: .quantum,                        // `
        29: .auto,                           // 0
        48: .ui("select"),                   // ⇥ SELEC con el teclado
        125: .ui("clipMenu"),                // ↓ menú de un clip
        35: .suggest,                        // P
        41: .arm,                            // Ñ
        39: .slice,                          // ´
        50: .about,                          // <
        10: .hints,                          // º
    ]

    static let table: [Combo: Action] = {
        var t: [Combo: Action] = [:]
        func put(_ mod: Mod, _ key: UInt16, _ a: Action) {
            precondition(t[Combo(mod: mod, key: key)] == nil, "tecla repetida: \(mod) \(key)")
            t[Combo(mod: mod, key: key)] = a
        }
        for (row, keys) in block.enumerated() {
            for (track, key) in keys.enumerated() {
                put(.none, key, .clip(track: track, scene: row))
                put(.shift, key, .clip(track: track, scene: row + 4))
            }
            put(.none, ninth[row], .scene(row))
            put(.shift, ninth[row], .scene(row + 4))
        }
        for track in 0..<8 {
            put(.option, block[0][track], .stopTrack(track))
            put(.option, block[1][track], .mute(track))
            put(.option, block[2][track], .solo(track))
            put(.option, block[3][track], .fx(track))
            put(.control, block[1][track], .volume(track: track, up: true))
            put(.control, block[2][track], .volume(track: track, up: false))
        }
        put(.control, ninth[1], .volume(track: 8, up: true))
        put(.control, ninth[2], .volume(track: 8, up: false))
        let auto: [Action] = [.autoNudge(-1), .autoNudge(1), .autoHold, .autoChange, .autoDrop, .autoBreak, .autoStar(-1), .autoStar(1)]
        for (i, a) in auto.enumerated() { put(.control, block[3][i], a) }
        for i in 0..<3 { put(.option, ninth[i], .card(i)) }
        put(.option, ninth[3], .moreCards)
        put(.shift, 41, .ui("link"))        // ⇧Ñ: Mac + iPad
        put(.shift, 10, .ui("help"))        // ⇧º: globos de ayuda
        put(.shift, 35, .ui("voice"))       // ⇧P: órdenes por voz
        put(.option, 35, .ui("share"))      // ⌥P: compartir lo que acaba de sonar
        put(.option, 36, .ui("export.sounding")) // ⌥⏎: a Ableton, solo lo que suena
        put(.control, 47, .ui("auto.slower"))    // ⌃.
        put(.control, 25, .ui("auto.explore"))   // ⌃9
        for t in 0..<8 { put(.control, block[0][t], .ui("seq.open.\(t)")) }
        // Partes de la canción: ⌥0 ⌥' ⌥¡ ⌥` ⌥+ ⌥Ñ (lo que queda a la derecha del bloque).
        for (i, key) in ([29, 27, 24, 33, 30, 41] as [UInt16]).enumerated() { put(.option, key, .ui("song.\(i)")) }
        put(.shift, 123, .ui("deck.a"))
        put(.shift, 124, .ui("deck.b"))
        put(.shift, 27, .ui("deck.c"))      // ⇧' ⇧¡ platos C y D; ⌥ç ⌥´ de fondo o en la red; ⇧ç ⇧´ otro ritmo
        put(.shift, 24, .ui("deck.d"))
        put(.option, 42, .ui("net.role.c"))
        put(.option, 39, .ui("net.role.d"))
        put(.shift, 42, .ui("net.rhythm.c"))
        put(.shift, 39, .ui("net.rhythm.d"))
        put(.shift, 29, .ui("var.all"))     // ⇧0: real o imitado, toda la canción
        put(.control, 29, .ui("bars.next")) // filtros: ⌃0 compases, ⌃' intensidad, ⌃¡ parte, ⌃⌫ ninguno
        put(.control, 27, .ui("level.next"))
        put(.control, 24, .ui("part.next"))
        put(.control, 51, .ui("filter.clear"))
        put(.shift, 50, .ui("tablet"))      // ⇧<: la tableta como mando
        put(.option, 50, .ui("settings"))   // ⌥<: ajustes (también ⌘,)
        put(.control, 41, .ui("outputs"))   // ⌃Ñ: auriculares
        put(.shift, 125, .ui("deck.menu"))
        put(.shift, 126, .ui("deck.key"))
        put(.shift, 36, .ui("xfa.on"))      // ⇧⏎ crossfader solo; ⇧− la manera; ⇧+ los compases
        put(.shift, 44, .ui("xfa.mode"))
        put(.shift, 30, .ui("xfa.bars"))
        put(.option, 123, .ui("xf.left"))
        put(.option, 124, .ui("xf.right"))
        put(.option, 125, .ui("xf.center"))
        put(.option, 126, .ui("xf.curve"))
        for (key, a) in single { put(.none, key, a) }
        return t
    }()

    /// Las teclas de cada panel (mandan sobre las de `table` mientras está abierto).
    static let panelTables: [Panel.Kind: [Combo: Action]] = {
        func table(_ pairs: [(UInt16, Action)]) -> [Combo: Action] {
            var t: [Combo: Action] = [Combo(mod: .none, key: escape): .closePanel]
            for (key, a) in pairs {
                precondition(t[Combo(mod: .none, key: key)] == nil, "tecla repetida en un panel: \(key)")
                t[Combo(mod: .none, key: key)] = a
            }
            return t
        }
        var fx: [(UInt16, Action)] = []
        for slot in 0..<Mixer.effectSlots {
            let row = block[slot]
            fx += [(row[0], .fxPower(slot)), (row[1], .fxAmount(slot: slot, up: false)), (row[2], .fxAmount(slot: slot, up: true)),
                   (row[3], .fxKind(slot: slot, step: -1)), (row[4], .fxKind(slot: slot, step: 1)), (row[5], .fxNone(slot))]
        }
        let session: [(UInt16, Action)] = [
            (45, .sessionNew), (0, .sessionOpen), (5, .sessionSave), (8, .sessionSaveAs),   // N A G C
            (2, .sessionSort), (1, .sessionAutoSort), (3, .sessionFolder), (14, .sessionExport), // D S F E
            (126, .sessionMove(-1)), (125, .sessionMove(1)), (36, .sessionPick), (76, .sessionPick),
        ]
        var t: [Panel.Kind: [Combo: Action]] = [
            .fx: table(fx),
            .tonic: table(numberRow.enumerated().map { ($0.element, .pickTonic($0.offset)) }
                          + scaleRow.enumerated().map { ($0.element, .ui("scale.\($0.offset)")) }),
            .quantum: table(quanta.indices.map { (numberRow[$0], .pickQuantum($0)) }),
            .session: table(session),
        ]
        for (kind, pairs) in uiPanelTables {
            var m: [Combo: Action] = [Combo(mod: .none, key: escape): .closePanel]
            for (mod, key, id) in pairs {
                precondition(m[Combo(mod: mod, key: key)] == nil, "tecla repetida en un panel: \(mod) \(key)")
                m[Combo(mod: mod, key: key)] = .ui(id)
            }
            t[kind] = m
        }
        return t
    }()

    /// Las teclas de cada página que no es CLIPS: mandan sobre las de `table` en esa página.
    static let pageTables: [AppModel.Page: [Combo: Action]] = {
        var out: [AppModel.Page: [Combo: Action]] = [:]
        for (page, pairs) in uiPageTables {
            var m: [Combo: Action] = [:]
            for (mod, key, id) in pairs {
                precondition(m[Combo(mod: mod, key: key)] == nil, "tecla repetida en \(page): \(mod) \(key)")
                m[Combo(mod: mod, key: key)] = .ui(id)
            }
            out[page] = m
        }
        return out
    }()

    /// PAISAJES con «Generar» a la vista: las suyas en lugar de las de la página.
    static let generateTable: [Combo: Action] = {
        var m: [Combo: Action] = [:]
        for (mod, key, id) in uiGenerateKeys {
            precondition(m[Combo(mod: mod, key: key)] == nil, "tecla repetida en Generar: \(mod) \(key)")
            m[Combo(mod: mod, key: key)] = .ui(id)
        }
        return m
    }()

    /// Las acciones de dentro de los paneles (las de fuera se apagan si un panel les quita la tecla).
    static let panelActions: Set<Action> = Set(panelTables.values.flatMap { $0.values })

    static let comboOf: [Action: Combo] = {
        var r: [Action: Combo] = [:]
        // Si una acción tiene dos teclas (⏎ y el ⏎ del teclado numérico), se pinta la principal.
        for (c, a) in table where r[a] == nil || c.key == 36 { r[a] = c }
        for t in pageTables.values { for (c, a) in t where r[a] == nil || c.key == 36 { r[a] = c } }
        for (c, a) in generateTable where r[a] == nil { r[a] = c }
        for t in panelTables.values { for (c, a) in t where r[a] == nil || c.key == 36 { r[a] = c } }
        return r
    }()

    // MARK: Estado de la pantalla

    /// Letras encima de cada control (º las enseña u oculta). Se recuerda.
    @Published var showHints = UserDefaults.standard.object(forKey: "keyHints") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showHints, forKey: "keyHints")
            LGKeys.shared.show = showHints
        }
    }
    /// El panel abierto (con su tecla o con clic): sus teclas mandan. Uno a la vez.
    @Published var panel: Panel? {
        didSet { if panel != oldValue { LGKeys.shared.changed() } }
    }
    /// En las listas (bancos, lecciones, TRAVESÍA): la marcada.
    @Published var listCursor = 0
    /// Panel de secuencias: los pasos que se van tecleando y los compases de cada uno.
    @Published var seqDraft: [Int] = []
    @Published var seqBars = 0
    /// «Renombrar la pista…» desde el menú de un clip: la pista cuyo nombre se edita.
    @Published var renaming: Int?
    /// Teclas mantenidas (CORTE, el disco de SCRATCH, el crossfader, VARIAR): al soltarlas, se sueltan.
    private var held: [UInt16: String] = [:]

    init() {
        // Las vistas compartidas con el iPad preguntan aquí su tecla.
        LGKeys.shared.label = { [weak self] id in self?.label(.ui(id)) }
        LGKeys.shared.hidden = { [weak self] id in self?.coveredByPanel(.ui(id)) ?? false }
        LGKeys.shared.show = showHints
    }
    /// El panel de efectos abierto (⌥Z…, o clic en FX).
    var fxTrack: Int? {
        if case .fx(let t) = panel { return t }
        return nil
    }
    /// En el panel de sesión: la guardada marcada (↑ ↓, ⏎ la abre).
    @Published var sessionCursor = 0
    /// El ⓘ abierto con el teclado (<).
    @Published var aboutOpen = false
    /// La última tecla pulsada: su letra se enciende un momento.
    @Published private(set) var lit: Action?
    private var litWork: DispatchWorkItem?

    // MARK: Letras

    private var labelCache: [UInt16: String] = [:]

    /// «Q», «⇧Q», «⌥1», «⌃Ñ», «⏎»…
    func label(_ action: Action) -> String? {
        switch action {
        case .textSmaller: return "⌘−"
        case .textBigger: return "⌘+"
        case .textReset: return "⌘0"
        default: break
        }
        guard let c = Self.comboOf[action] else { return nil }
        let mod: String
        switch c.mod {
        case .none: mod = ""
        case .shift: mod = "⇧"
        case .option: mod = "⌥"
        case .control: mod = "⌃"
        }
        return mod + keyLabel(c.key)
    }

    func keyLabel(_ code: UInt16) -> String {
        switch code {
        case 36, 76: return "⏎"
        case 49: return "espacio"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 53: return "esc"
        case 48: return "⇥"
        case 51: return "⌫"
        default: break
        }
        if let l = labelCache[code] { return l }
        let l = Self.layoutLabel(code) ?? Self.spanish[code] ?? "?"
        labelCache[code] = l
        return l
    }

    /// La letra de esa tecla en la distribución de teclado puesta.
    private static func layoutLabel(_ code: UInt16) -> String? {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var len = 0
            let err = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                     OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
            guard err == noErr, len > 0 else { return nil }
            let s = String(utf16CodeUnits: chars, count: len).uppercased()
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
        }
    }

    /// Teclado español ISO (si no se puede leer la distribución).
    static let spanish: [UInt16: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0", 27: "'", 24: "¡",
        12: "Q", 13: "W", 14: "E", 15: "R", 17: "T", 16: "Y", 32: "U", 34: "I", 31: "O", 35: "P", 33: "`", 30: "+",
        0: "A", 1: "S", 2: "D", 3: "F", 5: "G", 4: "H", 38: "J", 40: "K", 37: "L", 41: "Ñ", 39: "´", 42: "Ç",
        6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 45: "N", 46: "M", 43: ",", 47: ".", 44: "-", 10: "º", 50: "<",
    ]

    // MARK: Pulsar

    /// Lo que hace una tecla. true si era nuestra (y no sigue a la ventana).
    func handle(_ event: NSEvent, model: AppModel) -> Bool {
        if event.type == .keyUp {
            guard let id = held.removeValue(forKey: event.keyCode) else { return false }
            release(id, model: model)
            return true
        }
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.shift, .option, .control, .command])
        let mod: Mod
        switch flags {
        case []: mod = .none
        case [.shift]: mod = .shift
        case [.option]: mod = .option
        case [.control]: mod = .control
        default: return false
        }
        let combo = Combo(mod: mod, key: event.keyCode)
        // El de efectos se va con el mezclador (otra página).
        if case .fx = panel, model.page != .clips { panel = nil }
        if let p = panel, let action = Self.panelTables[p.kind]?[combo] {
            return press(action, event: event, model: model)
        }
        // Lo de la página (PADS, SCRATCH, PAISAJES) manda sobre lo de CLIPS.
        let page = model.page == .scapes && model.generateUI.on ? Self.generateTable : Self.pageTables[model.page]
        if let action = page?[combo], isOnScreen(action, model: model) {
            return press(action, event: event, model: model)
        }
        guard let action = Self.table[combo] else { return false }
        // Con un panel abierto, el bloque no lanza clips (sus letras se apagan): nada, ni pitido.
        if panel != nil, action.isGrid { return true }
        guard isOnScreen(action, model: model) else { return false }
        return press(action, event: event, model: model)
    }

    private func press(_ action: Action, event: NSEvent, model: AppModel) -> Bool {
        if case .ui(let id) = action, Self.holds.contains(id) {
            // Mantenida: el primer golpe agarra; las repeticiones solo si el control las quiere.
            if event.isARepeat {
                if repeats(action) { perform(action, model: model) }
                return true
            }
            held[event.keyCode] = id
        } else if event.isARepeat && !repeats(action) {
            return true
        }
        perform(action, model: model)
        light(action)
        return true
    }

    /// Con un panel abierto, la letra de un control de fuera se apaga si esa tecla ahora es del
    /// panel (o si es del bloque de clips).
    func coveredByPanel(_ action: Action) -> Bool {
        guard let p = panel else { return false }
        if action.isGrid { return !p.usesGrid }
        guard !Self.panelActions.contains(action), let c = Self.comboOf[action] else { return false }
        return Self.panelTables[p.kind]?[c] != nil
    }

    /// Abrir (o cerrar, si ya lo está) un panel. El de sesión empieza marcando la sesión abierta.
    func toggle(_ p: Panel, model: AppModel? = nil) {
        if panel == p {
            panel = nil
            return
        }
        if p == .session, let model {
            model.refreshSessions()
            sessionCursor = model.currentURL.flatMap { model.savedSessions.firstIndex(of: $0) } ?? 0
        }
        if case .list(let kind) = p, let model {
            if kind == .decks { model.refreshSessions() }
            let entries = listEntries(kind, model: model)
            listCursor = entries.firstIndex { $0.checked && !$0.header } ?? entries.firstIndex { !$0.header } ?? 0
        }
        if p == .share { model?.share.capture(model?.host?.recent) }
        panel = p
    }

    static var suggestOpen: Bool { UserDefaults.standard.bool(forKey: "suggestPanel") || SuggestStrip.forceOpen }

    /// Solo hace algo lo que se ve: la parrilla, el mezclador y AUTO están en CLIPS; la barra de arriba, siempre.
    func isOnScreen(_ action: Action, model: AppModel) -> Bool {
        let grid = model.visibleSession
        switch action {
        case .clip, .scene, .stopTrack, .mute, .solo, .fx, .volume, .auto:
            return model.page == .clips
        case .autoNudge, .autoHold, .autoChange, .autoDrop, .autoBreak, .autoStar:
            return model.page == .clips && model.visibleSession.auto.on
        case .slice:
            return grid.drums.remoteSlices?.armedName != nil
        case .card(let i):
            return Self.suggestOpen && (model.page == .clips || model.page == .scapes) && i < grid.suggest.remote.cards.count
        case .moreCards:
            return Self.suggestOpen && (model.page == .clips || model.page == .scapes)
        case .ui(let id):
            return uiOnScreen(id, model: model)
        default:
            return true
        }
    }

    private func repeats(_ action: Action) -> Bool {
        switch action {
        case .bpm, .volume, .fxAmount, .fxKind, .sessionMove: return true
        case .ui(let id): return Self.repeating.contains(id)
        default: return false
        }
    }

    /// Cerrar el panel y luego hacer lo que abre un diálogo (abrir, guardar como…), ya sin él encima.
    func closeThen(_ work: @escaping () -> Void) {
        panel = nil
        DispatchQueue.main.async(execute: work)
    }

    /// Los efectos en el orden del Launch Control con Shift: ninguno y luego el catálogo.
    static let effectCycle: [EffectKind] = [.none] + EffectKind.selectable

    static let quanta: [Double] = [0, 1, 2, 4, 8]
    static let pages: [AppModel.Page] = [.clips, .pads, .scratch, .scapes, .news, .wiring, .manual]

    func perform(_ action: Action, model: AppModel) {
        let session = model.session
        let grid = model.visibleSession
        trace("ui", "tecla", ["action": "\(action)"])
        switch action {
        case .clip(let t, let s):
            let id = SlotID(track: t, scene: s)
            guard grid.slot(id).status == .ready else { return }
            // Con ARMAR encendido, como el clic: arma el clip en vez de lanzarlo.
            if model.player.armMode {
                model.player.armMode = false
                grid.drums.toggleArm(id)
            } else {
                grid.launch(id)
            }
        case .scene(let s): grid.launchScene(s)
        case .stopTrack(let t): grid.stopTrack(t)
        case .mute(let t): grid.setMute(t, !grid.mix[t].mute)
        case .solo(let t): grid.setSolo(t, !grid.mix[t].solo)
        case .fx(let t): toggle(.fx(t), model: model)
        case .volume(let t, let up):
            let step = up ? 3.0 : -3.0
            if t == 8 {
                grid.setMaster(db: min(6, max(-60, grid.masterDb + step)))
            } else {
                grid.setVolume(t, db: min(6, max(-60, grid.mix[t].volumeDb + step)))
            }
        case .play: session.play()
        // Con dos platos, para los dos.
        case .stopAll: model.deckPair.stopBoth()
        case .page(let d):
            let i = Self.pages.firstIndex(of: model.page) ?? 0
            model.page = Self.pages[(i + d + Self.pages.count) % Self.pages.count]
        case .bpm(let d): session.setBpm(d > 0 ? session.bpm.rounded(.down) + 1 : session.bpm.rounded(.up) - 1)
        case .tonic(let d): session.setKey(MusicalKey(tonic: (session.key.tonic + d + 12) % 12, mode: session.key.mode))
        case .mode: session.setKey(MusicalKey(tonic: session.key.tonic, mode: session.key.mode == .major ? .minor : .major))
        case .quantum:
            let i = Self.quanta.firstIndex(of: session.quantum) ?? 3
            session.setQuantum(Self.quanta[(i + 1) % Self.quanta.count])
        case .auto: grid.auto.setOn(!grid.auto.on)
        case .autoNudge(let d): grid.auto.nudge(d)
        case .autoHold: grid.auto.holdToggle()
        case .autoChange: grid.auto.changeNow()
        case .autoDrop: grid.auto.drop()
        case .autoBreak: grid.auto.breakdown()
        case .autoStar(let d): grid.auto.rate(max(1, min(5, grid.auto.stars + d)))
        case .suggest: UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "suggestPanel"), forKey: "suggestPanel")
        case .arm: model.player.armMode.toggle()
        case .slice: if grid.drums.sliceArmed() { model.page = .pads }
        case .about:
            panel = nil
            aboutOpen.toggle()
        case .hints: showHints.toggle()
        case .textSmaller: LGTextScale.shared.change(by: -1)
        case .textBigger: LGTextScale.shared.change(by: 1)
        case .textReset: LGTextScale.shared.set(1)
        case .card(let i):
            let cards = grid.suggest.remote.cards
            if cards.indices.contains(i) { RemoteAdapter.apply(RemoteSuggestions.apply(cards[i].id), to: grid) }
        case .moreCards: RemoteAdapter.apply(RemoteSuggestions.more, to: grid)
        case .fxPower(let s):
            guard let t = fxTrack else { return }
            grid.setEffectOn(t, slot: s, on: !grid.effects[t][s].on)
        case .fxAmount(let s, let up):
            // De 5 en 5 (de 0 a 100 en 20 pulsaciones; mantenida, repite).
            guard let t = fxTrack else { return }
            grid.setEffectAmount(t, slot: s, amount: ((grid.effects[t][s].amount + (up ? 0.05 : -0.05)) * 20).rounded() / 20)
        case .fxKind(let s, let step):
            guard let t = fxTrack else { return }
            let all = Self.effectCycle
            let i = all.firstIndex(of: grid.effects[t][s].kind) ?? 0
            grid.setEffect(t, slot: s, kind: all[(i + step % all.count + all.count) % all.count])
        case .fxNone(let s):
            guard let t = fxTrack else { return }
            grid.setEffect(t, slot: s, kind: .none)
        case .pickTonic(let pc):
            session.setKey(MusicalKey(tonic: pc, mode: session.key.mode))
            panel = nil
        case .pickQuantum(let i):
            session.setQuantum(Self.quanta[i])
            panel = nil
        case .sessionNew: closeThen { model.newSession() }
        case .sessionOpen: closeThen { model.chooseAndOpen() }
        case .sessionSave: closeThen { model.save() }
        case .sessionSaveAs: closeThen { model.saveAs() }
        case .sessionSort:
            panel = nil
            session.sortByDensity()
        case .sessionAutoSort: session.setAutoSort(!session.autoSort)
        case .sessionFolder: closeThen { NSWorkspace.shared.open(AppModel.sessionsDir) }
        case .sessionExport:
            guard !model.exporting else { return }
            closeThen { model.exportToLive() }
        case .sessionMove(let d):
            sessionCursor = min(max(0, sessionCursor + d), max(0, model.savedSessions.count - 1))
        case .sessionPick:
            guard model.savedSessions.indices.contains(sessionCursor) else { return }
            let url = model.savedSessions[sessionCursor]
            closeThen { model.open(url) }
        case .closePanel: panel = nil
        case .ui(let id): performUI(id, model: model)
        }
    }

    private func light(_ action: Action) {
        lit = action
        if case .ui(let id) = action {
            LGKeys.shared.lit = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if LGKeys.shared.lit == id { LGKeys.shared.lit = nil } }
        }
        litWork?.cancel()
        let w = DispatchWorkItem { [weak self] in if self?.lit == action { self?.lit = nil } }
        litWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }
}

// MARK: - Letras en pantalla

/// La tecla de un control, pintada encima o al lado. Se enciende en verde al pulsarla.
/// Vista propia que observa el mapa: las casillas (Equatable) no se redibujan por esto.
struct KeyHint: View {
    @ObservedObject private var map = KeyboardMap.shared
    let action: KeyboardMap.Action
    /// Para «−» / «+» al lado de la letra (volumen, estrellas).
    var suffix = ""
    /// La de enseñar u ocultar las letras se ve siempre.
    var always = false

    init(_ action: KeyboardMap.Action, suffix: String = "", always: Bool = false) {
        self.action = action
        self.suffix = suffix
        self.always = always
    }

    var body: some View {
        if map.showHints || always, !map.coveredByPanel(action), let label = map.label(action) {
            KeyCap(text: label + suffix, lit: map.lit == action)
        }
    }
}

/// Las de menú (⌘…): fijas, solo se pintan.
struct MenuKeyHint: View {
    @ObservedObject private var map = KeyboardMap.shared
    let text: String

    var body: some View {
        if map.showHints { KeyCap(text: text) }
    }
}

extension View {
    /// Un control de la barra de arriba con sus teclas en una fila propia debajo: no tapan nada y,
    /// con los atajos ocultos, la fila desaparece.
    func keyHintBelow(_ action: KeyboardMap.Action) -> some View { keyHintsBelow([action]) }

    func keyHintsBelow(_ actions: [KeyboardMap.Action]) -> some View {
        barItem { ForEach(actions, id: \.self) { KeyHint($0) } }
    }

    func barItem<H: View>(@ViewBuilder hints: () -> H) -> some View {
        BarItem(content: self, hints: hints())
    }

    /// Un control o un texto de la barra sin tecla: a la misma altura que los demás.
    func barRow() -> some View { frame(height: barHeight) }

    /// La tecla del control en una esquina, sin moverlo.
    func keyHint(_ action: KeyboardMap.Action, _ alignment: Alignment = .bottomTrailing, suffix: String = "") -> some View {
        overlay(alignment: alignment) { KeyHint(action, suffix: suffix).padding(2) }
    }
}

/// Alto de todos los controles de la barra de arriba.
var barHeight: CGFloat { lgs(26) }

struct BarItem<Content: View, Hints: View>: View {
    @ObservedObject private var map = KeyboardMap.shared
    let content: Content
    let hints: Hints

    var body: some View {
        VStack(spacing: lgs(3)) {
            content.frame(height: barHeight)
            if map.showHints { HStack(spacing: 2) { hints }.frame(height: lgs(14)) }
        }
    }
}

/// Los botones de la barra de arriba, todos del mismo alto y con el mismo fondo.
struct BarButtonStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, lgs(8))
            .frame(minWidth: barHeight, minHeight: barHeight, maxHeight: barHeight)
            .background(RoundedRectangle(cornerRadius: 6).fill(on || configuration.isPressed ? Palette.clip : Palette.panel))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

/// «Atajos»: enseña u oculta de golpe las teclas pintadas en toda la ventana (también con º).
struct KeyHintsToggle: View {
    @ObservedObject private var map = KeyboardMap.shared

    var body: some View {
        Button { map.showHints.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: map.showHints ? "keyboard.fill" : "keyboard").font(.lg(size: 11))
                Text("Atajos").font(.lg(size: 11, weight: .semibold))
                KeyHint(.hints, always: true)
            }
        }
        .buttonStyle(BarButtonStyle(on: map.showHints))
        .barRow()
        .lgHelp(map.showHints ? "Ocultar los atajos de teclado de toda la ventana (º)" : "Mostrar los atajos de teclado de toda la ventana (º)")
    }
}

/// «Ayuda»: enciende o apaga los globos que salen al dejar el ratón quieto (también con ⇧º).
struct HelpToggle: View {
    @ObservedObject private var help = HoverHelp.shared

    var body: some View {
        Button { help.on.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: help.on ? "questionmark.circle.fill" : "questionmark.circle").font(.lg(size: 11))
                Text(help.on ? "Ayuda: sí" : "Ayuda: no").font(.lg(size: 11, weight: .semibold))
                KeyHint(.ui("help"))
            }
        }
        .buttonStyle(BarButtonStyle(on: help.on))
        .barRow()
        .lgHelp("Ayuda encendida: deja el ratón \(Int(help.delay)) segundos quieto encima de lo que sea y sale un globo como este. Clic: apagarla. Los segundos se cambian en Ajustes (⌥<).")
    }
}
