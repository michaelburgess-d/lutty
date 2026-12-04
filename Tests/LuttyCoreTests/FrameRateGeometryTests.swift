import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

private func repoRootURL() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func writeSolidVideo(
    to url: URL,
    width: Int,
    height: Int,
    frameRate: FrameRate,
    frameCount: Int,
    colorForFrame: (Int) -> (UInt8, UInt8, UInt8) = { _ in (255, 255, 255) }
) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 4_000_000,
            AVVideoExpectedSourceFrameRateKey: frameRate.value,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    input.mediaTimeScale = CMTimeScale(frameRate.numerator)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
    )
    writer.add(input)
    guard writer.startWriting() else {
        throw writer.error ?? LuttyError.message("Failed to start synthetic video writer.")
    }
    writer.startSession(atSourceTime: .zero)

    for index in 0..<frameCount {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Synthetic writer stopped before all frames were appended.")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw LuttyError.message("Failed to allocate pixel buffer.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let (r, g, b) = colorForFrame(index)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                let row = ptr.advanced(by: y * bytesPerRow)
                for x in 0..<width {
                    row[x * 4 + 0] = b
                    row[x * 4 + 1] = g
                    row[x * 4 + 2] = r
                    row[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let pts = CMTime(value: Int64(index) * Int64(frameRate.denominator), timescale: CMTimeScale(frameRate.numerator))
        guard adaptor.append(buffer, withPresentationTime: pts) else {
            throw writer.error ?? LuttyError.message("Failed to append frame \(index).")
        }
    }

    writer.endSession(atSourceTime: CMTime(value: Int64(frameCount) * Int64(frameRate.denominator),
                                           timescale: CMTimeScale(frameRate.numerator)))
    input.markAsFinished()
    await writer.finishWriting()
    if let error = writer.error { throw error }
}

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

private func maxBorderAlpha(of cgImage: CGImage) -> UInt8 {
    let width = cgImage.width
    let height = cgImage.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
        guard let ctx = CGContext(
            data: bytes.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return 255 }
    var maximum: UInt8 = 0
    for x in 0..<width {
        maximum = max(maximum, pixels[x * 4 + 3])
        maximum = max(maximum, pixels[((height - 1) * width + x) * 4 + 3])
    }
    for y in 0..<height {
        maximum = max(maximum, pixels[(y * width) * 4 + 3])
        maximum = max(maximum, pixels[(y * width + (width - 1)) * 4 + 3])
    }
    #expect(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] >= 128 })
    return maximum
}

// MARK: - 1. NTSC rational frame rates (video #1)

@Suite(.serialized) struct FrameRateGeometryTests {
    private static let videoURL = URL(fileURLWithPath: "/synthetic.mp4")

    @Test func ntscAndIntegerFrameRateResolutionMatchesReportCases() throws {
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

    @Test func ntscVideoExportPreservesFrameCountAndRationalTimestamps() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // 23.976 fps -> youtube-1080p: no regridding, exact 24 frames preserved
        let src23976 = folder.appendingPathComponent("src23976.mp4")
        let out23976 = folder.appendingPathComponent("out23976.mp4")
        try await writeSolidVideo(to: src23976, width: 320, height: 180, frameRate: .ntsc23_976, frameCount: 24)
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
        try await writeSolidVideo(to: src5994, width: 320, height: 180, frameRate: .ntsc59_94, frameCount: 30)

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

    // MARK: - 2. Target-size ladder (video #6)

    @Test func targetSizeLadderDropsResolutionBeforeFrameRateAndUsesIntegerDivisors() throws {
        let size = CGSize(width: 1920, height: 1080)
        func budget(bytes: Int64, duration: Double = 20, rate: FrameRate = .rate30,
                    efficient: Bool = false, withAudio: Bool = false) throws -> DeliveryBudget.VideoPlan {
            var settings = ["targetBytes": String(bytes)]
            if withAudio {
                settings["audioMode"] = "mono"
                settings["audioKbps"] = "64"
            }
            let request = try DeliveryBudget.Request(reading: &settings)
            return try request.video(size: size, frameRate: rate, duration: duration,
                                     audioTrackCount: withAudio ? 1 : 0, sourceBytes: bytes * 5,
                                     targetBytes: bytes, planningBytes: bytes, efficientCodec: efficient)
        }

        // The report's 20 s, 8 MB case with audio stays at 30 fps for both codecs.
        let h264 = try budget(bytes: 8_000_000, withAudio: true)
        let hevc = try budget(bytes: 8_000_000, efficient: true, withAudio: true)
        #expect(h264.frameRate == .rate30)
        #expect(h264.size == CGSize(width: 1280, height: 720))
        #expect(hevc.frameRate == .rate30)
        #expect(hevc.size == size)

        let moderate60 = try budget(bytes: 4_000_000, duration: 10, rate: .rate60)
        #expect(moderate60.frameRate == .rate60)
        #expect(moderate60.size == CGSize(width: 960, height: 540))

        let tight30 = try budget(bytes: 600_000)
        #expect(tight30.frameRate == FrameRate(numerator: 15))
        #expect(tight30.frameRate.frameDuration == CMTime(value: 1, timescale: 15))

        let tightNTSC = try budget(bytes: 600_000, rate: .ntsc29_97)
        #expect(tightNTSC.frameRate.frameDuration == CMTime(value: 1001, timescale: 15_000))

        let tight60 = try budget(bytes: 1_500_000, rate: .rate60)
        #expect(tight60.frameRate == .rate30)
        #expect(tight60.size == CGSize(width: 640, height: 360))

    }

    // MARK: - 3. Even dimensions and dark-edge-free cover rendering (video #7, preview #3)

    @Test func evenDimensionsAndCoverRenderingEliminateDarkEdgesOnWhiteFrames() async throws {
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
        try await writeSolidVideo(to: src, width: 1920, height: 1080, frameRate: .rate30, frameCount: 6)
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

    @Test func timelineSplitSnapsToFrameBoundariesAndEliminatesSubFrameSlivers() async throws {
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
        try await writeSolidVideo(to: clip25, width: 160, height: 90, frameRate: .rate25, frameCount: 75) {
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

        // Real 29.97 fps sample: Lavender-Rec709.mp4 (240 frames, frame 60 = 2.002 s = 2.0019999999999998)
        let lavender = repoRootURL().appendingPathComponent("Samples/Extra/Lavender-Rec709.mp4")
        let timeline = try await VideoFrameTimeline.load(from: lavender)
        var edits = TimelineEdits()
        let cut1 = try #require(try await edits.split(at: 30.0 * 1001.0 / 30000.0, using: timeline))
        let cut2 = try #require(try await edits.split(at: 60.0 * 1001.0 / 30000.0, using: timeline))
        #expect(cut1.time == CMTime(value: 30_030, timescale: 30_000))
        #expect(cut2.time == CMTime(value: 60_060, timescale: 30_000))
        let length = await timeline.duration
        let removedAfterCut = edits.delete(segmentID: cut1.id, sourceDuration: length)
        try #require(removedAfterCut)

        let composition = try await edits.asset(from: AVURLAsset(url: lavender))
        let timestamps = try await readVideoTimestamps(from: composition)
        try #require(timestamps.count == 210)
        #expect(CMTimeCompare(timestamps[29], CMTime(value: 29_029, timescale: 30_000)) == 0)
        #expect(CMTimeCompare(timestamps[30], CMTime(value: 30_030, timescale: 30_000)) == 0)
        for i in 1..<timestamps.count {
            let delta = (timestamps[i] - timestamps[i - 1]).seconds
            #expect(abs(delta - (1001.0 / 30000.0)) < 0.0002)
        }
    }

    // MARK: - 5. Timeline-aware rational frame stepping (preview #4)

    @Test func frameSteppingAfterDeletionMovesExactlyOneFrameEachWay() async throws {
        let lavender = repoRootURL().appendingPathComponent("Samples/Extra/Lavender-Rec709.mp4")
        let timeline = try await VideoFrameTimeline.load(from: lavender)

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

    // MARK: - 6. Text overlays: script overhang, pixel snapping, scaled shadow, font fallback (preview #6)

    @Test func signatureAndScriptFontsAreNotClippedAtBitmapEdges() throws {
        let canvases = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: 0, y: 0, width: 854, height: 480),
        ]
        var signature = TextPreset.signature.overlay()
        signature.content = "Your Name"

        var flourish = TextPreset.signature.overlay()
        flourish.content = "Typography & Flourishes"

        var zapfino = TextOverlay(kind: .watermark)
        zapfino.fontName = "Zapfino"
        zapfino.content = "Signature"

        #expect(!signature.usesFallbackFont)
        #expect(!zapfino.usesFallbackFont)
        for canvas in canvases {
            for overlay in [signature, flourish, zapfino] {
                let image = try #require(OverlayGlyphs.image(overlay, bounds: canvas))
                #expect(maxBorderAlpha(of: image) == 0,
                        "Text clipped at bitmap edge for \(overlay.fontName) '\(overlay.content)' on \(canvas.size)")
            }
        }
    }

    @Test func unscaledTextOverlayOriginSnapsToWholePixels() throws {
        let canvas = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        for preset in [TextPreset.openingTitle, .editorialTitle, .signature, .centeredCaption] {
            var overlay = preset.overlay()
            overlay.position = CGPoint(x: 0.5, y: 0.5)
            let centered = try #require(overlay.layout(in: canvas))
            #expect(centered.rect.minX == centered.rect.minX.rounded())
            #expect(centered.rect.minY == centered.rect.minY.rounded())

            overlay.position = CGPoint(x: 0.3333, y: 0.6667)
            let arbitrary = try #require(overlay.layout(in: canvas))
            #expect(arbitrary.rect.minX == arbitrary.rect.minX.rounded())
            #expect(arbitrary.rect.minY == arbitrary.rect.minY.rounded())
        }
    }

    @Test func textShadowScalesLinearlyWithOutputResolution() {
        let s480 = OverlayGlyphs.shadowMetrics(fontSize: 480 * 0.075)
        let s1080 = OverlayGlyphs.shadowMetrics(fontSize: 1080 * 0.075)
        let s4k = OverlayGlyphs.shadowMetrics(fontSize: 2160 * 0.075)

        #expect(abs(s1080.blur - 2.0) < 1e-6)
        #expect(abs(s1080.offset.height - (-1.0)) < 1e-6)
        #expect(abs(s4k.blur - s1080.blur * 2.0) < 1e-6)
        #expect(abs(s4k.offset.height - s1080.offset.height * 2.0) < 1e-6)
        #expect(abs(s480.blur - s1080.blur * (480.0 / 1080.0)) < 1e-6)
        #expect(abs(s480.offset.height - s1080.offset.height * (480.0 / 1080.0)) < 1e-6)
    }

    @Test func missingFontDetectsFallbackAndWarnsInExportPlan() throws {
        for preset in TextPreset.allCases {
            let overlay = preset.overlay()
            #expect(!overlay.usesFallbackFont, "Preset \(preset.rawValue) font \(overlay.fontName) unexpectedly reported fallback")
        }

        var missing = TextOverlay(kind: .text)
        missing.fontName = "LuttyMissingFontXYZ-Regular"
        #expect(missing.usesFallbackFont)

        var grade = Grade()
        grade.textOverlays = [missing]
        let config = try ProductionExport.Configuration(source: Self.videoURL, preset: "youtube-1080p", settings: [:])
        let plan = try config.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            grade: grade, aspect: "keep", ext: "mp4", duration: 2, fps: 30
        )
        #expect(plan.warnings.contains { $0.contains("LuttyMissingFontXYZ-Regular") && $0.contains(missing.resolvedFontName) })
    }
}
