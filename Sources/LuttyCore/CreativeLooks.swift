import CoreImage
import Foundation

public enum StyleCollection: String, CaseIterable, Sendable {
    case photo = "Photo"
    case artistic = "Artistic"
    case cinematic = "Cinematic"
}

public extension StockLook {
    var collection: StyleCollection {
        switch self {
        case .cyanotype, .silverGelatin, .painterlyEarth: .artistic
        case .orangeBlue, .tealAmber, .violetGold, .neonDusk, .bleachBypass: .cinematic
        default: .photo
        }
    }

    var icon: String {
        switch self {
        case .natural: "circle.slash"
        case .warm, .amber: "sun.max"
        case .cool, .cyanotype: "snowflake"
        case .mono, .mutedMono, .starkMono, .silverGelatin: "circle.lefthalf.filled"
        case .richContrast, .dramatic, .bleachBypass: "circle.righthalf.filled"
        case .vibrant, .luminous: "sparkles"
        case .ethereal, .quiet: "cloud"
        case .painterlyEarth, .roseGold: "paintpalette"
        case .orangeBlue, .tealAmber, .violetGold: "circle.hexagongrid"
        case .neonDusk: "moon.stars"
        }
    }

    var detail: String? { creativePreset?.detail }
}

struct CreativePreset {
    let detail: String
    var contrast = 1.0
    var lift = 0.0
    var midtone = 0.0
    var saturation = 1.0
    var shadows = SIMD3<Double>.zero
    var highlights = SIMD3<Double>.zero
    var protectSkin = 0.0

    func apply(to image: CIImage, strength: Double) -> CIImage {
        guard let kernel = Self.kernel else { return image }
        return kernel.apply(extent: image.extent, arguments: [
            image, CIVector(x: contrast, y: lift, z: midtone, w: saturation),
            CIVector(x: shadows.x, y: shadows.y, z: shadows.z, w: protectSkin),
            CIVector(x: highlights.x, y: highlights.y, z: highlights.z, w: min(1, strength))
        ]) ?? image
    }

    private static let kernel = CIColorKernel(source: StyleKernels.rec709 + """
        float cbrtSafe(float x) {
            return x > 0.0 ? pow(x, 1.0 / 3.0) : 0.0;
        }
        float skinKey(vec3 encodedRGB) {
            vec3 lin = linearRGB(max(encodedRGB, vec3(0.0)));
            float l = 0.4122214708 * lin.r + 0.5363325363 * lin.g + 0.0514459929 * lin.b;
            float m = 0.2119034982 * lin.r + 0.6806995451 * lin.g + 0.1073969566 * lin.b;
            float s = 0.0883024619 * lin.r + 0.2817188376 * lin.g + 0.6299787005 * lin.b;
            float lc = cbrtSafe(l);
            float mc = cbrtSafe(m);
            float sc = cbrtSafe(s);
            float lightness = 0.2104542553 * lc + 0.7936177850 * mc - 0.0040720468 * sc;
            float a = 1.9779984951 * lc - 2.4285922050 * mc + 0.4505937099 * sc;
            float b = 0.0259040371 * lc + 0.7827717662 * mc - 0.8086757660 * sc;
            float chroma = length(vec2(a, b));
            if (lightness <= 0.0 || chroma <= 0.0) { return 0.0; }
            float hue = atan(b, a) * 57.2957795;
            float hueWeight = smoothstep(18.0, 34.0, hue) * (1.0 - smoothstep(60.0, 76.0, hue));
            // Oklab hue and chroma / lightness stay constant under a change in linear exposure.
            float relativeChroma = chroma / lightness;
            float chromaWeight = smoothstep(0.015, 0.040, relativeChroma)
                               * (1.0 - smoothstep(0.125, 0.165, relativeChroma));
            return hueWeight * chromaWeight;
        }
        kernel vec4 creative(__sample pixel, vec4 tone, vec4 shadows, vec4 highlights) {
            vec4 original = unpremultiply(pixel);
            vec3 value = original.rgb;
            float luminance = luma(value);
            float t = clamp(luminance, 0.0, 1.0);
            float curve = mix(t, t * t * (3.0 - 2.0 * t), tone.x - 1.0);
            curve += tone.y * (1.0 - t) + tone.z * 4.0 * t * (1.0 - t);
            float protection = shadows.w > 0.0 ? skinKey(value) * shadows.w : 0.0;
            vec3 chroma = (value - luminance) * mix(tone.w, 1.0, protection);
            float shadowWeight = 1.0 - smoothstep(0.02, 0.66, t);
            float lightWeight = smoothstep(0.26, 0.92, t);
            vec3 tint = mix(vec3(0.0), shadows.xyz * shadowWeight + highlights.xyz * lightWeight,
                            1.0 - protection);
            vec3 graded = clamp(vec3(curve) + chroma + tint, 0.0, 1.0);
            return premultiply(vec4(mix(value, graded, highlights.w), original.a));
        }
        """)
}

