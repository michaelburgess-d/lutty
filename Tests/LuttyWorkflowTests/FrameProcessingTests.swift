import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.serialized, .timeLimit(.minutes(2)))
struct FrameProcessingTests {
    private static let capabilities = FrameProcessingCapabilities.probe()

    // MARK: - Clips

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "frame-fx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A white bar, 20 px wide, that starts at x = 20 and moves 8 px a frame.
    private static func writeMovingBar(to url: URL, frameCount: Int = 8) async throws {
        try await writeTestVideo(to: url, width: 320, height: 180, frameRate: .rate25, frameCount: frameCount,
                                 colorForPixel: { frame, x, _ in
            (20 + frame * 8..<40 + frame * 8).contains(x) ? (255, 255, 255) : (0, 0, 0)
        })
    }

    /// A still left-to-right gradient under noise that is different in every frame.
    private static func writeNoisyGradient(to url: URL, frameCount: Int = 8) async throws {
        try await writeTestVideo(to: url, width: 320, height: 180, frameRate: .rate25, frameCount: frameCount,
                                 colorForPixel: { frame, x, y in
            var hash = UInt64(x &* 374_761_393 &+ y &* 668_265_263 &+ frame &* 2_147_483_647)
            hash = (hash ^ (hash >> 13)) &* 1_274_126_177
            hash = hash ^ (hash >> 16)
            let value = UInt8(48 + x * 160 / 319 + Int(hash % 51) - 25)
            return (value, value, value)
        })
    }

    private static func export(
        _ source: URL, _ grade: Grade = Grade(), as name: String, preset: String = "custom", settings: [String: String] = [:]
    ) async throws -> URL {
        let destination = source.deletingLastPathComponent().appending(path: name + ".mp4")
        try await ProductionExport.run(source: source, grade: grade, destination: destination, preset: preset,
                                       aspect: "keep", includeLocation: false, settings: settings)
        return destination
    }

    // MARK: - Measurements

    private struct Frame {
        let time: CMTime
        let width: Int
        let height: Int
        let rgba: [UInt8]

        /// The horizontal centre of what is bright in the frame.
        var centre: Double {
            var weighted = 0.0, total = 0.0
            for index in 0..<(width * height) {
                let luma = Double(rgba[index * 4 + 1])
                weighted += Double(index % width) * luma
                total += luma
            }
            return total > 0 ? weighted / total : 0
        }
    }

