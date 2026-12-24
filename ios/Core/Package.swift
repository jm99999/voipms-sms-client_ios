// swift-tools-version: 6.0
import PackageDescription

// Everything that isn't UI: the VoIP.ms API, the message database and the sync rules. It has no
// Apple-only dependencies, so `swift test` also runs on Linux.

#if os(Linux)
let sqlite: [Target.Dependency] = ["CSQLite"]
let systemTargets: [Target] = [.systemLibrary(name: "CSQLite", providers: [.apt(["libsqlite3-dev"])])]
#else
let sqlite: [Target.Dependency] = []
let systemTargets: [Target] = []
#endif

let package = Package(
    name: "VoipMsCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "VoipMsCore", targets: ["VoipMsCore"])],
    targets: systemTargets + [
        .target(name: "VoipMsCore", dependencies: sqlite),
        .testTarget(name: "VoipMsCoreTests", dependencies: ["VoipMsCore"]),
    ]
)
