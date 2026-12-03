import CoreImage
import Foundation
import simd

enum SonyColor {
    static func decode(_ encoded: Float) -> Float {
        let code = encoded * 1023
        if code >= 171.2102946929 {
            return pow(10, (code - 420) / 261.5) * 0.19 - 0.01
        }
        return (code - 95) * 0.01125 / (171.2102946929 - 95)
    }

    // D65 matrices derived from the Sony Technical Summary and BT.709 primaries.
    static func rows(_ input: InputProfile) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        if input == .slog3Gamut3 {
            return (SIMD3(1.8779151, -0.7941688, -0.0837464),
                    SIMD3(-0.1768070, 1.3509996, -0.1741926),
                    SIMD3(-0.0262011, -0.1484223, 1.1746234))
        }
        return (SIMD3(1.6269474, -0.5401385, -0.0868089),
                SIMD3(-0.1785155, 1.4179409, -0.2394254),
                SIMD3(-0.0444361, -0.1959200, 1.2403561))
    }

    static func toRec709(_ rgb: SIMD3<Float>, input: InputProfile = .slog3Cine) -> SIMD3<Float> {
        let (red, green, blue) = rows(input)
        return SIMD3(transfer(dot(red, rgb)), transfer(dot(green, rgb)), transfer(dot(blue, rgb)))
    }

    private static func transfer(_ linear: Float) -> Float {
        let value = min(1, max(0, linear))
        return value < 0.018 ? 4.5 * value : 1.099 * pow(value, 0.45) - 0.099
    }
}

extension GradeEngine {
    func normalize(_ image: CIImage, with grade: Grade) -> CIImage {
        guard grade.input.isLog else { return image }
        if let technicalLook = grade.technicalLook, technicalLook.canBeTechnical {
            return technicalLook.apply(to: image)
        }
        let (red, green, blue) = SonyColor.rows(grade.input)
        return StyleKernels.apply(StyleKernels.sony, to: image,
                                  arguments: [StyleKernels.vector(red), StyleKernels.vector(green),
                                              StyleKernels.vector(blue)])
    }
}

enum StyleKernels {
    static func vector(_ rgb: SIMD3<Float>) -> CIVector {
        CIVector(x: CGFloat(rgb.x), y: CGFloat(rgb.y), z: CGFloat(rgb.z))
    }

    static func apply(_ kernel: CIColorKernel, to image: CIImage, arguments: [Any]) -> CIImage {
        kernel.apply(extent: image.extent, arguments: [image] + arguments) ?? image
    }

    // Core Image works in the configured Rec.709 space. Auto and white-balance
    // operations explicitly decode it before using scene-linear gains.
    private static let rec709 = """
        float from709(float x) {
            return x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1.0 / 0.45);
        }
        float to709(float x) {
            return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099;
        }
        vec3 linearRGB(vec3 rgb) {
            return vec3(from709(rgb.r), from709(rgb.g), from709(rgb.b));
        }
        vec3 displayRGB(vec3 rgb) {
            return vec3(to709(rgb.r), to709(rgb.g), to709(rgb.b));
        }
        float luma(vec3 rgb) {
            return dot(rgb, vec3(0.2126, 0.7152, 0.0722));
        }
        float saturation(vec3 rgb) {
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            return (peak - min(rgb.r, min(rgb.g, rgb.b))) / max(peak, 0.00001);
        }
        """

    // CIColorKernel's CIKL front end is deprecated, but ships on the minimum
    // deployment target and allows the SwiftPM core to stay resource-free.
    static let sony = CIColorKernel(source: rec709 + """
        float slog3(float value) {
            float code = value * 1023.0;
            return code >= 171.2102947
                ? pow(10.0, (code - 420.0) / 261.5) * 0.19 - 0.01
                : (code - 95.0) * 0.01125 / (171.2102947 - 95.0);
        }
        kernel vec4 normalizeSony(__sample pixel, vec3 r, vec3 g, vec3 b) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = vec3(slog3(p.r), slog3(p.g), slog3(p.b));
            vec3 rec = vec3(dot(r, rgb), dot(g, rgb), dot(b, rgb));
            return premultiply(vec4(displayRGB(max(rec, 0.0)), p.a));
        }
        """)!

