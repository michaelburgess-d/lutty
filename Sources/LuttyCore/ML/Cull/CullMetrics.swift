import CoreGraphics
import Foundation

/// Technical and content issues detected during batch culling (Plan 51).
public enum CullIssue: String, CaseIterable, Codable, Hashable, Sendable {
    case blurry
    case eyesClosed
    case overexposed
    case underexposed
    case utility
}

/// Burst / near-duplicate clustering sensitivity and Vision feature-print distance thresholds.
public enum CullSensitivity: String, CaseIterable, Codable, Hashable, Sendable {
    case tight
    case normal
    case loose

    /// Maximum Vision Revision 2 feature-print distance for two frames to link into a burst.
    public var distanceThreshold: Float {
        switch self {
        case .tight: 0.32
        case .normal: 0.45
        case .loose: 0.60
        }
    }

    /// Maximum allowed visual distance between any two members of a single burst cluster (prevents chaining).
    public var maxClusterDiameter: Float {
        distanceThreshold * 1.25
    }
}

/// Per-face quality and eye-blink measurements in Vision normalized coordinates (origin bottom-left).
public struct CullFace: Codable, Equatable, Sendable {
    public let boundingBox: CGRect
    public let captureQuality: Float?
    public let leftEyeEAR: Float?
    public let rightEyeEAR: Float?
    public let eyesClosed: Bool
    public let yawDegrees: Float?
    public let pitchDegrees: Float?
    public let cornerLift: Float?

    public init(
        boundingBox: CGRect,
        captureQuality: Float? = nil,
        leftEyeEAR: Float? = nil,
        rightEyeEAR: Float? = nil,
        eyesClosed: Bool = false,
        yawDegrees: Float? = nil,
        pitchDegrees: Float? = nil, cornerLift: Float? = nil
    ) {
        self.boundingBox = boundingBox
        self.captureQuality = captureQuality
        self.leftEyeEAR = leftEyeEAR
        self.rightEyeEAR = rightEyeEAR
        self.eyesClosed = eyesClosed
        self.yawDegrees = yawDegrees
        self.pitchDegrees = pitchDegrees
        self.cornerLift = cornerLift
    }

    private enum CodingKeys: String, CodingKey {
        case boundingBox, captureQuality, leftEyeEAR, rightEyeEAR, eyesClosed, yawDegrees, pitchDegrees, cornerLift
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        boundingBox = try container.decode(CGRect.self, forKey: .boundingBox)
        captureQuality = try container.decodeIfPresent(Float.self, forKey: .captureQuality)
        leftEyeEAR = try container.decodeIfPresent(Float.self, forKey: .leftEyeEAR)
        rightEyeEAR = try container.decodeIfPresent(Float.self, forKey: .rightEyeEAR)
        eyesClosed = try container.decode(Bool.self, forKey: .eyesClosed)
        yawDegrees = try container.decodeIfPresent(Float.self, forKey: .yawDegrees)
        cornerLift = try container.decodeIfPresent(Float.self, forKey: .cornerLift)
        pitchDegrees = try container.decodeIfPresent(Float.self, forKey: .pitchDegrees)
    }

    /// Normalized face area in `[0, 1]`.
    public var area: CGFloat {
        max(0, boundingBox.width) * max(0, boundingBox.height)
    }

    /// True when the face is large enough and has finite frontal yaw and pitch angles for blink evaluation.
    public var isProminentFrontal: Bool {
        guard boundingBox.height >= CullScoring.minFaceHeightForBlink,
              let yaw = yawDegrees, yaw.isFinite, abs(yaw) <= CullScoring.maxYawDegreesForBlink,
              let pitch = pitchDegrees, pitch.isFinite, abs(pitch) <= CullScoring.maxPitchDegreesForBlink else {
            return false
        }
        return true
    }
}

/// Cached, per-asset quality and feature-print analysis produced by `CullAnalyzer`.
public struct CullAnalysis: Codable, Equatable, Sendable {
    public static let currentVersion = 5

