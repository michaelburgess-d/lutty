// swift-tools-version: 6.0

import Foundation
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
        // Layer 0.5a — Self-contained audio DSP & settings store modules below LuttyCore.
        .target(
            name: "LuttyAudio",
            dependencies: ["CRNNoise", "LuttyFoundation"],
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"]),
            ]
        ),
        .target(
            name: "LuttySettings",
            dependencies: ["LuttyFoundation"]
        ),
        // Layer 0.5b — Model download, runtime, cache, and scheduler infrastructure below LuttyCore.
        .target(
            name: "LuttyMLRuntime",
            dependencies: ["LuttyFoundation", "LuttySettings"]
        ),
        // Layer 1 — Media, grading, ML, export, and editing kernel.
        .target(
            name: "LuttyCore",
            dependencies: ["LuttyFoundation", "LuttyAudio", "LuttySettings", "LuttyMLRuntime"],
            // Core Image Kernel Language (`CIColorKernel(source:)`) is deprecated but ships on every supported
            // macOS and keeps the core free of compiled Metal resources. `ACCELERATE_NEW_LAPACK` opts into
            // the current Accelerate BLAS/LAPACK interfaces without legacy CBLAS deprecation warnings.
            swiftSettings: [
                .unsafeFlags([
                    "-Xcc", "-DCI_SILENCE_GL_DEPRECATION",
                    "-Xcc", "-DACCELERATE_NEW_LAPACK",
                ]),
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        // Layer 2 — Independent compile-time feature and subsystem modules sitting on top of LuttyCore.
        // Named collections of photos and film frames: the saved model and its undo, with no rendering.
        .target(
            name: "LuttyCollection",
            dependencies: ["LuttyFoundation", "LuttyCore"]
        ),
        .target(
            name: "LuttySemantic",
            dependencies: ["LuttyFoundation", "LuttyMLRuntime", "LuttyCore", "LuttyCollection"]
        ),
        .target(
            name: "LuttyUnify",
            dependencies: ["LuttyFoundation", "LuttyAudio", "LuttyMLRuntime", "LuttyCore"],
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"]),
            ]
        ),
        .target(
            name: "LuttyComposite",
            dependencies: ["LuttyFoundation", "LuttyAudio", "LuttyMLRuntime", "LuttyCore"],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyProject",
            dependencies: [
                "LuttyFoundation",
                "LuttySettings",
                "LuttyMLRuntime",
                "LuttyAudio",
                "LuttyCore",
                "LuttyCollection",
                "LuttyComposite",
                "LuttyUnify",
            ],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyWorkflow",
            dependencies: [
                "LuttyFoundation",
                "LuttySettings",
                "LuttyMLRuntime",
                "LuttyAudio",
                "LuttyCore",
                "LuttyComposite",
                "LuttyUnify",
            ],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyGeneration",
            dependencies: ["LuttyFoundation", "LuttyCore"]
        ),
        .target(
            name: "LuttyTimeline",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyUnify"]
        ),
        .target(
            name: "LuttyRecord",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite"]
        ),
        // Camera control, card access and wireless delivery. Media-agnostic on purpose: it depends on
        // LuttyFoundation only, so hosts connect it to LuttyCore.
        .target(
            name: "LuttyCamera",
            dependencies: ["LuttyFoundation"]
        ),
        // Layer 2.5 — Acyclic UI library targets extracted from LuttyApp for parallel/incremental builds.
        .target(
            name: "LuttyDesignSystem",
            dependencies: [
                "LuttyFoundation",
                "LuttyAudio",
                "LuttySettings",
                "LuttyMLRuntime",
                "LuttyCore",
                "LuttyComposite",
            ],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyAppServices",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyUnify",
                "LuttyDesignSystem",
            ],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyTimelineUI",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyAudio",
                "LuttyComposite",
                "LuttyUnify",
                "LuttyTimeline",
                "LuttyDesignSystem",
            ],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyRecordCaptureUI",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyComposite",
                "LuttyRecord",
                "LuttyDesignSystem",
            ]
        ),
        .target(
            name: "LuttyWorkflowUI",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyWorkflow",
                "LuttyDesignSystem",
            ]
        ),
        .target(
            name: "LuttyMLUI",
            dependencies: [
                "LuttyFoundation",
                "LuttyMLRuntime",
                "LuttyCore",
                "LuttyDesignSystem",
                "LuttyAppServices",
            ]
        ),
        // Layer 3 — Host executables composing core + built-in feature modules.
        .executableTarget(
            name: "LuttyApp",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyCollection",
                "LuttySemantic",
                "LuttyUnify",
                "LuttyComposite",
                "LuttyProject",
                "LuttyWorkflow",
                "LuttyGeneration",
                "LuttyTimeline",
                "LuttyRecord",
                "LuttyCamera",
                "LuttyDesignSystem",
                "LuttyAppServices",
                "LuttyTimelineUI",
                "LuttyRecordCaptureUI",
                "LuttyWorkflowUI",
                "LuttyMLUI",
            ],
            exclude: ["Resources"],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .executableTarget(
            name: "LuttyCLI",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyCollection",
                "LuttySemantic",
                "LuttyUnify",
                "LuttyComposite",
                "LuttyProject",
                "LuttyWorkflow",
                "LuttyGeneration",
                "LuttyTimeline",
                "LuttyRecord",
                "LuttyCamera",
            ],
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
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
            name: "LuttyMLRuntimeTests",
            dependencies: ["LuttyFoundation", "LuttySettings", "LuttyMLRuntime", "LuttyFoundationTestSupport"]
        ),
        .testTarget(
            name: "LuttyCoreTests",
            dependencies: [
                "LuttyFoundation",
                "LuttyAudio",
                "LuttySettings",
                "LuttyMLRuntime",
                "LuttyCore",
                "LuttyTestSupport",
            ]
        ),
        .testTarget(
            name: "LuttySemanticTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyCollection", "LuttySemantic", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyCompositeTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyUnifyTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyUnify", "LuttyCamera", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyProjectTests",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyCollection",
                "LuttyComposite",
                "LuttyUnify",
                "LuttyProject",
                "LuttyTestSupport",
            ]
        ),
        .testTarget(
            name: "LuttyWorkflowTests",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyComposite",
                "LuttyUnify",
                "LuttyProject",
                "LuttyWorkflow",
                "LuttyGeneration",
                "LuttyTimeline",
                "LuttyRecord",
                "LuttyCamera",
                "LuttyTestSupport",
            ]
        ),
        .testTarget(
            name: "LuttyGenerationTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyGeneration", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyTimelineTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyUnify", "LuttyTimeline", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyRecordTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyRecord", "LuttyTestSupport"]
        ),
        .testTarget(
            name: "LuttyCameraTests",
            dependencies: ["LuttyFoundation", "LuttyCamera", "LuttyFoundationTestSupport"]
        ),
    ]
)
