// swift-tools-version: 5.10
import Foundation
import PackageDescription

// With only the Command Line Tools installed, the Swift Testing macro plugin sits in a
// subfolder the compiler doesn't search; point it there. Xcode installs need nothing.
let testingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingPlugins)
    ? [.unsafeFlags(["-plugin-path", testingPlugins])]
    : []

let package = Package(
    name: "Subtitler",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "0.9.0"),
        // Pinned for WhisperKit's transitive use: 1.4+ calls Swift runtime functions
        // (swift_initBorrow) that shipping macOS versions don't have, so the app fails to launch.
        .package(url: "https://github.com/apple/swift-collections.git", "1.1.0"..<"1.4.0"),
    ],
    targets: [
        // ONNX Runtime runs the Silero voice-activity model (MIT, bundled in Resources).
        // Microsoft deleted its Swift package repo and download host in Nov 2026, so its
        // Objective-C bindings are vendored unmodified from that repo at 1.24.2 (commit
        // b7fb7f7, see Vendor/OnnxRuntimeBindings/LICENSE) and the C library comes from a
        // mirror. The checksum is Microsoft's own for this file, so only identical bytes build.
        // shortcut: third-party mirror URL, move the zip to our own release if it ever goes.
        .binaryTarget(
            name: "onnxruntime",
            url: "https://github.com/selim6167-lab/onnxruntime-swift-package-manager/releases/download/1.24.2/pod-archive-onnxruntime-c-1.24.2.zip",
            checksum: "f7100a992d2a8135168c8afd831e6a58b465349101982aa58b3e11d36e600b54"
        ),
        .target(
            name: "OnnxRuntimeBindings",
            dependencies: ["onnxruntime"],
            path: "Vendor/OnnxRuntimeBindings",
            exclude: ["LICENSE"],
            cxxSettings: [.define("SPM_BUILD")]
        ),
        // Prebuilt llama.cpp with Metal, used to run GGUF translation models natively.
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b11190/llama-b11190-xcframework.zip",
            checksum: "03de57d3597ff23de0f50abc22748769a8c28c67b0a9754718a9e5231a9c9cf6"
        ),
        .executableTarget(
            name: "Subtitler",
            dependencies: [
                .product(name: "WhisperKit", package: "WhisperKit"),
                "OnnxRuntimeBindings",
                "llama",
            ],
            path: "Sources/Subtitler",
            resources: [.copy("Resources/silero_vad.onnx")],
            linkerSettings: [
                // llama.framework ships in Subtitler.app/Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "SubtitlerTests",
            dependencies: ["Subtitler"],
            path: "Tests/SubtitlerTests",
            swiftSettings: testSwiftSettings
        ),
    ],
    cxxLanguageStandard: .cxx17
)
