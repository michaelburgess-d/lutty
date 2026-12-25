import Foundation
import simd

/// Describes the reference frame a `ShotMatchLayer` was computed against.
public struct ShotMatchReference: Codable, Equatable, Hashable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
        case graded
        case source
        /// Its light and colour with Auto and adjustments, before its look. For files that all have the same look.
        case light
    }

    public var path: String?
    public var frameTime: Double? {
        didSet {
            if let value = frameTime, !value.isFinite || value < 0 {
                frameTime = value.isFinite ? 0 : nil
            }
        }
    }
    public var referenceMode: Mode
    public var sourceSummary: String?
    public var facesDetected: Int {
        didSet {
            if facesDetected < 0 { facesDetected = 0 }
        }
    }
    /// Optional count of Vision faces detected in the target when computed (`nil` for older saved layers).
    public var targetFacesDetected: Int? {
        didSet {
            if let value = targetFacesDetected, value < 0 { targetFacesDetected = 0 }
        }
    }
    /// Optional canonical hash of the reference grade when computed in `.graded` mode (used for stale detection).
    public var referenceGradeHash: String?
    /// Optional timeline `Section.id` when the reference targets a specific shot in a multi-shot clip.
    public var shotSectionID: UUID?

    public init(
        path: String? = nil,
        frameTime: Double? = nil,
        referenceMode: Mode = .graded,
        sourceSummary: String? = nil,
        facesDetected: Int = 0,
        targetFacesDetected: Int? = nil,
        referenceGradeHash: String? = nil,
        shotSectionID: UUID? = nil
    ) {
        self.path = path
        if let frameTime, frameTime.isFinite {
            self.frameTime = max(0, frameTime)
        } else {
            self.frameTime = nil
        }
        self.referenceMode = referenceMode
        self.sourceSummary = sourceSummary
        self.facesDetected = max(0, facesDetected)
        self.targetFacesDetected = targetFacesDetected.map { max(0, $0) }
        self.referenceGradeHash = referenceGradeHash
        self.shotSectionID = shotSectionID
    }

    private enum CodingKeys: String, CodingKey {
        case path, frameTime, referenceMode, sourceSummary, facesDetected, targetFacesDetected, referenceGradeHash, shotSectionID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = try container.decodeIfPresent(String.self, forKey: .path)
        let frameTime = try container.decodeIfPresent(Double.self, forKey: .frameTime)
        let mode = try container.decodeIfPresent(Mode.self, forKey: .referenceMode) ?? .graded
        let summary = try container.decodeIfPresent(String.self, forKey: .sourceSummary)
        let faces = try container.decodeIfPresent(Int.self, forKey: .facesDetected) ?? 0
        let targetFaces = try container.decodeIfPresent(Int.self, forKey: .targetFacesDetected)
        let gradeHash = try container.decodeIfPresent(String.self, forKey: .referenceGradeHash)
        let shotSectionID = try container.decodeIfPresent(UUID.self, forKey: .shotSectionID)
        self.init(
            path: path,
            frameTime: frameTime,
            referenceMode: mode,
            sourceSummary: summary,
            facesDetected: faces,
            targetFacesDetected: targetFaces,
            referenceGradeHash: gradeHash,
            shotSectionID: shotSectionID
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(path, forKey: .path)
        try container.encodeIfPresent(frameTime, forKey: .frameTime)
        try container.encode(referenceMode, forKey: .referenceMode)
        try container.encodeIfPresent(sourceSummary, forKey: .sourceSummary)
        if facesDetected > 0 {
            try container.encode(facesDetected, forKey: .facesDetected)
        }
        try container.encodeIfPresent(targetFacesDetected, forKey: .targetFacesDetected)
        try container.encodeIfPresent(referenceGradeHash, forKey: .referenceGradeHash)
        try container.encodeIfPresent(shotSectionID, forKey: .shotSectionID)
    }
}

/// Controls how `ShotMatcher` resolves `ShotMatchOptions.skinAware` during a solve.
public enum ShotMatchSkinAwareMode: String, Codable, Equatable, Hashable, Sendable {
    /// Automatically enable Skin-Aware when Vision detects a face in either frame (or when `options.skinAware` is explicitly true); off on face-free scenes.
    case auto
    /// Always enable Skin-Aware (using Vision face regions when found, else render-time Oklab hue-prior protection).
    case on
    /// Always disable Skin-Aware, even when Vision detects faces.
    case off
}

/// User-facing blend and protection controls for a `ShotMatchLayer`.
public struct ShotMatchOptions: Codable, Equatable, Hashable, Sendable {
    public static let strengthRange: ClosedRange<Double> = 0...1.5
    public static let unitRange: ClosedRange<Double> = 0...1

    public var strength: Double {
        didSet { strength = Self.clamp(strength, to: Self.strengthRange, fallback: 1) }
    }
    public var toneStrength: Double {
        didSet { toneStrength = Self.clamp(toneStrength, to: Self.unitRange, fallback: 1) }
    }
    public var colorStrength: Double {
        didSet { colorStrength = Self.clamp(colorStrength, to: Self.unitRange, fallback: 1) }
    }
    public var skinAware: Bool
    public var skinProtection: Double {
        didSet { skinProtection = Self.clamp(skinProtection, to: Self.unitRange, fallback: 0.65) }
    }
    public var enabled: Bool

