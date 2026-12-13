// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MantriAIArmy",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CourtContract", targets: ["CourtContract"])
    ],
    targets: [
        .target(name: "CourtContract")
    ]
)
