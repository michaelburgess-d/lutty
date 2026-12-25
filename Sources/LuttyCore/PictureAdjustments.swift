import CoreImage
import Foundation

public struct PictureAdjustments: Codable, Equatable, Sendable {
    public var exposure = 0.0
    public var contrast = 0.0
    public var brilliance = 0.0
    public var blackPoint = 0.0
    public var saturation = 0.0
    public var vibrance = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var warmth = 0.0
    public var tint = 0.0
    public var definition = 0.0
    public var noiseReduction = 0.0
    public var sharpness = 0.0
    public var vignette = 0.0
    public var rgb = TonalRGBAdjustments()
    /// Selective-colour adjustments anchored to frozen working-space samples (at most `ColourChange.maxCount`).
    public var colours: [ColourChange] = []
    /// Master brightness curve with 2 to 8 ordered points in `0...1`, nil when identity.
    public var curve: BrightnessCurve? = nil
    /// Depth-driven optical effects (Lens Blur & Atmospheric Haze), nil when defaults/inactive.
    public var depth: DepthAdjustments? = nil
    /// Use temporal video denoising instead of spatial noise reduction (video only).
    public var temporalNoiseReduction = false
    /// Synthetic optical-flow motion blur strength in `0...1` (`0.5` ≈ 180° shutter; video only).
    public var motionBlur = 0.0
    /// The part of the sliders that remembered tweaks added, so it is never counted twice and can be taken off again.
    public var autoTweaks = AutoBiasSliderRecord()

    public init() {}

    /// The sliders without anything remembered tweaks added, keeping changes made by hand since.
    public var withoutAutoTweaks: PictureAdjustments {
        var copy = self
        for (control, entry) in autoTweaks.entries {
            copy[keyPath: control.keyPath] = Self.clamp(self[keyPath: control.keyPath] - entry.amount, to: control.range)
        }
        copy.autoTweaks = AutoBiasSliderRecord()
        return copy
    }

    /// Returns the sliders still where Auto left them to their values without remembered tweaks. A slider the person
    /// moved since is left alone.
    public func turningOffAutoTweaks() -> PictureAdjustments {
        guard let active = autoTweaks.activeBias(in: self) else { return self }
        var copy = self
        for control in active.offsets.keys {
            guard let entry = autoTweaks.entries[control] else { continue }
            copy[keyPath: control.keyPath] = entry.withoutBias
            copy.autoTweaks.entries[control] = nil
        }
        return copy
    }

    /// The sliders with the tweaks Auto put on them replaced by `bias`, keeping changes made by hand since. Sliders
    /// Auto put no tweak on stay as they are.
    public func replacingAutoTweaks(with bias: AutoBias?) -> PictureAdjustments {
        var copy = withoutAutoTweaks
        for control in autoTweaks.entries.keys {
            let plain = copy[keyPath: control.keyPath]
            let shifted = Self.clamp(plain + (bias?.offsets[control] ?? 0), to: control.range)
            guard shifted != plain else { continue }
            copy[keyPath: control.keyPath] = shifted
            copy.autoTweaks.entries[control] = .init(withoutBias: plain, withBias: shifted)
        }
        return copy
    }

    public var effectiveDepth: DepthAdjustments {
        depth ?? DepthAdjustments()
    }

    public var hasDepthEffects: Bool {
        depth.map { !$0.isIdentity } ?? false
    }

    public var effectiveCurve: BrightnessCurve {
        curve ?? .identity
    }

    public var hasBrightnessCurve: Bool {
        curve.map { !$0.isIdentity } ?? false
    }

    public var hasSelectiveColours: Bool {
        !colours.isEmpty
    }

    public var hasEffectiveSelectiveColours: Bool {
        colours.contains { !$0.isIdentity }
    }

    public var withoutDepth: PictureAdjustments {
        var copy = self
        copy.depth = nil
        return copy
    }

