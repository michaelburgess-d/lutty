import CoreImage
import Foundation
import LuttyFoundation

extension RawBurstDevelopment {
    /// Top-first strips share a motion halo on each side. Only the interior
    /// reaches the bitmap, so a motion guard can cross a strip boundary.
    static func render(_ buffers: [[Pixel]], width: Int, height: Int, plan: Plan,
                       stripRows: Int? = nil) throws -> (CIImage, [SIMD2<Float>], [Float]) {
        let (offsets, limits, angles) = try refine(buffers, width: width, height: height, plan: plan)
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw LuttyError.message("Linear sRGB is unavailable.")
        }
        var data = Data(count: width * height * 8)
        var evidence = CleanBurst.Evidence()
        var changed = 0
        let original = buffers[plan.reference]
        let hdr = plan.hdr
        let step = stripRows ?? max(1, 262144 / width)
        try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            let output = bytes.bindMemory(to: Pixel.self)
            for start in stride(from: 0, to: height, by: step) {
                try Task.checkCancellation()
                let end = min(height, start + step)
                let radius = plan.portrait ? 3 : 1
                let top = max(0, start - radius), bottom = min(height, end + radius)
                let rows = bottom - top
                func strip(_ index: Int) throws -> [RGB] {
                    let frame = buffers[index], shift = offsets[index]
                    let sampler = BracketAlignment.Sampler(offset: shift, width: width, height: height, angle: angles[index])
                    var pixels = [RGB](repeating: RGB(repeating: .nan), count: width * rows)
                    for y in top..<bottom {
                        try Task.checkCancellation()
                        guard sampler.rows.contains(y) else { continue }
                        for x in sampler.columns {
                            guard let value = sampler.coveredSample(y * width + x, source: { rgb(frame[$0]) }) else { continue }
                            guard value.x.isFinite, value.y.isFinite, value.z.isFinite else {
                                throw BracketFusion.Failure.invalidSample
                            }
                            pixels[(y - top) * width + x] = value
                        }
                    }
                    return pixels
                }

                let reference = try strip(plan.reference)
                let merged: [RGB]
                if hdr {
                    let frames = try buffers.indices.map { i in
                        if i == plan.reference { return reference }
                        return try strip(i)
                    }
                    merged = try RawBurstHDR.merge(frames, index: plan.reference, ratios: plan.ratios,
                                                   width: width, height: rows).pixels
                } else {
                    var delta = [RGB](repeating: .zero, count: reference.count)
                    var moving = [Bool](repeating: false, count: reference.count)
                    for i in buffers.indices where i != plan.reference {
                        var pixels = try strip(i)
                        let ratio = plan.ratios[i]
                        if ratio > 1 {
                            // Long exposures add shadow detail only. Protect
                            // the short reference around clipped lights.
                            for p in pixels.indices {
                                pixels[p] = pixels[p].max() >= 0.95 ? RGB(repeating: .nan) : pixels[p] / ratio
                            }
                        }
                        try CleanBurst.accumulate(pixels, reference: reference, width: width, height: rows,
                                                  rows: 0..<rows, columns: 0..<width, limit: limits[i], radius: radius,
                                                  delta: &delta, moving: &moving)
                    }
                    let weight = 1 / Float(buffers.count)
                    for p in delta.indices {
                        delta[p] = moving[p] ? reference[p] : reference[p] + delta[p] * weight
                    }
                    merged = delta
                    evidence.sample(reference, merged, width: width)
                }
                for y in start..<end {
                    try Task.checkCancellation()
                    for x in 0..<width {
                        let p = (y - top) * width + x
                        let value = merged[p]
                        let pixel = Pixel(Float16(value.x), Float16(value.y), Float16(value.z), 1)
                        guard pixel.x.isFinite, pixel.y.isFinite, pixel.z.isFinite else {
                            throw BracketFusion.Failure.invalidSample
                        }
                        var source = original[y * width + x]
                        if hdr && plan.reference != 0 {
                            let scaled = rgb(source) * plan.ratios[0]
                            source = Pixel(Float16(scaled.x), Float16(scaled.y), Float16(scaled.z), 1)
                        }
                        if pixel != source { changed += 1 }
                        output[y * width + x] = pixel
                    }
                }
            }
        }
        guard hdr ? changed > 0 : (changed >= width * height / 20 && evidence.improved) else {
            throw LuttyError.message("No clear improvement in still areas. Use the single RAW.")
        }
        return (CIImage(bitmapData: data, bytesPerRow: width * 8, size: CGSize(width: width, height: height),
                        format: .RGBAh, colorSpace: space), offsets, angles)
    }
}
