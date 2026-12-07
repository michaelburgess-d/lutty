import CoreImage
import Foundation
import Testing
import VideoToolbox
@testable import LuttyCore

@Suite(.serialized, .timeLimit(.minutes(1)))
struct FrameProcessingTests {
    private static func makeAllVideoToolboxCapabilities(
        srAssetStatus: String = "ready"
    ) -> FrameProcessingCapabilities {
        FrameProcessingCapabilities(
            frameRateConversion: FrameEffectCapability(backend: "videotoolbox", available: true, minMacOS: "15.4"),
            motionBlur: FrameEffectCapability(backend: "videotoolbox", available: true, minMacOS: "15.4"),
            opticalFlow: FrameEffectCapability(backend: "videotoolbox", available: true, minMacOS: "15.4"),
            superResolution: FrameEffectCapability(
                backend: "videotoolbox",
                available: true,
                minMacOS: "26.0",
                modelId: FrameProcessingCapabilities.appleSuperResolutionModelID,
                assetStatus: srAssetStatus
            ),
            temporalDenoise: FrameEffectCapability(backend: "videotoolbox", available: true, minMacOS: "26.0"),
            lowLatencyFrameInterpolation: FrameEffectCapability(backend: "videotoolbox", available: true, minMacOS: "26.0"),
            lowLatencySuperResolution: FrameEffectCapability(backend: "videotoolbox", available: true, minMacOS: "26.0")
        )
    }

    private static func makeUnavailableCapabilities() -> FrameProcessingCapabilities {
        FrameProcessingCapabilities(
            frameRateConversion: FrameEffectCapability(backend: "frame-blend", available: false, minMacOS: "15.4"),
            motionBlur: FrameEffectCapability(backend: "none", available: false, minMacOS: "15.4"),
            opticalFlow: FrameEffectCapability(backend: "none", available: false, minMacOS: "15.4"),
            superResolution: FrameEffectCapability(
                backend: "standard-scaling",
                available: false,
                minMacOS: "26.0",
                modelId: FrameProcessingCapabilities.appleSuperResolutionModelID,
                assetStatus: "unsupported"
            ),
            temporalDenoise: FrameEffectCapability(backend: "spatial-fallback", available: false, minMacOS: "26.0"),
            lowLatencyFrameInterpolation: FrameEffectCapability(backend: "frame-blend", available: false, minMacOS: "26.0"),
            lowLatencySuperResolution: FrameEffectCapability(backend: "standard-scaling", available: false, minMacOS: "26.0")
        )
    }

