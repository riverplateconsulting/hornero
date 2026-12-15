// swift-tools-version: 5.10
// Hornero: on-device dictation for macOS. Build with ./build.sh (no Xcode needed).
import PackageDescription

let package = Package(
    name: "Hornero",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Hornero", targets: ["Hornero"]),
    ],
    targets: [
        // whisper.cpp v1.9.6 (b5907), official prebuilt xcframework, macOS slice only (MIT).
        .binaryTarget(name: "whisper", path: "vendor/whisper.xcframework"),
        // Pure logic: clean-up, word list, clipboard swap, history, settings. Unit-tested.
        .target(name: "HorneroCore", path: "Sources/HorneroCore"),
        .executableTarget(
            name: "Hornero",
            dependencies: ["HorneroCore", "whisper"],
            path: "Sources/Hornero",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(name: "HorneroCoreTests", dependencies: ["HorneroCore"], path: "Tests/HorneroCoreTests"),
    ]
)
