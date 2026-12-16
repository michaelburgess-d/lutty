import CoreGraphics
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

// MARK: - Pick Modes

/// Supported smart frame selection modes for `FrameRanking.rank`.
package enum FrameRankPickMode: String, CaseIterable, Hashable, Sendable {
    case best = "best"
    case diverse = "diverse"
    case perShot = "per-shot"
    case portrait = "portrait"
    case cinematic = "cinematic"
    case reaction = "reaction"
    case storyboard = "storyboard"
    case visual = "visual"
    case reference = "reference"
    case personal = "personal"

    package static func parse(_ raw: String) throws -> FrameRankPickMode {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "best":
            return .best
        case "diverse":
            return .diverse
        case "per-shot", "pershot", "per_shot":
            return .perShot
        case "portrait":
            return .portrait
        case "cinematic":
            return .cinematic
        case "reaction":
            return .reaction
        case "storyboard":
            return .storyboard
        case "visual":
            return .visual
        case "reference":
            return .reference
        case "personal", "favourites", "favorites":
            return .personal
        default:
            let valid = Self.allCases.map(\.rawValue).joined(separator: ", ")
            throw LuttyError.message("Unsupported smart pick mode '\(raw)'. Expected one of: \(valid).")
        }
    }

    package var defaultWeights: FrameRankWeights {
        switch self {
        case .best:
            FrameRankWeights(quality: 0.65, relevance: 0.15, diversity: 0.12, proximity: 0.08)
        case .diverse:
            FrameRankWeights(quality: 0.35, relevance: 0.10, diversity: 0.50, proximity: 0.05)
        case .perShot:
            FrameRankWeights(quality: 0.68, relevance: 0.14, diversity: 0.13, proximity: 0.05)
        case .portrait:
            FrameRankWeights(quality: 0.35, relevance: 0.50, diversity: 0.10, proximity: 0.05)
        case .cinematic:
            FrameRankWeights(quality: 0.35, relevance: 0.45, diversity: 0.15, proximity: 0.05)
        case .reaction:
            FrameRankWeights(quality: 0.30, relevance: 0.45, diversity: 0.10, proximity: 0.15)
        case .storyboard:
            FrameRankWeights(quality: 0.35, relevance: 0.15, diversity: 0.40, proximity: 0.10)
        case .visual, .reference:
            FrameRankWeights(quality: 0.25, relevance: 0.60, diversity: 0.12, proximity: 0.03)
        case .personal:
            FrameRankWeights(quality: 0.25, relevance: 0.55, diversity: 0.15, proximity: 0.05)
        }
    }
}

// MARK: - Normalized Scoring Weights

/// Resolved, normalized weights for the four smart-ranking axes (`quality`, `relevance`, `diversity`, `proximity`).
package struct FrameRankWeights: Equatable, Sendable {
    package let quality: Double
    package let relevance: Double
    package let diversity: Double
    package let proximity: Double

    package init(quality: Double, relevance: Double, diversity: Double, proximity: Double) {
        self.quality = quality
        self.relevance = relevance
        self.diversity = diversity
        self.proximity = proximity
    }

    package var nonDiversitySum: Double {
        quality + relevance + proximity
    }

    /// Applies optional caller overrides from `FrameOptions.weights` onto `mode.defaultWeights` and normalizes to sum to 1.
    package static func resolve(
        for mode: FrameRankPickMode,
        overrides: [String: Double]
    ) throws -> FrameRankWeights {
        let base = mode.defaultWeights
        var q = base.quality
        var r = base.relevance
        var d = base.diversity
        var p = base.proximity

        for (rawKey, value) in overrides {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard value.isFinite, value >= 0 else {
                throw LuttyError.message("Weight '\(rawKey)' must be a finite non-negative number.")
            }
            switch key {
            case "quality":
                q = value
            case "relevance":
                r = value
            case "diversity":
                d = value
            case "proximity":
                p = value
            default:
                throw LuttyError.message(
                    "Unknown weight key '\(rawKey)'. Supported keys: quality, relevance, diversity, proximity."
                )
            }
        }

        let total = q + r + d + p
        if total > 1e-12, total.isFinite {
            return FrameRankWeights(
                quality: q / total,
                relevance: r / total,
                diversity: d / total,
                proximity: p / total
            )
        }
        let baseTotal = max(1e-12, base.quality + base.relevance + base.diversity + base.proximity)
        return FrameRankWeights(
            quality: base.quality / baseTotal,
            relevance: base.relevance / baseTotal,
            diversity: base.diversity / baseTotal,
            proximity: base.proximity / baseTotal
        )
    }
}

// MARK: - Compact Per-Frame Visual Profile

