import CoreImage
import Foundation

public struct PictureAdjustments: Codable, Equatable, Sendable {
    public var exposure = 0.0
    public var contrast = 0.0
    public var brilliance = 0.0
    public var saturation = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var warmth = 0.0
    public var noiseReduction = 0.0
    public var sharpness = 0.0
    public var vignette = 0.0

    public init() {}

    public var isoEquivalent: Int {
        Int((100 * pow(2, Self.clamp(exposure, to: -4...4))).rounded())
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : 0
    }
}

extension GradeEngine {
    public func adjustPicture(_ source: CIImage, with adjustments: PictureAdjustments) -> CIImage {
        guard adjustments != PictureAdjustments() else { return source }
        let extent = source.extent
        var image = source
        let denoise = PictureAdjustments.clamp(adjustments.noiseReduction, to: 0...1)
        if denoise > 0 {
            image = image.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": 0.1 * denoise,
                "inputSharpness": 0.4
            ]).cropped(to: extent)
        }
        let exposure = PictureAdjustments.clamp(adjustments.exposure, to: -4...4)
        let contrast = PictureAdjustments.clamp(adjustments.contrast, to: -1...1)
        let brilliance = PictureAdjustments.clamp(adjustments.brilliance, to: -1...1)
        let saturation = PictureAdjustments.clamp(adjustments.saturation, to: -1...1)
        let highlights = PictureAdjustments.clamp(adjustments.highlights, to: -1...1)
        let shadows = PictureAdjustments.clamp(adjustments.shadows, to: -1...1)
        let warmth = PictureAdjustments.clamp(adjustments.warmth, to: -1...1)
        if let kernel = Self.pictureKernel,
           [exposure, contrast, brilliance, saturation, highlights, shadows, warmth].contains(where: { $0 != 0 }) {
            image = StyleKernels.apply(kernel, to: image, arguments: [
                pow(2, exposure),
                CIVector(x: contrast, y: brilliance, z: saturation, w: warmth),
                CIVector(x: highlights, y: shadows)
            ])
        }
        let sharpness = PictureAdjustments.clamp(adjustments.sharpness, to: 0...1)
        if sharpness > 0 {
            image = image.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                "inputSharpness": sharpness
            ]).cropped(to: extent)
        }
        let vignette = PictureAdjustments.clamp(adjustments.vignette, to: 0...1)
        if vignette > 0, !extent.isInfinite, !extent.isEmpty {
            image = image.applyingFilter("CIVignetteEffect", parameters: [
                "inputCenter": CIVector(x: extent.midX, y: extent.midY),
                "inputRadius": min(extent.width, extent.height) * 0.48,
                "inputIntensity": vignette * 1.6,
                "inputFalloff": 0.8
            ]).cropped(to: extent)
        }
        return image
    }

    private static let pictureKernel = CIColorKernel(source: """
        float linearValue(float value) {
            return value < 0.081 ? value / 4.5 : pow((value + 0.099) / 1.099, 1.0 / 0.45);
        }

        float displayValue(float value) {
            return value < 0.018 ? 4.5 * value : 1.099 * pow(value, 0.45) - 0.099;
        }

        kernel vec4 picture(__sample pixel, float gain, vec4 color, vec2 tone) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = vec3(linearValue(p.r), linearValue(p.g), linearValue(p.b)) * gain;
            rgb *= vec3(1.0 + 0.20 * color.w, 1.0, 1.0 - 0.22 * color.w);
            rgb = vec3(displayValue(rgb.r), displayValue(rgb.g), displayValue(rgb.b));

            vec3 luma = vec3(0.2126, 0.7152, 0.0722);
            float lightness = dot(rgb, luma);
            float shadowWeight = 1.0 - smoothstep(0.0, 0.66, lightness);
            float highlightWeight = smoothstep(0.34, 1.0, lightness);
            float midtoneWeight = max(0.0, lightness * (1.0 - lightness));
            float brilliance = color.y * (0.65 * midtoneWeight - 0.14 * highlightWeight);
            rgb += 0.20 * tone.y * shadowWeight + 0.24 * tone.x * highlightWeight + brilliance;
            rgb = (rgb - 0.5) * exp2(color.x * 0.85) + 0.5;
            rgb = mix(vec3(dot(rgb, luma)), rgb, 1.0 + color.z);
            return premultiply(vec4(max(vec3(0.0), rgb), p.a));
        }
        """)
}
