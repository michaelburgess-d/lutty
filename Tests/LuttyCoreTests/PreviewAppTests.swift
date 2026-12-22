import AVFoundation
import CoreImage
import Foundation
@testable import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.timeLimit(.minutes(1)))
struct PreviewAppTests {
    private let videoURL = URL(fileURLWithPath: "/clips/interview.mp4")

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    // MARK: - Preview #2: EditHistory Auto preservation on rendering-only undo/redo

    @Test(.fastTest) func editHistoryPreservesAutoAcrossRenderingUndoRedoAndInvalidatesOnInputChange() throws {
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

    // MARK: - Still input defaults

    @Test(.fastTest) func stillDefaultInputAlwaysDisplayEvenWithLogFolderDefault() async throws {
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

    // MARK: - Helpers

    private func renderRGBA8(_ image: CIImage, rect: CGRect, using engine: GradeEngine) -> [UInt8] {
        let width = Int(rect.width)
        let height = Int(rect.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 4,
                                  bounds: rect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        return pixels
    }

    private func renderRGBAf(_ image: CIImage, rect: CGRect, using engine: GradeEngine) -> [Float] {
        let width = Int(rect.width)
        let height = Int(rect.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            engine.context.render(image, toBitmap: buffer.baseAddress!,
                                  rowBytes: width * 4 * MemoryLayout<Float>.size,
                                  bounds: rect, format: .RGBAf, colorSpace: GradeEngine.sRGB)
        }
        return pixels
    }
}
