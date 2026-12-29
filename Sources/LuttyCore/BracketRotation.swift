import Foundation

extension BracketAlignment {
    /// Top-first coordinates. Rotate about the image centre, then translate.
    /// Always sample the original once, also when rendering a strip.
    struct Warp {
        let width, height: Int
        let offset: SIMD2<Float>
        private let centre: SIMD2<Float>
        private let cosine, sine: Float

        init(width: Int, height: Int, offset: SIMD2<Float>, angle: Float) {
            self.width = width
            self.height = height
            self.offset = offset
            centre = SIMD2(Float(width - 1), Float(height - 1)) * 0.5
            cosine = cos(angle)
            sine = sin(angle)
        }

        func position(_ index: Int) -> SIMD2<Float> {
            let x = Float(index % width) - centre.x
            let y = Float(index / width) - centre.y
            return centre + offset + SIMD2(cosine * x - sine * y, sine * x + cosine * y)
        }

        func sample(_ index: Int, source: (Int) -> SIMD3<Float>) -> SIMD3<Float>? {
            let point = position(index)
            guard point.x >= 0, point.y >= 0, point.x <= Float(width - 1), point.y <= Float(height - 1)
            else { return nil }
            let x = Int(point.x), y = Int(point.y)
            let fx = point.x - Float(x), fy = point.y - Float(y)
            func row(_ p: Int) -> SIMD3<Float> {
                let a = source(p)
                return fx == 0 ? a : a + (source(p + 1) - a) * fx
            }
            let index = y * width + x
            let a = row(index)
            return fy == 0 ? a : a + (row(index + width) - a) * fy
        }
    }

    /// Use a sparse subset to nominate a roll. Recheck on all sites, including
    /// distant competing translations, before allowing it to replace translation.
    static func rotation(samples: [Sample], width: Int, height: Int, gain: Float,
                         horizontal: ClosedRange<Int>, vertical: ClosedRange<Int>,
                         seed: SIMD2<Float>, angle: Float, baseline: Float,
                         source: (Int) -> SIMD3<Float>) throws -> (Float, Float, Float, Float)? {
        let edge = Float(max(width, height)) / 2
        let limit: Float = 0.0262 // about 1.5 degrees
        let subset = stride(from: 0, to: samples.count, by: max(1, samples.count / 180)).map { samples[$0] }
        func loss(_ shift: SIMD2<Float>, _ roll: Float, _ sites: [Sample]) -> Float {
            let warp = Warp(width: width, height: height, offset: shift, angle: roll)
            var total: Float = 0
            for site in sites {
                guard let rgb = warp.sample(site.index, source: source) else { total += 1; continue }
                let error = abs(luminance(rgb) * gain - site.signal) * site.weight
                total += error.isFinite ? min(1, error) : 1
            }
            return total / Float(sites.count)
        }
        var shift = seed, roll = angle
        var best = loss(seed, angle, subset)
        func consider(_ offset: SIMD2<Float>, _ radians: Float, _ sites: [Sample]) {
            guard abs(radians) <= limit, offset.x >= Float(horizontal.lowerBound),
                  offset.x <= Float(horizontal.upperBound), offset.y >= Float(vertical.lowerBound),
                  offset.y <= Float(vertical.upperBound) else { return }
            let value = loss(offset, radians, sites)
            if value < best { best = value; shift = offset; roll = radians }
        }
        let span = angle == 0 ? Int((limit * edge).rounded(.up)) : 2
        for k in -span...span {
            try Task.checkCancellation()
            let radians = angle + Float(k) * min(limit, 1 / edge)
            for y in -2...2 {
                for x in -2...2 {
                    consider(seed + SIMD2(Float(x), Float(y)), radians, subset)
                }
            }
        }
        best = loss(shift, roll, samples)
        for step: Float in [0.5, 0.25, 0.125, 0.0625] {
            try Task.checkCancellation()
            let centre = shift, start = roll
            for k in -1...1 {
                for y in -1...1 {
                    for x in -1...1 {
                        consider(centre + SIMD2(Float(x), Float(y)) * step, start + Float(k) * step / edge, samples)
                    }
                }
            }
        }
        guard abs(roll) * edge >= 0.2, best < 0.4, best < baseline * 0.8 else { return nil }

        // Compare integer translations at this roll without interpolating
        // millions of taps. Exclude the immediate subpixel basin.
        let warp = Warp(width: width, height: height, offset: .zero, angle: roll)
        let rx = max(abs(horizontal.lowerBound), abs(horizontal.upperBound))
        let ry = max(abs(vertical.lowerBound), abs(vertical.upperBound))
        let sites = samples.compactMap { site -> Sample? in
            let point = warp.position(site.index)
            let x = Int(point.x.rounded()), y = Int(point.y.rounded())
            guard x >= rx, x < width - rx, y >= ry, y < height - ry else { return nil }
            return Sample(index: y * width + x, signal: site.signal, weight: site.weight)
        }
        guard sites.count >= samples.count * 3 / 4 else { return nil }
        var rival: Float = 1
        for y in vertical {
            try Task.checkCancellation()
            for x in horizontal where abs(Float(x) - shift.x) >= 1 || abs(Float(y) - shift.y) >= 1 {
                var total: Float = 0
                let offset = y * width + x
                for site in sites {
                    let error = abs(luminance(source(site.index + offset)) * gain - site.signal) * site.weight
                    total += error.isFinite ? min(1, error) : 1
                    if total >= rival * Float(sites.count) { break }
                }
                rival = min(rival, total / Float(sites.count))
            }
        }
        guard rival - best > 0.015, best < rival * 0.9 else { return nil }
        return (shift.x, shift.y, (1 - best) * (1 - best / rival), roll)
    }
}
