import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
import VideoToolbox
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.serialized, .timeLimit(.minutes(1)))
struct FrameProcessingTests {
    // MARK: - Stage 1 Slice 2: PictureAdjustments & ProductionExport Plan/Settings

    private static func renderRGBA(_ image: CIImage, engine: GradeEngine) -> [UInt8] {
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
        return pixels
    }

    @Test(.fastTest) func productionExportConfigurationAndPlanFrameProcessing() throws {
        let videoURL = URL(fileURLWithPath: "/synthetic.mp4")
        let stillURL = URL(fileURLWithPath: "/synthetic.jpg")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let configured = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-4k",
            settings: [
                "frameRateMode": "optical-flow",
                "targetFps": "60",
                "enhanceResolution": "true",
                "frameProcessingQuality": "high",
            ]
        )
        let plan = try configured.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1280, height: 720),
            grade: Grade(),
            aspect: "keep",
            ext: "mp4",
            duration: 8.0,
            fps: 30_000.0 / 1001.0
        )
        #expect(plan.frameProcessing == ExportFrameProcessing(
            frameRateMode: .opticalFlow,
            targetFrameRate: .rate60,
            enhanceResolution: true,
            quality: .highQuality
        ))
        // Stage 2 honours explicit targetFrameRate when the preset accepts it.
        #expect(plan.frameRate == .rate60)
        #expect(plan.regridsFrameRate)

        let estimate = try #require(plan.frameProcessingEstimate)
        #expect(estimate.activeProcessors.contains("frameRateConversion"))
        #expect(estimate.activeProcessors.contains("superResolution"))

        let planData = try encoder.encode(plan)
        let planJSON = try #require(try JSONSerialization.jsonObject(with: planData) as? [String: Any])
        let fpJSON = try #require(planJSON["frameProcessing"] as? [String: Any])
        #expect(fpJSON["frameRateMode"] as? String == "optical-flow")
        #expect(planJSON["frameProcessingEstimate"] != nil)

        let decodedPlan = try decoder.decode(ProductionExport.Plan.self, from: planData)
        #expect(decodedPlan.frameProcessing == plan.frameProcessing)
        #expect(decodedPlan.frameProcessingEstimate == plan.frameProcessingEstimate)

        // Empty settings omit frameProcessing and frameProcessingEstimate from JSON.
        let plainConfig = try ProductionExport.Configuration(source: videoURL, preset: "youtube-4k", settings: [:])
        let plainPlan = try plainConfig.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1280, height: 720),
            grade: Grade(),
            aspect: "keep",
            ext: "mp4",
            duration: 8.0,
            fps: 30_000.0 / 1001.0
        )
        #expect(plainPlan.frameProcessing == nil)
        #expect(plainPlan.frameProcessingEstimate == nil)
        let plainData = try encoder.encode(plainPlan)
        let plainJSON = try #require(try JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        #expect(plainJSON["frameProcessing"] == nil)
        #expect(plainJSON["frameProcessingEstimate"] == nil)

        // Target FPS parsing: "29.97" -> .ntsc29_97; "source" alone -> nil (isDefault).
        let ntscConfig = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-4k",
            settings: ["targetFps": "29.97"]
        )
        let ntscPlan = try ntscConfig.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1280, height: 720),
            grade: Grade(),
            aspect: "keep",
            ext: "mp4",
            duration: 8.0,
            fps: 30_000.0 / 1001.0
        )
        #expect(ntscPlan.frameProcessing?.targetFrameRate == .ntsc29_97)

        let sourceFPSConfig = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-4k",
            settings: ["targetFps": "source"]
        )
        let sourceFPSPlan = try sourceFPSConfig.resolve(
            bounds: CGRect(x: 0, y: 0, width: 1280, height: 720),
            grade: Grade(),
            aspect: "keep",
            ext: "mp4",
            duration: 8.0,
            fps: 30_000.0 / 1001.0
        )
        #expect(sourceFPSPlan.frameProcessing == nil)

        // Still outputs always leave frameProcessing and frameProcessingEstimate nil.
        let stillConfig = try ProductionExport.Configuration(
            source: stillURL,
            preset: "instagram-feed",
            settings: ["enhanceResolution": "true"]
        )
        var motionGrade = Grade()
        motionGrade.picture.motionBlur = 0.5
        let stillPlan = try stillConfig.resolve(
            bounds: CGRect(x: 0, y: 0, width: 640, height: 360),
            grade: motionGrade,
            aspect: "keep",
            ext: "jpg"
        )
        #expect(stillPlan.frameProcessing == nil)
        #expect(stillPlan.frameProcessingEstimate == nil)

        // Invalid setting values throw.
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: videoURL,
                preset: "youtube-4k",
                settings: ["frameRateMode": "smooth"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: videoURL,
                preset: "youtube-4k",
                settings: ["targetFps": "45"]
            )
        }
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: videoURL,
                preset: "youtube-4k",
                settings: ["frameProcessingQuality": "ultra"]
            )
        }
    }

    // MARK: - Stage 1 Slice 3: EditHistory & AutomationWorkflow

    @Test(.fastTest) func automationCaptureReplayAndLegacyDecodeForFrameFX() throws {
        #expect(AutomationWorkflow.currentVersion == 19)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // Temporal denoise-only capture (false -> true).
        var temporalOn = Grade()
        temporalOn.picture.temporalNoiseReduction = true
        let temporalStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: temporalOn,
            title: "Enable Temporal Denoise"
        ))
        #expect(temporalStep.requiresVideo)
        #expect(temporalStep.parameterSummary() == "Temporal Denoise")
        try temporalStep.validate()

        let temporalWorkflow = AutomationWorkflow(name: "Temporal FX", steps: [temporalStep])
        #expect(temporalWorkflow.requiresVideo)
        try temporalWorkflow.validate()

        let temporalData = try encoder.encode(temporalWorkflow)
        let temporalJSON = try #require(try JSONSerialization.jsonObject(with: temporalData) as? [String: Any])
        let temporalStepsJSON = try #require(temporalJSON["steps"] as? [[String: Any]])
        #expect(temporalStepsJSON.first?["temporalNoiseReduction"] as? Bool == true)

        let decodedTemporalWorkflow = try decoder.decode(AutomationWorkflow.self, from: temporalData)
        try decodedTemporalWorkflow.validate()
        #expect(decodedTemporalWorkflow.steps == [temporalStep])
        #expect(decodedTemporalWorkflow.requiresVideo)

        let preparedTemporal = try decodedTemporalWorkflow.prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) {
            _ = try preparedTemporal.apply(to: Grade(), isVideo: false)
        }
        let appliedTemporal = try preparedTemporal.apply(to: Grade(), isVideo: true)
        #expect(appliedTemporal.picture.temporalNoiseReduction == true)

        // Temporal denoise disable (true -> false) replays and summarizes as Spatial Denoise.
        let disableStep = try #require(try AutomationStep.capture(
            before: temporalOn,
            after: Grade(),
            title: "Disable Temporal Denoise"
        ))
        #expect(disableStep.requiresVideo)
        #expect(disableStep.parameterSummary() == "Spatial Denoise")
        let disabledResult = try AutomationWorkflow(name: "Disable Temporal", steps: [disableStep])
            .prepared(availableStyles: [:])
            .apply(to: temporalOn, isVideo: true)
        #expect(disabledResult.picture.temporalNoiseReduction == false)

        // withID preserves temporalNoiseReduction.
        let clonedTemporal = temporalStep.withID(UUID())
        #expect(clonedTemporal.requiresVideo)
        #expect(clonedTemporal.parameterSummary() == "Temporal Denoise")

        // Motion blur-only capture (picture dict path).
        var motionGrade = Grade()
        motionGrade.picture.motionBlur = 0.5
        let motionStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: motionGrade,
            title: "Adjust Motion Blur"
        ))
        #expect(motionStep.requiresVideo)
        #expect(motionStep.parameterSummary() == "Motion Blur +0.50")
        try motionStep.validate()

        let motionWorkflow = AutomationWorkflow(name: "Motion FX", steps: [motionStep])
        #expect(motionWorkflow.requiresVideo)
        try motionWorkflow.validate()

        let motionData = try encoder.encode(motionWorkflow)
        let motionJSON = try #require(try JSONSerialization.jsonObject(with: motionData) as? [String: Any])
        let motionStepsJSON = try #require(motionJSON["steps"] as? [[String: Any]])
        #expect(motionStepsJSON.first?["temporalNoiseReduction"] == nil)

        let decodedMotionWorkflow = try decoder.decode(AutomationWorkflow.self, from: motionData)
        try decodedMotionWorkflow.validate()
        #expect(decodedMotionWorkflow.steps == [motionStep])
        #expect(decodedMotionWorkflow.requiresVideo)

        let preparedMotion = try decodedMotionWorkflow.prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) {
            _ = try preparedMotion.apply(to: Grade(), isVideo: false)
        }
        let appliedMotion = try preparedMotion.apply(to: Grade(), isVideo: true)
        #expect(appliedMotion.picture.motionBlur == 0.5)
        #expect(appliedMotion.picture.temporalNoiseReduction == false)

        // Exposure-only step does not require video and omits temporalNoiseReduction in JSON.
        var exposed = Grade()
        exposed.picture.exposure = 0.5
        let exposureStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: exposed,
            title: "Exposure"
        ))
        #expect(!exposureStep.requiresVideo)
        let exposureJSON = try #require(
            try JSONSerialization.jsonObject(with: try encoder.encode(exposureStep)) as? [String: Any]
        )
        #expect(exposureJSON["temporalNoiseReduction"] == nil)

        // Hand-written JSON without temporalNoiseReduction decodes cleanly and applies picture.motionBlur.
        let legacyStepJSON = Data(
            #"{"id":"00000000-0000-0000-0000-000000000001","title":"Motion Blur","picture":{"motionBlur":0.5},"dependencyNames":{}}"#.utf8
        )
        let decodedLegacy = try decoder.decode(AutomationStep.self, from: legacyStepJSON)
        try decodedLegacy.validate()
        #expect(decodedLegacy.requiresVideo)
        let legacyApplied = try AutomationWorkflow(name: "Legacy Motion", steps: [decodedLegacy])
            .prepared(availableStyles: [:])
            .apply(to: Grade(), isVideo: true)
        #expect(legacyApplied.picture.motionBlur == 0.5)
        #expect(legacyApplied.picture.temporalNoiseReduction == false)

        // Out-of-range motionBlur in picture dict fails step validation.
        let invalidMotionJSON = Data(
            #"{"id":"00000000-0000-0000-0000-000000000002","title":"Bad Motion Blur","picture":{"motionBlur":1.5},"dependencyNames":{}}"#.utf8
        )
        let decodedInvalid = try decoder.decode(AutomationStep.self, from: invalidMotionJSON)
        #expect(throws: LuttyError.self) {
            try decodedInvalid.validate()
        }
    }

    // MARK: - Stage 2 Slice 1: VTFrameProcessorPipeline

    private static func lumaStats(
        _ pixels: [UInt8],
        width: Int,
        height: Int
    ) -> (centroidX: Double, maxLumaColumn: Int) {
        var columnSums = [Double](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let luma = 0.2126 * Double(pixels[offset])
                    + 0.7152 * Double(pixels[offset + 1])
                    + 0.0722 * Double(pixels[offset + 2])
                columnSums[x] += luma
            }
        }
        var weightedSum = 0.0
        var totalLuma = 0.0
        var bestCol = 0
        var bestSum = -1.0
        for x in 0..<width {
            let sum = columnSums[x]
            weightedSum += Double(x) * sum
            totalLuma += sum
            if sum > bestSum {
                bestSum = sum
                bestCol = x
            }
        }
        let centroidX = totalLuma > 0 ? weightedSum / totalLuma : 0.0
        return (centroidX, bestCol)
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

    // MARK: - Stage 2 Slice 2a: Export Frame-Rate Conversion

    private struct DecodedFrameSummary {
        let time: CMTime
        let width: Int
        let height: Int
        let centroidX: Double
        let maxLumaColumn: Int
        let rgba: [UInt8]
    }

    private static func readVideoFramesAndStats(
        from asset: AVAsset,
        captureIndices: Set<Int>
    ) async throws -> (timestamps: [CMTime], captured: [Int: DecodedFrameSummary]) {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            return ([], [:])
        }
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
        var captured: [Int: DecodedFrameSummary] = [:]
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            times.append(pts)
            if captureIndices.contains(index), let buffer = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
                let width = CVPixelBufferGetWidth(buffer)
                let height = CVPixelBufferGetHeight(buffer)
                let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
                if let base = CVPixelBufferGetBaseAddress(buffer) {
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    var rgba = [UInt8](repeating: 0, count: width * height * 4)
                    for y in 0..<height {
                        let row = ptr.advanced(by: y * bytesPerRow)
                        for x in 0..<width {
                            let dst = (y * width + x) * 4
                            rgba[dst + 0] = row[x * 4 + 2]
                            rgba[dst + 1] = row[x * 4 + 1]
                            rgba[dst + 2] = row[x * 4 + 0]
                            rgba[dst + 3] = row[x * 4 + 3]
                        }
                    }
                    let stats = Self.lumaStats(rgba, width: width, height: height)
                    captured[index] = DecodedFrameSummary(
                        time: pts,
                        width: width,
                        height: height,
                        centroidX: stats.centroidX,
                        maxLumaColumn: stats.maxLumaColumn,
                        rgba: rgba
                    )
                }
            }
            index += 1
        }
        if let error = reader.error { throw error }
        return (times, captured)
    }

    @Test(.fastTest) func resolveTargetFrameRateHonouredAndRejected() throws {
        let videoURL = URL(fileURLWithPath: "/synthetic.mp4")
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let sourceFPS = 30_000.0 / 1001.0

        // Allowed targetFps on youtube-4k: 29.97 -> 60 regrids and sets framesPerSecond == 60.
        let honouredConfig = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-4k",
            settings: ["targetFps": "60"]
        )
        let honouredPlan = try honouredConfig.resolve(
            bounds: bounds, grade: Grade(), aspect: "keep", ext: "mp4",
            duration: 8.0, fps: sourceFPS
        )
        #expect(honouredPlan.frameRate == .rate60)
        #expect(honouredPlan.regridsFrameRate)
        #expect(honouredPlan.framesPerSecond == 60.0)
        #expect(!honouredPlan.warnings.contains { $0.contains("not supported by this preset") })

        // Disallowed targetFps on youtube-1080p (acceptedRates cap at 30): keeps resolved source rate + adds 1 warning.
        let baseline1080 = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-1080p",
            settings: [:]
        ).resolve(
            bounds: bounds, grade: Grade(), aspect: "keep", ext: "mp4",
            duration: 8.0, fps: sourceFPS
        )
        let rejectedConfig = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-1080p",
            settings: ["targetFps": "60"]
        )
        let rejectedPlan = try rejectedConfig.resolve(
            bounds: bounds, grade: Grade(), aspect: "keep", ext: "mp4",
            duration: 8.0, fps: sourceFPS
        )
        #expect(rejectedPlan.frameRate == .ntsc29_97)
        #expect(!rejectedPlan.regridsFrameRate)
        #expect(rejectedPlan.warnings.count == baseline1080.warnings.count + 1)
        let rejectionWarning = try #require(rejectedPlan.warnings.first { $0.contains("not supported by this preset") })
        #expect(rejectionWarning.contains("60 fps"))
        #expect(rejectionWarning.contains("29.97 fps"))

        // Disallowed targetFps when source fps is unknown falls back to "the source frame rate" wording.
        let rejectedNilFPSPlan = try rejectedConfig.resolve(
            bounds: bounds, grade: Grade(), aspect: "keep", ext: "mp4",
            duration: 8.0, fps: nil
        )
        #expect(rejectedNilFPSPlan.frameRate == nil)
        #expect(!rejectedNilFPSPlan.regridsFrameRate)
        #expect(rejectedNilFPSPlan.warnings.contains {
            $0.contains("not supported by this preset") && $0.contains("the source frame rate")
        })

        // targetFps matching source rate: no regridding, no warning.
        let matchingConfig = try ProductionExport.Configuration(
            source: videoURL,
            preset: "youtube-4k",
            settings: ["targetFps": "29.97"]
        )
        let matchingPlan = try matchingConfig.resolve(
            bounds: bounds, grade: Grade(), aspect: "keep", ext: "mp4",
            duration: 8.0, fps: sourceFPS
        )
        #expect(matchingPlan.frameRate == .ntsc29_97)
        #expect(!matchingPlan.regridsFrameRate)
        #expect(!matchingPlan.warnings.contains { $0.contains("not supported by this preset") })
    }

    @Test(.tags(.media), .mediaTest) func opticalFlowExportSynthesizesMidFrames() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-frc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appending(path: "moving-bar-25fps.mp4")
        try await writeTestVideo(
            to: sourceURL,
            width: 320,
            height: 180,
            frameRate: .rate25,
            frameCount: 25,
            colorForPixel: { frameIndex, x, _ in
                let barStart = 20 + frameIndex * 8
                return (x >= barStart && x < barStart + 20) ? (255, 255, 255) : (0, 0, 0)
            }
        )

        // Custom preset with no longEdge keeps source 320x180 dimensions and has acceptedRates == nil.
        let opticalFlowURL = folder.appending(path: "out-optical-flow-50fps.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: Grade(),
            destination: opticalFlowURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: ["frameRateMode": "optical-flow", "targetFps": "50"]
        )
        #expect(FileManager.default.fileExists(atPath: opticalFlowURL.path))

        let caps = FrameProcessingCapabilities.probe()
        guard caps.frameRateConversion.available else {
            return
        }

        let cadenceURL = folder.appending(path: "out-cadence-50fps.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: Grade(),
            destination: cadenceURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: ["frameRateMode": "cadence", "targetFps": "50"]
        )

        let opticalFlowResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: opticalFlowURL),
            captureIndices: [0, 1, 2]
        )
        #expect((48...52).contains(opticalFlowResult.timestamps.count))
        let of0 = try #require(opticalFlowResult.captured[0])
        let of1 = try #require(opticalFlowResult.captured[1])
        let of2 = try #require(opticalFlowResult.captured[2])
        #expect(of0.width == 320 && of0.height == 180)
        #expect(of1.width == 320 && of1.height == 180)
        #expect(abs(of1.time.seconds - 0.02) < 0.005)

        let cadenceResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: cadenceURL),
            captureIndices: [0, 1, 2]
        )
        #expect((48...52).contains(cadenceResult.timestamps.count))
        let cad0 = try #require(cadenceResult.captured[0])
        let cad1 = try #require(cadenceResult.captured[1])
        // Bar moves +8 px per source frame (frame 0 at x=20..<40, source frame 1 at x=28..<48).
        // Synthesized frame 1 sits mid-way between frame 0 and frame 2 (~+4 px from each).
        #expect(of1.centroidX - of0.centroidX >= 3.0)
        #expect(of2.centroidX - of1.centroidX >= 3.0)
        #expect(cad0.width == 320 && cad0.height == 180)
        #expect(abs(cad1.centroidX - cad0.centroidX) < 1.0)
        #expect(of1.centroidX - cad1.centroidX >= 3.0)
    }

    // MARK: - Stage 2 Slice 2b: Export Motion Blur

    private static func writeMovingBarClip(to url: URL) async throws {
        try await writeTestVideo(
            to: url,
            width: 320,
            height: 180,
            frameRate: .rate25,
            frameCount: 25,
            colorForPixel: { frameIndex, x, _ in
                let barStart = 20 + frameIndex * 8
                return (x >= barStart && x < barStart + 20) ? (255, 255, 255) : (0, 0, 0)
            }
        )
    }

    @Test(.tags(.media), .mediaTest) func motionBlurExportSmearsMovingBar() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-blur-bar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appending(path: "moving-bar-25fps.mp4")
        try await Self.writeMovingBarClip(to: sourceURL)

        let dryURL = folder.appending(path: "out-dry.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: Grade(),
            destination: dryURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        var blurGrade = Grade()
        blurGrade.picture.motionBlur = 0.5

        // Use high quality (.quality prioritization) for directional assertions because
        // VTMotionBlur at .normal (.balanced) can intermittently pass through extreme synthetic bars unchanged.
        let highURL = folder.appending(path: "out-blur-high.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: blurGrade,
            destination: highURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: ["frameProcessingQuality": "high"]
        )

        let balancedURL = folder.appending(path: "out-blur-balanced.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: blurGrade,
            destination: balancedURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        #expect(FileManager.default.fileExists(atPath: dryURL.path))
        #expect(FileManager.default.fileExists(atPath: highURL.path))
        #expect(FileManager.default.fileExists(atPath: balancedURL.path))

        let dryResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: dryURL),
            captureIndices: [10]
        )
        let highResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: highURL),
            captureIndices: [10]
        )
        let balancedResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: balancedURL),
            captureIndices: [10]
        )

        #expect(dryResult.timestamps.count == 25)
        #expect(highResult.timestamps.count == 25)
        #expect(balancedResult.timestamps.count == 25)

        let dryMid = try #require(dryResult.captured[10])
        let highMid = try #require(highResult.captured[10])
        let balancedMid = try #require(balancedResult.captured[10])
        #expect(dryMid.width == 320 && dryMid.height == 180)
        #expect(highMid.width == 320 && highMid.height == 180)
        #expect(balancedMid.width == 320 && balancedMid.height == 180)

        let caps = FrameProcessingCapabilities.probe()
        guard caps.motionBlur.available else {
            return
        }

        // Frame 10 bar spans x=100..<120 (prev frame 9: 92..<112, next frame 11: 108..<128; +8 px/frame).
        // Columns 120..<124 lie immediately past the leading edge; 96..<100 lie immediately past the trailing edge.
        // Observed on Apple silicon (H.264 320x180 25fps, motionBlur 0.5):
        //   leading 120..<124: dry ~0.11, high ~20.17 (delta ~20.07), balanced ~22.10
        //   trailing 96..<100: dry ~0.09, high ~21.03 (delta ~20.94), balanced ~23.21
        //   static 260..<320 mean abs diff dry vs high: ~0.07
        // Thresholds set at ~50% of observed delta (>= 10.0) and < 3.0 on the static region.
        let dryLead = Self.regionMeanLuma(dryMid.rgba, width: 320, xRange: 120..<124, yRange: 0..<180)
        let highLead = Self.regionMeanLuma(highMid.rgba, width: 320, xRange: 120..<124, yRange: 0..<180)
        let dryTrail = Self.regionMeanLuma(dryMid.rgba, width: 320, xRange: 96..<100, yRange: 0..<180)
        let highTrail = Self.regionMeanLuma(highMid.rgba, width: 320, xRange: 96..<100, yRange: 0..<180)
        let staticDiff = Self.meanAbsoluteByteDiff(
            dryMid.rgba, highMid.rgba, width: 320, xRange: 260..<320, yRange: 0..<180
        )

        #expect(highLead - dryLead >= 10.0)
        #expect(highTrail - dryTrail >= 10.0)
        #expect(staticDiff < 3.0)
        // Export C (.balanced) already verified for export success, exact 25 frame count, and 320x180 dims above;
        // no hard directional assertion at .normal prioritization due to known framework nondeterminism on synthetic bars.
        _ = balancedMid
    }

    @Test(.tags(.media), .mediaTest) func motionBlurStaticClipUnchanged() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-blur-static-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appending(path: "static-pattern-25fps.mp4")
        try await writeTestVideo(
            to: sourceURL,
            width: 320,
            height: 180,
            frameRate: .rate25,
            frameCount: 25,
            colorForPixel: { _, x, y in
                let tile: UInt8 = (((x / 16) + (y / 16)) % 2 == 0) ? 210 : 70
                return (tile, UInt8((x * 2 + y) % 256), 255 - tile)
            }
        )

        let dryURL = folder.appending(path: "out-static-dry.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: Grade(),
            destination: dryURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        var blurGrade = Grade()
        blurGrade.picture.motionBlur = 0.5
        let blurURL = folder.appending(path: "out-static-blur.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: blurGrade,
            destination: blurURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: ["frameProcessingQuality": "high"]
        )

        let dryResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: dryURL),
            captureIndices: [10]
        )
        let blurResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: blurURL),
            captureIndices: [10]
        )
        #expect(dryResult.timestamps.count == 25)
        #expect(blurResult.timestamps.count == 25)

        let dryMid = try #require(dryResult.captured[10])
        let blurMid = try #require(blurResult.captured[10])
        #expect(dryMid.width == 320 && dryMid.height == 180)
        #expect(blurMid.width == 320 && blurMid.height == 180)

        let caps = FrameProcessingCapabilities.probe()
        guard caps.motionBlur.available else {
            return
        }

        // Observed mean abs byte diff on static checker clip: ~0.30 (H.264 noise only).
        // Threshold set to ~3.3x observed (< 1.0, well within < 3.0 ceiling).
        let meanDiff = Self.meanAbsoluteByteDiff(
            dryMid.rgba, blurMid.rgba, width: 320, xRange: 0..<320, yRange: 0..<180
        )
        #expect(meanDiff < 1.0)
    }

    @Test(.tags(.media), .mediaTest) func motionBlurWithOpticalFlowFRC() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-blur-frc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appending(path: "moving-bar-25fps.mp4")
        try await Self.writeMovingBarClip(to: sourceURL)

        var blurGrade = Grade()
        blurGrade.picture.motionBlur = 0.5
        let outURL = folder.appending(path: "out-blur-frc-50fps.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: blurGrade,
            destination: outURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [
                "frameRateMode": "optical-flow",
                "targetFps": "50",
                "frameProcessingQuality": "high",
            ]
        )
        #expect(FileManager.default.fileExists(atPath: outURL.path))

        let caps = FrameProcessingCapabilities.probe()
        guard caps.motionBlur.available && caps.frameRateConversion.available else {
            return
        }

        let result = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: outURL),
            captureIndices: [0, 1, 2]
        )
        #expect((48...52).contains(result.timestamps.count))
        let f0 = try #require(result.captured[0])
        let f1 = try #require(result.captured[1])
        let f2 = try #require(result.captured[2])
        #expect(f0.width == 320 && f0.height == 180)
        #expect(f1.width == 320 && f1.height == 180)
        #expect(f2.width == 320 && f2.height == 180)
        #expect(abs(f1.time.seconds - 0.02) < 0.005)
        // Observed centroids: f0 ~29.77, f1 ~34.34 (+4.57), f2 ~38.29 (+3.95).
        #expect(f1.centroidX - f0.centroidX >= 2.5)
        #expect(f2.centroidX - f1.centroidX >= 2.5)
    }

    // MARK: - Stage 3 Slice 1: Temporal Noise Filter, Super Resolution & Asset Download

    private static func makeNoisyGradientImage(
        width: Int = 320,
        height: Int = 180,
        frameIndex: Int
    ) -> CIImage {
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        let denom = max(1, width - 1)
        for y in 0..<height {
            for x in 0..<width {
                let base = 48 + (x * 160) / denom
                // Deterministic per-pixel hash so noise is uncorrelated across frames
                // (a linear `(x*31 + y*17 + frame*53) % 51` shifts by +2/frame since 53 ≡ 2 mod 51).
                var h = UInt64(x &* 374_761_393 &+ y &* 668_265_263 &+ frameIndex &* 2_147_483_647)
                h = (h ^ (h >> 13)) &* 1_274_126_177
                h = h ^ (h >> 16)
                let noise = Int(h % 51) - 25
                let value = UInt8(max(0, min(255, base + noise)))
                let offset = (y * width + x) * 4
                raw[offset] = value
                raw[offset + 1] = value
                raw[offset + 2] = value
                raw[offset + 3] = 255
            }
        }
        return CIImage(
            bitmapData: Data(raw),
            bytesPerRow: width * 4,
            size: CGSize(width: width, height: height),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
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

    // MARK: - Stage 3 Slice 2: Temporal Denoise & Super Resolution Export Wiring

    @Test(.tags(.media), .mediaTest) func temporalDenoiseExportReducesNoise() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-temporal-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let width = 320
        let height = 180
        let denom = max(1, width - 1)
        let sourceURL = folder.appending(path: "noisy-gradient-25fps.mp4")
        try await writeTestVideo(
            to: sourceURL,
            width: width,
            height: height,
            frameRate: .rate25,
            frameCount: 25,
            colorForPixel: { frameIndex, x, y in
                let base = 48 + (x * 160) / denom
                var h = UInt64(x &* 374_761_393 &+ y &* 668_265_263 &+ frameIndex &* 2_147_483_647)
                h = (h ^ (h >> 13)) &* 1_274_126_177
                h = h ^ (h >> 16)
                let noise = Int(h % 51) - 25
                let value = UInt8(max(0, min(255, base + noise)))
                return (value, value, value)
            }
        )

        let dryURL = folder.appending(path: "out-dry.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: Grade(),
            destination: dryURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        var spatialGrade = Grade()
        spatialGrade.picture.noiseReduction = 0.5
        spatialGrade.picture.temporalNoiseReduction = false
        let spatialURL = folder.appending(path: "out-spatial.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: spatialGrade,
            destination: spatialURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        var temporalGrade = Grade()
        temporalGrade.picture.noiseReduction = 0.5
        temporalGrade.picture.temporalNoiseReduction = true
        let temporalURL = folder.appending(path: "out-temporal.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: temporalGrade,
            destination: temporalURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )

        let dryResult = try await Self.readVideoFramesAndStats(from: AVURLAsset(url: dryURL), captureIndices: [10])
        let spatialResult = try await Self.readVideoFramesAndStats(from: AVURLAsset(url: spatialURL), captureIndices: [10])
        let temporalResult = try await Self.readVideoFramesAndStats(from: AVURLAsset(url: temporalURL), captureIndices: [10])

        #expect(dryResult.timestamps.count == 25)
        #expect(spatialResult.timestamps.count == 25)
        #expect(temporalResult.timestamps.count == 25)

        let dryMid = try #require(dryResult.captured[10])
        let spatialMid = try #require(spatialResult.captured[10])
        let temporalMid = try #require(temporalResult.captured[10])
        #expect(dryMid.width == width && dryMid.height == height)
        #expect(spatialMid.width == width && spatialMid.height == height)
        #expect(temporalMid.width == width && temporalMid.height == height)

        let caps = FrameProcessingCapabilities.probe()
        guard caps.temporalDenoise.available else {
            return
        }

        let xRange = 16..<(width - 16)
        let yRange = 16..<(height - 16)
        let dryVar = Self.columnDetrendedLumaVariance(dryMid.rgba, width: width, xRange: xRange, yRange: yRange)
        let spatialVar = Self.columnDetrendedLumaVariance(spatialMid.rgba, width: width, xRange: xRange, yRange: yRange)
        let temporalVar = Self.columnDetrendedLumaVariance(temporalMid.rgba, width: width, xRange: xRange, yRange: yRange)
        // Observed on M4 Pro (macOS 26.6.2, H.264 320x180 25fps, noiseReduction 0.5, frame 10):
        //   dryVar ~172.59, spatialVar ~270.28, temporalVar ~69.79 (-59.6% vs dry, 0.26x spatial).
        #expect(dryVar > 0)
        #expect(temporalVar <= dryVar * 0.65)
        #expect(temporalVar <= spatialVar * 1.05)
    }

    @Test(.tags(.media), .mediaTest) func superResolutionExportUpscales() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-sr-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appending(path: "moving-bar-25fps.mp4")
        try await Self.writeMovingBarClip(to: sourceURL)

        // Place text in the bottom-right corner (x ~ 0.85, y ~ 0.15 in CI y-up coords),
        // completely outside the bar sweep (x = 20..<232 of 320, i.e., x < 0.725 across all 25 frames).
        var grade = Grade()
        var overlay = TextOverlay(kind: .text)
        overlay.content = "LUTTY"
        overlay.position = CGPoint(x: 0.85, y: 0.15)
        overlay.fontScale = 0.08
        overlay.alignment = .center
        grade.textOverlays = [overlay]

        let dryURL = folder.appending(path: "out-dry-1080p.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: grade,
            destination: dryURL,
            preset: "youtube-1080p",
            aspect: "keep",
            includeLocation: false,
            settings: [:]
        )
        #expect(FileManager.default.fileExists(atPath: dryURL.path))

        guard SuperResolutionAsset.status() == "ready" else {
            return
        }

        let srURL = folder.appending(path: "out-sr-1080p.mp4")
        try await ProductionExport.run(
            source: sourceURL,
            grade: grade,
            destination: srURL,
            preset: "youtube-1080p",
            aspect: "keep",
            includeLocation: false,
            settings: ["enhanceResolution": "true"]
        )
        #expect(FileManager.default.fileExists(atPath: srURL.path))

        let dryResult = try await Self.readVideoFramesAndStats(from: AVURLAsset(url: dryURL), captureIndices: [10])
        let srResult = try await Self.readVideoFramesAndStats(from: AVURLAsset(url: srURL), captureIndices: [10])

        #expect(dryResult.timestamps.count == 25)
        #expect(srResult.timestamps.count == 25)

        let dryMid = try #require(dryResult.captured[10])
        let srMid = try #require(srResult.captured[10])
        #expect(dryMid.width == 1920 && dryMid.height == 1080)
        #expect(srMid.width == 1920 && srMid.height == 1080)

        // Frame 10 bar spans source x=100..<120 -> 1920-wide x=600..<720.
        // Inspect a band around the bar edges (x=570..<750, y=100..<980) for SR-vs-Lanczos divergence.
        let barDiff = Self.meanAbsoluteByteDiff(
            dryMid.rgba, srMid.rgba, width: 1920, xRange: 570..<750, yRange: 100..<980
        )

        // Convert overlay CI rect (y-up) to RGBA row indices (y-down) at 1920x1080 delivery size.
        let textLayout = try #require(overlay.layout(in: CGRect(x: 0, y: 0, width: 1920, height: 1080)))
        let textXRange = max(0, Int(floor(textLayout.rect.minX)))..<min(1920, Int(ceil(textLayout.rect.maxX)))
        let textYRange = max(0, 1080 - Int(ceil(textLayout.rect.maxY)))..<min(1080, 1080 - Int(floor(textLayout.rect.minY)))
        let textMeanLuma = Self.regionMeanLuma(dryMid.rgba, width: 1920, xRange: textXRange, yRange: textYRange)
        let textDiff = Self.meanAbsoluteByteDiff(
            dryMid.rgba, srMid.rgba, width: 1920, xRange: textXRange, yRange: textYRange
        )
        // Observed on M4 Pro (macOS 26.6.2, 320x180 -> youtube-1080p 1920x1080 HEVC 10-bit, frame 10):
        //   barDiff ~4.20, textDiff ~0.33, textMeanLuma ~41.96 (textRect 1496..<1769 x 866..<969).
        #expect(textMeanLuma > 5.0)
        #expect(barDiff > 1.0)
        #expect(textDiff < 2.0)
        #expect(barDiff > textDiff)
    }

    // MARK: - Stage 4 Slice 1: Shared FX Helpers & FrameFXPreviewRenderer

    private static func renderRGBA(
        _ image: CIImage,
        engine: GradeEngine,
        colorSpace: CGColorSpace
    ) -> [UInt8] {
        let bounds = image.extent.integral
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            engine.context.render(
                image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                bounds: bounds, format: .RGBA8, colorSpace: colorSpace
            )
        }
        return pixels
    }

    private static func writeNoisyGradientClip(
        to url: URL,
        width: Int = 320,
        height: Int = 180,
        frameCount: Int = 25
    ) async throws {
        let denom = max(1, width - 1)
        try await writeTestVideo(
            to: url,
            width: width,
            height: height,
            frameRate: .rate25,
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                let base = 48 + (x * 160) / denom
                var h = UInt64(x &* 374_761_393 &+ y &* 668_265_263 &+ frameIndex &* 2_147_483_647)
                h = (h ^ (h >> 13)) &* 1_274_126_177
                h = h ^ (h >> 16)
                let noise = Int(h % 51) - 25
                let value = UInt8(max(0, min(255, base + noise)))
                return (value, value, value)
            }
        )
    }

    @Test(.fastTest) func chainHelpersRespectGates() {
        let engine = GradeEngine()
        let pipeline = VTFrameProcessorPipeline()
        defer { pipeline.endAllSessions() }

        let curr = Self.makeNoisyGradientImage(width: 320, height: 180, frameIndex: 1)
        let prev = Self.makeNoisyGradientImage(width: 320, height: 180, frameIndex: 0)
        let next = Self.makeNoisyGradientImage(width: 320, height: 180, frameIndex: 2)
        let t0 = CMTime(value: 0, timescale: 25)
        let t1 = CMTime(value: 1, timescale: 25)
        let t2 = CMTime(value: 2, timescale: 25)

        // Temporal denoise gate: off when temporalNoiseReduction == false, strength == 0, or sourceIsHDR == true.
        var spatialOnly = PictureAdjustments()
        spatialOnly.noiseReduction = 0.5
        spatialOnly.temporalNoiseReduction = false
        let spatialResult = pipeline.denoiseIfNeeded(
            current: curr, currentTime: t1,
            previous: (prev, t0), next: (next, t2),
            picture: spatialOnly, isDiscontinuity: true,
            sourceIsHDR: false, context: engine.context
        )
        #expect(!spatialResult.applied)

        var zeroTemporal = PictureAdjustments()
        zeroTemporal.noiseReduction = 0.0
        zeroTemporal.temporalNoiseReduction = true
        let zeroResult = pipeline.denoiseIfNeeded(
            current: curr, currentTime: t1,
            previous: (prev, t0), next: (next, t2),
            picture: zeroTemporal, isDiscontinuity: true,
            sourceIsHDR: false, context: engine.context
        )
        #expect(!zeroResult.applied)

        var hdrTemporal = PictureAdjustments()
        hdrTemporal.noiseReduction = 0.5
        hdrTemporal.temporalNoiseReduction = true
        let hdrResult = pipeline.denoiseIfNeeded(
            current: curr, currentTime: t1,
            previous: (prev, t0), next: (next, t2),
            picture: hdrTemporal, isDiscontinuity: true,
            sourceIsHDR: true, context: engine.context
        )
        #expect(!hdrResult.applied)

        // Motion blur gate: off when motionBlur == 0 returns identical pixels.
        let currBytes = Self.renderRGBA(curr, engine: engine)
        let noBlur = pipeline.blurIfNeeded(
            current: curr, currentTime: t1,
            previous: (prev, t0), next: (next, t2),
            picture: PictureAdjustments(), isDiscontinuity: true,
            quality: .balanced, context: engine.context
        )
        #expect(Self.renderRGBA(noBlur, engine: engine) == currBytes)
    }

    @Test(.tags(.media), .mediaTest) func pausedFrameAppliesBlurAndTemporalDenoise() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-preview-paused-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let engine = GradeEngine()
        let caps = FrameProcessingCapabilities.probe()
        let t10 = CMTime(value: 10, timescale: 25) // 0.4s, frame 10

        // Part 1: Motion blur on moving-bar clip.
        let barURL = folder.appending(path: "moving-bar-25fps.mp4")
        try await Self.writeMovingBarClip(to: barURL)

        var blurGrade = Grade()
        blurGrade.picture.motionBlur = 0.5

        let dryBar = try await engine.editedVideoFrame(from: barURL, at: 0.4, with: Grade())
        let blurRenderer = FrameFXPreviewRenderer()
        let fxBar = try await blurRenderer.renderPausedFrame(
            source: barURL,
            grade: blurGrade,
            atEditedTime: t10,
            quality: .highQuality,
            engine: engine
        )
        #expect(!fxBar.isGap)
        #expect(!fxBar.temporalApplied)
        #expect(fxBar.sourceTime != nil)
        #expect(abs(fxBar.editedTime.seconds - 0.4) < 1e-6)
        #expect(Int(fxBar.image.extent.width.rounded()) == 320)
        #expect(Int(fxBar.image.extent.height.rounded()) == 180)

        if caps.motionBlur.available {
            let dryBytes = Self.renderRGBA(dryBar.image, engine: engine)
            let fxBytes = Self.renderRGBA(fxBar.image, engine: engine)
            // Frame 10 bar spans x=100..<120 (+8 px/frame): leading gap 120..<124, trailing gap 96..<100, static 260..<320.
            let dryLead = Self.regionMeanLuma(dryBytes, width: 320, xRange: 120..<124, yRange: 0..<180)
            let fxLead = Self.regionMeanLuma(fxBytes, width: 320, xRange: 120..<124, yRange: 0..<180)
            let dryTrail = Self.regionMeanLuma(dryBytes, width: 320, xRange: 96..<100, yRange: 0..<180)
            let fxTrail = Self.regionMeanLuma(fxBytes, width: 320, xRange: 96..<100, yRange: 0..<180)
            let staticDiff = Self.meanAbsoluteByteDiff(dryBytes, fxBytes, width: 320, xRange: 260..<320, yRange: 0..<180)
            // Observed on Apple silicon (320x180 25fps, motionBlur 0.5, highQuality, frame 10):
            //   leading 120..<124: dry 0.00 -> fx 24.61; trailing 96..<100: dry 0.00 -> fx 25.75; staticDiff 0.00.
            #expect(fxLead - dryLead >= 10.0)
            #expect(fxTrail - dryTrail >= 10.0)
            #expect(staticDiff < 3.0)
        }

        // Part 2: Temporal denoise vs spatial-only grade on noisy gradient clip.
        let noisyURL = folder.appending(path: "noisy-gradient-25fps.mp4")
        try await Self.writeNoisyGradientClip(to: noisyURL)

        let dryNoisy = try await engine.editedVideoFrame(from: noisyURL, at: 0.4, with: Grade())

        var temporalGrade = Grade()
        temporalGrade.picture.noiseReduction = 0.5
        temporalGrade.picture.temporalNoiseReduction = true
        let temporalRenderer = FrameFXPreviewRenderer()
        let temporalFrame = try await temporalRenderer.renderPausedFrame(
            source: noisyURL,
            grade: temporalGrade,
            atEditedTime: t10,
            quality: .balanced,
            engine: engine
        )

        var spatialGrade = Grade()
        spatialGrade.picture.noiseReduction = 0.5
        spatialGrade.picture.temporalNoiseReduction = false
        let spatialRenderer = FrameFXPreviewRenderer()
        let spatialFrame = try await spatialRenderer.renderPausedFrame(
            source: noisyURL,
            grade: spatialGrade,
            atEditedTime: t10,
            quality: .balanced,
            engine: engine
        )
        #expect(!spatialFrame.isGap)
        #expect(!spatialFrame.temporalApplied)

        if caps.temporalDenoise.available {
            #expect(temporalFrame.temporalApplied)
            let dryBytes = Self.renderRGBA(dryNoisy.image, engine: engine)
            let temporalBytes = Self.renderRGBA(temporalFrame.image, engine: engine)
            let xRange = 16..<(320 - 16)
            let yRange = 16..<(180 - 16)
            let dryVar = Self.columnDetrendedLumaVariance(dryBytes, width: 320, xRange: xRange, yRange: yRange)
            let temporalVar = Self.columnDetrendedLumaVariance(temporalBytes, width: 320, xRange: xRange, yRange: yRange)
            // Observed on Apple silicon (320x180 25fps noisy gradient, noiseReduction 0.5, frame 10):
            //   dryVar ~180.80 -> temporalVar ~73.28 (0.405x, -59.5%).
            #expect(dryVar > 0)
            #expect(temporalVar < dryVar * 0.65)
        } else {
            #expect(!temporalFrame.temporalApplied)
        }
    }

    @Test(.tags(.media), .mediaTest) func previewExportParity() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-preview-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appending(path: "moving-bar-25fps.mp4")
        try await Self.writeMovingBarClip(to: sourceURL)

        var grade = Grade()
        grade.picture.motionBlur = 0.5
        let settings = ["frameProcessingQuality": "high"]
        let exportURL = folder.appending(path: "export-blur-high.mp4")

        let plan = try await ProductionExport.plan(
            source: sourceURL,
            grade: grade,
            destination: exportURL,
            preset: "custom",
            aspect: "keep",
            settings: settings
        )

        try await ProductionExport.run(
            source: sourceURL,
            grade: grade,
            destination: exportURL,
            preset: "custom",
            aspect: "keep",
            includeLocation: false,
            settings: settings
        )

        let exportResult = try await Self.readVideoFramesAndStats(
            from: AVURLAsset(url: exportURL),
            captureIndices: [10]
        )
        #expect(exportResult.timestamps.count == 25)
        let exportFrame10 = try #require(exportResult.captured[10])
        #expect(exportFrame10.width == 320 && exportFrame10.height == 180)

        let engine = GradeEngine()
        let renderer = FrameFXPreviewRenderer()
        let fxFrame = try await renderer.renderPausedFrame(
            source: sourceURL,
            grade: grade,
            atEditedTime: CMTime(value: 10, timescale: 25),
            quality: .highQuality,
            engine: engine
        )
        #expect(!fxFrame.isGap)
        #expect(!fxFrame.temporalApplied)

        let rendered = ProductionExport.render(
            fxFrame.image,
            plan: plan,
            grade: grade,
            engine: engine,
            opaque: true,
            time: 0.4,
            pictureOwner: fxFrame.pictureOwner,
            sourceTime: fxFrame.sourceTime,
            skipSpatialNoiseReduction: fxFrame.temporalApplied
        )
        // Replicate VideoExport.append()'s 8-bit SDR dither and Rec.709 render space in the test harness.
        let isEightBit = !plan.codec.hasPrefix("prores") && plan.codec != MediaFormats.VideoCodec.hevc10.rawValue
        let quantized = (plan.dynamicRange == .sdr && isEightBit)
            ? ExportDither.apply8Bit(rendered, in: GradeEngine.rec709, seed: 10)
            : rendered
        let previewBytes = Self.renderRGBA(quantized, engine: engine, colorSpace: GradeEngine.rec709)

        let psnr = Self.lumaPSNR(previewBytes, exportFrame10.rgba, width: 320, height: 180)
        // Observed on Apple silicon (H.264 8-bit SDR, 320x180 25fps, motionBlur 0.5 highQuality, frame 10): ~46.82 dB.
        #expect(psnr >= 42.0, "Preview vs export parity PSNR \(psnr) dB below 42.0 dB gate")
    }
}
