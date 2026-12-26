import AppKit
import Foundation
import LoopGridCore
import LoopGridPadsUI
import SwiftUI

// Con subcomando es la CLI de depuración; sin él, la app.
let arguments = Array(CommandLine.arguments.dropFirst())
if let first = arguments.first, CLI.commands.contains(first) {
    exit(CLI.run(arguments))
}
// Una palabra que no es un subcomando (mal escrita, o de una versión de antes) no abre otra LoopGrid encima.
if let first = arguments.first, !first.hasPrefix("-"), !first.contains("/"), !first.contains(".") {
    print("subcomando desconocido: \(first)")
    exit(CLI.run(["help"]))
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Lanzada desde la terminal (sin .app) también tiene que tener ventana y Dock.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Sin App Nap ni agrupación de temporizadores mientras esté abierta: en segundo plano
        // macOS aparcaba el hilo de audio hasta 5 bloques seguidos.
        audioActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "LoopGrid reproduce audio en tiempo real")
    }

    private var audioActivity: NSObjectProtocol?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Doble clic en una sesión en el Finder, o arrastrarla al icono.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first(where: { $0.pathExtension == "json" }) { AppModel.shared?.open(url) }
    }

    /// Al cerrar con cambios sin guardar, pregunta.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppModel.shared, !CommandLine.arguments.contains("--quit") else { return .terminateNow }
        return model.confirmDiscard() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared?.mirror.stop("se cerró LoopGrid en el Mac")
        AppModel.shared?.controller.stop()
        trace("app", "cierre")
        Trace.shared.flush()
    }
}

struct LoopGridApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel(options: LaunchOptions(arguments))

    var body: some Scene {
        WindowGroup("LoopGrid") {
            ContentView(model: model)
        }
        // Tamaño mínimo = el de las casillas mínimas; a partir de ahí, la ventana se estira.
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nueva sesión") { model.newSession() }.keyboardShortcut("n")
                Button("Abrir sesión…") { model.chooseAndOpen() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Guardar sesión") { model.save() }.keyboardShortcut("s")
                Button("Guardar sesión como…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Exportar a Ableton Live…") { model.exportToLive() }.keyboardShortcut("e")
                Button("Exportar a Ableton solo lo que suena…") { model.exportToLive(onlySounding: true) }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
            // Tamaño de la letra de toda la ventana (también A− / A+ arriba a la derecha).
            CommandGroup(after: .toolbar) {
                Button("Mostrar u ocultar los atajos de teclado (º)") { KeyboardMap.shared.showHints.toggle() }
                Button("Encender o apagar los globos de ayuda (⇧º)") { HoverHelp.shared.on.toggle() }
                Button("Letra más grande") { LGTextScale.shared.change(by: 1) }.keyboardShortcut("+")
                Button("Letra más pequeña") { LGTextScale.shared.change(by: -1) }.keyboardShortcut("-")
                Button("Letra a tamaño normal") { LGTextScale.shared.set(1) }.keyboardShortcut("0")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Ajustes…") { KeyboardMap.shared.toggle(.settings, model: model) }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Button("Manual de LoopGrid (⌘7)") { model.openManual() }
                Button("Abrir carpeta de trazas") { NSWorkspace.shared.open(Trace.defaultDirectory) }
            }
        }
    }
}

LoopGridApp.main()
