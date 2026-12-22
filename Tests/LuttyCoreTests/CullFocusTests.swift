import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CullFocusTests {
    /// Fine texture on the left, the same texture out of focus in the middle, and a plain wall on the right.
    private static func picture() -> CGImage {
        let width = 600, height = 400
        var pixels = [UInt8](repeating: 128, count: width * height)
        for y in 0..<height { for x in 0..<400 {
            pixels[y * width + x] = (x / 7 + y / 9).isMultiple(of: 2) ? 60 : 200
        } }
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let sharp = CIImage(cgImage: context.makeImage()!), extent = sharp.extent
        let soft = sharp.cropped(to: CGRect(x: 0, y: 0, width: 400, height: 400)).clampedToExtent()
            .applyingGaussianBlur(sigma: 3).cropped(to: CGRect(x: 200, y: 0, width: 200, height: 400))
        return CIContext().createCGImage(soft.composited(over: sharp), from: extent)!
    }

    private static func region(_ x: Double) -> CGRect { CGRect(x: x - 0.06, y: 0.42, width: 0.12, height: 0.16) }

    private static func analysis(face: CGRect? = nil, faceSharpness: Float? = nil) -> CullAnalysis {
        CullAnalysis(sharpnessScore: 0.8, faceSharpnessScore: faceSharpness, isBlurry: false, clippedHighlights: 0, crushedShadows: 0, meanLuminance: 0.5,
                     isOverexposed: false, isUnderexposed: false, faces: face.map { [CullFace(boundingBox: $0)] } ?? [], compositeScore: 0.77)
    }

    @Test func scoresByWhereTheCameraFocused() throws {
        let image = Self.picture(), before = Self.analysis()
        let sharp = CullFocus.scoring(before, of: image, at: Self.region(0.17))
        let missed = CullFocus.scoring(before, of: image, at: Self.region(0.5))
        #expect(try #require(sharp.focusSharpnessScore) > 0.6 && !sharp.isBlurry)
        #expect(try #require(missed.focusSharpnessScore) < sharp.focusSharpnessScore! - 0.4)
        // The sharp detail is elsewhere, so the photo missed its subject.
        #expect(missed.sharpnessScore < sharp.sharpnessScore - 0.3 && missed.compositeScore < sharp.compositeScore)
        #expect(CullAnalyzer.preferredSharpnessROI(for: missed) == Self.region(0.5))
        #expect(try abs(#require(missed.comparisonPoint).x - 0.5) < 1e-9)
        #expect(try JSONDecoder().decode(CullAnalysis.self, from: JSONEncoder().encode(missed)) == missed)
        #expect(missed.withFeaturePrintData(nil) == missed)
    }

    @Test func changesNothingWithoutAFocusPoint() {
        let before = Self.analysis()
        #expect(CullFocus.scoring(before, of: Self.picture(), at: nil) == before)
        #expect(CullAnalyzer.preferredSharpnessROI(for: before) == nil)
    }

    @Test func aPlainAreaIsNotBlur() {
        let before = Self.analysis(), after = CullFocus.scoring(before, of: Self.picture(), at: Self.region(0.85))
        #expect(after.focusSharpnessScore == nil && after.sharpnessScore == before.sharpnessScore)
        #expect(after.compositeScore == before.compositeScore && after.isBlurry == before.isBlurry)
    }

    @Test func aFocusedFaceKeepsItsScore() throws {
        let face = CGRect(x: 0.4, y: 0.35, width: 0.2, height: 0.3)
        let on = Self.analysis(face: face, faceSharpness: 0.9), after = CullFocus.scoring(on, of: Self.picture(), at: Self.region(0.5))
        #expect(after.sharpnessScore == on.sharpnessScore && after.compositeScore == on.compositeScore && after.focusSharpnessScore == nil)
        #expect(try #require(CullAnalyzer.preferredSharpnessROI(for: after)).minY > face.minY)

        // Focus went to the background and left the face soft. The background's sharpness must not hide that.
        let off = CullFocus.scoring(Self.analysis(face: face, faceSharpness: 0.1), of: Self.picture(), at: Self.region(0.17))
        #expect(off.focusSharpnessScore != nil && off.isBlurry)
    }

    @Test func readsTheFocusAreaAndTheFullSizePictureOfARawFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).arw")
        defer { try? FileManager.default.removeItem(at: file) }
        let jpeg = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, Self.picture(), nil)
        #expect(CGImageDestinationFinalize(writer))
        // Focus a quarter across and down, in a camera held upright.
        var bytes = SonyFixture.raw(orientation: 8, jpeg: [0xFF, 0xD8, 0, 0], jpegLength: jpeg.length)
        // The third directory's offset, moved to the end of the file.
        let entry = 300 + 2 + 2 * 12 + 8
        bytes.replaceSubrange(entry..<entry + 4, with: SonyFixture.le(bytes.count, 4))
        try (Data(bytes) + (jpeg as Data)).write(to: file)

        let region = try #require(await CullFocus.region(in: file))
        #expect(abs(region.midX - 0.25) < 0.001 && abs(region.midY - 0.25) < 0.001)
        #expect(region.width >= 0.06 && region.height >= 0.06)
        let image = try #require(CullFocus.fullSizeImage(in: file))
        #expect(image.extent.size == CGSize(width: 400, height: 600))
        #expect(await CullFocus.region(in: file.deletingPathExtension().appendingPathExtension("jpg")) == nil)
    }
}
