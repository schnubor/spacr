// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Spacr",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SpacrKit", targets: ["SpacrKit"]),
        .executable(name: "Spacr", targets: ["Spacr"]),
    ],
    targets: [
        // Scanning, sizing and removal. No UI, so all of it is testable.
        .target(name: "SpacrKit"),
        .executableTarget(name: "Spacr", dependencies: ["SpacrKit"]),
        .testTarget(name: "SpacrKitTests", dependencies: ["SpacrKit"]),
    ]
)
