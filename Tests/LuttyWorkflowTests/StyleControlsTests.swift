import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

private func ramp(_ count: Int, from low: Float, to high: Float, tint: SIMD3<Float> = .one) -> [SIMD3<Float>] {
    (0..<count).map { index in tint * (low * pow(high / low, Float(index) / Float(count - 1))) }
}

/// A 64 x 36 frame of linear values, encoded into the Rec.709 working space.
private func frame(_ scene: [SIMD3<Float>], width: Int = 64, height: Int = 36) -> CIImage {
    var values: [Float] = []
    values.reserveCapacity(width * height * 4)
    for index in 0..<(width * height) {
        let linear = scene[index * scene.count / (width * height)]
        for channel in 0..<3 { values.append(Float(StyleAutoEstimator.encode(Double(linear[channel])))) }
        values.append(1)
    }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                   size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private let neutralScene = ramp(400, from: 0.03, to: 0.85)
private let underexposedScene = neutralScene.map { $0 * 0.2 }
private let warmScene = ramp(400, from: 0.01, to: 0.7, tint: SIMD3(1.25, 1, 0.75))
/// A dark subject against a bright, partly clipped sky.
private let backlitScene = ramp(240, from: 0.004, to: 0.03) + Array(repeating: SIMD3<Float>(1, 1, 1), count: 100)
    + ramp(60, from: 0.7, to: 0.95)
/// A dark street with a few lamps: low key, not underexposed.
private let nightScene = ramp(380, from: 0.001, to: 0.02) + Array(repeating: SIMD3<Float>(1, 0.9, 0.7), count: 20)

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleAutoEstimatorTests {

    @Test func autoCorrectsWhatASceneNeedsAndLeavesTheRest() {
        let balanced = StyleAutoEstimator.estimate(samples: underexposedScene)
        #expect(balanced.adjustments.exposure >= 1)
        #expect(balanced.adjustments.warmth == 0)
        let subtle = StyleAutoEstimator.estimate(samples: underexposedScene, method: .subtle)
        #expect(abs(subtle.adjustments.exposure - balanced.adjustments.exposure / 2) <= 0.05)
        let levels = StyleAutoEstimator.estimate(samples: underexposedScene, method: .levels)
        #expect(levels.adjustments.exposure >= 1)
        // Night: as dark on average, but with lamps, so it is kept dark instead of pulled to gray.
        let night = StyleAutoEstimator.estimate(samples: nightScene)
        #expect(night.adjustments.exposure <= 0.5)

        let neutral = StyleAutoEstimator.estimate(samples: neutralScene)
        #expect(neutral.method == .balanced && abs(neutral.adjustments.exposure) <= 0.25)
        #expect(neutral.adjustments.warmth == 0 && neutral.adjustments.tint == 0)
        #expect(neutral.notes.count == StyleAutoControl.allCases.count)
        for empty in [Array(repeating: SIMD3<Float>.zero, count: 64), []] {
            let estimate = StyleAutoEstimator.estimate(samples: empty)
            #expect(estimate.adjustments == PictureAdjustments() && estimate.notes.isEmpty)
        }

        // Against a bright sky the shadows come up, not the exposure.
        let backlit = StyleAutoEstimator.estimate(samples: backlitScene)
        #expect(backlit.adjustments.exposure <= 0.3 && backlit.adjustments.shadows >= 0.2 && backlit.adjustments.highlights <= -0.2)
        #expect(backlit.note(for: .exposure)?.reason.contains("limited") == true)

        // A warm cast is cooled, and the picture's own gains then bring red and blue closer together.
        let warm = StyleAutoEstimator.estimate(samples: warmScene)
        #expect(warm.adjustments.warmth <= -0.3 && abs(warm.adjustments.tint) <= 0.1)
        #expect(warm.note(for: .warmth)?.reason.contains("warm") == true)
        let gains = warm.adjustments.whiteBalanceGains
        #expect(abs(1.25 * gains.x / (0.75 * gains.z) - 1) < 1.25 / 0.75 - 1)
        let warmLevels = StyleAutoEstimator.estimate(samples: warmScene, method: .levels)
        #expect(warmLevels.adjustments.warmth <= -0.3)

        // Applying it leaves the controls it doesn't estimate; Levels has no Brilliance.
        var current = PictureAdjustments()
        current.sharpness = 0.4
        current.saturation = 0.2
        current.definition = 0.3
        current.brilliance = 0.2
        current.warmth = 0.3
        let applied = warmLevels.applying(to: current)
        #expect(applied.sharpness == 0.4 && applied.saturation == 0.2 && applied.definition == 0.3 && applied.brilliance == 0.2)
        #expect(applied.warmth == warmLevels.adjustments.warmth)
        let exposureOnly = warmLevels.applying(to: current, controls: [.exposure])
        #expect(exposureOnly.warmth == 0.3 && exposureOnly.exposure == warmLevels.adjustments.exposure)

        // Measured on a picture and rendered back into it, the correction brightens the picture.
        let engine = GradeEngine()
        let image = frame(underexposedScene)
        let measured = engine.estimateStyleControls(in: image)
        #expect(measured.adjustments.exposure >= 1)
        func median(_ image: CIImage) -> Float {
            let luma = engine.styleControlSamples(image).map { ColourReference.luma($0) }.sorted()
            return luma[luma.count / 2]
        }
        #expect(median(engine.adjustPicture(image, with: measured.adjustments)) > median(image) * 1.8)
    }
}
