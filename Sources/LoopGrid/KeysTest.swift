import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote

/// `keys-test [SESION.json]`: el teclado del Mac (`KeyboardMap`). Que cada control tenga una
/// tecla y una sola, que la letra pintada sea la del teclado español, y pulsaciones de verdad
/// (NSEvent) contra una ventana sin enseñar: mute, solo, volumen, BPM, tono, página, FX, ARMAR, lanzar…
/// y los paneles (efectos con sus knobs, tono, cuantizar, sesión), que se quedan con el teclado.
enum KeysTest {
    static func run(_ rest: [String]) -> Int32 {
        var results: [(String, Bool, String)] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            results.append((name, ok, detail))
            print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  · \(detail)")")
        }
        typealias A = KeyboardMap.Action
        let map = KeyboardMap.shared

        // 1. La tabla: todo lo que se ve tiene tecla, ninguna repetida.
        var wanted: [A] = []
        for t in 0..<8 {
            for s in 0..<8 { wanted.append(.clip(track: t, scene: s)) }
            wanted += [.scene(t), .stopTrack(t), .mute(t), .solo(t), .fx(t), .volume(track: t, up: true), .volume(track: t, up: false)]
        }
        wanted += [.volume(track: 8, up: true), .volume(track: 8, up: false), .play, .stopAll, .page(-1), .page(1), .bpm(1), .bpm(-1),
                   .tonic(1), .tonic(-1), .mode, .quantum, .auto, .autoNudge(-1), .autoNudge(1), .autoHold, .autoChange,
                   .autoDrop, .autoBreak, .autoStar(-1), .autoStar(1), .suggest, .arm, .slice, .about, .hints,
                   .card(0), .card(1), .card(2), .moreCards]
        // Los paneles: cada uno con sus teclas (pueden repetir las de fuera: mandan mientras está abierto).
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
        check("cada control tiene tecla", missing.isEmpty,
              missing.isEmpty ? "\(wanted.count) controles en la ventana y \(panelCount) en los paneles" : "faltan \(missing)")
        let labels = wanted.compactMap { map.label($0) }
        check("ninguna letra repetida", Set(labels).count == labels.count, "\(Set(labels).count) distintas")
        let repeatedInPanel = inPanels.compactMap { kind, actions -> String? in
            let l = actions.compactMap { map.label($0) }
            return Set(l).count == l.count ? nil : "\(kind)"
        }
        check("ninguna letra repetida dentro de cada panel", repeatedInPanel.isEmpty, repeatedInPanel.joined(separator: ", "))
        // Lo de más uso, con tecla sola: clips y escenas 1-4 y la barra de arriba.
        let singles = wanted.filter { KeyboardMap.comboOf[$0]?.mod == KeyboardMap.Mod.none }.count
        var frequent: [A] = [.play, .stopAll, .page(-1), .page(1), .bpm(1), .bpm(-1), .auto, .suggest, .arm, .hints]
        for t in 0..<8 { for s in 0..<4 { frequent.append(.clip(track: t, scene: s)) } }
        for s in 0..<4 { frequent.append(.scene(s)) }
        let notSingle = frequent.filter { KeyboardMap.comboOf[$0]?.mod != KeyboardMap.Mod.none }
        check("lo de más uso, con tecla sola", notSingle.isEmpty,
              notSingle.isEmpty ? "\(singles) teclas solas y \(wanted.count - singles) combinaciones" : "\(notSingle)")

        // 2. Lo que se pinta (teclado español).
        let expect: [(A, String)] = [
            (.clip(track: 0, scene: 0), "1"), (.clip(track: 7, scene: 0), "8"), (.clip(track: 0, scene: 1), "Q"),
            (.clip(track: 7, scene: 3), ","), (.clip(track: 4, scene: 2), "G"), (.clip(track: 0, scene: 4), "⇧1"),
            (.clip(track: 7, scene: 7), "⇧,"), (.scene(0), "9"), (.scene(1), "O"), (.scene(3), "."), (.scene(7), "⇧."),
            (.stopTrack(0), "⌥1"), (.mute(0), "⌥Q"), (.solo(7), "⌥K"), (.fx(2), "⌥C"),
            (.volume(track: 0, up: true), "⌃Q"), (.volume(track: 0, up: false), "⌃A"), (.volume(track: 8, up: true), "⌃O"),
            (.autoNudge(-1), "⌃Z"), (.autoBreak, "⌃N"), (.autoStar(1), "⌃,"),
            (.play, "⏎"), (.stopAll, "espacio"), (.page(1), "→"), (.bpm(1), "+"), (.bpm(-1), "-"), (.tonic(1), "¡"),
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
        let wrong = expect.filter { map.label($0.0) != $0.1 }.map { "\($0.0): \(map.label($0.0) ?? "nada") (esperada \($0.1))" }
        check("letras del teclado español", wrong.isEmpty, wrong.joined(separator: "; "))

        // 3. Pulsar de verdad.
        let sessionPath = CLI.positional(rest).first ?? (NSHomeDirectory() + "/Music/LoopGrid/Sesiones/night-drive (v2).json")
        // Los PAISAJES de la prueba no leen ni pisan los de verdad.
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
        check("sesión cargada", ready > 0, "\(ready) clips listos en \(URL(fileURLWithPath: sessionPath).lastPathComponent)")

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
        check("⌥Q: mute de la pista 1", m1 && !session.mix[0].mute)
        press(40, .option); let s1 = session.mix[7].solo; press(40, .option)
        check("⌥K: solo de la pista 8", s1 && !session.mix[7].solo)
        let v0 = session.mix[2].volumeDb
        press(14, .control); let v1 = session.mix[2].volumeDb; press(2, .control)
        check("⌃E / ⌃D: volumen de la pista 3 ±3 dB", abs(v1 - v0 - 3) < 0.01 && abs(session.mix[2].volumeDb - v0) < 0.01,
              String(format: "%.1f → %.1f → %.1f", v0, v1, session.mix[2].volumeDb))
        let mv0 = session.masterDb
        press(31, .control); let mv1 = session.masterDb; press(37, .control)
        check("⌃O / ⌃L: master ±3 dB", abs(mv1 - mv0 - 3) < 0.01 && abs(session.masterDb - mv0) < 0.01)
        let b0 = session.bpm
        press(30); let b1 = session.bpm; press(30, repeat: true); let b2 = session.bpm; press(44); press(44)
        check("+ / −: BPM, y + mantenido repite", b1 == b0.rounded(.down) + 1 && b2 == b1 + 1 && session.bpm == b0.rounded(.down),
              "\(b0) → \(b1) → \(b2) → \(session.bpm)")
        let k0 = session.key
        press(24); let k1 = session.key; press(27)
        check("¡ / ': tono un semitono arriba y abajo", k1.tonic == (k0.tonic + 1) % 12 && session.key == k0)
        press(42); let mode1 = session.key.mode; press(42)
        check("ç: mayor / menor", mode1 != k0.mode && session.key == k0)
        let q0 = session.quantum
        for _ in KeyboardMap.quanta { press(33) }
        check("`: cuantizar da la vuelta", session.quantum == q0, "\(q0)")
        press(124); let p1 = model.page
        let q5 = session.queuedSlot[4], p5 = session.playingSlot[4]
        let tOnPads = press(17, .shift)   // ⇧T: en PADS no lanza nada (la parrilla no se ve)
        press(123)
        check("→ / ←: página siguiente y anterior", p1 == .pads && model.page == .clips)
        check("en PADS, el bloque no lanza clips", !tOnPads && session.queuedSlot[4] == q5 && session.playingSlot[4] == p5)
        press(8, .option); let fx1 = map.fxTrack; press(8, .option)
        check("⌥C: efectos de la pista 3", fx1 == 2 && map.fxTrack == nil)

        // El panel de efectos, con el teclado: fila 1 = hueco 1, Q = hueco 2, A = hueco 3.
        let fxBefore = session.effects[2]
        session.setEffect(2, slot: 0, kind: .delay)
        session.setEffectOn(2, slot: 0, on: true)
        session.setEffectAmount(2, slot: 0, amount: 0.5)
        session.setEffectAmount(2, slot: 1, amount: 0.3)
        press(8, .option)
        check("⌥C abre el panel de efectos de la pista 3", map.panel == .fx(2))
        check("con el panel abierto, las letras de la parrilla se apagan y las de fuera no",
              map.coveredByPanel(.clip(track: 0, scene: 0)) && map.coveredByPanel(.scene(0)) && !map.coveredByPanel(.mute(0))
              && !map.coveredByPanel(.stopAll))
        press(18); let off = session.effects[2][0].on; press(18)
        check("1: apaga y enciende el efecto del hueco 1", !off && session.effects[2][0].on)
        press(20); let a1 = session.effects[2][0].amount; press(20, repeat: true); let a2 = session.effects[2][0].amount
        press(19); press(19)
        check("3 / 2: el knob del hueco 1 sube y baja de 5 en 5 (mantenida, sigue)",
              abs(a1 - 0.55) < 1e-9 && abs(a2 - 0.6) < 1e-9 && abs(session.effects[2][0].amount - 0.5) < 1e-9,
              "0.5 → \(a1) → \(a2) → \(session.effects[2][0].amount)")
        press(13); let w1 = session.effects[2][1].amount
        check("W: el knob del hueco 2 baja", abs(w1 - 0.25) < 1e-9, "0.3 → \(w1)")
        for _ in 0..<30 { press(20, repeat: true) }
        check("el knob no pasa de 100", session.effects[2][0].amount == 1)
        session.setEffectAmount(2, slot: 0, amount: 0.5)
        let cycle = KeyboardMap.effectCycle
        let iDelay = cycle.firstIndex(of: .delay)!
        press(23); let next1 = session.effects[2][0].kind; press(21)
        check("5 / 4: efecto siguiente y anterior en el hueco 1", next1 == cycle[iDelay + 1] && session.effects[2][0].kind == .delay,
              "\(EffectKind.delay.title) → \(next1.title) → \(session.effects[2][0].kind.title)")
        press(22)
        check("6: quita el efecto del hueco 1", session.effects[2][0].kind == .none)
        press(21)
        check("4 desde «—» da la vuelta al último", session.effects[2][0].kind == cycle.last)
        let q7 = session.queuedSlot[6], p7 = session.playingSlot[6]
        check("con el panel abierto, 7 no lanza el clip de la pista 7",
              press(26) && session.queuedSlot[6] == q7 && session.playingSlot[6] == p7 && map.panel == .fx(2))
        press(12, .option); let muted = session.mix[0].mute; press(12, .option)
        check("con el panel abierto, ⌥Q (mute) sigue funcionando", muted && !session.mix[0].mute)
        press(7, .option)
        check("⌥X cambia el panel a la pista 2", map.panel == .fx(1))
        press(KeyboardMap.escape)
        check("esc cierra el panel", map.panel == nil)
        map.toggle(.fx(0))
        model.page = .pads
        check("el panel de efectos se cierra al salir de CLIPS", map.panel == nil)
        model.page = .clips
        for (slot, fx) in fxBefore.enumerated() {
            session.setEffect(2, slot: slot, kind: fx.kind)
            session.setEffectAmount(2, slot: slot, amount: fx.amount)
            session.setEffectOn(2, slot: slot, on: fx.on)
        }
        check("efectos de la pista 3 como estaban", session.effects[2] == fxBefore)

        // Tono, cuantizar y sesión: también paneles con teclas.
        let keyBefore = session.key
        map.toggle(.tonic)
        let tonicCovered = map.coveredByPanel(.tonic(1)) && map.coveredByPanel(.tonic(-1))
        press(21)
        check("panel de tono: 4 elige D♯ y se cierra", session.key.tonic == 3 && session.key.mode == keyBefore.mode && map.panel == nil)
        check("con el panel de tono, las letras ' ¡ de fuera se apagan (ahora son notas)", tonicCovered)
        session.setKey(keyBefore)
        model.page = .pads
        map.toggle(.tonic)
        press(18)
        check("en PADS, con el panel de tono abierto, 1 es Do y no un pad", session.key.tonic == 0 && map.panel == nil)
        session.setKey(keyBefore)
        model.page = .clips
        let quantumBefore = session.quantum
        map.toggle(.quantum)
        press(18)
        check("panel de cuantizar: 1 = nada, y se cierra", session.quantum == 0 && map.panel == nil)
        session.setQuantum(quantumBefore)
        map.toggle(.session, model: model)
        let saved = model.savedSessions
        let start = map.sessionCursor
        check("panel de sesión: empieza en la sesión abierta",
              saved.indices.contains(start) && saved[start] == model.currentURL, "\(start) de \(saved.count)")
        press(125); let down = map.sessionCursor; press(126, repeat: true)
        check("↓ / ↑ mueven la marca por las guardadas (mantenida, sigue)",
              (down == min(start + 1, saved.count - 1)) && map.sessionCursor == max(0, down - 1))
        let autoSortBefore = session.autoSort
        press(1); let autoSort1 = session.autoSort; press(1)
        check("S: ordenar siempre por densidad, y el panel sigue abierto",
              autoSort1 != autoSortBefore && session.autoSort == autoSortBefore && map.panel == .session)
        press(KeyboardMap.escape)
        check("esc cierra el panel de sesión", map.panel == nil)

        // «¿Y ahora?»: con la tira cerrada, sus teclas no hacen nada.
        UserDefaults.standard.set(false, forKey: "suggestPanel")
        check("⌥9 (tarjeta 1) con «¿Y ahora?» cerrado no hace nada", !press(25, .option))
        press(41); let arm1 = model.player.armMode; press(41)
        check("Ñ: ARMAR", arm1 && !model.player.armMode)
        press(10); let h1 = map.showHints; press(10)
        check("º: enseña u oculta las teclas", h1 != hintsBefore && map.showHints == hintsBefore)
        press(35); let sg1 = UserDefaults.standard.bool(forKey: "suggestPanel"); press(35)
        check("P: ¿Y ahora?", sg1 != suggestBefore && UserDefaults.standard.bool(forKey: "suggestPanel") == suggestBefore)
        press(50); let ab1 = map.aboutOpen; press(50)
        check("<: ⓘ", ab1 && !map.aboutOpen)
        check("⌘ y las combinaciones dobles no son nuestras", !press(12, .command) && !press(12, [.shift, .option]))
        check("⌃Z (AUTO −) sin AUTO encendido no hace nada", !press(6, .control))
        check("´ (TROCEAR) sin clip armado no hace nada", !press(39))

        // Lanzar: Q = pista 1, escena 2; luego 9 = escena 1, y espacio para todo.
        let target = SlotID(track: 0, scene: 1)
        if session.slot(target).status == .ready {
            check("una tecla repetida no relanza", press(12, repeat: true) && session.playingSlot[0] != 1 && session.queuedSlot[0] != 1)
            press(12)
            var launched = false
            for _ in 0..<40 where !launched { pump(0.05); launched = session.playingSlot[0] == 1 || session.queuedSlot[0] == 1 }
            check("Q: lanza el clip de la pista 1, escena 2", launched, "suena \(String(describing: session.playingSlot[0])), en cola \(String(describing: session.queuedSlot[0]))")
            // Filtro por compases: ⌃0 pasa por los largos que hay; la escena solo lanza los que pasan.
            let lengths = session.barsCounts.keys.sorted()
            if lengths.count > 1 {
                var seen: [Int?] = []
                for _ in 0...lengths.count { press(29, .control); seen.append(session.filter.bars) }
                check("⌃0: filtro por compases, uno a uno y vuelta a todos", seen == lengths.map(Optional.init) + [nil], "\(seen)")
                let only = lengths[1]
                session.filterWanted.bars = only
                session.launchScene(3); pump(0.2)
                for _ in 0..<120 where session.queuedSlot.contains(where: { $0 != nil }) { pump(0.05) }
                let on = (0..<SessionController.tracks).compactMap { t in session.playingSlot[t].map { SlotID(track: t, scene: $0) } }
                let want = (0..<SessionController.tracks).filter { t in (0..<SessionController.scenes).contains { session.bars(SlotID(track: t, scene: $0)) == only } }
                check("filtro: la escena solo lanza clips de \(only) compases", !on.isEmpty && on.map(\.track) == want && on.allSatisfy { session.bars($0) == only }, "\(on.count) pistas")
                let picks = Improviser(session: session, seed: 1).allCandidates.joined()
                check("filtro: AUTO solo elige entre esos", !picks.isEmpty && picks.allSatisfy { session.bars(SlotID(track: $0.track, scene: $0.scene)) == only }, "\(picks.count) clips")
                // Los otros dos, y los tres sumados.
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
                check("⌃': filtro de intensidad; se suma al de compases y ⌃⌫ quita todo", soft == .soft && both > 0 && both < bars && clear && session.filter.isEmpty, "\(bars) → \(both) clips")
                check("intensidad fuerte: en cada columna, lo de más arriba de la medida", !loud.isEmpty && lows, "\(loud.count) clips")
                let parts = session.songSections
                if parts.count > 1 {
                    press(24, .control); let p = session.filter.part, pass = session.filterPass() ?? []
                    check("⌃¡: filtro por parte", p == parts[0] && !pass.isEmpty && pass.allSatisfy { session.part($0) == p }, "\(p ?? "") · \(pass.count) clips")
                    press(51, .control)
                }
                session.filterWanted = GridFilter()
                session.launch(SlotID(track: 0, scene: 1)); pump(0.2)
            }
            // La barra de avance sale del reloj del mezclador: corre, y lo hace al tempo.
            let second = SlotID(track: 0, scene: 1)
            for _ in 0..<80 where session.playingSlot[0] != 1 { pump(0.05) }
            pump(0.3)
            if let a = session.clock(second), let n = session.lengthBeats(second) {
                let was = session.live.beat
                pump(0.6)
                let moved = (session.clock(second)?.fraction ?? 0) - a.fraction, ran = (session.live.beat - was) / n
                let off = (moved - ran).remainder(dividingBy: 1)
                check("avance: la barra corre con la música", ran > 0 && abs(off) < 1e-6, String(format: "%.3f de vuelta en %.2f tiempos", moved, ran * n))
                let text = ClipCountText.count(session, second) ?? ""
                check("avance: el texto dice tiempo, lo que queda y vuelta", text.contains("/\(a.total)") && text.contains("queda") && text.contains("vuelta"), text)
            } else { check("avance: la barra corre con la música", false, "sin reloj") }
            press(25)
            var scene = false
            for _ in 0..<40 where !scene { pump(0.05); scene = session.playingSlot[0] == 0 || session.queuedSlot[0] == 0 }
            check("9: lanza la escena 1", scene)
            press(49)
            var stopped = false
            for _ in 0..<80 where !stopped { pump(0.05); stopped = (0..<8).allSatisfy { session.playingSlot[$0] == nil || session.playingSlot[$0] == -1 } }
            check("espacio: para todo", stopped, "\(session.playingSlot)")
        } else {
            check("Q: lanza un clip", false, "la casilla 1·2 de la sesión está vacía")
        }
        // Las letras de cada página y de los paneles nuevos: ninguna repetida dentro de cada sitio.
        for (page, table) in KeyboardMap.pageTables {
            let ids = Set(table.values)
            let l = ids.compactMap { map.label($0) }
            check("\(page): cada control con su letra, sin repetir", l.count == ids.count && Set(l).count == l.count, "\(ids.count) controles")
        }

        // PADS: los mandos de alrededor de los pads (con un banco cargado, como al abrir la página).
        model.page = .pads
        session.drums.ensureKit()
        for _ in 0..<200 where session.drums.loading { pump(0.05) }
        func drums() -> RemoteDrums { RemoteAdapter.drums(session) }
        let pads0 = drums()
        press(16); let metro = drums().metronome; press(16)
        check("PADS · Y: metrónomo", metro != pads0.metronome && drums().metronome == pads0.metronome)
        press(31); let sw1 = drums().swing; press(34)
        check("PADS · O / I: swing + y −", abs(sw1 - min(1, pads0.swing + 0.05)) < 1e-6 && abs(drums().swing - pads0.swing) < 1e-6,
              "\(pads0.swing) → \(sw1) → \(drums().swing)")
        press(29); let vol1 = drums().volumeDb; press(25)
        check("PADS · 0 / 9: volumen de los pads", vol1 == min(6, pads0.volumeDb.rounded() + 1), "\(pads0.volumeDb) → \(vol1) → \(drums().volumeDb)")
        press(32); let qz = drums().quantize
        for _ in 1..<DrumCatalog.quantizeOptions.count { press(32) }
        check("PADS · U: cuantizar da la vuelta", qz != pads0.quantize && abs(drums().quantize - pads0.quantize) < 1e-6)
        press(5); let rep1 = model.player.repeatOn; press(5)
        press(37); let er1 = model.player.eraseOn; press(37)
        check("PADS · G REPEAT y L borrar pad", rep1 && !model.player.repeatOn && er1 && !model.player.eraseOn)
        press(5); press(5, .shift); let lo1 = drums().holdLoop == true && !model.player.repeatOn; press(5, .shift)
        check("PADS · ⇧G LOOP, que quita REPEAT", lo1 && drums().holdLoop == false)
        press(22); let notes = model.player.mode; press(28); let oct = model.player.octave; press(26); press(22)
        check("PADS · 6 NOTAS y 8 / 7 octava", notes == .notes && oct == 1 && model.player.octave == 0 && model.player.mode == .kit)
        press(6); let padDown = model.player.down.contains(0); press(6, up: true)
        check("PADS · Z sigue tocando el pad 1", padDown && !model.player.down.contains(0))
        LGKeys.shared.stepCursor = nil
        press(124, .option); let cur = LGKeys.shared.stepCursor
        let stepsBefore = drums().steps
        if let c = cur {
            press(36, .option); let toggled = drums().steps != stepsBefore; press(36, .option)
            check("PADS · ⌥→ marca una casilla y ⌥⏎ pone y quita la nota", toggled && drums().steps == stepsBefore, "casilla \(c)")
        } else {
            check("PADS · ⌥→ marca una casilla", false, "sin filas en el patrón")
        }
        LGKeys.shared.stepCursor = nil
        press(23)
        let kitPanel = map.panel
        let kitEntries = map.listEntries(.kit, model: model)
        let kitStart = map.listCursor
        press(125)
        check("PADS · 5 abre la lista de bancos, en el que está, y ↓ baja",
              kitPanel == .list(.kit) && kitEntries.indices.contains(kitStart) && kitEntries[kitStart].checked
              && (map.listCursor == kitStart + 1 || kitStart == kitEntries.count - 1))
        press(6)
        check("con la lista abierta, Z no toca el pad", !model.player.down.contains(0))
        press(KeyboardMap.escape)
        press(11); let lessonPanel = map.panel; press(KeyboardMap.escape)
        check("PADS · B abre las lecciones y esc la cierra", lessonPanel == .list(.lesson) && map.panel == nil)
        model.page = .clips

        // SELEC con el teclado.
        press(48)
        check("⇥ abre SELEC con el teclado y las letras de los clips siguen", map.panel == .select && !map.coveredByPanel(.clip(track: 0, scene: 1)))
        press(12); press(13, .shift)
        let marked = model.selection.contains(track: 0, scene: 1) && model.selection.contains(track: 1, scene: 5)
        check("SELEC · Q y ⇧W marcan sus clips (sin lanzarlos)", marked && model.selection.count == 2 && session.queuedSlot[0] != 1)
        let fx0 = model.selection.fxKinds[0]
        press(39); press(30)
        check("SELEC · ´ cambia el efecto X y + sube su mando", model.selection.fxKinds[0] != fx0 && abs(model.selection.fxAmounts[0] - 0.05) < 1e-9)
        press(29); let held = model.selection.held; press(29, up: true)
        check("SELEC · 0 mantenido: VARIAR, y al soltar se quita", held && !model.selection.held)
        press(51)
        check("SELEC · ⌫ limpia", model.selection.isEmpty)
        press(48)
        check("⇥ otra vez cierra SELEC", map.panel == nil)

        // Menú de un clip.
        press(125)
        let pickPanel = map.panel
        press(12)
        check("↓ y luego Q: el menú del clip de la pista 1, escena 2", pickPanel == .clipPick && map.panel == .slot(SlotID(track: 0, scene: 1)))
        let slot = SlotID(track: 0, scene: 1)
        let kindBefore = session.slot(slot).kindOverride, pitchBefore = session.slot(slot).autoPitch
        press(17); let kind1 = session.slot(slot).kindOverride; press(17); press(17)
        press(0); let pitch1 = session.slot(slot).autoPitch; press(0)
        check("menú del clip · T tipo (da la vuelta) y A tono automático",
              kind1 != kindBefore && session.slot(slot).kindOverride == kindBefore && pitch1 != pitchBefore && session.slot(slot).autoPitch == pitchBefore)
        press(45)
        check("menú del clip · N renombra la pista", map.renaming == 0 && map.panel == nil)
        map.renaming = nil

        // Tono por grados, escala, secuencias, fundido, compartir, voz, Generar y NOVEDADES.
        session.setAutoSort(false)
        map.panel = .slot(slot)
        let deg0 = session.slot(slot).degree
        press(30); press(30); let deg2 = session.slot(slot).degree; press(44); let deg1 = session.slot(slot).degree; press(29)
        check("menú del clip · + + − 0: sube, baja y vuelve por grados", deg2 == deg0 + 2 && deg1 == deg0 + 1 && session.slot(slot).degree == 0)
        let scale0 = session.scale
        press(14); let scale1 = session.scale
        session.setScale(scale0)
        check("menú del clip · E: la escala siguiente", scale1 != scale0)
        map.toggle(.tonic); press(14); let phrygian = session.scale; press(KeyboardMap.escape)
        session.setScale(scale0)
        check("panel de tono · E: escala frigia, y no cambia la tónica", phrygian == .phrygian && session.key == keyBefore)
        for _ in 0..<200 where session.isBusy { pump(0.1) }
        press(18, .control)
        check("⌃1: secuencias de la pista 1", map.panel == .sequence(0) && map.label(.ui("seq.open.0")) == "⌃1")
        let fav0 = session.sequences.favorites[0]
        map.seqDraft = []
        press(18); press(18); press(20); press(21); press(22); press(51)
        let typed = map.draft?.label
        press(5); let savedSeq = session.sequences.favorites[0].contains { $0.label == "1-1-3-4" }
        press(5)
        check("SECUENCIA · 1 1 3 4 6 ⌫ la escribe, G la guarda y otra G la quita", typed == "1-1-3-4" && savedSeq && session.sequences.favorites[0] == fav0, typed ?? "nada")
        press(36); let runs = session.sequences.running[0]?.sequence.label; press(36)
        check("SECUENCIA · ⏎ la toca y ⏎ la deja", runs == "1-1-3-4" && session.sequences.running[0] == nil)
        press(KeyboardMap.escape)
        for _ in 0..<60 where session.playingSlot[0] != 0 { pump(0.05) }
        map.panel = .slot(slot); press(9)
        let fading = session.clipMorph.state
        check("menú del clip · V: funde el que suena con ese", fading?.track == 0 && fading?.target == 1, "\(String(describing: fading?.path))")
        session.clipMorph.cancel(); pump(1.5) // que haya sonado más de un segundo
        press(35, .option)
        let have = Double(model.share.taken?.frames ?? 0) / (model.share.taken?.sampleRate ?? 1)
        press(18); let sec = model.share.seconds; press(19); press(13); let vertical = model.share.shape == .vertical; press(12)
        check("⌥P: compartir, con lo que ha sonado ya guardado", map.panel == .share && sec == 15 && vertical && (model.host == nil || have > 1), String(format: "%.0f s", have))
        check("COMPARTIR · E y R el enlace, C copiar, O abrir, ⌫ retirar, con su tecla pintada",
              ["share.link.video", "share.link.audio", "share.link.copy", "share.link.open", "share.link.remove"].map { map.label(.ui($0)) ?? "" } == ["E", "R", "C", "O", "⌫"])
        press(KeyboardMap.escape)
        check("⇧P voz, ⌥P compartir, ⌥⏎ a Ableton, con su tecla pintada",
              map.label(.ui("voice")) == "⇧P" && map.label(.ui("share")) == "⌥P" && map.label(.ui("export.sounding")) == "⌥⏎")
        let bpmVoice = session.bpm, muteVoice = session.mix[1].mute
        model.voice.run("más rápido"); let faster = session.bpm; session.setBpm(bpmVoice)
        model.voice.run("quita el bajo"); let off1 = session.mix[1].mute; session.setMute(1, muteVoice)
        check("voz: «más rápido» y «quita el bajo» llegan a la sesión", faster == (bpmVoice + 5).rounded() && (off1 || session.mix[1].name != "Bajo"), "\(bpmVoice) → \(faster)")
        session.auto.learning = false
        session.auto.start(); pump(0.2)
        press(47, .control); let slow = session.auto.barsPerPhrase; press(25, .control); let exploring = session.auto.exploring
        session.auto.stop()
        check("AUTO · ⌃. más despacio y ⌃9 probar", slow == 16 && exploring)
        model.page = .news
        let triedBefore = model.news.tried, onlyBefore = model.news.onlyPending
        if onlyBefore { press(3) }
        press(125); press(125, repeat: true)
        let ticked = model.news.cursor
        press(7); let marked1 = ticked.map { model.news.tried.contains($0) != triedBefore.contains($0) } ?? false; press(7)
        press(3); let only1 = model.news.onlyPending; press(3)
        if onlyBefore { press(3) }
        check("NOVEDADES · ↓ ↓ marca, X tacha y destacha, F filtra", marked1 && only1 && model.news.tried == triedBefore && model.news.onlyPending == onlyBefore)
        model.page = .clips
        session.stopAll()
        for _ in 0..<80 where session.playingSlot.contains(where: { $0 != nil && $0 != -1 }) { pump(0.05) }

        // SCRATCH: suena un clip, se elige con su tecla, zoom, CORTE y el disco con el teclado.
        session.launch(SlotID(track: 0, scene: 0))
        for _ in 0..<60 where session.playingSlot[0] != 0 { pump(0.05) }
        model.page = .scratch
        var sent: [ScratchCommand] = []
        model.scratchPad.send = { if case .scratch(let c) = $0 { sent.append(c) } }
        press(18)
        check("SCRATCH · 1 elige la pista 1", session.scratch.armed != nil, "suena \(String(describing: session.playingSlot[0]))")
        press(13); let span = model.scratchPad.span; press(14)
        check("SCRATCH · W / E: zoom de 2 tiempos y de 1 compás", span == 2 && model.scratchPad.span == 4)
        press(3); let cut = model.scratchPad.cut; press(3, up: true)
        check("SCRATCH · F mantenida: CORTE", cut && !model.scratchPad.cut)
        sent = []
        press(40); pump(0.25); let touching = model.scratchPad.touching; press(40, up: true)
        let moves = sent.compactMap { c -> Double? in if case .move(_, let d, _) = c { return d } else { return nil } }
        let grabbed = sent.contains { if case .grab = $0 { return true } else { return false } }
        let released = sent.contains { if case .release = $0 { return true } else { return false } }
        check("SCRATCH · K mantenida: el disco adelante y al soltar vuelve", grabbed && touching && (moves.last ?? 0) > 0 && released
              && !model.scratchPad.touching, "\(moves.count) movimientos, último d \(moves.last ?? 0)")
        sent = []
        press(38); pump(0.2); press(38, up: true)
        let back = sent.compactMap { c -> Double? in if case .move(_, let d, _) = c { return d } else { return nil } }.last ?? 0
        check("SCRATCH · J: atrás", back < 0)
        model.scratchPad.send = { _ in }
        press(KeyboardMap.escape)
        check("SCRATCH · esc vuelve a CLIPS", model.page == .clips)
        session.stopAll()

        // PAISAJES: dos paisajes de verdad (lanzar escena 1, guardar, escena 2, guardar).
        let sc = session.scapes
        for scene in 0..<2 {
            session.launchScene(scene)
            for _ in 0..<80 where !(0..<8).allSatisfy({ session.slot(SlotID(track: $0, scene: scene)).status != .ready || session.playingSlot[$0] == scene }) { pump(0.05) }
            sc.captureNow()
        }
        // De vuelta al primero: sus siguientes incluyen el segundo (la transición vivida).
        if let firstScape = sc.scapes.first?.id, sc.launch(firstScape) {
            for _ in 0..<80 where sc.remote.current != firstScape || !sc.sounding { pump(0.05) }
        }
        let ui = model.scapesUI
        model.page = .scapes
        ui.mode = .linear
        ui.marked = nil
        press(125)
        let all = sc.remote
        check("PAISAJES · ↓ marca uno", ui.marked != nil, "\(all.scapes.count) paisajes")
        if let m = ui.marked {
            let fav = all.scape(m)?.isFavorite ?? false
            press(1); let fav1 = sc.remote.scape(m)?.isFavorite ?? false; press(1)
            check("PAISAJES · S: estrella al marcado", fav1 != fav && (sc.remote.scape(m)?.isFavorite ?? false) == fav)
        }
        press(9); let view1 = ui.mode; press(9); let view2 = ui.mode; press(9)
        check("PAISAJES · V: Lineal → Red → Siguientes → Lineal", view1 == .network && view2 == .next && ui.mode == .linear)
        ui.mode = .next
        let nx = sc.remote.center.map { sc.remote.nexts(from: $0) } ?? []
        if let first = nx.first {
            press(18)
            for _ in 0..<60 where sc.remote.current != first.scape { pump(0.05) }
            check("PAISAJES · 1: lanza el primer siguiente", sc.remote.current == first.scape)
        } else {
            check("PAISAJES · 1: lanza el primer siguiente", false, "sin siguientes")
        }
        press(17, .shift)
        check("PAISAJES · ⇧T: panel de TRAVESÍA", ui.showTravel)
        press(2); let fromPanel = map.panel; press(36)
        check("PAISAJES · D: lista de origen y ⏎ lo elige", fromPanel == .list(.travelFrom) && map.panel == nil && sc.remote.travel?.from != nil)
        press(17, .shift)
        session.stopAll()
        model.page = .clips

        session.scapes.persist = false
        model.page = .scapes
        press(0); let genOn = model.generateUI.on
        press(18); let made = session.generator.items.count, mark0 = model.generateUI.marked
        press(125); let mark1 = model.generateUI.marked
        press(8); let routes = session.generator.routes.count
        check("GENERAR · A abre, 1 combina, ↓ marca y C busca caminos", genOn && made > 0 && mark0 != nil && mark1 != mark0 && routes > 0, "\(made) paisajes, \(routes) caminos")
        press(37)
        let wantedScape = session.generator.items.first { $0.id == mark1 }.map { session.scapes.scenes($0.scape) }
        func arrived() -> Bool { wantedScape.map { w in (0..<8).allSatisfy { (w[$0] < 0 ? nil : w[$0]) == session.playingSlot[$0].flatMap { $0 < 0 ? nil : $0 } } } ?? false }
        for _ in 0..<80 where !arrived() { pump(0.05) }
        check("GENERAR · L lanza justo el marcado", arrived(), "pedido \(wantedScape ?? []), marca \(mark1 ?? -1) → \(model.generateUI.marked ?? -1), suena \(session.playingSlot.map { $0 ?? -1 })")
        press(0)
        check("GENERAR · A vuelve a los tocados", !model.generateUI.on)
        session.stopAll()
        model.page = .clips

        // DOS PLATOS: otro tema en el B, la parrilla del B con el teclado, crossfader, curva, tonalidad y mashup.
        AppModel.mashupsDir = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-keys-test-mashups-\(CLI.stamp())")
        model.refreshSessions()
        let other = model.savedSessions.first { $0 != model.currentURL && $0.lastPathComponent.hasPrefix("night") }
            ?? model.savedSessions.first { $0 != model.currentURL }
        if let urlB = other, model.loadB(urlB), let b = model.deckPair.b {
            for _ in 0..<1200 where b.isBusy { pump(0.1) }
            let readyB = (0..<8).flatMap { t in (0..<8).map { SlotID(track: t, scene: $0) } }.filter { b.slot($0).status == .ready }.count
            check("PLATOS: tema en el B y a la vista", model.deck == 1 && readyB > 0, "\(urlB.lastPathComponent): \(readyB) clips listos")
            check("PLATOS: el B va al tempo del A", abs(b.bpm - session.bpm) < 0.01, "\(b.bpm) / \(session.bpm)")
            press(123, .shift); let deckA = model.deck; press(124, .shift)
            check("PLATOS · ⇧← / ⇧→: ver el plato A y el B", deckA == 0 && model.deck == 1)
            let qA = session.queuedSlot[0], pA = session.playingSlot[0]
            if let s0 = (0..<4).first(where: { b.slot(SlotID(track: 0, scene: $0)).status == .ready }) {
                press(KeyboardMap.block[s0][0])
                var launchedB = false
                for _ in 0..<40 where !launchedB { pump(0.05); launchedB = b.playingSlot[0] == s0 || b.queuedSlot[0] == s0 }
                check("PLATOS: con el B a la vista, la tecla del clip lanza el del B (no el del A)",
                      launchedB && session.queuedSlot[0] == qA && (session.playingSlot[0] == pA || session.playingSlot[0] == nil))
            }
            // Todas las páginas, sobre el plato elegido.
            b.scapes.replaceForTesting(scapes: [], moves: [])
            for _ in 0..<20 { pump(0.05) }
            b.scapes.captureNow()
            let onlyB = b.scapes.scapes.count == 1
            let countA = session.scapes.scapes.count
            model.page = .scapes
            press(125); let markB = model.scapesUI.marked; press(1)
            check("PLATO B · PAISAJES: la estrella cae en el suyo y el A no cambia",
                  onlyB && markB == b.scapes.scapes.first?.id && b.scapes.scapes.first?.favorite == true && session.scapes.scapes.count == countA)
            press(123, .shift); let clean = model.scapesUI.marked == nil && model.deck == 0; press(124, .shift)
            check("PLATO B · ⇧← ⇧→ también en PAISAJES, y lo marcado no pasa a la otra canción", clean && model.deck == 1)
            press(0); press(18)
            check("PLATO B · GENERAR combina los clips del B", !b.generator.items.isEmpty, "\(b.generator.items.count) en el B")
            press(0)
            check("PLATO B · ¿Y ahora? con la misma librería que el A", b.suggest.library === session.suggest.library)
            model.page = .pads
            for _ in 0..<60 where RemoteAdapter.drums(b).loading { pump(0.1) }
            let metroA = session.drums.metronome, metroB = b.drums.metronome
            press(16)
            let pair0 = model.deckPair
            check("PLATO B · PADS: el metrónomo que se enciende es el del B", b.drums.metronome != metroB && session.drums.metronome == metroA)
            press(16)
            let xfPads = pair0.crossfader
            press(124, .option)
            check("PLATO B · PADS: ⌥→ es del patrón, no del crossfader", pair0.crossfader == xfPads)
            model.page = .scratch
            if let t = (0..<8).first(where: { (b.playingSlot[$0] ?? -1) >= 0 }) {
                press(KeyboardMap.block[0][t])
                check("PLATO B · SCRATCH: coge el clip del B", b.scratch.armed?.track == t && session.scratch.armed == nil)
                press(123, .shift)
                check("PLATO B · al ir al A, el disco del B se suelta", b.scratch.armed == nil && model.deck == 0)
                press(124, .shift)
            }
            model.page = .clips
            press(48)
            if let c = (0..<4).first(where: { b.slot(SlotID(track: 1, scene: $0)).status == .ready }) {
                press(KeyboardMap.block[c][1])
                check("PLATO B · SELEC marca clips del B", model.selection.scenes[1] == c)
                model.selectDeck(0)
                check("SELEC se vacía al cambiar de canción", model.selection.isEmpty)
                model.selectDeck(1)
            }
            press(KeyboardMap.escape)
            // El tempo, de los dos.
            let bpm0 = session.bpm
            b.setBpm(bpm0 + 3); pump(0.1)
            check("PLATOS: cambiar el tempo desde el B lo cambia en los dos", abs(session.bpm - bpm0 - 3) < 0.01 && abs(b.bpm - session.bpm) < 0.01)
            session.setBpm(bpm0); pump(0.1)

            let pair = model.deckPair
            pair.auto.remember = false
            let m0 = pair.auto.mode, bars0 = pair.auto.bars
            press(36, .shift); let autoOn = pair.auto.on
            press(44, .shift); press(30, .shift)
            check("CROSSFADER SOLO · ⇧⏎ enciende, ⇧− cambia la manera y ⇧+ los compases", autoOn && pair.auto.mode != m0 && pair.auto.bars != bars0)
            press(36, .shift)
            pair.auto.setMode(m0); pair.auto.setBars(bars0)
            pair.setCrossfader(0.5)
            press(124, .option); let x1 = pair.crossfader; press(123, .option); press(123, .option, repeat: true); let x2 = pair.crossfader
            press(125, .option)
            check("PLATOS · ⌥→ / ⌥←: crossfader (mantenida, sigue) y ⌥↓ al centro",
                  abs(x1 - 0.55) < 1e-9 && abs(x2 - 0.45) < 1e-9 && pair.crossfader == 0.5, "0,5 → \(x1) → \(x2) → \(pair.crossfader)")
            let curve0 = pair.curve
            press(126, .option); let curve1 = pair.curve; press(126, .option)
            check("PLATOS · ⌥↑: curva del crossfader", curve1 != curve0 && pair.curve == curve0)
            let kc0 = pair.keyChoice
            press(126, .shift); let kc1 = pair.keyChoice; press(126, .shift); press(126, .shift)
            check("PLATOS · ⇧↑: tono de A, de B, intermedio", kc1 != kc0 && pair.keyChoice == kc0, "\(kc0) → \(kc1)")
            press(125, .shift); let decksPanel = map.panel; press(KeyboardMap.escape)
            check("PLATOS · ⇧↓: la lista de platos y mashups", decksPanel == .list(.decks) && map.panel == nil)
            press(49)
            for _ in 0..<80 where b.playingSlot.contains(where: { $0 != nil && $0 != -1 }) { pump(0.05) }
            check("PLATOS · espacio para los dos", !b.playingSlot.contains { $0 != nil && $0 != -1 })
            // C y D: de fondo o en la red.
            press(27, .shift); let cPanel = map.panel, cTarget = model.loadTarget; press(KeyboardMap.escape)
            check("PLATO C · ⇧' vacío: la lista, para cargarlo", cPanel == .list(.decks) && cTarget == 2 && map.panel == nil)
            let seen = model.deck
            check("PLATO C · cargado, entra de fondo y no cambia lo que se ve", model.loadExtra(2, urlB) && pair.extra(2)?.role == .background && model.deck == seen)
            for _ in 0..<1200 where pair.extra(2)?.session.isBusy ?? false { pump(0.1) }
            press(27, .shift); let onC = model.deck; press(123, .shift)
            check("PLATO C · ⇧' lo elige y ⇧← vuelve al A", onC == 2 && model.deck == 0)
            press(42, .shift)
            pump(0.3)
            check("PLATO C · ⇧Ç lanza un ritmo suyo", pair.extra(2)!.session.queuedSlot.contains { ($0 ?? -1) >= 0 } || pair.extra(2)!.session.playingSlot.contains { ($0 ?? -1) >= 0 },
                  "\(urlB.lastPathComponent): \(pair.extra(2)!.session.mix.map(\.name)) \(model.deckMessage ?? "")")
            press(42, .option); let netOn = pair.netOn
            pair.setNet([1, 0, 0, 0]); press(124, .option); let step = pair.net
            press(125, .option); let mid = pair.net
            check("RED · ⌥Ç entra, ⌥→ avanza hacia la siguiente y ⌥↓ todas", netOn && abs(step[1] - 0.05) < 1e-9 && mid[0] == mid[2] && mid[1] > 0.3)
            pair.setCrossfader(0.3)
            if model.currentURL != nil, let saved = model.saveMashup() {
                pair.setCrossfader(0.5)
                model.openMashup(saved)
                for _ in 0..<1200 where (model.deckPair.b?.isBusy ?? true) { pump(0.1) }
                check("PLATOS: mashup guardado y vuelto a abrir (B y crossfader)",
                      model.deckBURL == urlB && abs(model.deckPair.crossfader - 0.3) < 1e-9, saved.lastPathComponent)
                check("PLATOS: el mashup trae también el C, en la red", model.extraURLs[0] == urlB && pair.netOn && pair.net == mid, "\(pair.net)")
            } else {
                check("PLATOS: mashup guardado", false, model.deckMessage ?? "sin sesión A guardada")
            }
            press(42, .option); let bg = !pair.netOn; model.removeDeck(2)
            check("PLATO C: vuelve al fondo y se quita", bg && pair.extra(2) == nil && model.extraURLs[0] == nil && model.hasB)
            model.removeB()
            check("PLATOS: quitar el B vuelve al A", !model.hasB && model.deck == 0)
        } else {
            check("PLATOS: tema en el B", false, "no hay otra sesión guardada")
        }

        // Mac + iPad (⇧Ñ): a quién maneja el Launch Control, y JUNTOS (aquí sin iPad: no hace nada).
        press(41, .shift)
        check("⇧Ñ: panel Mac + iPad", map.panel == .link)
        press(20); let lc1 = model.controller.target; press(13); let lcA = model.controller.deck
        press(18); press(12)
        check("MAC + IPAD · 3 el iPad, W plato A, 1 automático, Q el que se ve",
              lc1 == .pad && lcA == .a && model.controller.target == .auto && model.controller.deck == .visible)
        press(0)
        check("MAC + IPAD · sin iPad, A no empieza nada", model.mirror.phase == .off)
        let linkIDs = ["auto", "mac", "pad", "visible", "a", "b", "theirs", "mine", "soundPad", "soundMac", "stop"]
        check("MAC + IPAD · todo con su tecla pintada", linkIDs.allSatisfy { map.label(.ui("link." + $0)) != nil } && map.label(.ui("link")) == "⇧Ñ")
        press(KeyboardMap.escape)
        check("MAC + IPAD · esc cierra", map.panel == nil)

        press(50, .shift); let tabletPanel = map.panel; press(KeyboardMap.escape)
        // Auriculares.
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
            check("AURICULARES · ⌃Ñ: 1-8 las columnas, − + volumen, A a la vez, Z X ajuste, W el aparato",
                  opened && two[0] && two[2] && !one[0] && one[2] && vol1 < vol0 && al1 != al0 && trim == -10 && model.outputs?.phonesUID == "" && (!other.isEmpty || model.outputs?.devices.isEmpty == true),
                  "\(opened) \(two) \(vol0) \(vol1) \(trim) \(other)")
            press(KeyboardMap.escape)
            let c = SlotID(track: 0, scene: 0)
            map.panel = .slot(c); press(4); let on = s.phonesSlot == c, quiet = !s.transportPlaying || s.playingSlot[0] != 0
            press(KeyboardMap.escape); press(41, .control); press(51)
            check("AURICULARES · H en el menú de un clip lo escucha suelto; ⌫ en el panel lo quita todo", on && quiet && s.phonesSlot == nil && !s.phonesTracks.contains(true), "\(on) \(quiet)")
            check("AURICULARES · todo con su tecla pintada", ["main", "phones", "vol-", "vol+", "align", "trim-", "trim+", "none", "track.0", "track.7"].allSatisfy { map.label(.ui("out." + $0)) != nil } && map.label(.ui("outputs")) == "⌃Ñ")
            press(KeyboardMap.escape)
        }

        // Ajustes y manual.
        do {
            let help = HoverHelp.shared, d0 = help.delay, on0 = help.on, sort0 = model.visibleSession.autoSort
            help.delay = 3
            press(50, .option); let opened = map.panel == .settings
            press(30); let d1 = help.delay; press(44); press(44); let d2 = help.delay
            press(0); let on1 = help.on; press(0)
            press(31); let sort1 = model.visibleSession.autoSort; press(31)
            check("AJUSTES · ⌥<: + y − la espera de la ayuda, A la apaga, O el orden", opened && d1 == 4 && d2 == 2 && on1 != on0 && help.on == on0 && sort1 != sort0 && model.visibleSession.autoSort == sort0,
                  "\(d1) \(d2)")
            check("AJUSTES · todo con su tecla pintada", ["help", "delay-", "delay+", "text-", "text+", "hints", "sort"].allSatisfy { map.label(.ui("set." + $0)) != nil } && map.label(.ui("settings")) == "⌥<")
            press(KeyboardMap.escape)
            help.delay = d0
            let page0 = model.page
            model.page = .clips
            model.openManual("tono"); let at0 = model.manual.at
            press(125); let at1 = model.manual.at; press(126); let at2 = model.manual.at
            press(KeyboardMap.escape)
            check("MANUAL · se abre por su apartado, ↓ ↑ pasan de uno a otro y esc vuelve", at0 == "tono" && at1 == "cuantizar" && at2 == "tono" && model.page == .clips, "\(at0) \(at1) \(at2)")
            model.page = page0
        }
        check("TABLETA · ⇧<: su panel", tabletPanel == .tablet && map.panel == nil && !model.tablet.on)

        // Letra: ⌘+ / ⌘− (menú Ver, y A+ / A− arriba).
        let t0 = LGTextScale.shared.user
        map.perform(.textBigger, model: model); let t1 = LGTextScale.shared.user
        map.perform(.textSmaller, model: model); let t2 = LGTextScale.shared.user
        LGTextScale.shared.set(t0)
        check("⌘+ / ⌘−: letra un 10 % más grande y vuelta", abs(t1 - min(2, t0 + 0.1)) < 0.001 && abs(t2 - t0) < 0.001,
              "\(t0) → \(t1) → \(t2)")
        check("A− / A+ con su tecla pintada", map.label(.textSmaller) == "⌘−" && map.label(.textBigger) == "⌘+")
        let help0 = HoverHelp.shared.on
        press(10, .shift); let help1 = HoverHelp.shared.on; press(10, .shift)
        check("⇧º: apaga y enciende la ayuda", help1 != help0 && HoverHelp.shared.on == help0 && map.label(.ui("help")) == "⇧º")
        map.showHints = hintsBefore
        UserDefaults.standard.set(suggestBefore, forKey: "suggestPanel")

        let fails = results.filter { !$0.1 }.count
        print("\(results.count - fails)/\(results.count) comprobaciones")
        return fails == 0 ? 0 : 1
    }
}
