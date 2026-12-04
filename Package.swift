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
        .target(name: "LuttyCore", dependencies: ["CRNNoise"]),
        .executableTarget(name: "LuttyApp", dependencies: ["LuttyCore"], exclude: ["Resources"]),
        .executableTarget(name: "LuttyCLI", dependencies: ["LuttyCore"]),
        .testTarget(name: "LuttyCoreTests", dependencies: ["LuttyCore"]),
    ]
)
