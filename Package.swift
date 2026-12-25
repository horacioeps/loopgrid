// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LoopGrid",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        // Protocolo Mac ↔ iPad: lo usa también la app del iPad (loopgrid/ipad).
        .library(name: "LoopGridRemote", targets: ["LoopGridRemote"]),
        // El motor entero: el modo Autónomo del iPad lo ejecuta allí.
        .library(name: "LoopGridCore", targets: ["LoopGridCore"]),
        // La página PADS (finger drumming), la misma vista en el Mac, el iPad y el iPhone.
        .library(name: "LoopGridPadsUI", targets: ["LoopGridPadsUI"]),
    ],
    targets: [
        // Todo lo que no es interfaz: audio, análisis, warp, trazas y herramientas de depuración.
        .target(name: "LoopGridCore", dependencies: ["LoopGridRemote"], path: "Sources/LoopGridCore"),
        // Mensajes y conexión entre el Mac y el iPad. Solo Foundation y Network.
        .target(name: "LoopGridRemote", path: "Sources/LoopGridRemote"),
        // SwiftUI de la página PADS: habla solo el protocolo (`RemoteDrums`, `RemoteCommand`).
        .target(name: "LoopGridPadsUI", dependencies: ["LoopGridRemote"], path: "Sources/LoopGridPadsUI"),
        // Un solo ejecutable: sin argumentos abre la app; con subcomando hace de CLI de depuración.
        .executableTarget(
            name: "LoopGrid",
            dependencies: ["LoopGridCore", "LoopGridRemote", "LoopGridPadsUI"],
            path: "Sources/LoopGrid"
        ),
    ],
    swiftLanguageModes: [.v5]
)
