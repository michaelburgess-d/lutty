import Foundation
import VideoToolbox

/// Controls how export converts video from its source frame rate to a different target frame rate.
public enum FrameRateConversionMode: String, Codable, Equatable, Sendable {
    case cadence = "cadence"
    case opticalFlow = "optical-flow"
}

/// Quality/speed tradeoff for VideoToolbox optical-flow frame processing.
public enum FrameProcessingQuality: String, Codable, Equatable, Sendable {
    case balanced = "balanced"
    case highQuality = "high"
}

/// Export-time video frame processing settings (frame rate conversion and resolution enhancement).
public struct ExportFrameProcessing: Codable, Equatable, Sendable {
    public var frameRateMode: FrameRateConversionMode
    public var targetFrameRate: FrameRate?
    public var enhanceResolution: Bool
    public var quality: FrameProcessingQuality

    public init(
        frameRateMode: FrameRateConversionMode = .cadence,
        targetFrameRate: FrameRate? = nil,
        enhanceResolution: Bool = false,
        quality: FrameProcessingQuality = .balanced
    ) {
        self.frameRateMode = frameRateMode
        self.targetFrameRate = targetFrameRate
        self.enhanceResolution = enhanceResolution
        self.quality = quality
    }

    private enum CodingKeys: String, CodingKey {
        case frameRateMode
        case targetFrameRate
        case enhanceResolution
        case quality
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.frameRateMode = try container.decodeIfPresent(FrameRateConversionMode.self, forKey: .frameRateMode) ?? .cadence
        self.targetFrameRate = try container.decodeIfPresent(FrameRate.self, forKey: .targetFrameRate)
        self.enhanceResolution = try container.decodeIfPresent(Bool.self, forKey: .enhanceResolution) ?? false
        self.quality = try container.decodeIfPresent(FrameProcessingQuality.self, forKey: .quality) ?? .balanced
    }

    /// True when no export-time frame conversion or resolution enhancement is requested (quality is ignored).
    public var isDefault: Bool {
        frameRateMode == .cadence && targetFrameRate == nil && !enhanceResolution
    }
}

/// Pre-export render-time and backend estimate for active frame processing stages.
public struct FrameProcessingEstimate: Codable, Equatable, Sendable {
    public let estimatedSeconds: Double
    public let speedMultiplier: Double
    public let activeProcessors: [String]
    public let backends: [String]
    public let missingModels: [String]

    public init(
        estimatedSeconds: Double,
        speedMultiplier: Double,
        activeProcessors: [String],
        backends: [String],
        missingModels: [String]
    ) {
        self.estimatedSeconds = estimatedSeconds
        self.speedMultiplier = speedMultiplier
        self.activeProcessors = activeProcessors
        self.backends = backends
        self.missingModels = missingModels
    }
}

/// Resolved runtime capability for a single VideoToolbox frame-processing effect.
public struct FrameEffectCapability: Codable, Equatable, Sendable {
    public let backend: String
    public let available: Bool
    public let minMacOS: String
    public let modelId: String?
    public let assetStatus: String?

    public init(
        backend: String,
        available: Bool,
        minMacOS: String,
        modelId: String? = nil,
        assetStatus: String? = nil
    ) {
        self.backend = backend
        self.available = available
        self.minMacOS = minMacOS
        self.modelId = modelId
        self.assetStatus = assetStatus
    }
}

/// Runtime hardware and OS capability snapshot for all `VTFrameProcessor` effects.
public struct FrameProcessingCapabilities: Codable, Equatable, Sendable {
    public static let appleSuperResolutionModelID = "apple-videotoolbox"

    public let frameRateConversion: FrameEffectCapability
    public let motionBlur: FrameEffectCapability
    public let opticalFlow: FrameEffectCapability
    public let superResolution: FrameEffectCapability
    public let temporalDenoise: FrameEffectCapability
    public let lowLatencyFrameInterpolation: FrameEffectCapability
    public let lowLatencySuperResolution: FrameEffectCapability

