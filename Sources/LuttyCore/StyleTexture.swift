import CoreImage
import Foundation

public struct StyleTexture: Codable, Equatable, Sendable {
    public var glow: Double
    public var grain: Double

    public init(glow: Double = 0, grain: Double = 0) {
        self.glow = glow
        self.grain = grain
    }

    func apply(to image: CIImage, strength: Double, at time: Double? = nil,
               referenceBounds: CGRect? = nil) -> CIImage {
        let glow = glow.isFinite ? min(1, max(0, glow)) * strength : 0
        let grain = grain.isFinite ? min(1, max(0, grain)) * strength : 0
        guard glow > 0 || grain > 0 else { return image }
        let bounds = image.extent
        guard !bounds.isInfinite, !bounds.isEmpty,
              bounds.width.isFinite, bounds.height.isFinite else { return image }
        let reference = referenceBounds.flatMap { rect -> CGRect? in
            (!rect.isInfinite && !rect.isEmpty && rect.width.isFinite && rect.height.isFinite) ? rect : nil
        } ?? bounds
        var result = image
        if glow > 0 {
            result = Self.applyGlow(glow, to: result, bounds: bounds, reference: reference)
        }
        if grain > 0 {
            result = Self.applyGrain(grain, to: result, bounds: bounds, reference: reference, at: time)
        }
        return result
    }

    private static func applyGlow(_ glow: Double, to image: CIImage, bounds: CGRect, reference: CGRect) -> CIImage {
        guard let threshold = glowThresholdKernel, let composite = glowCompositeKernel else { return image }
        // Threshold bright values in linear light with a C1 quadratic soft knee so midtones stay haze-free.
        guard let bright = threshold.apply(extent: bounds, arguments: [image]) else { return image }
        let clampedBright = bright.clampedToExtent()
        let shortEdge = max(1, min(reference.width, reference.height))
        let r1 = max(1.0, shortEdge * 0.008)
        let r2 = max(2.0, shortEdge * 0.024)
        let r3 = max(4.0, shortEdge * 0.060)
        let blur1 = clampedBright.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": r1]).cropped(to: bounds)
        let blur2 = clampedBright.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": r2]).cropped(to: bounds)
        let blur3 = clampedBright.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": r3]).cropped(to: bounds)
        return composite.apply(extent: bounds, arguments: [
            image, blur1, blur2, blur3, NSNumber(value: 1.4 * glow),
        ]) ?? image
    }

    private static func applyGrain(_ grain: Double, to image: CIImage, bounds: CGRect, reference: CGRect,
                                   at time: Double?) -> CIImage {
        guard let generator = grainNoiseKernel, let composite = grainCompositeKernel else { return image }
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
        let amplitude = 0.036 * grain
        return composite.apply(extent: bounds, arguments: [
            image, noise, CIVector(x: decodeScale, y: amplitude),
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

    private static let glowThresholdKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 highlightThreshold(__sample pixel) {
            float threshold = 0.65;
            float knee = 0.25;
            vec4 value = unpremultiply(pixel);
            vec3 lin = linearRGB(value.rgb);
            float brightness = max(lin.r, max(lin.g, lin.b));
            float soft = clamp(brightness - (threshold - knee), 0.0, 2.0 * knee);
            soft = (soft * soft) / (4.0 * knee);
            float contribution = max(soft, brightness - threshold);
            float scale = brightness > 0.00001 ? contribution / brightness : 0.0;
            return vec4(max(vec3(0.0), lin) * (scale * value.a), 1.0);
        }
        """)

    private static let glowCompositeKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 addHighlightBloom(__sample original, __sample blur1, __sample blur2, __sample blur3,
                                      float intensity) {
            vec4 value = unpremultiply(original);
            vec3 base = linearRGB(value.rgb);
            vec3 bloom = blur1.rgb * 0.50 + blur2.rgb * 0.35 + blur3.rgb * 0.15;
            vec3 combined = base + max(vec3(0.0), bloom) * intensity;
            return premultiply(vec4(displayRGB(combined), value.a));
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

    private static let grainCompositeKernel = CIColorKernel(source: """
        kernel vec4 applyGrain(__sample pixel, __sample noiseSample, vec2 settings) {
            vec4 value = unpremultiply(pixel);
            vec3 grain = (noiseSample.rgb - vec3(0.5)) * settings.x;
            float luma = clamp(dot(value.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
            // Luminance envelope peaks near perceptual middle gray (~0.42) and vanishes at clipped black and white.
            float midWeight = 2.5980762 * luma * (1.0 - luma) * (2.0 - luma);
            vec3 outRGB = clamp(value.rgb + grain * (midWeight * settings.y),
                                min(value.rgb, vec3(0.0)), max(value.rgb, vec3(1.0)));
            return premultiply(vec4(outRGB, value.a));
        }
        """)
}

extension GradeEngine {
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
