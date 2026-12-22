import CoreImage
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyGeneration

@Suite(.timeLimit(.minutes(1))) struct GenerationReferenceTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .absoluteURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static let slogClip = repoRoot.appending(path: "Samples/Media/SLog3-Cine-MovingChart.mp4")
    private static let warmCube = repoRoot.appending(path: "Samples/Looks/Warm.cube")

    @Test(.tags(.media), .mediaTest) func technicalLUTReferenceMatchesViewerExportAndDiffersFromBuiltIn() async throws {
        let engine = GradeEngine()
        let builtInFrame = GenerationReference.VideoFrame(seconds: 0.5, input: .slog3Cine, rendering: .standard)
        let lutFrame = GenerationReference.VideoFrame(
            seconds: 0.5,
            input: .slog3Cine,
            rendering: .punchy,
            technicalLUT: Self.warmCube
        )

        let builtInImage = try await GenerationMedia.renderedFrame(Self.slogClip, frame: builtInFrame, engine: engine)
        let lutImage = try await GenerationMedia.renderedFrame(Self.slogClip, frame: lutFrame, engine: engine)

        let builtInPixels = renderPixels(builtInImage, engine: engine)
        let lutPixels = renderPixels(lutImage, engine: engine)
        let vsBuiltIn = pixelDiff(builtInPixels, lutPixels)
        #expect(vsBuiltIn.mean > 0.02)

        // Compare directly against the viewer/export decode + render path.
        let timeline = try await VideoFrameTimeline.load(from: Self.slogClip)
        let decoded = try await timeline.frame(at: 0.5, input: .slog3Cine)
        var expectedGrade = Grade()
        expectedGrade.input = .slog3Cine
        expectedGrade.rendering = .punchy
        expectedGrade.technicalLook = try Cube(file: Self.warmCube)
        expectedGrade.autoMode = .off
        let expected = PreviewMedia.scaled(engine.render(decoded.image, with: expectedGrade, includeText: false), longEdge: 1600)
        let expectedPixels = renderPixels(expected, engine: engine)

        let parity = pixelDiff(lutPixels, expectedPixels)
        #expect(parity.max < 1e-4)
    }

    @Test(.tags(.media), .mediaTest) func inputStageExposureWarmthAndTintApplyAndMatchViewerExport() async throws {
        let engine = GradeEngine()
        let baselineFrame = GenerationReference.VideoFrame(seconds: 0.5, input: .slog3Cine, rendering: .punchy)
        let adjustedFrame = GenerationReference.VideoFrame(
            seconds: 0.5,
            input: .slog3Cine,
            rendering: .punchy,
            exposure: 1.0,
            warmth: 0.4,
            tint: 0.3
        )

        let baselinePixels = renderPixels(
            try await GenerationMedia.renderedFrame(Self.slogClip, frame: baselineFrame, engine: engine),
            engine: engine
        )
        let adjustedPixels = renderPixels(
            try await GenerationMedia.renderedFrame(Self.slogClip, frame: adjustedFrame, engine: engine),
            engine: engine
        )

        let baseStats = channelMeans(baselinePixels)
        let adjustedStats = channelMeans(adjustedPixels)
        #expect(adjustedStats.luma > baseStats.luma + 0.05)
        // This fixture gains about 0.029 in mean red-minus-blue.
        #expect((adjustedStats.r - adjustedStats.b) > (baseStats.r - baseStats.b) + 0.02)

        // Verify exact parity with the viewer/export render path.
        let timeline = try await VideoFrameTimeline.load(from: Self.slogClip)
        let decoded = try await timeline.frame(at: 0.5, input: .slog3Cine)
        var expectedGrade = Grade()
        expectedGrade.input = .slog3Cine
        expectedGrade.rendering = .punchy
        expectedGrade.picture.exposure = 1.0
        expectedGrade.picture.warmth = 0.4
        expectedGrade.picture.tint = 0.3
        expectedGrade.autoMode = .off
        let expected = PreviewMedia.scaled(engine.render(decoded.image, with: expectedGrade, includeText: false), longEdge: 1600)
        let expectedPixels = renderPixels(expected, engine: engine)

        let parity = pixelDiff(adjustedPixels, expectedPixels)
        #expect(parity.max < 1e-4)
    }

    private func decodeJPEGDataURI(_ dataURI: String) throws -> [Float] {
        let prefix = "data:image/jpeg;base64,"
        #expect(dataURI.hasPrefix(prefix))
        let bytes = try #require(Data(base64Encoded: String(dataURI.dropFirst(prefix.count))))
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let image = CIImage(cgImage: cgImage)
        return renderPixels(image, engine: GradeEngine())
    }

    private func renderPixels(_ image: CIImage, engine: GradeEngine) -> [Float] {
        let width = Int(image.extent.width.rounded())
        let height = Int(image.extent.height.rounded())
        let aligned = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            engine.context.render(
                aligned,
                toBitmap: buffer.baseAddress!,
                rowBytes: width * 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBAf,
                colorSpace: GradeEngine.sRGB
            )
        }
        return pixels
    }

    private func pixelDiff(_ a: [Float], _ b: [Float]) -> (mean: Double, max: Double) {
        #expect(a.count == b.count)
        var sum = 0.0
        var peak = 0.0
        var channels = 0
        for index in stride(from: 0, to: min(a.count, b.count), by: 4) {
            for offset in 0..<3 {
                let delta = abs(Double(a[index + offset]) - Double(b[index + offset]))
                sum += delta
                if delta > peak { peak = delta }
                channels += 1
            }
        }
        return (channels > 0 ? sum / Double(channels) : 0, peak)
    }

    private func channelMeans(_ pixels: [Float]) -> (r: Double, g: Double, b: Double, luma: Double) {
        var r = 0.0, g = 0.0, b = 0.0
        let count = pixels.count / 4
        for index in stride(from: 0, to: pixels.count, by: 4) {
            r += Double(pixels[index])
            g += Double(pixels[index + 1])
            b += Double(pixels[index + 2])
        }
        let n = Double(max(1, count))
        r /= n; g /= n; b /= n
        return (r, g, b, 0.2126 * r + 0.7152 * g + 0.0722 * b)
    }
}
