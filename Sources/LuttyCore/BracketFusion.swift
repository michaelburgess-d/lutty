/// Three aligned, row-major, scene-linear exposures. Ratios are shutter times
/// divided by the reference time. An all-NaN auxiliary pixel marks missing coverage.
public enum BracketFusion {
    public enum Failure: Error {
        case invalidDimensions, invalidRatios, invalidSample
    }

    private typealias RGB = SIMD3<Float>
    private static let white: Float = 0.99

    /// Returns reference-scale RGB without a display clamp. Each reference pixel
    /// with any saturated channel counts once as recovered (all channels available)
    /// or clipped (at least one unresolved). Motion counts reference fallbacks
    /// including the one-pixel guard band, excluding missing coverage.
    public static func merge(
        short: [SIMD3<Float>], reference: [SIMD3<Float>], long: [SIMD3<Float>],
        width: Int, height: Int, shortRatio: Float, longRatio: Float
    ) throws -> (pixels: [SIMD3<Float>], recovered: Int, clipped: Int, motion: Int) {
        try Task.checkCancellation()
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, !overflow, short.count == count,
              reference.count == count, long.count == count else { throw Failure.invalidDimensions }
        guard shortRatio > 0, shortRatio < 1, (1 / shortRatio).isFinite,
              longRatio > 1, longRatio.isFinite else { throw Failure.invalidRatios }

        var moving = [Bool](repeating: false, count: count)
        for i in reference.indices {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let s = short[i], r = reference[i], l = long[i]
            guard finite(r), finite(s) || missing(s), finite(l) || missing(l) else {
                throw Failure.invalidSample
            }
            if missing(s) || missing(l) { continue }
            guard disagrees(s, r, scale: shortRatio) || disagrees(r, l, scale: 1 / longRatio)
            else { continue }

            // Protect interpolation footprints and saturated neighbours where
            // the moving edge itself may be invisible in the reference.
            let x = i % width, y = i / width
            for row in max(0, y - 1)...min(height - 1, y + 1) {
                for column in max(0, x - 1)...min(width - 1, x + 1) {
                    moving[row * width + column] = true
                }
            }
        }

        var pixels = reference
        var recovered = 0, clipped = 0, motion = 0
        for i in reference.indices {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let s = short[i], r = reference[i], l = long[i]
            let covered = !missing(s) && !missing(l)
            if covered && moving[i] { motion += 1 }
            let blend = covered && !moving[i]
            var unresolved = false
            for c in 0..<3 {
                if r[c] >= white && (!blend || s[c] >= white) { unresolved = true }
                guard blend else { continue }
                // In the shot-noise regime, precision grows with exposure.
                // Fade near sensor white and suppress read noise near black.
                let a = confidence(s[c])
                let b = confidence(r[c])
                let d = confidence(l[c])
                let total = a * shortRatio + b + d * longRatio
                if total > 0 {
                    // Exposure cancels in the numerator after normalisation.
                    let sum = a * s[c] + b * r[c] + d * l[c]
                    let value = sum / total
                    guard value.isFinite else { throw Failure.invalidSample }
                    pixels[i][c] = value
                }
            }
            if unresolved { clipped += 1 }
            else if r.max() >= white { recovered += 1 }
        }
        return (pixels, recovered, clipped, motion)
    }

    private static func finite(_ v: RGB) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite
    }

    private static func missing(_ v: RGB) -> Bool {
        v.x.isNaN && v.y.isNaN && v.z.isNaN
    }

    private static func confidence(_ value: Float) -> Float {
        max(0, min(1, value / 0.02, (white - value) / 0.09))
    }

    private static func disagrees(_ darker: RGB, _ brighter: RGB, scale: Float) -> Bool {
        // Compare only the range measurable in both frames. A saturated
        // brighter sample is a lower bound, so only a deficit contradicts it.
        for c in 0..<3 {
            // A near-white but unsaturated surface still constrains the
            // short frame. Capping both would hide a displaced bright edge.
            let a = brighter[c] >= white ? min(darker[c], white * scale) : darker[c]
            let b = min(brighter[c], white) * scale
            if abs(a - b) > 0.012 + 0.08 * max(a, b) { return true }
        }
        return false
    }
}
