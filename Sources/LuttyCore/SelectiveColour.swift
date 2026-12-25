import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import simd

/// A frozen colour sample measured in the pipeline's encoded Rec.709 working space
/// at the entry to the selective-colour stage.
public struct ColourSample: Codable, Equatable, Hashable, Sendable {
    /// Hue in degrees in `[0, 360)`.
    public var hue: Double
    /// HSV saturation in `0...1` in the working space.
    public var saturation: Double
    /// HSV value (peak channel) in the working space (`>= 0`, may exceed `1` on HDR).
    public var brightness: Double

    public init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = Self.normalizedHue(hue)
        self.saturation = saturation
        self.brightness = brightness
    }

    public static func normalizedHue(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let mod = degrees.truncatingRemainder(dividingBy: 360)
        return mod < 0 ? mod + 360 : mod
    }

    public var isValid: Bool {
        hue.isFinite && saturation.isFinite && brightness.isFinite
            && (0...360).contains(hue)
            && (0...1).contains(saturation)
            && brightness >= 0
    }

    public func normalized() -> ColourSample {
        ColourSample(
            hue: Self.normalizedHue(hue),
            saturation: PictureAdjustments.clamp(saturation, to: 0...1),
            brightness: brightness.isFinite ? max(0, brightness) : 0
        )
    }

    /// Converts a working-space encoded Rec.709 pixel into a `ColourSample`.
    public static func fromWorkingRGB(_ rgb: SIMD3<Float>) -> ColourSample {
        let r = max(Float(0), rgb.x.isFinite ? rgb.x : 0)
        let g = max(Float(0), rgb.y.isFinite ? rgb.y : 0)
        let b = max(Float(0), rgb.z.isFinite ? rgb.z : 0)
        let peak = max(r, max(g, b))
        let low = min(r, min(g, b))
        let delta = peak - low
        let sat = peak > 1e-5 ? Double(delta / peak) : 0
        var h: Double = 0
        if delta > 1e-5 {
            if peak == r {
                h = Double((g - b) / delta)
                if h < 0 { h += 6 }
            } else if peak == g {
                h = Double((b - r) / delta) + 2
            } else {
                h = Double((r - g) / delta) + 4
            }
            h *= 60
        }
        return ColourSample(hue: h, saturation: min(1, max(0, sat)), brightness: Double(peak))
    }

    /// Parses a six-digit hex colour such as `"#3366CC"` or `"3366cc"`.
    public init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 6, let value = UInt32(raw, radix: 16) else { return nil }
        let r = Float((value >> 16) & 0xFF) / 255
        let g = Float((value >> 8) & 0xFF) / 255
        let b = Float(value & 0xFF) / 255
        self = Self.fromWorkingRGB(SIMD3(r, g, b))
    }

    /// Display-clamped RGB components in `0...1` for swatches and hex output.
    public var displayRGB: (red: Double, green: Double, blue: Double) {
        let h = Self.normalizedHue(hue) / 60
        let s = PictureAdjustments.clamp(saturation, to: 0...1)
        let v = PictureAdjustments.clamp(brightness, to: 0...1)
        let c = v * s
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c
        let (r1, g1, b1): (Double, Double, Double) = switch Int(floor(h)) % 6 {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return (
            PictureAdjustments.clamp(r1 + m, to: 0...1),
            PictureAdjustments.clamp(g1 + m, to: 0...1),
            PictureAdjustments.clamp(b1 + m, to: 0...1)
        )
    }

    /// Uppercase `#RRGGBB` hex string representing the display-clamped sample.
    public var hexString: String {
        let rgb = displayRGB
        let r = Int((rgb.red * 255).rounded())
        let g = Int((rgb.green * 255).rounded())
        let b = Int((rgb.blue * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Plain-English hue family name for labels and VoiceOver.
    public var colourName: String {
        let h = Self.normalizedHue(hue)
        switch h {
        case 0..<18, 342...360: return "Red"
        case 18..<45: return "Orange"
        case 45..<72: return "Yellow"
        case 72..<155: return "Green"
        case 155..<195: return "Teal"
        case 195..<255: return "Blue"
        case 255..<295: return "Purple"
        default: return "Magenta"
        }
    }
}

/// One selective-colour adjustment anchored to a frozen `ColourSample`.
public struct ColourChange: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let maxCount = 8
    public static let defaultRange = 0.35
    public static let defaultFeather = 0.5
    public static let rangeBounds: ClosedRange<Double> = 0.05...1.0
    public static let featherBounds: ClosedRange<Double> = 0.0...1.0
    public static let amountBounds: ClosedRange<Double> = -1.0...1.0

    public var id: UUID
    public var sample: ColourSample
    /// Hue-range width in `0.05...1.0` (maps to `12.5°...60°` half-width).
    public var range: Double
    /// Edge softness in `0...1` (minimum smoothstep width stays `>= 4°` so there is no hard edge).
    public var feather: Double
    /// Hue shift in `-1...1` (`±180°`).
    public var hue: Double
    /// Saturation change in `-1...1`.
    public var saturation: Double
    /// Brightness change in `-1...1` (scales linear luminance by `2^(1.5 * brightness)`).
    public var brightness: Double

    public init(
        id: UUID = UUID(),
        sample: ColourSample,
        range: Double = defaultRange,
        feather: Double = defaultFeather,
        hue: Double = 0,
        saturation: Double = 0,
        brightness: Double = 0
    ) {
        self.id = id
        self.sample = sample
        self.range = range
        self.feather = feather
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }

    private enum CodingKeys: String, CodingKey {
        case id, sample, range, feather, hue, saturation, brightness
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sample = try values.decode(ColourSample.self, forKey: .sample)
        range = try values.decodeIfPresent(Double.self, forKey: .range) ?? Self.defaultRange
        feather = try values.decodeIfPresent(Double.self, forKey: .feather) ?? Self.defaultFeather
        hue = try values.decodeIfPresent(Double.self, forKey: .hue) ?? 0
        saturation = try values.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        brightness = try values.decodeIfPresent(Double.self, forKey: .brightness) ?? 0
    }

    public var isIdentity: Bool {
        hue == 0 && saturation == 0 && brightness == 0
    }

    public var isValid: Bool {
        sample.isValid && [range, feather, hue, saturation, brightness].allSatisfy(\.isFinite)
    }

    public var hasValidBounds: Bool {
        sample.isValid
            && range.isFinite && Self.rangeBounds.contains(range)
            && feather.isFinite && Self.featherBounds.contains(feather)
            && hue.isFinite && Self.amountBounds.contains(hue)
            && saturation.isFinite && Self.amountBounds.contains(saturation)
            && brightness.isFinite && Self.amountBounds.contains(brightness)
    }

    public func normalized() -> ColourChange {
        ColourChange(
            id: id,
            sample: sample.normalized(),
            range: PictureAdjustments.clamp(range, to: Self.rangeBounds),
            feather: PictureAdjustments.clamp(feather, to: Self.featherBounds),
            hue: PictureAdjustments.clamp(hue, to: Self.amountBounds),
            saturation: PictureAdjustments.clamp(saturation, to: Self.amountBounds),
            brightness: PictureAdjustments.clamp(brightness, to: Self.amountBounds)
        )
    }

    /// Precomputed smoothstep parameters shared by both the CIKL kernel and `ColourReference`.
    var weightParameters: (targetHue: Float, inner: Float, outer: Float, satMin: Float, satFull: Float) {
        let r = Float(PictureAdjustments.clamp(range, to: Self.rangeBounds))
        let f = Float(PictureAdjustments.clamp(feather, to: Self.featherBounds))
        let targetHue = Float(ColourSample.normalizedHue(sample.hue))
        let targetSat = Float(PictureAdjustments.clamp(sample.saturation, to: 0...1))
        let halfWidth: Float = 10 + r * 50
        let softness: Float = max(4, f * halfWidth)
        let inner: Float = max(0, halfWidth - 0.5 * softness)
        let outer: Float = max(inner + 1, halfWidth + 0.5 * softness)
        let satMin: Float = max(0.04, targetSat * (0.35 - 0.20 * r))
        let satFull: Float = max(satMin + 0.08, targetSat * (0.65 - 0.20 * r))
        return (targetHue, inner, outer, satMin, satFull)
    }
}

/// Master brightness tone curve with 2 to 8 ordered control points in `0...1`,
/// interpolated with a monotone cubic Hermite spline (Fritsch–Carlson, 1980).
public struct BrightnessCurve: Codable, Equatable, Hashable, Sendable {
    public struct Point: Codable, Equatable, Hashable, Sendable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public static let minPoints = 2
    public static let maxPoints = 8
    public static let minimumSpacing = 0.02

    public static let identity = BrightnessCurve(points: [Point(x: 0, y: 0), Point(x: 1, y: 1)])

    public var points: [Point]

    public init(points: [Point] = [Point(x: 0, y: 0), Point(x: 1, y: 1)]) {
        self.points = points
    }

    public var isValid: Bool {
        guard (Self.minPoints...Self.maxPoints).contains(points.count) else { return false }
        for point in points {
            guard point.x.isFinite, point.y.isFinite,
                  (0...1).contains(point.x), (0...1).contains(point.y) else {
                return false
            }
        }
        return zip(points, points.dropFirst()).allSatisfy { $0.x < $1.x }
    }

    public var hasValidBounds: Bool { isValid }

    /// True when the curve maps every tone in `[0, 1]` to itself.
    public var isIdentity: Bool {
        guard isValid, let first = points.first, let last = points.last else { return false }
        return abs(first.x) <= 1e-6 && abs(last.x - 1) <= 1e-6
            && points.allSatisfy { abs($0.y - $0.x) <= 1e-6 }
    }

    /// Returns `nil` when this curve is identity; preserves invalid curves so validation can reject them.
    public func normalized() -> BrightnessCurve? {
        guard isValid else { return self }
        return isIdentity ? nil : self
    }

    /// Computes Fritsch–Carlson monotone cubic tangents at each knot so the spline never rings or overshoots.
    public func tangents() -> [Double] {
        let n = points.count
        guard n >= 2 else { return [] }
        let h = (0..<(n - 1)).map { max(1e-9, points[$0 + 1].x - points[$0].x) }
        let delta = (0..<(n - 1)).map { (points[$0 + 1].y - points[$0].y) / h[$0] }
        var m = [Double](repeating: 0, count: n)

        if n == 2 {
            m[0] = delta[0]
            m[1] = delta[0]
        } else {
            // Weighted harmonic mean for interior knots (Fritsch–Butland) handles unequal spacing cleanly.
            for k in 1..<(n - 1) {
                if delta[k - 1] * delta[k] <= 0 {
                    m[k] = 0
                } else {
                    let w1 = 2 * h[k] + h[k - 1]
                    let w2 = h[k] + 2 * h[k - 1]
                    m[k] = (w1 + w2) / (w1 / delta[k - 1] + w2 / delta[k])
                }
            }
            // One-sided three-point endpoint slopes, clamped for monotonicity.
            var m0 = ((2 * h[0] + h[1]) * delta[0] - h[0] * delta[1]) / (h[0] + h[1])
            if m0 * delta[0] <= 0 {
                m0 = 0
            } else if delta[0] * delta[1] < 0, abs(m0) > abs(3 * delta[0]) {
                m0 = 3 * delta[0]
            }
            m[0] = m0

            let last = n - 2
            var mn = ((2 * h[last] + h[last - 1]) * delta[last] - h[last] * delta[last - 1]) / (h[last] + h[last - 1])
            if mn * delta[last] <= 0 {
                mn = 0
            } else if delta[last] * delta[last - 1] < 0, abs(mn) > abs(3 * delta[last]) {
                mn = 3 * delta[last]
            }
            m[n - 1] = mn
        }

        // Enforce Fritsch–Carlson circle condition (alpha^2 + beta^2 <= 9) on every segment.
        for k in 0..<(n - 1) {
            if abs(delta[k]) < 1e-12 {
                m[k] = 0
                m[k + 1] = 0
            } else {
                let alpha = max(0, m[k] / delta[k])
                let beta = max(0, m[k + 1] / delta[k])
                let normSquared = alpha * alpha + beta * beta
                if normSquared > 9 {
                    let tau = 3 / normSquared.squareRoot()
                    m[k] = tau * alpha * delta[k]
                    m[k + 1] = tau * beta * delta[k]
                } else {
                    m[k] = alpha * delta[k]
                    m[k + 1] = beta * delta[k]
                }
            }
        }
        return m
    }

    /// Evaluates the spline at `x`. HDR values above `1` continue linearly with unit slope above `yLast`.
    public func evaluate(_ x: Double) -> Double {
        guard isValid, let first = points.first, let last = points.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return x > 1 ? last.y + (x - 1) : last.y }
        let slopes = tangents()
        var index = 0
        while index < points.count - 2 && x > points[index + 1].x {
            index += 1
        }
        let a = points[index]
        let b = points[index + 1]
        let h = max(1e-9, b.x - a.x)
        let t = max(0, min(1, (x - a.x) / h))
        let t2 = t * t
        let t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * a.y
            + (t3 - 2 * t2 + t) * h * slopes[index]
            + (-2 * t3 + 3 * t2) * b.y
            + (t3 - t2) * h * slopes[index + 1]
    }

    /// Parses whitespace-separated `X,Y` points such as `"0,0 0.5,0.6 1,1"`.
    public static func parse(_ text: String) -> BrightnessCurve? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard (minPoints...maxPoints).contains(tokens.count) else { return nil }
        var parsed: [Point] = []
        parsed.reserveCapacity(tokens.count)
        for token in tokens {
            let parts = token.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let x = Double(parts[0]), let y = Double(parts[1]),
                  x.isFinite, y.isFinite else { return nil }
            parsed.append(Point(x: x, y: y))
        }
        let curve = BrightnessCurve(points: parsed)
        return curve.isValid ? curve : nil
    }
}

