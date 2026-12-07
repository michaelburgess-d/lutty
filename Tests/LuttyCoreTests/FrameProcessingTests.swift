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
}
