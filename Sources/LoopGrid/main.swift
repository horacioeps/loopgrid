import AppKit
import Foundation
import LoopGridCore
import LoopGridPadsUI
import SwiftUI

// With a subcommand it is the debug CLI; without it, the app.
let arguments = Array(CommandLine.arguments.dropFirst())
if let first = arguments.first, CLI.commands.contains(first) {
    exit(CLI.run(arguments))
}
// A word that is not a subcommand (misspelled, or from an older version) does not open another LoopGrid on top.
if let first = arguments.first, !first.hasPrefix("-"), !first.contains("/"), !first.contains(".") {
    print("unknown subcommand: \(first)")
    exit(CLI.run(["help"]))
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched from the terminal (no .app) it also needs to have a window and Dock.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // No App Nap or timer coalescing while it is open: in the background
        // macOS parked the audio thread for up to 5 blocks in a row.
        audioActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "LoopGrid plays audio in real time")
    }

    private var audioActivity: NSObjectProtocol?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Double-click on a session in the Finder, or drag it onto the icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.pathExtension == "json" }) { AppModel.shared?.open(url) }
    }

    /// On closing with unsaved changes, it asks.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppModel.shared, !CommandLine.arguments.contains("--quit") else { return .terminateNow }
        return model.confirmDiscard() && model.confirmDiscardB() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared?.mirror.stop("LoopGrid was closed on the Mac")
        AppModel.shared?.controller.stop()
        trace("app", "quit")
        Trace.shared.flush()
    }
}

struct LoopGridApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel(options: LaunchOptions(arguments))

    var body: some Scene {
        WindowGroup("LoopGrid") {
            LoopGridRoot(model: model)
        }
        // Minimum size = that of the minimum cells; from there on, the window stretches.
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New session") { model.newSession() }.keyboardShortcut("n")
                Button("Open session…") { model.chooseAndOpen() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button(model.deck == 1 ? "Save deck B's session" : "Save session") { model.saveVisible() }.keyboardShortcut("s")
                Button(model.deck == 1 ? "Save deck B's session as…" : "Save session as…") { model.saveVisibleAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Export to Ableton Live…") { model.exportToLive() }.keyboardShortcut("e")
                Button("Export only what's playing to Ableton…") { model.exportToLive(onlySounding: true) }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
            // Text size of the whole window (also A− / A+ top right).
            CommandGroup(after: .toolbar) {
                Button("Show or hide the keyboard shortcuts (º)") { KeyboardMap.shared.showHints.toggle() }
                Button("Turn the help bubbles on or off (⇧º)") { HoverHelp.shared.on.toggle() }
                Button("Larger text") { LGTextScale.shared.change(by: 1) }.keyboardShortcut("+")
                Button("Smaller text") { LGTextScale.shared.change(by: -1) }.keyboardShortcut("-")
                Button("Normal text size") { LGTextScale.shared.set(1) }.keyboardShortcut("0")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { KeyboardMap.shared.toggle(.settings, model: model) }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Button("LoopGrid manual (⌘7)") { model.openManual() }
                Button("Open traces folder") { NSWorkspace.shared.open(Trace.defaultDirectory) }
            }
        }
    }
}

LoopGridApp.main()