/// Why a colour sample from the picture was rejected.
public enum ColourSampleError: Error, Equatable, Sendable {
    case outsidePicture
    case nearlyGrey

    public var message: String {
        switch self {
        case .outsidePicture:
            "That point is outside the picture."
        case .nearlyGrey:
            "This is nearly grey, so it has no colour to pick."
        }
    }
}

/// Preview-only selective-colour highlight carried inside `StyleMaskOverlay`.
public struct ColourHighlightOverlay: Equatable, Hashable, Sendable {
    public var change: ColourChange
    /// Optional local adjustment layer ID; nil highlights whole-picture selective colour.
    public var layerID: UUID?
    public var mode: MaskOverlayMode

    public init(change: ColourChange, layerID: UUID? = nil, mode: MaskOverlayMode = .ruby) {
        self.change = change
        self.layerID = layerID
        self.mode = mode
    }
}

extension GradeEngine {
    /// Applies selective-colour adjustments to `source`. Weights are computed on `source` (the image entering
    /// this stage) so shifting one colour's hue never moves its own selection or another entry's selection.
    public func applySelectiveColours(_ source: CIImage, with changes: [ColourChange]) -> CIImage {
        let active = changes.prefix(ColourChange.maxCount).filter { !$0.isIdentity && $0.isValid }
        guard !active.isEmpty, let kernel = Self.selectiveColourKernel else { return source }
        var image = source
        for change in active {
            let p = change.weightParameters
            let hueAmount = PictureAdjustments.clamp(change.hue, to: ColourChange.amountBounds)
            let satAmount = PictureAdjustments.clamp(change.saturation, to: ColourChange.amountBounds)
            let brightAmount = PictureAdjustments.clamp(change.brightness, to: ColourChange.amountBounds)
            image = StyleKernels.apply(kernel, to: image, arguments: [
                source,
                CIVector(x: CGFloat(p.targetHue), y: CGFloat(p.inner), z: CGFloat(p.outer), w: 0),
                CIVector(x: CGFloat(p.satMin), y: CGFloat(p.satFull), z: 0, w: 0),
                CIVector(x: CGFloat(hueAmount), y: CGFloat(satAmount), z: CGFloat(brightAmount)),
            ])
        }
        return image
    }

