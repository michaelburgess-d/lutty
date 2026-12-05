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

    public init(
        boundingBox: CGRect,
        captureQuality: Float? = nil,
        leftEyeEAR: Float? = nil,
        rightEyeEAR: Float? = nil,
        eyesClosed: Bool = false,
        yawDegrees: Float? = nil
    ) {
        self.boundingBox = boundingBox
        self.captureQuality = captureQuality
        self.leftEyeEAR = leftEyeEAR
        self.rightEyeEAR = rightEyeEAR
        self.eyesClosed = eyesClosed
        self.yawDegrees = yawDegrees
    }

    /// Normalized face area in `[0, 1]`.
    public var area: CGFloat {
        max(0, boundingBox.width) * max(0, boundingBox.height)
    }

    /// True when the face is large enough and frontal enough for blink evaluation.
    public var isProminentFrontal: Bool {
        boundingBox.height >= CullScoring.minFaceHeightForBlink
            && (yawDegrees.map { abs($0) <= CullScoring.maxYawDegreesForBlink } ?? true)
    }
}

/// Cached, per-asset quality and feature-print analysis produced by `CullAnalyzer`.
public struct CullAnalysis: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    /// Neural aesthetics score in `[-1, 1]` on macOS 15+, or `nil` on macOS 14 / fallback.
    public let aestheticsScore: Float?
    /// True when Vision classifies the image as a utility shot (screenshot, receipt, document) on macOS 15+.
    public let isUtility: Bool?
    /// Normalized sharpness score in `[0, 1]` (70% face / 30% frame when faces are present).
    public let sharpnessScore: Float
    /// Normalized sharpness score in `[0, 1]` for the primary face bounding box when faces are present.
    public let faceSharpnessScore: Float?
    public let isBlurry: Bool
    /// Fraction of pixels at or above 252/255 luminance.
    public let clippedHighlights: Float
    /// Fraction of pixels at or below 3/255 luminance.
    public let crushedShadows: Float
    /// Mean display-referred luminance in `[0, 1]`.
    public let meanLuminance: Float
    public let isOverexposed: Bool
    public let isUnderexposed: Bool
    public let faces: [CullFace]
    /// Composite cull score in `[0, 1]` (UI displays `0.0–10.0`).
    public let compositeScore: Float
    /// Archived `VNFeaturePrintObservation` (Revision 2) for burst clustering.
    public let featurePrintData: Data?
    /// Capture timestamp (EXIF / QuickTime creation date, falling back to file modification date).
    public let captureDate: Date?
    /// True when decoding or analysis failed for this item so batch runs never stall.
    public let analysisFailed: Bool
    /// Optional diagnostic explanation when `analysisFailed` is true.
    public let failureReason: String?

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
        failureReason: String? = nil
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

    /// True if any prominent frontal face has eyes closed.
    public var eyesClosed: Bool {
        faces.contains { $0.eyesClosed }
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

    public static let minFaceHeightForBlink: CGFloat = 0.04
    public static let maxYawDegreesForBlink: Float = 35.0
    public static let minLandmarkPrecision: Float = 0.40
    public static let singleEyeClosedEARThreshold: Float = 0.16
    public static let bothEyesClosedEARThreshold: Float = 0.19
    public static let eyesClosedFacePenalty: Float = 0.45
    public static let utilityScoreMultiplier: Float = 0.35

    /// True on macOS 15+ where `VNCalculateImageAestheticsScoresRequest` is available.
    public static var isAestheticsAvailable: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    public static func clamp01(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    /// Maps raw Laplacian standard deviation and Sobel gradient mean (0...255 luminance scale) into `[0, 1]`.
    /// Uses a smooth logistic curve in log-energy space so sharp frames score high and blurred frames drop below 0.28.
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

    /// Evaluates exposure quality and over/under-exposure flags from luminance histogram statistics.
    public static func evaluateExposure(
        clippedHighlights: Float,
        crushedShadows: Float,
        meanLuminance: Float
    ) -> (exposureNorm: Float, isOverexposed: Bool, isUnderexposed: Bool) {
        let clipped = clamp01(clippedHighlights)
        let crushed = clamp01(crushedShadows)
        let mean = clamp01(meanLuminance)

        let isOverexposed = clipped > overexposedClippedThreshold || mean > overexposedMeanThreshold
        let isUnderexposed = crushed > underexposedCrushedThreshold || mean < underexposedMeanThreshold

        let clippedPenalty = clamp01((clipped - 0.01) / 0.22)
        let crushedPenalty = clamp01((crushed - 0.05) / 0.60)
        let meanDeviation = max(0, abs(mean - 0.5) - 0.22)
        let meanPenalty = clamp01(meanDeviation / 0.28)

        let exposureNorm = clamp01(1.0 - max(clippedPenalty, max(crushedPenalty, meanPenalty)))
        return (exposureNorm, isOverexposed, isUnderexposed)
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

    /// Evaluates eye-closure on a single face with size, yaw, and landmark-precision gates.
    public static func evaluateEyesClosed(
        boundingBox: CGRect,
        yawDegrees: Float?,
        leftEyePoints: [CGPoint]?,
        rightEyePoints: [CGPoint]?,
        leftEyePrecisions: [Float]? = nil,
        rightEyePrecisions: [Float]? = nil
    ) -> (leftEAR: Float?, rightEAR: Float?, eyesClosed: Bool) {
        guard boundingBox.height >= minFaceHeightForBlink else {
            return (nil, nil, false)
        }
        if let yaw = yawDegrees, !yaw.isFinite || abs(yaw) > maxYawDegreesForBlink {
            return (nil, nil, false)
        }

        let leftPrecisionOK = precisionPasses(leftEyePrecisions)
        let rightPrecisionOK = precisionPasses(rightEyePrecisions)

        let leftEAR = leftPrecisionOK ? leftEyePoints.flatMap(eyeAspectRatio(points:)) : nil
        let rightEAR = rightPrecisionOK ? rightEyePoints.flatMap(eyeAspectRatio(points:)) : nil

        let closed = isEyesClosed(leftEAR: leftEAR, rightEAR: rightEAR)
        return (leftEAR, rightEAR, closed)
    }

    /// Pure EAR threshold decision after size/yaw/precision gates have already passed.
    public static func isEyesClosed(leftEAR: Float?, rightEAR: Float?) -> Bool {
        if let left = leftEAR, left < singleEyeClosedEARThreshold { return true }
        if let right = rightEAR, right < singleEyeClosedEARThreshold { return true }
        if let left = leftEAR, let right = rightEAR,
           left < bothEyesClosedEARThreshold && right < bothEyesClosedEARThreshold {
            return true
        }
        return false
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
        let hasProminentBlink = faces.contains { $0.isProminentFrontal && $0.eyesClosed }
        if hasProminentBlink {
            score -= eyesClosedFacePenalty
        }
        return clamp01(score)
    }

    /// Computes the exact Plan 51 composite cull score in `[0, 1]`.
    ///
    /// - macOS 15+ (with faces): `0.35 * aestheticsNorm + 0.25 * sharpnessNorm + 0.30 * faceNorm + 0.10 * exposureNorm`
    /// - macOS 15+ (no faces): `0.50 * aestheticsNorm + 0.35 * sharpnessNorm + 0.15 * exposureNorm`
    ///   (both multiplied by `0.35` when `isUtility == true`)
    /// - macOS 14 fallback (with faces): `0.35 * sharpnessNorm + 0.45 * faceNorm + 0.20 * exposureNorm`
    /// - macOS 14 fallback (no faces): `0.65 * sharpnessNorm + 0.35 * exposureNorm`
    public static func compositeScore(
        aestheticsScore: Float?,
        isUtility: Bool?,
        sharpnessNorm: Float,
        exposureNorm: Float,
        faces: [CullFace]
    ) -> Float {
        let sharpness = clamp01(sharpnessNorm)
        let exposure = clamp01(exposureNorm)
        let face = faceNorm(for: faces)

        let raw: Float
        if let aesthetics = aestheticsScore, aesthetics.isFinite {
            let aestheticsNorm = clamp01((aesthetics + 1.0) / 2.0)
            let base: Float
            if let face {
                base = 0.35 * aestheticsNorm + 0.25 * sharpness + 0.30 * face + 0.10 * exposure
            } else {
                base = 0.50 * aestheticsNorm + 0.35 * sharpness + 0.15 * exposure
            }
            raw = (isUtility == true) ? (base * utilityScoreMultiplier) : base
        } else {
            if let face {
                raw = 0.35 * sharpness + 0.45 * face + 0.20 * exposure
            } else {
                raw = 0.65 * sharpness + 0.35 * exposure
            }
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
