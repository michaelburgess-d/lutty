import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private func readVideoTimestamps(from asset: AVAsset) async throws -> [CMTime] {
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? LuttyError.message("Failed to start AVAssetReader.")
    }
    var times: [CMTime] = []
    while let sample = output.copyNextSampleBuffer() {
        times.append(CMSampleBufferGetPresentationTimeStamp(sample))
    }
    if let error = reader.error { throw error }
    return times
}

private func renderRGBA(_ image: CIImage, engine: GradeEngine) -> (width: Int, height: Int, pixels: [UInt8]) {
    let bounds = image.extent.integral
    let width = Int(bounds.width)
    let height = Int(bounds.height)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        engine.context.render(
            image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
            bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB
        )
    }
    return (width, height, pixels)
}

private func minBorderLuma(of image: CIImage, engine: GradeEngine) -> UInt8 {
    let (width, height, pixels) = renderRGBA(image, engine: engine)
    var minimum: UInt8 = 255
    func inspect(x: Int, y: Int) {
        let offset = (y * width + x) * 4
        let c = min(pixels[offset], min(pixels[offset + 1], pixels[offset + 2]))
        if c < minimum { minimum = c }
    }
    for x in 0..<width {
        inspect(x: x, y: 0)
        inspect(x: x, y: height - 1)
    }
    for y in 0..<height {
        inspect(x: 0, y: y)
        inspect(x: width - 1, y: y)
    }
    return minimum
}

// MARK: - 1. NTSC rational frame rates (video #1)

