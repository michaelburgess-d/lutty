import LuttyFoundation

/// Equal-exposure, linear sRGB proof. The caller locks development settings
/// across the burst. All frames must register and agree at each blended site.
package enum CleanBurst {
    typealias RGB = SIMD3<Float>

    package static func merge(
        _ frames: [[SIMD3<Float>]], width: Int, height: Int, times: [Double]? = nil,
        referenceIndex: Int? = nil, portrait: Bool = false
    ) throws -> (pixels: [SIMD3<Float>], referenceIndex: Int, motionPixels: Int) {
        try Task.checkCancellation()
        guard (3...8).contains(frames.count), (6...1536).contains(width),
              (6...1536).contains(height), frames.allSatisfy({ $0.count == width * height }) else {
            throw LuttyError.message("Clean needs 3–8 matching frames up to 1536 pixels per side.")
        }

        let exposures = times ?? Array(repeating: 1, count: frames.count)
        guard exposures.count == frames.count, let shortest = exposures.min(), shortest > 0,
              exposures.allSatisfy({ $0.isFinite && $0 <= shortest * 8 }) else {
            throw LuttyError.message("Invalid burst exposure times.")
        }
        var best = -Double.infinity
        if let referenceIndex {
            guard frames.indices.contains(referenceIndex), exposures[referenceIndex] == shortest else {
                throw LuttyError.message("Choose a short exposure for Night.")
            }
        }
        var index = referenceIndex ?? 0
        for i in frames.indices where referenceIndex == nil && exposures[i] == shortest {
            let score = try sharpness(frames[i], width: width)
            if score > best {
                best = score
                index = i
            }
        }

        let reference = frames[index]
        // Accumulate differences so identical samples reproduce the original
        // exactly. Only one translated frame needs to be live at a time.
        var delta = [RGB](repeating: .zero, count: reference.count)
        var moving = [Bool](repeating: false, count: reference.count)
        var left = 0, right = width, top = 0, bottom = height
        for i in frames.indices where i != index {
            let ratio = Float(exposures[i] / shortest)
            guard let match = try BracketAlignment.alignBurst(
                frames[i], to: reference, width: width, height: height, exposureRatio: ratio
            ) else {
                throw LuttyError.message("Could not align frame \(i + 1). Use the single RAW.")
            }
            let sampler = BracketAlignment.Sampler(offset: SIMD2(match.dx, match.dy), width: width, height: height, angle: match.angle)
            left = max(left, sampler.columns.lowerBound)
            right = min(right, sampler.columns.upperBound)
            top = max(top, sampler.rows.lowerBound)
            bottom = min(bottom, sampler.rows.upperBound)
            var samples = match.pixels
            if ratio > 1 {
                _ = try BracketProof.measuredRatio(samples, reference: reference, expected: ratio)
                samples = samples.map { $0.max() >= 0.95 ? RGB(repeating: .nan) : $0 / ratio }
            }
            let limit = tolerance(samples, reference)
            try accumulate(samples, reference: reference, width: width, height: height,
                           rows: top..<bottom, columns: left..<right, limit: limit, radius: portrait ? 3 : 1,
                           delta: &delta, moving: &moving)
        }

        var motion = 0, changed = 0
        let weight = 1 / Float(frames.count)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let p = y * width + x
                let covered = y >= top && y < bottom && x >= left && x < right
                if covered && moving[p] { motion += 1 }
                guard covered && !moving[p] else {
                    delta[p] = reference[p]
                    continue
                }
                let correction = delta[p] * weight
                // Require spatially varying corrections across a meaningful
                // area. A uniform brightness change isn't noise reduction.
                let across = x + 1 < right && !moving[p + 1]
                    && magnitude(correction - delta[p + 1] * weight) > 0.0001
                let down = y + 1 < bottom && !moving[p + width]
                    && magnitude(correction - delta[p + width] * weight) > 0.0001
                if across || down { changed += 1 }
                delta[p] = reference[p] + correction
            }
        }
        guard changed >= reference.count / 20,
              improvesQuietAreas(reference, delta, width: width) else {
            throw LuttyError.message("Found no clear noise reduction in still areas. Use the single RAW.")
        }
        return (delta, index, motion)
    }

    static func accumulate(_ pixels: [RGB], reference: [RGB], width: Int, height: Int,
                           rows: Range<Int>, columns: Range<Int>, limit: Float, radius: Int = 1,
                           delta: inout [RGB], moving: inout [Bool]) throws {
        for y in rows {
            try Task.checkCancellation()
            for x in columns {
                let p = y * width + x
                let difference = pixels[p] - reference[p]
                let error = magnitude(difference)
                if difference.x.isFinite && error <= limit {
                    // Low-contrast parallax can fall inside the single-pixel
                    // noise allowance. A persistent signed residual across a
                    // patch is stronger evidence than one noisy sample.
                    if error > limit * 0.5, x > 0, x + 1 < width, y > 0, y + 1 < height {
                        var residual = RGB.zero
                        for row in (y - 1)...(y + 1) {
                            for q in (row * width + x - 1)...(row * width + x + 1) {
                                residual += pixels[q] - reference[q]
                            }
                        }
                        if magnitude(residual) > 9 * limit * 0.5 {
                            moving[p] = true
                            continue
                        }
                    }
                    delta[p] += difference
                } else {
                    // Protect the entire colour sample and a wider portrait
                    // fringe, including both positions of a moving edge.
                    for row in max(0, y - radius)...min(height - 1, y + radius) {
                        for column in max(0, x - radius)...min(width - 1, x + radius) {
                            moving[row * width + column] = true
                        }
                    }
                }
            }
        }
    }

    // Require enough smooth patches to demonstrate less local variation.
    // Ignore strong edges and unchanged areas (motion or uncovered borders).
    private static func improvesQuietAreas(_ reference: [RGB], _ result: [RGB], width: Int) -> Bool {
        var evidence = Evidence()
        evidence.sample(reference, result, width: width)
        return evidence.improved
    }

    struct Evidence {
        var before = 0.0, after = 0.0
        var patches = 0
        var improved: Bool { patches >= 64 && after < 0.98 * before }

        mutating func sample(_ reference: [RGB], _ result: [RGB], width: Int) {
            let step = max(1, reference.count / 16384)
            for i in stride(from: width + 1, to: reference.count, by: step) {
                guard !i.isMultiple(of: width), result[i] != reference[i] else { continue }
                let a = reference[i], b = result[i]
                let dx = a - reference[i - 1], dy = a - reference[i - width]
                guard magnitude(dx) < 0.02, magnitude(dy) < 0.02 else { continue }
                let mx = b - result[i - 1], my = b - result[i - width]
                before += Double((dx * dx + dy * dy).sum())
                after += Double((mx * mx + my * my).sum())
                patches += 1
            }
        }
    }

    static func magnitude(_ v: RGB) -> Float {
        max(abs(v.x), abs(v.y), abs(v.z))
    }

    // Median pairwise discrepancy resists a minority of moving pixels.
    // Cap its influence so widespread movement cannot license a large blend.
    static func tolerance(_ aligned: [RGB], _ reference: [RGB]) -> Float {
        var samples: [Float] = []
        for p in stride(from: 0, to: reference.count, by: max(1, reference.count / 8192)) {
            if aligned[p].x.isFinite { samples.append(magnitude(aligned[p] - reference[p])) }
        }
        samples.sort()
        return min(0.035, max(0.003, 4 * (samples.isEmpty ? 0 : samples[samples.count / 2])))
    }

    // Measure coherent horizontal and vertical edges in 2x2 cells. Averaging
    // across each edge and discounting weak gradients reduces noise bias.
    static func sharpness(_ pixels: [RGB], width: Int) throws -> Double {
        func light(_ p: RGB) -> Float {
            min(1, max(0, p.x * 0.25 + p.y * 0.5 + p.z * 0.25))
        }
        var score = 0.0
        for i in pixels.indices {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let rgb = pixels[i]
            guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else {
                throw LuttyError.message("Clean received invalid linear colour samples.")
            }
            guard i >= width, !i.isMultiple(of: width) else { continue }
            let a = light(pixels[i - width - 1]), b = light(pixels[i - width])
            let c = light(pixels[i - 1]), d = light(rgb)
            let dx = max(0, abs((a - b) + (c - d)) - 0.04)
            let dy = max(0, abs((a - c) + (b - d)) - 0.04)
            score += Double(dx * dx + dy * dy)
        }
        return score
    }
}