    public var isIdentity: Bool {
        var copy = self.withoutDepth
        copy.curve = copy.curve?.normalized()
        return copy == PictureAdjustments() && !hasDepthEffects
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, brilliance, blackPoint, saturation, vibrance
        case highlights, shadows, warmth, tint, definition, noiseReduction, sharpness, vignette
        case rgb, colours, curve, depth, temporalNoiseReduction, motionBlur, autoTweaks
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        exposure = try values.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try values.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        brilliance = try values.decodeIfPresent(Double.self, forKey: .brilliance) ?? 0
        blackPoint = try values.decodeIfPresent(Double.self, forKey: .blackPoint) ?? 0
        saturation = try values.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        vibrance = try values.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0
        highlights = try values.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try values.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        warmth = try values.decodeIfPresent(Double.self, forKey: .warmth) ?? 0
        tint = try values.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        definition = try values.decodeIfPresent(Double.self, forKey: .definition) ?? 0
        noiseReduction = try values.decodeIfPresent(Double.self, forKey: .noiseReduction) ?? 0
        sharpness = try values.decodeIfPresent(Double.self, forKey: .sharpness) ?? 0
        vignette = try values.decodeIfPresent(Double.self, forKey: .vignette) ?? 0
        rgb = try values.decodeIfPresent(TonalRGBAdjustments.self, forKey: .rgb) ?? TonalRGBAdjustments()
        colours = Array((try values.decodeIfPresent([ColourChange].self, forKey: .colours) ?? []).prefix(ColourChange.maxCount))
        curve = try values.decodeIfPresent(BrightnessCurve.self, forKey: .curve)?.normalized()
        depth = try values.decodeIfPresent(DepthAdjustments.self, forKey: .depth)?.normalized()
        temporalNoiseReduction = try values.decodeIfPresent(Bool.self, forKey: .temporalNoiseReduction) ?? false
        motionBlur = Self.clamp(try values.decodeIfPresent(Double.self, forKey: .motionBlur) ?? 0, to: 0...1)
        // Damaged bookkeeping must not cost the person the edit itself.
        autoTweaks = (try? values.decodeIfPresent(AutoBiasSliderRecord.self, forKey: .autoTweaks)) ?? AutoBiasSliderRecord()
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(exposure, forKey: .exposure)
        try values.encode(contrast, forKey: .contrast)
        try values.encode(brilliance, forKey: .brilliance)
        try values.encode(blackPoint, forKey: .blackPoint)
        try values.encode(saturation, forKey: .saturation)
        try values.encode(vibrance, forKey: .vibrance)
        try values.encode(highlights, forKey: .highlights)
        try values.encode(shadows, forKey: .shadows)
        try values.encode(warmth, forKey: .warmth)
        try values.encode(tint, forKey: .tint)
        try values.encode(definition, forKey: .definition)
        try values.encode(noiseReduction, forKey: .noiseReduction)
        try values.encode(sharpness, forKey: .sharpness)
        try values.encode(vignette, forKey: .vignette)
        if !rgb.isIdentity {
            try values.encode(rgb, forKey: .rgb)
        }
        if !colours.isEmpty {
            try values.encode(Array(colours.prefix(ColourChange.maxCount)), forKey: .colours)
        }
        if let curve = curve?.normalized() {
            try values.encode(curve, forKey: .curve)
        }
        if let depth = depth?.normalized() {
            try values.encode(depth, forKey: .depth)
        }
        if temporalNoiseReduction {
            try values.encode(temporalNoiseReduction, forKey: .temporalNoiseReduction)
        }
        if !autoTweaks.isEmpty {
            try values.encode(autoTweaks, forKey: .autoTweaks)
        }
        let normalizedMotionBlur = Self.clamp(motionBlur, to: 0...1)
        if normalizedMotionBlur != 0 {
            try values.encode(normalizedMotionBlur, forKey: .motionBlur)
        }
    }

    public var isValid: Bool {
        [exposure, contrast, brilliance, blackPoint, saturation, vibrance,
         highlights, shadows, warmth, tint, definition, noiseReduction, sharpness, vignette, motionBlur]
            .allSatisfy(\.isFinite)
            && rgb.isValid
            && colours.count <= ColourChange.maxCount
            && colours.allSatisfy(\.isValid)
            && (curve?.isValid ?? true)
            && (depth?.isValid ?? true)
    }

    public var hasValidBounds: Bool {
        exposure.isFinite && (-4...4).contains(exposure)
            && contrast.isFinite && (-1...1).contains(contrast)
            && brilliance.isFinite && (-1...1).contains(brilliance)
            && blackPoint.isFinite && (-1...1).contains(blackPoint)
            && saturation.isFinite && (-1...1).contains(saturation)
            && vibrance.isFinite && (-1...1).contains(vibrance)
            && highlights.isFinite && (-1...1).contains(highlights)
            && shadows.isFinite && (-1...1).contains(shadows)
            && warmth.isFinite && (-1...1).contains(warmth)
            && tint.isFinite && (-1...1).contains(tint)
            && definition.isFinite && (0...1).contains(definition)
            && noiseReduction.isFinite && (0...1).contains(noiseReduction)
            && sharpness.isFinite && (0...1).contains(sharpness)
            && vignette.isFinite && (0...1).contains(vignette)
            && motionBlur.isFinite && (0...1).contains(motionBlur)
            && rgb.isValid
            && colours.count <= ColourChange.maxCount
            && colours.allSatisfy(\.hasValidBounds)
            && (curve?.hasValidBounds ?? true)
            && (depth?.hasValidBounds ?? true)
    }

