// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Lutty",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Lutty", targets: ["LuttyApp"]),
        .executable(name: "lutty-cli", targets: ["LuttyCLI"]),
    ],
    targets: [
        .target(
            name: "CRNNoise",
            exclude: ["README.md"],
            resources: [.copy("Resources/rnnoise-model.lzfse"), .copy("COPYING")],
            cSettings: [
                .headerSearchPath("src"),
                .define("DISABLE_DEBUG_FLOAT", to: "1"),
                .define("RNNOISE_BUILD"),
            ]
        ),
        // Layer 0 — Zero-media OS/POSIX/concurrency primitives and the compile-time feature-plugin contract.
        .target(
            name: "LuttyFoundation"
        ),
        // Layer 1 — Media, grading, ML, export, library, composite, unify, and workflow kernel.
        .target(
            name: "LuttyCore",
            dependencies: ["CRNNoise", "LuttyFoundation"],
            // Core Image Kernel Language (`CIColorKernel(source:)`) is deprecated but ships on every supported
            // macOS and keeps the core free of compiled Metal resources. `ACCELERATE_NEW_LAPACK` opts into
            // the current Accelerate BLAS/LAPACK interfaces without legacy CBLAS deprecation warnings.
            swiftSettings: [.unsafeFlags([
                "-Xcc", "-DCI_SILENCE_GL_DEPRECATION",
                "-Xcc", "-DACCELERATE_NEW_LAPACK",
            ])]
        ),
        // Layer 2 — Independent compile-time feature-plugin modules sitting on top of LuttyCore.
        .target(
            name: "LuttyGeneration",
            dependencies: ["LuttyFoundation", "LuttyCore"]
        ),
        .target(
            name: "LuttyTimeline",
            dependencies: ["LuttyFoundation", "LuttyCore"]
        ),
        .target(
            name: "LuttyRecord",
            dependencies: ["LuttyFoundation", "LuttyCore"]
        ),
        // Layer 3 — Host executables composing core + built-in feature plugins.
        .executableTarget(
            name: "LuttyApp",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyGeneration",
                "LuttyTimeline",
                "LuttyRecord",
            ],
            exclude: ["Resources"]
        ),
        .executableTarget(
            name: "LuttyCLI",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyGeneration",
                "LuttyTimeline",
                "LuttyRecord",
            ]
        ),
        // Shared test fixture/support libraries (never linked into LuttyApp or LuttyCLI;
        // release builds compile `--product Lutty` and `--product lutty-cli`).
        .target(
            name: "LuttyFoundationTestSupport",
            dependencies: ["LuttyFoundation"],
            path: "Tests/LuttyFoundationTestSupport"
        ),
        .target(
            name: "LuttyTestSupport",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyFoundationTestSupport"],
            path: "Tests/LuttyTestSupport"
        ),
        // Per-module / per-plugin test targets.
        .testTarget(
            name: "LuttyFoundationTests",
            dependencies: ["LuttyFoundation", "LuttyFoundationTestSupport"]
        ),
        .testTarget(
            name: "LuttyGenerationTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyGeneration", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyTimelineTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyTimeline", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyRecordTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyRecord", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyCoreTests",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyGeneration",
                "LuttyTimeline",
                "LuttyRecord",
                "LuttyTestSupport",
            ]
        ),
    ]
)
