import AppKit
import Carbon
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// Mac keyboard: each control in the window has its key and carries it painted on it
/// (`KeyHint`). Single keys for the most used; combinations (⇧, ⌥, ⌃) only where they run out.
///
///     1 2 3 4 5 6 7 8 │ 9      clips of scenes 1-4 (one column of keys = one track)
///     Q W E R T Y U I │ O      and, on the right, launch the scene of that row.
///     A S D F G H J K │ L      With ⇧: scenes 5-8.
///     Z X C V B N M , │ .
///
///     ⌥ + the same block: row 1 stop track, Q mute, A solo, Z effects.
///     ⌃Q…⌃I / ⌃A…⌃K: volume +3 / −3 dB (⌃O / ⌃L the master).
///     ⌃Z…⌃N: AUTO (− + Hold still, Change now, Drop, Break); ⌃M / ⌃, one star less / more.
///     ⏎ play · space stop all · ← → page · + − BPM · ' ¡ key · ç major/minor ·
///     ` quantize · 0 AUTO · P What next? · Ñ ARM · ´ SLICE · < ⓘ · º show or hide the keys.
///     ⌥9 ⌥O ⌥L: the “What next?” cards (with the strip open); ⌥. other paths.
///
/// What comes up on top (`Panel`: a track's effects, key, quantize, session) keeps the
/// keyboard while open: its keys are painted inside, the block stops launching clips
/// (and its letters dim) and esc closes it. In the effects one, each slot is a keyboard row:
///
///     1 2 3 4 5 6     slot 1: on/off · knob − · knob + · previous effect · next · remove
///     Q W E R T Y     slot 2
///     A S D F G H     slot 3
///
/// The keys are physical (key code): the table works with any layout, and the
/// painted letter is that of the current layout (in Spanish: Ñ, ´, ç, º…). While
/// typing in a field (BPM, rename) the keys belong to the field. In PADS, the block plays the pads
/// (see `AppModel.setUpPads`).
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
        /// Track 8 = master.
        case volume(track: Int, up: Bool)
        case play, stopAll, page(Int), bpm(Int), tonic(Int), mode, quantum
        case auto, autoNudge(Int), autoHold, autoChange, autoDrop, autoBreak, autoStar(Int)
        case suggest, arm, slice, about, hints
        /// With ⌘ (handled by the View menu, as in any Mac app): they are only painted.
        case textSmaller, textBigger, textReset
        /// “What next?”: card N and “other paths”.
        case card(Int), moreCards
        /// Inside the effects panel (of the track of the open panel), by slot.
        case fxPower(Int), fxAmount(slot: Int, up: Bool), fxKind(slot: Int, step: Int), fxNone(Int)
        /// Inside the key and quantize panels.
        case pickTonic(Int), pickQuantum(Int)
        /// Inside the session panel.
        case sessionNew, sessionOpen, sessionSave, sessionSaveAs, sessionSort, sessionAutoSort, sessionFolder, sessionExport
        case sessionMove(Int), sessionPick
        case closePanel
        /// The rest (PADS, SCRATCH, LANDSCAPES, SELECT, a clip's menu, the lists): a control with
        /// a name, the same one the shared view paints with `.lgKey("pads.rec")` (`KeyboardPages.swift`).
        case ui(String)

        /// Launch clips and scenes: with a panel open they do nothing.
        var isGrid: Bool {
            switch self {
            case .clip, .scene: return true
            default: return false
            }
        }
    }

    /// What comes up over the window and keeps the keyboard.
    enum Panel: Hashable {
        case fx(Int), tonic, quantum, session
        /// SELECT with the keyboard: the clip keys mark them (the SELECT bar, with no layer on top).
        case select
        /// “Menu of a clip”: first its key (`clipPick`), then what is done with it (`slot`).
        case clipPick, slot(SlotID)
        /// A list to choose from with ↑ ↓ ⏎ (PADS kits, lessons, JOURNEY origin and destination).
        case list(ListKind)
        /// Sequences of a column, and sharing a slice.
        case sequence(Int), share
        /// The tablet (old iPad, phone…) as remote, through the browser.
        case tablet
        /// Settings: help, text size, painted keys and order.
        case settings
        /// HEADPHONES: the two outputs and what goes to each.
        case outputs
        /// SAMPLE: the microphone into a cell.
        case sample
        /// “Mac + iPad”: whom the Launch Control controls, and TOGETHER.
        case link

        enum ListKind: Hashable { case kit, lesson, travelFrom, travelTo, decks }
        enum Kind: Hashable { case fx, tonic, quantum, session, select, clipPick, slot, list, link, sequence, share, tablet, settings, outputs, sample }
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
            case .sample: return .sample
            }
        }

        /// The control it hangs from (`.lgAnchor`).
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
            case .sample: return "sample"
            }
        }

        /// Comes up on top, with the rest dimmed (not SELECT: that is the usual bar).
        var overlays: Bool { self != .select }
        /// The clip keys stay painted (and work: they mark or choose the clip).
        var usesGrid: Bool { self == .select || self == .clipPick }
        /// Below the control (or above, if it is on the mixer or at the bottom of the window).
        var above: Bool {
            switch self {
            case .fx: return true
            default: return false
            }
        }
    }

    /// 4×8 block, with the same columns as the grid.
    static let block: [[UInt16]] = [
        [18, 19, 20, 21, 23, 22, 26, 28],   // 1 2 3 4 5 6 7 8
        [12, 13, 14, 15, 17, 16, 32, 34],   // Q W E R T Y U I
        [0, 1, 2, 3, 5, 4, 38, 40],         // A S D F G H J K
        [6, 7, 8, 9, 11, 45, 46, 43],       // Z X C V B N M ,
    ]
    /// The column after: scenes and master (9 O L .).
    static let ninth: [UInt16] = [25, 31, 37, 47]
    /// The whole number row: 1 2 3 4 5 6 7 8 9 0 ' ¡ (the 12 notes in the key panel).
    static let numberRow: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]
    /// The row below: Q W E R T Y U I O P ` + (the 12 scales in the key panel).
    static let scaleRow: [UInt16] = [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30]
    static let escape: UInt16 = 53
    /// The other single keys.
    static let single: [UInt16: Action] = [
        36: .play, 76: .play, 49: .stopAll,
        123: .page(-1), 124: .page(1),
        30: .bpm(1), 44: .bpm(-1),          // + −
        27: .tonic(-1), 24: .tonic(1),      // ' ¡
        42: .mode,                           // ç
        33: .quantum,                        // `
        29: .auto,                           // 0
        48: .ui("select"),                   // ⇥ SELECT with the keyboard
        125: .ui("clipMenu"),                // ↓ menu of a clip
        35: .suggest,                        // P
        41: .arm,                            // Ñ
        39: .slice,                          // ´
        50: .about,                          // <
        10: .hints,                          // º
    ]

    static let table: [Combo: Action] = {
        var t: [Combo: Action] = [:]
        func put(_ mod: Mod, _ key: UInt16, _ a: Action) {
            precondition(t[Combo(mod: mod, key: key)] == nil, "repeated key: \(mod) \(key)")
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
        put(.shift, 10, .ui("help"))        // ⇧º: help bubbles
        put(.shift, 35, .ui("voice"))       // ⇧P: voice commands
        put(.option, 35, .ui("share"))      // ⌥P: share what has just played
        put(.option, 36, .ui("export.sounding")) // ⌥⏎: to Ableton, only what is playing
        put(.control, 47, .ui("auto.slower"))    // ⌃.
        put(.control, 25, .ui("auto.explore"))   // ⌃9
        for t in 0..<8 { put(.control, block[0][t], .ui("seq.open.\(t)")) }
        // Song parts: ⌥0 ⌥' ⌥¡ ⌥` ⌥+ ⌥Ñ (what is left to the right of the block).
        for (i, key) in ([29, 27, 24, 33, 30, 41] as [UInt16]).enumerated() { put(.option, key, .ui("song.\(i)")) }
        put(.shift, 123, .ui("deck.a"))
        put(.shift, 124, .ui("deck.b"))
        put(.shift, 27, .ui("deck.c"))      // ⇧' ⇧¡ decks C and D; ⌥ç ⌥´ background or in the net; ⇧ç ⇧´ another rhythm
        put(.shift, 24, .ui("deck.d"))
        put(.option, 42, .ui("net.role.c"))
        put(.option, 39, .ui("net.role.d"))
        put(.shift, 42, .ui("net.rhythm.c"))
        put(.shift, 39, .ui("net.rhythm.d"))
        put(.shift, 29, .ui("var.all"))     // ⇧0: real or clone, the whole song
        put(.control, 29, .ui("bars.next")) // filters: ⌃0 bars, ⌃' intensity, ⌃¡ part, ⌃⌫ none
        put(.control, 27, .ui("level.next"))
        put(.control, 24, .ui("part.next"))
        put(.control, 51, .ui("filter.clear"))
        put(.shift, 50, .ui("tablet"))      // ⇧<: the tablet as remote
        put(.option, 50, .ui("settings"))   // ⌥<: settings (also ⌘,)
        put(.control, 41, .ui("outputs"))   // ⌃Ñ: headphones
        put(.control, 35, .ui("sample"))    // ⌃P: the microphone into a cell
        put(.shift, 125, .ui("deck.menu"))
        put(.shift, 126, .ui("deck.key"))
        put(.shift, 36, .ui("xfa.on"))      // ⇧⏎ auto crossfader; ⇧− the style; ⇧+ the bars
        put(.shift, 44, .ui("xfa.mode"))
        put(.shift, 30, .ui("xfa.bars"))
        put(.option, 123, .ui("xf.left"))
        put(.option, 124, .ui("xf.right"))
        put(.option, 125, .ui("xf.center"))
        put(.option, 126, .ui("xf.curve"))
        for (key, a) in single { put(.none, key, a) }
        return t
    }()

    /// The keys of each panel (they override those in `table` while it is open).
    static let panelTables: [Panel.Kind: [Combo: Action]] = {
        func table(_ pairs: [(UInt16, Action)]) -> [Combo: Action] {
            var t: [Combo: Action] = [Combo(mod: .none, key: escape): .closePanel]
            for (key, a) in pairs {
                precondition(t[Combo(mod: .none, key: key)] == nil, "repeated key in a panel: \(key)")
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
                precondition(m[Combo(mod: mod, key: key)] == nil, "repeated key in a panel: \(mod) \(key)")
                m[Combo(mod: mod, key: key)] = .ui(id)
            }
            t[kind] = m
        }
        return t
    }()

    /// The keys of each page other than CLIPS: they override those in `table` on that page.
    static let pageTables: [AppModel.Page: [Combo: Action]] = {
        var out: [AppModel.Page: [Combo: Action]] = [:]
        for (page, pairs) in uiPageTables {
            var m: [Combo: Action] = [:]
            for (mod, key, id) in pairs {
                precondition(m[Combo(mod: mod, key: key)] == nil, "repeated key in \(page): \(mod) \(key)")
                m[Combo(mod: mod, key: key)] = .ui(id)
            }
            out[page] = m
        }
        return out
    }()

    /// LANDSCAPES with “Generate” in view: its own instead of the page's.
    static let generateTable: [Combo: Action] = {
        var m: [Combo: Action] = [:]
        for (mod, key, id) in uiGenerateKeys {
            precondition(m[Combo(mod: mod, key: key)] == nil, "repeated key in Generate: \(mod) \(key)")
            m[Combo(mod: mod, key: key)] = .ui(id)
        }
        return m
    }()

    /// LANDSCAPES with “Arrange” in view.
    static let arrangeTable: [Combo: Action] = {
        var m: [Combo: Action] = [:]
        for (mod, key, id) in uiArrangeKeys {
            precondition(m[Combo(mod: mod, key: key)] == nil, "repeated key in Arrange: \(mod) \(key)")
            m[Combo(mod: mod, key: key)] = .ui(id)
        }
        return m
    }()

    /// The actions inside the panels (outer ones dim if a panel takes their key).
    static let panelActions: Set<Action> = Set(panelTables.values.flatMap { $0.values })

    static let comboOf: [Action: Combo] = {
        var r: [Action: Combo] = [:]
        // If an action has two keys (⏎ and the numpad ⏎), the main one is painted.
        for (c, a) in table where r[a] == nil || c.key == 36 { r[a] = c }
        for t in pageTables.values { for (c, a) in t where r[a] == nil || c.key == 36 { r[a] = c } }
        for (c, a) in generateTable where r[a] == nil { r[a] = c }
        for (c, a) in arrangeTable where r[a] == nil { r[a] = c }
        for t in panelTables.values { for (c, a) in t where r[a] == nil || c.key == 36 { r[a] = c } }
        return r
    }()

    // MARK: Screen state

    /// Letters on top of each control (º shows or hides them). Remembered.
    @Published var showHints = UserDefaults.standard.object(forKey: "keyHints") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showHints, forKey: "keyHints")
            LGKeys.shared.show = showHints
        }
    }
    /// The open panel (by its key or by click): its keys rule. One at a time.
    @Published var panel: Panel? {
        didSet { if panel != oldValue { LGKeys.shared.changed() } }
    }
    /// In the lists (kits, lessons, JOURNEY): the marked one.
    @Published var listCursor = 0
    /// Sequence panel: the steps being typed and the bars of each.
    @Published var seqDraft: [Int] = []
    @Published var seqBars = 0
    /// “Rename track…” from a clip's menu: the track whose name is being edited.
    @Published var renaming: Int?
    /// Held keys (CUT, the SCRATCH record, the crossfader, VARY): releasing them releases.
    private var held: [UInt16: String] = [:]

    init() {
        // The views shared with the iPad ask here for their key.
        LGKeys.shared.label = { [weak self] id in self?.label(.ui(id)) }
        LGKeys.shared.hidden = { [weak self] id in self?.coveredByPanel(.ui(id)) ?? false }
        LGKeys.shared.show = showHints
    }
    /// The open effects panel (⌥Z…, or click on FX).
    var fxTrack: Int? {
        if case .fx(let t) = panel { return t }
        return nil
    }
    /// In the session panel: the marked saved one (↑ ↓, ⏎ opens it).
    @Published var sessionCursor = 0
    /// The ⓘ opened with the keyboard (<).
    @Published var aboutOpen = false
    /// The last key pressed: its letter lights up for a moment.
    @Published private(set) var lit: Action?
    private var litWork: DispatchWorkItem?

    // MARK: Letters

    private var labelCache: [UInt16: String] = [:]

    /// “Q”, “⇧Q”, “⌥1”, “⌃Ñ”, “⏎”…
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
        case 49: return "space"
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

    /// The letter of that key in the current keyboard layout.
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

    /// Spanish ISO keyboard (if the layout can't be read).
    static let spanish: [UInt16: String] = [
        18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0", 27: "'", 24: "¡",
        12: "Q", 13: "W", 14: "E", 15: "R", 17: "T", 16: "Y", 32: "U", 34: "I", 31: "O", 35: "P", 33: "`", 30: "+",
        0: "A", 1: "S", 2: "D", 3: "F", 5: "G", 4: "H", 38: "J", 40: "K", 37: "L", 41: "Ñ", 39: "´", 42: "Ç",
        6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 45: "N", 46: "M", 43: ",", 47: ".", 44: "-", 10: "º", 50: "<",
    ]

    // MARK: Pressing

    /// What a key does. true if it was ours (and doesn't go on to the window).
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
        // The effects one goes with the mixer (another page).
        if case .fx = panel, model.page != .clips { panel = nil }
        if let p = panel, let action = Self.panelTables[p.kind]?[combo] {
            return press(action, event: event, model: model)
        }
        // The page's own (PADS, SCRATCH, LANDSCAPES) overrides that of CLIPS.
        let page = model.page == .scapes && model.generateUI.arrange ? Self.arrangeTable : model.page == .scapes && model.generateUI.on ? Self.generateTable : Self.pageTables[model.page]
        if let action = page?[combo], isOnScreen(action, model: model) {
            return press(action, event: event, model: model)
        }
        guard let action = Self.table[combo] else { return false }
        // With a panel open, the block doesn't launch clips (letters dim): nothing, not even a beep.
        if panel != nil, action.isGrid { return true }
        guard isOnScreen(action, model: model) else { return false }
        return press(action, event: event, model: model)
    }

    private func press(_ action: Action, event: NSEvent, model: AppModel) -> Bool {
        if case .ui(let id) = action, Self.holds.contains(id) {
            // Held: the first press grabs; repeats only if the control wants them.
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

    /// With a panel open, an outer control's letter dims if that key now belongs to the
    /// panel (or if it is in the clip block).
    func coveredByPanel(_ action: Action) -> Bool {
        guard let p = panel else { return false }
        if action.isGrid { return !p.usesGrid }
        guard !Self.panelActions.contains(action), let c = Self.comboOf[action] else { return false }
        return Self.panelTables[p.kind]?[c] != nil
    }

    /// Open (or close, if already open) a panel. The session one starts by marking the open session.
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

    /// Only what is visible does anything: grid, mixer and AUTO are in CLIPS; the top bar, always.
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

    /// Close the panel and then do what opens a dialog (open, save as…), without it on top.
    func closeThen(_ work: @escaping () -> Void) {
        panel = nil
        DispatchQueue.main.async(execute: work)
    }

    /// The effects in the order of the Launch Control with Shift: none and then the catalog.
    static let effectCycle: [EffectKind] = [.none] + EffectKind.selectable

    static let quanta: [Double] = [0, 1, 2, 4, 8]
    static let pages: [AppModel.Page] = [.clips, .pads, .scratch, .scapes, .library, .news, .wiring, .manual]

    func perform(_ action: Action, model: AppModel) {
        let session = model.session
        let grid = model.visibleSession
        trace("ui", "key", ["action": "\(action)"])
        switch action {
        case .clip(let t, let s):
            let id = SlotID(track: t, scene: s)
            guard grid.slot(id).status == .ready else { return }
            // With ARM on, like the click: arms the clip instead of launching it.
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
        // With two decks, for both.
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
            // In steps of 5 (0 to 100 in 20 presses; held, it repeats).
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
        case .sessionSave: closeThen { model.saveVisible() }
        case .sessionSaveAs: closeThen { model.saveVisibleAs() }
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

// MARK: - On-screen letters

/// A control's key, painted on top or beside it. Lights up green when pressed.
/// Its own view that observes the map: cells (Equatable) aren't redrawn because of this.
struct KeyHint: View {
    @ObservedObject private var map = KeyboardMap.shared
    let action: KeyboardMap.Action
    /// For “−” / “+” next to the letter (volume, stars).
    var suffix = ""
    /// The one for showing or hiding the letters is always visible.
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

/// The menu ones (⌘…): fixed, only painted.
struct MenuKeyHint: View {
    @ObservedObject private var map = KeyboardMap.shared
    let text: String

    var body: some View {
        if map.showHints { KeyCap(text: text) }
    }
}

extension View {
    /// A top bar control with its keys in their own row below: they cover nothing and,
    /// with shortcuts hidden, the row disappears.
    func keyHintBelow(_ action: KeyboardMap.Action) -> some View { keyHintsBelow([action]) }

    func keyHintsBelow(_ actions: [KeyboardMap.Action]) -> some View {
        barItem { ForEach(actions, id: \.self) { KeyHint($0) } }
    }

    func barItem<H: View>(@ViewBuilder hints: () -> H) -> some View {
        BarItem(content: self, hints: hints())
    }

    /// A control or text in the bar without a key: at the same height as the others.
    func barRow() -> some View { frame(height: barHeight) }

    /// The control's key in a corner, without moving it.
    func keyHint(_ action: KeyboardMap.Action, _ alignment: Alignment = .bottomTrailing, suffix: String = "") -> some View {
        overlay(alignment: alignment) { KeyHint(action, suffix: suffix).padding(2) }
    }
}

/// Height of all the controls in the top bar.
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

/// The top bar buttons, all the same height and with the same background.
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

/// “Shortcuts”: shows or hides at once the keys painted across the window (also with º).
struct KeyHintsToggle: View {
    @ObservedObject private var map = KeyboardMap.shared

    var body: some View {
        Button { map.showHints.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: map.showHints ? "keyboard.fill" : "keyboard").font(.lg(size: 11))
                Text("Shortcuts").font(.lg(size: 11, weight: .semibold))
                KeyHint(.hints, always: true)
            }
        }
        .buttonStyle(BarButtonStyle(on: map.showHints))
        .barRow()
        .lgHelp(map.showHints ? "Hide the keyboard shortcuts across the whole window (º)" : "Show the keyboard shortcuts across the whole window (º)")
    }
}

/// “Help”: turns on or off the bubbles that appear when the mouse rests (also with ⇧º).
struct HelpToggle: View {
    @ObservedObject private var help = HoverHelp.shared

    var body: some View {
        Button { help.on.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: help.on ? "questionmark.circle.fill" : "questionmark.circle").font(.lg(size: 11))
                Text(help.on ? "Help: on" : "Help: off").font(.lg(size: 11, weight: .semibold))
                KeyHint(.ui("help"))
            }
        }
        .buttonStyle(BarButtonStyle(on: help.on))
        .barRow()
        .lgHelp("Help is on: keep the mouse still for \(Int(help.delay)) seconds over anything and a bubble like this one comes out. Click: turn it off. Change the seconds in Settings (⌥<).")
    }
}