    /// Evaluates the smooth selective-colour mask (`0...1`) on `source` for preview highlighting.
    public func selectiveColourWeightMask(_ source: CIImage, for change: ColourChange) -> CIImage {
        guard change.isValid, let kernel = Self.selectiveColourMaskKernel else {
            return CIImage(color: .black).cropped(to: source.extent)
        }
        let p = change.weightParameters
        return StyleKernels.apply(kernel, to: source, arguments: [
            CIVector(x: CGFloat(p.targetHue), y: CGFloat(p.inner), z: CGFloat(p.outer), w: 0),
            CIVector(x: CGFloat(p.satMin), y: CGFloat(p.satFull), z: 0, w: 0),
        ])
    }

    /// Applies the Fritsch–Carlson brightness curve. An identity or nil curve returns `source` untouched.
    public func applyBrightnessCurve(_ source: CIImage, with curve: BrightnessCurve?) -> CIImage {
        guard let curve, curve.isValid, !curve.isIdentity, let kernel = Self.brightnessCurveKernel else {
            return source
        }
        let pts = curve.points
        let slopes = curve.tangents()
        var xs = [CGFloat](repeating: CGFloat(pts.last?.x ?? 1), count: 8)
        var ys = [CGFloat](repeating: CGFloat(pts.last?.y ?? 1), count: 8)
        var ms = [CGFloat](repeating: CGFloat(slopes.last ?? 1), count: 8)
        for index in pts.indices {
            xs[index] = CGFloat(pts[index].x)
            ys[index] = CGFloat(pts[index].y)
            ms[index] = CGFloat(slopes[index])
        }
        return StyleKernels.apply(kernel, to: source, arguments: [
            CIVector(x: xs[0], y: xs[1], z: xs[2], w: xs[3]),
            CIVector(x: xs[4], y: xs[5], z: xs[6], w: xs[7]),
            CIVector(x: ys[0], y: ys[1], z: ys[2], w: ys[3]),
            CIVector(x: ys[4], y: ys[5], z: ys[6], w: ys[7]),
            CIVector(x: ms[0], y: ms[1], z: ms[2], w: ms[3]),
            CIVector(x: ms[4], y: ms[5], z: ms[6], w: ms[7]),
            Double(pts.count),
        ])
    }