    public var withoutVignette: PictureAdjustments {
        var copy = self
        copy.vignette = 0
        copy.depth = nil
        copy.curve = copy.curve?.normalized()
        return copy
    }

    public var hasLightAdjustments: Bool {
        exposure != 0 || brilliance != 0 || contrast != 0 || highlights != 0 || shadows != 0 || blackPoint != 0
            || curve?.normalized() != nil
    }

    public mutating func resetLight() {
        exposure = 0
        brilliance = 0
        contrast = 0
        highlights = 0
        shadows = 0
        blackPoint = 0
        curve = nil
        autoTweaks.copy(StyleAutoControl.tone, from: AutoBiasSliderRecord())
    }

    public var hasColorAdjustments: Bool {
        saturation != 0 || vibrance != 0 || warmth != 0 || tint != 0 || !colours.isEmpty
    }

    public mutating func resetColor() {
        saturation = 0
        vibrance = 0
        warmth = 0
        tint = 0
        colours = []
        autoTweaks.copy(StyleAutoControl.temperature.union([.vibrance]), from: AutoBiasSliderRecord())
    }

    public func hasDetailAdjustments(includeVignette: Bool = true) -> Bool {
        definition != 0 || noiseReduction != 0 || temporalNoiseReduction || sharpness != 0 || (includeVignette && vignette != 0)
    }

    public mutating func resetDetail(includeVignette: Bool = true) {
        definition = 0
        noiseReduction = 0
        temporalNoiseReduction = false
        sharpness = 0
        if includeVignette { vignette = 0 }
    }

    public func normalized() -> PictureAdjustments {
        var copy = self
        copy.colours = Array(colours.prefix(ColourChange.maxCount)).map { $0.normalized() }
        copy.curve = curve?.normalized()
        copy.depth = depth?.normalized()
        copy.motionBlur = Self.clamp(motionBlur, to: 0...1)
        return copy
    }

    public var isoEquivalent: Int {
        Int((100 * pow(2, Self.clamp(exposure, to: -4...4))).rounded())
    }

    /// Warmth and Tint as linear white-balance gains. Warmth trades red against blue and
    /// Tint trades green against magenta (positive is magenta). Both hold the luminance of
    /// a neutral to within 3%, so neither slider doubles as an exposure control.
    var whiteBalanceGains: SIMD3<Float> {
        let warm = Float(Self.clamp(warmth, to: -1...1))
        let magenta = Float(Self.clamp(tint, to: -1...1))
        return SIMD3(1 + 0.20 * warm, 1, 1 - 0.22 * warm)
            * SIMD3(1 + 0.20 * magenta, 1 - 0.08 * magenta, 1 + 0.20 * magenta)
    }

    /// Exposure, warmth and tint as linear gains, matching the picture kernel. A
    /// scene-referred source applies them ahead of its rendering curve.
    var sceneGains: SIMD3<Float> {
        whiteBalanceGains * Float(exp2(Self.clamp(exposure, to: -4...4)))
    }

    package static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : 0
    }
}

extension GradeEngine {
    /// Adjust picture tone and detail. When `includeVignette` is false, the caller applies
    /// `applyVignette` after geometry and crop so the vignette centres on the delivered frame.
    public func adjustPicture(_ source: CIImage, with adjustments: PictureAdjustments,
                              includeVignette: Bool = true,
                              skipSpatialNoiseReduction: Bool = false) -> CIImage {
        var unusedEntry: CIImage?
        return adjustPicture(
            source,
            with: adjustments,
            includeVignette: includeVignette,
            skipSpatialNoiseReduction: skipSpatialNoiseReduction,
            captureSelectiveColourEntry: false,
            selectiveColourEntry: &unusedEntry
        )
    }