extension StockLook {
    var creativePreset: CreativePreset? {
        switch self {
        case .dramatic:
            .init(detail: "Deeper shadows and strong midtone contrast.", contrast: 1.7, midtone: -0.035, saturation: 0.91)
        case .ethereal:
            .init(detail: "Cool shadows, soft contrast and pale highlights.", contrast: 0.56, lift: 0.07, midtone: 0.048,
                  saturation: 0.72, shadows: SIMD3(-0.008, 0.011, 0.035), highlights: SIMD3(0.008, 0.007, 0.016), protectSkin: 0.35)
        case .luminous:
            .init(detail: "Open shadows and brighter midtones with a gentle shoulder.", contrast: 0.9, lift: 0.033,
                  midtone: 0.075, saturation: 0.96, protectSkin: 0.2)
        case .quiet:
            .init(detail: "Muted colors and soft editorial contrast.", contrast: 0.74, lift: 0.022, saturation: 0.68, protectSkin: 0.36)
        case .roseGold:
            .init(detail: "Rose-peach highlights and gentle contrast.", contrast: 0.9, midtone: 0.022,
                  saturation: 0.91, highlights: SIMD3(0.042, 0.01, 0.02), protectSkin: 0.28)
        case .amber:
            .init(detail: "Warm amber highlights with anchored shadows.", contrast: 1.16, saturation: 0.92,
                  shadows: SIMD3(0.012, 0.002, -0.013), highlights: SIMD3(0.043, 0.022, -0.026), protectSkin: 0.30)
        case .mutedMono:
            .init(detail: "Soft monochrome with a raised black floor.", contrast: 0.77, lift: 0.046, saturation: 0)
        case .starkMono:
            .init(detail: "Clean monochrome with deep blacks and bright highlights.", contrast: 1.85, midtone: -0.014, saturation: 0)
        case .cyanotype:
            .init(detail: "Prussian blue shadows fading to paper white.", contrast: 1.16, saturation: 0,
                  shadows: SIMD3(-0.057, 0.034, 0.14), highlights: SIMD3(0.014, 0.02, 0.025))
        case .silverGelatin:
            .init(detail: "Neutral monochrome with rich blacks and a soft upper curve.", contrast: 1.52, midtone: 0.025, saturation: 0)
        case .painterlyEarth:
            .init(detail: "Olive shadows and ochre highlights on soft mids.", contrast: 0.78, lift: 0.022, saturation: 0.76,
                  shadows: SIMD3(0.009, 0.025, -0.019), highlights: SIMD3(0.052, 0.023, -0.034), protectSkin: 0.36)
        case .orangeBlue:
            .init(detail: "Cobalt shadows against orange highlights with restrained skin tones.", contrast: 1.29,
                  shadows: SIMD3(-0.047, 0.009, 0.093), highlights: SIMD3(0.075, 0.026, -0.033), protectSkin: 0.52)
        case .tealAmber:
            .init(detail: "Blue-green shadows and subtle amber mids.", contrast: 1.13, saturation: 0.91,
                  shadows: SIMD3(-0.043, 0.038, 0.037), highlights: SIMD3(0.047, 0.023, -0.023), protectSkin: 0.44)
        case .violetGold:
            .init(detail: "Violet shadows and gold highlights for fantasy scenes.", contrast: 1.22,
                  shadows: SIMD3(0.016, -0.028, 0.061), highlights: SIMD3(0.052, 0.031, -0.045), protectSkin: 0.38)
        case .neonDusk:
            .init(detail: "Cyan shadows and magenta highlights for night and sci-fi scenes.", contrast: 1.34, saturation: 0.91,
                  shadows: SIMD3(-0.055, 0.05, 0.06), highlights: SIMD3(0.058, -0.034, 0.056), protectSkin: 0.25)
        case .bleachBypass:
            .init(detail: "Desaturated color, dense shadows and silvery highlights.", contrast: 1.68, midtone: -0.025,
                  saturation: 0.43, highlights: SIMD3(0.012, 0.017, 0.022))
        default: nil
        }
    }
}
