/// Global camera translation for a bounded, scene-linear exposure proof.
/// Local motion and occlusion still need to be handled by the merge.
public enum BracketAlignment {
    private struct Sample {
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
        try Task.checkCancellation()
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, width >= 6, height >= 6, count == pixels.count,
              count == reference.count, exposureRatio.isFinite, exposureRatio > 0 else { return nil }

        let rx = min(32, width / 6)
        let ry = min(32, height / 6)
        guard let (dx, dy, confidence) = try translation(
            width: width, height: height, exposureRatio: exposureRatio,
            horizontal: -rx...rx, vertical: -ry...ry,
            reference: { reference[$0] }, source: { pixels[$0] }
        ) else { return nil }
        if dx == 0 && dy == 0 { return (pixels, dx, dy, confidence) }

        var aligned = Array(repeating: SIMD3<Float>(repeating: .nan), count: count)
        for y in max(0, -dy)..<min(height, height - dy) {
            try Task.checkCancellation()
            let start = y * width + max(0, -dx)
            let source = start + dy * width + dx
            let length = width - abs(dx)
            aligned[start..<(start + length)] = pixels[source..<(source + length)]
        }
        return (aligned, dx, dy, confidence)
    }

    static func translation(
        width: Int, height: Int, exposureRatio: Float,
        horizontal: ClosedRange<Int>, vertical: ClosedRange<Int>,
        reference: (Int) -> SIMD3<Float>, source: (Int) -> SIMD3<Float>
    ) throws -> (dx: Int, dy: Int, confidence: Float)? {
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
        var dx = 0
        var dy = 0
        for j in vertical {
            try Task.checkCancellation()
            for i in horizontal {
                let offset = j * width + i
                var loss: Float = 0
                for sample in samples {
                    let value = luminance(source(sample.index + offset)) * sourceGain
                    let error = abs(value - sample.signal) * sample.weight
                    loss += error.isFinite ? min(1, error) : 1
                    if loss >= second { break }
                }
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

        // Require both agreement and a distinct minimum. Confidence measures
        // separation from the runner-up, discounted by residual disagreement.
        let mean = best / Float(samples.count)
        guard mean < 0.45, second - best > 0.015 * Float(samples.count),
              best < 0.9 * second else { return nil }
        let confidence = (1 - mean) * (1 - best / second)
        try Task.checkCancellation()
        return (dx, dy, confidence)
    }

    private static func luminance(_ rgb: SIMD3<Float>) -> Float {
        (rgb.x + 2 * rgb.y + rgb.z) * 0.25
    }
}