    /// Renders the image entering the selective-colour stage for `grade` (either whole-picture or a local layer),
    /// excluding text overlays, guides, and overlays. Coordinates match the delivered cropped picture.
    public func selectiveColourEntryImage(
        _ source: CIImage,
        with grade: Grade,
        forLayer layerID: UUID? = nil,
        at time: Double? = nil,
        showFullCanvas: Bool = false,
        sourceScale: CGFloat = 1,
        pictureOwner: UUID? = nil,
        sourceTime: CMTime? = nil,
        sourceIsHDR: Bool = false
    ) -> CIImage {
        let entryGrade = Self.gradeEnteringSelectiveColour(from: grade, forLayer: layerID)
        return render(
            source,
            with: entryGrade,
            at: time,
            includeText: false,
            showFullCanvas: showFullCanvas,
            sourceScale: sourceScale,
            pictureOwner: pictureOwner,
            maskOverlay: nil,
            sourceTime: sourceTime,
            depthOverlay: nil,
            interactiveDepth: false,
            sourceIsHDR: sourceIsHDR,
            skipSpatialNoiseReduction: true
        )
    }

    /// Strips every stage at or after the target selective-colour stage while preserving earlier stages and framing.
    static func gradeEnteringSelectiveColour(from grade: Grade, forLayer layerID: UUID?) -> Grade {
        var entry = grade
        entry.textOverlays = []
        entry.videoFX = []
        if let layerID, let targetIndex = entry.styleLayers.firstIndex(where: { $0.id == layerID }) {
            var kept = Array(entry.styleLayers.prefix(targetIndex))
            var target = entry.styleLayers[targetIndex]
            if var local = target.adjustments {
                local.colours = []
                local.curve = nil
                local.definition = 0
                local.sharpness = 0
                local.vignette = 0
                target.adjustments = local
            }
            target.styleKey = nil
            target.texture = nil
            kept.append(target)
            entry.styleLayers = kept
            entry.picture.vignette = 0
        } else {
            entry.picture.colours = []
            entry.picture.curve = nil
            entry.picture.definition = 0
            entry.picture.sharpness = 0
            entry.picture.vignette = 0
            entry.look = nil
            entry.styleLayers = []
        }
        return entry
    }

