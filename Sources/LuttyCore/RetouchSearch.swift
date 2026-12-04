import CoreImage
import Foundation

public extension GradeEngine {
    /// Rank nearby source offsets using a bounded sample of the oriented, unretouched image.
    /// Validate the chosen offset at full image resolution before committing it.
    func retouchSourceOffsets(in image: CIImage, center: CGPoint, radius: Double, mode: RetouchSpot.Mode,
                              avoiding: [RetouchSpot]) throws -> [CGPoint] {
        try Task.checkCancellation()
        try RetouchSpot.validatePlacement(center: center, radius: radius)
        let extent = image.extent
        guard RetouchRegion.supports(extent) else { return [] }
        let longEdge = max(extent.width, extent.height)
        let pixelRadius = radius * longEdge
        guard pixelRadius >= 1 else { return [] }
        let target = RetouchRegion.pixelPoint(center, in: extent)
        let ringRadius = RetouchRegion.ringRadius(for: pixelRadius)
        let donorRadius = RetouchRegion.donorRadius(for: pixelRadius, mode: mode)
        let blocked = avoiding.prefix(RetouchSpot.maximumCount).compactMap { spot -> RetouchCircle? in
            guard (try? RetouchSpot.validatePlacement(center: spot.center, radius: spot.radius)) != nil else {
                return nil
            }
            return RetouchCircle(center: RetouchRegion.pixelPoint(spot.center, in: extent),
                                 radius: spot.radius * longEdge)
        } + [RetouchCircle(center: target, radius: pixelRadius)]

        let firstDistance = max(2.5 * pixelRadius, pixelRadius + donorRadius + 1)
        let sampleRadius = max(ringRadius + 1, donorRadius)
        var sampleBounds = RetouchRegion.pixelBounds(around: target, radius: sampleRadius)
        var candidates: [RetouchRegion] = []
        let searchID = UUID()
        for distanceScale in [1.0, 1.5, 2.25, 3.25] {
            let distance = firstDistance * distanceScale
            for direction in RetouchSearchSample.directions {
                let offset = CGPoint(x: (direction.x * distance).rounded() / extent.width,
                                     y: (direction.y * distance).rounded() / extent.height)
                guard let spot = try? RetouchSpot(id: searchID, mode: mode, center: center,
                                                  radius: radius, sourceOffset: offset),
                      let region = RetouchRegion(spot: spot, extent: extent),
                      !blocked.contains(where: { $0.intersectsDonor(region) }),
                      !candidates.contains(where: { $0.offset == region.offset }) else { continue }
                candidates.append(region)
                sampleBounds = sampleBounds.union(RetouchRegion.pixelBounds(around: region.donor, radius: sampleRadius))
            }
        }
        guard !candidates.isEmpty else { return [] }
        try Task.checkCancellation()
        let sample = RetouchSearchSample(image: image, bounds: sampleBounds.intersection(extent), context: context)
        try Task.checkCancellation()
        let targetRing = sample.ring(around: target, radius: ringRadius)
        var ranked: [(index: Int, score: Float)] = []
        for (index, region) in candidates.enumerated() {
            try Task.checkCancellation()
            guard image.isOpaque || sample.isOpaque(around: region.donor, radius: region.donorRadius) else { continue }
            let ring = sample.ring(around: region.donor, radius: ringRadius)
            guard let cost = RetouchSearchSample.matchCost(targetRing, ring, mode: mode) else { continue }
            let distance = hypot(region.offset.x, region.offset.y) / firstDistance
            ranked.append((index, cost + 0.0004 * Float(distance)))
        }
        ranked.sort { left, right in
            left.score == right.score ? left.index < right.index : left.score < right.score
        }
        return ranked.map {
            let offset = candidates[$0.index].offset
            return CGPoint(x: offset.x / extent.width, y: offset.y / extent.height)
        }
    }
}

private struct RetouchCircle {
    let center: CGPoint
    let radius: CGFloat