    func adjustPicture(_ source: CIImage, with adjustments: PictureAdjustments,
                       includeVignette: Bool = true,
                       skipSpatialNoiseReduction: Bool = false,
                       captureSelectiveColourEntry: Bool,
                       selectiveColourEntry: inout CIImage?) -> CIImage {
        if adjustments.withoutDepth.isIdentity {
            if captureSelectiveColourEntry { selectiveColourEntry = source }
            return source
        }
        let extent = source.extent
        var image = source
        if !skipSpatialNoiseReduction {
            let denoise = PictureAdjustments.clamp(adjustments.noiseReduction, to: 0...1)
            if denoise > 0 {
                image = reduceNoise(image, amount: denoise)
            }
        }
        let contrast = PictureAdjustments.clamp(adjustments.contrast, to: -1...1)
        let brilliance = PictureAdjustments.clamp(adjustments.brilliance, to: -1...1)
        let blackPoint = PictureAdjustments.clamp(adjustments.blackPoint, to: -1...1)
        let saturation = PictureAdjustments.clamp(adjustments.saturation, to: -1...1)
        let vibrance = PictureAdjustments.clamp(adjustments.vibrance, to: -1...1)
        let highlights = PictureAdjustments.clamp(adjustments.highlights, to: -1...1)
        let shadows = PictureAdjustments.clamp(adjustments.shadows, to: -1...1)
        let gains = adjustments.sceneGains
        let hasTone = [contrast, brilliance, blackPoint, saturation, vibrance, highlights, shadows]
            .contains(where: { $0 != 0 })
        if hasTone || gains != .one, let kernel = Self.pictureKernel {
            image = StyleKernels.apply(kernel, to: image, arguments: [
                StyleKernels.vector(gains),
                CIVector(x: contrast, y: brilliance, z: saturation, w: blackPoint),
                CIVector(x: highlights, y: shadows, z: vibrance, w: 0)
            ])
        }
        if !adjustments.rgb.isIdentity {
            image = applyTonalRGB(image, with: adjustments.rgb)
        }
        if captureSelectiveColourEntry {
            selectiveColourEntry = image
        }
        if adjustments.hasEffectiveSelectiveColours {
            image = applySelectiveColours(image, with: adjustments.colours)
        }
        if adjustments.hasBrightnessCurve {
            image = applyBrightnessCurve(image, with: adjustments.curve)
        }
        let definition = PictureAdjustments.clamp(adjustments.definition, to: 0...1)
        if definition > 0, !extent.isInfinite, !extent.isEmpty, let kernel = Self.definitionKernel {
            let blurred = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [
                "inputRadius": Self.definitionRadius(for: extent)
            ]).cropped(to: extent)
            image = StyleKernels.apply(kernel, to: image, arguments: [blurred, definition * 0.65])
        }
        let sharpness = PictureAdjustments.clamp(adjustments.sharpness, to: 0...1)
        if sharpness > 0 {
            image = image.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                "inputSharpness": sharpness,
                "inputRadius": Self.sharpenRadius(for: extent)
            ]).cropped(to: extent)
        }
        if includeVignette {
            image = applyVignette(image, amount: adjustments.vignette)
        }
        return image
    }

    private static func detailScale(for extent: CGRect) -> CGFloat {
        let longEdge = max(extent.width, extent.height)
        guard longEdge.isFinite, !extent.isEmpty else { return 1 }
        return longEdge / rawPreviewLongEdge
    }

    public func applyVignette(_ source: CIImage, amount: Double) -> CIImage {
        let vignette = PictureAdjustments.clamp(amount, to: 0...1)
        let extent = source.extent
        guard vignette > 0, !extent.isInfinite, !extent.isEmpty else { return source }
        return source.applyingFilter("CIVignetteEffect", parameters: [
            "inputCenter": CIVector(x: extent.midX, y: extent.midY),
            "inputRadius": min(extent.width, extent.height) * 0.48,
            "inputIntensity": vignette * 1.6,
            "inputFalloff": 0.8
        ]).cropped(to: extent)
    }

    static func sharpenRadius(for extent: CGRect) -> Double {
        1.69 * min(6, max(0.5, Self.detailScale(for: extent)))
    }

    /// Definition's local-contrast radius: 2% of the long edge, so a 2400 px preview and a
    /// full-resolution export enhance the same structures.
    static func definitionRadius(for extent: CGRect) -> Double {
        48 * min(6, max(0.05, Self.detailScale(for: extent)))
    }

    private func reduceNoise(_ image: CIImage, amount: Double) -> CIImage {
        let extent = image.extent
        func filtered(_ image: CIImage) -> CIImage {
            image.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.1 * amount,
                "inputSharpness": 0.4,
            ]).cropped(to: image.extent)
        }
        let scale = Self.detailScale(for: extent)
        guard scale > 1, let kernel = Self.denoiseDifference else { return filtered(image) }
        // CINoiseReduction has a fixed footprint. Filter at the preview scale and
        // restore only the correction so the original high-resolution detail survives.
        let shrink = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
        let proxy = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
            "inputScale": 1 / scale,
        ]).cropped(to: extent.applying(shrink))
        let restore = shrink.inverted()
        return StyleKernels.apply(kernel, to: image, arguments: [
            proxy.clampedToExtent().transformed(by: restore),
            filtered(proxy).clampedToExtent().transformed(by: restore),
        ])
    }

    private static let denoiseDifference = CIColorKernel(source: """
        kernel vec4 denoiseDifference(__sample original, __sample proxy, __sample filtered) {
            vec4 p = unpremultiply(original);
            vec3 correction = unpremultiply(filtered).rgb - unpremultiply(proxy).rgb;
            return premultiply(vec4(max(vec3(0.0), p.rgb + correction), p.a));
        }
        """)

    /// Luminance-only local contrast. The difference from the blurred surround is soft-limited
    /// to +/-0.2 and weighted toward the midtones, so for any surround the output stays in
    /// range, keeps black and white, and rises with the input (slope >= 0.48).
    private static let definitionKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 definition(__sample pixel, __sample blurred, float amount) {
            vec4 p = unpremultiply(pixel);
            float y = luma(p.rgb);
            float detail = y - luma(unpremultiply(blurred).rgb);
            detail /= 1.0 + abs(detail) / 0.2;
            float t = clamp(y, 0.0, 1.0);
            float change = amount * detail * 4.0 * t * (1.0 - t);
            return premultiply(vec4(max(vec3(0.0), p.rgb + vec3(change)), p.a));
        }
        """)

    // Mirrored step for step by `ColourReference.picture`.
    private static let pictureKernel = CIColorKernel(source: StyleKernels.rec709 + StyleKernels.oklab
                                                     + StyleKernels.pivotContrast + """
        // Endpoint-preserving tone adjustments (vanish at 0 and 1) with strictly
        // positive derivative (>= 0.15) for every slider combination in [-1, 1]^3.
        float toneAdjust(float x, float highlights, float shadows, float brilliance) {
            if (x <= 0.0 || x >= 1.0) { return x; }
            float inv = 1.0 - x;
            float inv2 = inv * inv;
            float x2 = x * x;
            float shadowWeight = x * inv2 * inv;
            float highlightWeight = x2 * x * inv;
            float midtoneWeight = x2 * inv2;
            return x + 0.85 * shadows * shadowWeight
                + 0.85 * highlights * highlightWeight
                + 1.80 * brilliance * midtoneWeight;
        }

        // Black Point reshapes the toe below encoded middle gray (0.409) and nothing above it.
        // A positive amount deepens: the slope is >= 1 and values under the new black point
        // (0.09 at +1) reach 0. A negative amount lifts black to 0.15 with slope >= 0.26.
        // A negative channel (a wide-gamut colour in Rec.709 coordinates) moves with black, by
        // the same offset, so it stays continuous at black and at a zero amount.
        float blackPointToe(float x, float amount) {
            if (x >= 0.409) { return x; }
            if (x < 0.0) { return x + max(0.0, -0.15 * amount); }
            float weight = 1.0 - x / 0.409;
            return max(0.0, x - 0.15 * amount * weight * weight);
        }

        // color holds (contrast, brilliance, saturation, blackPoint) and
        // tone holds (highlights, shadows, vibrance, unused). Saturation and Vibrance scale Oklab chroma
        // at constant lightness and hue, with a soft knee at the gamut boundary (StyleKernels.oklab).
        kernel vec4 picture(__sample pixel, vec3 gains, vec4 color, vec4 tone) {
            vec4 p = unpremultiply(pixel);
            // Negative channels carry wide-gamut colour in Rec.709 coordinates. Gains, tone, contrast and black
            // point are defined there and keep them; the Oklab chroma steps fit to the gamut themselves.
            vec3 rgb = p.rgb;
            if (gains.r != 1.0 || gains.g != 1.0 || gains.b != 1.0) {
                rgb = displayRGB(linearRGB(rgb) * gains);
            }

            rgb = vec3(
                toneAdjust(rgb.r, tone.x, tone.y, color.y),
                toneAdjust(rgb.g, tone.x, tone.y, color.y),
                toneAdjust(rgb.b, tone.x, tone.y, color.y)
            );
            float slope = exp2(color.x * 0.85);
            rgb = vec3(
                pivotContrast(rgb.r, slope),
                pivotContrast(rgb.g, slope),
                pivotContrast(rgb.b, slope)
            );
            if (color.w != 0.0) {
                rgb = vec3(
                    blackPointToe(rgb.r, color.w),
                    blackPointToe(rgb.g, color.w),
                    blackPointToe(rgb.b, color.w)
                );
            }
            if (color.z != 0.0) {
                rgb = scaleChroma(rgb, 1.0 + color.z);
            }
            if (tone.z != 0.0) {
                rgb = applyVibrance(rgb, tone.z);
            }
            return premultiply(vec4(rgb, p.a));
        }
        """)
}
