import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

// MARK: - Grain (#1)

@Test(.fastTest, .timeLimit(.minutes(1))) func grainAnimatesPerFrameAndIsDeterministicForSameTime() {
    let previewEngine = GradeEngine()
    let exportEngine = GradeEngine()
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
    let source = patch(SIMD3(repeating: 0.45), in: bounds)
    var grade = Grade()
    grade.styleLayers = [.init(styleKey: "natural", texture: StyleTexture(grain: 0.85))]
    let plan = ProductionExport.Plan(
        width: 64, height: 64, crop: bounds, normalizedCrop: CropGeometry.full, codec: "h264", container: "mp4",
        backend: "avfoundation", preservesAlpha: false, jpegBackground: nil, framesPerSecond: 24, frameRate: nil,
        regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
        jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
    )

    let pts = 1.0 / 24.0
    let preview = ProductionExport.renderPreview(source, plan: plan, grade: grade, engine: previewEngine, time: pts)
    let export = ProductionExport.render(source, plan: plan, grade: grade, engine: exportEngine, opaque: true, time: pts)
    let next = ProductionExport.render(source, plan: plan, grade: grade, engine: exportEngine, opaque: true, time: 2 * pts)
    let previewPixels = renderRGBAf(preview, rect: bounds, using: previewEngine)
    #expect(previewPixels == renderRGBAf(export, rect: bounds, using: exportEngine))
    let nextPixels = renderRGBAf(next, rect: bounds, using: exportEngine)
    let changed = zip(previewPixels, nextPixels).filter { abs($0.0.x - $0.1.x) > 0.005 }.count
    #expect(changed > previewPixels.count / 2)

    let stillA = renderRGBAf(previewEngine.render(source, with: grade), rect: bounds, using: previewEngine)
    let stillB = renderRGBAf(exportEngine.render(source, with: grade), rect: bounds, using: exportEngine)
    #expect(stillA == stillB)
}

// MARK: - Skin-Protection Key (#9)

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
        let input = patch(rgb, in: rect)
        let originalBlue = renderRGBAf(input, rect: rect, using: engine)[0].z
        let tintedBlue = renderRGBAf(unprotected.apply(to: input, strength: 1), rect: rect, using: engine)[0].z
        let protectedBlue = renderRGBAf(protected.apply(to: input, strength: 1), rect: rect, using: engine)[0].z
        let tint = tintedBlue - originalBlue
        #expect(tint > 0.02)
        return (tintedBlue - protectedBlue) / tint
    }

    // The report's colors are encoded Rec.709.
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

// MARK: - Pre-Crop Vignette (#12)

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
        renderRGBAf(rendered, rect: CGRect(x: x, y: y, width: 1, height: 1), using: engine)[0].x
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
    #expect(renderRGBAf(rendered, rect: rolloff, using: engine) ==
            renderRGBAf(uncropped, rect: rolloff, using: engine))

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
    let cropCenter = renderRGBAf(brushed, rect: CGRect(x: 100, y: 75, width: 1, height: 1), using: engine)[0]
    let cropCorner = renderRGBAf(brushed, rect: CGRect(x: 10, y: 10, width: 1, height: 1), using: engine)[0]
    // Center of crop received the mono brush (R ≈ G ≈ B), corner stayed red (R >> B).
    #expect(abs(cropCenter.x - cropCenter.z) < 0.02)
    #expect(cropCorner.x - cropCorner.z > 0.50)
}

// MARK: - Helpers

private func patch(_ rgb: SIMD3<Double>, in rect: CGRect) -> CIImage {
    let color = CIColor(red: rgb.x, green: rgb.y, blue: rgb.z, colorSpace: GradeEngine.rec709)!
    return CIImage(color: color).cropped(to: rect)
}

private func renderRGBAf(_ image: CIImage, rect: CGRect, using engine: GradeEngine) -> [SIMD4<Float>] {
    let width = max(1, Int(rect.width.rounded()))
    let height = max(1, Int(rect.height.rounded()))
    var output = [SIMD4<Float>](repeating: .zero, count: width * height)
    engine.context.render(
        image,
        toBitmap: &output,
        rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
        bounds: rect,
        format: .RGBAf,
        colorSpace: GradeEngine.rec709
    )
    return output
}