    func intersectsDonor(_ region: RetouchRegion) -> Bool {
        hypot(region.donor.x - center.x, region.donor.y - center.y) < radius + region.donorRadius
    }
}

private struct RetouchSearchSample {
    static let directions = (0..<16).map { index in
        let angle = Double(index) * .pi / 8
        return CGPoint(x: cos(angle), y: sin(angle))
    }

    private let bounds: CGRect
    private let scaleX: CGFloat
    private let scaleY: CGFloat
    private let width: Int
    private let height: Int
    private let pixels: [SIMD4<Float>]

    init(image: CIImage, bounds: CGRect, context: CIContext) {
        let scale = min(1, 160 / max(bounds.width, bounds.height))
        let width = max(1, Int((bounds.width * scale).rounded(.down)))
        let height = max(1, Int((bounds.height * scale).rounded(.down)))
        self.bounds = bounds
        self.width = width
        self.height = height
        self.scaleX = CGFloat(width) / bounds.width
        self.scaleY = CGFloat(height) / bounds.height

        let aligned = image.cropped(to: bounds)
            .transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY), highQualityDownsample: true)
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(aligned, toBitmap: buffer.baseAddress!, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: nil)
        }
        self.pixels = pixels
    }

    func ring(around center: CGPoint, radius: CGFloat) -> [SIMD3<Float>?] {
        Self.directions.map { direction in
            let point = CGPoint(x: floor(center.x + direction.x * radius) + 0.5,
                                y: floor(center.y + direction.y * radius) + 0.5)
            guard bounds.contains(point) else { return nil }
            let x = min(width - 1, Int((point.x - bounds.minX) * scaleX))
            let y = min(height - 1, Int((point.y - bounds.minY) * scaleY))
            let pixel = pixelAt(x: x, y: y)
            guard pixel.w >= 0.01, pixel.x.isFinite, pixel.y.isFinite, pixel.z.isFinite else { return nil }
            return SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w
        }
    }

    func isOpaque(around center: CGPoint, radius: CGFloat) -> Bool {
        let left = max(0, Int(floor((center.x - radius - bounds.minX) * scaleX)))
        let right = min(width - 1, Int(floor((center.x + radius - bounds.minX) * scaleX)))
        let bottom = max(0, Int(floor((center.y - radius - bounds.minY) * scaleY)))
        let top = min(height - 1, Int(floor((center.y + radius - bounds.minY) * scaleY)))
        guard left <= right, bottom <= top else { return false }
        let squaredRadius = radius * radius
        for y in bottom...top {
            let dy = bounds.minY + (CGFloat(y) + 0.5) / scaleY - center.y
            for x in left...right {
                let dx = bounds.minX + (CGFloat(x) + 0.5) / scaleX - center.x
                if dx * dx + dy * dy <= squaredRadius && pixelAt(x: x, y: y).w < 0.999 {
                    return false
                }
            }
        }
        return true
    }

    private func pixelAt(x: Int, y: Int) -> SIMD4<Float> {
        pixels[(height - 1 - y) * width + x]
    }

    static func matchCost(_ target: [SIMD3<Float>?], _ donor: [SIMD3<Float>?], mode: RetouchSpot.Mode) -> Float? {
        var sum = SIMD3<Float>.zero
        var squaredSum: Float = 0
        var count: Float = 0
        for (target, donor) in zip(target, donor) {
            guard let target, let donor else { continue }
            let difference = target - donor
            sum += difference
            squaredSum += squaredLength(difference)
            count += 1
        }
        guard count >= 3 else { return nil }
        let tone = squaredLength(sum / count)
        let texture = max(0, squaredSum / count - tone)
        let cost = tone * (mode == .heal ? 0.65 : 1) + texture + (16 - count) * 0.0001
        return cost.isFinite ? cost : nil
    }

    private static func squaredLength(_ color: SIMD3<Float>) -> Float {
        color.x * color.x + color.y * color.y + color.z * color.z
    }
}
