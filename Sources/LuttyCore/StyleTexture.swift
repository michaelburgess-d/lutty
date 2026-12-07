import CoreImage
import CoreMedia
import Foundation

public struct StyleTexture: Codable, Equatable, Sendable {
    public var glow: Double
    public var grain: Double
    /// A red-orange halo around bright highlights, like light scattered back through colour film from its base.
    public var halation: Double

    public init(glow: Double = 0, grain: Double = 0, halation: Double = 0) {
        self.glow = glow
        self.grain = grain
        self.halation = halation
    }

    private enum CodingKeys: String, CodingKey {
        case glow, grain, halation
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        glow = try values.decodeIfPresent(Double.self, forKey: .glow) ?? 0
        grain = try values.decodeIfPresent(Double.self, forKey: .grain) ?? 0
        halation = try values.decodeIfPresent(Double.self, forKey: .halation) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(glow, forKey: .glow)
        try values.encode(grain, forKey: .grain)
        // Written only when set, so textures saved before halation existed keep their exact form.
        if halation != 0 { try values.encode(halation, forKey: .halation) }
    }

    static func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }

    var blooms: Bool { Self.unit(glow) > 0 || Self.unit(halation) > 0 }
    public var isActive: Bool { blooms || Self.unit(grain) > 0 }

    // Display sources bloom in display-linear light above 0.65 with a 0.25 knee.
    static let displayThreshold = CIVector(x: 0.65, y: 0.25)
    static let displayIntensity = (glow: 1.4, halation: 1.1)
    // Scene sources bloom in scene light above 1.0 (about 2.5 stops over gray) with a 0.4 knee. Scene highlights
    // carry far more energy than display ones, so the same slider adds a quarter of the excess light.
    static let sceneThreshold = CIVector(x: 1.0, y: 0.4)
    static let sceneIntensity = (glow: 0.35, halation: 0.3)
    /// Linear Rec.709 halation colour: red with some orange. Its luminance is 0.42 of the halo's.
    static let halationTint = CIVector(x: 1.0, y: 0.28, z: 0.06)

    /// Glow and halation on a display-referred image, then grain at a single strength. Grade rendering
    /// instead places grain after the crop (`GradeEngine.renderPicture`).
    func apply(to image: CIImage, strength: Double, at time: Double? = nil,
               referenceBounds: CGRect? = nil) -> CIImage {
        let bounds = image.extent
        guard !bounds.isInfinite, !bounds.isEmpty,
              bounds.width.isFinite, bounds.height.isFinite else { return image }
        var result = applyBloom(to: image, strength: strength, referenceBounds: referenceBounds)
        let grain = Self.unit(grain) * (strength.isFinite ? strength : 0)
        if grain > 0 {
            let reference = Self.valid(referenceBounds) ?? bounds
            result = Self.applyGrain(to: result, amount: Self.constant(grain, extent: bounds), reference: reference,
                                     at: time)
        }
        return result
    }

    /// Glow and halation on a display-referred image, in display-linear light.
    func applyBloom(to image: CIImage, strength: Double, referenceBounds: CGRect? = nil) -> CIImage {
        let scale = strength.isFinite ? min(1, max(0, strength)) : 0
        let glow = Self.unit(glow) * scale
        let halation = Self.unit(halation) * scale
        guard glow > 0 || halation > 0, let add = Self.addLightKernel else { return image }
        let bounds = image.extent
        guard !bounds.isInfinite, !bounds.isEmpty else { return image }
        let reference = Self.valid(referenceBounds) ?? bounds
        guard let blurs = Self.highlightBlurs(of: image, threshold: Self.displayThreshold, bounds: bounds,
                                              reference: reference),
              let light = Self.bloomLight(blurs, glow: Self.displayIntensity.glow * glow,
                                          halation: Self.displayIntensity.halation * halation, bounds: bounds) else {
            return image
        }
        return add.apply(extent: bounds, arguments: [image, light]) ?? image
    }

    static func valid(_ rect: CGRect?) -> CGRect? {
        guard let rect, !rect.isInfinite, !rect.isEmpty, rect.width.isFinite, rect.height.isFinite else { return nil }
        return rect
    }

    /// Thresholds bright light with a C1 soft knee and blurs it at 0.8%, 2.4% and 6% of the reference's short edge.
    static func highlightBlurs(of image: CIImage, threshold: CIVector, bounds: CGRect,
                               reference: CGRect) -> (CIImage, CIImage, CIImage)? {
        guard let kernel = glowThresholdKernel,
              let bright = kernel.apply(extent: bounds, arguments: [image, threshold]) else { return nil }
        let clampedBright = bright.clampedToExtent()
        let shortEdge = max(1, min(reference.width, reference.height))
        func blur(_ radius: CGFloat) -> CIImage {
            clampedBright.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius]).cropped(to: bounds)
        }
        return (blur(max(1.0, shortEdge * 0.008)), blur(max(2.0, shortEdge * 0.024)), blur(max(4.0, shortEdge * 0.060)))
    }

    /// Linear light to add: bloom from all three blurs, and a tinted halo from the two tighter ones.
    static func bloomLight(_ blurs: (CIImage, CIImage, CIImage), glow: Double, halation: Double,
                           bounds: CGRect) -> CIImage? {
        bloomLightKernel?.apply(extent: bounds, arguments: [
            blurs.0, blurs.1, blurs.2, CIVector(x: glow, y: halation), halationTint,
        ])
    }

    static func scaled(_ light: CIImage, by mask: CIImage) -> CIImage {
        maskKernel?.apply(extent: light.extent, arguments: [light, mask]) ?? light
    }

    static func sum(_ first: CIImage, _ second: CIImage) -> CIImage {
        sumKernel?.apply(extent: first.extent.union(second.extent), arguments: [first, second]) ?? first
    }

    /// An opaque image holding `value` in every channel, for grain amounts.
    static func constant(_ value: Double, extent: CGRect) -> CIImage {
        CIImage(color: .black).cropped(to: extent).applyingFilter("CIColorMatrix", parameters: [
            "inputBiasVector": CIVector(x: value, y: value, z: value, w: 0),
        ])
    }

    /// Adds film grain whose strength per pixel is `amount`'s red channel (1 is full grain). Grain size and
    /// placement follow `reference`, the delivered picture, so a crop or an export size never enlarges it.
    static func applyGrain(to image: CIImage, amount: CIImage, reference: CGRect, at time: Double?) -> CIImage {
        guard let generator = grainNoiseKernel, let composite = grainCompositeKernel else { return image }
        let bounds = image.extent
        guard !bounds.isInfinite, !bounds.isEmpty else { return image }
        let (seedX, seedY) = grainSeed(for: time)
        let origin = reference.origin
        let settings = CIVector(x: origin.x, y: origin.y, z: seedX, w: seedY)
        let canvas = CIImage(color: .black).cropped(to: bounds)
        guard var noise = generator.apply(extent: bounds, arguments: [canvas, settings]) else { return image }
        let shortEdge = max(1, min(reference.width, reference.height))
        let sigma = shortEdge * 0.0007
        let rmsCompensation: Double
        if sigma >= 0.25 {
            noise = noise.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": sigma])
                .cropped(to: bounds)
            rmsCompensation = gaussianRMSCompensation(sigma: sigma)
        } else {
            rmsCompensation = 1.0
        }
        // Noise is centered at 0.5 with scale 0.125 (unit standard deviation before blur).
        // Compensate the blur attenuation so perceived grain RMS is consistent across resolutions.
        let decodeScale = rmsCompensation / 0.125
        return composite.apply(extent: bounds, arguments: [
            image, noise, amount, CIVector(x: decodeScale, y: 0.036),
        ]) ?? image
    }

    /// Deterministic per-frame seed derived from presentation time.
    /// Stills (`time == nil`) map to a fixed seed; video frames at distinct times get uncorrelated seeds.
    private static func grainSeed(for time: Double?) -> (Double, Double) {
        let tick: UInt64
        if let time, time.isFinite, abs(time) < 1e12 {
            // Quantize to 600 ticks per second to absorb timestamp rounding at common frame rates.
            let quantized = Int64((time * 600.0).rounded())
            tick = UInt64(bitPattern: quantized)
        } else {
            tick = 0
        }
        func mix(_ value: UInt64) -> UInt64 {
            var z = value &+ 0x9e37_79b9_7f4a_7c15
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
        let h1 = mix(tick ^ 0x243f_6a88_85a3_08d3)
        let h2 = mix(h1 ^ 0x1319_8a2e_0370_7344)
        // Keep seeds in [1, 257] so 32-bit float CIKL coordinates retain full precision.
        let sx = 1.0 + Double(h1 & 0xFFFF) / 65535.0 * 256.0
        let sy = 1.0 + Double(h2 & 0xFFFF) / 65535.0 * 256.0
        return (sx, sy)
    }

    /// Estimate the inverse RMS attenuation of 2D Gaussian blur on independent pixel noise.
    private static func gaussianRMSCompensation(sigma: Double) -> Double {
        let radius = max(1, Int(ceil(3.5 * sigma)))
        let invTwoSigmaSq = 1.0 / (2.0 * sigma * sigma)
        var sum = 0.0
        var sumSq = 0.0
        for k in -radius...radius {
            let w = exp(-Double(k * k) * invTwoSigmaSq)
            sum += w
            sumSq += w * w
        }
        return sumSq > 0 ? (sum * sum) / sumSq : 1.0
    }

    // threshold holds (threshold, knee) in linear light.
    private static let glowThresholdKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 highlightThreshold(__sample pixel, vec2 threshold) {
            float knee = threshold.y;
            vec4 value = unpremultiply(pixel);
            vec3 lin = linearRGB(value.rgb);
            float brightness = max(lin.r, max(lin.g, lin.b));
            float soft = clamp(brightness - (threshold.x - knee), 0.0, 2.0 * knee);
            soft = (soft * soft) / (4.0 * knee);
            float contribution = max(soft, brightness - threshold.x);
            float scale = brightness > 0.00001 ? contribution / brightness : 0.0;
            return vec4(max(vec3(0.0), lin) * (scale * value.a), 1.0);
        }
        """)

    // intensity holds (glow, halation). The blurs hold linear light, not encoded values.
    private static let bloomLightKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 bloomLight(__sample blur1, __sample blur2, __sample blur3, vec2 intensity, vec3 tint) {
            vec3 bloom = max(vec3(0.0), blur1.rgb * 0.50 + blur2.rgb * 0.35 + blur3.rgb * 0.15);
            vec3 halo = max(vec3(0.0), blur1.rgb * 0.65 + blur2.rgb * 0.35);
            return vec4(bloom * intensity.x + vec3(luma(halo)) * tint * intensity.y, 1.0);
        }
        """)

    private static let addLightKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 addHighlightLight(__sample original, __sample light) {
            vec4 value = unpremultiply(original);
            vec3 combined = linearRGB(value.rgb) + max(vec3(0.0), light.rgb);
            return premultiply(vec4(displayRGB(combined), value.a));
        }
        """)

    private static let maskKernel = CIColorKernel(source: """
        kernel vec4 scaleByMask(__sample light, __sample mask) {
            return vec4(light.rgb * clamp(mask.r, 0.0, 1.0), 1.0);
        }
        """)

    private static let sumKernel = CIColorKernel(source: """
        kernel vec4 sumLight(__sample first, __sample second) {
            return vec4(first.rgb + second.rgb, 1.0);
        }
        """)

    private static let grainNoiseKernel = CIColorKernel(source: """
        vec4 hash43(vec3 p) {
            vec4 p4 = fract(vec4(p.xyzx) * vec4(0.1031, 0.1030, 0.0973, 0.1099));
            p4 += dot(p4, p4.wzxy + 33.33);
            return fract((p4.xxyz + p4.yzzw) * p4.zywx);
        }
        kernel vec4 generateGrain(__sample ignored, vec4 settings) {
            vec2 coord = floor(destCoord() - settings.xy);
            vec4 n1 = hash43(vec3(coord + vec2(settings.z, settings.w), settings.z * 0.37 + 1.13));
            vec4 n2 = hash43(vec3(coord + vec2(settings.w * 1.7 + 19.3, settings.z * 1.3 + 7.1),
                                  settings.w * 0.53 + 2.71));
            vec4 n3 = hash43(vec3(coord + vec2(settings.z * 2.1 + 41.7, settings.w * 0.9 + 53.9),
                                  (settings.z + settings.w) * 0.29 + 5.17));
            // Sum of 3 independent uniforms -> Irwin-Hall(3) Gaussian approximation, normalized to unit std dev.
            vec4 gauss = (n1 + n2 + n3 - vec4(1.5)) * 2.0;
            // 75% shared luminance grain + 25% per-channel dye-cloud decorrelation, re-normalized to unit std dev.
            vec3 rgb = (vec3(gauss.a) * 0.75 + gauss.rgb * 0.25) * 1.264911;
            return vec4(vec3(0.5) + rgb * 0.125, 1.0);
        }
        """)

    // settings holds (decode scale, amplitude per unit amount). amount is premultiplied, so a transparent
    // amount pixel (outside the picture) adds no grain.
    private static let grainCompositeKernel = CIColorKernel(source: """
        kernel vec4 applyGrain(__sample pixel, __sample noiseSample, __sample amount, vec2 settings) {
            vec4 value = unpremultiply(pixel);
            vec3 grain = (noiseSample.rgb - vec3(0.5)) * settings.x;
            float luma = clamp(dot(value.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
            // Luminance envelope peaks near perceptual middle gray (~0.42) and vanishes at clipped black and white.
            float midWeight = 2.5980762 * luma * (1.0 - luma) * (2.0 - luma);
            float strength = settings.y * max(0.0, amount.r);
            vec3 outRGB = clamp(value.rgb + grain * (midWeight * strength),
                                min(value.rgb, vec3(0.0)), max(value.rgb, vec3(1.0)));
            return premultiply(vec4(outRGB, value.a));
        }
        """)
}

/// A graded, cropped picture and the grain still to add to it.
struct RenderedPicture {
    let picture: CIImage
    /// Grain amount per pixel (red channel, 1 is full grain), in the picture's coordinates.
    let grain: CIImage?
    /// Where text is laid out when the whole canvas is shown: the delivered crop. Nil lays text over the picture.
    var textFrame: CGRect? = nil

    func applyingGrain(at time: Double?) -> CIImage {
        guard let grain else { return picture }
        return StyleTexture.applyGrain(to: picture, amount: grain, reference: picture.extent, at: time)
    }
}

extension GradeEngine {
    /// Glow and halation of a scene-rendered grade, as linear scene light to add before the rendering curve.
    /// Each style layer with texture contributes inside its brush or smart mask using the shared neutral guide.
    func sceneBloom(_ image: CIImage, with grade: Grade, auto: AutoAdjustment?,
                    shotMatch: ShotMatchLayer? = nil, at time: Double?,
                    sourceTime: CMTime? = nil,
                    referenceBounds: CGRect, precomputedSceneLight: CIImage? = nil,
                    guideSource: CIImage? = nil,
                    coverageMemo: StyleCoverageMemo? = nil,
                    resolve: (String) -> Cube?) -> CIImage? {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return nil }
        let effectiveGuide = guideSource ?? maskGuideImage(image, with: grade)
        let activeLayers: [(layer: StyleLayerDecision, coverage: StyleLayerCoverage, envelope: Double)] = grade.styleLayers.compactMap { layer in
            let envelope = layer.timeEnvelope(at: time)
            guard layer.enabled, layer.texture?.blooms == true,
                  envelope > 0,
                  PictureAdjustments.clamp(layer.strength, to: 0...1) * envelope > 0 else { return nil }
            let coverage: StyleLayerCoverage
            if let cached = coverageMemo?[layer.id] {
                coverage = cached
            } else {
                let computed = Self.coverage(
                    of: layer, extent: extent, mattes: grade.smartMattes,
                    depthMap: grade.depthMap, at: time, sourceTime: sourceTime,
                    timeline: grade.timeline, guideSource: effectiveGuide
                )
                coverageMemo?[layer.id] = computed
                coverage = computed
            }
            if case .none = coverage { return nil }
            return (layer, coverage, envelope)
        }
        guard !activeLayers.isEmpty else { return nil }
        let light = precomputedSceneLight ?? sceneLight(image, with: grade, auto: auto, shotMatch: shotMatch)
        let reference = StyleTexture.valid(referenceBounds) ?? extent
        guard let blurs = StyleTexture.highlightBlurs(of: light, threshold: StyleTexture.sceneThreshold,
                                                      bounds: extent, reference: reference) else { return nil }
        var total: CIImage?
        for (layer, coverage, envelope) in activeLayers {
            guard let texture = layer.texture else { continue }
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1) * envelope
            guard var contribution = StyleTexture.bloomLight(
                blurs, glow: StyleTexture.sceneIntensity.glow * StyleTexture.unit(texture.glow) * strength,
                halation: StyleTexture.sceneIntensity.halation * StyleTexture.unit(texture.halation) * strength,
                bounds: extent) else { continue }
            if case .mask(let mask) = coverage {
                contribution = StyleTexture.scaled(contribution, by: mask)
            }
            total = total.map { StyleTexture.sum($0, contribution) } ?? contribution
        }
        return total
    }

    /// Applies a vignette centered and sized on the crop while retaining the source extent.
    func applyVignette(_ amount: Double, to source: CIImage, in bounds: CGRect) -> CIImage {
        let vignette = PictureAdjustments.clamp(amount, to: 0...1)
        let extent = source.extent
        guard vignette > 0, !extent.isInfinite, !extent.isEmpty else { return source }
        let target = (!bounds.isInfinite && !bounds.isEmpty && bounds.width.isFinite && bounds.height.isFinite)
            ? bounds : extent
        return source.applyingFilter("CIVignetteEffect", parameters: [
            "inputCenter": CIVector(x: target.midX, y: target.midY),
            "inputRadius": min(target.width, target.height) * 0.48,
            "inputIntensity": vignette * 1.6,
            "inputFalloff": 0.8,
        ]).cropped(to: extent)
    }
}
