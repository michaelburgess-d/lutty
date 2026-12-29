#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import LuttyFoundation

extension SplatExperiment {
    public struct Trial: Sendable, Encodable {
        public let samples, gaussians, iterations, workingArrayBytes: Int
        public let initialRMSE, finalRMSE, milliseconds: Double
        public let scope = "Single-view RGB fit on fixed planar Gaussians. No camera registration or 3D geometry training."
    }

    /// Measure a small CPU optimisation without installing a trainer or exporting private pixels.
    public static func trial(photo: URL) throws -> Trial {
        let start = ProcessInfo.processInfo.systemUptime
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 96,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        let invalid = LuttyError.message("Choose a readable local photograph.")
        guard photo.isFileURL, let source = CGImageSourceCreateWithURL(photo as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw invalid }
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw invalid }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        typealias RGB = SIMD3<Float>
        let columns = (w+3)/4, rows = (h+3)/4, n = columns*rows, steps = 12
        var colors = [RGB](repeating: RGB(repeating: 0.5), count: n)
        var initial = 0.0, final = 0.0
        // Four-pixel spacing, sigma two pixels. Backpropagate the normalized Gaussian blend.
        for step in 0...steps {
            try Task.checkCancellation()
            var gradient = [RGB](repeating: .zero, count: n)
            var mass = [Float](repeating: 0, count: n)
            var loss = 0.0
            for y in 0..<h {
                for x in 0..<w {
                    let p = 4*(y*w+x)
                    let target = RGB(Float(pixels[p]), Float(pixels[p+1]), Float(pixels[p+2])) / 255
                    var sum: RGB = .zero
                    var total: Float = 0
                    var weights = [(Int, Float)]()
                    for j in max(0,y/4-1)...min(rows-1,y/4+1) {
                        for i in max(0,x/4-1)...min(columns-1,x/4+1) {
                            let dx = Float(x-4*i)-1.5, dy = Float(y-4*j)-1.5
                            let weight = expf(-(dx*dx+dy*dy)/8)
                            let index = j*columns+i
                            sum += colors[index] * weight
                            total += weight
                            weights.append((index, weight))
                        }
                    }
                    let error = target - sum / total
                    loss += Double((error * error).sum())
                    for (index, weight) in weights {
                        gradient[index] += error * (weight/total)
                        mass[index] += weight/total
                    }
                }
            }
            final = sqrt(loss / Double(3*w*h))
            if step == 0 { initial = final }
            if step < steps {
                for i in colors.indices { colors[i] += gradient[i] / mass[i] }
            }
        }
        return Trial(samples: w*h, gaussians: n, iterations: steps,
                     workingArrayBytes: w*h*4 + n*(2*MemoryLayout<RGB>.stride + MemoryLayout<Float>.stride),
                     initialRMSE: initial, finalRMSE: final,
                     milliseconds: (ProcessInfo.processInfo.systemUptime - start)*1000)
    }
}
#endif
