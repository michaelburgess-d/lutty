import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func skinProtectionKeyIncludesDarkSkinAndExcludesFoliage() {
    let engine = GradeEngine()
    let rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var unprotected = CreativePreset(detail: "")
    unprotected.shadows = SIMD3(0, 0, 0.12)
    unprotected.highlights = unprotected.shadows
    var protected = unprotected
    protected.protectSkin = 1

    // Measure the fraction of a blue tint withheld by the production kernel.
    func skinKey(_ rgb: SIMD3<Double>) -> Float {
        let input = flatPicture(rgb, in: rect)
        let originalBlue = engine.readPixels(input, in: rect)[0].z
        let tintedBlue = engine.readPixels(unprotected.apply(to: input, strength: 1), in: rect)[0].z
        let protectedBlue = engine.readPixels(protected.apply(to: input, strength: 1), in: rect)[0].z
        let tint = tintedBlue - originalBlue
        #expect(tint > 0.02)
        return (tintedBlue - protectedBlue) / tint
    }

    #expect(skinKey(SIMD3(0.80, 0.62, 0.52)) > 0.97) // Light skin
    #expect(skinKey(SIMD3(0.62, 0.44, 0.35)) > 0.97) // Medium skin
    #expect(skinKey(SIMD3(0.36, 0.24, 0.19)) > 0.97) // Deep skin
    #expect(skinKey(SIMD3(0.22, 0.15, 0.12)) > 0.97) // Deep skin in shade
    let pinkHighlight = SIMD3(0.92, 0.80, 0.78)
    let pinkKey = skinKey(pinkHighlight)
    #expect((0.65...0.77).contains(pinkKey))

    #expect(abs(skinKey(SIMD3(0.40, 0.60, 0.20))) < 0.02) // Grass
    #expect(abs(skinKey(SIMD3(0.55, 0.85, 0.25))) < 0.02) // Lime green
    #expect(abs(skinKey(SIMD3(0.90, 0.85, 0.20))) < 0.02) // Yellow
    #expect(abs(skinKey(SIMD3(0.85, 0.15, 0.15))) < 0.02) // Pure red
    #expect(abs(skinKey(SIMD3(0.70, 0.60, 0.45))) < 0.02) // Sand / wood
    #expect(abs(skinKey(SIMD3(0.85, 0.80, 0.72))) < 0.02) // Warm white wall
    #expect(abs(skinKey(SIMD3(0.95, 0.60, 0.30))) < 0.02) // Orange sunset
    #expect(abs(skinKey(SIMD3(repeating: 0.50))) < 0.02) // Neutral

    // Check exposure invariance on the soft edge of the key, where it cannot
    // pass just because two different weights both reach full protection.
    func underexpose(_ code: Double) -> Double {
        let linear = pow((code + 0.099) / 1.099, 1 / 0.45) / 16
        return linear < 0.018 ? 4.5 * linear : 1.099 * pow(linear, 0.45) - 0.099
    }
    let darker = SIMD3(underexpose(pinkHighlight.x), underexpose(pinkHighlight.y), underexpose(pinkHighlight.z))
    #expect(abs(pinkKey - skinKey(darker)) < 0.02)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func vignetteIsCenteredAndSizedOnCropRectWhileBrushMaskStaysUncropped() {
    let engine = GradeEngine()
    let source = CIImage(color: CIColor(red: 0.72, green: 0.72, blue: 0.72, colorSpace: GradeEngine.rec709)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))

    // Asymmetric crop: top-right quadrant (x: 200..400, y: 150..300 -> 200x150 output).
    var grade = Grade()
    grade.cropRectangle = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    grade.picture.vignette = 1.0

    let rendered = engine.render(source, with: grade)
    #expect(rendered.extent.size == CGSize(width: 200, height: 150))

    func lumaAt(_ x: CGFloat, _ y: CGFloat) -> Float {
        engine.readPixels(rendered, in: CGRect(x: x, y: y, width: 1, height: 1))[0].x
    }
    let center = lumaAt(100, 75)
    let bl = lumaAt(4, 4)
    let br = lumaAt(195, 4)
    let tl = lumaAt(4, 145)
    let tr = lumaAt(195, 145)

    // Center must be brightest and all four corners must be darkened symmetrically.
    #expect(center > bl + 0.08)
    #expect(center > br + 0.08)
    #expect(center > tl + 0.08)
    #expect(center > tr + 0.08)
    let corners = [bl, br, tl, tr]
    let spread = (corners.max() ?? 0) - (corners.min() ?? 0)
    #expect(spread < 0.02, "Vignette corners on an asymmetric crop must be symmetric, spread=\(spread)")

    // The same field on a source already at the crop size should have the
    // same rolloff. Probe the transition where an oversized radius is visible.
    let cropSizedSource = source.cropped(to: CGRect(origin: .zero, size: rendered.extent.size))
    var uncroppedGrade = grade
    uncroppedGrade.cropRectangle = nil
    let uncropped = engine.render(cropSizedSource, with: uncroppedGrade)
    let rolloff = CGRect(x: 100, y: 75, width: 100, height: 1)
    #expect(engine.readPixels(rendered, in: rolloff) ==
            engine.readPixels(uncropped, in: rolloff))

    // Verify brush masks remain normalized to the uncropped frame (0.75, 0.75 maps to crop center 100, 75).
    let redSource = CIImage(color: CIColor(red: 0.85, green: 0.2, blue: 0.15, colorSpace: GradeEngine.rec709)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
    var brushGrade = Grade()
    brushGrade.cropRectangle = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
    brushGrade.styleLayers = [
        StyleLayerDecision(
            styleKey: "mono",
            mask: .brush,
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.75, y: 0.75)], radius: 0.08, hardness: 1.0)]
        )
    ]
    let brushed = engine.render(redSource, with: brushGrade)
    let cropCenter = engine.readPixels(brushed, in: CGRect(x: 100, y: 75, width: 1, height: 1))[0]
    let cropCorner = engine.readPixels(brushed, in: CGRect(x: 10, y: 10, width: 1, height: 1))[0]
    // Center of crop received the mono brush (R ≈ G ≈ B), corner stayed red (R >> B).
    #expect(abs(cropCenter.x - cropCenter.z) < 0.02)
    #expect(cropCorner.x - cropCorner.z > 0.50)
}
