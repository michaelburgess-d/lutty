import AVFoundation
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

// MARK: - Slider scale

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleControlScaleTests {
}

// MARK: - Style stack

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleStackEditingTests {
    private let warm = StyleLayerDecision(name: "Warm", styleKey: "warm", strength: 0.6)
    private let cool = StyleLayerDecision(name: "Cool", styleKey: "cool", strength: 0.4, enabled: false)
    private let painted = StyleLayerDecision(name: "Mono Brush", styleKey: "mono", mask: .brush,
                                             strokes: [StyleBrushStroke(points: [.init(x: 0.5, y: 0.5)], radius: 0.1)])

    @Test func brushingInAStyleKeepsTheLayersBelow() {
        var stack = [warm, cool]
        let id = StyleStackEditing.brushIn(key: "mono", name: "Mono", to: &stack)
        #expect(Array(stack.prefix(2)) == [warm, cool])
        #expect(stack.last?.id == id && stack.last?.mask == .brush && stack.last?.strokes.isEmpty == true)
        #expect(stack.last?.name == "Mono Brush")
        let inverse = StyleStackEditing.brushIn(key: "warm", name: "Warm", inverse: true, to: &stack)
        #expect(stack.count == 4 && stack.last?.id == inverse && stack.last?.mask == .inverseBrush)
        #expect(stack.first == warm)
    }

    @Test func changingABrushLayersStyleKeepsItsMaskAndTheRestOfTheStack() {
        var stack = [warm, cool, painted]
        #expect(StyleStackEditing.assign(key: "vivid", name: "Vivid", toLayer: painted.id, in: &stack))
        #expect(Array(stack.prefix(2)) == [warm, cool])
        #expect(stack[2].styleKey == "vivid" && stack[2].strokes == painted.strokes && stack[2].name == "Vivid Brush")
        var named = [StyleLayerDecision(name: "Sky", styleKey: "cool", mask: .brush)]
        StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: named[0].id, in: &named)
        #expect(named[0].name == "Sky")
        #expect(!StyleStackEditing.assign(key: "warm", name: "Warm", toLayer: UUID(), in: &named))
    }
}

// MARK: - Auto estimator

private func ramp(_ count: Int, from low: Float, to high: Float, tint: SIMD3<Float> = .one) -> [SIMD3<Float>] {
    (0..<count).map { index in tint * (low * pow(high / low, Float(index) / Float(count - 1))) }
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
    @Test func aWellExposedNeutralSceneNeedsLittle() {
        let estimate = StyleAutoEstimator.estimate(samples: neutralScene)
        #expect(estimate.method == .balanced)
        #expect(abs(estimate.adjustments.exposure) <= 0.25)
        #expect(estimate.adjustments.warmth == 0 && estimate.adjustments.tint == 0)
        #expect(estimate.notes.count == StyleAutoControl.allCases.count)
    }

    @Test func anUnderexposedSceneIsBrightened() {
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
    }

    @Test func aBacklitSceneLiftsShadowsInsteadOfClippingTheSky() {
        let estimate = StyleAutoEstimator.estimate(samples: backlitScene)
        #expect(estimate.adjustments.exposure <= 0.3)
        #expect(estimate.adjustments.shadows >= 0.2)
        #expect(estimate.adjustments.highlights <= -0.2)
        #expect(estimate.note(for: .exposure)?.reason.contains("limited") == true)
    }

    @Test func aWarmCastIsCooledByBothMethods() {
        let balanced = StyleAutoEstimator.estimate(samples: warmScene)
        #expect(balanced.adjustments.warmth <= -0.3)
        #expect(abs(balanced.adjustments.tint) <= 0.1)
        #expect(balanced.note(for: .warmth)?.reason.contains("warm") == true)
        let levels = StyleAutoEstimator.estimate(samples: warmScene, method: .levels)
        #expect(levels.adjustments.warmth <= -0.3)
        // The kernel's own gains then pull the cast back toward neutral.
        var picture = PictureAdjustments()
        picture.warmth = balanced.adjustments.warmth
        let gains = picture.whiteBalanceGains
        #expect(abs(1.25 * gains.x / (0.75 * gains.z) - 1) < abs(1.25 / 0.75 - 1))
    }

    @Test func applyingKeepsControlsAutoDoesNotSet() {
        var current = PictureAdjustments()
        current.sharpness = 0.4
        current.saturation = 0.2
        current.definition = 0.3
        current.brilliance = 0.2
        current.warmth = 0.3
        let levels = StyleAutoEstimator.estimate(samples: warmScene, method: .levels)
        let all = levels.applying(to: current)
        #expect(all.sharpness == 0.4 && all.saturation == 0.2 && all.definition == 0.3)
        // Levels does not estimate Brilliance, so the user's value stays.
        #expect(all.brilliance == 0.2)
        #expect(all.warmth == levels.adjustments.warmth)
        let exposureOnly = levels.applying(to: current, controls: [.exposure])
        #expect(exposureOnly.warmth == 0.3 && exposureOnly.exposure == levels.adjustments.exposure)
    }

    @Test func aBlackFrameChangesNothing() {
        let estimate = StyleAutoEstimator.estimate(samples: Array(repeating: .zero, count: 64))
        #expect(estimate.adjustments == PictureAdjustments() && estimate.notes.isEmpty)
        #expect(StyleAutoEstimator.estimate(samples: []).adjustments == PictureAdjustments())
    }
}

// MARK: - Pixels, history and Automation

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

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleControlsPipelineTests {
    @Test func autoOnPixelsBrightensAnUnderexposedFrameThroughThePictureKernel() {
        let engine = GradeEngine()
        let image = frame(underexposedScene)
        let estimate = engine.estimateStyleControls(in: image)
        #expect(estimate.adjustments.exposure >= 1)
        func median(_ image: CIImage) -> Float {
            let luma = engine.styleControlSamples(image).map { dot($0, SIMD3(0.2126, 0.7152, 0.0722)) }.sorted()
            return luma[luma.count / 2]
        }
        let corrected = engine.adjustPicture(image, with: estimate.adjustments)
        #expect(median(corrected) > median(image) * 1.8)
    }
}