/// Compact, cached low-level visual summary extracted alongside `CullAnalysis` for transition detection,
/// composition scoring, cinematic dynamic range, and personal taste matching.
package struct FrameRankVisualProfile: Codable, Equatable, Sendable {
    package static let blockColumns = 8
    package static let blockRows = 6
    package static let blockByteCount = blockColumns * blockRows * 3
    package static let histogramBinCount = 128

    /// 8×6 grid of mean RGB bytes (144 bytes total), matching `ShotDetection`'s spatial layout.
    package let blocks: [UInt8]
    /// 128-bin joint luma/chroma histogram counts over the 64×36 proxy.
    package let histogram: [UInt16]
    /// Luminance standard deviation in `[0, 0.5]`.
    package let lumaStdDev: Float
    /// Display-referred 95th minus 5th percentile luminance spread in `[0, 1]`.
    package let dynamicRange: Float
    /// Normalized Hasler–Süsstrunk opponent-color colorfulness in `[0, 1]`.
    package let colorfulness: Float
    /// Attention-based saliency peak contrast in `[0, 1]`.
    package let saliencyStrength: Float
    /// Normalized attention centroid X in `[0, 1]` (left-to-right).
    package let saliencyCenterX: Float
    /// Normalized attention centroid Y in `[0, 1]` (bottom-to-top, matching Vision coordinates).
    package let saliencyCenterY: Float
    /// Rule-of-thirds / balanced framing and edge-margin score in `[0, 1]`.
    package let compositionScore: Float

    package init(
        blocks: [UInt8],
        histogram: [UInt16],
        lumaStdDev: Float,
        dynamicRange: Float,
        colorfulness: Float,
        saliencyStrength: Float,
        saliencyCenterX: Float,
        saliencyCenterY: Float,
        compositionScore: Float
    ) {
        self.blocks = blocks
        self.histogram = histogram
        self.lumaStdDev = lumaStdDev
        self.dynamicRange = dynamicRange
        self.colorfulness = colorfulness
        self.saliencyStrength = saliencyStrength
        self.saliencyCenterX = saliencyCenterX
        self.saliencyCenterY = saliencyCenterY
        self.compositionScore = compositionScore
    }

    package static let empty = FrameRankVisualProfile(
        blocks: [UInt8](repeating: 0, count: blockByteCount),
        histogram: [UInt16](repeating: 0, count: histogramBinCount),
        lumaStdDev: 0,
        dynamicRange: 0,
        colorfulness: 0,
        saliencyStrength: 0,
        saliencyCenterX: 0.5,
        saliencyCenterY: 0.5,
        compositionScore: 0.5
    )

    /// True when the frame is nearly uniform (fade-to-black, white flash, or blank slate).
    package var isNearBlankFrame: Bool {
        lumaStdDev < 0.035 && dynamicRange < 0.08
    }

    /// Computes normalized spatial block + joint histogram difference in `[0, 1]` relative to `other`.
    /// Works identically across MP4, MOV, and MKV frames without relying on `ShotDetection.detect`.
    package func spatialDifference(from other: FrameRankVisualProfile) -> (score: Double, blocks: Double) {
        let blockCount = min(blocks.count, other.blocks.count)
        let spatial: Double
        if blockCount > 0 {
            var deltaSum = 0
            for index in 0..<blockCount {
                deltaSum += abs(Int(blocks[index]) - Int(other.blocks[index]))
            }
            spatial = min(1.0, Double(deltaSum) / Double(blockCount * 255))
        } else {
            spatial = 0
        }

        let histCount = min(histogram.count, other.histogram.count)
        let distribution: Double
        if histCount > 0 {
            var totalA = 0
            var totalB = 0
            for index in 0..<histCount {
                totalA += Int(histogram[index])
                totalB += Int(other.histogram[index])
            }
            if totalA > 0, totalB > 0 {
                let invA = 1.0 / Double(totalA)
                let invB = 1.0 / Double(totalB)
                var l1 = 0.0
                for index in 0..<histCount {
                    l1 += abs(Double(histogram[index]) * invA - Double(other.histogram[index]) * invB)
                }
                distribution = min(1.0, 0.5 * l1)
            } else {
                distribution = 0
            }
        } else {
            distribution = 0
        }

        let combined = min(1.0, max(0.0, 0.70 * spatial + 0.30 * distribution))
        return (combined, spatial)
    }
}

// MARK: - Cached Frame Sample

/// Cached per-frame analysis record stored in `AnalysisCache` time buckets for movie-wide reuse.
package struct FrameRankSample: Codable, Equatable, Sendable {
    package static let currentSchemaVersion = 1

    /// Actual decoded source presentation time in seconds.
    package let time: Double
    /// Technical quality, aesthetics, face metrics, and Vision Rev 2 feature print from `CullAnalyzer`.
    package let cull: CullAnalysis
    /// Low-level spatial blocks, histogram, tonal spread, colorfulness, and saliency composition.
    package let visual: FrameRankVisualProfile

    // Query-specific evidence is only populated for uncached Vision searches.
    package var localScore: Double?
    package var localReasons: [String]?

    package init(time: Double, cull: CullAnalysis, visual: FrameRankVisualProfile) {
        self.time = time
        self.cull = cull
        self.visual = visual
    }
}

// MARK: - Shot Segmentation & Transition Analysis