    public let version: Int
    /// Neural aesthetics score in `[-1, 1]` on macOS 15+, or `nil` on macOS 14 / fallback.
    public let aestheticsScore: Float?
    /// True when Vision (macOS 15+) or the technical fallback heuristic classifies the image as a utility shot.
    public let isUtility: Bool?
    /// Normalized sharpness score in `[0, 1]`: 70% focus area or face and 30% frame, or the frame alone when neither is known.
    public let sharpnessScore: Float
    /// Normalized sharpness score in `[0, 1]` for the primary face eye ROIs (or upper-face fallback) when faces are present.
    public let faceSharpnessScore: Float?
    public let isBlurry: Bool
    /// Fraction of pixels with clipped highlights (`max(anyChannelClipped, achromaticClipped)`).
    public let clippedHighlights: Float
    /// Fraction of pixels with all RGB channels crushed (`max(R, G, B) <= 3`).
    public let crushedShadows: Float
    /// Mean display-referred luminance in `[0, 1]`.
    public let meanLuminance: Float
    public let isOverexposed: Bool
    public let isUnderexposed: Bool
    public let faces: [CullFace]
    /// Composite cull score in `[0, 1]` (UI displays `0.0–10.0`).
    public let compositeScore: Float
    /// Raw Float32 feature-print payload (`"LFP1"`) or legacy archived `VNFeaturePrintObservation` (Revision 2) for burst clustering.
    public let featurePrintData: Data?
    /// Capture timestamp from embedded EXIF or QuickTime metadata, or `nil` when absent (no filesystem `mtime` fallback).
    public let captureDate: Date?
    /// True when decoding or analysis failed for this item so batch runs never stall.
    public let analysisFailed: Bool
    /// Optional diagnostic explanation when `analysisFailed` is true.
    public let failureReason: String?
    /// Fraction of pixels where any RGB channel is clipped (`max(R, G, B) >= 253`).
    public let anyChannelClippedHighlights: Float?
    /// Fraction of pixels where all RGB channels are clipped (`min(R, G, B) >= 252`).
    public let achromaticClippedHighlights: Float?
    /// Median display-referred luminance in `[0, 1]` inside the primary face ROI when a prominent face is detected.
    public let faceMedianLuminance: Float?
    /// Fraction of pixels with `max(R, G, B) >= 253` inside the primary face ROI when a prominent face is detected.
    public let faceClippedHighlights: Float?
    /// Where the camera focused, in Vision's coordinates, when the file says so.
    public let focusRegion: CGRect?
    /// Sharpness in `[0, 1]` of that area, when it was used for `sharpnessScore`.
    public let focusSharpnessScore: Float?

    public init(
        version: Int = CullAnalysis.currentVersion,
        aestheticsScore: Float? = nil,
        isUtility: Bool? = nil,
        sharpnessScore: Float,
        faceSharpnessScore: Float? = nil,
        isBlurry: Bool,
        clippedHighlights: Float,
        crushedShadows: Float,
        meanLuminance: Float,
        isOverexposed: Bool,
        isUnderexposed: Bool,
        faces: [CullFace] = [],
        compositeScore: Float,
        featurePrintData: Data? = nil,
        captureDate: Date? = nil,
        analysisFailed: Bool = false,
        failureReason: String? = nil,
        anyChannelClippedHighlights: Float? = nil,
        achromaticClippedHighlights: Float? = nil,
        faceMedianLuminance: Float? = nil,
        faceClippedHighlights: Float? = nil,
        focusRegion: CGRect? = nil,
        focusSharpnessScore: Float? = nil
    ) {
        self.version = version
        self.aestheticsScore = aestheticsScore
        self.isUtility = isUtility
        self.sharpnessScore = sharpnessScore
        self.faceSharpnessScore = faceSharpnessScore
        self.isBlurry = isBlurry
        self.clippedHighlights = clippedHighlights
        self.crushedShadows = crushedShadows
        self.meanLuminance = meanLuminance
        self.isOverexposed = isOverexposed
        self.isUnderexposed = isUnderexposed
        self.faces = faces
        self.compositeScore = compositeScore
        self.featurePrintData = featurePrintData
        self.captureDate = captureDate
        self.analysisFailed = analysisFailed
        self.failureReason = failureReason
        self.anyChannelClippedHighlights = anyChannelClippedHighlights
        self.achromaticClippedHighlights = achromaticClippedHighlights
        self.faceMedianLuminance = faceMedianLuminance
        self.faceClippedHighlights = faceClippedHighlights
        self.focusRegion = focusRegion
        self.focusSharpnessScore = focusSharpnessScore
    }

