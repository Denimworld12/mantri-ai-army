// swift-tools-version: 6.0
import PackageDescription

// Layering, enforced by target dependencies:
//
//   MantriApp (executable)  -> MantriAppUI + MantriCore   composition root only
//   MantriAppUI (the window) -> CourtContract + LocalTerminal  cannot see sessions, store or models
//   mantri-court (CLI)      -> CourtContract + MantriCore a second client of the same seam
//   MantriCore              -> CourtContract              Foundation + SQLite, no UI imports
//   CourtContract                                         the command/event shapes, Foundation only
//   LocalTerminal                                         the King's own shell for the window's terminal
//                                                         pane; nothing of the court's can reach it
let package = Package(
    name: "MantriAIArmy",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CourtContract", targets: ["CourtContract"]),
        .library(name: "MantriCore", targets: ["MantriCore"]),
        .executable(name: "MantriApp", targets: ["MantriApp"]),
        .executable(name: "mantri-court", targets: ["mantri-court"]),
    ],
    targets: [
        .target(name: "CourtContract"),
        .target(name: "LocalTerminal"),
        .target(
            name: "MantriCore",
            dependencies: ["CourtContract"],
            resources: [.copy("Court/Resources")]
        ),
        .target(
            name: "MantriAppUI",
            dependencies: ["CourtContract", "LocalTerminal"],
            resources: [.copy("Web")]
        ),
        .executableTarget(name: "MantriApp", dependencies: ["MantriAppUI", "MantriCore", "CourtContract"]),
        .executableTarget(name: "mantri-court", dependencies: ["MantriCore", "CourtContract"]),
        .testTarget(name: "MantriAppUITests", dependencies: ["MantriAppUI", "CourtContract", "LocalTerminal"]),
        .testTarget(name: "LocalTerminalTests", dependencies: ["LocalTerminal"]),
        // Runs the real window and core against the real claude CLI. Skipped
        // unless MANTRI_LIVE_ACCEPTANCE=1; see Tests/AcceptanceTests.
        .testTarget(name: "AcceptanceTests", dependencies: ["MantriAppUI", "MantriCore", "CourtContract"]),
        .testTarget(
            name: "MantriCoreTests",
            dependencies: ["MantriCore", "CourtContract", "mantri-court"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
