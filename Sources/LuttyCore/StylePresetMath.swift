import Foundation
import simd

/// CPU reference maths for preset import. Each function names its source in
/// `preset-spec.md` (R1): exact upstream formulas are marked as such, and
/// inferred approximations say so. Presets bake these into 1D or 3D tables at
/// import, so preview and export render through the same table kernels.
enum PresetMath {
    // MARK: - Transfer functions

    /// Rec.709 OETF inverse, matching `StyleKernels.rec709`'s `from709` without its 0.018 floor.
    static func from709(_ x: Float) -> Float {
        x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1 / 0.45)
    }

    static func to709(_ x: Float) -> Float {
        let v = max(0, x)
        return v < 0.018 ? 4.5 * v : 1.099 * pow(v, 0.45) - 0.099
    }

    static func fromSRGB(_ x: Float) -> Float {
        x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    static func toSRGB(_ x: Float) -> Float {
        let v = max(0, x)
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    static func linear(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(from709(rgb.x), from709(rgb.y), from709(rgb.z))
    }

    static func display(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(to709(rgb.x), to709(rgb.y), to709(rgb.z))
    }

    static let rec709Luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    // MARK: - Table baking

    /// Bakes a colour function of display Rec.709 values into a 3D table.
    static func bake3D(dimension: Int = 33, _ transform: (SIMD3<Float>) -> SIMD3<Float>) -> StyleTable {
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        let inv = 1 / Float(dimension - 1)
        for bi in 0..<dimension {
            for gi in 0..<dimension {
                for ri in 0..<dimension {
                    let out = transform(SIMD3(Float(ri) * inv, Float(gi) * inv, Float(bi) * inv))
                    values.append(out.x.isFinite ? out.x : 0)
                    values.append(out.y.isFinite ? out.y : 0)
                    values.append(out.z.isFinite ? out.z : 0)
                    values.append(1)
                }
            }
        }
        return StyleTable(dimension: dimension, isCurve: false, values: values)
    }

    /// Bakes a per-channel function of display Rec.709 values into a 1D table.
    static func bake1D(count: Int = 4096, _ transform: (Float, Int) -> Float) -> StyleTable {
        var values: [Float] = []
        values.reserveCapacity(count * 4)
        let denom = Float(count - 1)
        for index in 0..<count {
            let x = Float(index) / denom
            for channel in 0..<3 {
                let y = transform(x, channel)
                values.append(y.isFinite ? y : 0)
            }
            values.append(1)
        }
        return StyleTable(dimension: count, isCurve: true, values: values)
    }

    static func isIdentity1D(_ samples: [Float], tolerance: Float = 1e-4) -> Bool {
        let denom = Float(max(1, samples.count - 1))
        for (index, value) in samples.enumerated() where abs(value - Float(index) / denom) > tolerance {
            return false
        }
        return true
    }

    /// Linear lookup in a uniformly sampled [0, 1] curve.
    static func lookup(_ table: [Float], _ x: Float) -> Float {
        let scaled = min(1, max(0, x)) * Float(table.count - 1)
        let lo = Int(scaled.rounded(.down))
        let hi = min(lo + 1, table.count - 1)
        return table[lo] + (scaled - Float(lo)) * (table[hi] - table[lo])
    }

    // MARK: - Natural cubic spline (spec 1.4.B, exact)

    /// `ToneCurvePV2012*` and RawTherapee type 1 curves: a natural cubic spline
    /// (zero second derivative at both ends) through the knots, clamped to [0, 1].
    /// Inputs outside the first and last knot hold the end values.
    static func naturalSpline(_ points: [SIMD2<Float>], count: Int = 4096) -> [Float]? {
        guard (2...1024).contains(points.count), count >= 2,
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }),
              zip(points, points.dropFirst()).allSatisfy({ $0.x < $1.x }) else { return nil }
        let n = points.count
        let xs = points.map { Double($0.x) }
        let ys = points.map { Double($0.y) }
        let h = (0..<(n - 1)).map { xs[$0 + 1] - xs[$0] }
        var second = [Double](repeating: 0, count: n)
        if n > 2 {
            // Thomas algorithm over the interior knots.
            let m = n - 2
            var diagonal = [Double](repeating: 0, count: m)
            var upper = [Double](repeating: 0, count: m)
            var rhs = [Double](repeating: 0, count: m)
            for row in 0..<m {
                let i = row + 1
                diagonal[row] = (h[i - 1] + h[i]) / 3
                upper[row] = h[i] / 6
                rhs[row] = (ys[i + 1] - ys[i]) / h[i] - (ys[i] - ys[i - 1]) / h[i - 1]
            }
            if m > 1 {
                for row in 1..<m {
                    let factor = (h[row] / 6) / diagonal[row - 1]
                    diagonal[row] -= factor * upper[row - 1]
                    rhs[row] -= factor * rhs[row - 1]
                }
            }
            var solved = [Double](repeating: 0, count: m)
            solved[m - 1] = rhs[m - 1] / diagonal[m - 1]
            if m > 1 {
                for row in stride(from: m - 2, through: 0, by: -1) {
                    solved[row] = (rhs[row] - upper[row] * solved[row + 1]) / diagonal[row]
                }
            }
            for row in 0..<m { second[row + 1] = solved[row] }
        }
        var result = [Float](repeating: 0, count: count)
        var segment = 0
        let denom = Double(count - 1)
        for index in 0..<count {
            let t = Double(index) / denom
            let y: Double
            if t <= xs[0] {
                y = ys[0]
            } else if t >= xs[n - 1] {
                y = ys[n - 1]
            } else {
                while segment < n - 2 && t > xs[segment + 1] { segment += 1 }
                let width = h[segment]
                let a = (xs[segment + 1] - t) / width
                let b = (t - xs[segment]) / width
                y = a * ys[segment] + b * ys[segment + 1]
                    + ((a * a * a - a) * second[segment] + (b * b * b - b) * second[segment + 1]) * width * width / 6
            }
            result[index] = Float(min(1, max(0, y)))
        }
        return result
    }

    // MARK: - Parametric tone curve (spec 1.4.A, exact; lightroom.c / diagonalcurves.cc)

    private static func basisLower(_ x: Double) -> Double { (2 - x) * x * x * x }
    private static func basisUpper(_ x: Double) -> Double { x * (2 + (x - 2) * x * x) }

    private static func parametricBlend(_ x: Double, _ s: Double, _ h: Double) -> Double {
        let base = (1 - s) * (1 - h) * basisLower(x) + s * h * basisUpper(x)
        if x <= 0.5 {
            return base + (1 - s) * h * 0.5 * basisLower(2 * x) + s * (1 - h) * 0.5 * basisUpper(2 * x)
        }
        return base + (1 - s) * h * (0.5 + 0.5 * basisUpper(2 * x - 1))
            + s * (1 - h) * (0.5 + 0.5 * basisLower(2 * x - 1))
    }

    /// Splits are fractions (0.25, 0.5, 0.75 by default); sliders run from -100 to +100.
    static func parametric(_ t: Double, splits: SIMD3<Double>, highlights: Double, lights: Double,
                           darks: Double, shadows: Double) -> Double {
        let s1 = min(0.99, max(0.001, splits.x))
        let s2 = min(0.99, max(0.001, splits.y))
        let s3 = min(0.99, max(0.001, splits.z))
        let pHighlights = (highlights + 100) / 200
        let pLights = (lights + 100) / 200
        let pDarks = (darks + 100) / 200
        let pShadows = (shadows + 100) / 200
        let mc = -log(2) / log(s2)
        let mfc = pow(parametricBlend(0.5, pDarks, pLights), 1 / mc)
        let msc = -log(2) / log(s1 / s2)
        let mhc = -log(2) / log((s3 - s2) / (1 - s2))
        guard t > 1e-14 else { return 0 }
        let tv = exp(max(mc * log(t), -236))
        let ystr = pow(parametricBlend(tv, pDarks, pLights), 1 / mc)
        if t < s2 {
            let stv = exp(max(msc * log(ystr / mfc), -236))
            return mfc * pow(parametricBlend(stv, pShadows, 0.5), 1 / msc)
        }
        if ystr <= mfc { return ystr }
        let htv = exp(max(mhc * log((ystr - mfc) / (1 - mfc)), -236))
        if htv < 1e-6 { return ystr }
        return mfc + (1 - mfc) * pow(parametricBlend(htv, 0.5, pHighlights), 1 / mhc)
    }

    /// Samples the parametric curve, or returns nil when every slider is zero (identity).
    static func parametricSamples(splits: SIMD3<Double>, highlights: Double, lights: Double, darks: Double,
                                  shadows: Double, count: Int = 4096) -> [Float]? {
        guard [highlights, lights, darks, shadows].allSatisfy({ $0.isFinite }),
              splits.x < splits.y, splits.y < splits.z,
              [highlights, lights, darks, shadows].contains(where: { abs($0) > 1e-6 }) else { return nil }
        let sliders = [highlights, lights, darks, shadows].map { min(100, max(-100, $0)) }
        let denom = Double(count - 1)
        let samples = (0..<count).map { index -> Float in
            let y = parametric(Double(index) / denom, splits: splits, highlights: sliders[0], lights: sliders[1],
                               darks: sliders[2], shadows: sliders[3])
            return Float(min(1, max(0, y.isFinite ? y : Double(index) / denom)))
        }
        return isIdentity1D(samples) ? nil : samples
    }

    // MARK: - RawTherapee control cage (DCT_NURBS, spec 2.2)

    /// A RawTherapee NURBS cage is a chain of quadratic Bézier segments: the first starts on the
    /// first point, each joins at the midpoint of two neighbouring control points, and the last ends
    /// on the last point. The curve does not pass through the interior points.
    static func controlCage(_ points: [SIMD2<Double>], count: Int = 4096) -> [Float]? {
        guard (2...1024).contains(points.count),
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              zip(points, points.dropFirst()).allSatisfy({ $0.x <= $1.x }),
              let first = points.first, let last = points.last, last.x > first.x else { return nil }
        var polyline: [SIMD2<Double>] = [first]
        if points.count == 2 {
            polyline.append(last)
        } else {
            let n = points.count
            for i in 0..<(n - 2) {
                let start = i == 0 ? points[0] : (points[i] + points[i + 1]) / 2
                let control = points[i + 1]
                let end = i == n - 3 ? points[n - 1] : (points[i + 1] + points[i + 2]) / 2
                for step in 1...256 {
                    let t = Double(step) / 256
                    let u = 1 - t
                    polyline.append(u * u * start + 2 * u * t * control + t * t * end)
                }
            }
        }
        var result = [Float](repeating: 0, count: count)
        var segment = 0
        let denom = Double(count - 1)
        for index in 0..<count {
            let x = Double(index) / denom
            let y: Double
            if x <= polyline[0].x {
                y = polyline[0].y
            } else if x >= polyline[polyline.count - 1].x {
                y = polyline[polyline.count - 1].y
            } else {
                while segment < polyline.count - 2 && x > polyline[segment + 1].x { segment += 1 }
                let a = polyline[segment]
                let b = polyline[segment + 1]
                let span = b.x - a.x
                y = span > 1e-12 ? a.y + (x - a.x) / span * (b.y - a.y) : b.y
            }
            result[index] = Float(min(1, max(0, y)))
        }
        return result
    }

    /// RawTherapee Brightness (`curves.cc:585-626`), evaluated in sRGB gamma.
    static func rawTherapeeBrightness(_ brightness: Double) -> [Float]? {
        guard brightness.isFinite, abs(brightness) > 1e-6 else { return nil }
        let br = min(100, max(-100, brightness))
        let points: [SIMD2<Double>] = br > 0
            ? [SIMD2(0, 0), SIMD2(0.1, 0.1 + br / 150), SIMD2(0.7, min(1, 0.7 + br / 300)), SIMD2(1, 1)]
            : [SIMD2(0, 0), SIMD2(min(1, 0.3 - br / 300), 0.3), SIMD2(min(1, 0.9 - br / 150), 0.9), SIMD2(1, 1)]
        return controlCage(points)
    }

    /// RawTherapee Contrast (`curves.cc:628-675`). RawTherapee pivots on the image's mean
    /// luminance; a preset has no image, so the pivot is the documented 0.5 fallback.
    static func rawTherapeeContrast(_ contrast: Double, pivot: Double = 0.5) -> [Float]? {
        guard contrast.isFinite, abs(contrast) > 1e-6 else { return nil }
        let c = min(100, max(-100, contrast))
        let avg = pivot
        let points: [SIMD2<Double>] = [
            SIMD2(0, 0),
            SIMD2(avg - avg * (0.6 - c / 250), avg - avg * (0.6 + c / 250)),
            SIMD2(avg + (1 - avg) * (0.6 - c / 250), avg + (1 - avg) * (0.6 + c / 250)),
            SIMD2(1, 1),
        ]
        return controlCage(points)
    }

    // MARK: - RawTherapee exposure, saturation, white balance, mixer (spec 2.3, exact)

    /// `hltonecurve` gain for a linear value in [0, 1] (TV-5).
    static func rawTherapeeExposureGain(_ x: Float, compensation: Float, highlightCompression: Float,
                                        threshold: Float) -> Float {
        let e = exp2(Double(compensation))
        let comp = (max(0, Double(compensation)) + 1) * Double(highlightCompression) / 100
        let shoulder = 65536 / max(1, e) * Double(threshold) / 200 + 0.1
        let value = Double(x) * 65535
        guard comp > 0, value > shoulder else { return Float(e) }
        let r = (value - shoulder) * comp / (65536 - shoulder)
        return Float(log(1 + r * e) / r)
    }

    /// `[Exposure] Saturation` in HSV (TV-6).
    static func rawTherapeeSaturation(_ s: Float, amount: Float) -> Float {
        let p = min(1, max(-1, amount / 100))
        if p > 0 {
            let clamped = min(s, 1)
            return (1 - p) * s + p * (1 - pow(1 - clamped, 4))
        }
        return s * (1 + p)
    }

    static func applyHSVSaturation(_ rgb: SIMD3<Float>, _ map: (Float) -> Float) -> SIMD3<Float> {
        let v = rgb.max()
        let lowest = rgb.min()
        guard v > 1e-7, v - lowest > 1e-7 else { return rgb }
        let s = (v - lowest) / v
        let newS = max(0, map(s))
        // HSV keeps hue and value: scale each channel's distance below the maximum.
        return SIMD3(repeating: v) - (SIMD3(repeating: v) - rgb) * (newS / s)
    }

    /// CIE D-series (T > 4000 K) or Planckian (Kim et al. fit, 1667-4000 K) chromaticity.
    static func illuminantChromaticity(_ temperature: Double) -> SIMD2<Double>? {
        let t = temperature
        guard t.isFinite, (1667...25_000).contains(t) else { return nil }
        if t > 4000 {
            let x = t <= 7000
                ? -4.6070e9 / (t * t * t) + 2.9678e6 / (t * t) + 99.11 / t + 0.244063
                : -2.0064e9 / (t * t * t) + 1.9018e6 / (t * t) + 247.48 / t + 0.237040
            return SIMD2(x, -3 * x * x + 2.87 * x - 0.275)
        }
        let x = -0.2661239e9 / (t * t * t) - 0.2343589e6 / (t * t) + 0.8776956e3 / t + 0.179910
        let y = t <= 2222
            ? -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
            : -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
        return SIMD2(x, y)
    }

    /// RawTherapee `temp2mul` multipliers normalised by their maximum (TV-6).
    static func rawTherapeeMultipliers(temperature: Double, green: Double = 1, equal: Double = 1) -> SIMD3<Double>? {
        guard let xy = illuminantChromaticity(temperature), green.isFinite, green > 0, equal.isFinite, equal > 0 else {
            return nil
        }
        let xWhite = xy.x / xy.y
        let zWhite = (1 - xy.x - xy.y) / xy.y
        let adj = (100 + (1000 - 1000 * equal) / 20) / 100
        let r = 3.2404542 * xWhite * adj - 1.5371385 - 0.4985314 * zWhite / adj
        let g = (-0.9692660 * xWhite + 1.8760108 + 0.0415560 * zWhite) / green
        let b = 0.0556434 * xWhite * adj - 0.2040259 + 1.0572252 * zWhite / adj
        let peak = max(r, max(g, b))
        guard peak > 0, r > 0, g > 0, b > 0 else { return nil }
        return SIMD3(r, g, b) / peak
    }

    /// Linear gains that re-balance an already-rendered D65 image as RawTherapee's white
    /// balance would relative to its 6504 K default: the default multipliers divided by the
    /// preset's, normalised to keep Rec.709 luminance. Lower temperatures cool the image.
    static func rawTherapeeRenderedGains(temperature: Double, green: Double, equal: Double) -> SIMD3<Float>? {
        guard let base = rawTherapeeMultipliers(temperature: 6504),
              let target = rawTherapeeMultipliers(temperature: temperature, green: green, equal: equal) else { return nil }
        let gains = base / target
        let luminance = dot(gains, SIMD3<Double>(0.2126, 0.7152, 0.0722))
        guard luminance > 0 else { return nil }
        return SIMD3<Float>(Float(gains.x / luminance), Float(gains.y / luminance), Float(gains.z / luminance))
    }

    // MARK: - Lab (D65 white, from linear Rec.709)

    static func lab(fromLinear rgb: SIMD3<Float>) -> SIMD3<Float> {
        let x = dot(SIMD3<Float>(0.4123908, 0.3575843, 0.1804808), rgb) / 0.95047
        let y = dot(SIMD3<Float>(0.2126390, 0.7151687, 0.0721923), rgb)
        let z = dot(SIMD3<Float>(0.0193308, 0.1191948, 0.9505322), rgb) / 1.08883
        func f(_ t: Float) -> Float { t > 216.0 / 24389.0 ? cbrt(t) : (24389.0 / 27.0 * t + 16) / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    static func linear(fromLab lab: SIMD3<Float>) -> SIMD3<Float> {
        let fy = (lab.x + 16) / 116
        let fx = fy + lab.y / 500
        let fz = fy - lab.z / 200
        func inverse(_ t: Float) -> Float { t * t * t > 216.0 / 24389.0 ? t * t * t : (116 * t - 16) * 27 / 24389 }
        let x = inverse(fx) * 0.95047
        let y = lab.x > 8 ? fy * fy * fy : lab.x * 27 / 24389
        let z = inverse(fz) * 1.08883
        let xyz = SIMD3(x, y, z)
        return SIMD3(dot(SIMD3<Float>(3.2409699, -1.5373832, -0.4986108), xyz),
                     dot(SIMD3<Float>(-0.9692436, 1.8759675, 0.0415551), xyz),
                     dot(SIMD3<Float>(0.0556301, -0.2039770, 1.0569715), xyz))
    }

    // MARK: - Split toning (darktable splittoning.c, exact) and Lightroom mapping (lightroom.c)

    private static func hueToRGB(_ m1: Float, _ m2: Float, _ hue: Float) -> Float {
        var h = hue
        if h < 0 { h += 1 }
        if h > 1 { h -= 1 }
        if 6 * h < 1 { return m1 + (m2 - m1) * 6 * h }
        if 2 * h < 1 { return m2 }
        if 3 * h < 2 { return m1 + (m2 - m1) * (2.0 / 3.0 - h) * 6 }
        return m1
    }

    /// darktable's `hsl2rgb`, with hue as a fraction of a turn.
    static func hslToRGB(hue: Float, saturation: Float, lightness: Float) -> SIMD3<Float> {
        guard saturation > 0 else { return SIMD3(repeating: lightness) }
        let m2 = lightness < 0.5 ? lightness * (1 + saturation) : lightness + saturation - lightness * saturation
        let m1 = 2 * lightness - m2
        return SIMD3(hueToRGB(m1, m2, hue + 1.0 / 3.0), hueToRGB(m1, m2, hue), hueToRGB(m1, m2, hue - 1.0 / 3.0))
    }

    struct SplitToning: Equatable {
        var shadowHue: Float        // fraction of a turn
        var shadowSaturation: Float
        var highlightHue: Float
        var highlightSaturation: Float
        var balance: Float          // 0...1
        var compress: Float         // 0...100

        var isIdentity: Bool { shadowSaturation <= 1e-6 && highlightSaturation <= 1e-6 }

        /// `splittoning.c:152-209` (TV-4).
        func apply(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
            let lightness = (rgb.max() + rgb.min()) / 2
            let c = compress / 110 / 2
            guard lightness < balance - c || lightness > balance + c else { return rgb }
            let shadow = lightness < balance
            let amount = shadow ? abs(-balance + c + lightness) * 2 : abs(-balance - c + lightness) * 2
            let ra = min(1, max(0, amount))
            let target = PresetMath.hslToRGB(hue: shadow ? shadowHue : highlightHue,
                                             saturation: shadow ? shadowSaturation : highlightSaturation,
                                             lightness: lightness)
            return simd_clamp(rgb * (1 - ra) + target * ra, .zero, .one)
        }

        /// Lightroom split toning as darktable's open importer maps it (`lightroom.c:423-432, 1116-1144`).
        static func lightroom(shadowHue: Float, shadowSaturation: Float, highlightHue: Float,
                              highlightSaturation: Float, balance: Float) -> SplitToning {
            SplitToning(shadowHue: shadowHue / 360, shadowSaturation: 0.7 * min(100, max(0, shadowSaturation)) / 100,
                        highlightHue: highlightHue / 360,
                        highlightSaturation: 0.7 * min(100, max(0, highlightSaturation)) / 100,
                        balance: pow(min(1, max(0, 0.5 - balance / 200)), 1.5), compress: 0)
        }
    }

    /// Lightroom 10+ Colour Grading. Adobe does not publish the equations; this is the
    /// spec 1.4.C inferred approximation: three luminance masks whose crossover follows
    /// Balance and whose overlap follows Blending, tinting toward each wheel's HSL target,
    /// plus a Global wheel weighted by 4L(1-L). Black and white stay neutral.
    struct ColorGrade: Equatable {
        struct Wheel: Equatable {
            var hue: Float = 0          // degrees
            var saturation: Float = 0   // 0...100
            var luminance: Float = 0    // -100...100
            var isIdentity: Bool { saturation <= 1e-4 && abs(luminance) <= 1e-4 }
        }

        var shadows = Wheel()
        var midtones = Wheel()
        var highlights = Wheel()
        var global = Wheel()
        var blending: Float = 50
        var balance: Float = 0

        var isIdentity: Bool { shadows.isIdentity && midtones.isIdentity && highlights.isIdentity && global.isIdentity }

        /// Shadow, midtone and highlight weights for gamma luminance L. They sum to one.
        func masks(_ l: Float) -> SIMD3<Float> {
            let middle = min(0.85, max(0.15, 0.5 - 0.35 * balance / 100))
            // Wider Blending gives softer, more overlapping masks.
            let softness = 0.5 + min(100, max(0, blending)) / 100
            let shadow = pow(1 - PresetMath.smoothstep(0, middle, l), 1 / softness)
            let highlight = pow(PresetMath.smoothstep(middle, 1, l), 1 / softness)
            let midtone = max(0, 1 - shadow - highlight)
            return SIMD3(shadow, midtone, highlight)
        }

        func apply(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
            let l = dot(simd_clamp(rgb, .zero, .one), PresetMath.rec709Luma)
            let weights = masks(l)
            let endpoints = PresetMath.smoothstep(0, 0.05, l) * (1 - PresetMath.smoothstep(0.95, 1, l))
            var result = rgb
            let wheels: [(Wheel, Float)] = [
                (shadows, weights.x * endpoints), (midtones, weights.y), (highlights, weights.z * endpoints),
                (global, 4 * l * (1 - l)),
            ]
            for (wheel, weight) in wheels where !wheel.isIdentity && weight > 0 {
                if wheel.saturation > 1e-4 {
                    let lightness = (result.max() + result.min()) / 2
                    let target = PresetMath.hslToRGB(hue: wheel.hue / 360,
                                                     saturation: 0.7 * min(100, wheel.saturation) / 100,
                                                     lightness: min(1, max(0, lightness)))
                    result += (target - SIMD3(repeating: lightness)) * weight
                }
                if abs(wheel.luminance) > 1e-4 {
                    // Inferred scale: a full Luminance slider moves its zone by a quarter of the range.
                    result += SIMD3(repeating: 0.25 * min(100, max(-100, wheel.luminance)) / 100 * weight)
                }
            }
            return simd_clamp(result, .zero, .one)
        }
    }
}
