import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyGeneration

@Suite(.timeLimit(.minutes(1))) struct GenerationReferenceTests {
    private static let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Samples")

    enum Look: CaseIterable {
        case technicalLUT, adjustments
    }

    /// The frame that is sent looks like the one on screen, which is what an export renders.
    @Test(.tags(.media), .mediaTest, arguments: Look.allCases)
    func inputStageExposureWarmthAndTintApplyAndMatchViewerExport(look: Look) async throws {
        let clip = Self.samples.appending(path: "Media/SLog3-Cine-MovingChart.mp4")
        let warm = Self.samples.appending(path: "Looks/Warm.cube")
        let engine = GradeEngine()
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = .punchy
        grade.autoMode = .off
        let plain: GenerationReference.VideoFrame, changed: GenerationReference.VideoFrame
        switch look {
        case .technicalLUT:
            grade.technicalLook = try Cube(file: warm)
            plain = .init(seconds: 0.5, input: .slog3Cine, rendering: .standard)
            changed = .init(seconds: 0.5, input: .slog3Cine, rendering: .punchy, technicalLUT: warm)
        case .adjustments:
            grade.picture.exposure = 1
            grade.picture.warmth = 0.4
            grade.picture.tint = 0.3
            plain = .init(seconds: 0.5, input: .slog3Cine, rendering: .punchy)
            changed = .init(seconds: 0.5, input: .slog3Cine, rendering: .punchy, exposure: 1, warmth: 0.4, tint: 0.3)
        }

        func pixels(_ image: CIImage) -> [SIMD3<Float>] {
            engine.readPixels(image, in: image.extent.integral, colorSpace: GradeEngine.sRGB).map { SIMD3($0.x, $0.y, $0.z) }
        }
        let decoded = try await VideoFrameTimeline.load(from: clip).frame(at: 0.5, input: .slog3Cine).image
        let onScreen = pixels(PreviewMedia.scaled(engine.render(decoded, with: grade, includeText: false), longEdge: 1600))
        let sent = pixels(try await GenerationMedia.renderedFrame(clip, frame: changed, engine: engine))
        #expect(largestDifference(sent, onScreen) < 1e-4)

        // And the settings do something to this picture.
        let before = pixels(try await GenerationMedia.renderedFrame(clip, frame: plain, engine: engine))
        try #require(before.count == sent.count)
        func mean(_ value: (Int) -> Float) -> Float { before.indices.reduce(0) { $0 + value($1) } / Float(before.count) }
        switch look {
        case .technicalLUT:
            #expect(mean { simd_reduce_add(simd_abs(sent[$0] - before[$0])) / 3 } > 0.02)
        case .adjustments:
            let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
            #expect(mean { simd_dot(sent[$0] - before[$0], luma) } > 0.05)
            // This clip gains about 0.029 in mean red minus blue.
            #expect(mean { (sent[$0].x - sent[$0].z) - (before[$0].x - before[$0].z) } > 0.02)
        }
    }
}
