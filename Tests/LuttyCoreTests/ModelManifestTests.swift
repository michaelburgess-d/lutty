import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelManifestTests {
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

    private func downloadPackage(id: String) throws -> ModelDescriptor.DownloadPackage {
        let model = try #require(ModelManifest.models.first { $0.id == id })
        let package: ModelDescriptor.DownloadPackage?
        if case .download(let download) = model.delivery { package = download }
        else { package = nil }
        return try #require(package)
    }
}
