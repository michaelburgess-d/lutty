import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.timeLimit(.minutes(2)))
struct ReelCoverTests {
    @Test(.fastTest) func resolvedTimeFollowsTheChosenFrameThroughCutsGapsAndFreezes() {
        // Deleting an earlier part moves the cover with its frame. Deleting the frame itself warns.
        var timeline = TimelineEdits()
        for time in [2.0, 5.0] {
            let split = timeline.split(at: time, sourceDuration: 10.0)
            #expect(split != nil)
        }
        let cover = ReelCover(timeSeconds: 7.0, sourceTimeSeconds: 7.0, gridOffset: 0.25)
        let deletedFirst = timeline.delete(segmentID: timeline.segments(sourceDuration: 10.0)[0].id, sourceDuration: 10.0)
        #expect(deletedFirst)
        let shifted = cover.resolvedTime(in: timeline, sourceDuration: 10.0)
        #expect(!shifted.sourceSegmentDeleted && shifted.warning == nil)
        #expect(abs(shifted.editedSeconds - 5.0) < 1e-3)

        // sourceDuration == 0 or non-finite must not emit a false deleted-segment warning
        let coverAt2 = ReelCover(timeSeconds: 2.0, sourceTimeSeconds: 2.0, gridOffset: 0)
        let zeroDur = coverAt2.resolvedTime(in: TimelineEdits(), sourceDuration: 0)
        #expect(zeroDur.editedSeconds == 2.0)
        #expect(!zeroDur.sourceSegmentDeleted)
        #expect(zeroDur.warning == nil)
        let nanDur = coverAt2.resolvedTime(in: TimelineEdits(), sourceDuration: .nan)
        #expect(!nanDur.sourceSegmentDeleted)
        #expect(nanDur.warning == nil)

        // --keep-gap: 10s clip split at 2s and 5s -> keep [0..2], gap [2..5], delete [5..10]
        var gapTimeline = TimelineEdits()
        gapTimeline.rippleDelete = false
        let gapSplit1 = gapTimeline.split(at: 2.0, sourceDuration: 10.0)
        #expect(gapSplit1 != nil)
        let gapSplit2 = gapTimeline.split(at: 5.0, sourceDuration: 10.0)
        #expect(gapSplit2 != nil)
        let segs1 = gapTimeline.segments(sourceDuration: 10.0)
        let deletedGap = gapTimeline.delete(segmentID: segs1[1].id, sourceDuration: 10.0) // [2..5] becomes black gap
        #expect(deletedGap)
        gapTimeline.rippleDelete = true
        let segs2 = gapTimeline.segments(sourceDuration: 10.0)
        let deletedEnd = gapTimeline.delete(segmentID: segs2[2].id, sourceDuration: 10.0) // [5..10] deleted
        #expect(deletedEnd)

        // Cover from deleted [5..10] must snap into surviving [0..2], NEVER into gap [2..5]
        let gapCoverSrc = ReelCover(timeSeconds: 7.0, sourceTimeSeconds: 7.0)
        let gapResolved = gapCoverSrc.resolvedTime(in: gapTimeline, sourceDuration: 10.0)
        #expect(gapResolved.sourceSegmentDeleted)
        #expect(gapResolved.warning != nil)
        #expect(!gapTimeline.isGap(at: gapResolved.editedSeconds, sourceDuration: 10.0))
        #expect(gapResolved.editedSeconds <= 2.0 && gapResolved.editedSeconds >= 1.9)

        // Cover without sourceTimeSeconds pointing inside gap [2..5] also snaps out of the gap
        let gapCoverNoSrc = ReelCover(timeSeconds: 3.5, sourceTimeSeconds: nil)
        let gapNoSrcResolved = gapCoverNoSrc.resolvedTime(in: gapTimeline, sourceDuration: 10.0)
        #expect(gapNoSrcResolved.sourceSegmentDeleted)
        #expect(gapNoSrcResolved.warning != nil)
        #expect(!gapTimeline.isGap(at: gapNoSrcResolved.editedSeconds, sourceDuration: 10.0))
        #expect(gapNoSrcResolved.editedSeconds <= 2.0)

        // Multi-cut nearest surviving segment: 10s clip split at 2s and 6s, ripple-delete middle [2..6]
        var multiCut = TimelineEdits()
        let mcSplit1 = multiCut.split(at: 2.0, sourceDuration: 10.0)
        #expect(mcSplit1 != nil)
        let mcSplit2 = multiCut.split(at: 6.0, sourceDuration: 10.0)
        #expect(mcSplit2 != nil)
        let middleSeg = multiCut.segments(sourceDuration: 10.0)[1]
        let deletedMiddle = multiCut.delete(segmentID: middleSeg.id, sourceDuration: 10.0)
        #expect(deletedMiddle)

        // src = 5.5 is closer to surviving [6..10] (edited start 2.0)
        let nearRight = ReelCover(timeSeconds: 5.5, sourceTimeSeconds: 5.5).resolvedTime(in: multiCut, sourceDuration: 10.0)
        #expect(nearRight.sourceSegmentDeleted)
        #expect(abs(nearRight.editedSeconds - 2.0) < 1e-4)

        // src = 2.5 is closer to surviving [0..2] (edited end 2.0 - holdMargin)
        let nearLeft = ReelCover(timeSeconds: 2.5, sourceTimeSeconds: 2.5).resolvedTime(in: multiCut, sourceDuration: 10.0)
        #expect(nearLeft.sourceSegmentDeleted)
        #expect(abs(nearLeft.editedSeconds - (2.0 - MultiPreviewCell.holdMargin)) < 1e-4)

        // Freeze-frame hold: 10s clip with 2s freeze at 2.0s -> freeze spans edited [2.0..4.0] with sourceStart == 2.0
        var freezeTimeline = TimelineEdits()
        let freezeID = freezeTimeline.insertFreezeFrame(
            at: CMTime(seconds: 2.0, preferredTimescale: 600),
            duration: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceDuration: CMTime(seconds: 10.0, preferredTimescale: 600)
        )
        #expect(freezeID != nil)
        let freezeCover = ReelCover(timeSeconds: 3.0, sourceTimeSeconds: 2.0)
        let freezeResolved = freezeCover.resolvedTime(in: freezeTimeline, sourceDuration: 10.0)
        #expect(!freezeResolved.sourceSegmentDeleted)
        #expect(freezeResolved.warning == nil)
        #expect(abs(freezeResolved.editedSeconds - 3.0) < 1e-4)
    }

