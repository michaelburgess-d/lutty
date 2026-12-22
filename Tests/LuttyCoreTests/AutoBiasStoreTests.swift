import Foundation
import LuttyTestSupport
import Testing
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
        #expect(try (JSONSerialization.jsonObject(with: prior) as? [String: Any])?["version"] as? Int == 1)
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
}
