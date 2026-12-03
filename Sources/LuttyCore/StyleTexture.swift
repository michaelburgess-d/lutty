import CoreImage
import Foundation

public struct StyleTexture: Codable, Equatable, Sendable {
    public var glow: Double
    public var grain: Double

    public init(glow: Double = 0, grain: Double = 0) {
        self.glow = glow
        self.grain = grain
    }

    func apply(to image: CIImage, strength: Double) -> CIImage {
        let glow = glow.isFinite ? min(1, max(0, glow)) * strength : 0
        let grain = grain.isFinite ? min(1, max(0, grain)) * strength : 0
        guard glow > 0 || grain > 0 else { return image }
        let bounds = image.extent
        var result = image
        if glow > 0 {
            result = result.applyingFilter("CIBloom", parameters: [
                "inputRadius": max(2, min(bounds.width, bounds.height) * 0.012),
                "inputIntensity": 0.22 * glow,
            ]).cropped(to: bounds)
        }
        if grain > 0, let kernel = Self.grainKernel {
            let scale = min(bounds.width, bounds.height)
            let alignment = CIVector(x: bounds.minX, y: bounds.minY, z: 850 / max(1, scale), w: grain)
            result = kernel.apply(extent: bounds, arguments: [result, alignment]) ?? result
        }
        return result
    }

    private static let grainKernel = CIColorKernel(source: """
        kernel vec4 filmGrain(__sample pixel, vec4 settings) {
            vec4 value = unpremultiply(pixel);
            vec2 point = floor((destCoord() - settings.xy) * settings.z);
            vec3 p = fract(vec3(point.x, point.y, point.x) * 0.1031);
            p += dot(p, p.yzx + 33.33);
            float noise = fract((p.x + p.y) * p.z) - 0.5;
            float luma = clamp(dot(value.rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
            float amplitude = 0.11 * settings.w * (0.3 + 0.7 * sin(luma * 3.14159265));
            return premultiply(vec4(value.rgb + noise * amplitude, value.a));
        }
        """)
}
