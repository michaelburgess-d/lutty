import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelManifestTests {
    @Test func manifestIdentifiesShippedAndDownloadableEngines() throws {
        let models = ModelManifest.models
        #expect(Set(models.map(\.id)) == [
            "rnnoise", "apple-vision", "apple-sound", "apple-videotoolbox",
            "sam2.1-small", "depth-anything-v2-small",
        ])
        #expect(Set(models.map(\.id)).count == models.count)

        let resource = try rnnoise()
        #expect(resource.version == "v0.2-22-g70f1d25")
        #expect(resource.fileName == "rnnoise-model.lzfse")
        #expect(resource.byteCount == 2_849_789)
        #expect(resource.sha256 == "38d0e081c55abbe17916057a96a7b3e5bd49cc5a968189e52abe3794dbecb0b8")
        #expect(resource.license.spdx == "BSD-3-Clause")
        #expect(resource.license.noticeFile == "COPYING")
        let vision = try #require(models.first { $0.id == "apple-vision" })
        let sound = try #require(models.first { $0.id == "apple-sound" })
        #expect(vision.displayName == "Apple Vision")
        #expect(vision.features == ["auto-frame", "batch-culling", "shot-match", "smart-masks"])
        #expect(vision.delivery.name == "system")
        #expect(sound.delivery.name == "system")

        let sam = try #require(models.first { $0.id == "sam2.1-small" })
        #expect(sam.displayName == "Subject Masks (SAM 2.1 Small)")
        #expect(sam.features == ["smart-masks"])
        #expect(sam.delivery.name == "download")

        let depth = try #require(models.first { $0.id == "depth-anything-v2-small" })
        #expect(depth.displayName == "Depth (Depth Anything V2 Small)")
        #expect(depth.features == ["depth-effects"])
        #expect(depth.delivery.name == "download")
    }

    @Test func downloadableEntriesHavePinnedDigestsURLsTotalsAndNotices() throws {
        let permissiveSPDX: Set<String> = ["MIT", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "CC0-1.0"]
        let sha256Pattern = /^[0-9a-f]{64}$/
        let hfRevisionURLPattern = /^https:\/\/huggingface\.co\/apple\/[A-Za-z0-9._-]+\/resolve\/[0-9a-f]{40}\/.+$/

        let sam = try downloadPackage(id: "sam2.1-small")
        #expect(sam.downloadBytes == 93_893_011)
        #expect(sam.components.map(\.name) == ["ImageEncoder", "PromptEncoder", "MaskDecoder"])
        #expect(sam.requiresAppleSilicon == true)
        #expect(sam.weightClass == .heavy)

        let depth = try downloadPackage(id: "depth-anything-v2-small")
        #expect(depth.downloadBytes == 49_819_122)
        #expect(depth.components.map(\.name) == ["DepthAnythingV2SmallF16"])
        #expect(depth.requiresAppleSilicon == true)
        #expect(depth.weightClass == .heavy)

        for (id, package) in [("sam2.1-small", sam), ("depth-anything-v2-small", depth)] {
            #expect(permissiveSPDX.contains(package.license.spdx))
            let noticeID = try #require(package.license.noticeID)
            let noticeText = try #require(ModelNotices.text(for: noticeID))
            #expect(noticeText.contains("Apache License"))
            #expect(noticeText.contains("Version 2.0"))
            #expect(noticeText.contains(package.license.upstreamURL))
            #expect(!package.components.isEmpty)

            for component in package.components {
                #expect(component.packageName.hasSuffix(".mlpackage"))
                #expect(!component.files.isEmpty)
                for file in component.files {
                    #expect(file.byteCount > 0)
                    #expect(file.sha256.wholeMatch(of: sha256Pattern) != nil,
                            "Invalid SHA-256 for \(id)/\(file.relativePath): \(file.sha256)")
                    #expect(file.url.wholeMatch(of: hfRevisionURLPattern) != nil,
                            "Invalid pinned HF URL for \(id)/\(file.relativePath): \(file.url)")
                    let parsedURL = try #require(URL(string: file.url))
                    #expect(ModelHostPolicy.isAllowedInitialURL(parsedURL))
                    try ModelStore.validateRelativePath(file.relativePath)
                }
            }
        }
    }

    @Test func bundledModelPolicyLimitAndEligibility() throws {
        #expect(ModelManifest.bundledModelByteLimit == 100_000_000)

        let rnnoise = try #require(ModelManifest.model(id: "rnnoise"))
        #expect(rnnoise.isBundleEligible)

        let vision = try #require(ModelManifest.model(id: "apple-vision"))
        let sound = try #require(ModelManifest.model(id: "apple-sound"))
        #expect(!vision.isBundleEligible)
        #expect(!sound.isBundleEligible)

        let sam = try #require(ModelManifest.model(id: "sam2.1-small"))
        let samPackage = try downloadPackage(id: "sam2.1-small")
        #expect(samPackage.downloadBytes <= ModelManifest.bundledModelByteLimit)
        #expect(samPackage.isBundleEligible)
        #expect(sam.isBundleEligible)

        let depth = try #require(ModelManifest.model(id: "depth-anything-v2-small"))
        let depthPackage = try downloadPackage(id: "depth-anything-v2-small")
        #expect(depthPackage.downloadBytes <= ModelManifest.bundledModelByteLimit)
        #expect(depthPackage.isBundleEligible)
        #expect(depth.isBundleEligible)

        let sha = String(repeating: "0", count: 64)
        let license = ModelDescriptor.License(
            spdx: "Apache-2.0",
            upstreamURL: "https://example.com/model",
            noticeFile: "NOTICE.txt"
        )
        let exactLimitPkg = ModelDescriptor.DownloadPackage(
            version: "1.0",
            components: [.init(name: "Net", packageName: "Net.mlpackage", files: [
                .init(relativePath: "weight.bin", url: "https://huggingface.co/a/b/resolve/c/weight.bin",
                      byteCount: ModelManifest.bundledModelByteLimit, sha256: sha),
            ])],
            license: license,
            weightClass: .heavy
        )
        #expect(exactLimitPkg.isBundleEligible)

        let oversizedPkg = ModelDescriptor.DownloadPackage(
            version: "1.0",
            components: [.init(name: "Net", packageName: "Net.mlpackage", files: [
                .init(relativePath: "weight.bin", url: "https://huggingface.co/a/b/resolve/c/weight.bin",
                      byteCount: ModelManifest.bundledModelByteLimit + 1, sha256: sha),
            ])],
            license: license,
            weightClass: .heavy
        )
        #expect(!oversizedPkg.isBundleEligible)
        let oversizedDescriptor = ModelDescriptor(
            id: "oversized-model",
            displayName: "Oversized",
            features: ["captions"],
            delivery: .download(oversizedPkg)
        )
        #expect(!oversizedDescriptor.isBundleEligible)
    }

    @Test func packagedWeightsAndNoticeVerify() throws {
        let resource = try rnnoise()
        let weights = try #require(ModelInventory.bundledWeightsURL)
        let notice = try #require(ModelInventory.bundledNoticeURL)
        #expect(weights.lastPathComponent == resource.fileName)
        #expect(notice.lastPathComponent == resource.license.noticeFile)
        #expect(weights.deletingLastPathComponent() == notice.deletingLastPathComponent())
        try ModelInventory.verify(resource)
        let text = try String(contentsOf: notice, encoding: .utf8)
        #expect(text.contains("Copyright (c) 2005-2017, Xiph.Org Foundation"))
    }

    @Test func everyManifestPathComponentPassesStoreValidators() throws {
        for model in ModelManifest.models {
            try ModelStore.validateSinglePathComponent(model.id, label: "model ID")
            switch model.delivery {
            case .bundled(let resource):
                try ModelStore.validateSinglePathComponent(resource.version, label: "version")
                try ModelStore.validateSinglePathComponent(resource.fileName, label: "file name")
            case .system:
                break
            case .download(let package):
                try ModelStore.validateSinglePathComponent(package.version, label: "version")
                for component in package.components {
                    try ModelStore.validateSinglePathComponent(component.name, label: "component name")
                    try ModelStore.validateSinglePathComponent(component.packageName, label: "package name")
                    for file in component.files {
                        try ModelStore.validateRelativePath(file.relativePath)
                    }
                }
            }
        }
    }

    @Test func everyModelHasItsAcknowledgementNotice() throws {
        for model in ModelManifest.models {
            let text = ModelInventory.noticeText(for: model)
            switch model.delivery {
            case .bundled:
                #expect(text?.contains("Copyright (c) 2005-2017, Xiph.Org Foundation") == true)
            case .download(let package):
                #expect(text != nil)
                #expect(text == ModelNotices.text(for: package.license.noticeID ?? model.id))
            case .system:
                #expect(text == nil)
            }
        }
    }

    @Test func missingWeightsFailBeforeRuntimeProbe() throws {
        let resource = try rnnoise()
        let error = try #require(throws: ModelInventory.VerificationFailure.self) {
            try ModelInventory.verify(resource, weightsAt: nil, noticeAt: nil, runtimeAvailable: false)
        }
        guard case .missing = error else {
            Issue.record("Expected missing weights, got \(error)")
            return
        }
    }

    @Test(arguments: [false, true])
    func tamperedWeightsFailChecksum(oversized: Bool) throws {
        let resource = try rnnoise()
        let weights = try #require(ModelInventory.bundledWeightsURL)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let tampered = scratch.appendingPathComponent(resource.fileName)
        var bytes = try BoundedInput.readRegularFile(weights, limit: resource.byteCount,
                                                     limitMessage: "Packaged test weights exceed their pinned size.")
        if oversized {
            bytes.append(0)
        } else {
            let firstByte = try #require(bytes.first)
            bytes[bytes.startIndex] = firstByte ^ 1
        }
        try bytes.write(to: tampered)

        let error = try #require(throws: ModelInventory.VerificationFailure.self) {
            try ModelInventory.verify(resource, weightsAt: tampered, noticeAt: nil, runtimeAvailable: false)
        }
        guard case .checksum(let message) = error else {
            Issue.record("Expected checksum mismatch, got \(error)")
            return
        }
        #expect(message.contains(oversized ? "exactly 2849789 bytes" : "SHA-256 mismatch"))
    }

    private func rnnoise() throws -> ModelDescriptor.BundledResource {
        let model = try #require(ModelManifest.models.first { $0.id == "rnnoise" })
        let resource: ModelDescriptor.BundledResource?
        if case .bundled(let bundled) = model.delivery { resource = bundled }
        else { resource = nil }
        return try #require(resource)
    }

    private func downloadPackage(id: String) throws -> ModelDescriptor.DownloadPackage {
        let model = try #require(ModelManifest.models.first { $0.id == id })
        let package: ModelDescriptor.DownloadPackage?
        if case .download(let download) = model.delivery { package = download }
        else { package = nil }
        return try #require(package)
    }
}
