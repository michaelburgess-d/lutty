/// Global camera registration for a bounded, scene-linear exposure proof.
/// Local motion and occlusion still need to be handled by the merge.
public enum BracketAlignment {
    struct Sample {
        let index: Int
        let signal: Float
        let weight: Float
    }

    /// Searches up to 32 pixels or one sixth of each dimension. The result at
    /// (x, y) comes from (x + dx, y + dy) at its original exposure, or all NaNs
    /// outside the overlap. Invalid inputs and uncertain matches return nil.
    public static func align(
        _ pixels: [SIMD3<Float>], to reference: [SIMD3<Float>],
        width: Int, height: Int, exposureRatio: Float
    ) throws -> (pixels: [SIMD3<Float>], dx: Int, dy: Int, confidence: Float)? {
        // Moving-photo stacks crop to an integer rectangle.
        guard let match = try alignBurst(pixels, to: reference, width: width, height: height,
                                         exposureRatio: exposureRatio, fractional: false) else { return nil }
        return (match.pixels, Int(match.dx), Int(match.dy), match.confidence)
    }

    static func alignBurst(
        _ pixels: [SIMD3<Float>], to reference: [SIMD3<Float>],
        width: Int, height: Int, exposureRatio: Float, fractional: Bool = true
    ) throws -> (pixels: [SIMD3<Float>], dx: Float, dy: Float, confidence: Float, angle: Float)? {
        try Task.checkCancellation()
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, width >= 6, height >= 6, count == pixels.count,
              count == reference.count, exposureRatio.isFinite, exposureRatio > 0 else { return nil }

        let rx = min(32, width / 6)
        let ry = min(32, height / 6)
        guard let (dx, dy, confidence, angle) = try translation(
            width: width, height: height, exposureRatio: exposureRatio,
            horizontal: -rx...rx, vertical: -ry...ry, fractional: fractional,
            reference: { reference[$0] }, source: { pixels[$0] }
        ) else { return nil }
        if angle == 0 && dx == 0 && dy == 0 { return (pixels, dx, dy, confidence, angle) }

        var aligned = Array(repeating: SIMD3<Float>(repeating: .nan), count: count)
        let sampler = Sampler(offset: SIMD2(dx, dy), width: width, height: height, angle: angle)
        for y in sampler.rows {
            try Task.checkCancellation()
            for x in sampler.columns {
                let p = y * width + x
                aligned[p] = sampler.sample(p) { pixels[$0] }
            }
        }
        return (aligned, dx, dy, confidence, angle)
    }

    /// Precompute the bilinear footprint once per frame. Only read taps
    /// with nonzero weight, including at the last row and column.
    struct Sampler {
        let columns, rows: Range<Int>
        private let start, strideY: Int
        private let fx, fy: Float
        private let warp: Warp?

        init(offset: SIMD2<Float>, width: Int, height: Int, angle: Float = 0) {
            warp = angle == 0 ? nil : Warp(width: width, height: height, offset: offset, angle: angle)
            let x = Int(offset.x.rounded(.down)), y = Int(offset.y.rounded(.down))
            fx = offset.x - Float(x)
            fy = offset.y - Float(y)
            start = y * width + x
            strideY = width
            columns = angle != 0 ? (0..<width) : max(0, -x)..<min(width, width - Int(offset.x.rounded(.up)))
            rows = angle != 0 ? (0..<height) : max(0, -y)..<min(height, height - Int(offset.y.rounded(.up)))
        }

        @inline(__always)
        func sample(_ index: Int, source: (Int) -> SIMD3<Float>) -> SIMD3<Float> {
            coveredSample(index, source: source) ?? SIMD3(repeating: .nan)
        }

        func coveredSample(_ index: Int, source: (Int) -> SIMD3<Float>) -> SIMD3<Float>? {
            if let warp { return warp.sample(index, source: source) }
            func row(_ p: Int) -> SIMD3<Float> {
                let a = source(p)
                return fx == 0 ? a : a + (source(p + 1) - a) * fx
            }
            let a = row(index + start)
            return fy == 0 ? a : a + (row(index + start + strideY) - a) * fy
        }
    }