/// A contiguous run of candidate samples belonging to one detected shot.
package struct FrameRankShotSegment: Equatable, Sendable {
    package let id: Int
    package let startIndex: Int
    package let endIndex: Int
    package let entryBoundaryScore: Double

    package init(id: Int, startIndex: Int, endIndex: Int, entryBoundaryScore: Double) {
        self.id = id
        self.startIndex = startIndex
        self.endIndex = endIndex
        self.entryBoundaryScore = entryBoundaryScore
    }

    package var count: Int {
        max(0, endIndex - startIndex + 1)
    }
}

/// Output of transition and shot-boundary detection over a time-sorted sample list.
package struct FrameRankShotAnalysis: Equatable, Sendable {
    package let shots: [FrameRankShotSegment]
    /// Shot index (`0..<shots.count`) for each sample index.
    package let shotIDBySample: [Int]
    /// Per-sample transition / instability penalty in `[0, 1]` (higher = worse: fade, flash, dissolve, cut edge).
    package let transitionPenalties: [Double]
    /// Consecutive inter-frame visual change magnitude in `[0, 1]` (`deltas[0] == 0`).
    package let consecutiveDeltas: [Double]

    package init(
        shots: [FrameRankShotSegment],
        shotIDBySample: [Int],
        transitionPenalties: [Double],
        consecutiveDeltas: [Double]
    ) {
        self.shots = shots
        self.shotIDBySample = shotIDBySample
        self.transitionPenalties = transitionPenalties
        self.consecutiveDeltas = consecutiveDeltas
    }
}

// MARK: - External Reference & Personal Taste Profiles

/// Precomputed features for a caller-provided reference still (`FrameOptions.reference`).
package struct FrameRankReferenceProfile: Sendable {
    package let featurePrint: [Float]
    package let clipEmbedding: [Float]?
    package let visual: FrameRankVisualProfile
    package let meanLuminance: Float

    package init(
        featurePrint: [Float],
        clipEmbedding: [Float]? = nil,
        visual: FrameRankVisualProfile = .empty,
        meanLuminance: Float = 0.5
    ) {
        self.featurePrint = featurePrint
        self.clipEmbedding = clipEmbedding
        self.visual = visual
        self.meanLuminance = meanLuminance
    }
}

/// Precomputed aesthetic and visual taste profile learned from `FrameOptions.favourites` stills.
package struct FrameRankPersonalProfile: Sendable {
    package let featurePrints: [[Float]]
    package let centroidFeaturePrint: [Float]?
    package let clipEmbeddings: [[Float]]
    package let meanLuminance: Float
    package let meanDynamicRange: Float
    package let meanColorfulness: Float
    package let facePreference: Float
    package let typicalFaceHeight: Float
    package let favouriteCount: Int

    package init(
        featurePrints: [[Float]],
        centroidFeaturePrint: [Float]?,
        clipEmbeddings: [[Float]] = [],
        meanLuminance: Float,
        meanDynamicRange: Float,
        meanColorfulness: Float,
        facePreference: Float,
        typicalFaceHeight: Float,
        favouriteCount: Int
    ) {
        self.featurePrints = featurePrints
        self.centroidFeaturePrint = centroidFeaturePrint
        self.clipEmbeddings = clipEmbeddings
        self.meanLuminance = meanLuminance
        self.meanDynamicRange = meanDynamicRange
        self.meanColorfulness = meanColorfulness
        self.facePreference = facePreference
        self.typicalFaceHeight = typicalFaceHeight
        self.favouriteCount = favouriteCount
    }
}

// MARK: - Pure Scoring Context

/// Self-contained input bundle for pure, deterministic ranking in `FrameRankScoring`.
package struct FrameRankContext: Sendable {
    package let mode: FrameRankPickMode
    package let weights: FrameRankWeights
    package let targetTime: Double
    package let rangeStart: Double
    package let rangeEnd: Double
    package let desiredCount: Int
    package let sigma: Double?
    package let textQueryEmbedding: [Float]?
    /// Optional OpenCLIP embeddings aligned 1-to-1 with `samples` when a local `SemanticModel` is active.
    package let candidateClipEmbeddings: [[Float]?]
    package let reference: FrameRankReferenceProfile?
    package let personal: FrameRankPersonalProfile?

    package init(
        mode: FrameRankPickMode,
        weights: FrameRankWeights,
        targetTime: Double,
        rangeStart: Double,
        rangeEnd: Double,
        desiredCount: Int,
        sigma: Double? = nil,
        textQueryEmbedding: [Float]? = nil,
        candidateClipEmbeddings: [[Float]?] = [],
        reference: FrameRankReferenceProfile? = nil,
        personal: FrameRankPersonalProfile? = nil
    ) {
        self.mode = mode
        self.weights = weights
        self.targetTime = targetTime
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.desiredCount = desiredCount
        self.sigma = sigma
        self.textQueryEmbedding = textQueryEmbedding
        self.candidateClipEmbeddings = candidateClipEmbeddings
        self.reference = reference
        self.personal = personal
    }
}
