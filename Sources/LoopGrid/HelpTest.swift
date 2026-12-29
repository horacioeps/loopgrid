import AppKit
import LoopGridCore
import LoopGridPadsUI
import SwiftUI

/// `help-test [SESION.json] [--png GLOBO.png]`: the help bubble. Paints the window off screen,
/// feeds it a simulated mouse (the real one doesn't move) and checks which controls have help and when.
/// AppKit brings windows shown off screen back onto it; this one stays where it is put.
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    /// For SwiftUI it is visible and in front: otherwise it ignores the mouse.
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

        // AUTO on (without saving what it learns) so its buttons show, and an empty cell: memory only.
        model.session.auto.learning = false
        model.session.auto.start()
        model.session.clear(SlotID(track: 7, scene: 7))
        let help = HoverHelp.shared
        help.evenInBackground = true
        let size = CGSize(width: 1500, height: 900)
        let host = NSHostingView(rootView: LoopGridRoot(model: model).environment(\.controlActiveState, .key))
        let window = OffscreenWindow(contentRect: NSRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.acceptsMouseMovedEvents = true
        // Transparent and mouseless: it isn't seen and doesn't disturb what is being done on the Mac.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        pump(1)
        // SwiftUI only follows the mouse after seeing it enter the window.
        if let e = NSEvent.enterExitEvent(with: .mouseEntered, location: NSPoint(x: 2, y: 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: host.trackingAreas.first.map { unsafeBitCast($0, to: Int.self) } ?? 0, userData: nil) {
            host.mouseEntered(with: e)
        }

        /// The mouse, at a point of the window (and downwards, as in the screenshot).
        func move(_ x: CGFloat, _ y: CGFloat) {
            let p = CGPoint(x: x, y: host.bounds.height - y)
            guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            host.mouseMoved(with: e)
        }
        /// Goes over the whole window and notes each distinct help and where it is.
        /// Helps that lead to no section of the manual, in the last pass.
        var badTopics: Set<String> = []
        func sweep() -> [String: CGPoint] {
            var found: [String: CGPoint] = [:]
            badTopics = []
            for y in stride(from: CGFloat(6), to: host.bounds.height, by: 10) {
                for x in stride(from: CGFloat(6), to: host.bounds.width, by: 17) {
                    move(x, y)
                    if let h = help.hovered, found[h] == nil {
                        found[h] = CGPoint(x: x, y: y)
                        if help.hoveredTopic.flatMap(ManualBook.shared.section) == nil { badTopics.insert("\(help.hoveredTopic ?? "no section"): \(h.prefix(50))") }
                    }
                }
                pump(0.001)
            }
            return found
        }
        help.mouse = { CGPoint(x: -20_000, y: -20_000) }

        // The manual: no repeated or empty sections, and with all those the code asks for.
        let book = ManualBook.shared, ids = book.sections.map(\.id)
        check("manual: it reads, with a table of contents and no repeated sections", book.chapters.count > 10 && Set(ids).count == ids.count, "\(book.chapters.count) chapters, \(ids.count) sections")
        let empty = book.sections.filter { $0.blocks.isEmpty }.map(\.id)
        check("manual: no empty section", empty.isEmpty, "\(empty)")

        let pages: [(String, AppModel.Page, [String])] = [
            ("CLIPS", .clips, ["Play:", "Stops all tracks", "Session tempo", "Slower: lowers the tempo", "Session key", "Quantize:", "M (mute)", "S (solo)",
                               "This track's effects", "Launches scene 1", "Stops this track", "Master", "AUTO (0)", "Drop", "Click: launch it", "Empty cell",
                               "LANDSCAPES:", "WHAT'S NEW:", "CONNECTIONS:", "Share what", "Voice commands", "Larger text"]),
            ("PADS", .pads, ["Sound kit", "Metronome", "Swing", "REPEAT", "LOOP", "Clears the whole", "Lessons"]),
            ("LANDSCAPES", .scapes, ["New combinations", "All the landscapes on a map", "Help is on", "Song A:"]),
            ("LIBRARY", .library, ["The sheet of each song", "Choose this song", "Listens to this clip alone", "Which stretch of the original", "The whole original"]),
            ("WHAT'S NEW", .news, ["Mark as tried", "Ticks or unticks"]),
            ("CONNECTIONS", .wiring, ["This Mac:", "The sound comes out here", "The color of the lines"]),
            ("MANUAL", .manual, ["Goes to the section", "Searches for words", "Goes back to the page"]),
        ]
        var where_: [String: CGPoint] = [:]
        for (name, page, want) in pages {
            model.page = page
            pump(0.6)
            let f = sweep()
            if page == .clips { where_ = f }
            let missing = want.filter { w in !f.keys.contains { $0.contains(w) } }
            check("\(name): the controls have help", missing.isEmpty, missing.isEmpty ? "\(f.count) different help texts" : "missing \(missing) of \(f.count)")
            let bad = badTopics.sorted()
            check("\(name): each bubble leads to a section of the manual", bad.isEmpty, bad.prefix(4).joined(separator: " | "))
            if rest.contains("--list") { f.keys.sorted().forEach { print("      \($0)") } }
        }
        model.page = .clips
        pump(0.6)

        // The indicators, not only the buttons; and with clones, their selector.
        let signs = ["Key: the note", "Quantize: what you launch waits", "Where the music is", "How hard the sound is for the Mac", "How loud", "Progress bar", "Filter by bars", "Filters: choose", "Filter by intensity", "Only the softest", "The parts of the song", "A scene is a row",
                     "The AUTO row"] + (model.session.variantLabels.isEmpty ? [] : ["Clips with a colored tag", "Real: the sound", "Near clone:", "Similar clone:", "Free clone:", "Playing: "])
        let silent = signs.filter { w in !where_.keys.contains { $0.contains(w) } }
        check("CLIPS: the signs and meters are explained too", silent.isEmpty, silent.isEmpty ? "\(signs.count)" : "missing \(silent)")

        // The panels: each row with its own.
        for (name, panel, want) in [("session", KeyboardMap.Panel.session, ["Starts an empty session", "Sorts all columns once", "Opens this saved session"]),
                                    ("a clip's menu", .slot(SlotID(track: 0, scene: 0)), ["Choose an audio file", "Removes the clip", "Moves the clip up"]),
                                    ("effects", .fx(0), ["Reverb:", "How much effect", "Removes the effect"]),
                                    ("share", .share, ["Uploads the video", "The video comes out vertical"]),
                                    ("headphones", .outputs, ["Where the main sound comes out", "Sends this column", "the speakers wait for it", "Turns the headphones up"]),
                                    ("sample", .sample, ["Records. With the music", "How long the recording is", "Which column the recording", "What comes in through"]),
                                    ("settings", .settings, ["The bubble takes longer", "Larger text", "always goes from less to more intensity"])] {
            KeyboardMap.shared.panel = panel
            pump(0.5)
            let f = sweep()
            let missing = want.filter { w in !f.keys.contains { $0.contains(w) } }
            check("Panel \(name): each row has help", missing.isEmpty, missing.isEmpty ? "" : "missing \(missing)")
            check("Panel \(name): each bubble leads to a section of the manual", badTopics.isEmpty, badTopics.sorted().prefix(4).joined(separator: " | "))
            if rest.contains("--list") { f.keys.sorted().forEach { print("      \($0)") } }
        }
        KeyboardMap.shared.panel = nil
        pump(0.4)

        // The LANDSCAPES Net: not only buttons, also landscapes, lines, legend and background.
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
        let want = ["The step between #", "Landscape #", "The map.", "Solid line", "The color of each frame"]
        let none = want.filter { w in !red.keys.contains { $0.contains(w) } }
        check("Net: landscapes, lines, legend and background are explained", none.isEmpty, none.isEmpty ? "\(red.count) different help texts" : "missing \(none) of \(red.count)")
        // Arrange, with blocks, and the other two views of the LIBRARY.
        model.scapesUI.mode = mode
        s.arranger.persist = false
        s.arranger.use([])
        s.arranger.suggest(); s.arranger.go(3)
        model.generateUI.arrange = true
        func looks(_ name: String, _ want: [String]) {
            pump(1)
            let f = sweep(), missing = want.filter { w in !f.keys.contains { $0.contains(w) } }
            check("\(name): the controls have help that leads to the manual", missing.isEmpty && badTopics.isEmpty, missing.isEmpty ? "\(f.count) different help texts \(badTopics.sorted().prefix(3))" : "missing \(missing) of \(f.count)")
        }
        looks("Arrange", ["Plays the arrangement", "What LoopGrid would put next", "Click: choose it", "Adds it,", "Undoes the last change"])
        model.generateUI.arrange = false
        s.arranger.use([])
        model.page = .library
        model.library.view = .map
        looks("LIBRARY · Map", ["Most alike:", "the clips of other songs that sound most like"])
        model.library.view = .combine
        let ready = Date().addingTimeInterval(20)
        repeat { pump(0.2) } while (model.library.combining || model.library.combos.isEmpty) && Date() < ready
        looks("LIBRARY · Combine", ["The song to combine it with", "Listens to four bars", "From 0 to 100", "Saves a new session"])
        model.library.view = .songs
        model.page = .clips
        pump(0.6)

        // The “Help” button: off, nothing shows; on again, it comes back.
        let wasOn = help.on, delayBefore = help.delay
        help.delay = 3
        defer { help.delay = delayBefore }
        help.on = false
        if let m = where_.first(where: { $0.key.hasPrefix("M (mute)") })?.value {
            move(2, 2); pump(0.1); move(m.x, m.y); pump(3.4)
            check("help off: no bubble comes out", help.shown == nil, help.shown ?? "")
        }
        help.on = true
        defer { help.on = wasOn }

        // When it appears and when it goes away.
        guard let mute = where_.first(where: { $0.key.hasPrefix("M (mute)") })?.value,
              let clip = where_.first(where: { $0.key.contains("Click: launch it") })?.value else {
            print("no controls to test the timing on")
            return 1
        }
        move(2, 2); pump(0.1)
        move(mute.x, mute.y)
        pump(2.6); let early = help.shown
        pump(0.7); let late = help.shown
        check("it comes out after 3 s, not before", early == nil && late?.hasPrefix("M (mute)") == true, late ?? "nothing")
        check("the bubble does not take the focus", NSApp.windows.filter { $0 is NSPanel && $0.isVisible }.allSatisfy { !$0.isKeyWindow })
        // Towards the link: passing over another control the bubble waits; inside it, it stays.
        move(clip.x, clip.y); pump(0.25)
        check("on the way to the link, the bubble waits", help.shown?.hasPrefix("M (mute)") == true)
        let frame = help.panelFrame ?? .zero
        help.mouse = { CGPoint(x: frame.midX, y: frame.minY + 12) }
        pump(3.5)
        check("with the mouse on the bubble, it stays (and the one underneath does not come out)", help.shown?.hasPrefix("M (mute)") == true && help.shownTopic == "mezclador", help.shown ?? "nothing")
        let opened = help.click(at: CGPoint(x: 40, y: 12))
        check("the link opens the manual at its section", opened && model.page == .manual && model.manual.at == "mezclador" && help.shown == nil)
        pump(0.5)
        model.performManual("manual.back")
        check("and “Back” leaves you where you were", model.page == .clips)
        help.mouse = { CGPoint(x: -20_000, y: -20_000) }
        pump(0.5)
        move(2, 2); pump(0.1); move(mute.x, mute.y); pump(3.3)
        check("click on the bubble outside the link: it only goes away", help.shown != nil && !help.click(at: CGPoint(x: 40, y: 60)) && help.shown == nil && model.page == .clips)
        // The delay, whichever is chosen.
        help.delay = 5
        move(2, 2); pump(0.1); move(mute.x, mute.y); pump(4.5)
        let at4 = help.shown; pump(0.9)
        check("with 5 s in Settings, it comes out after 5", at4 == nil && help.shown != nil)
        help.changeDelay(by: 1); let up = help.delay; help.changeDelay(by: -1); help.changeDelay(by: -1); help.changeDelay(by: -1)
        check("− and + change the wait and it is remembered", up == 7 && help.delay == 3 && UserDefaults.standard.double(forKey: "hoverDelay") == 3, "\(up) \(help.delay)")
        move(2, 2); pump(0.6); move(mute.x, mute.y); pump(3.3)
        move(clip.x, clip.y); pump(0.8)
        check("when you go to another control, it goes away", help.shown == nil)
        pump(3.2)
        check("and after 3 s the other one's comes out", help.shown?.contains("Click: launch it") == true, help.shown ?? "nothing")
        help.cancel(); pump(3.3)
        check("when you click it goes away and does not come back until you enter again", help.shown == nil)
        move(2, 2); pump(0.1); move(mute.x, mute.y); pump(1); move(2, 2); pump(2.6)
        check("if the mouse passes by, it does not come out", help.shown == nil)

        // Never off screen.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900), bubble = CGSize(width: 330, height: 120)
        let out = [CGPoint(x: 0, y: 0), CGPoint(x: 1440, y: 0), CGPoint(x: 0, y: 900), CGPoint(x: 1440, y: 900), CGPoint(x: 700, y: 60)]
            .filter { !screen.contains(CGRect(origin: HoverHelp.place(bubble, mouse: $0, in: screen), size: bubble)) }
        check("it fits on the screen from any corner", out.isEmpty, "\(out)")

        if let png = CLI.option(rest, "--png") {
            let cell = CellModel(session: model.session, id: SlotID(track: 0, scene: 0))
            let v = NSHostingView(rootView: VStack(alignment: .leading, spacing: 14) {
                HoverBubble(text: "M (mute): silences this track. It keeps running underneath and comes back in time.", link: "The mixer")
                HoverBubble(text: cell.helpText, more: cell.tooltip, link: "The grid")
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
        print("\(total - fails)/\(total) checks")
        return fails == 0 ? 0 : 1
    }
}
