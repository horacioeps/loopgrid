import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// `ui-snapshot SESION.json SALIDA.png [--size 1200x800] [--fx N] [--sort] [--arm P,E] [--slice P,E]
/// [--pads [--kit NOMBRE] [--lesson N] [--notes] [--rain]] [--scapes [--n N] [--many N] [--lineal|--red]
/// [--focus N] [--travel [--interp N] [--intensity X]] [--morph] [--link] [--light]] [--panel fx:N|tono|cuantizar|sesion|selec|menu|slot:P,E|bancos|lecciones|desde|platos] [--deck-b SESION.json [--xf X]]`:
/// draws the window in memory, without
/// showing it. To check the interface without opening anything on top of what is in use.
enum UISnapshot {
    static func run(_ rest: [String]) throws -> Int32 {
        let pos = CLI.positional(rest)
        guard pos.count >= 2 else { throw CLI.usage }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        // The LANDSCAPES in the capture neither read nor overwrite the real ones.
        LandscapeRecorder.directory = FileManager.default.temporaryDirectory.appendingPathComponent("loopgrid-snapshot-paisajes-\(CLI.stamp())")
        let model = AppModel(options: LaunchOptions(["--open", pos[0], "--silent", "--offscreen"]))
        let end = Date().addingTimeInterval(120)
        // Wait until everything is loaded (the model's timer drains the events).
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } while model.session.isBusy && Date() < end

        // --sort: sort the columns by density before drawing.
        // --bars N, --level 0-2, --part NOMBRE: filters.
        if let b = CLI.option(rest, "--bars").flatMap(Int.init) { model.session.filterWanted.bars = b }
        if let l = CLI.option(rest, "--level").flatMap(Int.init) { model.session.filterWanted.level = GridFilter.Level(rawValue: l) }
        if let p = CLI.option(rest, "--part") { model.session.filterWanted.part = p }
        if rest.contains("--sort") { print("sorted by density: \(model.session.sortByDensity() ?? -1) cells moved") }
        // --select "1,1 3,2": cells marked in SELECT (track,scene, from 1).
        for cell in (CLI.option(rest, "--select") ?? "").split(separator: " ") {
            let v = cell.split(separator: ",").compactMap { Int($0) }
            if v.count == 2 { model.toggleSelect(SlotID(track: v[0] - 1, scene: v[1] - 1)) }
        }

