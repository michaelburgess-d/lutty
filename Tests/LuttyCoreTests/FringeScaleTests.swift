import CoreImage
import Foundation
import Testing
@testable import LuttyCore

// Fringing removal judges a fringe at a blur scale measured in source pixels, so a picture graded at a reduced
// size (a preview, a card) removes the same share of the fringe as the export graded at full size and shrunk.

@Test(.fastTest, .timeLimit(.minutes(1))) func fringeScaleIsJudgedInSourcePixels() {
    // Full resolution is unchanged: max(1.5, 0.06% of the diagonal).
    for diagonal: CGFloat in [100, 1000, 2500, 2884, 4000, 5769, 8423] {
        #expect(PictureFraming.fringeScale(diagonal: diagonal, sourceScale: 1) == max(1.5, diagonal * 0.0006))
    }
    // A quarter-size copy of a 4800 x 3200 picture blurs by a quarter of the source's 3.46 px, not by the 1.5 px floor.
    let diagonal = hypot(CGFloat(4800), CGFloat(3200))
    #expect(abs(PictureFraming.fringeScale(diagonal: diagonal / 4, sourceScale: 0.25) - diagonal * 0.0006 / 4) < 1e-9)
    // The 1.5 px floor applies in source pixels; half a pixel is the least the kernel's slope can use.
    #expect(abs(PictureFraming.fringeScale(diagonal: 1000, sourceScale: 0.5) - 0.75) < 1e-9)
    #expect(PictureFraming.fringeScale(diagonal: 312, sourceScale: 260.0 / 4800) == 0.5)
    // Nonsense scales fall back to full resolution.
    for scale: CGFloat in [0, -1, .nan, .infinity, 3] {
        #expect(PictureFraming.fringeScale(diagonal: 1200, sourceScale: scale) == 1.5)
    }
}

/// A softened grey checkerboard with lateral chromatic aberration: red magnified by 1 + `ca` and blue shrunk by
/// the same about the centre. Procedural, so only the regions a test reads are rendered.
private func aberratedChecker(width: Int, height: Int, cell: CGFloat, ca: CGFloat) -> CIImage? {
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    let channelMerge = CIColorKernel(source:
        "kernel vec4 merge(__sample r, __sample g, __sample b) { return vec4(r.r, g.g, b.b, 1.0); }")
    guard let board = CIFilter(name: "CICheckerboardGenerator", parameters: [
        "inputCenter": CIVector(x: 0, y: 0), "inputColor0": CIColor(red: 0.85, green: 0.85, blue: 0.85),
        "inputColor1": CIColor(red: 0.12, green: 0.12, blue: 0.12), "inputWidth": cell, "inputSharpness": 1,
    ])?.outputImage?.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: cell / 80]) else { return nil }
    func magnified(_ m: CGFloat) -> CIImage {
        board.transformed(by: CGAffineTransform(translationX: -rect.midX, y: -rect.midY).scaledBy(x: m, y: m)
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY)))
    }
    return channelMerge?.apply(extent: rect, arguments: [magnified(1 + ca), board, magnified(1 - ca)])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func fringingRemovalOnSmallPreviewsMatchesTheShrunkExport() throws {
    // Pictures whose reduced diagonal is under 2500 px, where a 1.5 preview-pixel floor over-corrected. Measured
    // with a standalone copy of the kernel (fringe/floor.jsonl, fringe/source-scaled.jsonl): the gap in residual
    // fringe colour between preview and export was 0.372, 0.263 and 0.119 and is 0.030, 0.093 and 0.032.
    let engine = GradeEngine()
    var grade = Grade()
    grade.geometry.removeFringing = true
    func luma(_ v: [Float], _ i: Int) -> Float { 0.2126 * v[i] + 0.7152 * v[i + 1] + 0.0722 * v[i + 2] }
    func colour(_ v: [Float]) -> Double {
        var total = 0.0
        for i in stride(from: 0, to: v.count, by: 4) {
            let l = luma(v, i)
            total += Double(abs(v[i] - l) + abs(v[i + 1] - l) + abs(v[i + 2] - l))
        }
        return total
    }
    func values(_ image: CIImage, in rect: CGRect) -> [Float] {
        var result = [Float](repeating: 0, count: Int(rect.width) * Int(rect.height) * 4)
        engine.context.render(image, toBitmap: &result, rowBytes: Int(rect.width) * 16, bounds: rect,
                              format: .RGBAf, colorSpace: GradeEngine.rec709)
        return result
    }
    let cases: [(width: Int, height: Int, cell: CGFloat, factor: CGFloat, gap: Double)] = [
        (4800, 3200, 120, 0.25, 0.08), (4800, 3200, 120, 1.0 / 3, 0.16), (3840, 2160, 96, 0.5, 0.08),
    ]
    for item in cases {
        let full = try #require(aberratedChecker(width: item.width, height: item.height, cell: item.cell, ca: 0.0015))
        let reduced = PreviewMedia.downscale(full, scaleX: item.factor, scaleY: item.factor)
        let export = PreviewMedia.downscale(engine.render(full, with: grade), scaleX: item.factor, scaleY: item.factor)
        let preview = engine.render(reduced, with: grade, sourceScale: item.factor)
        let unscaled = engine.render(reduced, with: grade)
        let size = reduced.extent.size
        let window = CGRect(x: (size.width * 0.78).rounded(), y: (size.height * 0.74).rounded(),
                            width: (size.width * 0.18).rounded(), height: (size.height * 0.2).rounded())
        let fringe = colour(values(reduced, in: window))
        #expect(fringe > 1000, "the fixture has no fringes to remove (\(fringe))")
        let p = values(preview, in: window), e = values(export, in: window)
        let previewResidual = colour(p) / fringe, exportResidual = colour(e) / fringe
        let unscaledResidual = colour(values(unscaled, in: window)) / fringe
        let label = "\(item.width)x\(item.height) at \(item.factor)"
        #expect(abs(previewResidual - exportResidual) < item.gap,
                "\(label): preview \(previewResidual), export \(exportResidual)")
        // Judged in preview pixels, the same preview over-corrects.
        #expect(abs(unscaledResidual - exportResidual) > abs(previewResidual - exportResidual) + 0.05,
                "\(label): unscaled \(unscaledResidual), scaled \(previewResidual), export \(exportResidual)")
        var worstLuma: Float = 0
        for i in stride(from: 0, to: p.count, by: 4) { worstLuma = max(worstLuma, abs(luma(p, i) - luma(e, i))) }
        #expect(worstLuma < 0.004, "\(label): luma difference \(worstLuma)")
        print("fringing scale \(label): residual preview \(previewResidual) unscaled \(unscaledResidual) export \(exportResidual) luma \(worstLuma)")
    }
}
