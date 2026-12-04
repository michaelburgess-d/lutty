package struct ModelDescriptor: Sendable {
    package enum SystemEngine: Sendable {
        case vision
        case soundIsolation
    }

    package enum Delivery: Sendable {
        case bundled(BundledResource)
        case system(SystemEngine)

        package var name: String {
            switch self {
            case .bundled: "bundled"
            case .system: "system"
            }
        }
    }

    package struct BundledResource: Sendable {
        package let version: String
        package let fileName: String
        package let byteCount: Int
        package let sha256: String
        package let license: License
    }

    package struct License: Sendable {
        package let spdx: String
        package let upstreamURL: String
        package let noticeFile: String
    }

    package let id: String
    package let displayName: String
    package let features: [String]
    package let delivery: Delivery
}

package enum ModelManifest {
    package static let models: [ModelDescriptor] = [
        .init(id: "rnnoise", displayName: "Xiph RNNoise", features: ["denoise"], delivery: .bundled(.init(
            version: "v0.2-22-g70f1d25",
            fileName: "rnnoise-model.lzfse",
            byteCount: 2_849_789,
            sha256: "38d0e081c55abbe17916057a96a7b3e5bd49cc5a968189e52abe3794dbecb0b8",
            license: .init(spdx: "BSD-3-Clause", upstreamURL: "https://github.com/xiph/rnnoise",
                           noticeFile: "COPYING")
        ))),
        .init(id: "apple-vision", displayName: "Apple Vision Auto Frame", features: ["auto-frame"],
              delivery: .system(.vision)),
        .init(id: "apple-sound", displayName: "Apple Sound Isolation", features: ["voice-isolation"],
              delivery: .system(.soundIsolation)),
    ]
}