    /// The number of frames in a file and the pictures at `indices`.
    private static func readFrames(of url: URL, at indices: Set<Int>) async throws -> (count: Int, frames: [Int: Frame]) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not read \(url.path).") }
        var frames: [Int: Frame] = [:]
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            if indices.contains(count), let buffer = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
                let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
                var rgba = [UInt8](repeating: 255, count: width * height * 4)
                for y in 0..<height {
                    let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
                    for x in 0..<width {
                        for channel in 0..<3 { rgba[(y * width + x) * 4 + channel] = row[x * 4 + 2 - channel] }
                    }
                }
                frames[count] = Frame(time: CMSampleBufferGetPresentationTimeStamp(sample), width: width, height: height, rgba: rgba)
            }
            count += 1
        }
        if let error = reader.error { throw error }
        return (count, frames)
    }

    private static func renderRGBA(_ image: CIImage, engine: GradeEngine) -> [UInt8] {
        let bounds = image.extent.integral
        let width = Int(bounds.width)
        var pixels = [UInt8](repeating: 0, count: width * Int(bounds.height) * 4)
        pixels.withUnsafeMutableBytes { bytes in
            engine.context.render(image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                                  bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.rec709)
        }
        return pixels
    }

    private static func regionMeanLuma(
        _ pixels: [UInt8],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Double {
        var total = 0.0
        var count = 0
        for y in yRange {
            for x in xRange {
                let offset = (y * width + x) * 4
                total += 0.2126 * Double(pixels[offset])
                    + 0.7152 * Double(pixels[offset + 1])
                    + 0.0722 * Double(pixels[offset + 2])
                count += 1
            }
        }
        return count > 0 ? total / Double(count) : 0.0
    }

    private static func meanAbsoluteByteDiff(
        _ lhs: [UInt8],
        _ rhs: [UInt8],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Double {
        var total = 0.0
        var count = 0
        for y in yRange {
            for x in xRange {
                let offset = (y * width + x) * 4
                for c in 0..<4 {
                    total += abs(Double(lhs[offset + c]) - Double(rhs[offset + c]))
                    count += 1
                }
            }
        }
        return count > 0 ? total / Double(count) : 0.0
    }

    /// Computes average per-column vertical luma variance over the given region.
    /// For a horizontal-only base gradient `base(x)`, each column has constant ground-truth luma,
    /// so vertical variance within each column isolates noise variance with zero gradient bias.
    private static func columnDetrendedLumaVariance(
        _ pixels: [UInt8],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> Double {
        let rows = yRange.count
        guard rows > 0, !xRange.isEmpty else { return 0 }
        var totalVariance = 0.0
        for x in xRange {
            var sum = 0.0
            var sumSq = 0.0
            for y in yRange {
                let offset = (y * width + x) * 4
                let luma = 0.2126 * Double(pixels[offset])
                    + 0.7152 * Double(pixels[offset + 1])
                    + 0.0722 * Double(pixels[offset + 2])
                sum += luma
                sumSq += luma * luma
            }
            let mean = sum / Double(rows)
            totalVariance += max(0.0, (sumSq / Double(rows)) - mean * mean)
        }
        return totalVariance / Double(xRange.count)
    }

    private static func lumaPSNR(
        _ lhs: [UInt8],
        _ rhs: [UInt8],
        width: Int,
        height: Int
    ) -> Double {
        let count = width * height
        guard count > 0 else { return 0 }
        var mseSum = 0.0
        for i in 0..<count {
            let offset = i * 4
            let l1 = 0.2126 * Double(lhs[offset])
                + 0.7152 * Double(lhs[offset + 1])
                + 0.0722 * Double(lhs[offset + 2])
            let l2 = 0.2126 * Double(rhs[offset])
                + 0.7152 * Double(rhs[offset + 1])
                + 0.0722 * Double(rhs[offset + 2])
            let diff = l1 - l2
            mseSum += diff * diff
        }
        let mse = mseSum / Double(count)
        guard mse > 0 else { return .infinity }
        return 10.0 * log10((255.0 * 255.0) / mse)
    }

    // MARK: - Tests

    @Test(.fastTest) func theFrameRateChangesOnlyWhereThePresetAllowsIt() throws {
        let video = URL(fileURLWithPath: "/synthetic.mp4")
        func plan(_ preset: String, _ settings: [String: String], fps: Double? = 30_000.0 / 1001.0) throws -> ProductionExport.Plan {
            try ProductionExport.Configuration(source: video, preset: preset, settings: settings).resolve(
                bounds: CGRect(x: 0, y: 0, width: 1280, height: 720), grade: Grade(), aspect: "keep",
                ext: "mp4", duration: 8, fps: fps
            )
        }
        func refusal(_ plan: ProductionExport.Plan) -> String? {
            plan.warnings.first { $0.contains("not supported by this preset") }
        }

        let raised = try plan("youtube-4k", ["targetFps": "60"])
        #expect(raised.frameRate == .rate60)
        #expect(raised.regridsFrameRate)
        #expect(refusal(raised) == nil)

        let same = try plan("youtube-4k", ["targetFps": "29.97"])
        #expect(same.frameRate == .ntsc29_97)
        #expect(!same.regridsFrameRate)
        #expect(refusal(same) == nil)

        // This preset stops at 30 fps, so the clip keeps its rate and the plan says why.
        let refused = try plan("youtube-1080p", ["targetFps": "60"])
        #expect(refused.frameRate == .ntsc29_97)
        #expect(!refused.regridsFrameRate)
        let reason = try #require(refusal(refused))
        #expect(reason.contains("60 fps") && reason.contains("29.97 fps"))
        let unknown = try plan("youtube-1080p", ["targetFps": "60"], fps: nil)
        #expect(unknown.frameRate == nil && !unknown.regridsFrameRate)
        #expect(refusal(unknown) != nil)

        // Every setting reaches the plan, and the plan says what will run.
        let processed = try plan("youtube-4k", [
            "frameRateMode": "optical-flow", "targetFps": "60", "enhanceResolution": "true", "frameProcessingQuality": "high",
        ])
        #expect(processed.frameProcessing == ExportFrameProcessing(
            frameRateMode: .opticalFlow, targetFrameRate: .rate60, enhanceResolution: true, quality: .highQuality
        ))
        let processors = try #require(processed.frameProcessingEstimate).activeProcessors
        #expect(processors.contains("frameRateConversion") && processors.contains("superResolution"))
        #expect(try plan("youtube-4k", [:]).frameProcessing == nil)
        #expect(try plan("youtube-4k", ["targetFps": "source"]).frameProcessing == nil)

        for setting in [["frameRateMode": "smooth"], ["targetFps": "45"], ["frameProcessingQuality": "ultra"]] {
            #expect(throws: LuttyError.self) { try plan("youtube-4k", setting) }
        }

        // A photo has no neighbouring frames to work with.
        var blurred = Grade()
        blurred.picture.motionBlur = 0.5
        let photo = try ProductionExport.Configuration(
            source: URL(fileURLWithPath: "/synthetic.jpg"), preset: "instagram-feed", settings: ["enhanceResolution": "true"]
        ).resolve(bounds: CGRect(x: 0, y: 0, width: 640, height: 360), grade: blurred, aspect: "keep", ext: "jpg")
        #expect(photo.frameProcessing == nil && photo.frameProcessingEstimate == nil)
    }

    @Test(.tags(.media), .mediaTest,
          .enabled(if: capabilities.frameRateConversion.available, "This Mac can't make in-between frames."))
    func opticalFlowExportSynthesizesMidFrames() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "bar.mp4")
        try await Self.writeMovingBar(to: source)
        let doubled = ["frameRateMode": "optical-flow", "targetFps": "50"]
        var blurred = Grade()
        blurred.picture.motionBlur = 0.5

        // Each source frame lasts two frames in the file. The bar moves 8 px between them.
        let repeated = try await Self.export(source, as: "repeated", settings: ["frameRateMode": "cadence", "targetFps": "50"])
        let plain = try await Self.readFrames(of: repeated, at: [0, 1])
        #expect(plain.count == 16)
        #expect(abs(try #require(plain.frames[1]).centre - #require(plain.frames[0]).centre) < 1)

        // With optical flow the frame in between is new, and shows the bar halfway. Motion blur doesn't change that.
        for (name, grade) in [("flow", Grade()), ("flow-and-blur", blurred)] {
            let file = try await Self.export(source, grade, as: name,
                                             settings: doubled.merging(["frameProcessingQuality": "high"]) { $1 })
            let result = try await Self.readFrames(of: file, at: [2, 3, 4])
            #expect(result.count == 16, "\(name)")
            let before = try #require(result.frames[2]), between = try #require(result.frames[3]), after = try #require(result.frames[4])
            #expect(between.width == 320 && between.height == 180, "\(name)")
            #expect(abs(between.time.seconds - 0.06) < 0.005, "\(name)")
            #expect(between.centre - before.centre >= 2.5, "\(name)")
            #expect(after.centre - between.centre >= 2.5, "\(name)")
        }
    }

    @Test(.tags(.media), .mediaTest,
          .enabled(if: capabilities.temporalDenoise.available, "This Mac can't reduce noise across frames."))
    func temporalDenoiseExportReducesNoise() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "noisy.mp4")
        try await Self.writeNoisyGradient(to: source)

        func noise(_ name: String, reduction: Double, temporal: Bool) async throws -> Double {
            var grade = Grade()
            grade.picture.noiseReduction = reduction
            grade.picture.temporalNoiseReduction = temporal
            let result = try await Self.readFrames(of: try await Self.export(source, grade, as: name), at: [4])
            #expect(result.count == 8)
            return Self.columnDetrendedLumaVariance(try #require(result.frames[4]).rgba, width: 320,
                                                    xRange: 16..<304, yRange: 16..<164)
        }
        let untouched = try await noise("untouched", reduction: 0, temporal: false)
        let spatial = try await noise("spatial", reduction: 0.5, temporal: false)
        let temporal = try await noise("temporal", reduction: 0.5, temporal: true)
        #expect(temporal <= untouched * 0.65)
        #expect(temporal <= spatial * 1.05)
    }

    @Test(.tags(.media), .mediaTest,
          .enabled(if: SuperResolutionAsset.status() == "ready", "The super resolution model isn't installed."))
    func superResolutionExportUpscales() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "bar.mp4")
        try await Self.writeMovingBar(to: source, frameCount: 3)

        // The title sits in the bottom right corner, away from the bar.
        var grade = Grade()
        var title = TextOverlay(kind: .text)
        title.content = "LUTTY"
        title.position = CGPoint(x: 0.85, y: 0.15)
        title.fontScale = 0.08
        title.alignment = .center
        grade.textOverlays = [title]

        let plainFile = try await Self.export(source, grade, as: "plain", preset: "youtube-1080p")
        let enhancedFile = try await Self.export(source, grade, as: "enhanced", preset: "youtube-1080p",
                                                 settings: ["enhanceResolution": "true"])
        let plain = try #require(try await Self.readFrames(of: plainFile, at: [1]).frames[1])
        let enhancedResult = try await Self.readFrames(of: enhancedFile, at: [1])
        #expect(enhancedResult.count == 3)
        let enhanced = try #require(enhancedResult.frames[1])
        #expect(plain.width == 1920 && plain.height == 1080)
        #expect(enhanced.width == 1920 && enhanced.height == 1080)

        // The edges of the bar are drawn differently. The title isn't: it is put on afterwards, at full size.
        let bar = Self.meanAbsoluteByteDiff(plain.rgba, enhanced.rgba, width: 1920, xRange: 138..<318, yRange: 100..<980)
        let rect = try #require(title.layout(in: CGRect(x: 0, y: 0, width: 1920, height: 1080))).rect
        let columns = max(0, Int(rect.minX))..<min(1920, Int(rect.maxX.rounded(.up)))
        let rows = max(0, 1080 - Int(rect.maxY.rounded(.up)))..<min(1080, 1080 - Int(rect.minY))
        #expect(Self.regionMeanLuma(plain.rgba, width: 1920, xRange: columns, yRange: rows) > 5)
        let text = Self.meanAbsoluteByteDiff(plain.rgba, enhanced.rgba, width: 1920, xRange: columns, yRange: rows)
        #expect(bar > 1)
        #expect(text < 2)
        #expect(bar > text)
    }

    enum Effect: String, CaseIterable, CustomTestStringConvertible {
        case motionBlur, denoise
        var testDescription: String { rawValue }
        var isAvailable: Bool {
            self == .motionBlur ? capabilities.motionBlur.available : capabilities.temporalDenoise.available
        }
    }

    /// The effect shows in the exported file and in the paused preview, and both show the same picture.
    @Test(.tags(.media), .mediaTest, arguments: Effect.allCases.filter(\.isAvailable))
    func previewExportParity(effect: Effect) async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = GradeEngine()
        let source = folder.appending(path: "source.mp4")
        let index = 4
        let time = CMTime(value: CMTimeValue(index), timescale: 25)
        var grade = Grade()
        switch effect {
        case .motionBlur:
            try await Self.writeMovingBar(to: source)
            grade.picture.motionBlur = 0.5
        case .denoise:
            try await Self.writeNoisyGradient(to: source)
            grade.picture.noiseReduction = 0.5
            grade.picture.temporalNoiseReduction = true
        }
        let settings = ["frameProcessingQuality": "high"]
        let file = try await Self.export(source, grade, as: "export", settings: settings)
        let result = try await Self.readFrames(of: file, at: [index])
        #expect(result.count == 8)
        let exported = try #require(result.frames[index]).rgba

        func paused(_ grade: Grade) async throws -> FrameFXPreviewFrame {
            try await FrameFXPreviewRenderer().renderPausedFrame(
                source: source, grade: grade, atEditedTime: time, quality: .highQuality, engine: engine
            )
        }
        let frame = try await paused(grade)
        #expect(!frame.isGap)
        #expect(frame.temporalApplied == (effect == .denoise))
        let plan = try await ProductionExport.plan(
            source: source, grade: grade, destination: file, preset: "custom", aspect: "keep", settings: settings
        )
        let rendered = ProductionExport.render(
            frame.image, plan: plan, grade: grade, engine: engine, opaque: true, time: time.seconds,
            pictureOwner: frame.pictureOwner, sourceTime: frame.sourceTime, skipSpatialNoiseReduction: frame.temporalApplied
        )
        let preview = Self.renderRGBA(ExportDither.apply8Bit(rendered, in: GradeEngine.rec709, seed: index), engine: engine)
        let untouched = Self.renderRGBA(try await engine.editedVideoFrame(from: source, at: time.seconds, with: Grade()).image,
                                        engine: engine)

        for (name, pixels) in [("export", exported), ("preview", preview)] {
            switch effect {
            case .motionBlur:
                // The bar covers 52..<72. Blur puts light just outside both edges and leaves the far side black.
                for edge in [48..<52, 72..<76] {
                    let before = Self.regionMeanLuma(untouched, width: 320, xRange: edge, yRange: 0..<180)
                    let after = Self.regionMeanLuma(pixels, width: 320, xRange: edge, yRange: 0..<180)
                    #expect(after - before >= 10, "\(name), columns \(edge)")
                }
                #expect(Self.meanAbsoluteByteDiff(untouched, pixels, width: 320, xRange: 260..<320, yRange: 0..<180) < 3, "\(name)")
            case .denoise:
                func noise(_ rgba: [UInt8]) -> Double {
                    Self.columnDetrendedLumaVariance(rgba, width: 320, xRange: 16..<304, yRange: 16..<164)
                }
                #expect(noise(pixels) < noise(untouched) * 0.65, "\(name)")
            }
        }
        #expect(Self.lumaPSNR(preview, exported, width: 320, height: 180) >= 42)

        // Without the effect's setting, nothing is done across frames.
        if effect == .denoise {
            for (reduction, temporal) in [(0.5, false), (0, true)] {
                var off = Grade()
                off.picture.noiseReduction = reduction
                off.picture.temporalNoiseReduction = temporal
                #expect(try await !paused(off).temporalApplied)
            }
            let pipeline = VTFrameProcessorPipeline()
            defer { pipeline.endAllSessions() }
            let picture = frame.image
            #expect(!pipeline.denoiseIfNeeded(
                current: picture, currentTime: time, previous: (picture, CMTime(value: 3, timescale: 25)),
                next: (picture, CMTime(value: 5, timescale: 25)), picture: grade.picture, isDiscontinuity: true,
                sourceIsHDR: true, context: engine.context
            ).applied)
        }
    }
}
