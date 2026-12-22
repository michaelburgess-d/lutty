import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

// Needs the StyleKernels.swift integration hunk (Apple Log through the scene kernel).
@Suite(.timeLimit(.minutes(1))) struct AppleLogIntegrationTests {
    private func patch(_ rgb: SIMD3<Float>) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), colorSpace: GradeEngine.rec709)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
    }

    private func pixel(_ image: CIImage, _ engine: GradeEngine) -> SIMD3<Float> {
        var value = [Float](repeating: 0, count: 4)
        value.withUnsafeMutableBytes { buffer in
            engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                                  bounds: CGRect(x: 1, y: 1, width: 1, height: 1), format: .RGBAf,
                                  colorSpace: GradeEngine.rec709)
        }
        return SIMD3(value[0], value[1], value[2])
    }

    @Test(.fastTest) func appleLogRendersLikeTheEquivalentSLog3Gamut3Signal() {
        let engine = GradeEngine()
        for scene in [Float(0.02), 0.18, 0.9, 4] {
            let appleLog = SIMD3<Float>(repeating: HDRMath.appleLogEncode(scene))
            let sony = CameraLog.sonyCode(appleLog: appleLog)
            for rendering in LogRendering.allCases {
                var apple = Grade()
                apple.input = .appleLog
                apple.rendering = rendering
                apple.autoMode = .off
                var reference = apple
                reference.input = .slog3Gamut3
                let a = pixel(engine.render(patch(appleLog), with: apple), engine)
                let b = pixel(engine.render(patch(sony), with: reference), engine)
                #expect(simd_reduce_max(simd_abs(a - b)) < 0.002, "\(scene) \(rendering): \(a) vs \(b)")
            }
        }
        // Middle grey develops to the rendering's grey (scene 0.18 holds through every rendering).
        var grade = Grade()
        grade.input = .appleLog
        grade.autoMode = .off
        let scene = pixel(engine.normalize(patch(SIMD3(repeating: HDRMath.appleLogEncode(0.18))), with: grade), engine)
        let linear = scene.y < 0.081 ? scene.y / 4.5 : pow((scene.y + 0.099) / 1.099, 1 / 0.45)
        #expect(abs(linear - 0.18) < 0.004)
    }
}
