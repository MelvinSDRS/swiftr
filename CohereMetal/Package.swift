// swift-tools-version: 6.0
// Cohere Transcribe 2.0 Nano on Metal: hand-written GPU kernels, no ML framework. See README.md.
import PackageDescription

let package = Package(
    name: "CohereMetal",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "CohereMetal", targets: ["CohereMetal"]),
    ],
    targets: [
        .target(
            name: "CohereMetal",
            resources: [.copy("Kernels.metal"), .copy("Alignment.metal")],
            // Bounds checks off in the hot loops that fill GPU buffers; the kernels themselves are compiled at runtime.
            swiftSettings: [.unsafeFlags(["-Ounchecked"])]
        ),
    ],
    swiftLanguageModes: [.v5]
)