    public init(
        frameRateConversion: FrameEffectCapability,
        motionBlur: FrameEffectCapability,
        opticalFlow: FrameEffectCapability,
        superResolution: FrameEffectCapability,
        temporalDenoise: FrameEffectCapability,
        lowLatencyFrameInterpolation: FrameEffectCapability,
        lowLatencySuperResolution: FrameEffectCapability
    ) {
        self.frameRateConversion = frameRateConversion
        self.motionBlur = motionBlur
        self.opticalFlow = opticalFlow
        self.superResolution = superResolution
        self.temporalDenoise = temporalDenoise
        self.lowLatencyFrameInterpolation = lowLatencyFrameInterpolation
        self.lowLatencySuperResolution = lowLatencySuperResolution
    }

    /// Synchronously probes current macOS/hardware support without starting sessions or downloading assets.
    public static func probe() -> FrameProcessingCapabilities {
        let frcAvailable: Bool
        let motionBlurAvailable: Bool
        let opticalFlowAvailable: Bool
        if #available(macOS 15.4, *) {
            frcAvailable = VTFrameRateConversionConfiguration.isSupported
            motionBlurAvailable = VTMotionBlurConfiguration.isSupported
            opticalFlowAvailable = VTOpticalFlowConfiguration.isSupported
        } else {
            frcAvailable = false
            motionBlurAvailable = false
            opticalFlowAvailable = false
        }

        let superResolutionCapability: FrameEffectCapability
        let temporalDenoiseAvailable: Bool
        let lowLatencyFRCAvailable: Bool
        let lowLatencySRAvailable: Bool
        if #available(macOS 26.0, *) {
            if VTSuperResolutionScalerConfiguration.isSupported {
                let scaleFactor = VTSuperResolutionScalerConfiguration.supportedScaleFactors.first ?? 4
                let config = VTSuperResolutionScalerConfiguration(
                    frameWidth: 960,
                    frameHeight: 540,
                    scaleFactor: scaleFactor,
                    inputType: .video,
                    usePrecomputedFlow: false,
                    qualityPrioritization: .normal,
                    revision: VTSuperResolutionScalerConfiguration.defaultRevision
                )
                if let config {
                    let assetStatus: String
                    switch config.configurationModelStatus {
                    case .ready:
                        assetStatus = "ready"
                    case .downloadRequired:
                        assetStatus = "download-required"
                    case .downloading:
                        assetStatus = "downloading"
                    @unknown default:
                        assetStatus = "unsupported"
                    }
                    superResolutionCapability = FrameEffectCapability(
                        backend: "videotoolbox",
                        available: true,
                        minMacOS: "26.0",
                        modelId: appleSuperResolutionModelID,
                        assetStatus: assetStatus
                    )
                } else {
                    // Supported in principle, but no usable configuration could be built:
                    // report the resolved fallback so `available` always means "VT will run".
                    superResolutionCapability = FrameEffectCapability(
                        backend: "standard-scaling",
                        available: false,
                        minMacOS: "26.0",
                        modelId: appleSuperResolutionModelID,
                        assetStatus: "unsupported"
                    )
                }
            } else {
                superResolutionCapability = FrameEffectCapability(
                    backend: "standard-scaling",
                    available: false,
                    minMacOS: "26.0",
                    modelId: appleSuperResolutionModelID,
                    assetStatus: "unsupported"
                )
            }
            temporalDenoiseAvailable = VTTemporalNoiseFilterConfiguration.isSupported
            lowLatencyFRCAvailable = VTLowLatencyFrameInterpolationConfiguration.isSupported
            lowLatencySRAvailable = VTLowLatencySuperResolutionScalerConfiguration.isSupported
        } else {
            superResolutionCapability = FrameEffectCapability(
                backend: "standard-scaling",
                available: false,
                minMacOS: "26.0",
                modelId: appleSuperResolutionModelID,
                assetStatus: "unsupported"
            )
            temporalDenoiseAvailable = false
            lowLatencyFRCAvailable = false
            lowLatencySRAvailable = false
        }

        return FrameProcessingCapabilities(
            frameRateConversion: FrameEffectCapability(
                backend: frcAvailable ? "videotoolbox" : "frame-blend",
                available: frcAvailable,
                minMacOS: "15.4"
            ),
            motionBlur: FrameEffectCapability(
                backend: motionBlurAvailable ? "videotoolbox" : "none",
                available: motionBlurAvailable,
                minMacOS: "15.4"
            ),
            opticalFlow: FrameEffectCapability(
                backend: opticalFlowAvailable ? "videotoolbox" : "none",
                available: opticalFlowAvailable,
                minMacOS: "15.4"
            ),
            superResolution: superResolutionCapability,
            temporalDenoise: FrameEffectCapability(
                backend: temporalDenoiseAvailable ? "videotoolbox" : "spatial-fallback",
                available: temporalDenoiseAvailable,
                minMacOS: "26.0"
            ),
            lowLatencyFrameInterpolation: FrameEffectCapability(
                backend: lowLatencyFRCAvailable ? "videotoolbox" : "frame-blend",
                available: lowLatencyFRCAvailable,
                minMacOS: "26.0"
            ),
            lowLatencySuperResolution: FrameEffectCapability(
                backend: lowLatencySRAvailable ? "videotoolbox" : "standard-scaling",
                available: lowLatencySRAvailable,
                minMacOS: "26.0"
            )
        )
    }
}

