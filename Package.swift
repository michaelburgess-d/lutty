// swift-tools-version: 6.0

import Foundation
import PackageDescription

let package = Package(
    name: "Lutty",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [
        .executable(name: "Lutty", targets: ["LuttyApp"]),
        .executable(name: "lutty-cli", targets: ["LuttyCLI"]),
        // For Lutty Snap (iPhone/LuttySnap).
        .library(name: "LuttyCore", targets: ["LuttyCore"]),
    ],
    targets: [
        .target(
            name: "CRNNoise",
            exclude: ["README.md"],
            resources: [.copy("Resources/rnnoise-model.lzfse"), .copy("COPYING")],
            packageAccess: false,
            cSettings: [
                .headerSearchPath("src"),
                .define("DISABLE_DEBUG_FLOAT", to: "1"),
                .define("RNNOISE_BUILD"),
            ]
        ),
        // Layer 0 — Zero-media OS/POSIX/concurrency primitives and the compile-time feature-plugin contract.
        .target(
            name: "LuttyFoundation",
            packageAccess: false
        ),
        // Layer 0.5a — Self-contained audio DSP & settings store modules below LuttyCore.
        .target(
            name: "LuttyAudio",
            dependencies: ["CRNNoise", "LuttyFoundation"],
            packageAccess: false,
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"]),
            ]
        ),
        .target(
            name: "LuttySettings",
            dependencies: ["LuttyFoundation"],
            packageAccess: false
        ),
        // Layer 0.5b — Model download, runtime, cache, and scheduler infrastructure below LuttyCore.
        .target(
            name: "LuttyMLRuntime",
            dependencies: ["LuttyFoundation", "LuttySettings"],
            packageAccess: false
        ),
        // Layer 1 — Media, grading, ML, export, and editing kernel.
        .target(
            name: "LuttyCore",
            dependencies: ["LuttyFoundation", "LuttyAudio", "LuttySettings", "LuttyMLRuntime"],
            packageAccess: false,
            // Core Image Kernel Language (`CIColorKernel(source:)`) is deprecated but ships on every supported
            // macOS and keeps the core free of compiled Metal resources. `ACCELERATE_NEW_LAPACK` opts into
            // the current Accelerate BLAS/LAPACK interfaces without legacy CBLAS deprecation warnings.
            swiftSettings: [
                .unsafeFlags([
                    "-Xcc", "-DCI_SILENCE_GL_DEPRECATION",
                    "-Xcc", "-DACCELERATE_NEW_LAPACK",
                ]),
                // Xcode builds this target for the iPhone, and its whole-module build fails with these.
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(platforms: [.macOS], configuration: .release)),
            ]
        ),
        // Layer 2 — Independent compile-time feature and subsystem modules sitting on top of LuttyCore.
        // Named collections of photos and film frames: the saved model and its undo, with no rendering.
        .target(
            name: "LuttyCollection",
            dependencies: ["LuttyFoundation", "LuttyCore"],
            packageAccess: false
        ),
        .target(
            name: "LuttySemantic",
            dependencies: ["LuttyFoundation", "LuttyMLRuntime", "LuttyCore", "LuttyCollection"],
            packageAccess: false
        ),
        .target(
            name: "LuttyUnify",
            dependencies: ["LuttyFoundation", "LuttyAudio", "LuttyMLRuntime", "LuttyCore"],
            packageAccess: false,
            swiftSettings: [
                .unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"]),
            ]
        ),
        .target(
            name: "LuttyComposite",
            dependencies: ["LuttyFoundation", "LuttyAudio", "LuttyMLRuntime", "LuttyCore"],
            packageAccess: false,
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
            packageAccess: false,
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
            packageAccess: false,
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        .target(
            name: "LuttyGeneration",
            dependencies: ["LuttyFoundation", "LuttyCore"],
            packageAccess: false
        ),
        .target(
            name: "LuttyTimeline",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyUnify"],
            packageAccess: false
        ),
        .target(
            name: "LuttyRecord",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite"],
            packageAccess: false
        ),
        // Camera control, card access and wireless delivery. Media-agnostic on purpose: it depends on
        // LuttyFoundation only, so hosts connect it to LuttyCore.
        .target(
            name: "LuttyCamera",
            dependencies: ["LuttyFoundation"],
            packageAccess: false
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
            packageAccess: false,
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
            packageAccess: false,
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
            packageAccess: false,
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
            ],
            packageAccess: false
        ),
        .target(
            name: "LuttyWorkflowUI",
            dependencies: [
                "LuttyFoundation",
                "LuttyCore",
                "LuttyWorkflow",
                "LuttyDesignSystem",
            ],
            packageAccess: false
        ),
        .target(
            name: "LuttyMLUI",
            dependencies: [
                "LuttyFoundation",
                "LuttyMLRuntime",
                "LuttyCore",
                "LuttyDesignSystem",
                "LuttyAppServices",
            ],
            packageAccess: false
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
            packageAccess: false,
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
            packageAccess: false,
            swiftSettings: [
                .unsafeFlags(["-no-whole-module-optimization", "-incremental"], .when(configuration: .release)),
            ]
        ),
        // Shared test fixture/support libraries (never linked into LuttyApp or LuttyCLI;
        // release builds compile `--product Lutty` and `--product lutty-cli`).
        .target(
            name: "LuttyFoundationTestSupport",
            dependencies: ["LuttyFoundation"],
            path: "Tests/LuttyFoundationTestSupport",
            packageAccess: false
        ),
        .target(
            name: "LuttyTestSupport",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyFoundationTestSupport"],
            path: "Tests/LuttyTestSupport",
            packageAccess: false
        ),
        // Per-module / per-plugin test targets.
        .testTarget(
            name: "LuttyFoundationTests",
            dependencies: ["LuttyFoundation", "LuttyFoundationTestSupport"],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyMLRuntimeTests",
            dependencies: ["LuttyFoundation", "LuttySettings", "LuttyMLRuntime", "LuttyFoundationTestSupport"],
            packageAccess: false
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
            ],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttySemanticTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyCollection", "LuttySemantic", "LuttyTestSupport"],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyCompositeTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyTestSupport"],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyUnifyTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyUnify", "LuttyCamera", "LuttyTestSupport"],
            packageAccess: false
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
            ],
            packageAccess: false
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
            ],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyGenerationTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyGeneration", "LuttyTestSupport"],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyTimelineTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyUnify", "LuttyTimeline", "LuttyTestSupport"],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyRecordTests",
            dependencies: ["LuttyFoundation", "LuttyCore", "LuttyComposite", "LuttyRecord", "LuttyTestSupport"],
            packageAccess: false
        ),
        .testTarget(
            name: "LuttyCameraTests",
            dependencies: ["LuttyFoundation", "LuttyCamera", "LuttyFoundationTestSupport"],
            packageAccess: false
        ),
    ]
)

// SwiftPM names the package after its folder, so every worktree would compile with different flags and share nothing
// in the compile cache. A fixed name keeps `package` access working and makes the flags identical everywhere.
for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags(["-package-name", "lutty"])]
}
