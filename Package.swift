// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Spacr",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SpacrKit", targets: ["SpacrKit"]),
        .executable(name: "Spacr", targets: ["Spacr"]),
    ],
    dependencies: [
        // Exact, because it installs code on other people's Macs.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        // Scanning, sizing and removal. No UI, so all of it is testable.
        .target(name: "SpacrKit"),
        .executableTarget(
            name: "Spacr",
            dependencies: ["SpacrKit", .product(name: "Sparkle", package: "Sparkle")],
            // Where the app bundle keeps its frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .testTarget(name: "SpacrKitTests", dependencies: ["SpacrKit"]),
    ]
)