    static let auto = CIColorKernel(source: rec709 + """
        float tone(float x, vec3 landmarks) {
            if (x <= 0.18) {
                return max(0.0, mix(0.005, 0.18, (x - landmarks.x) / (0.18 - landmarks.x)));
            }
            if (x <= landmarks.y) {
                return mix(0.18, 0.92, (x - 0.18) / (landmarks.y - 0.18));
            }
            return min(0.999, 1.0 - 0.08 * exp(-(x - landmarks.y) / max(0.03, landmarks.z - landmarks.y)));
        }
        kernel vec4 adjustAuto(__sample pixel, vec3 gains, float exposure, vec3 landmarks,
                               float useTone, float vibrance) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = max(vec3(0.0), linearRGB(p.rgb)) * gains * exposure;
            float y = luma(rgb);
            if (useTone > 0.5) {
                float target = tone(y, landmarks);
                rgb = y > 0.00001 ? rgb * (target / y) : vec3(target);
                // Pull bright out-of-gamut colors toward neutral, keeping their luminance.
                float peak = max(rgb.r, max(rgb.g, rgb.b));
                if (peak > 0.999 && peak > target) {
                    rgb = mix(vec3(target), rgb, max(0.0, (0.999 - target) / (peak - target)));
                }
            }
            float sat = saturation(rgb);
            if (sat < 0.4 && vibrance != 0.0) {
                vec3 neutral = vec3(luma(rgb));
                rgb = mix(neutral, rgb, 1.0 + vibrance * (1.0 - sat / 0.4));
            }
            return premultiply(vec4(displayRGB(rgb), p.a));
        }
        """)!

    static let stock = CIColorKernel(source: rec709 + """
        kernel vec4 stockLook(__sample pixel, float style, float strength) {
            vec4 p = unpremultiply(pixel);
            vec3 result = p.rgb;
            if (style < 1.5) {
                vec3 x = clamp(p.rgb, 0.0, 1.0);
                result = 0.018 + 0.964 * mix(x, x * x * (3.0 - 2.0 * x), 0.58);
                result += vec3(0.033, 0.008, -0.015) * (1.0 - smoothstep(0.02, 0.48, luma(x)));
            } else if (style < 2.5) {
                float y = luma(p.rgb);
                float midtones = smoothstep(0.0, 0.22, y) * (1.0 - smoothstep(0.62, 1.0, y));
                float delta = max(p.r, max(p.g, p.b)) - min(p.r, min(p.g, p.b));
                float hue = 60.0 * (p.g - p.b) / max(delta, 0.00001);
                float orange = p.r >= max(p.g, p.b)
                    ? smoothstep(14.0, 20.0, hue) * (1.0 - smoothstep(45.0, 51.0, hue)) : 0.0;
                result = mix(vec3(y), p.rgb, 1.0 + midtones * mix(0.38, 0.12, orange));
            } else if (style < 4.5) {
                vec3 gains = style < 3.5 ? vec3(1.075, 1.0, 0.89) : vec3(0.925, 1.0, 1.11);
                result = displayRGB(linearRGB(p.rgb) * gains);
            } else {
                result = vec3(luma(p.rgb));
            }
            return premultiply(vec4(mix(p.rgb, result, strength), p.a));
        }
        """)!

    static let blend = CIColorKernel(source: """
        kernel vec4 blendLook(__sample original, __sample graded, float strength) {
            return mix(original, graded, strength);
        }
        """)!

    static let sliders = CIColorKernel(source: rec709 + """
        kernel vec4 develop(__sample pixel, vec4 primary, vec4 ranges, vec4 color,
                            float blackPoint, float hueShift) {
            vec4 p = unpremultiply(pixel);
            vec3 rgb = max(vec3(0.0), linearRGB(p.rgb) - vec3(blackPoint));
            rgb *= primary.x * color.rgb / max(0.01, 1.0 - blackPoint);
            rgb = displayRGB(rgb);
            float y = luma(rgb);
            float shadow = 1.0 - smoothstep(0.02, 0.55, y);
            float highlight = smoothstep(0.40, 0.96, y);
            float shift = ranges.x * shadow * 0.18 + ranges.y * highlight * 0.18
                + ranges.z * (1.0 - smoothstep(0.0, 0.32, y)) * 0.13
                + ranges.w * smoothstep(0.61, 1.0, y) * 0.13 + primary.w;
            rgb = (rgb - 0.5) * primary.y + 0.5 + shift;
            float sat = saturation(clamp(rgb, 0.0, 1.0));
            rgb = mix(vec3(luma(rgb)), rgb, max(0.0, primary.z + color.a * (1.0 - sat)));
            if (hueShift != 0.0) {
                float y = luma(rgb);
                vec3 chroma = rgb - vec3(y);
                vec3 rotated = chroma * cos(hueShift) + cross(vec3(0.57735027), chroma) * sin(hueShift);
                rgb = rotated + vec3(y - luma(rotated));
            }
            return premultiply(vec4(rgb, p.a));
        }
        """)!
}
