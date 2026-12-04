import CoreGraphics
import CoreImage
import Foundation
import Testing
import simd
@testable import LuttyCore

// The Oklab chroma knee where a hue line grazes a gamut face (`ColourReference.chromaBoundary`, `StyleKernels.oklab`).
// Along the hue line each linear channel is a cubic in the chroma scale, so near-blue colours with a little red dip
// past the red = 0 face and come back. The old first-exit boundary jumped when that dip stopped reaching the face.

private func chromaRow(_ encoded: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = encoded.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: values.count * 4,
                   size: CGSize(width: encoded.count, height: 1), format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func chromaValues(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16,
                           bounds: CGRect(x: image.extent.minX, y: image.extent.minY, width: CGFloat(count), height: 1),
                           format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func linearLuminance(_ encoded: SIMD3<Float>) -> Float {
    dot(ColourReference.linear(simd_max(encoded, .zero)), SIMD3(0.2126, 0.7152, 0.0722))
}

private func hueDistance(_ a: Float, _ b: Float) -> Float {
    let difference = abs(a - b).truncatingRemainder(dividingBy: 360)
    return min(difference, 360 - difference)
}

private func largestStep(_ values: [SIMD3<Float>]) -> (size: Float, index: Int) {
    var largest: (size: Float, index: Int) = (0, 1)
    for index in 1..<values.count {
        let size = simd_reduce_max(simd_abs(values[index] - values[index - 1]))
        if size > largest.size { largest = (size, index) }
    }
    return largest
}

/// The reported grazing hue (0.05, 0.1, 1) and its neighbours in red and green.
private let grazingHues: [SIMD3<Float>] = [0.025, 0.05, 0.075].flatMap { red in
    [0.05, 0.1, 0.15].map { green in SIMD3<Float>(Float(red), Float(green), 1) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func saturationIsContinuousWhereTheHueLineGrazesAGamutFace() {
    // The reported pixels: steps 73 and 74 of 128 on the grazing hue after Black Point +1 and Contrast -1. With
    // Saturation +1 the old boundary jumped from 1.145 to 1.283, so encoded G fell 0.042 -> 0.016 and B rose
    // 0.551 -> 0.596 between them. They now differ by about 0.006.
    let before = SIMD3<Float>(0.003981814, 0.07081067, 0.5047939)
    let after = SIMD3<Float>(0.0050888807, 0.072354995, 0.50980943)
    let gap = simd_reduce_max(simd_abs(ColourReference.scaleChroma(after, 2) - ColourReference.scaleChroma(before, 2)))
    #expect(gap < 0.012, "neighbouring pixels differ by \(gap)")

    // Continuity on the CPU reference, which the GPU follows below: zooming 64x into the largest step of each
    // 256-step ramp must shrink it. A jump keeps its size (the old boundary kept 0.21-0.83 of it); a steep but
    // continuous stretch shrinks to at most about 0.1.
    for hue in grazingHues {
        for blackPoint in [-1.0, 0, 1] { for contrast in [-1.0, 0, 1] { for vibrance in [0.0, 1] {
            var adjustment = PictureAdjustments()
            adjustment.saturation = 1
            adjustment.blackPoint = blackPoint
            adjustment.contrast = contrast
            adjustment.vibrance = vibrance
            let coarse = (0...256).map { ColourReference.picture(hue * (Float($0) / 256), adjustment) }
            let step = largestStep(coarse)
            guard step.size > 0.01 else { continue }
            let fine = (0...64).map {
                ColourReference.picture(hue * ((Float(step.index - 1) + Float($0) / 64) / 256), adjustment)
            }
            let ratio = largestStep(fine).size / step.size
            #expect(ratio < 0.25, "\(hue) black \(blackPoint) contrast \(contrast) vibrance \(vibrance): step \(step.size) at \(step.index) keeps \(ratio) of its size at 64x")
        } } }
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func grazingHueRampsKeepHueLightnessOrderAndGamutOnTheGPU() {
    let engine = GradeEngine()
    var worstParity: Float = 0, worstHue: Float = 0, worstReferenceHue: Float = 0
    for hue in grazingHues {
        let ramp = (0...128).map { hue * (Float($0) / 128) }
        let source = chromaRow(ramp)
        for blackPoint in [-1.0, 0, 1] { for contrast in [-1.0, 0, 1] { for vibrance in [0.0, 1] {
            var adjustment = PictureAdjustments()
            adjustment.saturation = 1
            adjustment.blackPoint = blackPoint
            adjustment.contrast = contrast
            adjustment.vibrance = vibrance
            var tone = adjustment
            tone.saturation = 0
            tone.vibrance = 0
            let out = chromaValues(engine.adjustPicture(source, with: adjustment), engine: engine)
            for (lower, upper) in zip(out, out.dropFirst()) {
                #expect(ColourReference.oklch(upper).lightness >= ColourReference.oklch(lower).lightness - 0.0005)
                #expect(upper.min() >= 0 && upper.max() <= 1.001)
            }
            for (input, output) in zip(ramp, out) {
                let reference = ColourReference.picture(input, adjustment)
                worstParity = max(worstParity, simd_reduce_max(simd_abs(output - reference)))
                // Chroma moves along the hue line; a faded dip clips by at most 5% of the room to the face.
                // The GPU output is measured itself, and the CPU reference separately.
                let toned = ColourReference.oklch(ColourReference.picture(input, tone))
                if toned.chroma > 0.03 {
                    worstHue = max(worstHue, hueDistance(toned.hue, ColourReference.oklch(output).hue))
                    worstReferenceHue = max(worstReferenceHue, hueDistance(toned.hue, ColourReference.oklch(reference).hue))
                }
            }
            // The reported ramp is ordered in linear light as well as in Oklab lightness (it dipped by 0.0006).
            if hue == SIMD3(0.05, 0.1, 1), blackPoint == 1, contrast == -1 {
                for (lower, upper) in zip(out, out.dropFirst()) {
                    #expect(linearLuminance(upper) >= linearLuminance(lower) - 0.00002)
                }
            }
        } } }
    }
    #expect(worstParity < 0.003, "GPU differs from the CPU reference by \(worstParity)")
    // The reference measured 0.76 degrees at most on these ramps.
    #expect(worstReferenceHue < 1, "reference hue moved by \(worstReferenceHue) degrees")
    #expect(worstHue < 1, "GPU hue moved by \(worstHue) degrees")
}

@Test(.fastTest, .timeLimit(.minutes(1))) func chromaBoundaryKeepsNeutralsAndOrdinaryColoursOnTheFirstExit() {
    // Neutrals have no chroma to scale.
    for value in stride(from: Float(0), through: 1, by: 1 / 32) {
        for scale: Float in [1.5, 2] {
            let output = ColourReference.scaleChroma(SIMD3(repeating: value), scale)
            #expect(output.max() - output.min() < 0.00001 && abs(output.x - value) < 0.00001)
        }
    }
    // Away from a grazing face the boundary is the first exit, found to within the old bisection's precision: the
    // colour lands on the knee curve inside [0, 1] with its hue and lightness.
    for colour: SIMD3<Float> in [SIMD3(0.9, 0.25, 0.1), SIMD3(0.2, 0.3, 0.75), SIMD3(0.3, 0.7, 0.35), SIMD3(1, 0.45, 0.9)] {
        let before = ColourReference.oklch(colour)
        var previous = before.chroma
        for scale: Float in [1.25, 1.5, 2, 3] {
            let output = ColourReference.scaleChroma(colour, scale)
            let after = ColourReference.oklch(output)
            #expect(output.min() >= 0 && output.max() <= 1)
            #expect(after.chroma >= previous - 0.0005)
            #expect(hueDistance(before.hue, after.hue) < 0.2 && abs(after.lightness - before.lightness) < 0.001)
            previous = after.chroma
        }
    }
    // Skin keeps its vibrance protection: 40% of the boost of a muted colour of the same saturation.
    for skin: SIMD3<Float> in [SIMD3(0.78, 0.57, 0.46), SIMD3(0.62, 0.44, 0.35), SIMD3(0.22, 0.15, 0.12)] {
        let gain = ColourReference.oklch(ColourReference.vibrance(skin, 1)).chroma / ColourReference.oklch(skin).chroma
        #expect(gain > 1.15 && gain < 1.3)
    }
}
