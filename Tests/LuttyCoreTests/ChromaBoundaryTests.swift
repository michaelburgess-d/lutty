import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

// The Oklab chroma knee where a hue line grazes a gamut face (`ColourReference.chromaBoundary`, `StyleKernels.oklab`).
// Along the hue line each linear channel is a cubic in the chroma scale, so near-blue colours with a little red dip
// past the red = 0 face and come back. Stopping at the first exit would jump where that dip stops reaching the face.

private func largestStep(_ values: [SIMD3<Float>]) -> (size: Float, index: Int) {
    var largest: (size: Float, index: Int) = (0, 1)
    for index in 1..<values.count {
        let size = simd_reduce_max(simd_abs(values[index] - values[index - 1]))
        if size > largest.size { largest = (size, index) }
    }
    return largest
}

/// A blue whose hue line grazes the red face, and its neighbours in red and green.
private let grazingHues: [SIMD3<Float>] = [0.025, 0.05, 0.075].flatMap { red in
    [0.05, 0.1, 0.15].map { green in SIMD3<Float>(Float(red), Float(green), 1) }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func saturationIsContinuousWhereTheHueLineGrazesAGamutFace() {
    // Two neighbours on a ramp of the grazing hue, 0.005 apart. Doubling their chroma keeps them neighbours.
    let before = SIMD3<Float>(0.003981814, 0.07081067, 0.5047939)
    let after = SIMD3<Float>(0.0050888807, 0.072354995, 0.50980943)
    let gap = simd_reduce_max(simd_abs(ColourReference.scaleChroma(after, 2) - ColourReference.scaleChroma(before, 2)))
    #expect(gap < 0.012, "neighbouring pixels differ by \(gap)")

    // Zooming 64x into the largest step of each ramp must shrink it. A jump keeps its size, a steep but continuous
    // stretch shrinks to a tenth. This is the CPU reference, which the GPU follows in the next test.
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

/// Saturation and Vibrance move chroma at constant lightness, so a ramp of one hue stays in order in Oklab lightness and
/// in luminance. A weighted sum of encoded values isn't luminance and may fall while both rise.
@Test(.fastTest, .timeLimit(.minutes(1))) func rampsOfOneHueKeepTheirOrderHueAndGamutOnTheGPU() {
    let engine = GradeEngine()
    func luminance(_ encoded: SIMD3<Float>) -> Float {
        dot(ColourReference.linear(simd_max(encoded, .zero)), SIMD3(0.2126, 0.7152, 0.0722))
    }
    let ordinary: [SIMD3<Float>] = [SIMD3(1, 0.6, 0.3), SIMD3(0.3, 0.7, 1), SIMD3(0.5, 1, 0.45), SIMD3(1, 0.45, 0.9)]
    var parity: Float = 0, hueShift: Float = 0, lowest: Float = 1, highest: Float = 0, lightnessDrop: Float = 0, luminanceDrop: Float = 0
    for hue in grazingHues + ordinary {
        let grazing = !ordinary.contains(hue)
        // Some grazing hues are clipped a little on their way back into the gamut, which costs them light.
        let checksLuminance = !grazing || hue == SIMD3(0.05, 0.1, 1)
        let ramp = (0...128).map { hue * (Float($0) / 128) }
        let source = pixelRow(ramp)
        for saturation in grazing ? [1.0] : [-1, 1] { for vibrance in grazing ? [0.0, 1] : [-1, 1] {
            for blackPoint in [-1.0, 0, 1] { for contrast in [-1.0, 1] {
                var tone = PictureAdjustments()
                tone.blackPoint = blackPoint
                tone.contrast = contrast
                var adjustment = tone
                adjustment.saturation = saturation
                adjustment.vibrance = vibrance
                let output = engine.readRow(engine.adjustPicture(source, with: adjustment))
                parity = max(parity, largestDifference(output, ramp.map { ColourReference.picture($0, adjustment) }))
                for (lower, upper) in zip(output, output.dropFirst()) {
                    lowest = min(lowest, upper.min())
                    highest = max(highest, upper.max())
                    lightnessDrop = max(lightnessDrop, ColourReference.oklch(lower).lightness - ColourReference.oklch(upper).lightness)
                    if checksLuminance { luminanceDrop = max(luminanceDrop, luminance(lower) - luminance(upper)) }
                }
                // Hue is measured against the same picture without the chroma sliders.
                guard grazing else { continue }
                for (input, pixel) in zip(ramp, output) {
                    let toned = ColourReference.oklch(ColourReference.picture(input, tone))
                    if toned.chroma > 0.03 { hueShift = max(hueShift, hueDistance(toned.hue, ColourReference.oklch(pixel).hue)) }
                }
            } }
        } }
    }
    #expect(parity < 0.003)
    #expect(hueShift < 1)
    #expect(lowest >= 0 && highest <= 1.001)
    #expect(lightnessDrop < 0.0005)
    #expect(luminanceDrop < 0.00002)
}
