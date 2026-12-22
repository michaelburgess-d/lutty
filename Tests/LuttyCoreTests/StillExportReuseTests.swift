import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

/// Work shared between target-size attempts and carousel slides must not change the files.
@Suite(.timeLimit(.minutes(1)))
struct StillExportReuseTests {
    private let engine = GradeEngine(context: SharedCIContexts.working)

    /// A detailed JPEG with camera tags, stored on its side when `orientation` is 6.
    private func writeSource(to url: URL, width: Int, height: Int, orientation: Int = 1) throws {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                bytes[offset] = UInt8((x * 255) / width)
                bytes[offset + 1] = UInt8((y * 255) / height)
                bytes[offset + 2] = UInt8((x * 31 + y * 17) % 256)
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: GradeEngine.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.8,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:04:03 12:00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Test", kCGImagePropertyTIFFModel: "Camera"],
        ]
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
    }

    @Test(.fastTest) func targetSizeAttemptsReuseThePictureUntilItsSizeChanges() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "still-reuse") { folder in
            let source = folder.appending(path: "source.jpg")
            try writeSource(to: source, width: 160, height: 100)
            let grade = Grade()
            let image = try engine.openStill(source)
            let configuration = try ProductionExport.Configuration(source: source, preset: "instagram-feed",
                                                                   settings: ["targetBytes": "900000"])
            var drawn: ProductionExport.DrawnStill?
            var pictures: [CGImage] = []
            var qualities: [Double?] = []
            for (index, attempt) in [(1.0, 1.0), (1.0, 0.3), (0.5, 0.3)].enumerated() {
                let plan = try configuration.resolve(bounds: image.extent, grade: grade, aspect: "keep", ext: "jpg",
                                                     imageScale: attempt.0, qualityCap: attempt.1)
                let shared = folder.appending(path: "shared-\(index).jpg")
                let alone = folder.appending(path: "alone-\(index).jpg")
                try ProductionExport.writeStill(image, from: source, to: shared, plan: plan, grade: grade, engine: engine,
                                                includeLocation: false, reusing: &drawn)
                try ProductionExport.writeStill(image, from: source, to: alone, plan: plan, grade: grade, engine: engine,
                                                includeLocation: false)
                #expect(try Data(contentsOf: shared) == Data(contentsOf: alone))
                pictures.append(try #require(drawn).picture)
                qualities.append(plan.jpegQuality)
            }
            #expect(qualities[0] != qualities[1])
            #expect(pictures[0] === pictures[1])
            #expect(pictures[1] !== pictures[2] && pictures[2].width < pictures[1].width)
        }
    }

    @Test(.fastTest) func carouselSlidesMatchSlidesEncodedInTurn() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "carousel-reuse") { folder in
            let source = folder.appending(path: "source.jpg")
            try writeSource(to: source, width: 320, height: 80)
            // Staging prepares the grade itself, which adds automatic adjustments.
            let grade = try await engine.preparedGrade(for: source, with: Grade())
            let settings = ["carouselSlides": "5"]
            let destinations = (1...5).map { folder.appending(path: "slide-\($0).jpg") }
            let staging = try ExportStaging(beside: destinations[0])
            defer { staging.finish() }
            let staged = try await ProductionExport.stageCarouselSplit(
                source: source, grade: grade, destinations: destinations, in: staging,
                preset: "instagram-feed", aspect: "keep", includeLocation: false, settings: settings)

            let image = try engine.openStill(source)
            let plan = try ProductionExport.Configuration(source: source, preset: "instagram-feed", settings: settings)
                .resolve(bounds: image.extent, grade: grade, aspect: "keep", ext: "jpg")
            let split = try #require(plan.carouselSplit)
            let format = try #require(MediaFormats.StillFormat(rawValue: plan.codec))
            let strip = try ProductionExport.renderQuantizedStill(image, plan: plan, grade: grade, engine: engine)
            try #require(staged.slides.count == 5)
            var contents = Set<Data>()
            for (index, slide) in staged.slides.enumerated() {
                let tile = try #require(strip.cropping(to: split.tileRects[index]))
                try ProductionExport.encodeStillImage(
                    tile, from: source, to: destinations[index], width: split.slideWidth, height: split.slideHeight,
                    format: format, colorSpace: plan.stillColorSpace, jpegQuality: plan.jpegQuality ?? 0.85, grade: grade,
                    includeLocation: false, dpi: plan.dpi, includeMetadata: plan.includeMetadata, stripGPS: plan.stripGPS,
                    tiffCompression: plan.tiffCompression, stillHDR: plan.stillHDR)
                let data = try Data(contentsOf: slide.stagedURL)
                #expect(try data == Data(contentsOf: destinations[index]))
                contents.insert(data)
            }
            #expect(contents.count == 5)
        }
    }

    @Test(.fastTest) func decodedStillHasTheSamePixels() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "decoded-still") { folder in
            let source = folder.appending(path: "source.jpg")
            try writeSource(to: source, width: 1024, height: 768, orientation: 6)
            func pixels(_ image: CIImage) -> [UInt8] {
                var bytes = [UInt8](repeating: 0, count: Int(image.extent.width * image.extent.height) * 8)
                bytes.withUnsafeMutableBytes { buffer in
                    engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: Int(image.extent.width) * 8,
                                          bounds: image.extent, format: .RGBAh, colorSpace: GradeEngine.rec709)
                }
                return bytes
            }
            let plain = try engine.openStill(source)
            let decoded = try engine.openDecodedStill(source)
            #expect(plain.extent == CGRect(x: 0, y: 0, width: 768, height: 1024))
            #expect(decoded.extent == plain.extent)
            #expect(pixels(decoded) == pixels(plain))
            #expect(throws: LuttyError.self) {
                _ = try engine.openDecodedStill(folder.appending(path: "missing.jpg"))
            }
        }
    }
}
