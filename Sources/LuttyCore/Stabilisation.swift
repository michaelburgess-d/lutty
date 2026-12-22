import CoreGraphics
import CoreMedia
import Foundation
import simd

/// User-facing settings for on-device video stabilisation (`Plans/41-stabilisation-NEXT.md`).
/// Persisted on `Grade`, `PortableEditRecipe` (v7), and `AutomationWorkflow` (v13);
/// raw per-frame motion tracks are never stored here.
public struct StabilisationSettings: Codable, Equatable, Hashable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Identifiable, Sendable {
        case smooth
        case tripod

        public var id: Self { self }
        public var title: String {
            switch self {
            case .smooth: "Smooth"
            case .tripod: "Tripod"
            }
        }
    }

    public enum Framing: String, CaseIterable, Codable, Identifiable, Sendable {
        case cropToFill = "crop-to-fill"
        case keepFullFrame = "keep-full-frame"

        public var id: Self { self }
        public var title: String {
            switch self {
            case .cropToFill: "Crop to Fill"
            case .keepFullFrame: "Keep Full Frame"
            }
        }
    }

    public enum RollingShutterLevel: String, CaseIterable, Codable, Identifiable, Sendable {
        case off
        case low
        case medium
        case high

        public var id: Self { self }
        public var title: String {
            switch self {
            case .off: "Off"
            case .low: "Low"
            case .medium: "Medium"
            case .high: "High"
            }
        }

        /// Scale factor applied to the measured strip shear slope (1.0 at `.medium`).
        public var shearMultiplier: Double {
            switch self {
            case .off: 0.0
            case .low: 0.5
            case .medium: 1.0
            case .high: 1.35
            }
        }
    }

    public static let strengthRange: ClosedRange<Double> = 0...1
    public static let maxZoomRange: ClosedRange<Double> = 1.05...1.50
    public static let defaultStrength: Double = 0.5
    public static let defaultMaxZoom: Double = 1.25

    public var enabled: Bool
    public var mode: Mode
    public var strength: Double
    public var maxZoom: Double
    public var framing: Framing
    public var rollingShutter: RollingShutterLevel
    public var tripodReferenceSourceTime: Double?

    public init(
        enabled: Bool = false,
        mode: Mode = .smooth,
        strength: Double = Self.defaultStrength,
        maxZoom: Double = Self.defaultMaxZoom,
        framing: Framing = .cropToFill,
        rollingShutter: RollingShutterLevel = .off,
        tripodReferenceSourceTime: Double? = nil
    ) {
        self.enabled = enabled
        self.mode = mode
        self.strength = strength
        self.maxZoom = maxZoom
        self.framing = framing
        self.rollingShutter = rollingShutter
        self.tripodReferenceSourceTime = tripodReferenceSourceTime
    }

    public var hasAdvancedAdjustments: Bool {
        rollingShutter != .off || tripodReferenceSourceTime != nil
    }

    /// Resets Rolling Shutter & Tripod Reference Lock while preserving mode, strength, max zoom, and framing.
    public mutating func resetAdvanced() {
        rollingShutter = .off
        tripodReferenceSourceTime = nil
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, mode, strength, maxZoom, framing, rollingShutter, tripodReferenceSourceTime
    }

    /// Tolerant decoding for omitted keys; numeric values are preserved verbatim so `isValid`
    /// and strict callers (recipes, workflows, CLI) can reject out-of-range inputs.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? .smooth
        strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? Self.defaultStrength
        maxZoom = try container.decodeIfPresent(Double.self, forKey: .maxZoom) ?? Self.defaultMaxZoom
        framing = try container.decodeIfPresent(Framing.self, forKey: .framing) ?? .cropToFill
        rollingShutter = try container.decodeIfPresent(RollingShutterLevel.self, forKey: .rollingShutter) ?? .off
        tripodReferenceSourceTime = try container.decodeIfPresent(Double.self, forKey: .tripodReferenceSourceTime)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(mode, forKey: .mode)
        try container.encode(strength, forKey: .strength)
        try container.encode(maxZoom, forKey: .maxZoom)
        try container.encode(framing, forKey: .framing)
        try container.encode(rollingShutter, forKey: .rollingShutter)
        try container.encode(tripodReferenceSourceTime, forKey: .tripodReferenceSourceTime)
    }

    public var isDefault: Bool {
        self == Self()
    }

    public var isValid: Bool {
        strength.isFinite && Self.strengthRange.contains(strength) &&
            maxZoom.isFinite && Self.maxZoomRange.contains(maxZoom) &&
            (tripodReferenceSourceTime.map { $0.isFinite && $0 >= 0 } ?? true)
    }

    public var clamped: StabilisationSettings {
        let safeStrength = strength.isFinite
            ? min(Self.strengthRange.upperBound, max(Self.strengthRange.lowerBound, strength))
            : Self.defaultStrength
        let safeMaxZoom = maxZoom.isFinite
            ? min(Self.maxZoomRange.upperBound, max(Self.maxZoomRange.lowerBound, maxZoom))
            : Self.defaultMaxZoom
        let safeRef = tripodReferenceSourceTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return StabilisationSettings(
            enabled: enabled,
            mode: mode,
            strength: safeStrength,
            maxZoom: safeMaxZoom,
            framing: framing,
            rollingShutter: rollingShutter,
            tripodReferenceSourceTime: safeRef
        )
    }
}

