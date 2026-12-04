import Foundation
import simd

/// CPU mirrors of the colour kernels. Each function follows its CIKL counterpart in `StyleKernels`,
/// `PictureAdjustments` or `StyleAuto` step for step, so tests can check the GPU path pixel by pixel.
enum ColourReference {
    static let lumaWeights = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    static func from709(_ x: Float) -> Float {
        x < 0.081 ? x / 4.5 : max(0.018, pow((x + 0.099) / 1.099, 1 / 0.45))
    }

    static func to709(_ x: Float) -> Float {
        x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099
    }

    static func linear(_ encoded: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(from709(encoded.x), from709(encoded.y), from709(encoded.z))
    }

    static func display(_ light: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(to709(light.x), to709(light.y), to709(light.z))
    }

    static func luma(_ rgb: SIMD3<Float>) -> Float { dot(rgb, lumaWeights) }

    static func saturation(_ rgb: SIMD3<Float>) -> Float {
        let peak = rgb.max()
        return (peak - rgb.min()) / max(peak, 0.00001)
    }

    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    // MARK: Oklab

    static func cubeRoot(_ x: Float) -> Float { x > 0 ? pow(x, 1 / 3) : 0 }

    static func cones(_ light: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(cubeRoot(dot(light, SIMD3(0.4122214708, 0.5363325363, 0.0514459929))),
              cubeRoot(dot(light, SIMD3(0.2119034982, 0.6806995451, 0.1073969566))),
              cubeRoot(dot(light, SIMD3(0.0883024619, 0.2817188376, 0.6299787005))))
    }

    static func lightness(_ cones: SIMD3<Float>) -> Float {
        dot(cones, SIMD3(0.2104542553, 0.7936177850, -0.0040720468))
    }

    static func conesToLinear(_ cones: SIMD3<Float>) -> SIMD3<Float> {
        let lms = cones * cones * cones
        return SIMD3(dot(lms, SIMD3(4.0767416621, -3.3077115913, 0.2309699292)),
                     dot(lms, SIMD3(-1.2684380046, 2.6097574011, -0.3413193965)),
                     dot(lms, SIMD3(-0.0041960863, -0.7034186147, 1.7076147010)))
    }

    /// OkLCh lightness, chroma and hue in degrees of encoded Rec.709.
    static func oklch(_ encoded: SIMD3<Float>) -> (lightness: Float, chroma: Float, hue: Float) {
        let c = cones(linear(simd_max(encoded, .zero)))
        let a = dot(c, SIMD3(1.9779984951, -2.4285922050, 0.4505937099))
        let b = dot(c, SIMD3(0.0259040371, 0.7827717662, -0.8086757660))
        return (lightness(c), (a * a + b * b).squareRoot(), atan2(b, a) * 57.2957795)
    }

    static func gamutUsage(_ c: SIMD3<Float>, neutral: Float, ceiling: Float) -> Float {
        var usage: Float = 0
        if c.min() < neutral { usage = max(usage, (neutral - c.min()) / max(neutral, 0.0000001)) }
        if c.max() > neutral { usage = max(usage, (c.max() - neutral) / max(ceiling - neutral, 0.0000001)) }
        return usage
    }

    /// Oklab chroma scale with a soft knee along the hue line toward the gamut boundary (`scaleChroma` in CIKL).
    static func scaleChroma(_ encoded: SIMD3<Float>, _ scale: Float) -> SIMD3<Float> {
        let light = linear(simd_max(encoded, .zero))
        let c = cones(light)
        let l = lightness(c)
        guard l > 0 else { return encoded }
        let neutral = l * l * l
        let ceiling = max(1, light.max())
        func scaled(_ s: Float) -> SIMD3<Float> { conesToLinear(SIMD3(repeating: l) + (c - SIMD3(repeating: l)) * s) }
        func reach(_ s: Float) -> Float { gamutUsage(scaled(s), neutral: neutral, ceiling: ceiling) }
        var s = scale
        if scale > 1, reach(scale / 0.8) > 1 {
            var range = SIMD2<Float>(1, scale / 0.8)
            for _ in 0..<14 {
                let middle = 0.5 * (range.x + range.y)
                range = reach(middle) > 1 ? SIMD2(range.x, middle) : SIMD2(middle, range.y)
            }
            let boundary = range.x
            let knee = max(1, 0.8 * boundary)
            if scale > knee {
                if boundary - knee < 0.0001 {
                    s = min(scale, boundary)
                } else {
                    let over = (scale - knee) / (boundary - knee)
                    s = knee + (boundary - knee) * over / (1 + over)
                }
            }
        }
        return display(simd_max(.zero, scaled(s)))
    }

