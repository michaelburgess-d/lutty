#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import LuttyFoundation

public enum SpatialAnalysis {
    /// Input order is the capture path. Never change source files or silently drop an observation.
    public static func prepare(_ urls: [URL], name: String) async throws -> SpatialSession {
        var session = SpatialSession(name: name, views: [])
        var samples: [Sample] = []
        for url in urls {
            try Task.checkCancellation()
            let sample = try autoreleasepool { try Sample(url) }
            samples.append(sample)
            session.views.append(sample.view)
        }

        let scores = samples.compactMap { $0.view.sharpness }.sorted()
        let soft = scores.isEmpty ? 0 : max(2, scores[scores.count / 2] * 0.25)
        var leaders: [Int] = []
        for i in samples.indices {
            try Task.checkCancellation()
            var view = samples[i].view
            if (view.sharpness ?? 0) < soft {
                view.reason = "Possible blur or low texture"
                session.warnings.append("\(view.url.lastPathComponent) has little detail. Check focus.")
            }
            if let warning = view.metadata["highlightWarning"] {
                session.warnings.append("\(view.url.lastPathComponent) · \(warning)")
            }
            // Match against the original leader so a slow camera move cannot chain into one viewpoint.
            let match = leaders.reversed().first { samples[i].sameView(as: samples[$0]) }
            if let j = match {
                view.group = session.views[j].group
                view.included = false
                view.reason = samples[i].differentExposure(from: samples[j])
                    ? "Alternate exposure" : "Near duplicate"
                view.metadata["similarity"] = String(samples[i].correlation(samples[j], dx: 0, dy: 0))
            } else {
                view.group = view.id
                if let previous = leaders.last {
                    let alignment = samples[i].alignment(to: samples[previous])
                    view.metadata["previousView"] = session.views[previous].id.uuidString
                    view.metadata["correlation"] = String(alignment.score)
                    if alignment.score >= 0.65 {
                        let area = (side - abs(alignment.x)) * (side - abs(alignment.y))
                        let overlap = Double(area) / Double(side * side)
                        view.metadata["overlap"] = String(overlap)
                        view.metadata["registration"] = "Estimated translation (32 px grid) \(alignment.x),\(alignment.y)"
                        if samples[i].hasLocalChanges(from: samples[previous], dx: alignment.x, dy: alignment.y) {
                            view.metadata["maskSuggestion"] = "Inspect changed regions for motion or reflections before masking."
                            session.warnings.append("Local changes in \(view.url.lastPathComponent) may be motion, reflections or parallax.")
                        }
                        if overlap < 0.65 {
                            session.warnings.append("Low estimated overlap before \(view.url.lastPathComponent). Try an intermediate view.")
                        }
                    } else {
                        view.metadata["registration"] = "Uncertain"
                        session.warnings.append("Could not align \(view.url.lastPathComponent) with \(session.views[previous].url.lastPathComponent). Check for a gap or movement.")
                    }
                }
                leaders.append(i)
            }
            session.views[i] = view
        }
        if leaders.count < 3 { session.warnings.append("Capture more distinct viewpoints before building.") }
        session.warnings.append("Coverage is estimated in selection order. Camera poses and gaps are unmeasured.")
        return session
    }

    private static let side = 32
    private struct Sample {
        var view: SpatialView
        let pixels: [Double]

        init(_ url: URL) throws {
            guard UnifyFileFingerprint.resolved(url) != nil,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0 else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url]) }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
            }
            view = SpatialView(url: url)
            view.metadata = SpatialAnalysis.capture(source, index: index)
            let detail = try Self.gray(image, size: 128)
            pixels = try Self.gray(image, size: side)
            var energy = 0.0
            for y in 1..<127 {
                for x in 1..<127 {
                    let i = y * 128 + x
                    let horizontal = detail[i-1] + detail[i+1] - 2 * detail[i]
                    let vertical = detail[i-128] + detail[i+128] - 2 * detail[i]
                    energy += (horizontal + vertical) * (horizontal + vertical)
                }
            }
            view.sharpness = sqrt(energy) / 126
            if detail.filter({ $0 >= 252 }).count > detail.count / 20 {
                view.metadata["highlightWarning"] = "Bright areas may be clipped. Check for reflections."
            }
        }

        static func gray(_ image: CGImage, size: Int) throws -> [Double] {
            guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
                  let data = context.data else { throw CocoaError(.fileReadUnknown) }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: size * size).map { Double($0) }
        }

        func differentExposure(from other: Sample) -> Bool {
            ["exposureSeconds", "exposureBiasEV", "iso", "aperture"].contains {
                view.metadata[$0] != other.view.metadata[$0]
            }
        }

        func sameView(as other: Sample) -> Bool {
            if view.url == other.view.url { return true }
            // Low-detail images can have identical luminance despite showing different subjects.
            guard view.metadata["widthPixels"] == other.view.metadata["widthPixels"],
                  view.metadata["heightPixels"] == other.view.metadata["heightPixels"] else { return false }
            let score = correlation(other, dx: 0, dy: 0)
            return score > (differentExposure(from: other) ? 0.96 : 0.995)
        }

        // Normalised cross-correlation discounts exposure differences. Textureless patches give no evidence.
        func correlation(_ other: Sample, dx: Int, dy: Int) -> Double {
            var a = 0.0, b = 0.0, aa = 0.0, bb = 0.0, ab = 0.0
            for y in max(0, -dy)..<min(side, side - dy) {
                for x in max(0, -dx)..<min(side, side - dx) {
                    let p = pixels[y * side + x]
                    let q = other.pixels[(y + dy) * side + x + dx]
                    a += p
                    b += q
                    aa += p * p
                    bb += q * q
                    ab += p * q
                }
            }
            let n = Double((side - abs(dx)) * (side - abs(dy)))
            let va = aa - a * a / n, vb = bb - b * b / n
            guard va > 4 * n, vb > 4 * n else { return 0 }
            return (ab - a * b / n) / sqrt(va * vb)
        }

        // A small region that changes despite good overall alignment is worth reviewing.
        func hasLocalChanges(from other: Sample, dx: Int, dy: Int) -> Bool {
            var changed = 0, total = 0
            for y in max(0, -dy)..<min(side, side - dy) {
                for x in max(0, -dx)..<min(side, side - dx) {
                    let difference = pixels[y * side + x] - other.pixels[(y + dy) * side + x + dx]
                    if abs(difference) > 60 { changed += 1 }
                    total += 1
                }
            }
            return (0.02...0.20).contains(Double(changed) / Double(total))
        }

        func alignment(to other: Sample) -> (score: Double, x: Int, y: Int) {
            var best = (correlation(other, dx: 0, dy: 0), 0, 0)
            for y in -12...12 {
                for x in -12...12 {
                    let score = correlation(other, dx: x, dy: y)
                    if score > best.0 { best = (score, x, y) }
                }
            }
            return best
        }
    }
}
#endif
