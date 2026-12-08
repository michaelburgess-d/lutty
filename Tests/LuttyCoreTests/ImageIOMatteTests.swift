import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeRGBImage(width: Int, height: Int) throws -> CGImage {
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let off = (y * width + x) * 4
            rgba[off + 0] = UInt8((x * 255) / max(1, width - 1))
            rgba[off + 1] = UInt8((y * 255) / max(1, height - 1))
            rgba[off + 2] = 140
            rgba[off + 3] = 255
        }
    }
    let data = Data(rgba)
    let provider = try #require(CGDataProvider(data: data as CFData))
    return try #require(CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: GradeEngine.sRGB,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    ))
}

private func writePhotoWithAuxiliaryMattes(
    to url: URL,
    rawWidth: Int,
    rawHeight: Int,
    exifOrientation: Int = 1,
    mattes: [(type: CFString, width: Int, height: Int, pixels: [UInt8])]
) throws {
    let primary = try makeRGBImage(width: rawWidth, height: rawHeight)
    let uti = (url.pathExtension.lowercased() == "heic" ? UTType.heic : UTType.jpeg).identifier as CFString
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil))
    let props: [CFString: Any] = [
        kCGImagePropertyOrientation: exifOrientation,
    ]
    CGImageDestinationAddImage(destination, primary, props as CFDictionary)
    for matte in mattes {
        let auxInfo: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: Data(matte.pixels),
            kCGImageAuxiliaryDataInfoDataDescription: [
                kCGImagePropertyWidth: matte.width,
                kCGImagePropertyHeight: matte.height,
                kCGImagePropertyBytesPerRow: matte.width,
                kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8,
            ] as [CFString: Any],
        ]
        CGImageDestinationAddAuxiliaryDataInfo(destination, matte.type, auxInfo as CFDictionary)
    }
    #expect(CGImageDestinationFinalize(destination))
}