@Suite(.serialized, .timeLimit(.minutes(1))) struct FrameRateGeometryTests {
    private static let videoURL = URL(fileURLWithPath: "/synthetic.mp4")

    @Test(.fastTest) func ntscAndIntegerFrameRateResolutionMatchesReportCases() throws {
        #expect(FrameRate.matching(23.976) == .ntsc23_976)
        #expect(FrameRate.matching(29.97) == .ntsc29_97)
        #expect(FrameRate.matching(59.94) == .ntsc59_94)
        #expect(FrameRate.matching(119.88) == .ntsc119_88)

        func resolve(preset: String, fps: Double) throws -> ProductionExport.Plan {
            let config = try ProductionExport.Configuration(source: Self.videoURL, preset: preset, settings: [:])
            return try config.resolve(
                bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                grade: Grade(), aspect: "keep", ext: "mp4", duration: 5, fps: fps
            )
        }

        // NTSC rates pass through without regridding
        let p23976 = try resolve(preset: "youtube-1080p", fps: 24000.0 / 1001.0)
        #expect(p23976.frameRate == .ntsc23_976)
        #expect(!p23976.regridsFrameRate)
        #expect(p23976.frameStep == nil)

        let p5994_4k = try resolve(preset: "youtube-4k", fps: 60000.0 / 1001.0)
        #expect(p5994_4k.frameRate == .ntsc59_94)
        #expect(!p5994_4k.regridsFrameRate)
        #expect(p5994_4k.frameStep == nil)

        for preset in ["youtube-1080p", "instagram-feed", "instagram-story", "whatsapp-480p"] {
            let plan = try resolve(preset: preset, fps: 30000.0 / 1001.0)
            #expect(plan.frameRate == .ntsc29_97)
            #expect(!plan.regridsFrameRate)
            #expect(plan.frameStep == nil)
        }

        // Instagram keeps 24 and 25 without regridding
        for preset in ["instagram-feed", "instagram-story"] {
            let p24 = try resolve(preset: preset, fps: 24)
            #expect(p24.frameRate == .rate24)
            #expect(!p24.regridsFrameRate)

            let p25 = try resolve(preset: preset, fps: 25)
            #expect(p25.frameRate == .rate25)
            #expect(!p25.regridsFrameRate)
        }

        // Higher rates use integer divisors, never cadence changes
        let p5994_1080 = try resolve(preset: "youtube-1080p", fps: 60000.0 / 1001.0)
        #expect(p5994_1080.frameRate == .ntsc29_97)
        #expect(p5994_1080.regridsFrameRate)
        #expect(p5994_1080.frameStep == CMTime(value: 1001, timescale: 30_000))

        let p11988_4k = try resolve(preset: "youtube-4k", fps: 120000.0 / 1001.0)
        #expect(p11988_4k.frameRate == .ntsc59_94)
        #expect(p11988_4k.regridsFrameRate)

        let p11988_1080 = try resolve(preset: "youtube-1080p", fps: 120000.0 / 1001.0)
        #expect(p11988_1080.frameRate == .ntsc29_97)
        #expect(p11988_1080.regridsFrameRate)

        let p100_4k = try resolve(preset: "youtube-4k", fps: 100)
        #expect(p100_4k.frameRate == .rate50)
        #expect(p100_4k.regridsFrameRate)

        let p100_1080 = try resolve(preset: "youtube-1080p", fps: 100)
        #expect(p100_1080.frameRate == .rate25)
        #expect(p100_1080.regridsFrameRate)

        let p50_1080 = try resolve(preset: "youtube-1080p", fps: 50)
        #expect(p50_1080.frameRate == .rate25)
        #expect(p50_1080.regridsFrameRate)

        // Non-standard rates halve cleanly rather than forcing a 3:2/2:3 cadence change
        let p45_1080 = try resolve(preset: "youtube-1080p", fps: 45)
        #expect(p45_1080.frameRate == FrameRate(numerator: 45, denominator: 2))
        #expect(p45_1080.regridsFrameRate)
        let nearNTSC = try resolve(preset: "youtube-4k", fps: 119.8)
        #expect(nearNTSC.frameRate == .ntsc59_94)
        let step = CMTime(value: 5, timescale: 599)
        let exact = FrameRate.resolve(sourceFPS: 119.8, acceptedRates: [.ntsc59_94, .rate60], frameDuration: step)
        #expect(exact.regrids)
        #expect(exact.rate.frameDuration == CMTimeMultiply(step, multiplier: 2))

        // Low rates pass through untouched
        let p15_ig = try resolve(preset: "instagram-feed", fps: 15)
        #expect(p15_ig.frameRate == FrameRate(numerator: 15, denominator: 1))
        #expect(!p15_ig.regridsFrameRate)
    }

    @Test(.tags(.media), .mediaTest) func ntscVideoExportPreservesFrameCountAndRationalTimestamps() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // 23.976 fps -> youtube-1080p: no regridding, exact 24 frames preserved
        let src23976 = folder.appendingPathComponent("src23976.mp4")
        let out23976 = folder.appendingPathComponent("out23976.mp4")
        try await writeTestVideo(to: src23976, width: 320, height: 180, frameRate: .ntsc23_976, frameCount: 24)
        try await ProductionExport.run(
            source: src23976, grade: Grade(), destination: out23976,
            preset: "youtube-1080p", aspect: "keep", includeLocation: false, settings: [:]
        )
        let pts23976 = try await readVideoTimestamps(from: AVURLAsset(url: out23976))
        try #require(pts23976.count == 24)
        for (index, pts) in pts23976.enumerated() {
            #expect(pts == CMTime(value: Int64(index) * 1001, timescale: 24_000))
        }

        // 59.94 fps -> youtube-4k (passthrough) and youtube-1080p (exact integer halving to 29.97)
        let src5994 = folder.appendingPathComponent("src5994.mp4")
        let out5994_4k = folder.appendingPathComponent("out5994_4k.mp4")
        let out5994_1080 = folder.appendingPathComponent("out5994_1080.mp4")
        try await writeTestVideo(to: src5994, width: 320, height: 180, frameRate: .ntsc59_94, frameCount: 30)

        try await ProductionExport.run(
            source: src5994, grade: Grade(), destination: out5994_4k,
            preset: "youtube-4k", aspect: "keep", includeLocation: false, settings: [:]
        )
        let pts5994 = try await readVideoTimestamps(from: AVURLAsset(url: out5994_4k))
        try #require(pts5994.count == 30)
        for (index, pts) in pts5994.enumerated() {
            #expect(pts == CMTime(value: Int64(index) * 1001, timescale: 60_000))
        }

        try await ProductionExport.run(
            source: src5994, grade: Grade(), destination: out5994_1080,
            preset: "youtube-1080p", aspect: "keep", includeLocation: false, settings: [:]
        )
        let pts2997 = try await readVideoTimestamps(from: AVURLAsset(url: out5994_1080))
        try #require(pts2997.count == 15)
        for (index, pts) in pts2997.enumerated() {
            #expect(pts == CMTime(value: Int64(index) * 1001, timescale: 30_000))
        }
    }

    // MARK: - 3. Even dimensions and dark-edge-free cover rendering (video #7, preview #3)

    @Test(.tags(.media), .mediaTest) func evenDimensionsAndCoverRenderingEliminateDarkEdgesOnWhiteFrames() async throws {
        let engine = GradeEngine()
        let white1080 = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1080))

        let waConfig = try ProductionExport.Configuration(source: Self.videoURL, preset: "whatsapp-480p", settings: [:])
        let waPlan = try waConfig.resolve(bounds: white1080.extent, grade: Grade(), aspect: "keep", ext: "mp4")
        #expect(waPlan.width == 854)
        #expect(waPlan.height == 480)
        let waRendered = ProductionExport.render(white1080, plan: waPlan, grade: Grade(), engine: engine, opaque: true)
        #expect(minBorderLuma(of: waRendered, engine: engine) >= 250)

        let compact = try ProductionExport.Configuration(
            source: Self.videoURL, preset: "custom", settings: ["longEdge": "852"]
        )
        let compactPlan = try compact.resolve(bounds: white1080.extent, grade: Grade(), aspect: "keep", ext: "mp4")
        #expect(compactPlan.width == 852)
        #expect(compactPlan.height == 480)
        let compactRendered = ProductionExport.render(
            white1080, plan: compactPlan, grade: Grade(), engine: engine, opaque: true
        )
        #expect(minBorderLuma(of: compactRendered, engine: engine) >= 250)

        let portraitPlan = try waConfig.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920), grade: Grade(), aspect: "keep", ext: "mp4"
        )
        #expect(portraitPlan.width == 480)
        #expect(portraitPlan.height == 854)

        let custom = try ProductionExport.Configuration(source: Self.videoURL, preset: "custom", settings: [:])
        let cropCases: [(FrameCrop, Int, Int)] = [(.cinema, 1920, 802), (.vertical, 606, 1080)]
        for (crop, width, height) in cropCases {
            var grade = Grade()
            grade.crop = crop
            let plan = try custom.resolve(bounds: white1080.extent, grade: grade, aspect: "keep", ext: "mp4")
            #expect(plan.width == width)
            #expect(plan.height == height)
            #expect(plan.crop.size == CGSize(width: width, height: height))
            let rendered = ProductionExport.render(white1080, plan: plan, grade: grade, engine: engine, opaque: true)
            #expect(minBorderLuma(of: rendered, engine: engine) >= 250)
        }

        let whiteOdd = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1919, height: 1079))
        let oddPlan = try custom.resolve(bounds: whiteOdd.extent, grade: Grade(), aspect: "keep", ext: "mp4")
        #expect(oddPlan.width == 1918)
        #expect(oddPlan.height == 1078)
        let renderedOdd = ProductionExport.render(whiteOdd, plan: oddPlan, grade: Grade(), engine: engine, opaque: true)
        #expect(minBorderLuma(of: renderedOdd, engine: engine) >= 250)

        let story = try ProductionExport.Configuration(source: Self.videoURL, preset: "instagram-story", settings: [:])
        let letterbox = try story.resolve(bounds: white1080.extent, grade: Grade(), aspect: "keep", ext: "mp4")
        let letterboxed = ProductionExport.render(white1080, plan: letterbox, grade: Grade(), engine: engine, opaque: true)
        #expect(minBorderLuma(of: letterboxed, engine: engine) < 10)

        // End-to-end white video export through whatsapp-480p has no dark edge rows or columns
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let src = folder.appendingPathComponent("white.mp4")
        let out = folder.appendingPathComponent("white-wa.mp4")
        try await writeTestVideo(to: src, width: 1920, height: 1080, frameRate: .rate30, frameCount: 6)
        try await ProductionExport.run(
            source: src, grade: Grade(), destination: out,
            preset: "whatsapp-480p", aspect: "keep", includeLocation: false, settings: [:]
        )
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (cgFrame, _) = try await generator.image(at: .zero)
        #expect(cgFrame.width == 854)
        #expect(cgFrame.height == 480)
        #expect(minBorderLuma(of: CIImage(cgImage: cgFrame), engine: engine) >= 245)
    }

    // MARK: - 4. Timeline frame snapping and exact rational cuts (video #9, preview #1)

    @Test(.tags(.media), .mediaTest) func timelineSplitSnapsToFrameBoundariesAndEliminatesSubFrameSlivers() async throws {
        // Model-level snapping at 25 fps
        var model = TimelineEdits()
        let first = model.split(at: 1.013, sourceDuration: 4.0, frameRate: .rate25)
        let second = model.split(at: 2.027, sourceDuration: 4.0, frameRate: .rate25)
        let s1 = try #require(first)
        let s2 = try #require(second)
        #expect(s1 != s2)
        let segs = model.segments(sourceDuration: 4.0)
        #expect(segs.count == 3)
        #expect(segs[0].endTime == CMTime(value: 120_000, timescale: 120_000)) // exact 1.00 s (frame 25)
        #expect(segs[1].endTime == CMTime(value: 244_800, timescale: 120_000)) // exact 2.04 s (frame 51)

        // JSON round-trip preserves exact rational ticks and decodes legacy Double-only format
        var ntscModel = TimelineEdits()
        _ = ntscModel.split(at: CMTime(value: 1001, timescale: 24_000), sourceDuration: CMTime(value: 48_000, timescale: 24_000))
        let encoded = try JSONEncoder().encode(ntscModel)
        let decoded = try JSONDecoder().decode(TimelineEdits.self, from: encoded)
        #expect(decoded == ntscModel)
        let ntscSegs = decoded.segments(sourceDuration: CMTime(value: 48_000, timescale: 24_000))
        #expect(ntscSegs.count == 2)
        #expect(CMTimeCompare(ntscSegs[0].endTime, CMTime(value: 1001, timescale: 24_000)) == 0)

        // Unsnapped split on a 25 fps clip produces zero sub-frame slivers in composition
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip25 = folder.appendingPathComponent("clip25.mp4")
        try await writeTestVideo(to: clip25, frameRate: .rate25, frameCount: 75) {
            (25..<51).contains($0) ? (0, 0, 0) : (255, 255, 255)
        }

        var edits25 = TimelineEdits()
        let firstCut25 = edits25.split(at: 1.013, sourceDuration: 3.0)
        let secondCut25 = edits25.split(at: 2.027, sourceDuration: 3.0)
        let middle = try #require(firstCut25)
        try #require(secondCut25 != nil)
        let removedMiddle = edits25.delete(segmentID: middle, sourceDuration: 3.0)
        try #require(removedMiddle)

        var oldJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(edits25)) as? [String: Any])
        let oldSections = try #require(oldJSON["sections"] as? [[String: Any]])
        oldJSON["sections"] = oldSections.map { section in
            section.filter { $0.key != "startValue" && $0.key != "startTimeScale" }
        }
        edits25 = try JSONDecoder().decode(TimelineEdits.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        let comp25 = try await edits25.asset(from: AVURLAsset(url: clip25))
        let pts25 = try await readVideoTimestamps(from: comp25)
        try #require(pts25.count == 49)
        for i in 1..<pts25.count {
            let delta = (pts25[i] - pts25[i - 1]).seconds
            #expect(abs(delta - 0.04) < 0.001, "Sub-frame sliver detected: delta=\(delta)")
        }

        let cutFrame = AVAssetImageGenerator(asset: comp25)
        cutFrame.requestedTimeToleranceBefore = .zero
        cutFrame.requestedTimeToleranceAfter = .zero
        let (kept, _) = try await cutFrame.image(at: CMTime(value: 25, timescale: 25))
        #expect(minBorderLuma(of: CIImage(cgImage: kept), engine: GradeEngine()) >= 245)

        // Frame 60 is exactly 2.002 s at 29.97 fps, which Double approximates.
        let clip29 = folder.appendingPathComponent("clip29.mp4")
        try await writeTestVideo(to: clip29, frameRate: .ntsc29_97, frameCount: 90)
        let timeline = try await VideoFrameTimeline.load(from: clip29)
        var edits = TimelineEdits()
        let cut1 = try #require(try await edits.split(at: 30.0 * 1001.0 / 30000.0, using: timeline))
        let cut2 = try #require(try await edits.split(at: 60.0 * 1001.0 / 30000.0, using: timeline))
        #expect(cut1.time == CMTime(value: 30_030, timescale: 30_000))
        #expect(cut2.time == CMTime(value: 60_060, timescale: 30_000))
        let length = await timeline.duration
        let removedAfterCut = edits.delete(segmentID: cut1.id, sourceDuration: length)
        try #require(removedAfterCut)

        let composition = try await edits.asset(from: AVURLAsset(url: clip29))
        let timestamps = try await readVideoTimestamps(from: composition)
        try #require(timestamps.count == 60)
        #expect(CMTimeCompare(timestamps[29], CMTime(value: 29_029, timescale: 30_000)) == 0)
        #expect(CMTimeCompare(timestamps[30], CMTime(value: 30_030, timescale: 30_000)) == 0)
        for i in 1..<timestamps.count {
            let delta = (timestamps[i] - timestamps[i - 1]).seconds
            #expect(abs(delta - (1001.0 / 30000.0)) < 0.0002)
        }
    }

    // MARK: - 5. Timeline-aware rational frame stepping (preview #4)

    @Test(.tags(.media), .mediaTest) func frameSteppingAfterDeletionMovesExactlyOneFrameEachWay() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appendingPathComponent("clip.mp4")
        try await writeTestVideo(to: clip, frameRate: .ntsc29_97, frameCount: 90)
        let timeline = try await VideoFrameTimeline.load(from: clip)

        var edits = TimelineEdits()
        let firstCut = try #require(try await edits.split(at: 30.0 * 1001.0 / 30000.0, using: timeline))
        _ = try #require(try await edits.split(at: 60.0 * 1001.0 / 30000.0, using: timeline))
        let length = await timeline.duration
        let removedMiddle = edits.delete(segmentID: firstCut.id, sourceDuration: length)
        try #require(removedMiddle)

        // Step forward across the ripple-deleted cut from frame 27 -> 33
        var cursor = CMTime(value: 27_027, timescale: 30_000)
        var forwardFrames: [Int] = []
        for _ in 0..<6 {
            let next = try #require(try await edits.steppedEditedTime(from: cursor, by: 1, using: timeline))
            let delta = next - cursor
            #expect(CMTimeCompare(delta, CMTime(value: 1001, timescale: 30_000)) == 0)
            cursor = next
            forwardFrames.append(Int((next.seconds * 30000.0 / 1001.0).rounded()))
        }
        #expect(forwardFrames == [28, 29, 30, 31, 32, 33])

        // Step backward across the cut from frame 33 -> 27: must move exactly 1 frame each time (never 2)
        var backwardFrames: [Int] = []
        for _ in 0..<6 {
            let prev = try #require(try await edits.steppedEditedTime(from: cursor, by: -1, using: timeline))
            let delta = cursor - prev
            #expect(CMTimeCompare(delta, CMTime(value: 1001, timescale: 30_000)) == 0)
            cursor = prev
            backwardFrames.append(Int((prev.seconds * 30000.0 / 1001.0).rounded()))
        }
        #expect(backwardFrames == [32, 31, 30, 29, 28, 27])

        // Also test non-ripple delete (gap): forward and backward across the gap step cleanly by 1 frame
        var gapEdits = TimelineEdits()
        gapEdits.rippleDelete = false
        let gap = try #require(try await gapEdits.split(at: 30.0 * 1001.0 / 30000.0, using: timeline))
        _ = try #require(try await gapEdits.split(at: 60.0 * 1001.0 / 30000.0, using: timeline))
        let createdGap = gapEdits.delete(segmentID: gap.id, sourceDuration: length)
        try #require(createdGap)
        var gapCursor = CMTime(value: 28_028, timescale: 30_000)
        for _ in 0..<4 {
            let next = try #require(try await gapEdits.steppedEditedTime(from: gapCursor, by: 1, using: timeline))
            #expect(CMTimeCompare(next - gapCursor, CMTime(value: 1001, timescale: 30_000)) == 0)
            gapCursor = next
        }
        for _ in 0..<4 {
            let prev = try #require(try await gapEdits.steppedEditedTime(from: gapCursor, by: -1, using: timeline))
            #expect(CMTimeCompare(gapCursor - prev, CMTime(value: 1001, timescale: 30_000)) == 0)
            gapCursor = prev
        }
        #expect(CMTimeCompare(gapCursor, CMTime(value: 28_028, timescale: 30_000)) == 0)
    }
}