    @Test(.fastTest) func exportFrameProcessingCodableRoundTripAndDefaults() throws {
        let defaults = ExportFrameProcessing()
        #expect(defaults.frameRateMode == .cadence)
        #expect(defaults.targetFrameRate == nil)
        #expect(defaults.enhanceResolution == false)
        #expect(defaults.quality == .balanced)
        #expect(defaults.isDefault)

        let qualityOnly = ExportFrameProcessing(quality: .highQuality)
        #expect(qualityOnly.isDefault)

        let configured = ExportFrameProcessing(
            frameRateMode: .opticalFlow,
            targetFrameRate: .rate60,
            enhanceResolution: true,
            quality: .highQuality
        )
        #expect(!configured.isDefault)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let data = try encoder.encode(configured)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(jsonObject["frameRateMode"] as? String == "optical-flow")
        #expect(jsonObject["quality"] as? String == "high")
        #expect(jsonObject["enhanceResolution"] as? Bool == true)

        let decoded = try decoder.decode(ExportFrameProcessing.self, from: data)
        #expect(decoded == configured)

        // Omitted optional keys decode cleanly to defaults.
        let minimalJSON = Data(#"{"frameRateMode":"optical-flow"}"#.utf8)
        let partial = try decoder.decode(ExportFrameProcessing.self, from: minimalJSON)
        #expect(partial.frameRateMode == .opticalFlow)
        #expect(partial.targetFrameRate == nil)
        #expect(partial.enhanceResolution == false)
        #expect(partial.quality == .balanced)
        #expect(!partial.isDefault)
    }

    @Test(.fastTest) func capabilitiesAndEstimateCodableRoundTripWithOmittedOptionals() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let probed = FrameProcessingCapabilities.probe()
        let probedData = try encoder.encode(probed)
        let decodedProbed = try decoder.decode(FrameProcessingCapabilities.self, from: probedData)
        #expect(decodedProbed == probed)

        // Non-SR capabilities omit optional modelId and assetStatus keys in JSON.
        let probedDict = try #require(try JSONSerialization.jsonObject(with: probedData) as? [String: Any])
        let frcDict = try #require(probedDict["frameRateConversion"] as? [String: Any])
        #expect(frcDict["modelId"] == nil)
        #expect(frcDict["assetStatus"] == nil)

        let omittedOptionals = Data(#"{"backend":"frame-blend","available":false,"minMacOS":"15.4"}"#.utf8)
        let decodedCap = try decoder.decode(FrameEffectCapability.self, from: omittedOptionals)
        #expect(decodedCap.backend == "frame-blend")
        #expect(decodedCap.available == false)
        #expect(decodedCap.minMacOS == "15.4")
        #expect(decodedCap.modelId == nil)
        #expect(decodedCap.assetStatus == nil)

        let estimate = FrameProcessingEstimate(
            estimatedSeconds: 12.5,
            speedMultiplier: 2.25,
            activeProcessors: ["motionBlur", "frameRateConversion"],
            backends: ["videotoolbox"],
            missingModels: []
        )
        let estimateData = try encoder.encode(estimate)
        #expect(try decoder.decode(FrameProcessingEstimate.self, from: estimateData) == estimate)
    }

    @Test(.fastTest) func probeConsistencyMatchesRuntimeCapabilities() {
        let caps = FrameProcessingCapabilities.probe()
        let all: [(FrameEffectCapability, String, String)] = [
            (caps.frameRateConversion, "15.4", "frame-blend"),
            (caps.motionBlur, "15.4", "none"),
            (caps.opticalFlow, "15.4", "none"),
            (caps.superResolution, "26.0", "standard-scaling"),
            (caps.temporalDenoise, "26.0", "spatial-fallback"),
            (caps.lowLatencyFrameInterpolation, "26.0", "frame-blend"),
            (caps.lowLatencySuperResolution, "26.0", "standard-scaling"),
        ]

        for (capability, expectedMinOS, expectedFallback) in all {
            #expect(!capability.backend.isEmpty)
            #expect(capability.minMacOS == expectedMinOS)
            if capability.available {
                #expect(capability.backend == "videotoolbox")
            } else {
                #expect(capability.backend == expectedFallback)
            }
        }

        #expect(caps.superResolution.modelId == "apple-videotoolbox")
        let validStatuses: Set<String> = ["ready", "download-required", "downloading", "unsupported"]
        #expect(caps.superResolution.assetStatus.map { validStatuses.contains($0) } == true)
        if !caps.superResolution.available {
            #expect(caps.superResolution.assetStatus == "unsupported")
        }

        for nonSR in [
            caps.frameRateConversion,
            caps.motionBlur,
            caps.opticalFlow,
            caps.temporalDenoise,
            caps.lowLatencyFrameInterpolation,
            caps.lowLatencySuperResolution,
        ] {
            #expect(nonSR.modelId == nil)
            #expect(nonSR.assetStatus == nil)
        }

        if #available(macOS 15.4, *) {
            #expect(caps.frameRateConversion.available == VTFrameRateConversionConfiguration.isSupported)
            #expect(caps.motionBlur.available == VTMotionBlurConfiguration.isSupported)
            #expect(caps.opticalFlow.available == VTOpticalFlowConfiguration.isSupported)
        }
        if #available(macOS 26.0, *) {
            #expect(caps.superResolution.available == VTSuperResolutionScalerConfiguration.isSupported)
            #expect(caps.temporalDenoise.available == VTTemporalNoiseFilterConfiguration.isSupported)
            #expect(caps.lowLatencyFrameInterpolation.available == VTLowLatencyFrameInterpolationConfiguration.isSupported)
            #expect(caps.lowLatencySuperResolution.available == VTLowLatencySuperResolutionScalerConfiguration.isSupported)
        }
    }

    @Test(.fastTest) func estimatorReturnsNilWhenInactiveOrUnavailableNone() {
        let vtCaps = Self.makeAllVideoToolboxCapabilities()
        let noneEstimate = FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: vtCaps
        )
        #expect(noneEstimate == nil)

        let unavailableCaps = Self.makeUnavailableCapabilities()
        let unavailableMotionBlur = FrameProcessingEstimator.estimate(
            frameProcessing: nil,
            temporalDenoiseActive: false,
            motionBlurActive: true,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: unavailableCaps
        )
        #expect(unavailableMotionBlur == nil)
    }

    @Test(.fastTest) func estimatorMotionBlurAndSharedFlowAndQuality() throws {
        let vtCaps = Self.makeAllVideoToolboxCapabilities(srAssetStatus: "ready")

        let motionBlurOnly = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(),
            temporalDenoiseActive: false,
            motionBlurActive: true,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: vtCaps
        ))
        let baselineSeconds = (10.0 * 30.0) * ((1920.0 * 1080.0 / 1_000_000.0) * FrameProcessingEstimator.Calibration.baselineMsPerOutputMP) / 1000.0
        #expect(motionBlurOnly.activeProcessors == ["motionBlur"])
        #expect(motionBlurOnly.backends == ["videotoolbox"])
        #expect(motionBlurOnly.missingModels.isEmpty)
        #expect(motionBlurOnly.estimatedSeconds > baselineSeconds)
        #expect(motionBlurOnly.speedMultiplier > 1.0)

        // FRC inactive when target == source FPS.
        let sameFPS = FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(frameRateMode: .opticalFlow, targetFrameRate: .rate30),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 30,
            targetFPS: nil,
            capabilities: vtCaps
        )
        #expect(sameFPS == nil)

        // FRC uses frameProcessing.targetFrameRate when targetFPS is nil; highQuality > balanced.
        let balancedFRC = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(frameRateMode: .opticalFlow, targetFrameRate: .rate60, quality: .balanced),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 25,
            targetFPS: nil,
            capabilities: vtCaps
        ))
        let highQualityFRC = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(frameRateMode: .opticalFlow, targetFrameRate: .rate60, quality: .highQuality),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 25,
            targetFPS: nil,
            capabilities: vtCaps
        ))
        #expect(balancedFRC.activeProcessors == ["frameRateConversion"])
        #expect(highQualityFRC.estimatedSeconds > balancedFRC.estimatedSeconds)
        #expect(highQualityFRC.speedMultiplier > balancedFRC.speedMultiplier)

        // All 4 active: check ordering, deduped backend, and shared-flow discount.
        let allFour = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(frameRateMode: .opticalFlow, targetFrameRate: .rate60, enhanceResolution: true),
            temporalDenoiseActive: true,
            motionBlurActive: true,
            outputWidth: 3840,
            outputHeight: 2160,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 25,
            targetFPS: 60,
            capabilities: vtCaps
        ))
        #expect(allFour.activeProcessors == ["temporalDenoise", "motionBlur", "frameRateConversion", "superResolution"])
        #expect(allFour.backends == ["videotoolbox"])
        #expect(allFour.missingModels.isEmpty)

        // Shared-flow discount: MB + FRC together costs less than unshared sum of their FX deltas.
        let mbAt60 = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(),
            temporalDenoiseActive: false,
            motionBlurActive: true,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 25,
            targetFPS: 60,
            capabilities: vtCaps
        ))
        let mbAndFRC = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(frameRateMode: .opticalFlow),
            temporalDenoiseActive: false,
            motionBlurActive: true,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 25,
            targetFPS: 60,
            capabilities: vtCaps
        ))
        let unsharedMultiplier = mbAt60.speedMultiplier + balancedFRC.speedMultiplier - 1.0
        #expect(mbAndFRC.speedMultiplier < unsharedMultiplier)
    }

    @Test(.fastTest) func estimatorSuperResolutionMissingModelsAndFallbacks() throws {
        let downloadRequiredCaps = Self.makeAllVideoToolboxCapabilities(srAssetStatus: "download-required")
        let srMissing = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(enhanceResolution: true),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 3840,
            outputHeight: 2160,
            cropWidth: 1280,
            cropHeight: 720,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: downloadRequiredCaps
        ))
        #expect(srMissing.activeProcessors == ["superResolution"])
        #expect(srMissing.backends == ["videotoolbox"])
        #expect(srMissing.missingModels == ["apple-videotoolbox"])

        // Unavailable SR falls back to standard-scaling with no missing models and 0 fx overhead.
        let unavailableCaps = Self.makeUnavailableCapabilities()
        let srFallback = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(enhanceResolution: true),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 3840,
            outputHeight: 2160,
            cropWidth: 1280,
            cropHeight: 720,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: unavailableCaps
        ))
        #expect(srFallback.activeProcessors == ["superResolution"])
        #expect(srFallback.backends == ["standard-scaling"])
        #expect(srFallback.missingModels.isEmpty)
        #expect(srFallback.speedMultiplier == 1.0)

        // Not upscaling -> SR inactive -> nil.
        let noUpscale = FrameProcessingEstimator.estimate(
            frameProcessing: ExportFrameProcessing(enhanceResolution: true),
            temporalDenoiseActive: false,
            motionBlurActive: false,
            outputWidth: 1920,
            outputHeight: 1080,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: downloadRequiredCaps
        )
        #expect(noUpscale == nil)

        // Zero output baseline guard: multiplier stays 1, seconds computed from fx only.
        let zeroBaseline = try #require(FrameProcessingEstimator.estimate(
            frameProcessing: nil,
            temporalDenoiseActive: true,
            motionBlurActive: false,
            outputWidth: 0,
            outputHeight: 0,
            cropWidth: 1920,
            cropHeight: 1080,
            duration: 10,
            sourceFPS: 30,
            targetFPS: 30,
            capabilities: downloadRequiredCaps
        ))
        #expect(zeroBaseline.speedMultiplier == 1.0)
        #expect(zeroBaseline.estimatedSeconds > 0)
    }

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

    @Test(.fastTest) func pictureAdjustmentsFrameFXCodableNormalizationAndBounds() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let defaults = PictureAdjustments()
        #expect(defaults.temporalNoiseReduction == false)
        #expect(defaults.motionBlur == 0.0)
        #expect(defaults.isIdentity)
        #expect(defaults.isValid)
        #expect(defaults.hasValidBounds)

        let defaultData = try encoder.encode(defaults)
        let defaultJSON = try #require(try JSONSerialization.jsonObject(with: defaultData) as? [String: Any])
        #expect(defaultJSON["motionBlur"] == nil)
        #expect(defaultJSON["temporalNoiseReduction"] == nil)

        // Legacy JSON omits both keys and decodes to defaults.
        let legacy = try decoder.decode(PictureAdjustments.self, from: Data(#"{"exposure":1.0}"#.utf8))
        #expect(legacy.exposure == 1.0)
        #expect(legacy.temporalNoiseReduction == false)
        #expect(legacy.motionBlur == 0.0)

        // Round-trip when both are set.
        var active = PictureAdjustments()
        active.temporalNoiseReduction = true
        active.motionBlur = 0.5
        #expect(!active.isIdentity)
        #expect(active.isValid)
        #expect(active.hasValidBounds)
        #expect(!active.hasDetailAdjustments())

        let activeData = try encoder.encode(active)
        let activeJSON = try #require(try JSONSerialization.jsonObject(with: activeData) as? [String: Any])
        #expect(activeJSON["temporalNoiseReduction"] as? Bool == true)
        #expect(activeJSON["motionBlur"] as? Double == 0.5)
        let decodedActive = try decoder.decode(PictureAdjustments.self, from: activeData)
        #expect(decodedActive == active)

        // resetDetail must leave Motion / Temporal Denoise untouched.
        active.sharpness = 0.3
        active.resetDetail()
        #expect(active.sharpness == 0)
        #expect(active.temporalNoiseReduction == true)
        #expect(active.motionBlur == 0.5)

        // Identity reacts to each field independently.
        var motionOnly = PictureAdjustments()
        motionOnly.motionBlur = 0.5
        #expect(!motionOnly.isIdentity)

        var temporalOnly = PictureAdjustments()
        temporalOnly.temporalNoiseReduction = true
        #expect(!temporalOnly.isIdentity)

        // Normalization clamping (and decoded clamping).
        var high = PictureAdjustments()
        high.motionBlur = 2.0
        #expect(high.normalized().motionBlur == 1.0)

        var negative = PictureAdjustments()
        negative.motionBlur = -1.0
        #expect(negative.normalized().motionBlur == 0.0)

        var nanValue = PictureAdjustments()
        nanValue.motionBlur = .nan
        #expect(!nanValue.isValid)
        #expect(!nanValue.hasValidBounds)
        #expect(nanValue.normalized().motionBlur == 0.0)

        let decodedHigh = try decoder.decode(PictureAdjustments.self, from: Data(#"{"motionBlur":2.0}"#.utf8))
        #expect(decodedHigh.motionBlur == 1.0)
        let decodedLow = try decoder.decode(PictureAdjustments.self, from: Data(#"{"motionBlur":-1.0}"#.utf8))
        #expect(decodedLow.motionBlur == 0.0)

        // Bounds checks.
        var outOfBounds = PictureAdjustments()
        outOfBounds.motionBlur = 1.5
        #expect(outOfBounds.isValid)
        #expect(!outOfBounds.hasValidBounds)

        var inBounds = PictureAdjustments()
        inBounds.motionBlur = 0.5
        #expect(inBounds.hasValidBounds)
    }

    @Test(.fastTest) func adjustPictureNoOpsForMotionBlurAndSkipsSpatialDenoise() {
        let engine = GradeEngine()
        let width = 64
        let height = 36
        // Patterned 64x36 image so spatial noise reduction actually changes pixels when enabled.
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let checker: UInt8 = ((x + y) % 2 == 0) ? 200 : 120
                raw[offset] = checker
                raw[offset + 1] = UInt8((x * 3 + y * 5) % 256)
                raw[offset + 2] = 255 - checker
                raw[offset + 3] = 255
            }
        }
        let source = CIImage(
            bitmapData: Data(raw),
            bytesPerRow: width * 4,
            size: CGSize(width: width, height: height),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )

        let defaultBytes = Self.renderRGBA(
            engine.adjustPicture(source, with: PictureAdjustments()),
            engine: engine
        )

        var motionBlurOnly = PictureAdjustments()
        motionBlurOnly.motionBlur = 0.5
        let motionBlurBytes = Self.renderRGBA(
            engine.adjustPicture(source, with: motionBlurOnly),
            engine: engine
        )
        #expect(motionBlurBytes == defaultBytes)

        var denoise = PictureAdjustments()
        denoise.noiseReduction = 0.5
        let skippedDenoiseBytes = Self.renderRGBA(
            engine.adjustPicture(source, with: denoise, skipSpatialNoiseReduction: true),
            engine: engine
        )
        #expect(skippedDenoiseBytes == defaultBytes)

        let appliedDenoiseBytes = Self.renderRGBA(
            engine.adjustPicture(source, with: denoise, skipSpatialNoiseReduction: false),
            engine: engine
        )
        #expect(appliedDenoiseBytes != defaultBytes)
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
        // Stage 1 leaves outputRate / regridsFrameRate unchanged.
        #expect(plan.frameRate == .ntsc29_97)
        #expect(!plan.regridsFrameRate)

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

    @Test(.tags(.media), .mediaTest) func productionExportPlanOnLavenderSampleReportsFrameProcessing() async throws {
        let sampleURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Samples/Extra/Lavender-Rec709.mp4")
        let destination = FileManager.default.temporaryDirectory
            .appending(path: "frame-fx-plan-\(UUID().uuidString).mp4")

        let plan = try await ProductionExport.plan(
            source: sampleURL,
            grade: Grade(),
            destination: destination,
            preset: "youtube-4k",
            aspect: "keep",
            settings: [
                "frameRateMode": "optical-flow",
                "targetFps": "60",
                "enhanceResolution": "true",
                "frameProcessingQuality": "high",
            ]
        )
        #expect(plan.frameProcessing == ExportFrameProcessing(
            frameRateMode: .opticalFlow,
            targetFrameRate: .rate60,
            enhanceResolution: true,
            quality: .highQuality
        ))
        let estimate = try #require(plan.frameProcessingEstimate)
        #expect(estimate.activeProcessors.contains("frameRateConversion"))
        #expect(estimate.activeProcessors.contains("superResolution"))

        let encoded = try JSONEncoder().encode(plan)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let fp = try #require(json["frameProcessing"] as? [String: Any])
        #expect(fp["frameRateMode"] as? String == "optical-flow")

        let plainPlan = try await ProductionExport.plan(
            source: sampleURL,
            grade: Grade(),
            destination: destination,
            preset: "youtube-4k",
            aspect: "keep",
            settings: [:]
        )
        #expect(plainPlan.frameProcessing == nil)
        #expect(plainPlan.frameProcessingEstimate == nil)
        let plainEncoded = try JSONEncoder().encode(plainPlan)
        let plainJSON = try #require(try JSONSerialization.jsonObject(with: plainEncoded) as? [String: Any])
        #expect(plainJSON["frameProcessing"] == nil)

        // Picture-level temporal denoise / motion blur propagate through PlanInputs into ProductionExport.plan.
        var fxGrade = Grade()
        fxGrade.picture.temporalNoiseReduction = true
        fxGrade.picture.noiseReduction = 0.4
        fxGrade.picture.motionBlur = 0.5
        let pictureFXPlan = try await ProductionExport.plan(
            source: sampleURL,
            grade: fxGrade,
            destination: destination,
            preset: "youtube-4k",
            aspect: "keep",
            settings: [:]
        )
        #expect(pictureFXPlan.frameProcessing == nil)
        let pictureFXEstimate = try #require(pictureFXPlan.frameProcessingEstimate)
        #expect(pictureFXEstimate.activeProcessors.contains("temporalDenoise"))
        if FrameProcessingCapabilities.probe().motionBlur.available {
            #expect(pictureFXEstimate.activeProcessors.contains("motionBlur"))
        }
    }
}
