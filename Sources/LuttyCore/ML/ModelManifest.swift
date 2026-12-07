import Foundation

public enum ModelWeightClass: String, Codable, Hashable, CaseIterable, Sendable {
    case light
    case medium
    case heavy
}

public enum ModelComputePreference: String, CaseIterable, Codable, Hashable, Sendable {
    case automatic
    case cpuAndNeuralEngine
    case cpuAndGPU
    case cpuOnly

    package static func parseEnvironmentValue(_ raw: String) -> ModelComputePreference? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto", "automatic":
            return .automatic
        case "ane", "cpuandneuralengine":
            return .cpuAndNeuralEngine
        case "gpu", "cpuandgpu":
            return .cpuAndGPU
        case "cpu", "cpuonly":
            return .cpuOnly
        default:
            return nil
        }
    }

    package static func environmentOverride(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ModelComputePreference? {
        guard let raw = environment["LUTTY_ML_COMPUTE_UNITS"], !raw.isEmpty else {
            return nil
        }
        return parseEnvironmentValue(raw)
    }
}

package struct ModelDescriptor: Sendable {
    package enum SystemEngine: Sendable {
        case vision
        case soundIsolation
        case videoToolbox
    }

    package typealias WeightClass = ModelWeightClass

    package enum Delivery: Sendable {
        case bundled(BundledResource)
        case system(SystemEngine)
        case download(DownloadPackage)

        package var name: String {
            switch self {
            case .bundled: "bundled"
            case .system: "system"
            case .download: "download"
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

    package struct DownloadPackage: Sendable, Equatable {
        package struct File: Sendable, Equatable {
            package let relativePath: String
            package let url: String
            package let byteCount: Int64
            package let sha256: String

            package init(relativePath: String, url: String, byteCount: Int64, sha256: String) {
                self.relativePath = relativePath
                self.url = url
                self.byteCount = byteCount
                self.sha256 = sha256
            }
        }

        package struct Component: Sendable, Equatable {
            package let name: String
            package let packageName: String
            package let files: [File]
            package let defaultComputeUnits: ModelComputePreference?

            package var downloadBytes: Int64 {
                files.reduce(0) { $0 + $1.byteCount }
            }

            package init(
                name: String,
                packageName: String,
                files: [File],
                defaultComputeUnits: ModelComputePreference? = nil
            ) {
                self.name = name
                self.packageName = packageName
                self.files = files
                self.defaultComputeUnits = defaultComputeUnits
            }
        }

        package let version: String
        package let components: [Component]
        package let license: License
        package let minMacOS: String
        package let requiresAppleSilicon: Bool
        package let weightClass: WeightClass
        package let defaultComputeUnits: ModelComputePreference?

        package var downloadBytes: Int64 {
            components.reduce(0) { $0 + $1.downloadBytes }
        }

        package var isBundleEligible: Bool {
            downloadBytes <= ModelManifest.bundledModelByteLimit
        }

        package init(
            version: String,
            components: [Component],
            license: License,
            minMacOS: String = "14.0",
            requiresAppleSilicon: Bool = true,
            weightClass: WeightClass,
            defaultComputeUnits: ModelComputePreference? = nil
        ) {
            self.version = version
            self.components = components
            self.license = license
            self.minMacOS = minMacOS
            self.requiresAppleSilicon = requiresAppleSilicon
            self.weightClass = weightClass
            self.defaultComputeUnits = defaultComputeUnits
        }
    }

    package struct License: Sendable, Equatable {
        package let spdx: String
        package let upstreamURL: String
        package let copyright: String
        package let noticeFile: String
        package let noticeID: String?

        package init(
            spdx: String,
            upstreamURL: String,
            noticeFile: String,
            copyright: String = "",
            noticeID: String? = nil
        ) {
            self.spdx = spdx
            self.upstreamURL = upstreamURL
            self.copyright = copyright
            self.noticeFile = noticeFile
            self.noticeID = noticeID
        }
    }

    package let id: String
    package let displayName: String
    package let features: [String]
    package let delivery: Delivery

    package var isBundleEligible: Bool {
        switch delivery {
        case .bundled:
            true
        case .download(let package):
            package.isBundleEligible
        case .system:
            false
        }
    }
}

package enum ModelManifest {
    package static let bundledModelByteLimit: Int64 = 100_000_000
    private static func hfFile(
        repo: String,
        revision: String,
        packageName: String,
        relativePath: String,
        byteCount: Int64,
        sha256: String
    ) -> ModelDescriptor.DownloadPackage.File {
        .init(
            relativePath: relativePath,
            url: "https://huggingface.co/\(repo)/resolve/\(revision)/\(packageName)/\(relativePath)",
            byteCount: byteCount,
            sha256: sha256
        )
    }

    package static let models: [ModelDescriptor] = [
        .init(id: "rnnoise", displayName: "Xiph RNNoise", features: ["denoise"], delivery: .bundled(.init(
            version: "v0.2-22-g70f1d25",
            fileName: "rnnoise-model.lzfse",
            byteCount: 2_849_789,
            sha256: "38d0e081c55abbe17916057a96a7b3e5bd49cc5a968189e52abe3794dbecb0b8",
            license: .init(
                spdx: "BSD-3-Clause",
                upstreamURL: "https://github.com/xiph/rnnoise",
                noticeFile: "COPYING",
                copyright: "Xiph.Org Foundation"
            )
        ))),
        .init(id: "apple-vision", displayName: "Apple Vision",
              features: ["auto-frame", "batch-culling", "shot-match", "smart-masks"],
              delivery: .system(.vision)),
        .init(id: "apple-sound", displayName: "Apple Sound Isolation", features: ["voice-isolation"],
              delivery: .system(.soundIsolation)),
        .init(id: "apple-videotoolbox", displayName: "Apple VideoToolbox Frame Processing",
              features: ["frame-processing"], delivery: .system(.videoToolbox)),
        .init(
            id: "sam2.1-small",
            displayName: "Subject Masks (SAM 2.1 Small)",
            features: ["smart-masks"],
            delivery: .download(.init(
                version: "2.1-apple-883f578",
                components: [
                    .init(
                        name: "ImageEncoder",
                        packageName: "SAM2_1SmallImageEncoderFLOAT16.mlpackage",
                        files: [
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallImageEncoderFLOAT16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/model.mlmodel",
                                byteCount: 203_631,
                                sha256: "736602a3130875072f843df123ce3ceff41ec2f917a867da56f7c2264d81a567"
                            ),
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallImageEncoderFLOAT16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/weights/weight.bin",
                                byteCount: 81_268_288,
                                sha256: "6128a58f10cbcb7797bd12a7ec1e05ab4e9f8c80bd14ed05bbc43a9c9935a9c3"
                            ),
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallImageEncoderFLOAT16.mlpackage",
                                relativePath: "Manifest.json",
                                byteCount: 617,
                                sha256: "442f9102d1a37c2699fce89b1f5257d35ebd0a7096f1773501cb0aba94fe95b6"
                            ),
                        ]
                    ),
                    .init(
                        name: "PromptEncoder",
                        packageName: "SAM2_1SmallPromptEncoderFLOAT16.mlpackage",
                        files: [
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallPromptEncoderFLOAT16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/model.mlmodel",
                                byteCount: 20_618,
                                sha256: "3a83c167d8bd63e80f86349a78c2ab0527ce97eca1f848a4ce57fe5351241fa3"
                            ),
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallPromptEncoderFLOAT16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/weights/weight.bin",
                                byteCount: 2_101_056,
                                sha256: "e29c6c65ef7754f8f6ed26155ca39ea703de3a7f576be5a7d3b8e29545059f31"
                            ),
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallPromptEncoderFLOAT16.mlpackage",
                                relativePath: "Manifest.json",
                                byteCount: 617,
                                sha256: "b368a8e831599464347890a79c054df143c163d9928e3e0a2ab6ef7c00a425d4"
                            ),
                        ]
                    ),
                    .init(
                        name: "MaskDecoder",
                        packageName: "SAM2_1SmallMaskDecoderFLOAT16.mlpackage",
                        files: [
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallMaskDecoderFLOAT16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/model.mlmodel",
                                byteCount: 75_167,
                                sha256: "3536b71674dc706381f42833b55627fd3d1f2c1b68a365b49255284b4f7b55c7"
                            ),
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallMaskDecoderFLOAT16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/weights/weight.bin",
                                byteCount: 10_222_400,
                                sha256: "dbc4910c434fee657ed9f001da7abcb467d2a37ac235099c6aa47628b122ec4e"
                            ),
                            hfFile(
                                repo: "apple/coreml-sam2.1-small",
                                revision: "883f5787eb0be35ce6965907a8bc1f5320a5a02e",
                                packageName: "SAM2_1SmallMaskDecoderFLOAT16.mlpackage",
                                relativePath: "Manifest.json",
                                byteCount: 617,
                                sha256: "d95d732931f590dbf6a08ea1fe58a6659ced8971c5b2a671d79091be1a63b9e1"
                            ),
                        ]
                    ),
                ],
                license: .init(
                    spdx: "Apache-2.0",
                    upstreamURL: "https://github.com/facebookresearch/sam2",
                    noticeFile: "NOTICE.txt",
                    copyright: "Meta Platforms, Inc. (Core ML conversion by Apple)",
                    noticeID: "sam2.1-small"
                ),
                minMacOS: "14.0",
                requiresAppleSilicon: true,
                weightClass: .heavy
            ))
        ),
        .init(
            id: "depth-anything-v2-small",
            displayName: "Depth (Depth Anything V2 Small)",
            features: ["depth-effects"],
            delivery: .download(.init(
                version: "2.0-apple-cfef6f6",
                components: [
                    .init(
                        name: "DepthAnythingV2SmallF16",
                        packageName: "DepthAnythingV2SmallF16.mlpackage",
                        files: [
                            hfFile(
                                repo: "apple/coreml-depth-anything-v2-small",
                                revision: "cfef6f6f2a70783dedc0bfae40cecbc2052285d3",
                                packageName: "DepthAnythingV2SmallF16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/model.mlmodel",
                                byteCount: 399_433,
                                sha256: "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042"
                            ),
                            hfFile(
                                repo: "apple/coreml-depth-anything-v2-small",
                                revision: "cfef6f6f2a70783dedc0bfae40cecbc2052285d3",
                                packageName: "DepthAnythingV2SmallF16.mlpackage",
                                relativePath: "Data/com.apple.CoreML/weights/weight.bin",
                                byteCount: 49_419_072,
                                sha256: "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"
                            ),
                            hfFile(
                                repo: "apple/coreml-depth-anything-v2-small",
                                revision: "cfef6f6f2a70783dedc0bfae40cecbc2052285d3",
                                packageName: "DepthAnythingV2SmallF16.mlpackage",
                                relativePath: "Manifest.json",
                                byteCount: 617,
                                sha256: "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7"
                            ),
                        ]
                    ),
                ],
                license: .init(
                    spdx: "Apache-2.0",
                    upstreamURL: "https://github.com/DepthAnything/Depth-Anything-V2",
                    noticeFile: "NOTICE.txt",
                    copyright: "Depth Anything authors (Core ML conversion by Apple)",
                    noticeID: "depth-anything-v2-small"
                ),
                minMacOS: "14.0",
                requiresAppleSilicon: true,
                weightClass: .heavy
            ))
        ),
    ]

    package static func model(id: String) -> ModelDescriptor? {
        models.first { $0.id == id }
    }
}