/// Errors thrown by on-device motion analysis.
public enum StabilisationError: LocalizedError, Equatable, Sendable {
    case requiresVideo
    case emptyVideo
    case unreliableMotion(reliableRatio: Double)
    case missingSource(String)

    public var errorDescription: String? {
        switch self {
        case .requiresVideo:
            "Stabilisation requires a video clip."
        case .emptyVideo:
            "The video has no decodable frames."
        case .unreliableMotion:
            "Could not track camera motion reliably."
        case .missingSource(let name):
            "Source file is missing or unreadable: \(name)."
        }
    }
}

/// Compact per-source motion trajectory cached in `AnalysisCache` / `AnalysisArtifactStore`.
/// Coordinates are oriented, clean-aperture source pixels (lower-left origin, y up).
public struct StabilisationMotionTrack: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public struct RationalTime: Codable, Equatable, Hashable, Comparable, Sendable {
        public let value: Int64
        public let timescale: Int32

        public init(value: Int64, timescale: Int32) {
            self.value = value
            self.timescale = max(1, timescale)
        }

        public init(_ time: CMTime) {
            if time.isNumeric, time.timescale > 0 {
                self.value = time.value
                self.timescale = time.timescale
            } else {
                self.value = 0
                self.timescale = TimelineEdits.timeScale
            }
        }

        public var cmTime: CMTime {
            CMTime(value: value, timescale: timescale)
        }

