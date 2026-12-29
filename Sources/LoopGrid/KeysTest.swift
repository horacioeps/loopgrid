import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote

/// `keys-test [SESION.json]`: the Mac keyboard (`KeyboardMap`). That each control has one
/// key and only one, that the painted letter is that of the Spanish keyboard, and real presses
/// (NSEvent) on a window not shown: mute, solo, volume, BPM, key, page, FX, ARM, launch…
/// and the panels (effects with knobs, key, quantize, session), which keep the keyboard.
enum KeysTest {
    static func run(_ rest: [String]) -> Int32 {
        var results: [(String, Bool, String)] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            results.append((name, ok, detail))
            print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  · \(detail)")")
        }
        typealias A = KeyboardMap.Action
        let map = KeyboardMap.shared

        // 1. The table: everything visible has a key, none repeated.
        var wanted: [A] = []
        for t in 0..<8 {
            for s in 0..<8 { wanted.append(.clip(track: t, scene: s)) }
            wanted += [.scene(t), .stopTrack(t), .mute(t), .solo(t), .fx(t), .volume(track: t, up: true), .volume(track: t, up: false)]
        }
        wanted += [.volume(track: 8, up: true), .volume(track: 8, up: false), .play, .stopAll, .page(-1), .page(1), .bpm(1), .bpm(-1),
                   .tonic(1), .tonic(-1), .mode, .quantum, .auto, .autoNudge(-1), .autoNudge(1), .autoHold, .autoChange,
                   .autoDrop, .autoBreak, .autoStar(-1), .autoStar(1), .suggest, .arm, .slice, .about, .hints,
                   .card(0), .card(1), .card(2), .moreCards]
        // The panels: each with its keys (they may repeat outer ones: they rule while it is open).
        var inPanels: [KeyboardMap.Panel.Kind: [A]] = [.fx: [.closePanel], .tonic: [.closePanel], .quantum: [.closePanel], .session: [.closePanel]]
        for slot in 0..<3 {
            inPanels[.fx]! += [.fxPower(slot), .fxAmount(slot: slot, up: false), .fxAmount(slot: slot, up: true),
                               .fxKind(slot: slot, step: -1), .fxKind(slot: slot, step: 1), .fxNone(slot)]
        }
        inPanels[.tonic]! += (0..<12).map { A.pickTonic($0) }
        inPanels[.quantum]! += KeyboardMap.quanta.indices.map { A.pickQuantum($0) }
        inPanels[.session]! += [.sessionNew, .sessionOpen, .sessionSave, .sessionSaveAs, .sessionSort, .sessionAutoSort,
                                .sessionFolder, .sessionExport, .sessionMove(-1), .sessionMove(1), .sessionPick]
        let missing = (wanted + inPanels.values.flatMap { $0 }).filter { map.label($0) == nil }
        let panelCount = inPanels.values.map(\.count).reduce(0, +)
        check("each control has a key", missing.isEmpty,
              missing.isEmpty ? "\(wanted.count) controls in the window and \(panelCount) in the panels" : "missing \(missing)")
        let labels = wanted.compactMap { map.label($0) }
        check("no repeated letter", Set(labels).count == labels.count, "\(Set(labels).count) different")
        let repeatedInPanel = inPanels.compactMap { kind, actions -> String? in
            let l = actions.compactMap { map.label($0) }
            return Set(l).count == l.count ? nil : "\(kind)"
        }
        check("no repeated letter within each panel", repeatedInPanel.isEmpty, repeatedInPanel.joined(separator: ", "))
        // The most used, with a single key: clips and scenes 1-4 and the top bar.
        let singles = wanted.filter { KeyboardMap.comboOf[$0]?.mod == KeyboardMap.Mod.none }.count
        var frequent: [A] = [.play, .stopAll, .page(-1), .page(1), .bpm(1), .bpm(-1), .auto, .suggest, .arm, .hints]
        for t in 0..<8 { for s in 0..<4 { frequent.append(.clip(track: t, scene: s)) } }
        for s in 0..<4 { frequent.append(.scene(s)) }
        let notSingle = frequent.filter { KeyboardMap.comboOf[$0]?.mod != KeyboardMap.Mod.none }
        check("the most used, with a single key", notSingle.isEmpty,
              notSingle.isEmpty ? "\(singles) single keys and \(wanted.count - singles) combinations" : "\(notSingle)")

        // 2. What is painted (Spanish keyboard).
        let expect: [(A, String)] = [
            (.clip(track: 0, scene: 0), "1"), (.clip(track: 7, scene: 0), "8"), (.clip(track: 0, scene: 1), "Q"),
            (.clip(track: 7, scene: 3), ","), (.clip(track: 4, scene: 2), "G"), (.clip(track: 0, scene: 4), "⇧1"),
            (.clip(track: 7, scene: 7), "⇧,"), (.scene(0), "9"), (.scene(1), "O"), (.scene(3), "."), (.scene(7), "⇧."),
            (.stopTrack(0), "⌥1"), (.mute(0), "⌥Q"), (.solo(7), "⌥K"), (.fx(2), "⌥C"),
            (.volume(track: 0, up: true), "⌃Q"), (.volume(track: 0, up: false), "⌃A"), (.volume(track: 8, up: true), "⌃O"),
            (.autoNudge(-1), "⌃Z"), (.autoBreak, "⌃N"), (.autoStar(1), "⌃,"),
            (.play, "⏎"), (.stopAll, "space"), (.page(1), "→"), (.bpm(1), "+"), (.bpm(-1), "-"), (.tonic(1), "¡"),
            (.tonic(-1), "'"), (.mode, "Ç"), (.quantum, "`"), (.auto, "0"), (.suggest, "P"), (.arm, "Ñ"), (.slice, "´"),
            (.about, "<"), (.hints, "º"), (.card(0), "⌥9"), (.card(2), "⌥L"), (.moreCards, "⌥."),
            (.fxPower(0), "1"), (.fxAmount(slot: 0, up: false), "2"), (.fxAmount(slot: 0, up: true), "3"),
            (.fxKind(slot: 0, step: -1), "4"), (.fxKind(slot: 0, step: 1), "5"), (.fxNone(0), "6"),
            (.fxPower(1), "Q"), (.fxAmount(slot: 1, up: true), "E"), (.fxKind(slot: 2, step: 1), "G"), (.fxNone(2), "H"),
            (.pickTonic(0), "1"), (.pickTonic(9), "0"), (.pickTonic(10), "'"), (.pickTonic(11), "¡"), (.pickQuantum(4), "5"),
            (.sessionNew, "N"), (.sessionOpen, "A"), (.sessionSave, "G"), (.sessionSaveAs, "C"), (.sessionSort, "D"),
            (.sessionAutoSort, "S"), (.sessionFolder, "F"), (.sessionExport, "E"),
            (.sessionMove(-1), "↑"), (.sessionMove(1), "↓"), (.sessionPick, "⏎"), (.closePanel, "esc"),
        ]
        let wrong = expect.filter { map.label($0.0) != $0.1 }.map { "\($0.0): \(map.label($0.0) ?? "nothing") (expected \($0.1))" }
        check("Spanish keyboard letters", wrong.isEmpty, wrong.joined(separator: "; "))

        // 3. Really press.
        let sessionPath = CLI.positional(rest).first ?? (NSHomeDirectory() + "/Music/LoopGrid/Sesiones/night-drive (v2).json")
        // The test's LANDSCAPES neither read nor overwrite the real ones.
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-keys-test-\(CLI.stamp())")
        let scapeDefaults = ["scapesMode", "scapesMorph", "padsRain"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (k, v) in scapeDefaults { UserDefaults.standard.set(v, forKey: k) } }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let model = AppModel(options: LaunchOptions(["--open", sessionPath, "--silent", "--offscreen"]))
        let end = Date().addingTimeInterval(120)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } while model.session.isBusy && Date() < end
        let session = model.session
        let ready = (0..<8).flatMap { t in (0..<8).map { SlotID(track: t, scene: $0) } }.filter { session.slot($0).status == .ready }.count
        check("session loaded", ready > 0, "\(ready) clips ready in \(URL(fileURLWithPath: sessionPath).lastPathComponent)")

        let hintsBefore = map.showHints
        let suggestBefore = UserDefaults.standard.bool(forKey: "suggestPanel")
        @discardableResult
        func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags = [], repeat isRepeat: Bool = false, up: Bool = false) -> Bool {
            guard let e = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat,
                                           keyCode: key) else { return false }
            return model.handleKey(e)
        }
        func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

        press(12, .option); let m1 = session.mix[0].mute; press(12, .option)
        check("⌥Q: mute track 1", m1 && !session.mix[0].mute)
        press(40, .option); let s1 = session.mix[7].solo; press(40, .option)
        check("⌥K: solo track 8", s1 && !session.mix[7].solo)
        let v0 = session.mix[2].volumeDb
        press(14, .control); let v1 = session.mix[2].volumeDb; press(2, .control)
        check("⌃E / ⌃D: volume of track 3 ±3 dB", abs(v1 - v0 - 3) < 0.01 && abs(session.mix[2].volumeDb - v0) < 0.01,
              String(format: "%.1f → %.1f → %.1f", v0, v1, session.mix[2].volumeDb))
        let mv0 = session.masterDb
        press(31, .control); let mv1 = session.masterDb; press(37, .control)
        check("⌃O / ⌃L: master ±3 dB", abs(mv1 - mv0 - 3) < 0.01 && abs(session.masterDb - mv0) < 0.01)
        let b0 = session.bpm
        press(30); let b1 = session.bpm; press(30, repeat: true); let b2 = session.bpm; press(44); press(44)
        check("+ / −: BPM, and holding + repeats", b1 == b0.rounded(.down) + 1 && b2 == b1 + 1 && session.bpm == b0.rounded(.down),
              "\(b0) → \(b1) → \(b2) → \(session.bpm)")
        let k0 = session.key
        press(24); let k1 = session.key; press(27)
        check("¡ / ': key a semitone up and down", k1.tonic == (k0.tonic + 1) % 12 && session.key == k0)
        press(42); let mode1 = session.key.mode; press(42)
        check("ç: major / minor", mode1 != k0.mode && session.key == k0)
        let q0 = session.quantum
        for _ in KeyboardMap.quanta { press(33) }
        check("`: quantize goes around", session.quantum == q0, "\(q0)")
        press(124); let p1 = model.page
        let q5 = session.queuedSlot[4], p5 = session.playingSlot[4]
        let tOnPads = press(17, .shift)   // ⇧T: in PADS it launches nothing (the grid isn't visible)
        press(123)
        check("→ / ←: next and previous page", p1 == .pads && model.page == .clips)
        check("in PADS, the block does not launch clips", !tOnPads && session.queuedSlot[4] == q5 && session.playingSlot[4] == p5)
        press(8, .option); let fx1 = map.fxTrack; press(8, .option)
        check("⌥C: effects of track 3", fx1 == 2 && map.fxTrack == nil)

        // The effects panel, with the keyboard: row 1 = slot 1, Q = slot 2, A = slot 3.
        let fxBefore = session.effects[2]
        session.setEffect(2, slot: 0, kind: .delay)
        session.setEffectOn(2, slot: 0, on: true)
        session.setEffectAmount(2, slot: 0, amount: 0.5)
        session.setEffectAmount(2, slot: 1, amount: 0.3)
        press(8, .option)
        check("⌥C opens the effects panel of track 3", map.panel == .fx(2))
        check("with the panel open, the grid letters go dark and the ones outside do not",
              map.coveredByPanel(.clip(track: 0, scene: 0)) && map.coveredByPanel(.scene(0)) && !map.coveredByPanel(.mute(0))
              && !map.coveredByPanel(.stopAll))
        press(18); let off = session.effects[2][0].on; press(18)
        check("1: turns the effect in slot 1 off and on", !off && session.effects[2][0].on)
        press(20); let a1 = session.effects[2][0].amount; press(20, repeat: true); let a2 = session.effects[2][0].amount
        press(19); press(19)
        check("3 / 2: the knob of slot 1 goes up and down in steps of 5 (held, it keeps going)",
              abs(a1 - 0.55) < 1e-9 && abs(a2 - 0.6) < 1e-9 && abs(session.effects[2][0].amount - 0.5) < 1e-9,
              "0.5 → \(a1) → \(a2) → \(session.effects[2][0].amount)")
        press(13); let w1 = session.effects[2][1].amount
        check("W: the knob of slot 2 goes down", abs(w1 - 0.25) < 1e-9, "0.3 → \(w1)")
        for _ in 0..<30 { press(20, repeat: true) }
        check("the knob does not go past 100", session.effects[2][0].amount == 1)
        session.setEffectAmount(2, slot: 0, amount: 0.5)
        let cycle = KeyboardMap.effectCycle
        let iDelay = cycle.firstIndex(of: .delay)!
        press(23); let next1 = session.effects[2][0].kind; press(21)
        check("5 / 4: next and previous effect in slot 1", next1 == cycle[iDelay + 1] && session.effects[2][0].kind == .delay,
              "\(EffectKind.delay.title) → \(next1.title) → \(session.effects[2][0].kind.title)")
        press(22)
        check("6: removes the effect from slot 1", session.effects[2][0].kind == .none)
        press(21)
        check("4 from “—” goes around to the last one", session.effects[2][0].kind == cycle.last)
        let q7 = session.queuedSlot[6], p7 = session.playingSlot[6]
        check("with the panel open, 7 does not launch the clip of track 7",
              press(26) && session.queuedSlot[6] == q7 && session.playingSlot[6] == p7 && map.panel == .fx(2))
        press(12, .option); let muted = session.mix[0].mute; press(12, .option)
        check("with the panel open, ⌥Q (mute) still works", muted && !session.mix[0].mute)
        press(7, .option)
        check("⌥X switches the panel to track 2", map.panel == .fx(1))
        press(KeyboardMap.escape)
        check("esc closes the panel", map.panel == nil)
        map.toggle(.fx(0))
        model.page = .pads
        check("the effects panel closes when leaving CLIPS", map.panel == nil)
        model.page = .clips
        for (slot, fx) in fxBefore.enumerated() {
            session.setEffect(2, slot: slot, kind: fx.kind)
            session.setEffectAmount(2, slot: slot, amount: fx.amount)
            session.setEffectOn(2, slot: slot, on: fx.on)
        }
        check("effects of track 3 as they were", session.effects[2] == fxBefore)

        // Key, quantize and session: also panels with keys.
        let keyBefore = session.key
        map.toggle(.tonic)
        let tonicCovered = map.coveredByPanel(.tonic(1)) && map.coveredByPanel(.tonic(-1))
        press(21)
        check("key panel: 4 picks D♯ and it closes", session.key.tonic == 3 && session.key.mode == keyBefore.mode && map.panel == nil)
        check("with the key panel, the letters ' ¡ outside go dark (now they are notes)", tonicCovered)
        session.setKey(keyBefore)
        model.page = .pads
        map.toggle(.tonic)
        press(18)
        check("in PADS, with the key panel open, 1 is C and not a pad", session.key.tonic == 0 && map.panel == nil)
        session.setKey(keyBefore)
        model.page = .clips
        let quantumBefore = session.quantum
        map.toggle(.quantum)
        press(18)
        check("quantize panel: 1 = none, and it closes", session.quantum == 0 && map.panel == nil)
        session.setQuantum(quantumBefore)
        map.toggle(.session, model: model)
        let saved = model.savedSessions
        let start = map.sessionCursor
        check("session panel: starts on the open session",
              saved.indices.contains(start) && saved[start] == model.currentURL, "\(start) of \(saved.count)")
        press(125); let down = map.sessionCursor; press(126, repeat: true)
        check("↓ / ↑ move the mark through the saved ones (held, it keeps going)",
              (down == min(start + 1, saved.count - 1)) && map.sessionCursor == max(0, down - 1))
        let autoSortBefore = session.autoSort
        press(1); let autoSort1 = session.autoSort; press(1)
        check("S: always sort by density, and the panel stays open",
              autoSort1 != autoSortBefore && session.autoSort == autoSortBefore && map.panel == .session)
        press(KeyboardMap.escape)
        check("esc closes the session panel", map.panel == nil)

        // “What next?”: with the strip closed, its keys do nothing.
        UserDefaults.standard.set(false, forKey: "suggestPanel")
        check("⌥9 (card 1) with “What next?” closed does nothing", !press(25, .option))
        press(41); let arm1 = model.player.armMode; press(41)
        check("Ñ: ARM", arm1 && !model.player.armMode)
        press(10); let h1 = map.showHints; press(10)
        check("º: shows or hides the keys", h1 != hintsBefore && map.showHints == hintsBefore)
        press(35); let sg1 = UserDefaults.standard.bool(forKey: "suggestPanel"); press(35)
        check("P: What next?", sg1 != suggestBefore && UserDefaults.standard.bool(forKey: "suggestPanel") == suggestBefore)
        press(50); let ab1 = map.aboutOpen; press(50)
        check("<: ⓘ", ab1 && !map.aboutOpen)
        check("⌘ and the double combinations are not ours", !press(12, .command) && !press(12, [.shift, .option]))
        check("⌃Z (AUTO −) without AUTO on does nothing", !press(6, .control))
        check("´ (SLICE) without an armed clip does nothing", !press(39))

        // Launch: Q = track 1, scene 2; then 9 = scene 1, and space stops all.
        let target = SlotID(track: 0, scene: 1)
        if session.slot(target).status == .ready {
            check("a repeated key does not relaunch", press(12, repeat: true) && session.playingSlot[0] != 1 && session.queuedSlot[0] != 1)
            press(12)
            var launched = false
            for _ in 0..<40 where !launched { pump(0.05); launched = session.playingSlot[0] == 1 || session.queuedSlot[0] == 1 }
            check("Q: launches the clip of track 1, scene 2", launched, "playing \(String(describing: session.playingSlot[0])), queued \(String(describing: session.queuedSlot[0]))")
            // Filter by bars: ⌃0 cycles through the lengths there are; the scene only launches passing ones.
            let lengths = session.barsCounts.keys.sorted()
            if lengths.count > 1 {
                var seen: [Int?] = []
                for _ in 0...lengths.count { press(29, .control); seen.append(session.filter.bars) }
                check("⌃0: filter by bars, one by one and back to all", seen == lengths.map(Optional.init) + [nil], "\(seen)")
                let only = lengths[1]
                session.filterWanted.bars = only
                session.launchScene(3); pump(0.2)
                for _ in 0..<120 where session.queuedSlot.contains(where: { $0 != nil }) { pump(0.05) }
                let on = (0..<SessionController.tracks).compactMap { t in session.playingSlot[t].map { SlotID(track: t, scene: $0) } }
                let want = (0..<SessionController.tracks).filter { t in (0..<SessionController.scenes).contains { session.bars(SlotID(track: t, scene: $0)) == only } }
                check("filter: the scene only launches clips of \(only) bars", !on.isEmpty && on.map(\.track) == want && on.allSatisfy { session.bars($0) == only }, "\(on.count) tracks")
                let picks = Improviser(session: session, seed: 1).allCandidates.joined()
                check("filter: AUTO only chooses among those", !picks.isEmpty && picks.allSatisfy { session.bars(SlotID(track: $0.track, scene: $0.scene)) == only }, "\(picks.count) clips")
                // The other two, and the three added together.
                let count = { session.filterPass()?.count ?? -1 }
                let bars = count()
                press(27, .control); let soft = session.filter.level, both = count()
                press(51, .control); let clear = session.filterPass() == nil
                press(27, .control); press(27, .control); press(27, .control); let loud = session.filterPass() ?? []
                let lows = (0..<SessionController.tracks).allSatisfy { t in
                    let v = { (s: Int) in session.slot(SlotID(track: t, scene: s)).variants.first?.intensity ?? session.slot(SlotID(track: t, scene: s)).analysis?.intensity }
                    let mine = loud.filter { $0.track == t }.compactMap { v($0.scene) }, rest = (0..<SessionController.scenes).filter { !loud.contains(SlotID(track: t, scene: $0)) }.compactMap(v)
                    return (mine.min() ?? 99) >= (rest.max() ?? -99)
                }
                press(27, .control)
                check("⌃': intensity filter; it adds to the one for bars and ⌃⌫ removes everything", soft == .soft && both > 0 && both < bars && clear && session.filter.isEmpty, "\(bars) → \(both) clips")
                check("loud intensity: in each column, the ones at the top of the measure", !loud.isEmpty && lows, "\(loud.count) clips")
                let parts = session.songSections
                if parts.count > 1 {
                    press(24, .control); let p = session.filter.part, pass = session.filterPass() ?? []
                    check("⌃¡: filter by part", p == parts[0] && !pass.isEmpty && pass.allSatisfy { session.part($0) == p }, "\(p ?? "") · \(pass.count) clips")
                    press(51, .control)
                }
                session.filterWanted = GridFilter()
                session.launch(SlotID(track: 0, scene: 1)); pump(0.2)
            }
            // The progress bar comes from the mixer clock: it runs, and does so at the tempo.
            let second = SlotID(track: 0, scene: 1)
            for _ in 0..<80 where session.playingSlot[0] != 1 { pump(0.05) }
            pump(0.3)
            if let a = session.clock(second), let n = session.lengthBeats(second) {
                let was = session.live.beat
                pump(0.6)
                let moved = (session.clock(second)?.fraction ?? 0) - a.fraction, ran = (session.live.beat - was) / n
                let off = (moved - ran).remainder(dividingBy: 1)
                check("progress: the bar runs with the music", ran > 0 && abs(off) < 1e-6, String(format: "%.3f of a lap in %.2f beats", moved, ran * n))
                let text = ClipCountText.count(session, second) ?? ""
                check("progress: the text says beat, what is left and lap", text.contains("/\(a.total)") && text.contains("left") && text.contains("lap"), text)
            } else { check("progress: the bar runs with the music", false, "no clock") }
            press(25)
            var scene = false
            for _ in 0..<40 where !scene { pump(0.05); scene = session.playingSlot[0] == 0 || session.queuedSlot[0] == 0 }
            check("9: launches scene 1", scene)
            press(49)
            var stopped = false
            for _ in 0..<80 where !stopped { pump(0.05); stopped = (0..<8).allSatisfy { session.playingSlot[$0] == nil || session.playingSlot[$0] == -1 } }
            check("space: stops everything", stopped, "\(session.playingSlot)")
        } else {
            check("Q: launches a clip", false, "cell 1·2 of the session is empty")
        }
        // The letters of each page and of the new panels: none repeated within each place.
        for (page, table) in KeyboardMap.pageTables {
            let ids = Set(table.values)
            let l = ids.compactMap { map.label($0) }
            check("\(page): each control with its letter, no repeats", l.count == ids.count && Set(l).count == l.count, "\(ids.count) controles")
        }

        // PADS: the knobs around the pads (with a kit loaded, as on opening the page).
        model.page = .pads
        session.drums.ensureKit()
        for _ in 0..<200 where session.drums.loading { pump(0.05) }
        func drums() -> RemoteDrums { RemoteAdapter.drums(session) }
        let pads0 = drums()
        press(16); let metro = drums().metronome; press(16)
        check("PADS · Y: metronome", metro != pads0.metronome && drums().metronome == pads0.metronome)
        press(31); let sw1 = drums().swing; press(34)
        check("PADS · O / I: swing + and −", abs(sw1 - min(1, pads0.swing + 0.05)) < 1e-6 && abs(drums().swing - pads0.swing) < 1e-6,
              "\(pads0.swing) → \(sw1) → \(drums().swing)")
        press(29); let vol1 = drums().volumeDb; press(25)
        check("PADS · 0 / 9: volume of the pads", vol1 == min(6, pads0.volumeDb.rounded() + 1), "\(pads0.volumeDb) → \(vol1) → \(drums().volumeDb)")
        press(32); let qz = drums().quantize
        for _ in 1..<DrumCatalog.quantizeOptions.count { press(32) }
        check("PADS · U: quantize goes around", qz != pads0.quantize && abs(drums().quantize - pads0.quantize) < 1e-6)
        press(5); let rep1 = model.player.repeatOn; press(5)
        press(37); let er1 = model.player.eraseOn; press(37)
        check("PADS · G REPEAT and L delete pad", rep1 && !model.player.repeatOn && er1 && !model.player.eraseOn)
        press(5); press(5, .shift); let lo1 = drums().holdLoop == true && !model.player.repeatOn; press(5, .shift)
        check("PADS · ⇧G LOOP, which turns off REPEAT", lo1 && drums().holdLoop == false)
        press(22); let notes = model.player.mode; press(28); let oct = model.player.octave; press(26); press(22)
        check("PADS · 6 NOTES and 8 / 7 octave", notes == .notes && oct == 1 && model.player.octave == 0 && model.player.mode == .kit)
        press(6); let padDown = model.player.down.contains(0); press(6, up: true)
        check("PADS · Z still plays pad 1", padDown && !model.player.down.contains(0))
        LGKeys.shared.stepCursor = nil
        press(124, .option); let cur = LGKeys.shared.stepCursor
        let stepsBefore = drums().steps
        if let c = cur {
            press(36, .option); let toggled = drums().steps != stepsBefore; press(36, .option)
            check("PADS · ⌥→ marks a cell and ⌥⏎ adds and removes the note", toggled && drums().steps == stepsBefore, "cell \(c)")
        } else {
            check("PADS · ⌥→ marks a cell", false, "no rows in the pattern")
        }
        LGKeys.shared.stepCursor = nil
        press(23)
        let kitPanel = map.panel
        let kitEntries = map.listEntries(.kit, model: model)
        let kitStart = map.listCursor
        press(125)
        check("PADS · 5 opens the list of kits, on the current one, and ↓ goes down",
              kitPanel == .list(.kit) && kitEntries.indices.contains(kitStart) && kitEntries[kitStart].checked
              && (map.listCursor == kitStart + 1 || kitStart == kitEntries.count - 1))
        press(6)
        check("with the list open, Z does not play the pad", !model.player.down.contains(0))
        press(KeyboardMap.escape)
        press(11); let lessonPanel = map.panel; press(KeyboardMap.escape)
        check("PADS · B opens the lessons and esc closes them", lessonPanel == .list(.lesson) && map.panel == nil)
        model.page = .clips

        // SELECT with the keyboard.
        press(48)
        check("⇥ opens SELECT with the keyboard and the clip letters stay", map.panel == .select && !map.coveredByPanel(.clip(track: 0, scene: 1)))
        press(12); press(13, .shift)
        let marked = model.selection.contains(track: 0, scene: 1) && model.selection.contains(track: 1, scene: 5)
        check("SELECT · Q and ⇧W mark their clips (without launching them)", marked && model.selection.count == 2 && session.queuedSlot[0] != 1)
        let fx0 = model.selection.fxKinds[0]
        press(39); press(30)
        check("SELECT · ´ changes effect X and + turns its knob up", model.selection.fxKinds[0] != fx0 && abs(model.selection.fxAmounts[0] - 0.05) < 1e-9)
        press(29); let held = model.selection.held; press(29, up: true)
        check("SELECT · 0 held: VARY, and it stops on release", held && !model.selection.held)
        press(51)
        check("SELECT · ⌫ clears", model.selection.isEmpty)
        press(48)
        check("⇥ again closes SELECT", map.panel == nil)

        // Menu of a clip.
        press(125)
        let pickPanel = map.panel
        press(12)
        check("↓ and then Q: the menu of the clip of track 1, scene 2", pickPanel == .clipPick && map.panel == .slot(SlotID(track: 0, scene: 1)))
        let slot = SlotID(track: 0, scene: 1)
        let kindBefore = session.slot(slot).kindOverride, pitchBefore = session.slot(slot).autoPitch
        press(17); let kind1 = session.slot(slot).kindOverride; press(17); press(17)
        press(0); let pitch1 = session.slot(slot).autoPitch; press(0)
        check("clip menu · T type (goes around) and A automatic key",
              kind1 != kindBefore && session.slot(slot).kindOverride == kindBefore && pitch1 != pitchBefore && session.slot(slot).autoPitch == pitchBefore)
        press(45)
        check("clip menu · N renames the track", map.renaming == 0 && map.panel == nil)
        map.renaming = nil

        // Key by degrees, scale, sequences, fade, share, voice, Generate and WHAT'S NEW.
        session.setAutoSort(false)
        map.panel = .slot(slot)
        let deg0 = session.slot(slot).degree
        press(30); press(30); let deg2 = session.slot(slot).degree; press(44); let deg1 = session.slot(slot).degree; press(29)
        check("clip menu · + + − 0: up, down and back by degrees", deg2 == deg0 + 2 && deg1 == deg0 + 1 && session.slot(slot).degree == 0)
        let scale0 = session.scale
        press(14); let scale1 = session.scale
        session.setScale(scale0)
        check("clip menu · E: the next scale", scale1 != scale0)
        map.toggle(.tonic); press(14); let phrygian = session.scale; press(KeyboardMap.escape)
        session.setScale(scale0)
        check("key panel · E: Phrygian scale, and it does not change the root", phrygian == .phrygian && session.key == keyBefore)
        for _ in 0..<200 where session.isBusy { pump(0.1) }
        press(18, .control)
        check("⌃1: sequences of track 1", map.panel == .sequence(0) && map.label(.ui("seq.open.0")) == "⌃1")
        let fav0 = session.sequences.favorites[0]
        map.seqDraft = []
        press(18); press(18); press(20); press(21); press(22); press(51)
        let typed = map.draft?.label
        press(5); let savedSeq = session.sequences.favorites[0].contains { $0.label == "1-1-3-4" }
        press(5)
        check("SEQUENCE · 1 1 3 4 6 ⌫ writes it, G saves it and another G removes it", typed == "1-1-3-4" && savedSeq && session.sequences.favorites[0] == fav0, typed ?? "nothing")
        press(36); let runs = session.sequences.running[0]?.sequence.label; press(36)
        check("SEQUENCE · ⏎ plays it and ⏎ leaves it", runs == "1-1-3-4" && session.sequences.running[0] == nil)
        press(KeyboardMap.escape)
        for _ in 0..<60 where session.playingSlot[0] != 0 { pump(0.05) }
        map.panel = .slot(slot); press(9)
        let fading = session.clipMorph.state
        check("clip menu · V: fades from the one playing to that one", fading?.track == 0 && fading?.target == 1, "\(String(describing: fading?.path))")
        session.clipMorph.cancel(); pump(1.5) // that has played for more than a second
        press(35, .option)
        let have = Double(model.share.taken?.frames ?? 0) / (model.share.taken?.sampleRate ?? 1)
        press(18); let sec = model.share.seconds; press(19); press(13); let vertical = model.share.shape == .vertical; press(12)
        check("⌥P: share, with what has played already saved", map.panel == .share && sec == 15 && vertical && (model.host == nil || have > 1), String(format: "%.0f s", have))
        check("SHARE · E and R the link, C copy, O open, ⌫ take down, with their key painted",
              ["share.link.video", "share.link.audio", "share.link.copy", "share.link.open", "share.link.remove"].map { map.label(.ui($0)) ?? "" } == ["E", "R", "C", "O", "⌫"])
        press(KeyboardMap.escape)
        check("⇧P voice, ⌥P share, ⌥⏎ to Ableton, with their key painted",
              map.label(.ui("voice")) == "⇧P" && map.label(.ui("share")) == "⌥P" && map.label(.ui("export.sounding")) == "⌥⏎")
        let bpmVoice = session.bpm, muteVoice = session.mix[1].mute
        model.voice.run("más rápido"); let faster = session.bpm; session.setBpm(bpmVoice)
        model.voice.run("quita el bajo"); let off1 = session.mix[1].mute; session.setMute(1, muteVoice)
        check("voice: “más rápido” and “quita el bajo” reach the session", faster == (bpmVoice + 5).rounded() && (off1 || session.mix[1].name != "Bajo"), "\(bpmVoice) → \(faster)")
        session.auto.learning = false
        session.auto.start(); pump(0.2)
        press(47, .control); let slow = session.auto.barsPerPhrase; press(25, .control); let exploring = session.auto.exploring
        session.auto.stop()
        check("AUTO · ⌃. slower and ⌃9 try", slow == 16 && exploring)
        model.page = .news
        let triedBefore = model.news.tried, onlyBefore = model.news.onlyPending
        if onlyBefore { press(3) }
        press(125); press(125, repeat: true)
        let ticked = model.news.cursor
        press(7); let marked1 = ticked.map { model.news.tried.contains($0) != triedBefore.contains($0) } ?? false; press(7)
        press(3); let only1 = model.news.onlyPending; press(3)
        if onlyBefore { press(3) }
        check("WHAT'S NEW · ↓ ↓ marks, X ticks and unticks, F filters", marked1 && only1 && model.news.tried == triedBefore && model.news.onlyPending == onlyBefore)
        model.page = .clips
        session.stopAll()
        for _ in 0..<80 where session.playingSlot.contains(where: { $0 != nil && $0 != -1 }) { pump(0.05) }

        // SCRATCH: a clip plays, chosen by its key, zoom, CUT and the record with the keyboard.
        session.launch(SlotID(track: 0, scene: 0))
        for _ in 0..<60 where session.playingSlot[0] != 0 { pump(0.05) }
        model.page = .scratch
        var sent: [ScratchCommand] = []
        model.scratchPad.send = { if case .scratch(let c) = $0 { sent.append(c) } }
        press(18)
        check("SCRATCH · 1 picks track 1", session.scratch.armed != nil, "playing \(String(describing: session.playingSlot[0]))")
        press(13); let span = model.scratchPad.span; press(14)
        check("SCRATCH · W / E: zoom of 2 beats and of 1 bar", span == 2 && model.scratchPad.span == 4)
        press(3); let cut = model.scratchPad.cut; press(3, up: true)
        check("SCRATCH · F held: CUT", cut && !model.scratchPad.cut)
        sent = []
        press(40); pump(0.25); let touching = model.scratchPad.touching; press(40, up: true)
        let moves = sent.compactMap { c -> Double? in if case .move(_, let d, _) = c { return d } else { return nil } }
        let grabbed = sent.contains { if case .grab = $0 { return true } else { return false } }
        let released = sent.contains { if case .release = $0 { return true } else { return false } }
        check("SCRATCH · K held: the record goes forward and on release comes back", grabbed && touching && (moves.last ?? 0) > 0 && released
              && !model.scratchPad.touching, "\(moves.count) moves, last d \(moves.last ?? 0)")
        sent = []
        press(38); pump(0.2); press(38, up: true)
        let back = sent.compactMap { c -> Double? in if case .move(_, let d, _) = c { return d } else { return nil } }.last ?? 0
        check("SCRATCH · J: backward", back < 0)
        model.scratchPad.send = { _ in }
        press(KeyboardMap.escape)
        check("SCRATCH · esc goes back to CLIPS", model.page == .clips)
        session.stopAll()

        // LANDSCAPES: two real landscapes (launch scene 1, save, scene 2, save).
        let sc = session.scapes
        for scene in 0..<2 {
            session.launchScene(scene)
            for _ in 0..<80 where !(0..<8).allSatisfy({ session.slot(SlotID(track: $0, scene: scene)).status != .ready || session.playingSlot[$0] == scene }) { pump(0.05) }
            sc.captureNow()
        }
        // Back to the first one: its next ones include the second (the transition already made).
        if let firstScape = sc.scapes.first?.id, sc.launch(firstScape) {
            for _ in 0..<80 where sc.remote.current != firstScape || !sc.sounding { pump(0.05) }
        }
        let ui = model.scapesUI
        model.page = .scapes
        ui.mode = .linear
        ui.marked = nil
        press(125)
        let all = sc.remote
        check("LANDSCAPES · ↓ marks one", ui.marked != nil, "\(all.scapes.count) landscapes")
        if let m = ui.marked {
            let fav = all.scape(m)?.isFavorite ?? false
            press(1); let fav1 = sc.remote.scape(m)?.isFavorite ?? false; press(1)
            check("LANDSCAPES · S: star on the marked one", fav1 != fav && (sc.remote.scape(m)?.isFavorite ?? false) == fav)
        }
        press(9); let view1 = ui.mode; press(9); let view2 = ui.mode; press(9)
        check("LANDSCAPES · V: Linear → Net → Next up → Linear", view1 == .network && view2 == .next && ui.mode == .linear)
        ui.mode = .next
        let nx = sc.remote.center.map { sc.remote.nexts(from: $0) } ?? []
        if let first = nx.first {
            press(18)
            for _ in 0..<60 where sc.remote.current != first.scape { pump(0.05) }
            check("LANDSCAPES · 1: launches the first of Next up", sc.remote.current == first.scape)
        } else {
            check("LANDSCAPES · 1: launches the first of Next up", false, "nothing in Next up")
        }
        press(17, .shift)
        check("LANDSCAPES · ⇧T: JOURNEY panel", ui.showTravel)
        press(2); let fromPanel = map.panel; press(36)
        check("LANDSCAPES · D: list of origins and ⏎ picks one", fromPanel == .list(.travelFrom) && map.panel == nil && sc.remote.travel?.from != nil)
        press(17, .shift)
        session.stopAll()
        model.page = .clips

        session.scapes.persist = false
        model.page = .scapes
        press(0); let genOn = model.generateUI.on
        press(18); let made = session.generator.items.count, mark0 = model.generateUI.marked
        press(125); let mark1 = model.generateUI.marked
        press(8); let routes = session.generator.routes.count
        check("GENERATE · A opens, 1 combines, ↓ marks and C looks for routes", genOn && made > 0 && mark0 != nil && mark1 != mark0 && routes > 0, "\(made) landscapes, \(routes) routes")
        press(37)
        let wantedScape = session.generator.items.first { $0.id == mark1 }.map { session.scapes.scenes($0.scape) }
        func arrived() -> Bool { wantedScape.map { w in (0..<8).allSatisfy { (w[$0] < 0 ? nil : w[$0]) == session.playingSlot[$0].flatMap { $0 < 0 ? nil : $0 } } } ?? false }
        for _ in 0..<80 where !arrived() { pump(0.05) }
        check("GENERATE · L launches exactly the marked one", arrived(), "asked for \(wantedScape ?? []), mark \(mark1 ?? -1) → \(model.generateUI.marked ?? -1), playing \(session.playingSlot.map { $0 ?? -1 })")
        press(0)
        check("GENERATE · A goes back to the played ones", !model.generateUI.on)
        session.stopAll()

        // Arrange: from nothing, landscape by landscape.
        do {
            let a = session.arranger
            a.persist = false
            a.use([])
            press(0, .shift); let on = model.generateUI.arrange
            a.suggest()
            press(48); let one = a.blocks.count
            press(8); let five = a.blocks.count
            press(19); let six = a.blocks.count
            check("ARRANGE · ⇧A opens, ⇥ accepts the first, C four more and 2 the second", on && one == 1 && five == 5 && six == 6, "\(one) \(five) \(six)")
            press(38); let chosen = a.selected == a.blocks.last?.id
            let bars0 = a.blocks.last?.bars; press(4); let bars1 = a.blocks.last?.bars
            press(38, .shift); let moved = a.blocks.firstIndex { $0.id == a.selected }
            press(2); let copied = a.blocks.count
            press(51); let removed = a.blocks.count
            press(32); let undone = a.blocks.count
            check("ARRANGE · J chooses, H bars, ⇧J moves, D duplicates, ⌫ deletes and U undoes", chosen && bars0 != bars1 && moved == 4 && copied == 7 && removed == 6 && undone == 7,
                  "\(bars0 ?? 0)→\(bars1 ?? 0) at \(moved ?? -1), \(copied) \(removed) \(undone)")
            a.select(nil)
            press(5); let playing = a.playing; press(5)
            check("ARRANGE · G plays and stops following", playing && !a.playing)
            press(0)
            check("ARRANGE · A goes back", !model.generateUI.arrange)
            a.use([])
            session.stopAll()
        }
        // Library and Sample.
        model.page = .library
        let lib0 = model.library.view; press(9); let lib1 = model.library.view; press(9); press(9)
        check("LIBRARY · V changes the view", lib0 == .songs && lib1 == .map && model.library.view == .songs)
        do {
            let mic = session.mic, bars0 = mic.bars, launch0 = mic.launches
            press(35, .control); let opened = map.panel == .sample
            press(20); let four = mic.bars; press(12); let track = mic.track; press(13)
            check("SAMPLE · ⌃P opens, 3 is 4 bars, Q the column and W whether it plays", opened && four == 4 && track == 0 && mic.launches != launch0, "\(four) \(track ?? -1)")
            press(KeyboardMap.escape)
            check("SAMPLE · esc closes and nothing was recorded", map.panel == nil && mic.phase == .idle && mic.last == nil)
            mic.bars = bars0; mic.track = nil; mic.launches = launch0
        }
        model.page = .clips

        // TWO DECKS: another song on B, B's grid with the keyboard, crossfader, curve, key and mashup.
        AppModel.mashupsDir = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-keys-test-mashups-\(CLI.stamp())")
        model.refreshSessions()
        let other = model.savedSessions.first { $0 != model.currentURL && $0.lastPathComponent.hasPrefix("night") }
            ?? model.savedSessions.first { $0 != model.currentURL }
        if let urlB = other, model.loadB(urlB), let b = model.deckPair.b {
            for _ in 0..<1200 where b.isBusy { pump(0.1) }
            let readyB = (0..<8).flatMap { t in (0..<8).map { SlotID(track: t, scene: $0) } }.filter { b.slot($0).status == .ready }.count
            check("DECKS: song on B and in view", model.deck == 1 && readyB > 0, "\(urlB.lastPathComponent): \(readyB) clips ready")
            check("DECKS: B goes at A's tempo", abs(b.bpm - session.bpm) < 0.01, "\(b.bpm) / \(session.bpm)")
            press(123, .shift); let deckA = model.deck; press(124, .shift)
            check("DECKS · ⇧← / ⇧→: see deck A and deck B", deckA == 0 && model.deck == 1)
            let qA = session.queuedSlot[0], pA = session.playingSlot[0]
            if let s0 = (0..<4).first(where: { b.slot(SlotID(track: 0, scene: $0)).status == .ready }) {
                press(KeyboardMap.block[s0][0])
                var launchedB = false
                for _ in 0..<40 where !launchedB { pump(0.05); launchedB = b.playingSlot[0] == s0 || b.queuedSlot[0] == s0 }
                check("DECKS: with B in view, the clip's key launches B's (not A's)",
                      launchedB && session.queuedSlot[0] == qA && (session.playingSlot[0] == pA || session.playingSlot[0] == nil))
            }
            // All the pages, on the chosen deck.
            b.scapes.replaceForTesting(scapes: [], moves: [])
            for _ in 0..<20 { pump(0.05) }
            b.scapes.captureNow()
            let onlyB = b.scapes.scapes.count == 1
            let countA = session.scapes.scapes.count
            model.page = .scapes
            press(125); let markB = model.scapesUI.marked; press(1)
            check("DECK B · LANDSCAPES: the star lands on its own and A does not change",
                  onlyB && markB == b.scapes.scapes.first?.id && b.scapes.scapes.first?.favorite == true && session.scapes.scapes.count == countA)
            press(123, .shift); let clean = model.scapesUI.marked == nil && model.deck == 0; press(124, .shift)
            check("DECK B · ⇧← ⇧→ in LANDSCAPES too, and what is marked does not go to the other song", clean && model.deck == 1)
            press(0); press(18)
            check("DECK B · GENERATE combines B's clips", !b.generator.items.isEmpty, "\(b.generator.items.count) on B")
            press(0)
            check("DECK B · What next? with the same library as A", b.suggest.library === session.suggest.library)
            model.page = .pads
            for _ in 0..<60 where RemoteAdapter.drums(b).loading { pump(0.1) }
            let metroA = session.drums.metronome, metroB = b.drums.metronome
            press(16)
            let pair0 = model.deckPair
            check("DECK B · PADS: the metronome that turns on is B's", b.drums.metronome != metroB && session.drums.metronome == metroA)
            press(16)
            let xfPads = pair0.crossfader
            press(124, .option)
            check("DECK B · PADS: ⌥→ belongs to the pattern, not to the crossfader", pair0.crossfader == xfPads)
            model.page = .scratch
            if let t = (0..<8).first(where: { (b.playingSlot[$0] ?? -1) >= 0 }) {
                press(KeyboardMap.block[0][t])
                check("DECK B · SCRATCH: picks up B's clip", b.scratch.armed?.track == t && session.scratch.armed == nil)
                press(123, .shift)
                check("DECK B · when going to A, B's record is released", b.scratch.armed == nil && model.deck == 0)
                press(124, .shift)
            }
            model.page = .clips
            press(48)
            if let c = (0..<4).first(where: { b.slot(SlotID(track: 1, scene: $0)).status == .ready }) {
                press(KeyboardMap.block[c][1])
                check("DECK B · SELECT marks B's clips", model.selection.scenes[1] == c)
                model.selectDeck(0)
                check("SELECT empties when switching songs", model.selection.isEmpty)
                model.selectDeck(1)
            }
            press(KeyboardMap.escape)
            // The tempo, of both.
            let bpm0 = session.bpm
            b.setBpm(bpm0 + 3); pump(0.1)
            check("DECKS: changing the tempo from B changes it on both", abs(session.bpm - bpm0 - 3) < 0.01 && abs(b.bpm - session.bpm) < 0.01)
            session.setBpm(bpm0); pump(0.1)

            let pair = model.deckPair
            pair.auto.remember = false
            let m0 = pair.auto.mode, bars0 = pair.auto.bars
            press(36, .shift); let autoOn = pair.auto.on
            press(44, .shift); press(30, .shift)
            check("AUTOMATIC CROSSFADER · ⇧⏎ turns it on, ⇧− changes the way and ⇧+ the bars", autoOn && pair.auto.mode != m0 && pair.auto.bars != bars0)
            press(36, .shift)
            pair.auto.setMode(m0); pair.auto.setBars(bars0)
            pair.setCrossfader(0.5)
            press(124, .option); let x1 = pair.crossfader; press(123, .option); press(123, .option, repeat: true); let x2 = pair.crossfader
            press(125, .option)
            check("DECKS · ⌥→ / ⌥←: crossfader (held, it keeps going) and ⌥↓ to the center",
                  abs(x1 - 0.55) < 1e-9 && abs(x2 - 0.45) < 1e-9 && pair.crossfader == 0.5, "0.5 → \(x1) → \(x2) → \(pair.crossfader)")
            let curve0 = pair.curve
            press(126, .option); let curve1 = pair.curve; press(126, .option)
            check("DECKS · ⌥↑: crossfader curve", curve1 != curve0 && pair.curve == curve0)
            let kc0 = pair.keyChoice
            press(126, .shift); let kc1 = pair.keyChoice; press(126, .shift); press(126, .shift)
            check("DECKS · ⇧↑: key of A, of B, in between", kc1 != kc0 && pair.keyChoice == kc0, "\(kc0) → \(kc1)")
            press(125, .shift); let decksPanel = map.panel; press(KeyboardMap.escape)
            check("DECKS · ⇧↓: the list of decks and mashups", decksPanel == .list(.decks) && map.panel == nil)
            press(49)
            for _ in 0..<80 where b.playingSlot.contains(where: { $0 != nil && $0 != -1 }) { pump(0.05) }
            check("DECKS · space stops both", !b.playingSlot.contains { $0 != nil && $0 != -1 })
            // C and D: in the background or in the net.
            press(27, .shift); let cPanel = map.panel, cTarget = model.loadTarget; press(KeyboardMap.escape)
            check("DECK C · ⇧' empty: the list, to load it", cPanel == .list(.decks) && cTarget == 2 && map.panel == nil)
            let seen = model.deck
            check("DECK C · loaded, it comes in as background and what you see does not change", model.loadExtra(2, urlB) && pair.extra(2)?.role == .background && model.deck == seen)
            for _ in 0..<1200 where pair.extra(2)?.session.isBusy ?? false { pump(0.1) }
            press(27, .shift); let onC = model.deck; press(123, .shift)
            check("DECK C · ⇧' picks it and ⇧← goes back to A", onC == 2 && model.deck == 0)
            press(42, .shift)
            pump(0.3)
            check("DECK C · ⇧Ç launches one of its rhythms", pair.extra(2)!.session.queuedSlot.contains { ($0 ?? -1) >= 0 } || pair.extra(2)!.session.playingSlot.contains { ($0 ?? -1) >= 0 },
                  "\(urlB.lastPathComponent): \(pair.extra(2)!.session.mix.map(\.name)) \(model.deckMessage ?? "")")
            press(42, .option); let netOn = pair.netOn
            pair.setNet([1, 0, 0, 0]); press(124, .option); let step = pair.net
            press(125, .option); let mid = pair.net
            check("NET · ⌥Ç enters, ⌥→ moves toward the next one and ⌥↓ all", netOn && abs(step[1] - 0.05) < 1e-9 && mid[0] == mid[2] && mid[1] > 0.3)
            pair.setCrossfader(0.3)
            if model.currentURL != nil, let saved = model.saveMashup() {
                pair.setCrossfader(0.5)
                model.openMashup(saved)
                for _ in 0..<1200 where (model.deckPair.b?.isBusy ?? true) { pump(0.1) }
                check("DECKS: mashup saved and opened again (B and crossfader)",
                      model.deckBURL == urlB && abs(model.deckPair.crossfader - 0.3) < 1e-9, saved.lastPathComponent)
                check("DECKS: the mashup also brings C, in the net", model.extraURLs[0] == urlB && pair.netOn && pair.net == mid, "\(pair.net)")
            } else {
                check("DECKS: mashup saved", false, model.deckMessage ?? "no saved session A")
            }
            press(42, .option); let bg = !pair.netOn; model.removeDeck(2)
            check("DECK C: goes back to the background and is removed", bg && pair.extra(2) == nil && model.extraURLs[0] == nil && model.hasB)
            // Deck B's own session: a copy in a temporary folder, so that no real one is touched.
            let copy = AppModel.mashupsDir.appendingPathComponent("deck b own session.json")
            try? FileManager.default.createDirectory(at: AppModel.mashupsDir, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: urlB, to: copy)
            if model.loadB(copy), let b = pair.b, let before = AppModel.read(copy) {
                for _ in 0..<1200 where b.isBusy { pump(0.1) }
                pump(0.2)
                check("DECK B · just opened, it has no changes", !model.isDirtyB, "B \(before.key) \(before.bpm) BPM, playing at \(b.bpm)")
                let bytesA = model.currentURL.flatMap { try? Data(contentsOf: $0) }
                if let e = before.slots.first { b.clear(SlotID(track: e.track, scene: e.scene)) }
                pump(0.2)
                let edited = model.isDirtyB
                map.perform(.sessionSave, model: model)
                pump(0.2)
                let after = AppModel.read(copy)
                check("DECK B · saving with B in view writes B's session, with its own tempo and key",
                      edited && !model.isDirtyB && after?.slots.count == before.slots.count - 1 && after?.bpm == before.bpm
                          && MusicalKey.parse(after?.key ?? "") == MusicalKey.parse(before.key),
                      "\(before.slots.count) → \(after?.slots.count ?? -1) clips, \(after?.key ?? "-") \(after?.bpm ?? 0) BPM, \(model.deckMessage ?? "-")")
                check("DECK B · A's session is not touched", bytesA == model.currentURL.flatMap { try? Data(contentsOf: $0) })
            } else {
                check("DECK B · own session", false, "could not open the copy")
            }
            model.removeB()
            check("DECKS: removing B goes back to A", !model.hasB && model.deck == 0)
        } else {
            check("DECKS: song on B", false, "there is no other saved session")
        }

        // Mac + iPad (⇧Ñ): whom the Launch Control controls, and TOGETHER (no iPad here: does nothing).
        press(41, .shift)
        check("⇧Ñ: Mac + iPad panel", map.panel == .link)
        press(20); let lc1 = model.controller.target; press(13); let lcA = model.controller.deck
        press(18); press(12)
        check("MAC + IPAD · 3 the iPad, W deck A, 1 automatic, Q the one in view",
              lc1 == .pad && lcA == .a && model.controller.target == .auto && model.controller.deck == .visible)
        press(0)
        check("MAC + IPAD · without an iPad, A starts nothing", model.mirror.phase == .off)
        let linkIDs = ["auto", "mac", "pad", "visible", "a", "b", "theirs", "mine", "soundPad", "soundMac", "stop"]
        check("MAC + IPAD · everything with its key painted", linkIDs.allSatisfy { map.label(.ui("link." + $0)) != nil } && map.label(.ui("link")) == "⇧Ñ")
        press(KeyboardMap.escape)
        check("MAC + IPAD · esc closes", map.panel == nil)

        press(50, .shift); let tabletPanel = map.panel; press(KeyboardMap.escape)
        // Headphones.
        do {
            let s = model.visibleSession
            press(41, .control); let opened = map.panel == .outputs
            press(18); press(20); let two = s.phonesTracks
            press(18); let one = s.phonesTracks
            let vol0 = model.outputs?.volume ?? 0
            press(44); let vol1 = model.outputs?.volume ?? 0; press(30)
            let al0 = model.outputs?.aligned ?? false
            press(0); let al1 = model.outputs?.aligned ?? false; press(0)
            press(6); press(6); let trim = model.outputs?.trimMs ?? 0; press(7); press(7)
            press(13); let other = model.outputs?.phonesUID ?? ""
            for _ in 0..<20 where model.outputs?.phonesUID != "" { press(13) }
            check("HEADPHONES · ⌃Ñ: 1-8 the columns, − + volume, A line up, Z X adjust, W the device",
                  opened && two[0] && two[2] && !one[0] && one[2] && vol1 < vol0 && al1 != al0 && trim == -10 && model.outputs?.phonesUID == "" && (!other.isEmpty || model.outputs?.devices.isEmpty == true),
                  "\(opened) \(two) \(vol0) \(vol1) \(trim) \(other)")
            press(KeyboardMap.escape)
            let c = SlotID(track: 0, scene: 0)
            map.panel = .slot(c); press(4); let on = s.phonesSlot == c, quiet = !s.transportPlaying || s.playingSlot[0] != 0
            press(KeyboardMap.escape); press(41, .control); press(51)
            check("HEADPHONES · H in a clip's menu listens to it on its own; ⌫ in the panel removes everything", on && quiet && s.phonesSlot == nil && !s.phonesTracks.contains(true), "\(on) \(quiet)")
            check("HEADPHONES · everything with its key painted", ["main", "phones", "vol-", "vol+", "align", "trim-", "trim+", "none", "track.0", "track.7"].allSatisfy { map.label(.ui("out." + $0)) != nil } && map.label(.ui("outputs")) == "⌃Ñ")
            press(KeyboardMap.escape)
        }

        // Settings and manual.
        do {
            let help = HoverHelp.shared, d0 = help.delay, on0 = help.on, sort0 = model.visibleSession.autoSort
            help.delay = 3
            press(50, .option); let opened = map.panel == .settings
            press(30); let d1 = help.delay; press(44); press(44); let d2 = help.delay
            press(0); let on1 = help.on; press(0)
            press(31); let sort1 = model.visibleSession.autoSort; press(31)
            check("SETTINGS · ⌥<: + and − the help delay, A turns it off, O the order", opened && d1 == 4 && d2 == 2 && on1 != on0 && help.on == on0 && sort1 != sort0 && model.visibleSession.autoSort == sort0,
                  "\(d1) \(d2)")
            check("SETTINGS · everything with its key painted", ["help", "delay-", "delay+", "text-", "text+", "hints", "sort"].allSatisfy { map.label(.ui("set." + $0)) != nil } && map.label(.ui("settings")) == "⌥<")
            press(KeyboardMap.escape)
            help.delay = d0
            let page0 = model.page
            model.page = .clips
            model.openManual("tono"); let at0 = model.manual.at
            press(125); let at1 = model.manual.at; press(126); let at2 = model.manual.at
            press(KeyboardMap.escape)
            check("MANUAL · opens at its section, ↓ ↑ go from one to the next and esc goes back", at0 == "tono" && at1 == "cuantizar" && at2 == "tono" && model.page == .clips, "\(at0) \(at1) \(at2)")
            model.page = page0
        }
        check("TABLET · ⇧<: its panel", tabletPanel == .tablet && map.panel == nil && !model.tablet.on)

        // Text size: ⌘+ / ⌘− (View menu, and A+ / A− at the top).
        let t0 = LGTextScale.shared.user
        map.perform(.textBigger, model: model); let t1 = LGTextScale.shared.user
        map.perform(.textSmaller, model: model); let t2 = LGTextScale.shared.user
        LGTextScale.shared.set(t0)
        check("⌘+ / ⌘−: text 10% larger and back", abs(t1 - min(2, t0 + 0.1)) < 0.001 && abs(t2 - t0) < 0.001,
              "\(t0) → \(t1) → \(t2)")
        check("A− / A+ with their key painted", map.label(.textSmaller) == "⌘−" && map.label(.textBigger) == "⌘+")
        let help0 = HoverHelp.shared.on
        press(10, .shift); let help1 = HoverHelp.shared.on; press(10, .shift)
        check("⇧º: turns help off and on", help1 != help0 && HoverHelp.shared.on == help0 && map.label(.ui("help")) == "⇧º")
        map.showHints = hintsBefore
        UserDefaults.standard.set(suggestBefore, forKey: "suggestPanel")

        let fails = results.filter { !$0.1 }.count
        print("\(results.count - fails)/\(results.count) checks")
        return fails == 0 ? 0 : 1
    }
}