    @Test(.mediaTest) func exportCoverMatchesFrameCaptureAndWrites1080x1920SRGB() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-reel-cover-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A 9:16 clip that is red for its first second and blue for its second.
        let clipURL = dir.appending(path: "reel-sample.mp4")
        try await writeTestVideo(to: clipURL, width: 64, height: 114, frameCount: 60, colorForFrame: { frame in
            frame < 30 ? (220, 40, 40) : (40, 80, 220)
        })

        var grade = Grade()
        grade.look = Cube(stock: .warm)
        grade.strength = 0.7
        grade.reelCover = ReelCover(timeSeconds: 1.2, sourceTimeSeconds: 1.2, gridOffset: 0.0)
        var overlay = TextOverlay(kind: .title)
        overlay.content = "COVER"
        overlay.start = 1.0
        overlay.end = 2.0
        grade.textOverlays = [overlay]

        let videoDest = dir.appending(path: "reel-sample__instagram-reel.mp4")
        let coverDest = ReelCover.coverDestination(for: videoDest)
        #expect(coverDest.lastPathComponent == "reel-sample__instagram-reel__cover.jpg")

        let exported = try await ReelCover.exportCover(
            from: clipURL,
            grade: grade,
            to: coverDest,
            preset: "instagram-reel",
            aspect: "keep",
            includeLocation: false
        )
        #expect(exported.destination == coverDest)
        #expect(exported.width == 1080)
        #expect(exported.height == 1920)
        #expect(FileManager.default.fileExists(atPath: coverDest.path))
        let coverDelivery = try #require(exported.delivery)
        #expect(coverDelivery.report.outcome == .passed)
        #expect(coverDelivery.report.applies(to: coverDest))

