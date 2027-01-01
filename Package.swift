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
//
// On Linux and Windows only the engine is built: CourtContract, MantriCore
// and mantri-court, with their tests. The window, its terminal pane and the
// app are Mac-only. CLinuxSystem gives MantriCore what the Mac's SDK has and
// Linux's Swift does not (SQLite, and a file-clone call). Windows has no
// SQLite of its own that a program may use, so it comes from swiftlang's own
// package, which Swift's toolchain is built with; everything else comes from
// WinSDK.
var products: [Product] = [
    .library(name: "CourtContract", targets: ["CourtContract"]),
    .library(name: "MantriCore", targets: ["MantriCore"]),
    .executable(name: "mantri-court", targets: ["mantri-court"]),
]

var mantriCoreDependencies: [Target.Dependency] = ["CourtContract"]
var dependencies: [Package.Dependency] = []

var targets: [Target] = [
    .target(name: "CourtContract"),
    .executableTarget(name: "mantri-court", dependencies: ["MantriCore", "CourtContract"]),
    .testTarget(
        name: "MantriCoreTests",
        dependencies: ["MantriCore", "CourtContract", "mantri-court"],
        resources: [.copy("Fixtures")]
    ),
]

#if os(Linux)
targets.append(.systemLibrary(name: "CLinuxSystem", providers: [.apt(["libsqlite3-dev"])]))
mantriCoreDependencies.append("CLinuxSystem")
#elseif os(macOS)
products.append(.executable(name: "MantriApp", targets: ["MantriApp"]))
targets += [
    .target(name: "LocalTerminal"),
    .target(
        name: "MantriAppUI",
        dependencies: ["CourtContract", "LocalTerminal"],
        resources: [.copy("Web")]
    ),
    .executableTarget(name: "MantriApp", dependencies: ["MantriAppUI", "MantriCore", "CourtContract"]),
    .testTarget(name: "MantriAppUITests", dependencies: ["MantriAppUI", "CourtContract", "LocalTerminal"]),
    .testTarget(name: "LocalTerminalTests", dependencies: ["LocalTerminal"]),
    // Runs the real window and core against the real claude CLI. Skipped
    // unless MANTRI_LIVE_ACCEPTANCE=1; see Tests/AcceptanceTests.
    .testTarget(name: "AcceptanceTests", dependencies: ["MantriAppUI", "MantriCore", "CourtContract"]),
]
#elseif os(Windows)
dependencies.append(.package(url: "https://github.com/swiftlang/swift-toolchain-sqlite", exact: "1.0.13"))
mantriCoreDependencies.append(.product(name: "SwiftToolchainCSQLite", package: "swift-toolchain-sqlite"))
#else
#error("Add this platform's targets: the engine, and what it needs that its Swift does not give it.")
#endif

targets.append(
    .target(
        name: "MantriCore",
        dependencies: mantriCoreDependencies,
        resources: [.copy("Court/Resources")]
    ))

let package = Package(
    name: "MantriAIArmy",
    platforms: [.macOS(.v15)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
