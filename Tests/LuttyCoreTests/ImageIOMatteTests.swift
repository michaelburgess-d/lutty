import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import LuttyTestSupport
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
    @Test func rotatedExifOrientationAlignsAuxiliaryMatteWithPrimaryStill() async throws {
        let dir = try makeTempDir("lutty-imageio-oriented")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Stored as 64x36 with EXIF orientation 6 (90 degrees clockwise), so shown as 36x64. The left half of the
        // stored matte is the top half of the picture. The other mattes are half the size, as iPhones store them.
        func leftHalf(_ width: Int, _ height: Int) -> [UInt8] {
            (0..<(width * height)).map { $0 % width < width / 2 ? 255 : 0 }
        }
        let photo = dir.appending(path: "rotated-portrait.heic")
        try writePhotoWithAuxiliaryMattes(to: photo, rawWidth: 64, rawHeight: 36, exifOrientation: 6, mattes: [
            (kCGImageAuxiliaryDataTypePortraitEffectsMatte, 64, 36, leftHalf(64, 36)),
            (kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte, 32, 18, leftHalf(32, 18)),
            (kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte, 32, 18, leftHalf(32, 18)),
            (kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte, 32, 18, leftHalf(32, 18)),
        ])
        let opened = try GradeEngine().openStill(photo)
        #expect(opened.extent.size == CGSize(width: 36, height: 64))

        let provider = ImageIOMatteProvider()
        let available = provider.availableMattes(for: photo)
        #expect(available == [.person, .cameraHair, .cameraSkin, .cameraSky])
        for kind in available {
            let result = try #require(try provider.matte(kind: kind, source: photo, targetSize: opened.extent.size))
            #expect(result.image.width == 36 && result.image.height == 64)
            #expect(result.origin == .cameraAuxiliary && !result.isEmpty)
            let pixels = try #require(SmartMatteRefinement.extractGray8(from: result.image))
            func mean(rows: Range<Int>) -> Int {
                let values = rows.flatMap { row in (4..<32).map { Int(pixels[row * 36 + $0]) } }
                return values.reduce(0, +) / values.count
            }
            #expect(mean(rows: 4..<24) > 220, "\(kind) misses the top half")
            #expect(mean(rows: 40..<60) < 35, "\(kind) covers the bottom half")
        }

        // The camera's matte is used instead of a model, except when one person of several is asked for.
        let fallback = CountingFallbackProvider()
        let resolver = SmartMaskResolver(provider: fallback, cache: AnalysisCache(directory: dir.appending(path: "cache")))
        for kind in [SmartMaskKind.person, .cameraSky] {
            let matte = try await resolver.matte(for: SmartMaskConfig(kind: kind), source: photo, grade: Grade())
            #expect(matte.origin == .cameraAuxiliary && !matte.isEmpty)
        }
        #expect(fallback.calls == 0)
        let onePerson = try await resolver.matte(for: SmartMaskConfig(kind: .person, instances: [1]), source: photo, grade: Grade())
        #expect(onePerson.origin == .model)
        #expect(fallback.calls == 1)
    }
}