    static func skinKey(_ encoded: SIMD3<Float>) -> Float {
        let (l, chroma, hue) = oklch(encoded)
        guard l > 0, chroma > 0 else { return 0 }
        let hueWeight = smoothstep(18, 34, hue) * (1 - smoothstep(60, 76, hue))
        let relative = chroma / l
        let chromaWeight = smoothstep(0.015, 0.040, relative) * (1 - smoothstep(0.125, 0.165, relative))
        return hueWeight * chromaWeight
    }

    static func vibrance(_ encoded: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        let muted = 1 - saturation(simd_clamp(encoded, .zero, .one))
        let protection = amount > 0 ? 0.6 * skinKey(encoded) : 0
        return scaleChroma(encoded, 1 + amount * muted * (1 - protection))
    }

    // MARK: Picture kernel

    static func toneAdjust(_ x: Float, highlights: Float, shadows: Float, brilliance: Float) -> Float {
        guard x > 0, x < 1 else { return x }
        let inv = 1 - x
        return x + 0.85 * shadows * x * inv * inv * inv + 0.85 * highlights * x * x * x * inv
            + 1.80 * brilliance * x * x * inv * inv
    }

    static func pivotContrast(_ x: Float, slope: Float) -> Float {
        guard x > 0, x < 1 else { return x }
        let pivot: Float = 0.409
        return x < pivot ? pivot * pow(x / pivot, slope) : 1 - (1 - pivot) * pow((1 - x) / (1 - pivot), slope)
    }

    static func blackPointToe(_ x: Float, amount: Float) -> Float {
        guard x < 0.409 else { return x }
        let weight = 1 - max(0, x) / 0.409
        return max(0, x - 0.15 * amount * weight * weight)
    }

    /// The picture kernel for one encoded pixel. Definition, noise reduction, sharpening and the vignette
    /// are spatial and are not part of this kernel.
    static func picture(_ encoded: SIMD3<Float>, _ adjustments: PictureAdjustments) -> SIMD3<Float> {
        func unit(_ value: Double) -> Float { Float(PictureAdjustments.clamp(value, to: -1...1)) }
        let contrast = unit(adjustments.contrast), brilliance = unit(adjustments.brilliance)
        let blackPoint = unit(adjustments.blackPoint), saturation = unit(adjustments.saturation)
        let vibrance = unit(adjustments.vibrance), highlights = unit(adjustments.highlights)
        let shadows = unit(adjustments.shadows)
        let gains = adjustments.sceneGains
        var rgb = simd_max(.zero, encoded)
        if gains != .one { rgb = display(linear(rgb) * gains) }
        rgb = SIMD3(toneAdjust(rgb.x, highlights: highlights, shadows: shadows, brilliance: brilliance),
                    toneAdjust(rgb.y, highlights: highlights, shadows: shadows, brilliance: brilliance),
                    toneAdjust(rgb.z, highlights: highlights, shadows: shadows, brilliance: brilliance))
        let slope = exp2(contrast * 0.85)
        rgb = SIMD3(pivotContrast(rgb.x, slope: slope), pivotContrast(rgb.y, slope: slope),
                    pivotContrast(rgb.z, slope: slope))
        if blackPoint != 0 {
            rgb = SIMD3(blackPointToe(rgb.x, amount: blackPoint), blackPointToe(rgb.y, amount: blackPoint),
                        blackPointToe(rgb.z, amount: blackPoint))
        }
        if saturation != 0 { rgb = scaleChroma(rgb, 1 + saturation) }
        if vibrance != 0 { rgb = self.vibrance(rgb, vibrance) }
        return rgb
    }

    // MARK: Display Auto kernel

    static func auto(_ encoded: SIMD3<Float>, _ adjustment: AutoAdjustment) -> SIMD3<Float> {
        guard let terms = adjustment.displayTerms else { return encoded }
        var rgb = simd_max(.zero, linear(encoded)) * terms.gains * terms.exposure
        let y = luma(rgb)
        if let curve = terms.curve { rgb += SIMD3(repeating: curve.evaluate(y) - y) }
        if terms.vibrance != 0 { rgb = linear(vibrance(display(simd_max(rgb, .zero)), terms.vibrance)) }
        if terms.curve != nil {
            let target = luma(rgb)
            var scale: Float = 1
            if rgb.max() > 1 { scale = min(scale, (1 - target) / max(rgb.max() - target, 0.00001)) }
            if rgb.min() < 0 { scale = min(scale, target / max(target - rgb.min(), 0.00001)) }
            rgb = simd_clamp(SIMD3(repeating: target) + (rgb - SIMD3(repeating: target)) * max(0, scale), .zero, .one)
        }
        return display(rgb)
    }
}