        public var seconds: Double {
            Double(value) / Double(timescale)
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            CMTimeCompare(lhs.cmTime, rhs.cmTime) < 0
        }
    }

    /// Pairwise registration delta `Delta[i]` mapping oriented source pixel coordinates of frame `i-1`
    /// into frame `i` (`p_i = Delta[i] * p_{i-1}` with column vectors).
    public struct FrameMotionDelta: Codable, Equatable, Sendable {
        public let m00: Double
        public let m01: Double
        public let m02: Double
        public let m10: Double
        public let m11: Double
        public let m12: Double
        public let m20: Double
        public let m21: Double
        public let m22: Double
        /// Centered similarity decomposition `(dx, dy, dAngle, dLogScale)` around `sourceDimensions / 2`.
        public let dx: Double
        public let dy: Double
        public let dAngle: Double
        public let dLogScale: Double
        public let confidence: Float
        public let isTranslationalFallback: Bool
        public let isSceneCut: Bool

        public static let identity = Self(
            matrix: matrix_identity_double3x3,
            dx: 0,
            dy: 0,
            dAngle: 0,
            dLogScale: 0,
            confidence: 1,
            isTranslationalFallback: false,
            isSceneCut: false
        )

        public init(
            matrix: simd_double3x3,
            dx: Double,
            dy: Double,
            dAngle: Double,
            dLogScale: Double,
            confidence: Float,
            isTranslationalFallback: Bool = false,
            isSceneCut: Bool = false
        ) {
            let c0 = matrix.columns.0
            let c1 = matrix.columns.1
            let c2 = matrix.columns.2
            self.m00 = c0.x
            self.m01 = c1.x
            self.m02 = c2.x
            self.m10 = c0.y
            self.m11 = c1.y
            self.m12 = c2.y
            self.m20 = c0.z
            self.m21 = c1.z
            self.m22 = c2.z
            self.dx = dx
            self.dy = dy
            self.dAngle = dAngle
            self.dLogScale = dLogScale
            self.confidence = confidence
            self.isTranslationalFallback = isTranslationalFallback
            self.isSceneCut = isSceneCut
        }

        public var matrix: simd_double3x3 {
            simd_double3x3(rows: [
                SIMD3(m00, m01, m02),
                SIMD3(m10, m11, m12),
                SIMD3(m20, m21, m22),
            ])
        }

        /// Builds a pairwise delta from a full 3x3 homography mapping frame `i-1` -> frame `i`
        /// in oriented clean-aperture pixels of `sourceDimensions`, extracting the centered similarity terms.
        public static func fromHomography(
            _ matrix: simd_double3x3,
            sourceDimensions: CGSize,
            confidence: Float = 1,
            isTranslationalFallback: Bool = false,
            isSceneCut: Bool = false
        ) -> Self {
            let normalized = StabilisationMath.normalizedHomography(matrix)
            let center = CGPoint(x: sourceDimensions.width / 2, y: sourceDimensions.height / 2)
            let centered = StabilisationMath.translation(-Double(center.x), -Double(center.y))
                * normalized
                * StabilisationMath.translation(Double(center.x), Double(center.y))
            let decomposed = StabilisationMath.decomposeSimilarity(centered)
            return Self(
                matrix: normalized,
                dx: decomposed.tx,
                dy: decomposed.ty,
                dAngle: decomposed.angle,
                dLogScale: decomposed.logScale,
                confidence: confidence,
                isTranslationalFallback: isTranslationalFallback,
                isSceneCut: isSceneCut
            )
        }
    }

    public let schemaVersion: Int
    public let sourceDimensions: CGSize
    public let sourceDuration: RationalTime
    public let frameTimestamps: [RationalTime]
    public let deltas: [FrameMotionDelta]
    /// Pairwise horizontal rolling-shutter shear deltas in full-source pixels per unit normalized height.
    public let shearSlopes: [Float]?
    /// Sorted indices (`1..<frameCount`) where an internal hard scene cut begins a new shot.
    public let sceneCuts: [Int]
    public let reliableFrameRatio: Double
    /// Where the camera pointed in each frame, when it recorded that itself. Nil when the motion was worked out from
    /// the picture.
    public let camera: [CameraFrame]?
    /// Why the camera's own motion data was not used, in plain words. Nil when it was, and for clips from cameras
    /// that never record it.
    public private(set) var motionNote: String?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        sourceDimensions: CGSize,
        sourceDuration: RationalTime? = nil,
        frameTimestamps: [RationalTime],
        deltas: [FrameMotionDelta],
        shearSlopes: [Float]? = nil,
        sceneCuts: [Int] = [],
        reliableFrameRatio: Double = 1.0,
        camera: [CameraFrame]? = nil,
        motionNote: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.sourceDimensions = sourceDimensions
        if let sourceDuration {
            self.sourceDuration = sourceDuration
        } else if let last = frameTimestamps.last {
            if frameTimestamps.count >= 2 {
                let step = CMTimeSubtract(last.cmTime, frameTimestamps[frameTimestamps.count - 2].cmTime)
                self.sourceDuration = RationalTime(CMTimeAdd(last.cmTime, max(.zero, step)))
            } else {
                self.sourceDuration = RationalTime(CMTimeAdd(last.cmTime, CMTime(value: 1, timescale: 30)))
            }
        } else {
            self.sourceDuration = RationalTime(value: 0, timescale: TimelineEdits.timeScale)
        }
        self.frameTimestamps = frameTimestamps
        self.deltas = deltas
        self.shearSlopes = shearSlopes
        self.sceneCuts = sceneCuts
        self.reliableFrameRatio = reliableFrameRatio
        self.camera = camera
        self.motionNote = motionNote
    }

    public var frameCount: Int { frameTimestamps.count }
    /// Camera motion data always corrects the rolling shutter, by the readout time the camera recorded.
    public var includesRollingShutter: Bool { shearSlopes != nil || camera != nil }

    func noting(_ reason: String) -> Self {
        var track = self
        track.motionNote = reason
        return track
    }
}

