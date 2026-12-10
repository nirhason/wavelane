// swift-tools-version: 6.0
import PackageDescription

// Control plane: HAL wrappers, graph planning and reconciliation, health.
// Pure Swift; never runs on an audio thread.
let package = Package(
    name: "AudioEngine",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "AudioEngine", targets: ["AudioEngine"]),
    ],
    dependencies: [
        .package(path: "../AudioCore"),
    ],
    targets: [
        .target(
            name: "AudioEngine",
            dependencies: ["AudioCore"]
        ),
        .testTarget(
            name: "AudioEngineTests",
            dependencies: ["AudioEngine"]
        ),
    ]
)
