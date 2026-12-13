// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MantriAIArmy",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CourtContract", targets: ["CourtContract"]),
        .library(name: "MantriCore", targets: ["MantriCore"]),
        .executable(name: "mantri-court", targets: ["mantri-court"]),
    ],
    targets: [
        .target(name: "CourtContract"),
        .target(
            name: "MantriCore",
            dependencies: ["CourtContract"],
            resources: [.copy("Court/Resources")]
        ),
        .executableTarget(name: "mantri-court", dependencies: ["MantriCore", "CourtContract"]),
        .testTarget(
            name: "MantriCoreTests",
            dependencies: ["MantriCore", "CourtContract"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