/// Immutable, `Sendable` solved per-frame warp table read lock-free by both Preview and Export.
public struct StabilisationSolution: Equatable, Sendable {
    public struct ClampedRange: Equatable, Sendable {
        public let startSeconds: Double
        public let endSeconds: Double

        public init(startSeconds: Double, endSeconds: Double) {
            self.startSeconds = startSeconds
            self.endSeconds = endSeconds
        }
    }

    public struct Segment: Equatable, Sendable {
        public let sourceStart: CMTime
        public let sourceEnd: CMTime
        public let frameTimes: [CMTime]
        public let warps: [StabilisationFrameWarp]
        public let minimumZoom: Double
        public let clampedFrameCount: Int

        public init(
            sourceStart: CMTime,
            sourceEnd: CMTime,
            frameTimes: [CMTime],
            warps: [StabilisationFrameWarp],
            minimumZoom: Double,
            clampedFrameCount: Int
        ) {
            self.sourceStart = sourceStart
            self.sourceEnd = sourceEnd
            self.frameTimes = frameTimes
            self.warps = warps
            self.minimumZoom = minimumZoom
            self.clampedFrameCount = clampedFrameCount
        }
    }

    public let settings: StabilisationSettings
    public let sourceExtent: CGRect
    public let segments: [Segment]
    public let frameCount: Int
    public let segmentCount: Int
    public let minimumZoom: Double
    public let effectiveSize: CGSize
    public let clampedFrameCount: Int
    public let clampedRanges: [ClampedRange]
    public let safeAreaNormalizedRect: CGRect
    public let usesCropMargin: Bool

    public init(
        settings: StabilisationSettings,
        sourceExtent: CGRect,
        segments: [Segment],
        frameCount: Int,
        segmentCount: Int,
        minimumZoom: Double,
        effectiveSize: CGSize,
        clampedFrameCount: Int,
        clampedRanges: [ClampedRange],
        safeAreaNormalizedRect: CGRect,
        usesCropMargin: Bool
    ) {
        self.settings = settings
        self.sourceExtent = sourceExtent
        self.segments = segments
        self.frameCount = frameCount
        self.segmentCount = segmentCount
        self.minimumZoom = minimumZoom
        self.effectiveSize = effectiveSize
        self.clampedFrameCount = clampedFrameCount
        self.clampedRanges = clampedRanges
        self.safeAreaNormalizedRect = safeAreaNormalizedRect
        self.usesCropMargin = usesCropMargin
    }

    /// Evaluates the per-frame warp at `sourceTime`. Interpolates smoothly between adjacent
    /// source frames ONLY within the same contiguous segment (never across timeline or scene cuts).
    public func warp(atSourceTime sourceTime: CMTime) -> StabilisationFrameWarp {
        guard settings.enabled, sourceTime.isNumeric, !segments.isEmpty else {
            return .identity
        }
        let targetSegment = locateSegment(for: sourceTime)
        guard let segment = targetSegment, !segment.frameTimes.isEmpty else {
            return .identity
        }
        let center = CGPoint(x: sourceExtent.midX, y: sourceExtent.midY)
        return Self.interpolateWarp(at: sourceTime, in: segment, center: center)
    }