/// Deterministic render-time estimator for active video frame-processing stages.
public enum FrameProcessingEstimator {
    /// PROVISIONAL calibration constants pending Stage 4 per-device calibration.
    /// Steady-state milliseconds per megapixel measured on an M4 Pro (2026-12-06 probe):
    /// FRC/motion blur/temporal noise charge input (crop) megapixels at 1080p;
    /// super resolution charges OUTPUT megapixels (single 960x540 -4x-> 3840x2160 sample, ~186 ms).
    public enum Calibration {
        public static let frameRateConversionMsPerMP: Double = 9.8
        public static let motionBlurMsPerMP: Double = 10.9
        public static let temporalNoiseMsPerMP: Double = 6.0
        /// Per output megapixel; single-sample measurement, video-mode cost still unprofiled.
        public static let superResolutionMsPerOutputMP: Double = 22.0
        /// Baseline grade + encode cost in ms per output megapixel per frame.
        public static let baselineMsPerOutputMP: Double = 6.0
        /// Cost multiplier applied to optical-flow FRC and motion blur in `.highQuality` mode.
        public static let highQualityMultiplier: Double = 1.6
        /// Fraction subtracted from the cheaper of motion blur and FRC when both share VideoToolbox optical flow.
        public static let sharedFlowDiscount: Double = 0.35
    }

