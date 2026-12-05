import AVFoundation
import CoreImage
import Foundation
@testable import LuttyCore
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

    private static var sampleARW: URL {
        repoRoot.appending(path: "Samples/Media/Sony-a7IV.ARW")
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

    @Test(.tags(.media), .mediaTest) func rawPreviewCacheReusesDevelopedImageAndInvalidatesOnModification() throws {
        let engine = GradeEngine()
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-raw-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let raw = tempDir.appending(path: "copy.arw")
        try FileManager.default.copyItem(at: Self.sampleARW, to: raw)
        let cache = PreviewMedia.RawPreviewCache()

        let cached = try cache.openStill(raw, using: engine)
        #expect(try cache.openStill(raw, using: engine) === cached)

        // The cache stores the oversampled development reduced to preview size; it keeps the long edge of the
        // direct preview-scale development, so the viewer's switch to full resolution is unchanged.
        let direct = try PreviewMedia.RawPreviewCache.developPreview(raw, using: engine, lensCorrection: true,
                                                                     input: .display)
        #expect(cached.extent == direct.extent)
        let reduced = try engine.openStill(raw, preview: true).extent
        #expect(abs(direct.extent.width - reduced.width) <= 1 && abs(direct.extent.height - reduced.height) <= 1)
        #expect(PreviewMedia.RawPreviewCache.isReducedPreview(cached, for: raw))
        // Develop the same full frame in both paths. A small ROI can make CIRAWFilter
        // produce different pixels than a full-frame development.
        let rect = direct.extent
        let center = (Int(rect.height) / 2 * Int(rect.width) + Int(rect.width) / 2) * 4
        for exposure in [-2.0, 0.0, 2.0] {
            var grade = Grade()
            grade.autoMode = .off
            grade.picture.exposure = exposure
            let reference = renderRGBA8(engine.render(direct, with: grade), rect: rect, using: engine)
            let actual = renderRGBA8(engine.render(cached, with: grade), rect: rect, using: engine)
            #expect(reference[center + 3] == 255)
            #expect(reference[center] > 0)
            let difference = zip(reference, actual).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(difference <= 2)
        }

        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
                                              ofItemAtPath: raw.path)
        let refreshed = try cache.openStill(raw, using: engine)
        #expect(refreshed !== cached)
        cache.clear()
        #expect(try cache.openStill(raw, using: engine) !== refreshed)
    }

    // MARK: - Preview #7: Lanczos minification eliminates bilinear moire

    @Test(.fastTest) func lanczosDownscaleEliminatesStripeMoireAndPreservesBorders() throws {
        let engine = GradeEngine()
        // 3 px period (alternating stripes) reduced 4.3x mirrors preview.md finding #7.
        let sourceWidth = 1290
        let sourceHeight = 64
        let stripes = makeStripesImage(width: sourceWidth, height: sourceHeight, period: 3)

        let targetWidth = Int((Double(sourceWidth) / 4.3).rounded()) // 300
        let targetHeight = Int((Double(sourceHeight) / 4.3).rounded())
        let downscaled = PreviewMedia.scaled(stripes, longEdge: targetWidth)
        #expect(Int(downscaled.extent.width) == targetWidth)
        #expect(Int(downscaled.extent.height) == targetHeight)

        let interior = CGRect(x: 16, y: 4, width: targetWidth - 32, height: targetHeight - 8)
        let pixels = renderRGBAf(downscaled, rect: interior, using: engine)
        let red = stride(from: 0, to: pixels.count, by: 4).map { Double(pixels[$0]) }
        let mean = red.reduce(0, +) / Double(red.count)
        let standardDeviation = sqrt(red.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(red.count))
        #expect((0.25...0.65).contains(mean))
        #expect(standardDeviation < 0.02)

        // Verify solid opaque image does not darken on borders due to unclamped exterior sampling.
        let solid = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1))
            .cropped(to: CGRect(x: 10, y: 20, width: 400, height: 200))
        let reducedSolid = PreviewMedia.scaled(solid, longEdge: 100)
        #expect(reducedSolid.extent == CGRect(x: 0, y: 0, width: 100, height: 50))
        let borderPixels = renderRGBA8(reducedSolid, rect: CGRect(x: 0, y: 0, width: 100, height: 1), using: engine)
        let firstRed = borderPixels[0]
        let middleRed = borderPixels[50 * 4]
        #expect(borderPixels[3] == 255)
        #expect(middleRed > 100)
        #expect(abs(Int(firstRed) - Int(middleRed)) <= 2)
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

    @Test(.fastTest) func pinnedLRUCacheProtectsVisibleTilesAndEvictsOldestUnpinned() {
        var cache = PinnedLRUCache<Int>(capacity: 2)
        #expect(cache.insert(0).isEmpty)
        #expect(cache.insert(1).isEmpty)
        cache.touch(0)
        #expect(cache.insert(2) == [1])

        cache.pin(0)
        cache.pin(0)
        cache.pin(2)
        cache.pin(3)
        #expect(cache.insert(3).isEmpty)
        #expect(cache.contains(0) && cache.contains(2) && cache.contains(3))

        #expect(cache.unpin(0).isEmpty)
        #expect(cache.unpin(0) == [0])
        #expect(cache.contains(2) && cache.contains(3))

        cache.clearEntries()
        #expect(!cache.contains(3))
        #expect(cache.isPinned(3))
        #expect(cache.insert(3).isEmpty)
        #expect(cache.insert(4).isEmpty)
        #expect(cache.insert(5) == [4])
        #expect(cache.contains(3))
    }

    @Test(.tags(.media), .mediaTest) func rippleDeletePreservesTheExactViewerSeekTime() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "seek.mp4")
        try await writeTestVideo(to: source, frameRate: .ntsc29_97, frameCount: 120)
        let frames = try await VideoFrameTimeline.load(from: source)
        let duration = await frames.duration
        let start = CMTime(value: 60_060, timescale: 30_000)
        let end = CMTime(value: 90_090, timescale: 30_000)
        var edits = TimelineEdits()
        let earlier = try await edits.split(at: start.seconds, using: frames)
        let later = try await edits.split(at: end.seconds, using: frames)
        let first = try #require(earlier)
        let second = try #require(later)
        #expect(first.time == start)
        #expect(second.time == end)

        let removed = try #require(edits.segments(sourceDuration: duration).first { $0.id == first.id })
        let deleted = edits.delete(segmentID: removed.id, sourceDuration: duration)
        try #require(deleted)
        let kept = try #require(edits.segments(sourceDuration: duration).first { $0.id == second.id })
        #expect(kept.startTime == removed.startTime)
        #expect(kept.startTime == start)
        #expect(kept.sourceStartTime == end)

        let composition = try await edits.asset(from: source)
        let generator = AVAssetImageGenerator(asset: composition)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (_, actual) = try await generator.image(at: removed.startTime)
        #expect(actual == start)
    }

    // MARK: - Helpers

    private func makeStripesImage(width: Int, height: Int, period: Int) -> CIImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8 = (x % period) == 0 ? 255 : 0
                let offset = (y * width + x) * 4
                bytes[offset] = value
                bytes[offset + 1] = value
                bytes[offset + 2] = value
                bytes[offset + 3] = 255
            }
        }
        let data = Data(bytes)
        return CIImage(bitmapData: data, bytesPerRow: width * 4,
                       size: CGSize(width: width, height: height),
                       format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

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
