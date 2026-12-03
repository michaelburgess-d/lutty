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
        .target(name: "LuttyCore"),
        .executableTarget(name: "LuttyApp", dependencies: ["LuttyCore"], exclude: ["Resources"]),
        .executableTarget(name: "LuttyCLI", dependencies: ["LuttyCore"]),
        .testTarget(name: "LuttyCoreTests", dependencies: ["LuttyCore"]),
    ]
)
