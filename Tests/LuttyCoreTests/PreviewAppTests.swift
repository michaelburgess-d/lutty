import CoreImage
import Foundation
@testable import LuttyCore
import LuttyTestSupport
import os
import Testing

/// What the preview keeps, measures again and opens. No footage is decoded.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PreviewAppTests {
    private let videoURL = URL(fileURLWithPath: "/clips/interview.mp4")

    @Test func editHistoryPreservesAutoAcrossRenderingUndoRedoAndInvalidatesOnInputChange() throws {
        var base = Grade()
        base.input = .slog3Cine
        base.rendering = .standard
        base.autoMode = .auto
        let measured = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 0.75)
        base.autoAdjustment = measured

        var punchy = base
        punchy.rendering = .punchy

        var history = EditHistory()
        let recordedRendering = history.record([.init(media: videoURL, before: base, after: punchy)],
                                               label: "Change Log Rendering", scope: .styles)
        #expect(recordedRendering)

        let undone = try #require(history.perform(.undo, current: { _ in punchy }) { _ in .unmarked })
        let restoredStandard = try #require(undone.grades[videoURL])
        #expect(restoredStandard.rendering == .standard)
        #expect(restoredStandard.autoAdjustment == measured)

        let redone = try #require(history.perform(.redo, current: { _ in restoredStandard }) { _ in .unmarked })
        let restoredPunchy = try #require(redone.grades[videoURL])
        #expect(restoredPunchy.rendering == .punchy)
        #expect(restoredPunchy.autoAdjustment == measured)

        var display = restoredPunchy
        display.input = .display
        let recordedInput = history.record([.init(media: videoURL, before: restoredPunchy, after: display)],
                                           label: "Change Input Profile", scope: .styles)
        #expect(recordedInput)
        let inputUndo = try #require(history.perform(.undo, current: { _ in display }) { _ in .unmarked })
        let restoredInput = try #require(inputUndo.grades[videoURL])
        #expect(restoredInput.input == .slog3Cine)
        #expect(restoredInput.autoAdjustment == nil)

        var withTech = restoredPunchy
        withTech.technicalLook = Cube(stock: .warm)
        var techHistory = EditHistory()
        let recordedLUT = techHistory.record([.init(media: videoURL, before: restoredPunchy, after: withTech)],
                                             label: "Change Technical Look", scope: .styles)
        #expect(recordedLUT)
        let techUndo = try #require(techHistory.perform(.undo, current: { _ in withTech }) { _ in .unmarked })
        let restoredTechnical = try #require(techUndo.grades[videoURL])
        #expect(restoredTechnical.technicalLook == nil)
        #expect(restoredTechnical.autoAdjustment == nil)

        var toneOnly = restoredPunchy
        toneOnly.autoMode = .tone
        var autoHistory = EditHistory()
        let recordedAuto = autoHistory.record([.init(media: videoURL, before: restoredPunchy, after: toneOnly)],
                                               label: "Change Auto", scope: .styles)
        #expect(recordedAuto)
        let autoUndo = try #require(autoHistory.perform(.undo, current: { _ in toneOnly }) { _ in .unmarked })
        #expect(autoUndo.grades[videoURL]?.autoMode == .auto)
        #expect(autoUndo.grades[videoURL]?.autoAdjustment == nil)
    }

    @Test func stillDefaultInputAlwaysDisplayEvenWithLogFolderDefault() async throws {
        let stillURLs = [
            URL(fileURLWithPath: "/folder/photo.jpg"),
            URL(fileURLWithPath: "/folder/raw.arw"),
            URL(fileURLWithPath: "/folder/graphic.png"),
            URL(fileURLWithPath: "/folder/iphone.heic"),
        ]
        for url in stillURLs {
            #expect(PreviewMedia.defaultInput(for: url, inherited: .slog3Cine) == .display)
            #expect(PreviewMedia.defaultInput(for: url, inherited: .slog3Gamut3) == .display)
            #expect(PreviewMedia.defaultInput(for: url, inherited: nil) == .display)
        }

        // Videos still honor inherited log folder defaults and MediaFiles fallback.
        #expect(PreviewMedia.defaultInput(for: videoURL, inherited: .slog3Cine) == .slog3Cine)
        #expect(PreviewMedia.defaultInput(for: videoURL, inherited: .slog3Gamut3) == .slog3Gamut3)
        #expect(PreviewMedia.defaultInput(for: videoURL, inherited: nil) == .display)
        let knownLog = URL(fileURLWithPath: "/folder/SLog3-Cine-MovingChart.mp4")
        #expect(PreviewMedia.defaultInput(for: knownLog, inherited: nil) == .slog3Cine)

        // Confirm preview default agrees with export's preparedGrade for stills.
        let engine = GradeEngine()
        var logGrade = Grade()
        logGrade.input = .slog3Cine
        logGrade.autoMode = .off
        let prepared = try await engine.preparedGrade(for: stillURLs[0], with: logGrade)
        #expect(prepared.input == .display)
        #expect(prepared.input == PreviewMedia.defaultInput(for: stillURLs[0], inherited: .slog3Cine))
    }

    @Test func rawPreviewsAreKeyedByFileAndDevelopSettings() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyRawPreview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let raw = folder.appending(path: "a.arw"), still = folder.appending(path: "a.jpg")
        for file in [raw, still] { try Data(file.lastPathComponent.utf8).write(to: file) }

        let engine = GradeEngine()
        let developed = OSAllocatedUnfairLock(initialState: 0)
        let store = RawPreviewStore(byteLimit: 1 << 20) { _, _, _, _ in
            developed.withLock { $0 += 1 }
            return CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        for _ in 0..<2 {
            _ = try store.openStill(raw, using: engine)
            _ = try store.openStill(raw, using: engine, lensCorrection: false)
            _ = try store.openStill(raw, using: engine, input: .cameraRaw)
        }
        #expect(developed.withLock { $0 } == 3)
        // A changed file is developed again, and so is one that was dropped from memory.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                              ofItemAtPath: raw.path)
        _ = try store.openStill(raw, using: engine)
        #expect(developed.withLock { $0 } == 4)
        store.clear()
        _ = try store.openStill(raw, using: engine)
        #expect(developed.withLock { $0 } == 5)
        // Other stills are opened every time.
        for _ in 0..<2 { _ = try store.openStill(still, using: engine) }
        #expect(developed.withLock { $0 } == 7)
    }
}
