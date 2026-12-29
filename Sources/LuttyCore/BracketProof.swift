import CoreImage
import Foundation
import LuttyFoundation

/// An SDR comparison for inspection, never a replacement for the RAWs.
package struct BracketProof {
    package struct Registration: Sendable {
        package let dx, dy: Float
        package let confidence: Float
        package let measuredRatio: Float
        package var angle: Float = 0
    }

    package let comparison: CIImage
    package let short, long: Registration
    package let recovered, clipped, motion: Int

    package static func develop(_ bracket: SonyExposureBracket) throws -> Self {
        let decoded = try BracketDecoder.decode(short: bracket.short.url, reference: bracket.reference.url,
                                                long: bracket.long.url, maxDimension: 1536)
        return try compare(short: decoded.short, reference: decoded.reference, long: decoded.long,
                           width: decoded.width, height: decoded.height,
                           shortRatio: Float(bracket.short.shutterSeconds / bracket.reference.shutterSeconds),
                           longRatio: Float(bracket.long.shutterSeconds / bracket.reference.shutterSeconds))
    }

    static func compare(short: [SIMD3<Float>], reference: [SIMD3<Float>], long: [SIMD3<Float>],
                        width: Int, height: Int, shortRatio: Float, longRatio: Float) throws -> Self {
        func register(_ pixels: [SIMD3<Float>], ratio: Float) throws -> ([SIMD3<Float>], Registration) {
            guard let match = try BracketAlignment.alignBurst(pixels, to: reference, width: width,
                                                              height: height, exposureRatio: ratio) else {
                throw LuttyError.message("No reliable alignment at the recorded exposure. Use the single RAW.")
            }
            let measured = try measuredRatio(match.pixels, reference: reference, expected: ratio)
            return (match.pixels, Registration(dx: match.dx, dy: match.dy, confidence: match.confidence,
                                               measuredRatio: measured, angle: match.angle))
        }
        let (dark, a) = try register(short, ratio: shortRatio)
        let (bright, b) = try register(long, ratio: longRatio)
        let merged = try BracketFusion.merge(short: dark, reference: reference, long: bright, width: width,
                                             height: height, shortRatio: shortRatio, longRatio: longRatio)
        let image = try comparisonImage(reference: reference, merged: merged.pixels, width: width, height: height)
        return Self(comparison: image, short: a, long: b, recovered: merged.recovered,
                    clipped: merged.clipped, motion: merged.motion)
    }

    // Reject equalised or mislabelled exposures. Use green to avoid clipped
    // colour channels and sample only the useful overlap above the noise floor.
    static func measuredRatio(_ frame: [SIMD3<Float>], reference: [SIMD3<Float>], expected: Float) throws -> Float {
        var ratios: [Float] = []
        for i in stride(from: 0, to: reference.count, by: max(1, reference.count / 8192)) {
            let a = frame[i].y, b = reference[i].y
            if a > 0.015, b > 0.015, a < 0.85, b < 0.85 { ratios.append(a / b) }
        }
        ratios.sort()
        guard ratios.count >= 32, abs(ratios[ratios.count / 2] / expected - 1) <= 0.15 else {
            throw LuttyError.message("Cannot confirm the shutter ratios in the developed RAWs. Use the single RAW.")
        }
        return ratios[ratios.count / 2]
    }

    // Both halves use the same shoulder above 0.5, scaled by peak channel
    // to keep colour ratios intact. The float master stays unclamped.
    static func comparisonImage(reference: [SIMD3<Float>], merged: [SIMD3<Float>],
                                        width: Int, height: Int) throws -> CIImage {
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            throw LuttyError.message("Linear sRGB is unavailable.")
        }
        var rgba = [SIMD4<Float>]()
        rgba.reserveCapacity(2 * reference.count)
        for y in 0..<height {
            try Task.checkCancellation()
            let row = (y * width)..<((y + 1) * width)
            for source in [reference, merged] {
                for p in source[row] {
                    let peak = p.max()
                    let mapped = peak <= 0.5 ? p : p * ((1 - 0.25 / peak) / peak)
                    rgba.append(SIMD4(mapped, 1))
                }
            }
        }
        return CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) },
                       bytesPerRow: 2 * width * MemoryLayout<SIMD4<Float>>.stride,
                       size: CGSize(width: 2 * width, height: height), format: .RGBAf, colorSpace: space)
    }
}