private final class CountingFallbackProvider: SmartMatteProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func modelID(kind: SmartMaskKind, instances: [Int]?) -> String { "fallback.\(kind.rawValue)" }
    func modelVersion(kind: SmartMaskKind, instances: [Int]?) -> String { "v1" }

    func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage) throws -> SmartMatteResult {
        lock.lock()
        _calls += 1
        lock.unlock()
        let pixels = [UInt8](repeating: 128, count: image.width * image.height)
        let cg = try #require(SmartMatteResult.makeGray8Image(pixels: pixels, width: image.width, height: image.height))
        let stats = SmartMatteResult.measure(gray8: pixels)
        return SmartMatteResult(image: cg, instanceCount: 1, coverage: stats.coverage, isEmpty: stats.isEmpty, origin: .model)
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ImageIOMatteTests {
    @Test func detectsAndExtractsPortraitAndSemanticAuxiliaryMattes() async throws {
        let dir = try makeTempDir("lutty-imageio-mattes")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 64x36 primary photo carrying lower-resolution 32x18 portrait, hair, skin, and sky mattes.
        let mw = 32
        let mh = 18
        func rectPixels(_ rect: CGRect) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: mw * mh)
            for y in 0..<mh {
                for x in 0..<mw where rect.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                    p[y * mw + x] = 255
                }
            }
            return p
        }

        let photoURL = dir.appending(path: "iphone-portrait.heic")
        try writePhotoWithAuxiliaryMattes(
            to: photoURL,
            rawWidth: 64,
            rawHeight: 36,
            exifOrientation: 1,
            mattes: [
                (kCGImageAuxiliaryDataTypePortraitEffectsMatte, mw, mh, rectPixels(CGRect(x: 8, y: 2, width: 16, height: 14))),
                (kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte, mw, mh, rectPixels(CGRect(x: 10, y: 1, width: 12, height: 5))),
                (kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte, mw, mh, rectPixels(CGRect(x: 12, y: 6, width: 8, height: 6))),
                (kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte, mw, mh, rectPixels(CGRect(x: 0, y: 0, width: 32, height: 6))),
            ]
        )

        let provider = ImageIOMatteProvider()
        let available = provider.availableMattes(for: photoURL)
        #expect(available == [.person, .cameraHair, .cameraSkin, .cameraSky])

        let targetSize = CGSize(width: 64, height: 36)
        for kind in available {
            let result = try #require(try provider.matte(kind: kind, source: photoURL, targetSize: targetSize))
            #expect(result.origin == .cameraAuxiliary)
            #expect(result.image.width == 64 && result.image.height == 36)
            #expect(!result.isEmpty && result.coverage > 0.05)
        }

        // Verify SmartMaskResolver uses camera auxiliary matte for `.person` (no Vision call) and `.cameraSky`,
        // while falling back to Vision when specific `instances` are requested.
        let fallback = CountingFallbackProvider()
        let resolver = SmartMaskResolver(
            provider: fallback,
            cache: AnalysisCache(directory: dir.appending(path: "cache"))
        )
        let personMatte = try await resolver.matte(for: SmartMaskConfig(kind: .person), source: photoURL, grade: Grade())
        #expect(personMatte.origin == .cameraAuxiliary)
        #expect(personMatte.modelID.hasPrefix(ImageIOMatteProvider.modelIDPrefix))
        #expect(fallback.calls == 0)

        let skyMatte = try await resolver.matte(for: SmartMaskConfig(kind: .cameraSky), source: photoURL, grade: Grade())
        #expect(skyMatte.origin == .cameraAuxiliary)
        #expect(!skyMatte.isEmpty)
        #expect(fallback.calls == 0)

        // Specific instance selection falls back to Vision provider.
        let person1 = try await resolver.matte(for: SmartMaskConfig(kind: .person, instances: [1]), source: photoURL, grade: Grade())
        #expect(person1.origin == .model)
        #expect(fallback.calls == 1)
    }

    @Test func rotatedExifOrientationAlignsAuxiliaryMatteWithPrimaryStill() throws {
        let dir = try makeTempDir("lutty-imageio-oriented")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Raw buffer is 64x36 landscape with EXIF orientation 6 (90° CW -> displayed 36x64 portrait).
        // Put the white matte on the raw LEFT half (x: 0..<32). After 90° CW rotation, raw left maps to displayed TOP (y: 0..<32)!
        let rawW = 64
        let rawH = 36
        var rawMatte = [UInt8](repeating: 0, count: rawW * rawH)
        for y in 0..<rawH {
            for x in 0..<(rawW / 2) {
                rawMatte[y * rawW + x] = 255
            }
        }

        let rotatedURL = dir.appending(path: "rotated-portrait.heic")
        try writePhotoWithAuxiliaryMattes(
            to: rotatedURL,
            rawWidth: rawW,
            rawHeight: rawH,
            exifOrientation: 6,
            mattes: [(kCGImageAuxiliaryDataTypePortraitEffectsMatte, rawW, rawH, rawMatte)]
        )

        let opened = try GradeEngine().openStill(rotatedURL)
        #expect(Int(opened.extent.width) == 36 && Int(opened.extent.height) == 64)

        let provider = ImageIOMatteProvider()
        let result = try #require(try provider.matte(kind: .person, source: rotatedURL, targetSize: opened.extent.size))
        #expect(result.image.width == 36 && result.image.height == 64)
        #expect(result.origin == .cameraAuxiliary)

        let pixels = try #require(SmartMatteRefinement.extractGray8(from: result.image))
        // In CGImage top-left coords: top half (y 4..<24) should be white (~255), bottom half (y 40..<60) should be black (~0).
        var topSum = 0
        var topCount = 0
        for y in 4..<24 {
            for x in 4..<32 {
                topSum += Int(pixels[y * 36 + x])
                topCount += 1
            }
        }
        var bottomSum = 0
        var bottomCount = 0
        for y in 40..<60 {
            for x in 4..<32 {
                bottomSum += Int(pixels[y * 36 + x])
                bottomCount += 1
            }
        }
        #expect(Double(topSum) / Double(topCount) > 220)
        #expect(Double(bottomSum) / Double(bottomCount) < 35)
    }

    @Test func absentAuxiliaryMatteFallsBackCleanly() async throws {
        let dir = try makeTempDir("lutty-imageio-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }

        let plainURL = dir.appending(path: "plain.png")
        let engine = GradeEngine()
        try engine.context.writePNGRepresentation(
            of: ViewerParityFixtures.chart(width: 64, height: 36),
            to: plainURL, format: .RGBA8, colorSpace: GradeEngine.sRGB
        )

        let provider = ImageIOMatteProvider()
        #expect(provider.availableMattes(for: plainURL).isEmpty)
        #expect(try provider.matte(kind: .person, source: plainURL, targetSize: CGSize(width: 64, height: 36)) == nil)

        let fallback = CountingFallbackProvider()
        let resolver = SmartMaskResolver(
            provider: fallback,
            cache: AnalysisCache(directory: dir.appending(path: "cache"))
        )
        let person = try await resolver.matte(for: SmartMaskConfig(kind: .person), source: plainURL, grade: Grade())
        #expect(person.origin == .model)
        #expect(fallback.calls == 1)

        // Camera-only kind (`hair`) on a plain PNG returns an empty matte rather than throwing.
        let hair = try await resolver.matte(for: SmartMaskConfig(kind: .cameraHair), source: plainURL, grade: Grade())
        #expect(hair.origin == .cameraAuxiliary)
        #expect(hair.isEmpty)
    }
}