        // GIF and WebP files are checked for opening, dimensions, and frame count.
        let gifURL = dir.appending(path: "sample.gif")
        let gifDest = try #require(CGImageDestinationCreateWithURL(gifURL as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let rgb = CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: 8 * 8 * 4)
        for i in 0..<(8 * 8) {
            bytes[i * 4] = 200; bytes[i * 4 + 1] = 80; bytes[i * 4 + 2] = 40; bytes[i * 4 + 3] = 255
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let sampleFrame = try #require(CGImage(
            width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8 * 4,
            space: rgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        CGImageDestinationAddImage(gifDest, sampleFrame, nil)
        CGImageDestinationAddImage(gifDest, sampleFrame, nil)
        #expect(CGImageDestinationFinalize(gifDest))

        let goodGIF = try await DeliveryInspector.quick(
            gifURL, expecting: DeliveryExpectation(kind: .still, width: 8, height: 8, container: "gif", frameCount: 2))
        #expect(goodGIF.outcome == .passed)
        let wrongCountGIF = try await DeliveryInspector.quick(
            gifURL, expecting: DeliveryExpectation(kind: .still, width: 8, height: 8, container: "gif", frameCount: 3))
        #expect(wrongCountGIF.outcome == .failed && wrongCountGIF.findings.contains { $0.check == .timing })
        let wrongSizeGIF = try await DeliveryInspector.quick(
            gifURL, expecting: DeliveryExpectation(kind: .still, width: 16, height: 16, container: "gif", frameCount: 2))
        #expect(wrongSizeGIF.outcome == .failed && wrongSizeGIF.findings.contains { $0.check == .dimensions })

        let webpURL = dir.appending(path: "sample.webp")
        try #require(Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA=")).write(to: webpURL)
        let goodWebP = try await DeliveryInspector.quick(
            webpURL, expecting: DeliveryExpectation(kind: .still, width: 1, height: 1, container: "webp", frameCount: 1))
        #expect(goodWebP.outcome == .passed)
        let wrongCountWebP = try await DeliveryInspector.quick(
            webpURL, expecting: DeliveryExpectation(kind: .still, width: 1, height: 1, container: "webp", frameCount: 2))
        #expect(wrongCountWebP.outcome == .failed && wrongCountWebP.findings.contains { $0.check == .timing })

        let cgImage = try loadCGImage(at: coverDest)
        #expect(cgImage.width == 1080)
        #expect(cgImage.height == 1920)
        let colorSpaceName = cgImage.colorSpace?.name as String? ?? ""
        #expect(colorSpaceName.lowercased().contains("srgb") || cgImage.colorSpace == GradeEngine.sRGB)

        // Frame at 1.2s is in the blue half (not red)
        let sample = try cornerRGB(of: cgImage)
        #expect(sample.b > sample.r + 40, "Expected blue-dominant cover frame at 1.2s, got rgb=\(sample)")

        // Parity check against ProductionExport.renderPreview across the FULL frame (including center "COVER" text)
        let engine = GradeEngine()
        let plan = try await ProductionExport.plan(
            source: clipURL,
            grade: grade,
            destination: videoDest,
            preset: "instagram-reel",
            aspect: "keep"
        )
        let captured = try await engine.editedVideoFrameWithOwner(
            from: clipURL,
            at: exported.resolvedTime.editedSeconds,
            with: grade
        )
        let prepared = try await engine.preparedGrade(for: clipURL, with: grade)
        let previewImage = ProductionExport.renderPreview(
            captured.image,
            plan: plan,
            grade: prepared,
            engine: engine,
            time: captured.time,
            pictureOwner: captured.pictureOwner
        )
        let mappedPreview = StillGamutMapping.apply(plan.viewingTransform.apply(to: previewImage), to: .sRGB)
        let previewCG = try #require(engine.context.createCGImage(
            mappedPreview,
            from: CGRect(x: 0, y: 0, width: plan.width, height: plan.height),
            format: .RGBA8,
            colorSpace: StillColorSpace.sRGB.cgColorSpace
        ))
        let exportBytes = try rgbaBytes(of: cgImage)
        let previewBytes = try rgbaBytes(of: previewCG)
        #expect(exportBytes.count == previewBytes.count)

        let width = cgImage.width
        let height = cgImage.height
        var totalAbsDiff = 0
        var sampleCount = 0
        var exportBrightCenterPixels = 0
        var previewBrightCenterPixels = 0
        for y in stride(from: 0, to: height, by: 4) {
            let inCenterY = y >= (height * 30) / 100 && y <= (height * 70) / 100
            for x in stride(from: 0, to: width, by: 4) {
                let idx = (y * width + x) * 4
                let dr = abs(Int(exportBytes[idx]) - Int(previewBytes[idx]))
                let dg = abs(Int(exportBytes[idx + 1]) - Int(previewBytes[idx + 1]))
                let db = abs(Int(exportBytes[idx + 2]) - Int(previewBytes[idx + 2]))
                totalAbsDiff += dr + dg + db
                sampleCount += 3
                if inCenterY && x >= (width * 15) / 100 && x <= (width * 85) / 100 {
                    if exportBytes[idx] > 180 && exportBytes[idx + 1] > 180 && exportBytes[idx + 2] > 180 {
                        exportBrightCenterPixels += 1
                    }
                    if previewBytes[idx] > 180 && previewBytes[idx + 1] > 180 && previewBytes[idx + 2] > 180 {
                        previewBrightCenterPixels += 1
                    }
                }
            }
        }
        let meanAbsDiff = Double(totalAbsDiff) / Double(max(1, sampleCount))
        #expect(meanAbsDiff <= 4.0, "Full-frame cover mean channel diff too high: \(meanAbsDiff)")
        #expect(previewBrightCenterPixels > 50, "Expected timed 'COVER' text overlay in preview center")
        #expect(exportBrightCenterPixels > 50, "Expected timed 'COVER' text overlay in exported cover JPEG")
        let ratio = Double(exportBrightCenterPixels) / Double(max(1, previewBrightCenterPixels))
        #expect(ratio >= 0.8 && ratio <= 1.25, "Center text pixel coverage mismatch: export=\(exportBrightCenterPixels) preview=\(previewBrightCenterPixels)")

        let previewSample = try cornerRGB(of: previewCG)
        #expect(abs(Int(sample.r) - Int(previewSample.r)) <= 6)
        #expect(abs(Int(sample.g) - Int(previewSample.g)) <= 6)
        #expect(abs(Int(sample.b) - Int(previewSample.b)) <= 6)
    }

    // MARK: - Helpers

    private func loadCGImage(at url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private func cornerRGB(of image: CGImage) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let bytes = try rgbaBytes(of: image)
        let width = image.width
        let x = 24
        let y = 24
        let idx = (y * width + x) * 4
        return (bytes[idx], bytes[idx + 1], bytes[idx + 2])
    }
}