    public static func failed(captureDate: Date? = nil, reason: String? = nil) -> CullAnalysis {
        CullAnalysis(
            version: currentVersion,
            aestheticsScore: nil,
            isUtility: nil,
            sharpnessScore: 0,
            faceSharpnessScore: nil,
            isBlurry: false,
            clippedHighlights: 0,
            crushedShadows: 0,
            meanLuminance: 0,
            isOverexposed: false,
            isUnderexposed: false,
            faces: [],
            compositeScore: 0,
            featurePrintData: nil,
            captureDate: captureDate,
            analysisFailed: true,
            failureReason: reason
        )
    }

    /// True if any primary prominent frontal face has eyes closed.
    public var eyesClosed: Bool {
        CullScoring.primaryFaces(in: faces).contains { $0.isProminentFrontal && $0.eyesClosed }
    }

    /// Active issues in canonical display order.
    public var issues: [CullIssue] {
        guard !analysisFailed else { return [] }
        var result: [CullIssue] = []
        if isBlurry { result.append(.blurry) }
        if eyesClosed { result.append(.eyesClosed) }
        if isOverexposed { result.append(.overexposed) }
        if isUnderexposed { result.append(.underexposed) }
        if isUtility == true { result.append(.utility) }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case version, aestheticsScore, isUtility, sharpnessScore, faceSharpnessScore, isBlurry
        case clippedHighlights, crushedShadows, meanLuminance, isOverexposed, isUnderexposed
        case faces, compositeScore, featurePrintData, captureDate, analysisFailed, failureReason
        case anyChannelClippedHighlights, achromaticClippedHighlights, faceMedianLuminance, faceClippedHighlights
        case focusRegion, focusSharpnessScore
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        aestheticsScore = try container.decodeIfPresent(Float.self, forKey: .aestheticsScore)
        isUtility = try container.decodeIfPresent(Bool.self, forKey: .isUtility)
        sharpnessScore = try container.decode(Float.self, forKey: .sharpnessScore)
        faceSharpnessScore = try container.decodeIfPresent(Float.self, forKey: .faceSharpnessScore)
        isBlurry = try container.decode(Bool.self, forKey: .isBlurry)
        clippedHighlights = try container.decode(Float.self, forKey: .clippedHighlights)
        crushedShadows = try container.decode(Float.self, forKey: .crushedShadows)
        meanLuminance = try container.decode(Float.self, forKey: .meanLuminance)
        isOverexposed = try container.decode(Bool.self, forKey: .isOverexposed)
        isUnderexposed = try container.decode(Bool.self, forKey: .isUnderexposed)
        faces = try container.decode([CullFace].self, forKey: .faces)
        compositeScore = try container.decode(Float.self, forKey: .compositeScore)
        featurePrintData = try container.decodeIfPresent(Data.self, forKey: .featurePrintData)
        captureDate = try container.decodeIfPresent(Date.self, forKey: .captureDate)
        analysisFailed = try container.decodeIfPresent(Bool.self, forKey: .analysisFailed) ?? false
        failureReason = try container.decodeIfPresent(String.self, forKey: .failureReason)
        anyChannelClippedHighlights = try container.decodeIfPresent(Float.self, forKey: .anyChannelClippedHighlights)
        achromaticClippedHighlights = try container.decodeIfPresent(Float.self, forKey: .achromaticClippedHighlights)
        faceMedianLuminance = try container.decodeIfPresent(Float.self, forKey: .faceMedianLuminance)
        faceClippedHighlights = try container.decodeIfPresent(Float.self, forKey: .faceClippedHighlights)
        focusRegion = try container.decodeIfPresent(CGRect.self, forKey: .focusRegion)
        focusSharpnessScore = try container.decodeIfPresent(Float.self, forKey: .focusSharpnessScore)
    }
}