    /// The same grade on the whole source, without crop, geometry, stabilisation or movement.
    private static func unframed(_ grade: Grade) -> Grade {
        var whole = grade
        whole.crop = .original
        whole.cropRectangle = nil
        whole.customCropRatio = nil
        whole.geometry = PictureGeometry()
        // This one is part of opening a RAW photo, so it decides where things are in the source.
        whole.geometry.rawLensCorrection = grade.geometry.rawLensCorrection
        whole.stabilisation.enabled = false
        whole.stabilisationSolution = nil
        whole.clipMotion = ClipMotion()
        return whole
    }

    /// Preview-only helper called from `GradeEngine.renderPicture` when `StyleMaskOverlay.colourHighlight` is set.
    func applyColourHighlightOverlay(
        _ highlight: ColourHighlightOverlay,
        to result: CIImage,
        sourceImage: CIImage,
        grade: Grade,
        at time: Double?,
        sourceTime: CMTime?,
        sourceScale: CGFloat,
        pictureOwner: UUID?,
        sourceIsHDR: Bool,
        coverageMemo: StyleCoverageMemo,
        guideSource: CIImage
    ) -> CIImage {
        guard highlight.mode != .off, highlight.change.isValid else { return result }
        // Evaluate in uncropped source coordinates so it aligns with `result` before `renderPicture` warps/crops.
        let uncropped = Self.unframed(Self.gradeEnteringSelectiveColour(from: grade, forLayer: highlight.layerID))
        let entry = render(
            sourceImage,
            with: uncropped,
            at: time,
            includeText: false,
            showFullCanvas: true,
            sourceScale: sourceScale,
            pictureOwner: pictureOwner,
            maskOverlay: nil,
            sourceTime: sourceTime,
            depthOverlay: nil,
            interactiveDepth: false,
            sourceIsHDR: sourceIsHDR,
            skipSpatialNoiseReduction: true
        )
        var mask = selectiveColourWeightMask(entry, for: highlight.change).cropped(to: result.extent)
        if let layerID = highlight.layerID,
           let targetLayer = grade.styleLayers.first(where: { $0.id == layerID }) {
            let cov = coverageMemo[targetLayer.id] ?? Self.coverage(
                of: targetLayer, extent: result.extent, mattes: grade.smartMattes,
                depthMap: grade.depthMap, at: time, sourceTime: sourceTime,
                timeline: grade.timeline, guideSource: guideSource
            )
            switch cov {
            case .mask(let layerMask):
                mask = Self.multiplyMaskKernel?.apply(extent: result.extent, arguments: [mask, layerMask]) ?? mask
            case .whole:
                break
            case .none:
                if targetLayer.mask != .whole {
                    mask = CIImage(color: .black).cropped(to: result.extent)
                }
            }
        }
        return SmartMaskOverlayRenderer.apply(highlight.mode, mask: mask, to: result)
    }

    // MARK: - Sampling