    public static func estimate(
        frameProcessing: ExportFrameProcessing?,
        temporalDenoiseActive: Bool,
        motionBlurActive: Bool,
        outputWidth: Int,
        outputHeight: Int,
        cropWidth: Double,
        cropHeight: Double,
        duration: Double?,
        sourceFPS: Double?,
        targetFPS: Double?,
        capabilities: FrameProcessingCapabilities
    ) -> FrameProcessingEstimate? {
        let safeCropWidth = cropWidth.isFinite ? max(0.0, cropWidth) : 0.0
        let safeCropHeight = cropHeight.isFinite ? max(0.0, cropHeight) : 0.0
        let cropMP = (safeCropWidth * safeCropHeight) / 1_000_000.0
        let outputMP = (Double(max(0, outputWidth)) * Double(max(0, outputHeight))) / 1_000_000.0

        let qualityMultiplier = frameProcessing?.quality == .highQuality
            ? Calibration.highQualityMultiplier
            : 1.0

        let resolvedTargetFPS = targetFPS ?? frameProcessing?.targetFrameRate?.value
        let frcRequested: Bool
        if frameProcessing?.frameRateMode == .opticalFlow,
           let src = sourceFPS, src.isFinite, src > 0,
           let tgt = resolvedTargetFPS, tgt.isFinite, tgt > 0 {
            frcRequested = abs(tgt - src) > 0.01
        } else {
            frcRequested = false
        }

        let srRequested = frameProcessing?.enhanceResolution == true
            && (outputWidth > Int(safeCropWidth.rounded()) || outputHeight > Int(safeCropHeight.rounded()))

        var activeProcessors: [String] = []
        var backends: [String] = []
        func recordBackend(_ backend: String) {
            if !backends.contains(backend) {
                backends.append(backend)
            }
        }

        var temporalDenoiseCost = 0.0
        if temporalDenoiseActive && capabilities.temporalDenoise.backend != "none" {
            let backend = capabilities.temporalDenoise.backend
            activeProcessors.append("temporalDenoise")
            recordBackend(backend)
            if backend == "videotoolbox" {
                temporalDenoiseCost = cropMP * Calibration.temporalNoiseMsPerMP
            }
        }

        var motionBlurCost = 0.0
        var motionBlurUsesVT = false
        if motionBlurActive && capabilities.motionBlur.backend != "none" {
            let backend = capabilities.motionBlur.backend
            activeProcessors.append("motionBlur")
            recordBackend(backend)
            if backend == "videotoolbox" {
                motionBlurUsesVT = true
                motionBlurCost = cropMP * Calibration.motionBlurMsPerMP * qualityMultiplier
            }
        }

        var frcCost = 0.0
        var frcUsesVT = false
        if frcRequested && capabilities.frameRateConversion.backend != "none" {
            let backend = capabilities.frameRateConversion.backend
            activeProcessors.append("frameRateConversion")
            recordBackend(backend)
            if backend == "videotoolbox" {
                frcUsesVT = true
                frcCost = cropMP * Calibration.frameRateConversionMsPerMP * qualityMultiplier
            }
        }

        var srActive = false
        var srCost = 0.0
        if srRequested && capabilities.superResolution.backend != "none" {
            let backend = capabilities.superResolution.backend
            srActive = true
            activeProcessors.append("superResolution")
            recordBackend(backend)
            if backend == "videotoolbox" {
                srCost = outputMP * Calibration.superResolutionMsPerOutputMP
            }
        }

        guard !activeProcessors.isEmpty else { return nil }

        var fxMs = temporalDenoiseCost + motionBlurCost + frcCost + srCost
        if motionBlurUsesVT && frcUsesVT {
            fxMs -= min(motionBlurCost, frcCost) * Calibration.sharedFlowDiscount
        }

        let baselineMs = outputMP * Calibration.baselineMsPerOutputMP
        let safeDuration = duration.flatMap { $0.isFinite ? max(0.0, $0) : nil } ?? 0.0
        let rawFPS = resolvedTargetFPS ?? sourceFPS ?? 30.0
        let safeFPS = (rawFPS.isFinite && rawFPS > 0) ? rawFPS : 30.0
        let frames = safeDuration * safeFPS

        let estimatedSeconds: Double
        let speedMultiplier: Double
        if baselineMs > 0 {
            estimatedSeconds = frames * (baselineMs + fxMs) / 1000.0
            speedMultiplier = (baselineMs + fxMs) / baselineMs
        } else {
            estimatedSeconds = frames * fxMs / 1000.0
            speedMultiplier = 1.0
        }

        let missingModels: [String]
        if srActive
            && capabilities.superResolution.available
            && capabilities.superResolution.assetStatus != "ready" {
            missingModels = [FrameProcessingCapabilities.appleSuperResolutionModelID]
        } else {
            missingModels = []
        }

        return FrameProcessingEstimate(
            estimatedSeconds: estimatedSeconds,
            speedMultiplier: speedMultiplier,
            activeProcessors: activeProcessors,
            backends: backends,
            missingModels: missingModels
        )
    }
}