/// Pure, deterministic scoring, threshold, and Eye Aspect Ratio helpers for batch culling.
public enum CullScoring {
    public static let blurThreshold: Float = 0.28
    public static let faceBlurThreshold: Float = 0.30
    public static let primaryFaceMinHeightForBlur: CGFloat = 0.08

    public static let overexposedClippedThreshold: Float = 0.12
    public static let overexposedMeanThreshold: Float = 0.88
    public static let underexposedCrushedThreshold: Float = 0.35
    public static let underexposedMeanThreshold: Float = 0.12

    public static let minFaceHeightForBlink: CGFloat = 0.08
    public static let maxYawDegreesForBlink: Float = 30.0
    public static let maxPitchDegreesForBlink: Float = 20.0
    public static let minLandmarkPrecision: Float = 0.40
    public static let singleEyeClosedEARThreshold: Float = 0.16
    public static let bothEyesClosedEARThreshold: Float = 0.19
    public static let eyesClosedFacePenalty: Float = 0.45
    public static let utilityScoreMultiplier: Float = 0.35
    public static let blurScoreMultiplier: Float = 0.45
    public static let exposureFailureScoreMultiplier: Float = 0.70

    /// Exact white-noise variance gain of the 3×3 Laplacian applied after 3×3 binomial smoothing (`104 / 256`).
    public static let smoothedLaplacianNoiseGain: Float = 104.0 / 256.0
    /// Exact white-noise variance gain of central-difference gradient squared applied after 3×3 binomial smoothing (`15 / 128`).
    public static let smoothedGradientNoiseGain: Float = 15.0 / 128.0
    /// Safety multiplier on subtracted noise variance in the smoothed Laplacian to absorb finite-sample variance.
    public static let smoothedLaplacianNoiseSafety: Float = 1.45
    /// Safety multiplier on subtracted noise variance in the smoothed gradient.
    public static let smoothedGradientNoiseSafety: Float = 1.35