    /// The colour in `area` as it is before it is changed. `area` is a part of the uncropped source from 0 to 1 with
    /// its origin at the top left, and an empty one is a click.
    public func sampleColour(source: URL, grade: Grade, forLayer layerID: UUID? = nil, editedTime: Double? = nil,
                             in area: CGRect) async throws -> Result<ColourSample, ColourSampleError> {
        let entry = Self.unframed(Self.gradeEnteringSelectiveColour(from: grade, forLayer: layerID))
        let image = try await gradedImage(source: source, grade: entry, editedTime: editedTime, stills: HeldStills())
        try Task.checkCancellation()
        return area.isEmpty ? sampleColour(in: image, at: area.origin) : sampleColour(in: image, in: area)
    }

    /// Samples a small neighbourhood (about 1% of the long edge) around `normalizedPoint` (top-left origin `0...1`)
    /// from `image` (which should be the image entering the selective-colour stage, before text and guides).
    public func sampleColour(in image: CIImage, at normalizedPoint: CGPoint) -> Result<ColourSample, ColourSampleError> {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite,
              normalizedPoint.x.isFinite, normalizedPoint.y.isFinite,
              (0.0...1.0).contains(normalizedPoint.x),
              (0.0...1.0).contains(normalizedPoint.y) else {
            return .failure(.outsidePicture)
        }
        let longEdge = max(extent.width, extent.height)
        let half = max(1.0, longEdge * 0.005)
        let cx = extent.minX + normalizedPoint.x * extent.width
        let cy = extent.minY + (1.0 - normalizedPoint.y) * extent.height
        let rawRect = CGRect(x: cx - half, y: cy - half, width: half * 2, height: half * 2)
        return sampleColour(in: image, pixelRect: rawRect)
    }

    /// Samples a dragged rectangle `normalizedRect` (top-left origin `0...1`) from `image`.
    public func sampleColour(in image: CIImage, in normalizedRect: CGRect) -> Result<ColourSample, ColourSampleError> {
        let extent = image.extent
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard !extent.isEmpty, !extent.isInfinite,
              normalizedRect.minX.isFinite, normalizedRect.minY.isFinite,
              normalizedRect.width.isFinite, normalizedRect.height.isFinite else {
            return .failure(.outsidePicture)
        }
        let clipped = normalizedRect.standardized.intersection(unit)
        guard !clipped.isNull, !clipped.isEmpty else {
            return .failure(.outsidePicture)
        }
        let pixelRect = CGRect(
            x: extent.minX + clipped.minX * extent.width,
            y: extent.minY + (1.0 - clipped.maxY) * extent.height,
            width: clipped.width * extent.width,
            height: clipped.height * extent.height
        )
        return sampleColour(in: image, pixelRect: pixelRect)
    }

