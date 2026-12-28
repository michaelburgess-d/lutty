import CoreImage
import Foundation
import ImageIO
import LuttyFoundation
import UniformTypeIdentifiers

/// Reduced-size proofs from a matched camera bracket. The caller checks capture
/// metadata and exposure ratios. No per-frame exposure normalisation is applied.
/// Values are extended linear sRGB, with nominal white at 1, in top-first rows.
/// Apple's demosaicing, camera matrix and downsampling mean that 1 is only an
/// approximation to sensor clipping. Before OS 26 highlight recovery is automatic.
public enum BracketDecoder {
    public static func decode(short: URL, reference: URL, long: URL, maxDimension: Int) throws
        -> (short: [SIMD3<Float>], reference: [SIMD3<Float>], long: [SIMD3<Float>], width: Int, height: Int) {
        let result = try decode([reference, short, long], maxDimension: maxDimension)
        return (result.frames[1], result.frames[0], result.frames[2], result.width, result.height)
    }

    static func decode(_ urls: [URL], maxDimension: Int) throws
        -> (frames: [[SIMD3<Float>]], width: Int, height: Int) {
        guard (3...8).contains(urls.count) else { throw LuttyError.message("Expected 3–8 RAWs.") }
        try Task.checkCancellation()
        guard maxDimension > 0 else { throw LuttyError.message("Choose a positive RAW proof size.") }
        let renderer = try Renderer()
        let limit = min(maxDimension, 1536)

        // Release each RAW graph before opening the next. Only the RGB
        // arrays and one RGBA scratch buffer need proof-sized storage.
        func frame(_ url: URL, matching reference: Settings? = nil) throws -> (Settings, [SIMD3<Float>]) {
            try autoreleasepool {
                try Task.checkCancellation()
                let (settings, image) = try open(url, matching: reference, limit: limit)
                let result = try renderer.render(image, limit: limit)
                var actual = settings
                actual.proof = CGSize(width: result.width, height: result.height)
                if let reference, reference.proof != actual.proof {
                    throw LuttyError.message("Developed bracket frames have different dimensions.")
                }
                return (actual, result.pixels)
            }
        }

        let (settings, first) = try frame(urls[0])
        var frames = [first]
        for url in urls.dropFirst() {
            frames.append(try frame(url, matching: settings).1)
        }
        return (frames, Int(settings.proof.width), Int(settings.proof.height))
    }

    static func open(_ url: URL, matching reference: Settings?, limit: Int? = nil) throws -> (Settings, CIImage) {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              UTType(identifier)?.conforms(to: .rawImage) == true,
              let raw = CIRAWFilter(imageURL: url) else {
            throw LuttyError.message("macOS could not open a bracket frame as RAW.")
        }
        let settings = reference ?? Settings(size: raw.nativeSize, orientation: raw.orientation,
                                             white: raw.neutralChromaticity)
        let size = settings.size
        guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) >= 1,
              size.width * size.height <= 100_000_000,
              (0...1).contains(settings.white.x), (0...1).contains(settings.white.y),
              settings.white.y > 0 else {
            throw LuttyError.message("Unsupported RAW dimensions or white balance.")
        }
        guard raw.nativeSize == size, raw.orientation == settings.orientation else {
            throw LuttyError.message("Bracket frames must have matching dimensions and orientation.")
        }
        configure(raw, white: settings.white)
        raw.scaleFactor = limit.map { Float(min(1, CGFloat($0) / max(size.width, size.height))) } ?? 1
        try Task.checkCancellation()
        guard let image = raw.outputImage else {
            throw LuttyError.message("macOS could not develop a bracket frame.")
        }
        return (settings, image)
    }

    struct Settings {
        let size: CGSize
        let orientation: CGImagePropertyOrientation
        let white: CGPoint
        var proof = CGSize.zero
    }

    private static func configure(_ raw: CIRAWFilter, white: CGPoint) {
        raw.neutralChromaticity = white
        raw.exposure = 0
        raw.baselineExposure = 0
        raw.shadowBias = 0
        raw.boostAmount = 0
        raw.extendedDynamicRangeAmount = 1
        raw.isGamutMappingEnabled = false
        if #available(macOS 26, iOS 26, *), raw.isHighlightRecoverySupported {
            raw.isHighlightRecoveryEnabled = false
        }
        if raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = false }
        if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
        if raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
        if raw.isContrastSupported { raw.contrastAmount = 0 }
        if raw.isDetailSupported { raw.detailAmount = 0 }
        if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = 0 }
        if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = 0 }
        if raw.isMoireReductionSupported { raw.moireReductionAmount = 0 }
    }

    struct Renderer {
        private let space: CGColorSpace
        private let context: CIContext

        init() throws {
            guard let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
                throw LuttyError.message("Could not create the linear sRGB colour space.")
            }
            space = linear
            context = CIContext(options: [.workingColorSpace: linear, .workingFormat: CIFormat.RGBAf.rawValue,
                                          .cacheIntermediates: false])
        }

        func native(_ image: CIImage, width: Int, height: Int) throws -> [SIMD4<Float16>] {
            var rgba = [SIMD4<Float16>](repeating: .zero, count: width * height)
            try rgba.withUnsafeMutableBytes { buffer in
                let destination = CIRenderDestination(bitmapData: buffer.baseAddress!, width: width, height: height,
                                                      bytesPerRow: width * 8, format: .RGBAh)
                destination.colorSpace = space
                destination.isFlipped = true
                let task = try context.startTask(toRender: image, from: image.extent, to: destination, at: .zero)
                _ = try task.waitUntilCompleted()
            }
            try Task.checkCancellation()
            return rgba
        }

        func render(_ image: CIImage, limit: Int) throws -> (pixels: [SIMD3<Float>], width: Int, height: Int) {
            let bounds = image.extent
            guard !bounds.isInfinite, !bounds.isEmpty, bounds.minX.isFinite, bounds.minY.isFinite,
                  bounds.width.isFinite, bounds.height.isFinite, (1...1536).contains(limit) else {
                throw LuttyError.message("Invalid RAW proof bounds.")
            }
            // The requested RAW scale is a hint. Fit the actual oriented extent.
            let scale = min(1, CGFloat(limit) / max(bounds.width, bounds.height))
            let width = max(1, Int((bounds.width * scale).rounded()))
            let height = max(1, Int((bounds.height * scale).rounded()))
            let fitted = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / bounds.width,
                                                   y: CGFloat(height) / bounds.height))
            try Task.checkCancellation()
            var rgba = [SIMD4<Float>](repeating: .zero, count: width * height)
            try rgba.withUnsafeMutableBytes { buffer in
                let destination = CIRenderDestination(bitmapData: buffer.baseAddress!, width: width, height: height,
                                                      bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride, format: .RGBAf)
                destination.colorSpace = space
                destination.isFlipped = true
                let task = try context.startTask(toRender: fitted, from: CGRect(x: 0, y: 0, width: width, height: height),
                                                 to: destination, at: .zero)
                _ = try task.waitUntilCompleted()
            }
            try Task.checkCancellation()
            var pixels = [SIMD3<Float>]()
            pixels.reserveCapacity(rgba.count)
            for (index, p) in rgba.enumerated() {
                if index % 16384 == 0 { try Task.checkCancellation() }
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite else {
                    throw LuttyError.message("A RAW frame produced invalid colour values.")
                }
                pixels.append(SIMD3(p.x, p.y, p.z))
            }
            return (pixels, width, height)
        }
    }
}