    /// True on macOS 15+ where `VNCalculateImageAestheticsScoresRequest` is available.
    public static var isAestheticsAvailable: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    public static func clamp01(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    /// Legacy mapping from raw Laplacian standard deviation and Sobel gradient mean (0...255 luminance scale) into `[0, 1]`.
    /// Prefer `noiseCompensatedSharpness(...)` for noise- and contrast-normalized scoring.
    public static func sharpnessScore(laplacianStd: Float, sobelMean: Float) -> Float {
        let lap = max(0, laplacianStd.isFinite ? laplacianStd : 0)
        let sob = max(0, sobelMean.isFinite ? sobelMean : 0)
        // Weight second-derivative Laplacian energy higher because blur attenuates it as 1/sigma^2 vs 1/sigma.
        let energy = 0.75 * lap + 0.25 * sob
        guard energy > 1e-4 else { return 0 }
        // Logistic sigmoid of log(energy): E^k / (E^k + midpoint^k) with midpoint = 7.2, k = 2.0.
        let midpoint: Float = 7.2
        let e2 = energy * energy
        let m2 = midpoint * midpoint
        return clamp01(e2 / (e2 + m2))
    }

    /// Computes a noise- and contrast-normalized sharpness score in `[0, 1]` from binomial-smoothed Laplacian mean-square
    /// energy (`mean(L(B1)^2)`), binomial-smoothed central-difference gradient mean-square energy (`mean(|∇B1|^2)`),
    /// and Immerkaer noise standard deviation `noiseSigma` (all in 0...255 luminance units).
    ///
    /// For any Gaussian edge of blur `σ_eff` and arbitrary contrast `Δ`, `||∇²I||_2 / ||∇I||_2 = 1 / (√2 · σ_eff)`,
    /// making the ratio contrast-invariant while subtracting white-noise variance prevents high-ISO noise on blurred
    /// frames from inflating sharpness.
    public static func noiseCompensatedSharpness(
        smoothedLaplacianMeanSq: Float,
        smoothedGradientMeanSq: Float,
        noiseSigma: Float
    ) -> Float {
        let lapSq = max(0, smoothedLaplacianMeanSq.isFinite ? smoothedLaplacianMeanSq : 0)
        let gradSq = max(0, smoothedGradientMeanSq.isFinite ? smoothedGradientMeanSq : 0)
        let sigma = max(0, noiseSigma.isFinite ? noiseSigma : 0)
        let sigmaSq = sigma * sigma

        let cleanLapVar = max(0, lapSq - smoothedLaplacianNoiseSafety * smoothedLaplacianNoiseGain * sigmaSq)
        let cleanGradVar = max(0, gradSq - smoothedGradientNoiseSafety * smoothedGradientNoiseGain * sigmaSq)
        let cleanLapRMS = sqrt(cleanLapVar)
        let cleanGradRMS = sqrt(cleanGradVar)
        guard cleanLapRMS > 1e-4, cleanGradRMS > 1e-4 else { return 0 }

        // Contrast-normalized high-to-mid ratio with small denominator floor to avoid 1-LSB quantization spikes.
        let ratio = cleanLapRMS / (cleanGradRMS + 1.0)
        let midpoint: Float = 0.45
        let exponent: Float = 3.2
        let rPow = powf(ratio, exponent)
        let mPow = powf(midpoint, exponent)
        let ratioScore = rPow / (rPow + mPow)

        // Smooth contrast activity gate so near-flat bokeh/sky tiles fade to 0 while subtle real edges stay high.
        let g2 = cleanGradRMS * cleanGradRMS
        let contrastGate = g2 / (g2 + 2.5 * 2.5)
        return clamp01(ratioScore * contrastGate)
    }

    /// Evaluates blur status from frame/weighted sharpness and primary face sharpness.
    public static func isBlurry(
        sharpnessScore: Float,
        faceSharpnessScore: Float?,
        primaryFaceHeight: CGFloat?
    ) -> Bool {
        if sharpnessScore < blurThreshold { return true }
        if let faceHeight = primaryFaceHeight,
           faceHeight >= primaryFaceMinHeightForBlur,
           let faceSharpness = faceSharpnessScore,
           faceSharpness < faceBlurThreshold {
            return true
        }
        return false
    }

    /// Evaluates exposure quality and over/under-exposure flags from per-channel clipping, luminance histogram,
    /// and optional primary-face ROI exposure statistics.
    public static func evaluateExposure(
        clippedHighlights: Float,
        crushedShadows: Float,
        meanLuminance: Float,
        anyChannelClippedHighlights: Float? = nil,
        achromaticClippedHighlights: Float? = nil,
        primaryFaceHeight: CGFloat? = nil,
        faceMedianLuminance: Float? = nil,
        faceClippedHighlights: Float? = nil
    ) -> (exposureNorm: Float, isOverexposed: Bool, isUnderexposed: Bool) {
        let effectiveClipped = clamp01(max(
            clippedHighlights,
            max(anyChannelClippedHighlights ?? 0, achromaticClippedHighlights ?? 0)
        ))
        let crushed = clamp01(crushedShadows)
        let mean = clamp01(meanLuminance)

        // Subject-aware portrait exposure when a prominent face is detected and measured.
        if let faceHeight = primaryFaceHeight,
           faceHeight >= primaryFaceMinHeightForBlur,
           let rawFaceLuma = faceMedianLuminance,
           rawFaceLuma.isFinite {
            let faceLuma = clamp01(rawFaceLuma)
            let faceClip = clamp01(faceClippedHighlights ?? 0)
            let faceWellExposed = faceLuma >= 0.35 && faceLuma <= 0.76 && faceClip < 0.02

            if faceWellExposed {
                // Relax global high-key, low-key, and backlit-sky exposure flags when the primary face is well exposed.
                let faceMeanDev = max(0, abs(faceLuma - 0.55) - 0.16)
                let faceMeanPenalty = clamp01(faceMeanDev / 0.25)
                let faceClipPenalty = clamp01((faceClip - 0.005) / 0.04)
                let bgClipPenalty = 0.25 * clamp01((effectiveClipped - overexposedClippedThreshold) / 0.50)
                let bgCrushPenalty = 0.20 * clamp01((crushed - underexposedCrushedThreshold) / 0.60)
                let penalty = max(max(faceClipPenalty, faceMeanPenalty), max(bgClipPenalty, bgCrushPenalty))
                return (clamp01(1.0 - penalty), false, false)
            }

            let faceOverexposed = faceClip >= 0.02 || faceLuma > 0.84
            let faceUnderexposed = faceLuma < 0.20
            let isOverexposed = faceOverexposed
                || (faceLuma > 0.76 && (effectiveClipped > overexposedClippedThreshold || mean > overexposedMeanThreshold))
            let isUnderexposed = faceUnderexposed
                || (faceLuma < 0.35 && (crushed > underexposedCrushedThreshold || mean < underexposedMeanThreshold))

            let faceClipPenalty = clamp01((faceClip - 0.005) / 0.05)
            let faceMeanDev = max(0, abs(faceLuma - 0.55) - 0.16)
            let faceMeanPenalty = clamp01(faceMeanDev / 0.24)
            let globalClipPenalty = clamp01((effectiveClipped - 0.01) / 0.22)
            let globalCrushPenalty = clamp01((crushed - 0.05) / 0.60)
            let penalty = max(max(faceClipPenalty, faceMeanPenalty), max(0.6 * globalClipPenalty, 0.6 * globalCrushPenalty))
            return (clamp01(1.0 - penalty), isOverexposed, isUnderexposed)
        }

        let isOverexposed = effectiveClipped > overexposedClippedThreshold || mean > overexposedMeanThreshold
        let isUnderexposed = crushed > underexposedCrushedThreshold || mean < underexposedMeanThreshold

        let clippedPenalty = clamp01((effectiveClipped - 0.01) / 0.22)
        let crushedPenalty = clamp01((crushed - 0.05) / 0.60)
        let meanDeviation = max(0, abs(mean - 0.5) - 0.22)
        let meanPenalty = clamp01(meanDeviation / 0.28)

        let exposureNorm = clamp01(1.0 - max(clippedPenalty, max(crushedPenalty, meanPenalty)))
        return (exposureNorm, isOverexposed, isUnderexposed)
    }

    /// Lightweight macOS 14 fallback heuristic for synthetic text/document/UI screenshots when Vision aesthetics
    /// (`VNCalculateImageAestheticsScoresRequest`) is unavailable.
    public static func evaluateUtilityHeuristic(
        dominantBinFraction: Float,
        dominantBinLuminance: Float,
        strongEdgeFraction: Float,
        axisAlignedEdgeRatio: Float,
        hasFaces: Bool
    ) -> Bool {
        guard !hasFaces else { return false }
        guard dominantBinFraction.isFinite, dominantBinLuminance.isFinite,
              strongEdgeFraction.isFinite, axisAlignedEdgeRatio.isFinite else { return false }
        let isLightCanvas = dominantBinLuminance >= 0.88
        let isDarkCanvas = dominantBinLuminance <= 0.12
        guard isLightCanvas || isDarkCanvas else { return false }
        guard strongEdgeFraction >= 0.008 else { return false }
        if dominantBinFraction >= 0.65 && axisAlignedEdgeRatio >= 0.40 {
            return true
        }
        if dominantBinFraction >= 0.55 && axisAlignedEdgeRatio >= 0.55 {
            return true
        }
        return false
    }

    /// Computes Eye Aspect Ratio (EAR) for a closed eye contour polygon.
    ///
    /// For Vision's 6-point eye landmark (`p0` outer corner, `p1,p2` upper lid, `p3` inner corner, `p4,p5` lower lid):
    /// `EAR = (||p1 - p5|| + ||p2 - p4||) / (2 * ||p0 - p3||)`.
    /// Generalizes cleanly to any contour with `count >= 4` split at `half = count / 2`.
    public static func eyeAspectRatio(points: [CGPoint]) -> Float? {
        let count = points.count
        guard count >= 4 else { return nil }
        let half = count / 2
        let horizontal = hypot(points[half].x - points[0].x, points[half].y - points[0].y)
        guard horizontal.isFinite, horizontal > 1e-6 else { return nil }

        let pairCount = half - 1
        guard pairCount > 0 else { return nil }
        var verticalSum: CGFloat = 0
        for index in 1..<half {
            let opposite = count - index
            let upper = points[index]
            let lower = points[opposite]
            verticalSum += hypot(upper.x - lower.x, upper.y - lower.y)
        }
        let ear = Float(verticalSum / (CGFloat(pairCount) * horizontal))
        return ear.isFinite ? max(0, ear) : nil
    }

    /// Evaluates eye-closure on a single face with size, finite yaw/pitch, and landmark-precision gates.
    /// Missing (`nil`) yaw or pitch angles are treated as non-frontal and skip blink classification.
    public static func evaluateEyesClosed(
        boundingBox: CGRect,
        yawDegrees: Float?,
        pitchDegrees: Float? = nil,
        leftEyePoints: [CGPoint]?,
        rightEyePoints: [CGPoint]?,
        leftEyePrecisions: [Float]? = nil,
        rightEyePrecisions: [Float]? = nil
    ) -> (leftEAR: Float?, rightEAR: Float?, eyesClosed: Bool) {
        guard boundingBox.height >= minFaceHeightForBlink else {
            return (nil, nil, false)
        }
        guard let yaw = yawDegrees, yaw.isFinite, abs(yaw) <= maxYawDegreesForBlink else {
            return (nil, nil, false)
        }
        guard let pitch = pitchDegrees, pitch.isFinite, abs(pitch) <= maxPitchDegreesForBlink else {
            return (nil, nil, false)
        }

        let leftPrecisionOK = precisionPasses(leftEyePrecisions)
        let rightPrecisionOK = precisionPasses(rightEyePrecisions)

        let leftEAR = leftPrecisionOK ? leftEyePoints.flatMap(eyeAspectRatio(points:)) : nil
        let rightEAR = rightPrecisionOK ? rightEyePoints.flatMap(eyeAspectRatio(points:)) : nil

        let closed = isEyesClosed(leftEAR: leftEAR, rightEAR: rightEAR)
        return (leftEAR, rightEAR, closed)
    }

    /// Pure EAR threshold decision after size/yaw/pitch/precision gates have already passed.
    public static func isEyesClosed(leftEAR: Float?, rightEAR: Float?) -> Bool {
        if let left = leftEAR, left < singleEyeClosedEARThreshold { return true }
        if let right = rightEAR, right < singleEyeClosedEARThreshold { return true }
        if let left = leftEAR, let right = rightEAR,
           left < bothEyesClosedEARThreshold && right < bothEyesClosedEARThreshold {
            return true
        }
        return false
    }

    /// Returns the primary faces eligible for blink scoring and badge reporting:
    /// the top-2 faces sorted by area whose height is at least 50% of the largest face's height.
    public static func primaryFaces(in faces: [CullFace]) -> [CullFace] {
        guard !faces.isEmpty else { return [] }
        let sortedByArea = faces.sorted { lhs, rhs in
            if lhs.area != rhs.area { return lhs.area > rhs.area }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
        let topTwo = sortedByArea.prefix(2)
        guard let largest = topTwo.first else { return [] }
        let minHeight = largest.boundingBox.height * 0.5
        return topTwo.filter { $0.boundingBox.height >= minHeight }
    }

    /// Computes the face sub-score in `[0, 1]` from detected faces, or `nil` when no faces are present.
    public static func faceNorm(for faces: [CullFace]) -> Float? {
        guard !faces.isEmpty else { return nil }
        let sortedByArea = faces.sorted { lhs, rhs in
            if lhs.area != rhs.area { return lhs.area > rhs.area }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
        let topTwo = sortedByArea.prefix(2)
        let qualities = topTwo.compactMap(\.captureQuality).filter(\.isFinite).map(clamp01)
        var score: Float = qualities.isEmpty ? 0.5 : (qualities.reduce(0, +) / Float(qualities.count))
        let hasPrimaryProminentBlink = primaryFaces(in: faces).contains { $0.isProminentFrontal && $0.eyesClosed }
        if hasPrimaryProminentBlink {
            score -= eyesClosedFacePenalty
        }
        return clamp01(score)
    }

    /// Computes the Plan 51 composite cull score in `[0, 1]` with reliability gates for utility, blur, and exposure failure.
    ///
    /// - macOS 15+ (with faces): `0.35 * aestheticsNorm + 0.25 * sharpnessNorm + 0.30 * faceNorm + 0.10 * exposureNorm`
    /// - macOS 15+ (no faces): `0.50 * aestheticsNorm + 0.35 * sharpnessNorm + 0.15 * exposureNorm`
    /// - macOS 14 fallback (with faces): `0.35 * sharpnessNorm + 0.45 * faceNorm + 0.20 * exposureNorm`
    /// - macOS 14 fallback (no faces): `0.65 * sharpnessNorm + 0.35 * exposureNorm`
    /// - Multipliers: `× 0.35` when `isUtility == true`, `× 0.45` when `isBlurry == true`,
    ///   `× 0.70` when `isOverexposed || isUnderexposed`.
    public static func compositeScore(
        aestheticsScore: Float?,
        isUtility: Bool?,
        sharpnessNorm: Float,
        exposureNorm: Float,
        faces: [CullFace],
        isBlurry: Bool = false,
        isOverexposed: Bool = false,
        isUnderexposed: Bool = false
    ) -> Float {
        let sharpness = clamp01(sharpnessNorm)
        let exposure = clamp01(exposureNorm)
        let face = faceNorm(for: faces)

        var raw: Float
        if let aesthetics = aestheticsScore, aesthetics.isFinite {
            let aestheticsNorm = clamp01((aesthetics + 1.0) / 2.0)
            if let face {
                raw = 0.35 * aestheticsNorm + 0.25 * sharpness + 0.30 * face + 0.10 * exposure
            } else {
                raw = 0.50 * aestheticsNorm + 0.35 * sharpness + 0.15 * exposure
            }
        } else {
            if let face {
                raw = 0.35 * sharpness + 0.45 * face + 0.20 * exposure
            } else {
                raw = 0.65 * sharpness + 0.35 * exposure
            }
        }
        if isUtility == true {
            raw *= utilityScoreMultiplier
        }
        if isBlurry {
            raw *= blurScoreMultiplier
        }
        if isOverexposed || isUnderexposed {
            raw *= exposureFailureScoreMultiplier
        }
        return clamp01(raw)
    }

    private static func precisionPasses(_ precisions: [Float]?) -> Bool {
        guard let precisions, !precisions.isEmpty else { return true }
        let valid = precisions.filter(\.isFinite)
        guard !valid.isEmpty else { return false }
        let mean = valid.reduce(0, +) / Float(valid.count)
        return mean >= minLandmarkPrecision
    }
}