    private func sampleColour(in image: CIImage, pixelRect: CGRect) -> Result<ColourSample, ColourSampleError> {
        let extent = image.extent
        var clipped = pixelRect.intersection(extent).integral
        if clipped.width < 1 || clipped.height < 1 {
            let px = min(extent.maxX - 1, max(extent.minX, floor(pixelRect.midX)))
            let py = min(extent.maxY - 1, max(extent.minY, floor(pixelRect.midY)))
            clipped = CGRect(x: px, y: py, width: 1, height: 1).intersection(extent)
        }
        guard clipped.width >= 1, clipped.height >= 1 else {
            return .failure(.outsidePicture)
        }

        // Cap sample raster size to 32x32 so dragging across a 4K frame stays instant while preserving circular hue.
        let maxSide: CGFloat = 32
        let scale = min(1, maxSide / max(clipped.width, clipped.height))
        let renderImage: CIImage
        let renderBounds: CGRect
        if scale < 1 {
            let cropped = image.cropped(to: clipped)
                .transformed(by: CGAffineTransform(translationX: -clipped.minX, y: -clipped.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let w = max(1, Int((clipped.width * scale).rounded()))
            let h = max(1, Int((clipped.height * scale).rounded()))
            renderBounds = CGRect(x: 0, y: 0, width: w, height: h)
            renderImage = cropped.cropped(to: renderBounds)
        } else {
            renderBounds = clipped
            renderImage = image.cropped(to: clipped)
        }

        let width = Int(renderBounds.width)
        let height = Int(renderBounds.height)
        guard width > 0, height > 0 else { return .failure(.outsidePicture) }

        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            context.render(
                renderImage,
                toBitmap: base,
                rowBytes: width * 16,
                bounds: renderBounds,
                format: .RGBAf,
                colorSpace: Self.rec709
            )
        }

        // Circular vector average of hue weighted by saturation so red across 0/360 averages cleanly.
        var sumCos = 0.0
        var sumSin = 0.0
        var sumSat = 0.0
        var sumBright = 0.0
        var count = 0
        for idx in 0..<(width * height) {
            let base = idx * 4
            let a = pixels[base + 3]
            guard a.isFinite, a > 0.01 else { continue }
            let invA = 1 / a
            let rgb = SIMD3(pixels[base] * invA, pixels[base + 1] * invA, pixels[base + 2] * invA)
            let s = ColourSample.fromWorkingRGB(rgb)
            let radians = s.hue * .pi / 180
            let weight = s.saturation * max(0.05, min(1.0, s.brightness))
            sumCos += cos(radians) * weight
            sumSin += sin(radians) * weight
            sumSat += s.saturation
            sumBright += s.brightness
            count += 1
        }

        guard count > 0 else { return .failure(.outsidePicture) }
        let meanSat = sumSat / Double(count)
        let meanBright = sumBright / Double(count)
        let vectorLength = hypot(sumCos, sumSin)
        guard meanSat >= 0.08, meanBright >= 0.02, vectorLength > 1e-5 else {
            return .failure(.nearlyGrey)
        }
        let averageHue = ColourSample.normalizedHue(atan2(sumSin, sumCos) * 180 / .pi)
        return .success(ColourSample(
            hue: averageHue,
            saturation: min(1, max(0, meanSat)),
            brightness: max(0, meanBright)
        ))
    }

    // MARK: - CIKL Kernels

    private static let selectiveWeightSource = """
        float scHue(vec3 c, float peak, float delta) {
            if (delta <= 0.00001) { return 0.0; }
            float h = 0.0;
            if (peak == c.r) {
                h = (c.g - c.b) / delta;
                if (h < 0.0) { h += 6.0; }
            } else if (peak == c.g) {
                h = (c.b - c.r) / delta + 2.0;
            } else {
                h = (c.r - c.g) / delta + 4.0;
            }
            return h * 60.0;
        }
        float scWeight(vec3 rgb, vec4 hueRange, vec4 satRange) {
            vec3 c = max(rgb, vec3(0.0));
            float peak = max(c.r, max(c.g, c.b));
            float low = min(c.r, min(c.g, c.b));
            float delta = peak - low;
            float sat = peak > 0.00001 ? delta / peak : 0.0;
            float h = scHue(c, peak, delta);
            float d = abs(h - hueRange.x);
            float hueDist = min(d, 360.0 - d);
            float hueW = 1.0 - smoothstep(hueRange.y, hueRange.z, hueDist);
            float satW = smoothstep(satRange.x, satRange.y, sat);
            float lumaW = smoothstep(0.005, 0.03, peak);
            return hueW * satW * lumaW;
        }
        """

    // Mirrored step for step by `ColourReference.selectiveColours`.
    private static let selectiveColourKernel = CIColorKernel(source: StyleKernels.rec709 + StyleKernels.oklab + selectiveWeightSource + """
        vec3 scRotateHue(vec3 rgb, float angle) {
            float yBefore = luma(rgb);
            float ceiling = max(1.0, max(rgb.r, max(rgb.g, rgb.b)));
            float floorVal = min(0.0, min(rgb.r, min(rgb.g, rgb.b)));
            vec3 k = vec3(0.57735027);
            float ca = cos(angle);
            float sa = sin(angle);
            vec3 rotated = rgb * ca + cross(k, rgb) * sa + k * dot(k, rgb) * (1.0 - ca);
            float yAfter = luma(rotated);
            vec3 matched = rotated + vec3(yBefore - yAfter);
            float anchor = clamp(yBefore, floorVal, ceiling);
            float rMax = max(matched.r, max(matched.g, matched.b));
            float rMin = min(matched.r, min(matched.g, matched.b));
            float fit = 1.0;
            if (rMax > ceiling && rMax > anchor) {
                fit = min(fit, (ceiling - anchor) / max(rMax - anchor, 0.00001));
            }
            if (rMin < floorVal && rMin < anchor) {
                fit = min(fit, (anchor - floorVal) / max(anchor - rMin, 0.00001));
            }
            return mix(vec3(anchor), matched, clamp(fit, 0.0, 1.0));
        }

        kernel vec4 selectiveColour(__sample working, __sample base, vec4 hueRange, vec4 satRange, vec3 amounts) {
            vec4 b = unpremultiply(base);
            float w = scWeight(b.rgb, hueRange, satRange);
            if (w <= 0.0) { return working; }
            vec4 p = unpremultiply(working);
            vec3 rgb = p.rgb;
            if (amounts.x != 0.0) {
                rgb = scRotateHue(rgb, amounts.x * w * 3.14159265);
            }
            if (amounts.y != 0.0) {
                rgb = scaleChroma(rgb, max(0.0, 1.0 + amounts.y * w));
            }
            if (amounts.z != 0.0) {
                float gain = exp2(amounts.z * w * 1.5);
                rgb = displayRGB(linearRGB(rgb) * gain);
            }
            return premultiply(vec4(rgb, p.a));
        }
        """)

    private static let selectiveColourMaskKernel = CIColorKernel(source: selectiveWeightSource + """
        kernel vec4 selectiveColourMask(__sample base, vec4 hueRange, vec4 satRange) {
            vec4 b = unpremultiply(base);
            float w = scWeight(b.rgb, hueRange, satRange);
            return vec4(w, w, w, 1.0);
        }
        """)

    private static let multiplyMaskKernel = CIColorKernel(source: """
        kernel vec4 multiplyMask(__sample a, __sample b) {
            float m = clamp(a.r, 0.0, 1.0) * clamp(b.r, 0.0, 1.0);
            return vec4(m, m, m, 1.0);
        }
        """)

    // Mirrored step for step by `ColourReference.brightnessCurve`.
    private static let brightnessCurveKernel = CIColorKernel(source: StyleKernels.rec709 + """
        float evalHermite(float x, float xa, float ya, float ma, float xb, float yb, float mb) {
            float h = max(xb - xa, 0.000001);
            float t = clamp((x - xa) / h, 0.0, 1.0);
            float t2 = t * t;
            float t3 = t2 * t;
            return (2.0 * t3 - 3.0 * t2 + 1.0) * ya
                 + (t3 - 2.0 * t2 + t) * h * ma
                 + (-2.0 * t3 + 3.0 * t2) * yb
                 + (t3 - t2) * h * mb;
        }

        float evalBrightnessCurve(float x, vec4 x03, vec4 x47, vec4 y03, vec4 y47,
                                  vec4 m03, vec4 m47, float count) {
            if (x <= x03.x) { return y03.x; }
            float xLast = count < 2.5 ? x03.y : (count < 3.5 ? x03.z : (count < 4.5 ? x03.w
                        : (count < 5.5 ? x47.x : (count < 6.5 ? x47.y : (count < 7.5 ? x47.z : x47.w)))));
            float yLast = count < 2.5 ? y03.y : (count < 3.5 ? y03.z : (count < 4.5 ? y03.w
                        : (count < 5.5 ? y47.x : (count < 6.5 ? y47.y : (count < 7.5 ? y47.z : y47.w)))));
            if (x >= xLast) {
                return x > 1.0 ? yLast + (x - 1.0) : yLast;
            }
            if (count > 1.5 && x <= x03.y) { return evalHermite(x, x03.x, y03.x, m03.x, x03.y, y03.y, m03.y); }
            if (count > 2.5 && x <= x03.z) { return evalHermite(x, x03.y, y03.y, m03.y, x03.z, y03.z, m03.z); }
            if (count > 3.5 && x <= x03.w) { return evalHermite(x, x03.z, y03.z, m03.z, x03.w, y03.w, m03.w); }
            if (count > 4.5 && x <= x47.x) { return evalHermite(x, x03.w, y03.w, m03.w, x47.x, y47.x, m47.x); }
            if (count > 5.5 && x <= x47.y) { return evalHermite(x, x47.x, y47.x, m47.x, x47.y, y47.y, m47.y); }
            if (count > 6.5 && x <= x47.z) { return evalHermite(x, x47.y, y47.y, m47.y, x47.z, y47.z, m47.z); }
            return evalHermite(x, x47.z, y47.z, m47.z, x47.w, y47.w, m47.w);
        }

        kernel vec4 brightnessCurve(__sample pixel, vec4 x03, vec4 x47, vec4 y03, vec4 y47,
                                    vec4 m03, vec4 m47, float count) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = p.rgb;
            float y = luma(rgb);
            float y0 = y03.x;
            if (y <= 0.0) {
                return premultiply(vec4(rgb + vec3(y0), p.a));
            }
            float targetY = evalBrightnessCurve(y, x03, x47, y03, y47, m03, m47, count);
            float lift = min(y0, targetY) * (1.0 - smoothstep(0.0, 0.25, y));
            float scale = max(0.0, targetY - lift) / max(y, 0.00001);
            vec3 scaled = vec3(lift) + rgb * scale;
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            float floorVal = min(0.0, min(rgb.r, min(rgb.g, rgb.b)));
            float ceiling = max(1.0, max(peak, targetY));
            float sMax = max(scaled.r, max(scaled.g, scaled.b));
            float sMin = min(scaled.r, min(scaled.g, scaled.b));
            float anchor = clamp(targetY, floorVal, ceiling);
            float fit = 1.0;
            if (sMax > ceiling && sMax > anchor) {
                fit = min(fit, (ceiling - anchor) / max(sMax - anchor, 0.00001));
            }
            if (sMin < floorVal && sMin < anchor) {
                fit = min(fit, (anchor - floorVal) / max(anchor - sMin, 0.00001));
            }
            vec3 result = mix(vec3(anchor), scaled, clamp(fit, 0.0, 1.0));
            return premultiply(vec4(result, p.a));
        }
        """)
}
