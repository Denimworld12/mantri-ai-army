// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MantriAIArmy",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CourtContract", targets: ["CourtContract"]),
        .library(name: "MantriCore", targets: ["MantriCore"]),
    ],
    targets: [
        .target(name: "CourtContract"),
        .target(
            name: "MantriCore",
            dependencies: ["CourtContract"],
            resources: [.copy("Court/Resources")]
        ),
        .testTarget(
            name: "MantriCoreTests",
            dependencies: ["MantriCore", "CourtContract"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
