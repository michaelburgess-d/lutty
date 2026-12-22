import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutoBiasTests {
    @Test(arguments: [InputProfile.display, .slog3Cine])
    func sharedRenderMatchesMovingTheSliders(input: InputProfile) throws {
        let engine = GradeEngine()
        let image = CIImage(color: CIColor(red: 0.46, green: 0.48, blue: 0.53))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let bias = try AutoBias(offsets: [.exposure: 0.25, .warmth: 0.25, .contrast: -0.15, .shadows: 0.1])
        var stored = Grade()
        stored.input = input
        stored.autoMode = .auto
        stored.autoAdjustment = AutoAdjustment(mode: .auto, scope: .still, sampleCount: 64, exposureStops: 0.1)
        stored.autoBias = bias
        var baked = stored
        baked.autoBias = nil
        baked.picture.exposure = 0.25
        baked.picture.warmth = 0.25
        baked.picture.contrast = -0.15
        baked.picture.shadows = 0.1

        func rendered(_ grade: Grade) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 8 * 8 * 4)
            engine.context.render(engine.render(image, with: grade), toBitmap: &data, rowBytes: 8 * 4,
                                  bounds: image.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            return data
        }

        #expect(rendered(stored) == rendered(baked))
        baked.picture = PictureAdjustments()
        #expect(rendered(stored) != rendered(baked))
        stored.autoMode = .off
        baked.autoMode = .off
        #expect(rendered(stored) == rendered(baked))
    }
}