    static func translation(
        width: Int, height: Int, exposureRatio: Float,
        horizontal: ClosedRange<Int>, vertical: ClosedRange<Int>, fractional: Bool = true,
        initialAngle: Float? = nil,
        reference: (Int) -> SIMD3<Float>, source: (Int) -> SIMD3<Float>
    ) throws -> (dx: Float, dy: Float, confidence: Float, angle: Float)? {
        let rx = max(abs(horizontal.lowerBound), abs(horizontal.upperBound))
        let ry = max(abs(vertical.lowerBound), abs(vertical.upperBound))
        guard width > 2 * rx, height > 2 * ry else { return nil }
        let innerWidth = width - 2 * rx
        let innerHeight = height - 2 * ry
        let columns = min(36, innerWidth)
        let rows = min(36, innerHeight)
        var samples: [Sample] = []

        // Compare in the brighter frame's units. Only use reference sites
        // expected to have detail below sensor white in both exposures.
        let referenceGain = max(1, exposureRatio)
        let sourceGain = max(1, 1 / exposureRatio)
        guard sourceGain.isFinite else { return nil }
        for row in 0..<rows {
            for column in 0..<columns {
                // Stagger samples within cells to avoid locking onto a repeating grid.
                let x = rx + (column * 37 + (row * 17 + column * 7) % 37) * innerWidth / (columns * 37)
                let y = ry + (row * 37 + (column * 19 + row * 11) % 37) * innerHeight / (rows * 37)
                let index = y * width + x
                let rgb = reference(index) * referenceGain
                guard rgb.x < 0.98, rgb.y < 0.98, rgb.z < 0.98 else { continue }
                let signal = luminance(rgb)
                guard signal > 0.01 else { continue }
                // Cap the influence of a moving subject at a 25% discrepancy,
                // allowing extra noise near black.
                samples.append(Sample(index: index, signal: signal, weight: 1 / (0.02 + 0.25 * signal)))
            }
        }
        guard samples.count >= max(24, columns * rows / 12) else { return nil }

        var best = Float.infinity
        var second = Float.infinity
        let margin = 0.015 * Float(samples.count)
        var candidates: [(x: Int, y: Int, loss: Float)] = []
        var dx = 0
        var dy = 0
        for j in vertical {
            try Task.checkCancellation()
            for i in horizontal {
                let cutoff = max(second, best + margin, best / 0.9)
                let offset = j * width + i
                var loss: Float = 0
                for sample in samples {
                    let value = luminance(source(sample.index + offset)) * sourceGain
                    let error = abs(value - sample.signal) * sample.weight
                    loss += error.isFinite ? min(1, error) : 1
                    if loss > cutoff { break }
                }
                if loss <= cutoff { candidates.append((i, j, loss)) }
                if loss < best {
                    second = best
                    best = loss
                    dx = i
                    dy = j
                } else if loss < second {
                    second = loss
                }
            }
        }

        var shift = SIMD2(Float(dx), Float(dy))
        // Half-pixel shifts can tie adjacent integer sites. Refine before
        // testing separation, but never resolve a repeated pattern by chance.
        if fractional && best > 0 {
            let ambiguous = candidates.contains(where: {
                (abs($0.x - dx) > 1 || abs($0.y - dy) > 1)
                    && ($0.loss - best <= margin || best >= 0.9 * $0.loss)
            })
            let coarse = best
            for step: Float in [0.5, 0.25, 0.125, 0.0625] {
                try Task.checkCancellation()
                let center = shift
                for j in -1...1 {
                    for i in -1...1 where i != 0 || j != 0 {
                        let trial = center + SIMD2(Float(i), Float(j)) * step
                        guard trial.x >= Float(horizontal.lowerBound), trial.x <= Float(horizontal.upperBound),
                              trial.y >= Float(vertical.lowerBound), trial.y <= Float(vertical.upperBound) else { continue }
                        let sampler = Sampler(offset: trial, width: width, height: height)
                        var loss: Float = 0
                        for sample in samples {
                            let value = luminance(sampler.sample(sample.index, source: source)) * sourceGain
                            let error = abs(value - sample.signal) * sample.weight
                            loss += error.isFinite ? min(1, error) : 1
                            if loss >= best { break }
                        }
                        if loss < best {
                            best = loss
                            shift = trial
                        }
                    }
                }
            }
            let mean = best / Float(samples.count)
            // Native refinement follows the proof's model. A failed
            // rotation must not silently export a different registration.
            let roll = initialAngle ?? 0
            if min(width, height) >= 48, roll != 0 || (initialAngle == nil && mean > 0.025) {
                let seed = roll == 0 ? shift : SIMD2(
                    Float(horizontal.lowerBound + horizontal.upperBound) / 2,
                    Float(vertical.lowerBound + vertical.upperBound) / 2)
                if let match = try rotation(samples: samples, width: width, height: height, gain: sourceGain,
                                            horizontal: horizontal, vertical: vertical, seed: seed,
                                            angle: roll, baseline: mean, source: source) {
                    return match
                }
            }
            guard !ambiguous, roll == 0 else { return nil }
            // Avoid softening an integer match for a marginal noise reduction.
            if best >= coarse * 0.95 {
                best = coarse
                shift = SIMD2(Float(dx), Float(dy))
            }
        }

        // Require both agreement and a distinct minimum. Confidence measures
        // separation from the runner-up, discounted by residual disagreement.
        let mean = best / Float(samples.count)
        guard mean < 0.45, second - best > margin,
              best < 0.9 * second else { return nil }
        let confidence = (1 - mean) * (1 - best / second)
        try Task.checkCancellation()
        return (shift.x, shift.y, confidence, 0)
    }

    static func luminance(_ rgb: SIMD3<Float>) -> Float {
        (rgb.x + 2 * rgb.y + rgb.z) * 0.25
    }
}
