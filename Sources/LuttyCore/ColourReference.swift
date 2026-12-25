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

    /// Oklab chroma scale with a soft knee along the hue line toward the gamut boundary (`scaleChroma` in CIKL).
    static func scaleChroma(_ encoded: SIMD3<Float>, _ scale: Float) -> SIMD3<Float> {
        let light = linear(simd_max(encoded, .zero))
        let c = cones(light)
        let l = lightness(c)
        guard l > 0 else { return encoded }
        let neutral = l * l * l
        let ceiling = max(1, light.max())
        var s = scale
        if scale > 1 {
            let reach = scale / 0.8
            let boundary = chromaBoundary(c, l, neutral: neutral, ceiling: ceiling, end: max(reach, 2.5))
            if boundary < reach {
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
        }
        let scaled = conesToLinear(SIMD3(repeating: l) + (c - SIMD3(repeating: l)) * s)
        return display(simd_clamp(scaled, .zero, SIMD3(repeating: ceiling)))
    }

    /// A dip out of gamut shallower than this, in units of the room from the neutral to the face, fades from the
    /// boundary (the 0.05 in CIKL `faceBoundary`).
    static let chromaDipTolerance: Float = 0.05

    /// `q.x + q.y s + q.z s² + q.w s³` (`cubicAt` in CIKL).
    static func cubicAt(_ q: SIMD4<Float>, _ s: Float) -> Float { q.x + s * (q.y + s * (q.z + s * q.w)) }

    /// The in-gamut end of the face crossing between `inside` (q >= 0) and `outside` (q < 0), by 16 bisection
    /// steps; `inside` itself when it is already outside (`faceCrossing` in CIKL).
    static func faceCrossing(_ q: SIMD4<Float>, _ inside: Float, _ outside: Float) -> Float {
        guard cubicAt(q, inside) >= 0 else { return inside }
        var range = SIMD2(inside, outside)
        for _ in 0..<16 {
            let middle = 0.5 * (range.x + range.y)
            range = cubicAt(q, middle) < 0 ? SIMD2(range.x, middle) : SIMD2(middle, range.y)
        }
        return range.x
    }

    /// The chroma scale at which the hue line leaves one gamut face, at most `end` (`faceBoundary` in CIKL).
    static func faceBoundary(_ q: SIMD4<Float>, end: Float) -> Float {
        // Critical points of q by the cancellation-free quadratic formula; only those in (1, 2 end) matter.
        var minimum: Float = -1, maximum: Float = -1
        let a = 3 * q.w, b = 2 * q.z
        let discriminant = b * b - 4 * a * q.y
        if discriminant > 0 {
            let rooted = discriminant.squareRoot()
            let root = -0.5 * (b < 0 ? b - rooted : b + rooted)
            let first: Float = abs(a) > 1e-12 ? root / a : -1
            let second: Float = abs(root) > 1e-12 ? q.y / root : -1
            if first > 1, first < 2 * end { if q.z + 3 * q.w * first > 0 { minimum = first } else { maximum = first } }
            if second > 1, second < 2 * end { if q.z + 3 * q.w * second > 0 { minimum = second } else { maximum = second } }
        }
        let depth = -cubicAt(q, minimum)
        if minimum > 1, depth > 0 {
            let first = faceCrossing(q, maximum > 1 && maximum < minimum ? maximum : 1, minimum)
            if maximum > minimum, cubicAt(q, maximum) < 0 { return min(end, first) }
            var next = end
            if maximum > minimum, maximum < end, cubicAt(q, end) < 0 { next = faceCrossing(q, maximum, end) }
            let fade = 1 - smoothstep(0, chromaDipTolerance, depth)
            return min(end, first + max(0, next - first) * fade)
        }
        guard cubicAt(q, end) < 0 else { return end }
        return faceCrossing(q, maximum > 1 && maximum < end ? maximum : 1, end)
    }

    /// Where scaling Oklab chroma by `s` takes a colour out of [0, ceiling] in linear light, searched up to `end`
    /// (`chromaBoundary` in CIKL).
    ///
    /// Along the hue line each linear channel is a cubic in `s`, so a channel can dip past a face and come back.
    /// The boundary is the first exit, but a dip that reaches less than `chromaDipTolerance` past the face fades
    /// toward the next exit after it. A plain first exit jumps where the hue line grazes a face, which made the
    /// output of a smooth near-blue ramp step; this boundary moves continuously with the colour. A colour inside a
    /// faded dip is clipped to the face by at most the tolerance.
    static func chromaBoundary(_ c: SIMD3<Float>, _ l: Float, neutral: Float, ceiling: Float, end: Float) -> Float {
        let d = c - SIMD3(repeating: l)
        let p1 = 3 * l * l * d, p2 = 3 * l * d * d, p3 = d * d * d
        let low = 1 / max(neutral, 0.0000001), high = 1 / max(ceiling - neutral, 0.0000001)
        var boundary = end
        for row in [SIMD3<Float>(4.0767416621, -3.3077115913, 0.2309699292),
                    SIMD3<Float>(-1.2684380046, 2.6097574011, -0.3413193965),
                    SIMD3<Float>(-0.0041960863, -0.7034186147, 1.7076147010)] {
            let channel = SIMD3(dot(row, p1), dot(row, p2), dot(row, p3))
            let toLow = channel * low, toHigh = -channel * high
            boundary = min(boundary, faceBoundary(SIMD4(1, toLow.x, toLow.y, toLow.z), end: end),
                           faceBoundary(SIMD4(1, toHigh.x, toHigh.y, toHigh.z), end: end))
        }
        return boundary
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
        if x < 0 { return x + max(0, -0.15 * amount) }
        let weight = 1 - x / 0.409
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
        var rgb = encoded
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
        if !adjustments.rgb.isIdentity { rgb = tonalRGB(rgb, adjustments.rgb) }
        if adjustments.hasEffectiveSelectiveColours { rgb = selectiveColours(rgb, adjustments.colours) }
        if let curve = adjustments.curve, !curve.isIdentity { rgb = brightnessCurve(rgb, curve) }
        return rgb
    }

    static func selectiveColourWeight(_ encoded: SIMD3<Float>, change: ColourChange) -> Float {
        guard change.isValid else { return 0 }
        let p = change.weightParameters
        let c = simd_max(encoded, .zero)
        let peak = c.max()
        let low = c.min()
        let delta = peak - low
        let sat: Float = peak > 0.00001 ? delta / peak : 0
        var h: Float = 0
        if delta > 0.00001 {
            if peak == c.x {
                h = (c.y - c.z) / delta
                if h < 0 { h += 6 }
            } else if peak == c.y {
                h = (c.z - c.x) / delta + 2
            } else {
                h = (c.x - c.y) / delta + 4
            }
            h *= 60
        }
        let d = abs(h - p.targetHue)
        let hueDist = min(d, 360 - d)
        let hueW = 1 - smoothstep(p.inner, p.outer, hueDist)
        let satW = smoothstep(p.satMin, p.satFull, sat)
        let lumaW = smoothstep(0.005, 0.03, peak)
        return hueW * satW * lumaW
    }

    static func selectiveColours(_ encoded: SIMD3<Float>, _ changes: [ColourChange]) -> SIMD3<Float> {
        let active = changes.prefix(ColourChange.maxCount).filter { !$0.isIdentity && $0.isValid }
        guard !active.isEmpty else { return encoded }
        var rgb = encoded
        let k = SIMD3<Float>(repeating: 0.57735027)
        for change in active {
            let w = selectiveColourWeight(encoded, change: change)
            guard w > 0 else { continue }
            let hueAmt = Float(PictureAdjustments.clamp(change.hue, to: ColourChange.amountBounds))
            let satAmt = Float(PictureAdjustments.clamp(change.saturation, to: ColourChange.amountBounds))
            let brightAmt = Float(PictureAdjustments.clamp(change.brightness, to: ColourChange.amountBounds))
            if hueAmt != 0 {
                let angle = hueAmt * w * 3.14159265
                let yBefore = luma(rgb)
                let ceiling = max(Float(1), rgb.max())
                let floorVal = min(Float(0), rgb.min())
                let ca = cos(angle)
                let sa = sin(angle)
                let rotated = rgb * ca + cross(k, rgb) * sa + k * dot(k, rgb) * (1 - ca)
                let yAfter = luma(rotated)
                let matched = rotated + SIMD3(repeating: yBefore - yAfter)
                let anchor = min(ceiling, max(floorVal, yBefore))
                let rMax = matched.max()
                let rMin = matched.min()
                var fit: Float = 1
                if rMax > ceiling && rMax > anchor {
                    fit = min(fit, (ceiling - anchor) / max(rMax - anchor, 0.00001))
                }
                if rMin < floorVal && rMin < anchor {
                    fit = min(fit, (anchor - floorVal) / max(anchor - rMin, 0.00001))
                }
                let t = min(Float(1), max(Float(0), fit))
                rgb = SIMD3(repeating: anchor) + (matched - SIMD3(repeating: anchor)) * t
            }
            if satAmt != 0 {
                let scaled = scaleChroma(rgb, max(0, 1 + satAmt))
                rgb = rgb + (scaled - rgb) * w
            }
            if brightAmt != 0 {
                let gain = exp2(brightAmt * w * 1.5)
                rgb = display(linear(rgb) * gain)
            }
        }
        return rgb
    }

    static func brightnessCurve(_ encoded: SIMD3<Float>, _ curve: BrightnessCurve) -> SIMD3<Float> {
        guard curve.isValid, !curve.isIdentity else { return encoded }
        let y = luma(encoded)
        let y0 = Float(curve.points.first?.y ?? 0)
        if y <= 0 { return encoded + SIMD3(repeating: y0) }
        let targetY = Float(curve.evaluate(Double(y)))
        let lift = min(y0, targetY) * (1 - smoothstep(0, 0.25, y))
        let scale = max(Float(0), targetY - lift) / max(y, 0.00001)
        let scaled = SIMD3(repeating: lift) + encoded * scale
        let peak = encoded.max()
        let floorVal = min(Float(0), encoded.min())
        let ceiling = max(Float(1), max(peak, targetY))
        let sMax = scaled.max()
        let sMin = scaled.min()
        let anchor = min(ceiling, max(floorVal, targetY))
        var fit: Float = 1
        if sMax > ceiling && sMax > anchor {
            fit = min(fit, (ceiling - anchor) / max(sMax - anchor, 0.00001))
        }
        if sMin < floorVal && sMin < anchor {
            fit = min(fit, (anchor - floorVal) / max(anchor - sMin, 0.00001))
        }
        let t = min(Float(1), max(Float(0), fit))
        return SIMD3(repeating: anchor) + (scaled - SIMD3(repeating: anchor)) * t
    }

    static func applyTonalChannel(_ c: Float, _ d: Float) -> Float {
        if d == 0 { return c }
        let k = min(1.5, max(-1.5, d))
        if c < 0 {
            return c + 0.05 * k
        }
        if k < 0 {
            return c * exp2(0.55 * k)
        }
        let g = exp2(0.45 * k) - 1
        let toe = 0.05 * k
        return c + (c * g) / (1 + 1.8 * c * c) + toe / (1 + 3.5 * c)
    }

    static func tonalRGB(_ encoded: SIMD3<Float>, _ adjustments: TonalRGBAdjustments) -> SIMD3<Float> {
        guard !adjustments.isIdentity else { return encoded }
        let (wS, wM, wH) = TonalRGBAdjustments.weights(forLuminance: luma(encoded))
        let d = adjustments.all.clampedVector
            + wS * adjustments.shadows.clampedVector
            + wM * adjustments.midtones.clampedVector
            + wH * adjustments.highlights.clampedVector
        return SIMD3(
            applyTonalChannel(encoded.x, d.x),
            applyTonalChannel(encoded.y, d.y),
            applyTonalChannel(encoded.z, d.z)
        )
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
