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

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, brilliance, blackPoint, saturation, vibrance
        case highlights, shadows, warmth, tint, definition, noiseReduction, sharpness, vignette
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
    }

    public var isoEquivalent: Int {
        Int((100 * pow(2, Self.clamp(exposure, to: -4...4))).rounded())
    }

    /// Exposure and warmth as linear gains, matching the picture kernel. A
    /// scene-referred source applies them ahead of its rendering curve.
    var sceneGains: SIMD3<Float> {
        let gain = Float(exp2(Self.clamp(exposure, to: -4...4)))
        let warm = Float(Self.clamp(warmth, to: -1...1))
        return SIMD3(1 + 0.20 * warm, 1, 1 - 0.22 * warm) * gain
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : 0
    }
}

extension GradeEngine {
    /// Adjust picture tone and detail. When `includeVignette` is false, the caller applies
    /// `applyVignette` after geometry and crop so the vignette centres on the delivered frame.
    public func adjustPicture(_ source: CIImage, with adjustments: PictureAdjustments,
                              includeVignette: Bool = true) -> CIImage {
        guard adjustments != PictureAdjustments() else { return source }
        let extent = source.extent
        var image = source
        let denoise = PictureAdjustments.clamp(adjustments.noiseReduction, to: 0...1)
        if denoise > 0 {
            image = reduceNoise(image, amount: denoise)
        }
        let exposure = PictureAdjustments.clamp(adjustments.exposure, to: -4...4)
        let contrast = PictureAdjustments.clamp(adjustments.contrast, to: -1...1)
        let brilliance = PictureAdjustments.clamp(adjustments.brilliance, to: -1...1)
        let blackPoint = PictureAdjustments.clamp(adjustments.blackPoint, to: -1...1)
        let saturation = PictureAdjustments.clamp(adjustments.saturation, to: -1...1)
        let vibrance = PictureAdjustments.clamp(adjustments.vibrance, to: -1...1)
        let highlights = PictureAdjustments.clamp(adjustments.highlights, to: -1...1)
        let shadows = PictureAdjustments.clamp(adjustments.shadows, to: -1...1)
        let warmth = PictureAdjustments.clamp(adjustments.warmth, to: -1...1)
        let tint = PictureAdjustments.clamp(adjustments.tint, to: -1...1)
        let hasExtra = blackPoint != 0 || vibrance != 0 || tint != 0
        let hasBase = [exposure, contrast, brilliance, saturation, highlights, shadows, warmth].contains(where: { $0 != 0 })
        if hasBase || hasExtra {
            if hasExtra, let kernel = Self.extendedPictureKernel {
                image = StyleKernels.apply(kernel, to: image, arguments: [
                    pow(2, exposure),
                    CIVector(x: contrast, y: brilliance, z: saturation, w: warmth),
                    CIVector(x: highlights, y: shadows, z: blackPoint, w: vibrance),
                    tint
                ])
            } else if let kernel = Self.pictureKernel {
                image = StyleKernels.apply(kernel, to: image, arguments: [
                    pow(2, exposure),
                    CIVector(x: contrast, y: brilliance, z: saturation, w: warmth),
                    CIVector(x: highlights, y: shadows)
                ])
            }
        }
        let definition = PictureAdjustments.clamp(adjustments.definition, to: 0...1)
        if definition > 0, !extent.isInfinite, !extent.isEmpty {
            let radius = min(48.0, max(8.0, min(extent.width, extent.height) * 0.04))
            image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                "inputRadius": radius,
                "inputIntensity": definition * 0.65
            ]).cropped(to: extent)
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

    private static let pictureKernel = CIColorKernel(source: StyleKernels.rec709 + StyleKernels.pivotContrast + """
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

        kernel vec4 picture(__sample pixel, float gain, vec4 color, vec2 tone) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = max(vec3(0.0), p.rgb);
            if (gain != 1.0 || color.w != 0.0) {
                vec3 light = linearRGB(rgb) * gain;
                light *= vec3(1.0 + 0.20 * color.w, 1.0, 1.0 - 0.22 * color.w);
                rgb = displayRGB(light);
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
            rgb = mix(vec3(luma(rgb)), rgb, 1.0 + color.z);
            return premultiply(vec4(max(vec3(0.0), rgb), p.a));
        }
        """)

    private static let extendedPictureKernel = CIColorKernel(source: """
        float linearValue(float value) {
            return value < 0.081 ? value / 4.5 : pow((value + 0.099) / 1.099, 1.0 / 0.45);
        }

        float displayValue(float value) {
            return value < 0.018 ? 4.5 * value : 1.099 * pow(value, 0.45) - 0.099;
        }

        kernel vec4 pictureExtended(__sample pixel, float gain, vec4 color, vec4 tone, float tint) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = vec3(linearValue(p.r), linearValue(p.g), linearValue(p.b)) * gain;
            rgb *= vec3(1.0 + 0.20 * color.w + 0.10 * tint, 1.0 - 0.16 * tint, 1.0 - 0.22 * color.w + 0.10 * tint);
            rgb = max(vec3(0.0), rgb);
            rgb = vec3(displayValue(rgb.r), displayValue(rgb.g), displayValue(rgb.b));

            vec3 luma = vec3(0.2126, 0.7152, 0.0722);
            float lightness = dot(rgb, luma);
            float shadowWeight = 1.0 - smoothstep(0.0, 0.66, lightness);
            float highlightWeight = smoothstep(0.34, 1.0, lightness);
            float midtoneWeight = max(0.0, lightness * (1.0 - lightness));
            float brilliance = color.y * (0.65 * midtoneWeight - 0.14 * highlightWeight);
            float blackWeight = 1.0 - smoothstep(0.0, 0.55, lightness);
            rgb += 0.20 * tone.y * shadowWeight + 0.24 * tone.x * highlightWeight + brilliance - 0.16 * tone.z * blackWeight;
            rgb = (rgb - 0.5) * exp2(color.x * 0.85) + 0.5;
            float mx = max(rgb.r, max(rgb.g, rgb.b));
            float mn = min(rgb.r, min(rgb.g, rgb.b));
            float sat = mx > 0.0001 ? (mx - mn) / mx : 0.0;
            float vib = tone.w * (1.0 - sat);
            rgb = mix(vec3(dot(rgb, luma)), rgb, max(0.0, 1.0 + color.z + vib));
            return premultiply(vec4(max(vec3(0.0), rgb), p.a));
        }
        """)
}