        // --auto: AUTO on (without saving anything learned), with 4 stars.
        if rest.contains("--auto") {
            model.session.auto.learning = false
            model.session.auto.seed = 1
            model.session.auto.start()
            model.session.auto.nudge(1)
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            model.session.auto.rate(4)
        }
        // --fx N: the effects panel of track N (1-8) instead of the window.
        let fxTrack = CLI.option(rest, "--fx").flatMap(Int.init)
        if let t = fxTrack {
            model.session.setEffect(t - 1, slot: 0, kind: .distortion)
            model.session.setEffectAmount(t - 1, slot: 0, amount: 0.35)
            model.session.setEffectAmount(t - 1, slot: 1, amount: 0.7)
        }
        // --arm P,E: armed cell (track and scene from 1); --slice P,E: its slices on the pads.
        func slot(_ name: String) -> SlotID? {
            guard let v = CLI.option(rest, name)?.split(separator: ","), v.count == 2, let t = Int(v[0]), let s = Int(v[1]) else { return nil }
            return SlotID(track: t - 1, scene: s - 1)
        }
        if let id = slot("--slice") {
            model.session.drums.arm(id)
            model.session.drums.sliceArmed()
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } while model.session.drums.loading && Date() < end
        }
        if let id = slot("--arm") { model.session.drums.arm(id) }
        // --pads: the PADS page with an example pattern (and --lesson N: with that lesson; --notes: NOTES mode;
        // --rain: the lesson as rain).
        // --text 1.5: text at 150 % (A+), only for the capture.
        let textBefore = LGTextScale.shared.user
        defer { LGTextScale.shared.set(textBefore) }
        if let v = CLI.option(rest, "--text").flatMap(Double.init) { LGTextScale.shared.set(v) }
        let rainBefore = model.player.rain
        defer { model.player.rain = rainBefore }
        let scapeDefaults = ["scapesMode", "scapesMorph"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (k, v) in scapeDefaults { UserDefaults.standard.set(v, forKey: k) } }
        if rest.contains("--pads") {
            model.page = .pads
            let d = model.session.drums
            if let k = CLI.option(rest, "--kit") { d.selectKit(k) } else { d.ensureKit() }
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } while d.loading && Date() < end
            if rest.contains("--rain") { model.player.rain = true }
            for s in [0, 4, 8, 12] { d.toggleStep(s, pad: 0) }
            for s in [4, 12] { d.toggleStep(s, pad: 2) }
            for s in stride(from: 0, to: 16, by: 2) { d.toggleStep(s, pad: 6) }
            if let l = CLI.option(rest, "--lesson").flatMap(Int.init) {
                d.startLesson(l)
                RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            }
            if rest.contains("--notes") { model.player.mode = .notes; model.player.notesPad = 0 }
        }
        // --scratch P,E: the SCRATCH page with the clip of track P and scene E (1-8), playing.
        if let v = CLI.option(rest, "--scratch")?.split(separator: ","), v.count == 2, let t = Int(v[0]), let e = Int(v[1]) {
            let id = SlotID(track: t - 1, scene: e - 1)
            model.session.launch(id)
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            model.openScratch(id)
        }
        // --suggest [--index F]: with the "What next?" strip open (and that index's library).
        if rest.contains("--suggest") {
            SuggestStrip.forceOpen = true
            let library = SampleLibrary(sessionDirs: [], folders: [])
            library.use(SampleIndex.load(CLI.option(rest, "--index").map { URL(fileURLWithPath: $0) } ?? SampleIndex.defaultURL))
            model.session.suggest.library = library
            if let scene = CLI.option(rest, "--scene").flatMap(Int.init) { model.session.launchScene(scene - 1) }
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            model.session.suggest.refresh()
        }
        // --scapes [--n N] [--lineal|--red] [--link] [--light]: the LANDSCAPES page with N real landscapes (the
        // scenes are launched one by one, saved, it returns to the first and stars are marked);
        // appears in "Next" (--lineal: the list; --red: the force-directed Net, and with --focus N, that one in focus);
        // --link: with a transition's reason open (in Linear); --light: only the page, in
        // light mode (like the iPad with the system in light).
        var scapesOnly = false
        if rest.contains("--scapes") {
            let s = model.session, sc = s.scapes
            func ready(_ t: Int, _ e: Int) -> Bool { s.slot(SlotID(track: t, scene: e)).status == .ready }
            func waitSounding(_ ok: () -> Bool) {
                let end = Date().addingTimeInterval(8)
                repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } while !ok() && Date() < end
            }
            // As when composing: tracks come in one by one, a clip changes, another is removed…
            let tracks = (0..<SessionController.tracks).filter { ready($0, 0) }
            var steps: [[(Int, Int?)]] = tracks.prefix(4).map { [($0, 0)] }
            if let t = tracks.first, let e = (1..<SessionController.scenes).first(where: { ready(t, $0) }) { steps.append([(t, e)]) }
            if tracks.count > 1 { steps.append([(tracks[1], nil)]) }
            if tracks.count > 4 { steps.append([(tracks[4], 0), (tracks[1], 0)]) }
            if tracks.count > 2, let e = (1..<SessionController.scenes).first(where: { ready(tracks[2], $0) }) { steps.append([(tracks[2], e)]) }
            let n = CLI.option(rest, "--n").flatMap(Int.init) ?? steps.count
            for (i, step) in steps.prefix(n).enumerated() {
                for (t, e) in step { if let e { s.launch(SlotID(track: t, scene: e)) } else { s.stopTrack(t) } }
                waitSounding { step.allSatisfy { s.playingSlot[$0.0] == $0.1 } }
                sc.captureNow()
                if i == 3, let id = sc.current { sc.toggleStar(id) }
            }
            // Back to the third (transition lived backwards), with 4★ as if they came from AUTO.
            if sc.scapes.count > 2 {
                sc.launch(sc.scapes[2].id)
                waitSounding { sc.sounding && s.queuedSlot.allSatisfy { $0 == nil } }
                sc.captureNow()
                sc.rated(4)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            _ = sc.currentLinks()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))
            print("landscapes: \(sc.scapes.count) · transitions: \(sc.currentLinks().map { "#\($0.a)→#\($0.b) \($0.score)\($0.lived > 0 ? " played" : "")" }.joined(separator: ", "))")
            if let l = sc.currentLinks().first(where: { $0.lived > 0 }) { print("reason #\(l.a)→#\(l.b): \(l.reason)") }
            // --prepared: the ones the song comes with ready-made, instead of the played ones.
            if rest.contains("--prepared") {
                sc.replaceForTesting(scapes: [], moves: [])
                sc.prepareNow()
                RunLoop.main.run(until: Date().addingTimeInterval(2))
            }
            // --many N: N invented landscapes with the session's clips (random combinations, with
            // a fixed seed), chained as if played one after another: to see the big Net.
            if let many = CLI.option(rest, "--many").flatMap(Int.init), many > 0 { fillScapes(s, count: many) }
            let red = rest.contains("--red")
            model.scapesUI.mode = rest.contains("--lineal") ? .linear : red ? .network : .next
            // --focus N: launches the Nth landscape (from 1): appears in the center of "Next"; in the Net, in focus.
            var focus: Int?
            if let f = CLI.option(rest, "--focus").flatMap(Int.init), sc.scapes.indices.contains(f - 1) {
                focus = sc.scapes[f - 1].id
                if red { model.scapesUI.focus = focus }
                if sc.launch(sc.scapes[f - 1].id) { waitSounding { sc.sounding && s.queuedSlot.allSatisfy { $0 == nil } } }
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                print("at the center: landscape \(f) (current \(sc.current.map(String.init) ?? "none"), playing \(sc.sounding))")
            }
            // --travel: JOURNEY from the first to the last (or up to the --focus one).
            if rest.contains("--travel"), let a = sc.scapes.first, let b = sc.scapes.last {
                let interp = CLI.option(rest, "--interp").flatMap(Int.init).flatMap(RemoteTravel.Interp.init(rawValue:)) ?? .fade
                sc.travel.configure(from: a.id, to: focus ?? b.id, bars: 2,
                                    intensity: CLI.option(rest, "--intensity").flatMap(Double.init) ?? 0.3, interp: interp)
                let until = Date().addingTimeInterval(20)
                repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } while sc.travel.searching && Date() < until
                if let r = sc.travel.plan?.result {
                    print("journey #\(a.id)→#\(r.path.last?.id ?? -1): \(r.path.count) steps (\(r.generated) new), barrier \(r.barrierScore) at step \(r.barrier), direct \(r.direct), \(r.nodes) nodes")
                }
                model.scapesUI.showTravel = true
            }
            // --morph: MORPHING up to the last (or the --focus one), at 4 bars per step, capture taken midway.
            if rest.contains("--morph"), let b = sc.scapes.last {
                RemoteAdapter.apply(RemoteTravel.morphBars(4), to: model.session)
                sc.morph(focus.flatMap { f in sc.scapes.first { $0.id == f && $0.id != sc.current }?.id } ?? b.id)
                RunLoop.main.run(until: Date().addingTimeInterval(4))
                print("morphing: \(sc.travel.plan?.scenes.count ?? 0) steps, crossfader \(sc.travel.fader.map { String(format: "%.2f", $0) } ?? "-")")
            }
            if rest.contains("--link") { model.scapesUI.selected = sc.currentLinks().first(where: { $0.lived > 0 })?.id }
            model.page = .scapes
            scapesOnly = rest.contains("--light")
        }
        // --deck-b SESION.json [--xf 0.3]: TWO DECKS, with that session on deck B and in view.
        if let b = CLI.option(rest, "--deck-b") {
            model.loadB(URL(fileURLWithPath: b))
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } while (model.deckPair.b?.isBusy ?? false) && Date() < end
            if let x = CLI.option(rest, "--xf").flatMap(Double.init) { model.deckPair.setCrossfader(x) }
        }
        // --deck-c S, --deck-d S (with "net:" in front, on the Net) [--net x,y]: decks C and D.
        for (d, o) in [(2, "--deck-c"), (3, "--deck-d")] {
            guard let v = CLI.option(rest, o) else { continue }
            let net = v.hasPrefix("net:")
            model.loadExtra(d, URL(fileURLWithPath: net ? String(v.dropFirst(4)) : v), role: net ? .net : .background)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } while (model.deckPair.extra(d)?.session.isBusy ?? false) && Date() < end
        }
        if let v = CLI.option(rest, "--net")?.split(separator: ",").compactMap({ Double($0) }), v.count == 2 { model.deckPair.setNet(point: SIMD2(v[0], v[1])) }
        // --news: the WHAT'S NEW page. --generate: LANDSCAPES › Generate, with everything searched. --play "1:1134 2:2": sequence or clip per track.
        if rest.contains("--news") { model.page = .news }
        // --manual APARTADO: the MANUAL page at that section.
        if let m = CLI.option(rest, "--manual") { model.openManual(m) }
        // --wiring: CONNECTIONS with this Mac's; --wiring demo: with invented devices.
        if rest.contains("--wiring") {
            model.page = .wiring
            WiringModel.probe = true
            if CLI.option(rest, "--wiring") == "demo" { model.wiring.demo() } else { model.wiring.appear() }
            RunLoop.main.run(until: Date().addingTimeInterval(4))
        }
        for p in (CLI.option(rest, "--play") ?? "").split(separator: " ") {
            let v = p.split(separator: ":").map(String.init)
            guard v.count == 2, let t = Int(v[0]), let e = Int(v[1]) else { continue }
            if let q = ColumnSequence(text: v[1]) { model.session.sequences.start(q, track: t - 1) } else { model.session.launch(SlotID(track: t - 1, scene: e - 1)) }
        }
        _ = model.session.sequences.suggestions(0) // asks to measure the clips
        RunLoop.main.run(until: Date().addingTimeInterval(rest.contains("--play") ? 4 : 0.2))
        // --fade P,E: fundido a medias hacia ese clip. --degree P,E,G: ese clip, movido G grados.
        if let id = slot("--fade") {
            model.session.clipMorph.morph(to: id)
            RunLoop.main.run(until: Date().addingTimeInterval(4))
        }
        if let v = CLI.option(rest, "--degree")?.split(separator: ",").compactMap({ Int($0) }), v.count == 3 {
            model.session.setDegree(v[2], for: SlotID(track: v[0] - 1, scene: v[1] - 1))
        }
        if rest.contains("--generate") {
            model.page = .scapes
            model.generateUI.on = true
            model.session.generator.seed = 7
            model.performGenerate("gen.kind.0")
            model.performGenerate("gen.routes")
        }
        // --arrange: LANDSCAPES › Arrange (its saved arrangement, or five landscapes put one after another). --library songs|map|combine.
        if rest.contains("--arrange") {
            model.page = .scapes
            model.generateUI.arrange = true
            let a = model.session.arranger
            a.persist = false
            if a.blocks.isEmpty { a.suggest(); a.go(5) } else { a.suggest() }
        }
        if let v = CLI.option(rest, "--library") {
            model.page = .library
            model.library.view = LibraryModel.View(rawValue: v) ?? .songs
            model.library.appear(model)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } while (model.library.loading || model.library.combining || model.library.map.songs.isEmpty) && Date() < end
            if v == "map", let s = model.library.song { model.library.clip = model.library.map.clips(s).first?.path }
        }
        // --panel fx:N | tono | cuantizar | sesion: the window with that panel open on top.
        let panelBefore = KeyboardMap.shared.panel
        defer { KeyboardMap.shared.panel = panelBefore }
        if let v = CLI.option(rest, "--panel") {
            switch v {
            case "tono": KeyboardMap.shared.toggle(.tonic)
            case "sample": KeyboardMap.shared.toggle(.sample)
            case "ajustes": KeyboardMap.shared.toggle(.settings)
            case "auriculares":
                model.session.setPhones(1, true)
                model.toggleListen(SlotID(track: 0, scene: 1))
                KeyboardMap.shared.toggle(.outputs)
            case "cuantizar": KeyboardMap.shared.toggle(.quantum)
            case "sesion": KeyboardMap.shared.toggle(.session, model: model)
            case "selec": KeyboardMap.shared.toggle(.select)
            case "menu": KeyboardMap.shared.toggle(.clipPick)
            case "bancos": KeyboardMap.shared.toggle(.list(.kit), model: model)
            case "lecciones": KeyboardMap.shared.toggle(.list(.lesson), model: model)
            case "desde": KeyboardMap.shared.toggle(.list(.travelFrom), model: model)
            case "ipad": KeyboardMap.shared.toggle(.link)
            case "compartir": KeyboardMap.shared.toggle(.share, model: model)
            case "tableta":
                model.tablet.remember = false
                model.tablet.setOn(true, port: 0)
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                KeyboardMap.shared.toggle(.tablet)
            case "platos": KeyboardMap.shared.toggle(.list(.decks), model: model)
            default:
                if v.hasPrefix("fx:"), let n = Int(v.dropFirst(3)) { KeyboardMap.shared.toggle(.fx(n - 1)) }
                if v.hasPrefix("seq:"), let n = Int(v.dropFirst(4)) {
                    KeyboardMap.shared.openSequence(n - 1, session: model.session)
                    KeyboardMap.shared.seqDraft = [0, 0, 2, 3]
                }
                // slot:P,E: the menu of the clip of track P and scene E (from 1).
                let c = v.dropFirst(5).split(separator: ",").compactMap { Int($0) }
                if v.hasPrefix("slot:"), c.count == 2 { KeyboardMap.shared.panel = .slot(SlotID(track: c[0] - 1, scene: c[1] - 1)) }
            }
        }
        // --keys on|off: with shortcuts visible or hidden. --light-window: the window in light mode.
        let hintsBefore = KeyboardMap.shared.showHints
        defer { KeyboardMap.shared.showHints = hintsBefore }
        if let v = CLI.option(rest, "--keys") { KeyboardMap.shared.showHints = v == "on" }
        let root: AnyView = scapesOnly
            ? AnyView(ScapesPage(model: model, session: model.session, scapes: model.session.scapes).padding(12)
                .frame(minWidth: 1100, minHeight: 780)
                .background(Color.lgShade(0.07)).preferredColorScheme(.light))
            : fxTrack.map { AnyView(FXPanel(session: model.session, fine: model.session.fine, track: $0 - 1)) } ?? AnyView(ContentView(model: model))
        let hosting = NSHostingView(rootView: root)
        var size = hosting.fittingSize
        if let s = CLI.option(rest, "--size")?.split(separator: "x"), s.count == 2, let w = Double(s[0]), let h = Double(s[1]) {
            size = CGSize(width: w, height: h)
        }
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scapesOnly || rest.contains("--light-window") ? .aqua : .darkAqua)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        // --cpu N: the cost of drawing the running window, for N seconds. It is on screen (else macOS does not draw it),
        // almost transparent and without grabbing the mouse. --bar-fps N: the clips' progress bar at that rate.
        if let secs = CLI.option(rest, "--cpu").flatMap(Double.init) {
            ClipProgressBar.fps = CLI.option(rest, "--bar-fps").flatMap(Double.init) ?? ClipProgressBar.fps
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            window.setFrameOrigin(NSScreen.main?.visibleFrame.origin ?? .zero)
            window.orderFrontRegardless()
            hosting.rootView = hosting.rootView
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            func used() -> Double {
                var r = rusage()
                getrusage(RUSAGE_SELF, &r)
                return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
            }
            let t0 = Date(), u0 = used()
            RunLoop.main.run(until: t0.addingTimeInterval(secs))
            print(String(format: "CPU %.1f %% · bar at %.0f per second · %d playing", 100 * (used() - u0) / Date().timeIntervalSince(t0), ClipProgressBar.fps,
                         model.session.playingSlot.compactMap { $0 }.count))
            window.orderOut(nil)
        }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return 1 }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pos[1]))
        print("snapshot \(Int(size.width))x\(Int(size.height)) → \(pos[1])")
        return 0
    }

    /// `--many N`: invented landscapes with the loaded clips (each track, nothing or one of its clips),
    /// chained from first to last and some revisited.
    static func fillScapes(_ s: SessionController, count: Int) {
        var rng: UInt64 = 0x5EED
        func next(_ n: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Int((rng >> 33) % UInt64(max(1, n)))
        }
        let clips: [[(Int, String, String, Double?)]] = (0..<SessionController.tracks).map { t in
            (0..<SessionController.scenes).compactMap { sc in
                let info = s.slot(SlotID(track: t, scene: sc))
                guard info.status == .ready, let p = info.path else { return nil }
                return (sc, p.precomposedStringWithCanonicalMapping, SlotInfo.displayName(info.name), info.analysis?.onsetsPerBeat)
            }
        }
        var list: [Landscape] = []
        var seen = Set<[String?]>()
        var current: [Int?] = (0..<SessionController.tracks).map { _ in nil }
        var guardCount = 0
        while list.count < count && guardCount < count * 50 {
            guardCount += 1
            // As when composing: changes one or two tracks relative to the previous one.
            for _ in 0..<(1 + next(2)) {
                let t = next(SessionController.tracks)
                guard !clips[t].isEmpty else { continue }
                current[t] = next(4) == 0 ? nil : next(clips[t].count)
            }
            let parts: [Landscape.Part?] = (0..<SessionController.tracks).map { t in
                current[t].map { Landscape.Part(path: clips[t][$0].1, name: clips[t][$0].2, density: clips[t][$0].3) }
            }
            let sig = parts.map { $0?.path }
            guard parts.contains(where: { $0 != nil }), !seen.contains(sig) else { continue }
            seen.insert(sig)
            let id = list.count + 1
            list.append(Landscape(id: id, parts: parts, bpm: s.bpm, key: s.key.short, fx: 0, stars: next(9) == 0 ? 4 : 0,
                                  favorite: next(15) == 0, first: Date(), seen: 1, source: "mano"))
        }
        var moves: [LandscapeMove] = []
        for i in 1..<max(1, list.count) { moves.append(LandscapeMove(from: list[i - 1].id, to: list[i].id, count: 1, last: Date())) }
        for _ in 0..<(list.count / 6) {
            let a = next(list.count), b = next(list.count)
            if a != b { moves.append(LandscapeMove(from: list[a].id, to: list[b].id, count: 1 + next(3), last: Date())) }
        }
        s.scapes.replaceForTesting(scapes: list, moves: moves)
        print("made-up landscapes: \(list.count), played transitions: \(moves.count), possible: \(s.scapes.currentLinks().filter { $0.lived == 0 }.count)")
    }
}
