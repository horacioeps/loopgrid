// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LoopGrid",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        // Mac ↔ iPad protocol: the iPad app (ipad) uses it too.
        .library(name: "LoopGridRemote", targets: ["LoopGridRemote"]),
        // The whole engine: the iPad's Standalone mode runs it there.
        .library(name: "LoopGridCore", targets: ["LoopGridCore"]),
        // The PADS page (finger drumming), the same view on the Mac, the iPad and the iPhone.
        .library(name: "LoopGridPadsUI", targets: ["LoopGridPadsUI"]),
    ],
    targets: [
        // Everything that isn't interface: audio, analysis, warp, traces and debugging tools.
        .target(name: "LoopGridCore", dependencies: ["LoopGridRemote"], path: "Sources/LoopGridCore"),
        // Messages and connection between the Mac and the iPad. Only Foundation and Network.
        .target(name: "LoopGridRemote", path: "Sources/LoopGridRemote"),
        // SwiftUI for the PADS page: speaks only the protocol (`RemoteDrums`, `RemoteCommand`).
        .target(name: "LoopGridPadsUI", dependencies: ["LoopGridRemote"], path: "Sources/LoopGridPadsUI"),
        // A single executable: with no arguments it opens the app; with a subcommand, a debug CLI.
        .executableTarget(
            name: "LoopGrid",
            dependencies: ["LoopGridCore", "LoopGridRemote", "LoopGridPadsUI"],
            path: "Sources/LoopGrid"
        ),
    ],
    swiftLanguageModes: [.v5]
)
