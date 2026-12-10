// swift-tools-version: 6.0
import PackageDescription

// Realtime DSP core. C++20 behind a C ABI so that nothing on the audio
// thread ever touches the Swift or Objective-C runtimes.
let package = Package(
    name: "AudioCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "AudioCore", targets: ["AudioCore"]),
    ],
    targets: [
        .target(
            name: "AudioCore",
            path: "Sources/AudioCore",
            publicHeadersPath: "include",
            cxxSettings: [
                // Turns a blocking call inside a [[clang::nonblocking]]
                // function into a build error.
                .unsafeFlags(["-Wfunction-effects", "-Werror=function-effects"]),
            ]
        ),
        .testTarget(
            name: "AudioCoreTests",
            dependencies: ["AudioCore"]
        ),
    ],
    cxxLanguageStandard: .cxx20
)
