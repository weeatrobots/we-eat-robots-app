// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "WeEatRobots",
    platforms: [.macOS(.v26)],
    targets: [
        // Capture model, scope, chaining, store, and the transcript and registry readers.
        // Imports Foundation and SQLite3 only, so the app can embed it later.
        .target(name: "WERCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        // Headless collector for phase 2: socket, spool drain, watchers, store writer.
        .executableTarget(name: "wer-capture", dependencies: ["WERCore"]),
        // CLI over the collector's socket.
        .executableTarget(name: "wer", dependencies: ["WERCore"]),
        .testTarget(name: "WERCoreTests", dependencies: ["WERCore"]),
        // The strip's pure models: the snapshot the island draws, its layout and motion
        // rules (from prototypes/strip), and the covers, prompts, run review and Today
        // report decided from the collector's payload. No UI framework.
        .target(name: "WERStrip", dependencies: ["WERCore"]),
        // The strip app: one notch island per screen, the covers, the run review and the
        // Today report; a client of the collector's socket.
        .executableTarget(name: "WeEatRobots", dependencies: ["WERCore", "WERStrip"]),
        .testTarget(name: "WERStripTests", dependencies: ["WERStrip", "WERCore"]),
    ]
)