    public init(
        strength: Double = 1.0,
        toneStrength: Double = 1.0,
        colorStrength: Double = 1.0,
        skinAware: Bool = false,
        skinProtection: Double = 0.65,
        enabled: Bool = true
    ) {
        self.strength = Self.clamp(strength, to: Self.strengthRange, fallback: 1.0)
        self.toneStrength = Self.clamp(toneStrength, to: Self.unitRange, fallback: 1.0)
        self.colorStrength = Self.clamp(colorStrength, to: Self.unitRange, fallback: 1.0)
        self.skinAware = skinAware
        self.skinProtection = Self.clamp(skinProtection, to: Self.unitRange, fallback: 0.65)
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case strength, toneStrength, colorStrength, skinAware, skinProtection, enabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 1.0
        let toneStrength = try container.decodeIfPresent(Double.self, forKey: .toneStrength) ?? 1.0
        let colorStrength = try container.decodeIfPresent(Double.self, forKey: .colorStrength) ?? 1.0
        let skinAware = try container.decodeIfPresent(Bool.self, forKey: .skinAware) ?? false
        let skinProtection = try container.decodeIfPresent(Double.self, forKey: .skinProtection) ?? 0.65
        let enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.init(
            strength: strength,
            toneStrength: toneStrength,
            colorStrength: colorStrength,
            skinAware: skinAware,
            skinProtection: skinProtection,
            enabled: enabled
        )
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

/// Per-tonal-zone (shadows, midtones, highlights) Oklab `(a, b)` MKL chroma transfer parameters
/// for split-toning preservation in `ShotMatchParameters`.
public struct ShotMatchSplitToneZones: Codable, Equatable, Hashable, Sendable {
    public struct Zone: Codable, Equatable, Hashable, Sendable {
        /// Row-major 2x2 Oklab `(a, b)` MKL matrix `[m00, m01, m10, m11]`.
        public var mklMatrix: [Double] {
            didSet { mklMatrix = ShotMatchParameters.sanitizeMKLMatrix(mklMatrix) }
        }
        /// Source (post-EV/WB target) zone Oklab `(a, b)` mean `[a, b]`.
        public var meanSrcAB: [Double] {
            didSet { meanSrcAB = ShotMatchParameters.sanitizeAB(meanSrcAB) }
        }
        /// Reference zone Oklab `(a, b)` mean `[a, b]`.
        public var meanRefAB: [Double] {
            didSet { meanRefAB = ShotMatchParameters.sanitizeAB(meanRefAB) }
        }

        public init(
            mklMatrix: [Double] = ShotMatchParameters.identityMKLMatrix,
            meanSrcAB: [Double] = [0, 0],
            meanRefAB: [Double] = [0, 0]
        ) {
            self.mklMatrix = ShotMatchParameters.sanitizeMKLMatrix(mklMatrix)
            self.meanSrcAB = ShotMatchParameters.sanitizeAB(meanSrcAB)
            self.meanRefAB = ShotMatchParameters.sanitizeAB(meanRefAB)
        }

        public static let identity = Zone()

        public func hasColorEffect(eps: Double = 1e-6) -> Bool {
            for i in 0..<4 {
                if abs(mklMatrix[i] - ShotMatchParameters.identityMKLMatrix[i]) > eps { return true }
            }
            if abs(meanSrcAB[0] - meanRefAB[0]) > eps || abs(meanSrcAB[1] - meanRefAB[1]) > eps {
                return true
            }
            return false
        }

        public var isIdentity: Bool { !hasColorEffect() }

        private enum CodingKeys: String, CodingKey {
            case mklMatrix, meanSrcAB, meanRefAB
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                mklMatrix: try container.decodeIfPresent([Double].self, forKey: .mklMatrix) ?? ShotMatchParameters.identityMKLMatrix,
                meanSrcAB: try container.decodeIfPresent([Double].self, forKey: .meanSrcAB) ?? [0, 0],
                meanRefAB: try container.decodeIfPresent([Double].self, forKey: .meanRefAB) ?? [0, 0]
            )
        }
    }

    public var shadows: Zone
    public var midtones: Zone
    public var highlights: Zone

    public init(
        shadows: Zone = .identity,
        midtones: Zone = .identity,
        highlights: Zone = .identity
    ) {
        self.shadows = shadows
        self.midtones = midtones
        self.highlights = highlights
    }

    public static let identity = ShotMatchSplitToneZones()

    public func hasColorEffect(eps: Double = 1e-6) -> Bool {
        shadows.hasColorEffect(eps: eps)
            || midtones.hasColorEffect(eps: eps)
            || highlights.hasColorEffect(eps: eps)
    }

    public var isIdentity: Bool { !hasColorEffect() }

    /// Smooth Oklab `L` partition-of-unity tonal zone weights `(wS, wM, wH)` with `wS + wM + wH == 1`.
    public static func zoneWeights(lightness l: Double) -> (shadows: Double, midtones: Double, highlights: Double) {
        let wS = 1.0 - smoothstep(0.18, 0.45, l)
        let wH = smoothstep(0.55, 0.82, l)
        let wM = max(0.0, 1.0 - wS - wH)
        return (wS, wM, wH)
    }

    static func zoneWeights(lightness l: Float) -> (shadows: Float, midtones: Float, highlights: Float) {
        let wS: Float = 1.0 - smoothstepF(0.18, 0.45, l)
        let wH: Float = smoothstepF(0.55, 0.82, l)
        let wM: Float = max(0.0, 1.0 - wS - wH)
        return (wS, wM, wH)
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private static func smoothstepF(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(Float(1.0), max(Float(0.0), (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
}

/// Editable numerical parameters of a computed shot match.
///
/// Computed baseline fields hold the solver output; `exposureEVDelta`, `warmthDelta`, `tintDelta`,
/// and `contrastDelta` hold user fine-tune offsets so inline resets return cleanly to the solved match.
/// `contrast` uses Lutty's `PictureAdjustments` normalized `-1...1` basis; `warmth` and `tint` use the
/// widened `-2...2` white-balance basis so strong tungsten-to-daylight shifts resolve without clamping.
public struct ShotMatchParameters: Codable, Equatable, Hashable, Sendable {
    public static let exposureRange: ClosedRange<Double> = -3.5...3.5
    public static let effectiveExposureRange: ClosedRange<Double> = -4.0...4.0
    /// Delta range spanning any baseline in `exposureRange` to any target in `effectiveExposureRange`.
    public static let exposureDeltaRange: ClosedRange<Double> = -7.5...7.5
    public static let bipolarRange: ClosedRange<Double> = -1.0...1.0
    public static let whiteBalanceBaselineRange: ClosedRange<Double> = -2.0...2.0
    public static let effectiveWhiteBalanceRange: ClosedRange<Double> = -2.0...2.0
    /// Delta range spanning any baseline in `whiteBalanceBaselineRange` to any target in `effectiveWhiteBalanceRange`.
    public static let whiteBalanceDeltaRange: ClosedRange<Double> = -4.0...4.0
    /// Delta range spanning any baseline in `bipolarRange` to any target in `bipolarRange`.
    public static let contrastDeltaRange: ClosedRange<Double> = -2.0...2.0
    public static let chromaMeanRange: ClosedRange<Double> = -0.5...0.5
    public static let toneCurveKnotCount = 7
    public static let toneCurveKnotPositions: [Double] = (0..<7).map { Double($0) / 6.0 }
    public static let identityToneCurveL: [Double] = toneCurveKnotPositions
    public static let identityMKLMatrix: [Double] = [1, 0, 0, 1]
    public static let defaultSkinCenterLab: [Double] = [0.65, 0.065, 0.055]
    public static let toneCurveSlopeRange: ClosedRange<Double> = 0.35...2.8
    public static let mklEigenvalueRange: ClosedRange<Double> = 0.0...2.2
    public static let mklRelativeRegularization: Double = 0.02
    public static let mklRegularizationFloor: Double = 1e-7
    public static let mklDegenerateTraceThreshold: Double = 1e-5

    // Computed baseline parameters
    public var exposureEV: Double {
        didSet { exposureEV = Self.clamp(exposureEV, to: Self.exposureRange) }
    }
    public var warmth: Double {
        didSet { warmth = Self.clamp(warmth, to: Self.whiteBalanceBaselineRange) }
    }
    public var tint: Double {
        didSet { tint = Self.clamp(tint, to: Self.whiteBalanceBaselineRange) }
    }
    public var contrast: Double {
        didSet { contrast = Self.clamp(contrast, to: Self.bipolarRange) }
    }
    /// Seven Oklab lightness output values at uniform input knots `[0, 1/6, 2/6, 3/6, 4/6, 5/6, 1]`.
    public var toneCurveL: [Double] {
        didSet { toneCurveL = Self.sanitizeToneCurve(toneCurveL) }
    }
    /// Row-major 2x2 Oklab `(a, b)` MKL matrix `[m00, m01, m10, m11]`.
    public var mklMatrix: [Double] {
        didSet { mklMatrix = Self.sanitizeMKLMatrix(mklMatrix) }
    }
    /// Source (post-EV/WB target) Oklab `(a, b)` mean `[a, b]`.
    public var meanSrcAB: [Double] {
        didSet { meanSrcAB = Self.sanitizeAB(meanSrcAB) }
    }
    /// Reference Oklab `(a, b)` mean `[a, b]`.
    public var meanRefAB: [Double] {
        didSet { meanRefAB = Self.sanitizeAB(meanRefAB) }
    }
    /// Optional 3-zone (shadows, midtones, highlights) Oklab MKL split-toning parameters.
    /// Omitted from JSON when `nil` so legacy recipes and workflows stay backward-compatible.
    public var splitToneZones: ShotMatchSplitToneZones?
    /// Skin locus centre in Oklab `[L, a, b]`.
    public var skinCenterLab: [Double] {
        didSet { skinCenterLab = Self.sanitizeSkinCenter(skinCenterLab) }
    }
    /// Confidence/presence of skin weighting observed during the solve (`0...1`).
    public var skinWeight: Double {
        didSet { skinWeight = Self.clamp(skinWeight, to: 0...1) }
    }

    // User fine-tune deltas layered on top of computed baseline
    public var exposureEVDelta: Double {
        didSet { exposureEVDelta = Self.clamp(exposureEVDelta, to: Self.exposureDeltaRange) }
    }
    public var warmthDelta: Double {
        didSet { warmthDelta = Self.clamp(warmthDelta, to: Self.whiteBalanceDeltaRange) }
    }
    public var tintDelta: Double {
        didSet { tintDelta = Self.clamp(tintDelta, to: Self.whiteBalanceDeltaRange) }
    }
    public var contrastDelta: Double {
        didSet { contrastDelta = Self.clamp(contrastDelta, to: Self.contrastDeltaRange) }
    }

    public init(
        exposureEV: Double = 0,
        warmth: Double = 0,
        tint: Double = 0,
        contrast: Double = 0,
        toneCurveL: [Double] = ShotMatchParameters.identityToneCurveL,
        mklMatrix: [Double] = ShotMatchParameters.identityMKLMatrix,
        meanSrcAB: [Double] = [0, 0],
        meanRefAB: [Double] = [0, 0],
        splitToneZones: ShotMatchSplitToneZones? = nil,
        skinCenterLab: [Double] = ShotMatchParameters.defaultSkinCenterLab,
        skinWeight: Double = 0,
        exposureEVDelta: Double = 0,
        warmthDelta: Double = 0,
        tintDelta: Double = 0,
        contrastDelta: Double = 0
    ) {
        self.exposureEV = Self.clamp(exposureEV, to: Self.exposureRange)
        self.warmth = Self.clamp(warmth, to: Self.whiteBalanceBaselineRange)
        self.tint = Self.clamp(tint, to: Self.whiteBalanceBaselineRange)
        self.contrast = Self.clamp(contrast, to: Self.bipolarRange)
        self.toneCurveL = Self.sanitizeToneCurve(toneCurveL)
        self.mklMatrix = Self.sanitizeMKLMatrix(mklMatrix)
        self.meanSrcAB = Self.sanitizeAB(meanSrcAB)
        self.meanRefAB = Self.sanitizeAB(meanRefAB)
        self.splitToneZones = splitToneZones
        self.skinCenterLab = Self.sanitizeSkinCenter(skinCenterLab)
        self.skinWeight = Self.clamp(skinWeight, to: 0...1)
        self.exposureEVDelta = Self.clamp(exposureEVDelta, to: Self.exposureDeltaRange)
        self.warmthDelta = Self.clamp(warmthDelta, to: Self.whiteBalanceDeltaRange)
        self.tintDelta = Self.clamp(tintDelta, to: Self.whiteBalanceDeltaRange)
        self.contrastDelta = Self.clamp(contrastDelta, to: Self.contrastDeltaRange)
    }

    public static let identity = ShotMatchParameters()

    public var effectiveExposureEV: Double {
        get { Self.clamp(exposureEV + exposureEVDelta, to: Self.effectiveExposureRange) }
        set {
            let clamped = Self.clamp(newValue, to: Self.effectiveExposureRange)
            exposureEVDelta = clamped - exposureEV
        }
    }

    public var effectiveWarmth: Double {
        get { Self.clamp(warmth + warmthDelta, to: Self.effectiveWhiteBalanceRange) }
        set {
            let clamped = Self.clamp(newValue, to: Self.effectiveWhiteBalanceRange)
            warmthDelta = clamped - warmth
        }
    }

    public var effectiveTint: Double {
        get { Self.clamp(tint + tintDelta, to: Self.effectiveWhiteBalanceRange) }
        set {
            let clamped = Self.clamp(newValue, to: Self.effectiveWhiteBalanceRange)
            tintDelta = clamped - tint
        }
    }

    public var effectiveContrast: Double {
        get { Self.clamp(contrast + contrastDelta, to: Self.bipolarRange) }
        set {
            let clamped = Self.clamp(newValue, to: Self.bipolarRange)
            contrastDelta = clamped - contrast
        }
    }

    public var hasFineTune: Bool {
        exposureEVDelta != 0 || warmthDelta != 0 || tintDelta != 0 || contrastDelta != 0
    }

    public mutating func resetFineTune() {
        exposureEVDelta = 0
        warmthDelta = 0
        tintDelta = 0
        contrastDelta = 0
    }

    /// True when the tone component (exposure, contrast, or lightness curve) is non-identity.
    func hasToneEffect(eps: Double = 1e-6) -> Bool {
        if abs(effectiveExposureEV) >= eps { return true }
        return hasPostSceneToneEffect(eps: eps)
    }

    /// True when the post-scene tone component (contrast or Oklab lightness curve, excluding scene EV) is non-identity.
    func hasPostSceneToneEffect(eps: Double = 1e-6) -> Bool {
        if abs(effectiveContrast) >= eps { return true }
        for i in 0..<Self.toneCurveKnotCount {
            if abs(toneCurveL[i] - Self.identityToneCurveL[i]) > eps { return true }
        }
        return false
    }

    /// True when the colour component (white balance or Oklab MKL chroma) is non-identity.
    func hasColorEffect(eps: Double = 1e-6) -> Bool {
        if abs(effectiveWarmth) >= eps || abs(effectiveTint) >= eps { return true }
        return hasPostSceneColorEffect(eps: eps)
    }

    /// True when the post-scene colour component (Oklab MKL chroma, excluding scene WB) is non-identity.
    func hasPostSceneColorEffect(eps: Double = 1e-6) -> Bool {
        if let splitToneZones {
            return splitToneZones.hasColorEffect(eps: eps)
        }
        for i in 0..<4 {
            if abs(mklMatrix[i] - Self.identityMKLMatrix[i]) > eps { return true }
        }
        if abs(meanSrcAB[0] - meanRefAB[0]) > eps || abs(meanSrcAB[1] - meanRefAB[1]) > eps {
            return true
        }
        return false
    }

    /// True when applying these parameters performs a no-op within numerical tolerance.
    public var isIdentity: Bool {
        !hasToneEffect() && !hasColorEffect()
    }

    /// Luma-normalized linear RGB white-balance gains in the exact `PictureAdjustments.whiteBalanceGains` basis.
    public static func whiteBalanceGains(warmth: Double, tint: Double) -> SIMD3<Float> {
        let w = Float(Self.clamp(warmth, to: Self.effectiveWhiteBalanceRange))
        let m = Float(Self.clamp(tint, to: Self.effectiveWhiteBalanceRange))
        let raw = SIMD3(1 + 0.20 * w, 1, 1 - 0.22 * w)
            * SIMD3(1 + 0.20 * m, 1 - 0.08 * m, 1 + 0.20 * m)
        let luma = 0.2126 * raw.x + 0.7152 * raw.y + 0.0722 * raw.z
        guard luma.isFinite, luma > 1e-5 else { return .one }
        return raw / luma
    }

    public var effectiveWhiteBalanceGains: SIMD3<Float> {
        Self.whiteBalanceGains(warmth: effectiveWarmth, tint: effectiveTint)
    }

    private enum CodingKeys: String, CodingKey {
        case exposureEV, warmth, tint, contrast
        case toneCurveL, mklMatrix, meanSrcAB, meanRefAB, splitToneZones, skinCenterLab, skinWeight
        case exposureEVDelta, warmthDelta, tintDelta, contrastDelta
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            exposureEV: try container.decodeIfPresent(Double.self, forKey: .exposureEV) ?? 0,
            warmth: try container.decodeIfPresent(Double.self, forKey: .warmth) ?? 0,
            tint: try container.decodeIfPresent(Double.self, forKey: .tint) ?? 0,
            contrast: try container.decodeIfPresent(Double.self, forKey: .contrast) ?? 0,
            toneCurveL: try container.decodeIfPresent([Double].self, forKey: .toneCurveL) ?? Self.identityToneCurveL,
            mklMatrix: try container.decodeIfPresent([Double].self, forKey: .mklMatrix) ?? Self.identityMKLMatrix,
            meanSrcAB: try container.decodeIfPresent([Double].self, forKey: .meanSrcAB) ?? [0, 0],
            meanRefAB: try container.decodeIfPresent([Double].self, forKey: .meanRefAB) ?? [0, 0],
            splitToneZones: try container.decodeIfPresent(ShotMatchSplitToneZones.self, forKey: .splitToneZones),
            skinCenterLab: try container.decodeIfPresent([Double].self, forKey: .skinCenterLab) ?? Self.defaultSkinCenterLab,
            skinWeight: try container.decodeIfPresent(Double.self, forKey: .skinWeight) ?? 0,
            exposureEVDelta: try container.decodeIfPresent(Double.self, forKey: .exposureEVDelta) ?? 0,
            warmthDelta: try container.decodeIfPresent(Double.self, forKey: .warmthDelta) ?? 0,
            tintDelta: try container.decodeIfPresent(Double.self, forKey: .tintDelta) ?? 0,
            contrastDelta: try container.decodeIfPresent(Double.self, forKey: .contrastDelta) ?? 0
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(exposureEV, forKey: .exposureEV)
        try container.encode(warmth, forKey: .warmth)
        try container.encode(tint, forKey: .tint)
        if contrast != 0 { try container.encode(contrast, forKey: .contrast) }
        try container.encode(toneCurveL, forKey: .toneCurveL)
        try container.encode(mklMatrix, forKey: .mklMatrix)
        try container.encode(meanSrcAB, forKey: .meanSrcAB)
        try container.encode(meanRefAB, forKey: .meanRefAB)
        try container.encodeIfPresent(splitToneZones, forKey: .splitToneZones)
        if skinWeight > 0 || skinCenterLab != Self.defaultSkinCenterLab {
            try container.encode(skinCenterLab, forKey: .skinCenterLab)
        }
        if skinWeight > 0 { try container.encode(skinWeight, forKey: .skinWeight) }
        if exposureEVDelta != 0 { try container.encode(exposureEVDelta, forKey: .exposureEVDelta) }
        if warmthDelta != 0 { try container.encode(warmthDelta, forKey: .warmthDelta) }
        if tintDelta != 0 { try container.encode(tintDelta, forKey: .tintDelta) }
        if contrastDelta != 0 { try container.encode(contrastDelta, forKey: .contrastDelta) }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return 0 }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    private static func sanitizeToneCurve(_ values: [Double]) -> [Double] {
        guard values.count == toneCurveKnotCount, values.allSatisfy(\.isFinite) else {
            return identityToneCurveL
        }
        return ShotMatchPCHIP.enforceSlopeBounds(
            x: toneCurveKnotPositions,
            y: values.map { min(1, max(0, $0)) },
            slopeRange: toneCurveSlopeRange
        )
    }

    static func sanitizeMKLMatrix(_ values: [Double]) -> [Double] {
        guard values.count == 4, values.allSatisfy(\.isFinite) else {
            return identityMKLMatrix
        }
        // Keep matrices finite and bounded; symmetric matrices clamp eigenvalues safely.
        let m = ShotMatchMatrix2x2(m00: values[0], m01: values[1], m10: values[2], m11: values[3])
        if abs(m.m01 - m.m10) < 1e-4 {
            let clamped = m.symmetrized().clampingEigenvalues(to: mklEigenvalueRange)
            return clamped.rowMajor
        }
        return values.map { min(3.0, max(-3.0, $0)) }
    }

    static func sanitizeAB(_ values: [Double]) -> [Double] {
        guard values.count == 2, values.allSatisfy(\.isFinite) else {
            return [0, 0]
        }
        return [clamp(values[0], to: chromaMeanRange), clamp(values[1], to: chromaMeanRange)]
    }

    private static func sanitizeSkinCenter(_ values: [Double]) -> [Double] {
        guard values.count == 3, values.allSatisfy(\.isFinite) else {
            return defaultSkinCenterLab
        }
        return [
            min(1, max(0, values[0])),
            clamp(values[1], to: chromaMeanRange),
            clamp(values[2], to: chromaMeanRange),
        ]
    }
}

/// Editable, serializable Shot Match layer attached to a `Grade` or a per-shot `ShotGradeOverride`.
public struct ShotMatchLayer: Codable, Equatable, Hashable, Sendable {
    public var reference: ShotMatchReference
    public var parameters: ShotMatchParameters
    public var options: ShotMatchOptions

    public init(
        reference: ShotMatchReference = ShotMatchReference(),
        parameters: ShotMatchParameters = ShotMatchParameters(),
        options: ShotMatchOptions = ShotMatchOptions()
    ) {
        self.reference = reference
        self.parameters = parameters
        self.options = options
    }

    /// This layer with its reference where `newPath` says it is now.
    func movingReference(_ newPath: (String) -> String?) -> ShotMatchLayer {
        guard let path = reference.path.flatMap(newPath) else { return self }
        var next = self
        next.reference.path = path
        return next
    }

    /// True when applying this layer has no visual effect and can be skipped cleanly.
    public var isIdentity: Bool {
        guard options.enabled, options.strength > 0 else { return true }
        let hasTone = options.toneStrength > 0 && parameters.hasToneEffect()
        let hasColor = options.colorStrength > 0 && parameters.hasColorEffect()
        return !hasTone && !hasColor
    }

    /// The strength the render uses. Match Light stays inside its limits, so it never goes past 100%.
    var renderStrength: Double {
        reference.referenceMode == .light ? min(options.strength, 1) : options.strength
    }

    /// Convenience inverse of `isIdentity`.
    public var isEffective: Bool { !isIdentity }

    /// True when the post-scene Oklab pass (tone curve, contrast, MKL chroma) has a non-identity effect.
    var hasPostSceneEffect: Bool {
        guard options.enabled, options.strength > 0 else { return false }
        let hasTone = options.toneStrength > 0 && parameters.hasPostSceneToneEffect()
        let hasColor = options.colorStrength > 0 && parameters.hasPostSceneColorEffect()
        return hasTone || hasColor
    }

    /// Linear scene-light EV and white-balance gains applied ahead of the scene rendering curve on `rendersScene` inputs.
    /// Scaled smoothly by `strength`, `toneStrength`, and `colorStrength` so `strength == 0` is exact `.one`.
    var sceneReferredGains: SIMD3<Float> {
        guard options.enabled, options.strength > 0 else { return .one }
        let eps = 1e-6
        let evGain: Float
        if options.toneStrength > 0 && abs(parameters.effectiveExposureEV) >= eps {
            evGain = Float(exp2(parameters.effectiveExposureEV * options.toneStrength * renderStrength))
        } else {
            evGain = 1
        }
        let wbGains: SIMD3<Float>
        if options.colorStrength > 0 && (abs(parameters.effectiveWarmth) >= eps || abs(parameters.effectiveTint) >= eps) {
            let fullWB = parameters.effectiveWhiteBalanceGains
            let weight = Float(options.colorStrength * renderStrength)
            wbGains = SIMD3(
                pow(max(fullWB.x, 0.05), weight),
                pow(max(fullWB.y, 0.05), weight),
                pow(max(fullWB.z, 0.05), weight)
            )
        } else {
            wbGains = .one
        }
        return wbGains * evGain
    }

    private enum CodingKeys: String, CodingKey {
        case reference, parameters, options
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let reference = try container.decodeIfPresent(ShotMatchReference.self, forKey: .reference) ?? ShotMatchReference()
        let parameters = try container.decodeIfPresent(ShotMatchParameters.self, forKey: .parameters) ?? ShotMatchParameters()
        let options = try container.decodeIfPresent(ShotMatchOptions.self, forKey: .options) ?? ShotMatchOptions()
        self.init(reference: reference, parameters: parameters, options: options)
    }
}

/// Identifies a media source (still or video clip/frame/shot) for `ShotMatcher`.
public struct ShotMatchInput: Sendable {
    public let url: URL
    public let grade: Grade
    /// When set for video, samples that single edited timestamp; when nil, samples up to 5 frames across the clip or shot.
    public let frameTime: Double?
    /// Optional timeline `Section.id` scoping both per-shot grade resolution and multi-frame sampling.
    public let shotSectionID: UUID?

    public init(
        url: URL,
        grade: Grade = Grade(),
        frameTime: Double? = nil,
        shotSectionID: UUID? = nil
    ) {
        self.url = url
        self.grade = grade
        self.frameTime = frameTime
        self.shotSectionID = shotSectionID
    }
}

/// Limits and scene-similarity thresholds for Match Light (`.light` reference mode).
public enum ShotMatchLightLimits {
    /// Clouds or shade against sun are within ~1.5 stops; larger jumps mean different light, not drift.
    public static let maxExposureEV: Double = 1.5
    /// Covers camera auto white balance drift and sun-to-shade shifts without repainting the scene.
    public static let maxWarmth: Double = 0.6
    /// A grey object near grass picks up green bounce light, so tint is capped tightly.
    public static let maxTint: Double = 0.15

    /// Past 2.5 stops of raw exposure difference, the two pictures were not taken in the same light.
    public static let sceneMismatchExposureEV: Double = 2.5
    /// Past 1.2 warmth (tungsten against daylight), the illuminants belong to different scenes.
    public static let sceneMismatchWarmth: Double = 1.2
    /// Past 0.5 raw tint difference, neutral areas disagree too sharply to share the same light.
    public static let sceneMismatchTint: Double = 0.5
    /// At least a quarter of the two pictures' colour distributions must overlap after exposure and white balance.
    public static let minColourOverlap: Double = 0.25

    /// Shared reason reported by the app and CLI when Match Light leaves a file untouched.
    public static let differentSceneReason = "its scene is too different"
    /// Reported when there is nothing to compare, such as an all-black or blown-out picture.
    public static let nothingToCompareReason = "it has nothing to compare"
}

/// Full solver output including diagnostics (cache hit status, face counts, timing).
public struct ShotMatchResult: Sendable {
    public let layer: ShotMatchLayer
    public let targetFacesDetected: Int
    public let referenceFacesDetected: Int
    public let targetCacheHit: Bool
    public let referenceCacheHit: Bool
    public let elapsedMilliseconds: Double
    /// Non-nil when Match Light left this file untouched because its scene is too different.
    public let skippedReason: String?

    public init(
        layer: ShotMatchLayer,
        targetFacesDetected: Int,
        referenceFacesDetected: Int,
        targetCacheHit: Bool,
        referenceCacheHit: Bool,
        elapsedMilliseconds: Double,
        skippedReason: String? = nil
    ) {
        self.layer = layer
        self.targetFacesDetected = targetFacesDetected
        self.referenceFacesDetected = referenceFacesDetected
        self.targetCacheHit = targetCacheHit
        self.referenceCacheHit = referenceCacheHit
        self.elapsedMilliseconds = elapsedMilliseconds
        self.skippedReason = skippedReason
    }
}

// MARK: - Pure Math Helpers (internal, testable without images)

enum ShotMatchOklab {
    /// Linear Rec.709 RGB to Oklab `(L, a, b)`. Supports extended-range HDR (`> 1`) and negative wide-gamut values.
    static func linearToOklab(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let l = 0.4122214708 * rgb.x + 0.5363325363 * rgb.y + 0.0514459929 * rgb.z
        let m = 0.2119034982 * rgb.x + 0.6806995451 * rgb.y + 0.1073969566 * rgb.z
        let s = 0.0883024619 * rgb.x + 0.2817188376 * rgb.y + 0.6299787005 * rgb.z
        let l_ = cbrt(l)
        let m_ = cbrt(m)
        let s_ = cbrt(s)
        return SIMD3(
            0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    static func linearToOklab(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let d = linearToOklab(SIMD3<Double>(Double(rgb.x), Double(rgb.y), Double(rgb.z)))
        return SIMD3(Float(d.x), Float(d.y), Float(d.z))
    }

    /// Oklab `(L, a, b)` to linear Rec.709 RGB.
    static func oklabToLinear(_ lab: SIMD3<Double>) -> SIMD3<Double> {
        let l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
        let m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
        let s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_
        return SIMD3(
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    static func oklabToLinear(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let d = oklabToLinear(SIMD3<Double>(Double(lab.x), Double(lab.y), Double(lab.z)))
        return SIMD3(Float(d.x), Float(d.y), Float(d.z))
    }

    /// Linear Rec.709 luminance.
    static func luma(_ rgb: SIMD3<Double>) -> Double {
        0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
    }

    /// Linear Rec.709 RGB to CIE XYZ (D65).
    static func linearRGBToXYZ(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            0.4124564 * rgb.x + 0.3575761 * rgb.y + 0.1804375 * rgb.z,
            0.2126729 * rgb.x + 0.7151522 * rgb.y + 0.0721750 * rgb.z,
            0.0193339 * rgb.x + 0.1191920 * rgb.y + 0.9503041 * rgb.z
        )
    }

    /// CIE XYZ (D65) to Linear Rec.709 RGB.
    static func xyzToLinearRGB(_ xyz: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            3.2404542 * xyz.x - 1.5371385 * xyz.y - 0.4985314 * xyz.z,
            -0.9692660 * xyz.x + 1.8760108 * xyz.y + 0.0415560 * xyz.z,
            0.0556434 * xyz.x - 0.2040259 * xyz.y + 1.0572252 * xyz.z
        )
    }

    /// CIE XYZ to Bradford LMS cone responses.
    static func xyzToBradfordLMS(_ xyz: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            0.8951 * xyz.x + 0.2664 * xyz.y - 0.1614 * xyz.z,
            -0.7502 * xyz.x + 1.7135 * xyz.y + 0.0367 * xyz.z,
            0.0389 * xyz.x - 0.0685 * xyz.y + 1.0296 * xyz.z
        )
    }

    /// Bradford LMS cone responses to CIE XYZ.
    static func bradfordLMSToXYZ(_ lms: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            0.9869929 * lms.x - 0.1470543 * lms.y + 0.1599627 * lms.z,
            0.4323053 * lms.x + 0.5183603 * lms.y + 0.0492912 * lms.z,
            -0.0085287 * lms.x + 0.0400428 * lms.y + 0.9684867 * lms.z
        )
    }

    /// Estimates Lutty white-balance `(warmth, tint)` in `whiteBalanceBaselineRange` (`-2...2`) that adapt
    /// `sourceRGB` chromaticity toward `referenceRGB` using Bradford chromatic adaptation projected onto Lutty's WB basis.
    static func solveWhiteBalance(sourceRGB: SIMD3<Double>, referenceRGB: SIMD3<Double>) -> (warmth: Double, tint: Double) {
        let srcY = luma(sourceRGB)
        let refY = luma(referenceRGB)
        guard srcY.isFinite, refY.isFinite, srcY > 1e-5, refY > 1e-5 else { return (0, 0) }
        let srcNorm = simd_max(sourceRGB / srcY, SIMD3(repeating: 1e-4))
        let refNorm = simd_max(referenceRGB / refY, SIMD3(repeating: 1e-4))
        let srcLMS = simd_max(xyzToBradfordLMS(linearRGBToXYZ(srcNorm)), SIMD3(repeating: 1e-4))
        let refLMS = simd_max(xyzToBradfordLMS(linearRGBToXYZ(refNorm)), SIMD3(repeating: 1e-4))
        let lmsGain = refLMS / srcLMS
        // Apply the Bradford adaptation to D65 neutral white (1, 1, 1) to get equivalent Rec.709 channel gains.
        let whiteLMS = xyzToBradfordLMS(linearRGBToXYZ(SIMD3(1, 1, 1)))
        let adaptedWhite = simd_max(xyzToLinearRGB(bradfordLMSToXYZ(whiteLMS * lmsGain)), SIMD3(repeating: 1e-4))
        let redOverBlue = adaptedWhite.x / adaptedWhite.z
        let greenOverMagenta = adaptedWhite.y / (adaptedWhite.x * adaptedWhite.z).squareRoot()
        // Exact inverse of `PictureAdjustments.whiteBalanceGains` across `-2...2` (all factors >= 0.56):
        // R/B = (1 + 0.20 w) / (1 - 0.22 w) = redOverBlue
        // G/sqrt(R*B) = (1 - 0.08 m) / ((1 + 0.20 m) * sqrt((1 + 0.20 w)(1 - 0.22 w))) = greenOverMagenta
        // Multiply by sqrt((1 + 0.20 w)(1 - 0.22 w)) so warmth does not cross-couple into tint.
        let wbRange = ShotMatchParameters.whiteBalanceBaselineRange
        let rawWarmth = (redOverBlue - 1.0) / (0.20 + 0.22 * redOverBlue)
        let warmth = rawWarmth.isFinite ? min(wbRange.upperBound, max(wbRange.lowerBound, rawWarmth)) : 0
        let warmthCoupling = max(1e-4, (1.0 + 0.20 * warmth) * (1.0 - 0.22 * warmth)).squareRoot()
        let decoupledGreenOverMagenta = greenOverMagenta * warmthCoupling
        let rawTint = (1.0 - decoupledGreenOverMagenta) / (0.08 + 0.20 * decoupledGreenOverMagenta)
        let tint = rawTint.isFinite ? min(wbRange.upperBound, max(wbRange.lowerBound, rawTint)) : 0
        return (warmth, tint)
    }
}

/// Pure-Swift 2x2 matrix math for closed-form symmetric positive-definite MKL colour transfer.
struct ShotMatchMatrix2x2: Equatable, Sendable {
    var m00: Double
    var m01: Double
    var m10: Double
    var m11: Double

    static let identity = ShotMatchMatrix2x2(m00: 1, m01: 0, m10: 0, m11: 1)

    var rowMajor: [Double] { [m00, m01, m10, m11] }

    init(m00: Double, m01: Double, m10: Double, m11: Double) {
        self.m00 = m00
        self.m01 = m01
        self.m10 = m10
        self.m11 = m11
    }

    init(symmetric a: Double, b: Double, c: Double) {
        self.m00 = a
        self.m01 = b
        self.m10 = b
        self.m11 = c
    }

    func symmetrized() -> ShotMatchMatrix2x2 {
        let off = 0.5 * (m01 + m10)
        return ShotMatchMatrix2x2(m00: m00, m01: off, m10: off, m11: m11)
    }

    static func * (lhs: ShotMatchMatrix2x2, rhs: ShotMatchMatrix2x2) -> ShotMatchMatrix2x2 {
        ShotMatchMatrix2x2(
            m00: lhs.m00 * rhs.m00 + lhs.m01 * rhs.m10,
            m01: lhs.m00 * rhs.m01 + lhs.m01 * rhs.m11,
            m10: lhs.m10 * rhs.m00 + lhs.m11 * rhs.m10,
            m11: lhs.m10 * rhs.m01 + lhs.m11 * rhs.m11
        )
    }

    func apply(_ v: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(m00 * v.x + m01 * v.y, m10 * v.x + m11 * v.y)
    }

    var frobeniusNormFromIdentity: Double {
        let d00 = m00 - 1
        let d01 = m01
        let d10 = m10
        let d11 = m11 - 1
        return (d00 * d00 + d01 * d01 + d10 * d10 + d11 * d11).squareRoot()
    }

    /// Exact closed-form eigendecomposition for a symmetric 2x2 matrix (`lambda1 >= lambda2`).
    func symmetricEigen() -> (lambda1: Double, lambda2: Double, v1: SIMD2<Double>, v2: SIMD2<Double>) {
        let sym = symmetrized()
        let tr = sym.m00 + sym.m11
        let d = 0.5 * (sym.m00 - sym.m11)
        let b = sym.m01
        let r = hypot(d, b)
        let lambda1 = 0.5 * tr + r
        let lambda2 = 0.5 * tr - r
        if r <= 1e-15 {
            return (lambda1, lambda2, SIMD2(1, 0), SIMD2(0, 1))
        }
        let vx: Double
        let vy: Double
        if d >= 0 {
            vx = d + r
            vy = b
        } else {
            vx = b
            vy = r - d
        }
        let len = hypot(vx, vy)
        let v1 = len > 1e-15 ? SIMD2(vx / len, vy / len) : SIMD2(1, 0)
        let v2 = SIMD2(-v1.y, v1.x)
        return (lambda1, lambda2, v1, v2)
    }

    /// Applies scalar function `f` to the eigenvalues of a symmetric 2x2 matrix.
    func mapSymmetricEigenvalues(_ transform: (Double) -> Double) -> ShotMatchMatrix2x2 {
        let (l1, l2, v1, _) = symmetricEigen()
        let f1 = transform(l1)
        let f2 = transform(l2)
        let x2 = v1.x * v1.x
        let y2 = v1.y * v1.y
        let xy = v1.x * v1.y
        return ShotMatchMatrix2x2(
            symmetric: f1 * x2 + f2 * y2,
            b: (f1 - f2) * xy,
            c: f1 * y2 + f2 * x2
        )
    }

    /// Matrix square root of a symmetric positive-(semi)definite 2x2 matrix.
    func symmetricSquareRoot(floor: Double = 1e-12) -> ShotMatchMatrix2x2 {
        mapSymmetricEigenvalues { max(floor, $0).squareRoot() }
    }

    /// Inverse matrix square root of a symmetric positive-definite 2x2 matrix.
    func symmetricInverseSquareRoot(floor: Double = 1e-12) -> ShotMatchMatrix2x2 {
        mapSymmetricEigenvalues { 1.0 / max(floor, $0).squareRoot() }
    }

    /// Clamps eigenvalues of a symmetric 2x2 matrix into `range`.
    func clampingEigenvalues(to range: ClosedRange<Double>) -> ShotMatchMatrix2x2 {
        let sym = symmetrized()
        let (l1, l2, _, _) = sym.symmetricEigen()
        if range.contains(l1) && range.contains(l2) {
            return sym
        }
        return sym.mapSymmetricEigenvalues { min(range.upperBound, max(range.lowerBound, $0)) }
    }
}

/// Closed-form scale-adaptive regularized 2x2 Monge-Kantorovich Linear (MKL) colour transport solver.
enum ShotMatchMKL {
    /// Solves `T = A^(-1/2) (A^(1/2) B A^(1/2))^(1/2) A^(-1/2)` with trace-scaled regularization
    /// `A = Sigma_u + epsU*I`, `B = Sigma_v + epsV*I` (`eps = relative * trace + floor`), clamping the
    /// eigenvalues of `T` to `eigenvalueRange` and smoothly shrinking degenerate near-achromatic sources
    /// (`traceU < 1e-5`) toward identity so pure-grey sources never amplify noise.
    static func solve(
        sourceCovariance: ShotMatchMatrix2x2,
        referenceCovariance: ShotMatchMatrix2x2,
        relativeRegularization: Double = ShotMatchParameters.mklRelativeRegularization,
        regularizationFloor: Double = ShotMatchParameters.mklRegularizationFloor,
        eigenvalueRange: ClosedRange<Double> = ShotMatchParameters.mklEigenvalueRange
    ) -> ShotMatchMatrix2x2 {
        let srcSym = sourceCovariance.symmetrized()
        let refSym = referenceCovariance.symmetrized()
        let traceU = max(0, srcSym.m00) + max(0, srcSym.m11)
        let traceV = max(0, refSym.m00) + max(0, refSym.m11)
        let degenerateThreshold = ShotMatchParameters.mklDegenerateTraceThreshold
        if traceU < degenerateThreshold && traceV < degenerateThreshold {
            return .identity
        }
        let rel = max(0, relativeRegularization)
        let floorEps = max(1e-12, regularizationFloor)
        let epsU = rel * traceU + floorEps
        let epsV = rel * traceV + floorEps
        let a = ShotMatchMatrix2x2(symmetric: max(0, srcSym.m00) + epsU, b: srcSym.m01, c: max(0, srcSym.m11) + epsU)
        let b = ShotMatchMatrix2x2(symmetric: max(0, refSym.m00) + epsV, b: refSym.m01, c: max(0, refSym.m11) + epsV)
        let aHalf = a.symmetricSquareRoot(floor: 1e-12)
        let aInvHalf = a.symmetricInverseSquareRoot(floor: 1e-12)
        let inner = (aHalf * b * aHalf).symmetrized()
        let innerHalf = inner.symmetricSquareRoot(floor: 1e-12)
        let raw = (aInvHalf * innerHalf * aInvHalf).symmetrized()
        var clamped = raw.clampingEigenvalues(to: eigenvalueRange)
        if traceU < degenerateThreshold {
            let alpha = max(0, min(1, 1.0 - traceU / degenerateThreshold))
            let keep = 1.0 - alpha
            clamped = ShotMatchMatrix2x2(
                symmetric: keep * clamped.m00 + alpha,
                b: keep * clamped.m01,
                c: keep * clamped.m11 + alpha
            )
        }
        return clamped
    }
}

/// Monotone Fritsch-Carlson piecewise cubic Hermite (PCHIP) spline with bounded slopes and C1 HDR extrapolation.
struct ShotMatchPCHIP: Equatable, Sendable {
    let x: [Double]
    let y: [Double]
    let tangents: [Double]

    static let standardQuantiles: [Double] = [0.02, 0.10, 0.25, 0.50, 0.75, 0.90, 0.98]

    /// Fits a Fritsch-Carlson PCHIP spline through strictly increasing knots `(x, y)`.
    init(x: [Double], y: [Double], slopeRange: ClosedRange<Double>? = nil) {
        precondition(x.count == y.count && x.count >= 2)
        let n = x.count
        var cleanY = y
        if let slopeRange {
            cleanY = Self.enforceSlopeBounds(x: x, y: y, slopeRange: slopeRange)
        }
        var h = [Double](repeating: 0, count: n - 1)
        var d = [Double](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) {
            h[k] = max(1e-9, x[k + 1] - x[k])
            d[k] = (cleanY[k + 1] - cleanY[k]) / h[k]
        }

        var m = [Double](repeating: 0, count: n)
        if n == 2 {
            m[0] = d[0]
            m[1] = d[0]
        } else {
            for k in 1..<(n - 1) {
                if d[k - 1] * d[k] <= 0 {
                    m[k] = 0
                } else {
                    let w1 = 2 * h[k] + h[k - 1]
                    let w2 = h[k] + 2 * h[k - 1]
                    m[k] = (w1 + w2) / (w1 / d[k - 1] + w2 / d[k])
                }
            }
            m[0] = Self.endpointTangent(h0: h[0], h1: h[1], d0: d[0], d1: d[1])
            m[n - 1] = Self.endpointTangent(h0: h[n - 2], h1: h[n - 3], d0: d[n - 2], d1: d[n - 3])
        }

        if let slopeRange {
            for k in 0..<n {
                m[k] = min(slopeRange.upperBound, max(slopeRange.lowerBound, m[k]))
            }
        }

        // Fritsch-Carlson monotonicity circle condition: alpha^2 + beta^2 <= 9 guarantees zero overshoot.
        for k in 0..<(n - 1) {
            if abs(d[k]) < 1e-12 {
                m[k] = 0
                m[k + 1] = 0
            } else {
                let alpha = m[k] / d[k]
                let beta = m[k + 1] / d[k]
                let mag2 = alpha * alpha + beta * beta
                if mag2 > 9.0 {
                    let tau = 3.0 / mag2.squareRoot()
                    m[k] = tau * alpha * d[k]
                    m[k + 1] = tau * beta * d[k]
                }
            }
        }

        self.x = x
        self.y = cleanY
        self.tangents = m
    }

    /// Evaluates the spline at `xVal`, extrapolating linearly with endpoint tangents outside `[x.first, x.last]`.
    func evaluate(_ xVal: Double) -> Double {
        guard xVal.isFinite else { return 0 }
        let n = x.count
        if xVal <= x[0] {
            return y[0] + tangents[0] * (xVal - x[0])
        }
        if xVal >= x[n - 1] {
            return y[n - 1] + tangents[n - 1] * (xVal - x[n - 1])
        }
        var low = 0
        var high = n - 2
        while low < high {
            let mid = (low + high + 1) / 2
            if x[mid] <= xVal {
                low = mid
            } else {
                high = mid - 1
            }
        }
        let h = x[low + 1] - x[low]
        let t = (xVal - x[low]) / h
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2
        return h00 * y[low] + h10 * h * tangents[low] + h01 * y[low + 1] + h11 * h * tangents[low + 1]
    }

    /// Fits a 7-knot uniform Oklab `L` curve (`x = [0, 1/6, ..., 1]`) mapping `targetQuantiles` to `referenceQuantiles`.
    static func fitUniformToneCurve(
        targetQuantiles: [Double],
        referenceQuantiles: [Double],
        slopeRange: ClosedRange<Double> = ShotMatchParameters.toneCurveSlopeRange
    ) -> [Double] {
        guard targetQuantiles.count == referenceQuantiles.count, !targetQuantiles.isEmpty else {
            return ShotMatchParameters.identityToneCurveL
        }
        // Build monotonic raw knot table anchored at (0, 0) and (1, 1), merging tightly clustered target quantiles.
        var rawPairs: [(x: Double, y: Double)] = [(0, 0)]
        for (tx, ry) in zip(targetQuantiles, referenceQuantiles) where tx.isFinite && ry.isFinite {
            let cx = min(0.99, max(0.01, tx))
            let cy = min(1.0, max(0.0, ry))
            rawPairs.append((cx, cy))
        }
        rawPairs.append((1, 1))
        rawPairs.sort { $0.x < $1.x }

        // Merge interior knots closer than 0.02 in x so secants never blow up on flat/narrow-range images.
        var mergedX: [Double] = [0]
        var mergedY: [Double] = [0]
        var idx = 1
        let lastInterior = rawPairs.count - 1
        while idx < lastInterior {
            var sumX = rawPairs[idx].x
            var sumY = rawPairs[idx].y
            var count = 1.0
            while idx + 1 < lastInterior && rawPairs[idx + 1].x - (sumX / count) < 0.02 {
                idx += 1
                sumX += rawPairs[idx].x
                sumY += rawPairs[idx].y
                count += 1
            }
            let meanX = sumX / count
            let meanY = sumY / count
            if meanX > mergedX.last! + 0.015 && meanX < 0.985 {
                mergedX.append(meanX)
                mergedY.append(meanY)
            }
            idx += 1
        }
        mergedX.append(1)
        mergedY.append(1)

        // Ensure non-decreasing y before slope-bounding.
        for i in 1..<mergedY.count {
            if mergedY[i] < mergedY[i - 1] {
                mergedY[i] = mergedY[i - 1]
            }
        }
        let rawSpline = ShotMatchPCHIP(x: mergedX, y: mergedY, slopeRange: slopeRange)
        let sampled = ShotMatchParameters.toneCurveKnotPositions.map { min(1, max(0, rawSpline.evaluate($0))) }
        return enforceSlopeBounds(x: ShotMatchParameters.toneCurveKnotPositions, y: sampled, slopeRange: slopeRange)
    }

    /// Enforces `y[k] in [0, 1]` and every secant `(y[k+1] - y[k]) / (x[k+1] - x[k])` within `slopeRange`,
    /// anchoring around the knot nearest `x = 0.5` so midtones do not drift.
    static func enforceSlopeBounds(
        x: [Double],
        y: [Double],
        slopeRange: ClosedRange<Double>
    ) -> [Double] {
        guard x.count == y.count, x.count >= 2 else { return y }
        let n = x.count
        let minSlope = min(1.0, max(0.0, slopeRange.lowerBound))
        let maxSlope = max(1.0, slopeRange.upperBound)
        var out = y.map { min(1.0, max(0.0, $0.isFinite ? $0 : 0.0)) }

        // Anchor index closest to x = 0.5.
        var mid = 0
        var bestDist = Double.infinity
        for i in 0..<n {
            let dist = abs(x[i] - 0.5)
            if dist < bestDist {
                bestDist = dist
                mid = i
            }
        }
        let midMin = minSlope * x[mid]
        let midMax = 1.0 - minSlope * (1.0 - x[mid])
        out[mid] = min(midMax, max(midMin, out[mid]))

        if mid + 1 < n {
            for k in mid..<(n - 1) {
                let h = max(1e-9, x[k + 1] - x[k])
                let low = out[k] + minSlope * h
                let high = min(1.0 - minSlope * (1.0 - x[k + 1]), out[k] + maxSlope * h)
                out[k + 1] = min(max(low, high), max(low, out[k + 1]))
            }
        }
        if mid > 0 {
            for k in stride(from: mid - 1, through: 0, by: -1) {
                let h = max(1e-9, x[k + 1] - x[k])
                let high = out[k + 1] - minSlope * h
                let low = max(minSlope * x[k], out[k + 1] - maxSlope * h)
                out[k] = min(high, max(min(low, high), out[k]))
            }
        }
        return out
    }

    private static func endpointTangent(h0: Double, h1: Double, d0: Double, d1: Double) -> Double {
        var m = ((2 * h0 + h1) * d0 - h0 * d1) / (h0 + h1)
        if m * d0 <= 0 {
            m = 0
        } else if abs(m) > abs(3 * d0) {
            m = 3 * d0
        }
        return m
    }
}

public extension Grade {
    /// Coalescing key when a single continuous Shot Match slider changed (clip-level or one shot),
    /// or `nil` for discrete/compound edits.
    package func shotMatchContinuousEditKey(from before: Grade) -> String? {
        guard matchesCommittedFieldsExceptShotMatchAndShotGrades(before) else { return nil }
        if before.shotMatch != shotMatch, before.shotGrades == shotGrades {
            guard let old = before.shotMatch, let next = shotMatch,
                  let field = Self.singleShotMatchContinuousField(from: old, to: next) else {
                return nil
            }
            return "shotMatch." + field
        }
        if before.shotGrades != shotGrades, before.shotMatch == shotMatch {
            let changedSections = before.shotGrades.sectionIDs.union(shotGrades.sectionIDs).filter { id in
                before.shotGrades[id] != shotGrades[id]
            }
            guard changedSections.count == 1, let sectionID = changedSections.first else { return nil }
            let beforeOverride = before.shotGrades[sectionID] ?? ShotGradeOverride()
            let afterOverride = shotGrades[sectionID] ?? ShotGradeOverride()
            guard beforeOverride.pictureDelta == afterOverride.pictureDelta,
                  let old = beforeOverride.shotMatch, let next = afterOverride.shotMatch,
                  let field = Self.singleShotMatchContinuousField(from: old, to: next) else {
                return nil
            }
            return "shotMatch.\(sectionID.uuidString).\(field)"
        }
        return nil
    }

    private static func singleShotMatchContinuousField(from before: ShotMatchLayer, to after: ShotMatchLayer) -> String? {
        guard before.reference == after.reference,
              before.options.enabled == after.options.enabled,
              before.options.skinAware == after.options.skinAware else {
            return nil
        }
        let optionFields: [(String, KeyPath<ShotMatchOptions, Double>)] = [
            ("strength", \.strength),
            ("toneStrength", \.toneStrength),
            ("colorStrength", \.colorStrength),
            ("skinProtection", \.skinProtection),
        ]
        var changed: [String] = optionFields.compactMap { name, path in
            before.options[keyPath: path] != after.options[keyPath: path] ? name : nil
        }
        if before.parameters != after.parameters {
            var baseline = before.parameters
            baseline.exposureEVDelta = after.parameters.exposureEVDelta
            baseline.warmthDelta = after.parameters.warmthDelta
            baseline.tintDelta = after.parameters.tintDelta
            baseline.contrastDelta = after.parameters.contrastDelta
            guard baseline == after.parameters else { return nil }
            let deltaFields: [(String, KeyPath<ShotMatchParameters, Double>)] = [
                ("exposure", \.exposureEVDelta),
                ("warmth", \.warmthDelta),
                ("tint", \.tintDelta),
                ("contrast", \.contrastDelta),
            ]
            changed.append(contentsOf: deltaFields.compactMap { name, path in
                before.parameters[keyPath: path] != after.parameters[keyPath: path] ? name : nil
            })
        }
        return changed.count == 1 ? changed[0] : nil
    }
}
