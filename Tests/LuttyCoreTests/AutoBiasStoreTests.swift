import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutoBiasStoreTests {
    @Test func atomicallyMergesAnArchiveAndKeepsOtherPreferences() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoBias-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = AutoBiasStore(directory: folder.appending(path: "source"))
        let destination = AutoBiasStore(directory: folder.appending(path: "destination"))
        let archive = folder.appending(path: "my-auto.json")
        #expect(try destination.entries().isEmpty)

        let still = AutoBiasKey(profile: .display, kind: .still)
        let stillFallback = AutoBiasKey(kind: .still)
        let video = AutoBiasKey(kind: .video)
        let warmth = try AutoBias(offsets: [.warmth: 0.25])
        let shadow = try AutoBias(offsets: [.shadows: 0.5])
        try source.set([.init(key: still, offset: warmth, strength: 0.5), .init(key: stillFallback, offset: shadow)])
        try source.exportPreferences(to: archive)
        try destination.set([.init(key: still, offset: shadow), .init(key: video, offset: shadow)])
        try destination.importPreferences(from: archive)

        let entries = try destination.entries()
        let exact = AutoBiasStore.resolve(entries, profile: .display, kind: .still)
        #expect(try exact?.resolvedOffset()?.offsets == [.warmth: 0.125])
        #expect(AutoBiasStore.resolve(entries, profile: .cameraRaw, kind: .still)?.offset == shadow)
        #expect(AutoBiasStore.resolve(entries, profile: .appleLog, kind: .video)?.offset == shadow)

        let stored = destination.directory.appending(path: "offsets.json")
        let prior = try Data(contentsOf: stored)
        #expect(try object(prior)["version"] as? Int == 1)
        let duplicate = AutoBiasStore.Entry(key: still, offset: warmth)
        #expect(throws: LuttyError.self) { try destination.set([duplicate, duplicate]) }
        try Data(#"{"version":3,"entries":[]}"#.utf8).write(to: archive)
        #expect(throws: LuttyError.self) { try destination.importPreferences(from: archive) }
        #expect(try Data(contentsOf: stored) == prior)

        let removed = try #require(exact)
        try destination.remove(still)
        try destination.changeStrength(0.1, for: removed)
        #expect(try destination.entries().allSatisfy { $0.key != still })
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func writeStill(_ file: URL, make: String? = nil, model: String? = nil) throws {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try #require(context.makeImage())
        var tiff: [CFString: Any] = [:]
        if let make { tiff[kCGImagePropertyTIFFMake] = make }
        if let model { tiff[kCGImagePropertyTIFFModel] = model }
        let properties: [CFString: Any] = tiff.isEmpty ? [:] : [kCGImagePropertyTIFFDictionary: tiff]
        let destination = try #require(CGImageDestinationCreateWithURL(
            file as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
