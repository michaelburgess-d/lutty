import AVFoundation
import CoreImage
import Foundation
import LuttyFoundation

/// Equal-weight samples in linear sRGB. Register to the chosen still, retaining
/// subject motion. Only the reference, running sum and current frame stay live.
public enum MotionExposure {
    public struct Result: Sendable {
        public let png: Data
        public let frames: Int
    }

    public static func burst(_ files: [URL], key: Int) async throws -> Result {
        guard (2...60).contains(files.count), files.indices.contains(key),
              Set(files.map { $0.standardizedFileURL.resolvingSymlinksInPath() }).count == files.count else {
            throw LuttyError.message("Choose 2–60 distinct burst originals and a key frame.")
        }
        var rawSettings: BracketDecoder.Settings?
        func image(_ index: Int) throws -> CIImage {
            if files[index].pathExtension.lowercased() == "arw" {
                let (settings, image) = try BracketDecoder.open(files[index], matching: rawSettings, limit: 1536)
                rawSettings = settings
                return image
            }
            guard let image = CIImage(contentsOf: files[index], options: [.applyOrientationProperty: true]) else {
                throw LuttyError.message("Cannot decode \(files[index].lastPathComponent).")
            }
            return image
        }
        var stack = try Stack(image(key))
        for index in files.indices where index != key {
            try autoreleasepool { try stack.add(image(index)) }
        }
        return try stack.finish()
    }

    public static func movie(_ url: URL, start: CMTime, duration: CMTime, seconds: Double) async throws -> Result {
        guard seconds >= 0, seconds < duration.seconds else { throw LuttyError.message("Choose a time within the clip.") }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1536, height: 1536)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let key = try await generator.image(at: start + CMTime(seconds: seconds, preferredTimescale: max(duration.timescale, 60_000)))
        var stack = try Stack(CIImage(cgImage: key.image))
        var times = [key.actualTime]
        // Sample across the track clock, without counting a held frame twice.
        for i in 0..<24 {
            try Task.checkCancellation()
            let target = start + CMTimeMultiplyByRatio(duration, multiplier: Int32(i), divisor: 24)
            guard target < start + duration else { continue }
            let frame = try await generator.image(at: target)
            guard !times.contains(frame.actualTime) else { continue }
            times.append(frame.actualTime)
            try stack.add(CIImage(cgImage: frame.image))
        }
        return try stack.finish()
    }

    private struct Stack {
        let width: Int
        let height: Int
        let reference: [SIMD3<Float>]
        var sum: [SIMD3<Float>]
        var overlap: CGRect
        var count = 1
        static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

        let renderer: BracketDecoder.Renderer

        init(_ image: CIImage) throws {
            let context = try BracketDecoder.Renderer()
            renderer = context
            let (pixels, w, h) = try context.render(image, limit: 1536)
            width = w
            height = h
            reference = pixels
            sum = pixels
            overlap = CGRect(x: 0, y: 0, width: w, height: h)
        }

        mutating func add(_ image: CIImage) throws {
            let (pixels, w, h) = try renderer.render(image, limit: 1536)
            guard width == w, height == h, let match = try BracketAlignment.align(
                pixels, to: reference, width: w, height: h, exposureRatio: 1
            ) else { throw LuttyError.message("Cannot align the exposure. Choose matching frames with a detailed stationary background.") }
            overlap = overlap.intersection(CGRect(x: -match.dx, y: -match.dy, width: w, height: h))
            for i in sum.indices { sum[i] += match.pixels[i] }
            count += 1
        }

        func finish() throws -> Result {
            try Task.checkCancellation()
            guard count > 1 else { throw LuttyError.message("The exposure needs at least two frames.") }
            var pixels = [SIMD4<Float>]()
            pixels.reserveCapacity(Int(overlap.width * overlap.height))
            for y in Int(overlap.minY)..<Int(overlap.maxY) {
                for x in Int(overlap.minX)..<Int(overlap.maxX) {
                    pixels.append(SIMD4(sum[y * width + x] / Float(count), 1))
                }
            }
            let image = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: Int(overlap.width) * 16,
                                size: overlap.size, format: .RGBAf, colorSpace: Self.linear)
            guard let png = SharedCIContexts.working.pngRepresentation(of: image, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            else { throw LuttyError.message("Cannot render the long exposure.") }
            return Result(png: png, frames: count)
        }
    }
}
