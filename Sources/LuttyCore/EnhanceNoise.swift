import CoreImage
import Foundation

extension GradeEngine {
    /// Sample at preview resolution. Shrinking the whole frame to a histogram thumbnail
    /// would average away the high-frequency variation we want to measure.
    func enhanceNoiseReduction(in image: CIImage) throws -> Double {
        let bounds = image.extent
        let side = 16
        guard !bounds.isInfinite, bounds.width >= 48, bounds.height >= 48 else { return 0 }
        var estimates = [Double]()
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        for row in 0..<3 {
            for column in 0..<3 {
                try Task.checkCancellation()
                let x = bounds.minX + bounds.width * (CGFloat(column) + 0.5) / 3
                let y = bounds.minY + bounds.height * (CGFloat(row) + 0.5) / 3
                let tile = CGRect(x: floor(x) - 8, y: floor(y) - 8, width: 16, height: 16)
                rgba.withUnsafeMutableBytes { bytes in
                    context.render(image, toBitmap: bytes.baseAddress!, rowBytes: side * 4,
                                   bounds: tile, format: .RGBA8, colorSpace: Self.rec709)
                }
                var luma = [Int]()
                for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] == 255 {
                    luma.append((54 * Int(rgba[i]) + 183 * Int(rgba[i + 1]) + 19 * Int(rgba[i + 2])) / 256)
                }
                guard luma.count == side * side, let sigma = Self.enhanceNoiseSigma(luma) else { continue }
                estimates.append(sigma)
            }
        }
        guard estimates.count >= 3 else { return 0 }
        let sigma = estimates.sorted()[(estimates.count - 1) / 2]
        guard sigma >= 3 else { return 0 }
        return min(0.35, (sigma * 4).rounded() / 100)
    }

    /// Median absolute diagonal Haar coefficient of an opaque 16 × 16 patch.
    /// Reject clipped patches, strong edges and texture with a large tonal range.
    static func enhanceNoiseSigma(_ luma: [Int]) -> Double? {
        guard luma.count == 256 else { return nil }
        let sorted = luma.sorted()
        guard sorted[12] > 4, sorted[243] < 251, sorted[243] - sorted[12] < 40 else { return nil }
        var differences = [Int]()
        for y in stride(from: 0, to: 16, by: 2) {
            for x in stride(from: 0, to: 16, by: 2) {
                let i = y * 16 + x
                differences.append(abs(luma[i] - luma[i + 1] - luma[i + 16] + luma[i + 17]))
            }
        }
        return Double(differences.sorted()[31]) / (2 * 0.67449)
    }
}
