import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelManifestTests {
    @Test func manifestIdentifiesShippedEngines() throws {
        let models = ModelManifest.models
        #expect(Set(models.map(\.id)) == ["rnnoise", "apple-vision", "apple-sound"])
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
        #expect(vision.delivery.name == "system")
        #expect(sound.delivery.name == "system")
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
}