    private func locateSegment(for sourceTime: CMTime) -> Segment? {
        // Deterministic upper-bound search for the rightmost segment with `sourceStart <= sourceTime`.
        // Matches half-open `[sourceStart, sourceEnd)` semantics across any segment count.
        var low = 0
        var high = segments.count
        while low < high {
            let mid = low + (high - low) / 2
            if segments[mid].sourceStart <= sourceTime {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low > 0 {
            let candidate = segments[low - 1]
            if sourceTime <= candidate.sourceEnd {
                return candidate
            }
        }
        // Outside exact segment spans (e.g. slight timestamp rounding at endpoints): pick nearest segment
        // without ever blending across two segments.
        var best: Segment?
        var bestDistance = Double.infinity
        for seg in segments {
            guard let first = seg.frameTimes.first, let last = seg.frameTimes.last else { continue }
            let dist: Double
            if sourceTime < first {
                dist = (first - sourceTime).seconds
            } else if sourceTime > last {
                dist = (sourceTime - last).seconds
            } else {
                dist = 0
            }
            if dist < bestDistance {
                bestDistance = dist
                best = seg
            }
        }
        return best
    }

    private static func isSimilarityHomography(_ m: simd_double3x3) -> Bool {
        let m20 = m.columns.0.z
        let m21 = m.columns.1.z
        let m22 = m.columns.2.z
        guard abs(m20) < 1e-12, abs(m21) < 1e-12, abs(m22 - 1.0) < 1e-12 else { return false }
        let a00 = m.columns.0.x
        let a01 = m.columns.1.x
        let a10 = m.columns.0.y
        let a11 = m.columns.1.y
        return abs(a00 - a11) < 1e-6 && abs(a01 + a10) < 1e-6
    }

    private static func decomposeAroundCenter(
        _ m: simd_double3x3,
        center: CGPoint
    ) -> StabilisationMath.Similarity {
        let toOrigin = StabilisationMath.translation(-Double(center.x), -Double(center.y))
        let fromOrigin = StabilisationMath.translation(Double(center.x), Double(center.y))
        return StabilisationMath.decomposeSimilarity(toOrigin * m * fromOrigin)
    }

    private static func unwrapAngleNear(_ angle: Double, reference: Double) -> Double {
        var delta = angle - reference
        let twoPi = 2.0 * Double.pi
        while delta > Double.pi { delta -= twoPi }
        while delta < -Double.pi { delta += twoPi }
        return reference + delta
    }

    private static func hermiteCubic(
        pPrev: Double, p0: Double, p1: Double, pNext: Double,
        tPrev: Double, t0: Double, t1: Double, tNext: Double,
        alpha: Double
    ) -> Double {
        let dt = t1 - t0
        let span0 = t1 - tPrev
        let span1 = tNext - t0
        guard dt > 1e-9, span0 > 1e-9, span1 > 1e-9 else {
            return p0 + (p1 - p0) * alpha
        }
        let m0 = ((p1 - pPrev) / span0) * dt
        let m1 = ((pNext - p0) / span1) * dt
        let t = alpha
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2
        return h00 * p0 + h10 * m0 + h01 * p1 + h11 * m1
    }

    private static func interpolateWarp(
        at sourceTime: CMTime,
        in segment: Segment,
        center: CGPoint
    ) -> StabilisationFrameWarp {
        let times = segment.frameTimes
        let warps = segment.warps
        guard !times.isEmpty, times.count == warps.count else { return .identity }
        if times.count == 1 || sourceTime <= times[0] { return warps[0] }
        if sourceTime >= times[times.count - 1] { return warps[times.count - 1] }

        // Binary search for largest index `low` with times[low] <= sourceTime.
        var low = 0
        var high = times.count - 1
        while low + 1 < high {
            let mid = low + (high - low) / 2
            if times[mid] <= sourceTime {
                low = mid
            } else {
                high = mid
            }
        }
        let t0 = times[low]
        let t1 = times[high]
        if sourceTime == t0 { return warps[low] }
        if sourceTime == t1 { return warps[high] }
        let span = (t1 - t0).seconds
        guard span.isFinite, span > 1e-9 else { return warps[low] }
        let alpha = min(1, max(0, (sourceTime - t0).seconds / span))
        if alpha <= 1e-6 { return warps[low] }
        if alpha >= 1 - 1e-6 { return warps[high] }

        let w0 = warps[low]
        let w1 = warps[high]
        let blendedH: simd_double3x3
        let blendedShear: Double

        if isSimilarityHomography(w0.homography) && isSimilarityHomography(w1.homography) {
            let s0 = decomposeAroundCenter(w0.homography, center: center)
            let s1Raw = decomposeAroundCenter(w1.homography, center: center)
            let s1Angle = unwrapAngleNear(s1Raw.angle, reference: s0.angle)

            if low > 0, high + 1 < warps.count,
               isSimilarityHomography(warps[low - 1].homography),
               isSimilarityHomography(warps[high + 1].homography) {
                let sPrevRaw = decomposeAroundCenter(warps[low - 1].homography, center: center)
                let sNextRaw = decomposeAroundCenter(warps[high + 1].homography, center: center)
                let sPrevAngle = unwrapAngleNear(sPrevRaw.angle, reference: s0.angle)
                let sNextAngle = unwrapAngleNear(sNextRaw.angle, reference: s1Angle)

                let tPrevS = times[low - 1].seconds
                let t0S = t0.seconds
                let t1S = t1.seconds
                let tNextS = times[high + 1].seconds

                let tx = hermiteCubic(pPrev: sPrevRaw.tx, p0: s0.tx, p1: s1Raw.tx, pNext: sNextRaw.tx,
                                      tPrev: tPrevS, t0: t0S, t1: t1S, tNext: tNextS, alpha: alpha)
                let ty = hermiteCubic(pPrev: sPrevRaw.ty, p0: s0.ty, p1: s1Raw.ty, pNext: sNextRaw.ty,
                                      tPrev: tPrevS, t0: t0S, t1: t1S, tNext: tNextS, alpha: alpha)
                let ang = hermiteCubic(pPrev: sPrevAngle, p0: s0.angle, p1: s1Angle, pNext: sNextAngle,
                                       tPrev: tPrevS, t0: t0S, t1: t1S, tNext: tNextS, alpha: alpha)
                let ls = hermiteCubic(pPrev: sPrevRaw.logScale, p0: s0.logScale, p1: s1Raw.logScale, pNext: sNextRaw.logScale,
                                      tPrev: tPrevS, t0: t0S, t1: t1S, tNext: tNextS, alpha: alpha)
                blendedH = StabilisationMath.similarityMatrix(.init(tx: tx, ty: ty, angle: ang, logScale: ls), around: center)
                blendedShear = hermiteCubic(
                    pPrev: warps[low - 1].rollingShutterShear,
                    p0: w0.rollingShutterShear,
                    p1: w1.rollingShutterShear,
                    pNext: warps[high + 1].rollingShutterShear,
                    tPrev: tPrevS, t0: t0S, t1: t1S, tNext: tNextS, alpha: alpha
                )
            } else {
                let tx = s0.tx + (s1Raw.tx - s0.tx) * alpha
                let ty = s0.ty + (s1Raw.ty - s0.ty) * alpha
                let ang = s0.angle + (s1Angle - s0.angle) * alpha
                let ls = s0.logScale + (s1Raw.logScale - s0.logScale) * alpha
                blendedH = StabilisationMath.similarityMatrix(.init(tx: tx, ty: ty, angle: ang, logScale: ls), around: center)
                blendedShear = w0.rollingShutterShear + (w1.rollingShutterShear - w0.rollingShutterShear) * alpha
            }
        } else {
            blendedH = StabilisationMath.lerpHomography(w0.homography, w1.homography, t: alpha)
            blendedShear = w0.rollingShutterShear + (w1.rollingShutterShear - w0.rollingShutterShear) * alpha
        }

        return StabilisationFrameWarp(
            homography: blendedH,
            rollingShutterShear: blendedShear,
            zoom: w0.zoom,
            zoomCenter: w0.zoomCenter
        )
    }
}

extension StabilisationFrameWarp {
    /// Scales a warp computed in `fromExtent` pixels into `toExtent` pixels (e.g., for reduced preview proxies).
    public func scaled(from fromExtent: CGRect, to toExtent: CGRect) -> StabilisationFrameWarp {
        guard !isIdentity,
              fromExtent.width > 0, fromExtent.height > 0,
              toExtent.width > 0, toExtent.height > 0 else {
            return self
        }
        if abs(fromExtent.minX - toExtent.minX) < 1e-6,
           abs(fromExtent.minY - toExtent.minY) < 1e-6,
           abs(fromExtent.width - toExtent.width) < 1e-6,
           abs(fromExtent.height - toExtent.height) < 1e-6 {
            return self
        }
        let sx = Double(toExtent.width / fromExtent.width)
        let sy = Double(toExtent.height / fromExtent.height)
        // Map from `fromExtent` -> `toExtent`: p_to = toOrigin + diag(sx, sy) * (p_from - fromOrigin).
        let toTarget = StabilisationMath.translation(Double(toExtent.minX), Double(toExtent.minY))
            * StabilisationMath.scale(sx, sy)
            * StabilisationMath.translation(-Double(fromExtent.minX), -Double(fromExtent.minY))
        let fromTarget = StabilisationMath.translation(Double(fromExtent.minX), Double(fromExtent.minY))
            * StabilisationMath.scale(1 / sx, 1 / sy)
            * StabilisationMath.translation(-Double(toExtent.minX), -Double(toExtent.minY))
        let scaledH = StabilisationMath.normalizedHomography(toTarget * homography * fromTarget)
        let scaledCenter = CGPoint(
            x: toExtent.minX + (zoomCenter.x - fromExtent.minX) * CGFloat(sx),
            y: toExtent.minY + (zoomCenter.y - fromExtent.minY) * CGFloat(sy)
        )
        return StabilisationFrameWarp(
            homography: scaledH,
            rollingShutterShear: rollingShutterShear * sx,
            zoom: zoom,
            zoomCenter: scaledCenter
        )
    }
}

/// Shared matrix and similarity helpers for stabilisation math.
public enum StabilisationMath {
    public struct Similarity: Equatable, Sendable {
        public let tx: Double
        public let ty: Double
        public let angle: Double
        public let logScale: Double

        public init(tx: Double = 0, ty: Double = 0, angle: Double = 0, logScale: Double = 0) {
            self.tx = tx
            self.ty = ty
            self.angle = angle
            self.logScale = logScale
        }
    }

    public static func rows(
        _ a: Double, _ b: Double, _ c: Double,
        _ d: Double, _ e: Double, _ f: Double,
        _ g: Double = 0, _ h: Double = 0, _ i: Double = 1
    ) -> simd_double3x3 {
        simd_double3x3(rows: [SIMD3(a, b, c), SIMD3(d, e, f), SIMD3(g, h, i)])
    }

    public static func translation(_ tx: Double, _ ty: Double) -> simd_double3x3 {
        rows(1, 0, tx, 0, 1, ty)
    }

    public static func scale(_ sx: Double, _ sy: Double) -> simd_double3x3 {
        rows(sx, 0, 0, 0, sy, 0)
    }

    public static func similarityMatrix(_ s: Similarity) -> simd_double3x3 {
        let sc = exp(s.logScale)
        let c = sc * cos(s.angle)
        let sn = sc * sin(s.angle)
        return rows(c, -sn, s.tx, sn, c, s.ty)
    }

    public static func similarityMatrix(_ s: Similarity, around center: CGPoint) -> simd_double3x3 {
        let cx = Double(center.x)
        let cy = Double(center.y)
        return translation(cx, cy) * similarityMatrix(s) * translation(-cx, -cy)
    }

    /// Normalizes a 3x3 homography so `m22 == 1` (falling back to identity if degenerate).
    public static func normalizedHomography(_ m: simd_double3x3) -> simd_double3x3 {
        let w = m.columns.2.z
        guard w.isFinite, abs(w) > 1e-12 else { return matrix_identity_double3x3 }
        let scaled = m * (1.0 / w)
        return isFiniteMatrix(scaled) ? scaled : matrix_identity_double3x3
    }

    /// Extracts centered similarity `(tx, ty, angle, logScale)` from a matrix expressed around `(0, 0)`.
    public static func decomposeSimilarity(_ centered: simd_double3x3) -> Similarity {
        let m = normalizedHomography(centered)
        let a = m.columns.0.x
        let b = m.columns.1.x
        let tx = m.columns.2.x
        let c = m.columns.0.y
        let d = m.columns.1.y
        let ty = m.columns.2.y
        let angle = atan2(c - b, a + d)
        let det = a * d - b * c
        let linearScale: Double
        if det.isFinite, det > 1e-8 {
            linearScale = sqrt(det)
        } else {
            let avg = 0.5 * (hypot(a, c) + hypot(b, d))
            linearScale = avg.isFinite && avg > 1e-4 ? avg : 1.0
        }
        let logScale = log(max(1e-4, linearScale))
        return Similarity(
            tx: tx.isFinite ? tx : 0,
            ty: ty.isFinite ? ty : 0,
            angle: angle.isFinite ? angle : 0,
            logScale: logScale.isFinite ? logScale : 0
        )
    }

    public static func isFiniteMatrix(_ m: simd_double3x3) -> Bool {
        let c0 = m.columns.0, c1 = m.columns.1, c2 = m.columns.2
        return c0.x.isFinite && c0.y.isFinite && c0.z.isFinite &&
            c1.x.isFinite && c1.y.isFinite && c1.z.isFinite &&
            c2.x.isFinite && c2.y.isFinite && c2.z.isFinite
    }

    public static func project(_ m: simd_double3x3, _ p: CGPoint) -> CGPoint? {
        let v = m * SIMD3(Double(p.x), Double(p.y), 1)
        guard v.x.isFinite, v.y.isFinite, v.z.isFinite, abs(v.z) > 1e-9 else { return nil }
        return CGPoint(x: v.x / v.z, y: v.y / v.z)
    }

    public static func lerpHomography(_ a: simd_double3x3, _ b: simd_double3x3, t: Double) -> simd_double3x3 {
        let s = 1.0 - t
        let blended = simd_double3x3(
            a.columns.0 * s + b.columns.0 * t,
            a.columns.1 * s + b.columns.1 * t,
            a.columns.2 * s + b.columns.2 * t
        )
        return normalizedHomography(blended)
    }

    public static func isWellConditioned(
        _ homography: simd_double3x3,
        in extent: CGRect,
        detRange: ClosedRange<Double> = 0.6...1.6,
        minW: Double = 0.2,
        maxCornerShiftFraction: Double = 0.35
    ) -> Bool {
        let h = normalizedHomography(homography)
        guard isFiniteMatrix(h) else { return false }
        let det = h.determinant
        guard det.isFinite, detRange.contains(det) else { return false }
        let diag = hypot(Double(extent.width), Double(extent.height))
        guard diag.isFinite, diag > 0 else { return false }
        let maxShift = diag * maxCornerShiftFraction
        let corners = [
            CGPoint(x: extent.minX, y: extent.minY),
            CGPoint(x: extent.maxX, y: extent.minY),
            CGPoint(x: extent.maxX, y: extent.maxY),
            CGPoint(x: extent.minX, y: extent.maxY),
        ]
        for corner in corners {
            let v = h * SIMD3(Double(corner.x), Double(corner.y), 1)
            guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.z > minW else { return false }
            let dx = v.x / v.z - Double(corner.x)
            let dy = v.y / v.z - Double(corner.y)
            guard hypot(dx, dy) <= maxShift else { return false }
        }
        return true
    }
}
