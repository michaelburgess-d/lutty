import Foundation
import LuttyFoundation

/// Decode order is middle, short, long. The selected exposure determines
/// geometry and motion, but the output is always in middle-exposure units.
enum RawBurstHDR {
    typealias RGB = SIMD3<Float>

    static func proof(_ frames: [SonyExposureBracket.Frame], index: Int) throws -> BracketProof {
        let ordered = [frames[1], frames[0], frames[2]]
        let (images, width, height) = try BracketDecoder.decode(ordered.map(\.url), maxDimension: 1536)
        let ratios = ordered.map { Float($0.shutterSeconds / ordered[index].shutterSeconds) }
        var aligned = images
        var registrations: [BracketProof.Registration] = []
        for i in images.indices {
            if i == index {
                registrations.append(.init(dx: 0, dy: 0, confidence: 1, measuredRatio: 1))
                continue
            }
            guard let match = try BracketAlignment.alignBurst(images[i], to: images[index], width: width,
                                                              height: height, exposureRatio: ratios[i]) else {
                throw LuttyError.message("Cannot align to the selected HDR reference.")
            }
            let measured = try BracketProof.measuredRatio(match.pixels, reference: images[index], expected: ratios[i])
            aligned[i] = match.pixels
            registrations.append(.init(dx: match.dx, dy: match.dy, confidence: match.confidence, measuredRatio: measured, angle: match.angle))
        }
        let merged = try merge(aligned, index: index, ratios: ratios, width: width, height: height)
        let comparison = try BracketProof.comparisonImage(reference: images[index].map { $0 * ratios[0] },
                                                          merged: merged.pixels, width: width, height: height)
        return BracketProof(comparison: comparison, short: registrations[1], long: registrations[2],
                            recovered: merged.recovered, clipped: merged.clipped, motion: merged.motion)
    }

    static func merge(_ frames: [[RGB]], index: Int, ratios: [Float], width: Int, height: Int) throws
        -> (pixels: [RGB], recovered: Int, clipped: Int, motion: Int) {
        let middle = frames[0], short = frames[1], long = frames[2]
        let dark = ratios[1] / ratios[0], bright = ratios[2] / ratios[0]
        if index == 0 {
            return try BracketFusion.merge(short: short, reference: middle, long: long, width: width,
                                           height: height, shortRatio: dark, longRatio: bright)
        }

        // BracketFusion falls back to the middle frame. For an outer
        // reference use a stricter common-range test and replace the entire
        // guarded neighbourhood, including missing middle-frame coverage.
        var base = middle
        var protect = [Bool](repeating: false, count: middle.count)
        func differs(_ a: RGB, _ b: RGB, _ scale: Float) -> Bool {
            for c in 0..<3 {
                let x = b[c] >= 0.99 ? min(a[c], 0.99 * scale) : a[c]
                let y = min(b[c], 0.99) * scale
                if abs(x - y) > 0.01 + 0.07 * max(0, x, y) { return true }
            }
            return false
        }
        for p in middle.indices {
            if p.isMultiple(of: 4096) { try Task.checkCancellation() }
            if !middle[p].x.isFinite { base[p] = frames[index][p] * ratios[0] }
            guard middle[p].x.isFinite, short[p].x.isFinite, long[p].x.isFinite else {
                protect[p] = true
                continue
            }
            guard differs(short[p], middle[p], dark) || differs(middle[p], long[p], 1 / bright) else { continue }
            let x = p % width, y = p / width
            for row in max(0, y - 1)...min(height - 1, y + 1) {
                for column in max(0, x - 1)...min(width - 1, x + 1) {
                    protect[row * width + column] = true
                }
            }
        }
        var result = try BracketFusion.merge(short: short, reference: base, long: long, width: width,
                                             height: height, shortRatio: dark, longRatio: bright)
        result.motion = 0
        result.recovered = 0
        result.clipped = 0
        for p in middle.indices {
            if protect[p] {
                result.pixels[p] = frames[index][p] * ratios[0]
                if middle[p].x.isFinite && short[p].x.isFinite && long[p].x.isFinite { result.motion += 1 }
                if frames[index][p].max() >= 0.99 { result.clipped += 1 }
            } else if middle[p].max() >= 0.99 {
                if short[p].max() >= 0.99 { result.clipped += 1 } else { result.recovered += 1 }
            }
        }
        return result
    }
}
