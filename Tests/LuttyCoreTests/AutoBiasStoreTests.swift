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

        try verifyStageTwoSuggestions(in: folder)
    }

    private func verifyStageTwoSuggestions(in folder: URL) throws {
        let store = AutoBiasStore(directory: folder.appending(path: "suggestions"))
        let camA = try #require(AutoBiasCameraIdentity(make: "Apple", model: "iPhone 17 Pro"))
        let camB = try #require(AutoBiasCameraIdentity(make: "Sony", model: "ILCE-7M4"))
        let keyAStill = AutoBiasSuggestionKey(camera: camA, kind: .still)
        let keyAVideo = AutoBiasSuggestionKey(camera: camA, kind: .video)
        let keyBStill = AutoBiasSuggestionKey(camera: camB, kind: .still)

        // Same file nudged 5 times counts as 1 file, never 5.
        for step in 1...5 {
            let bias = try AutoBias(offsets: [.warmth: 0.04 * Double(step)])
            #expect(try store.recordObservation(fileID: "same-file", key: keyAStill, offset: bias) == nil)
        }
        try store.removeObservedFiles(["same-file"])

        let warmthBias = try AutoBias(offsets: [.warmth: 0.2])

        // Four files on Camera A still + 3 on Camera A video + 3 on Camera B still stay below the 5-file threshold.
        for (index, value) in [0.10, 0.12, 0.14, 0.08].enumerated() {
            let bias = try AutoBias(offsets: [.warmth: value])
            #expect(try store.recordObservation(fileID: "a-still-\(index)", key: keyAStill, offset: bias) == nil)
        }
        for index in 0..<3 {
            #expect(try store.recordObservation(fileID: "a-video-\(index)", key: keyAVideo, offset: warmthBias) == nil)
            #expect(try store.recordObservation(fileID: "b-still-\(index)", key: keyBStill, offset: warmthBias) == nil)
        }
        #expect(try store.suggestion(for: keyAStill) == nil)
        #expect(try store.suggestion(for: keyAVideo) == nil)
        #expect(try store.suggestion(for: keyBStill) == nil)

        // Opposite sign on the 5th file prevents a suggestion; switching that 5th file to the same sign triggers it.
        #expect(try store.recordObservation(
            fileID: "a-still-4", key: keyAStill, offset: try AutoBias(offsets: [.warmth: -0.10])
        ) == nil)
        let offered = try #require(store.recordObservation(
            fileID: "a-still-4", key: keyAStill, offset: try AutoBias(offsets: [.warmth: 0.16])
        ))
        #expect(offered.key == keyAStill)
        #expect(offered.fileCount == 5)
        #expect(offered.controls == [.warmth])
        #expect(offered.offset.offsets == [.warmth: 0.12])
        #expect(offered.prompt == "You usually add warmth after Auto Adjust. Remember these tweaks?")

        // Undoing the 5th file retracts its observation and clears the suggestion.
        try store.removeObservedFiles(["a-still-4"])
        #expect(try store.suggestion(for: keyAStill) == nil)

        // Re-applying manually restores the suggestion; accepting saves the average and clears the suggestion.
        let restored = try #require(store.recordObservation(
            fileID: "a-still-4", key: keyAStill, offset: try AutoBias(offsets: [.warmth: 0.16])
        ))
        // A damaged suggestions file never stops tweaks being saved, and is replaced so suggestions work again.
        let evidenceFile = store.directory.appending(path: "suggestions.json")
        let healthy = try Data(contentsOf: evidenceFile)
        try Data("{damaged".utf8).write(to: evidenceFile)
        try store.acceptSuggestion(restored)
        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: evidenceFile)) is [String: Any])
        try Data("{damaged".utf8).write(to: evidenceFile)
        _ = try store.recordObservation(fileID: "after-damage", key: keyBStill, offset: warmthBias)
        #expect(try store.suggestionEvidence().groups.map(\.observations.count) == [1])
        try healthy.write(to: evidenceFile)
        try store.set([.init(key: keyAStill.autoBiasKey, offset: restored.offset)])
        #expect(try store.suggestion(for: keyAStill) == nil)
        let savedEntries = try store.entries()
        #expect(AutoBiasStore.resolve(savedEntries, camera: camA, profile: .display, kind: .still)?.offset == restored.offset)

        // Exported preferences contain only offsets, never local suggestion evidence.
        let exported = folder.appending(path: "exported-suggestions-check.json")
        try store.exportPreferences(to: exported)
        let exportedJSON = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: exported)) as? [String: Any])
        #expect(exportedJSON["entries"] != nil && exportedJSON["evidence"] == nil && exportedJSON["dismissed"] == nil)

        // Dismissed suggestions stay dismissed across store reloads and additional tweaks.
        try store.removeObservedFiles(Set((0..<3).map { "b-still-\($0)" }))
        for (index, value) in [-0.10, -0.20, -0.15, -0.05].enumerated() {
            #expect(try store.recordObservation(
                fileID: "b-neg-\(index)", key: keyBStill, offset: try AutoBias(offsets: [.contrast: value])
            ) == nil)
        }
        let contrastOffer = try #require(store.recordObservation(
            fileID: "b-neg-4", key: keyBStill, offset: try AutoBias(offsets: [.contrast: -0.25])
        ))
        #expect(contrastOffer.offset.offsets == [.contrast: -0.15])
        #expect(contrastOffer.prompt.contains("reduce contrast"))
        try store.dismissSuggestion(for: keyBStill)

        let reopened = AutoBiasStore(directory: store.directory)
        #expect(try reopened.suggestion(for: keyBStill) == nil)
        for index in 5..<10 {
            #expect(try reopened.recordObservation(
                fileID: "b-neg-\(index)", key: keyBStill, offset: try AutoBias(offsets: [.contrast: -0.20])
            ) == nil)
        }
        #expect(try reopened.suggestion(for: keyBStill) == nil)

        // An already-saved offset for camera + kind suppresses suggestions for that key.
        try reopened.set(.init(key: keyAVideo.autoBiasKey, offset: try AutoBias(offsets: [.shadows: 0.2])))
        for index in 0..<6 {
            #expect(try reopened.recordObservation(
                fileID: "a-vid-saved-\(index)", key: keyAVideo, offset: try AutoBias(offsets: [.shadows: 0.25])
            ) == nil)
        }
        #expect(try reopened.suggestion(for: keyAVideo) == nil)

        // What is kept on disk names no file or folder.
        let photo = URL(fileURLWithPath: "/Users/someone/Pictures/holiday.jpg")
        let photoID = AutoBiasSuggestionEvidence.fileIdentifier(for: photo)
        let camC = try #require(AutoBiasCameraIdentity(make: "Fujifilm", model: "X100VI"))
        let keyC = AutoBiasSuggestionKey(camera: camC, kind: .still)
        #expect(try reopened.recordObservation(fileID: photoID, key: keyC, offset: warmthBias) == nil)
        let kept = try String(contentsOf: evidenceFile, encoding: .utf8)
        #expect(kept.contains(photoID))
        for word in ["someone", "Pictures", "holiday", "jpg"] { #expect(!kept.contains(word)) }

        // A file from a newer Lutty is left alone, and tweaks still save.
        let newer = Data(#"{"version":99,"later":true}"#.utf8)
        try newer.write(to: evidenceFile)
        try reopened.set(.init(key: keyC.autoBiasKey, offset: warmthBias))
        #expect(try reopened.entries().contains { $0.key == keyC.autoBiasKey })
        #expect(try Data(contentsOf: evidenceFile) == newer)
    }
}
