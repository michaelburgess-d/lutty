import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

// Colour at the edges of the pipeline: wide-gamut input through near-neutral controls, frames of mixed dynamic range in
// one track, and text over a translucent picture.

private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float) -> Bool {
    simd_reduce_max(simd_abs(a - b)) <= tolerance
}

// MARK: - Wide-gamut colour through near-neutral picture controls

@Test(.fastTest, .timeLimit(.minutes(1))) func nearNeutralPictureControlsKeepWideGamutColourInP3Delivery() {
    let engine = GradeEngine()
    let red = p3RedPicture()
    let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    func delivered(_ picture: PictureAdjustments, _ source: CIImage = red) -> SIMD3<Float> {
        var grade = Grade()
        grade.autoMode = .off
        grade.picture = picture
        let still = StillGamutMapping.apply(engine.render(source, with: grade), to: .displayP3)
        return engine.readPixel(still, colorSpace: linearP3)
    }
    let neutral = delivered(PictureAdjustments())
    #expect(close(neutral, SIMD3(1, 0, 0), 0.01), "neutral \(neutral)")
    // Rec.709 red, which a floor on the negative channels would leave, is far from P3 red in P3 delivery.
    let working = engine.readPixel(red)
    #expect(working.y < -0.01 && working.z < -0.005, "working \(working)")
    let controls: [WritableKeyPath<PictureAdjustments, Double>] = [\.contrast, \.blackPoint, \.highlights, \.exposure]
    for amount in [0.001, -0.001] {
        for control in controls {
            var picture = PictureAdjustments()
            picture[keyPath: control] = amount
            let value = delivered(picture)
            #expect(close(value, neutral, 0.01), "\(control) \(amount): \(value) neutral \(neutral)")
        }
        // The CPU mirror keeps the same colour.
        var picture = PictureAdjustments()
        picture.contrast = amount
        #expect(close(ColourReference.picture(working, picture), working, 0.002))
    }
    // In-gamut gray still follows the control.
    let gray = flatPicture(SIMD3(repeating: 0.3), in: CGRect(x: 0, y: 0, width: 4, height: 4))
    var stronger = PictureAdjustments()
    stronger.contrast = 0.5
    let grayNeutral = delivered(PictureAdjustments(), gray), grayContrast = delivered(stronger, gray)
    #expect(grayContrast.x < grayNeutral.x - 0.005, "gray \(grayNeutral) contrast \(grayContrast)")
    // Black Point stays continuous across black for a negative channel, at either sign.
    for amount: Float in [-1, -0.25, 0.25, 1] {
        let below = ColourReference.blackPointToe(-0.0001, amount: amount)
        let at = ColourReference.blackPointToe(0, amount: amount)
        #expect(abs(below - at) < 0.0005, "\(amount): \(below) vs \(at)")
        #expect(ColourReference.blackPointToe(-0.05, amount: amount) <= at)
    }
}

// MARK: - Per-frame HDR output decision

@Test(.fastTest, .timeLimit(.minutes(1))) func hlgOutputRestoresHighlightsOnlyForFramesThatReceivedTheHDRShoulder() throws {
    let engine = GradeEngine()
    // Two frames of one track described as both SDR and HLG.
    let sdr = try taggedFrame(SIMD3(repeating: 255), transfer: kCVImageBufferTransferFunction_ITU_R_709_2,
                               primaries: kCVImageBufferColorPrimaries_ITU_R_709_2)
    let hlg = try taggedFrame(SIMD3(repeating: 255), transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG,
                               primaries: kCVImageBufferColorPrimaries_ITU_R_2020)
    func signal(_ pixels: CVPixelBuffer, input: InputProfile, expands: Bool? = nil) -> Float {
        let working = engine.videoFrame(pixels, orientation: .identity, input: input)
        let decision = expands ?? GradeEngine.receivesHDRInputTransform(pixels, input: input)
        return engine.readPixel(HDRTransform.hlgSignal(working, sourceIsHDR: decision)).x
    }
    #expect(!GradeEngine.receivesHDRInputTransform(sdr, input: .display))
    #expect(GradeEngine.receivesHDRInputTransform(hlg, input: .display))
    // SDR white stays at reference white (75% HLG); HLG peak returns to the nominal peak.
    let sdrWhite = signal(sdr, input: .display), hlgPeak = signal(hlg, input: .display)
    #expect(abs(sdrWhite - 0.75) < 0.01, "SDR white \(sdrWhite)")
    #expect(abs(hlgPeak - 1) < 0.02, "HLG peak \(hlgPeak)")
    #expect(GradeEngine.receivesHDRInputTransform(sdr, input: .hlg))
    let forcedPeak = signal(sdr, input: .hlg)
    #expect(abs(forcedPeak - hlgPeak) < 0.02, "Forced HLG peak \(forcedPeak)")
    #expect(abs(signal(sdr, input: .hlg, expands: false) - 0.75) < 0.01)
    // The track-wide decision expanded the SDR frame to the 1000 cd/m² peak.
    #expect(signal(sdr, input: .display, expands: true) > 0.95)
    // A log reading of an HDR-tagged buffer bypasses the HDR input transform, so its white is not expanded either.
    #expect(!GradeEngine.receivesHDRInputTransform(hlg, input: .slog3Cine))
    let logWhite = signal(hlg, input: .slog3Cine)
    #expect(abs(logWhite - 0.75) < 0.01, "log display white \(logWhite)")
    #expect(signal(hlg, input: .slog3Cine, expands: true) > 0.95)
}

// MARK: - Text over a translucent picture while the crop is edited

@Test(.fastTest, .timeLimit(.minutes(1))) func textInTheDeliveredFrameCompositesATranslucentPictureOnce() {
    let engine = GradeEngine()
    let frame = CGRect(x: 0, y: 0, width: 64, height: 36)
    let source = flatPicture(SIMD3(repeating: 0.4), alpha: 0.5, in: frame)
    var grade = Grade()
    grade.autoMode = .off
    grade.cropRectangle = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
    let baseline = engine.readPixels(engine.render(source, with: grade, showFullCanvas: true), in: frame)
    var text = TextOverlay(kind: .text)
    text.content = "M"
    text.fontScale = 0.45
    grade.textOverlays = [text]
    let output = engine.readPixels(engine.render(source, with: grade, showFullCanvas: true), in: frame)
    #expect(output.count == baseline.count)
    // The picture stays translucent, so a second composite would show.
    #expect(abs(baseline[0].w - 0.5) < 0.02, "baseline alpha \(baseline[0].w)")
    let crop = grade.cropBounds(in: frame)
    let inner = crop.insetBy(dx: 1, dy: 1), outer = crop.insetBy(dx: -1, dy: -1)
    var untouchedInside = 0, inside = 0, glyph: (alpha: Float, x: Int)? = nil
    for y in 0..<36 {
        for x in 0..<64 {
            // Bitmap rows start at the top.
            let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(35 - y) + 0.5)
            let index = y * 64 + x
            let same = simd_reduce_max(simd_abs(output[index] - baseline[index])) < 0.002
            if inner.contains(point) {
                inside += 1
                if same { untouchedInside += 1 }
                if output[index].w > glyph?.alpha ?? 0 { glyph = (output[index].w, x) }
            } else if !outer.contains(point) {
                #expect(same, "outside the frame at \(x),\(y): \(output[index]) vs \(baseline[index])")
            }
        }
    }
    // Most of the frame is away from the glyph and keeps the picture exactly, alpha and premultiplied colour.
    #expect(untouchedInside * 2 > inside, "\(untouchedInside) of \(inside) pixels in the frame are unchanged")
    // The glyph is near opaque and sits near the frame's centre.
    #expect((glyph?.alpha ?? 0) > 0.8, "glyph \(String(describing: glyph))")
    #expect(abs(CGFloat(glyph?.x ?? 0) + 0.5 - crop.midX) < crop.width / 4, "glyph \(String(describing: glyph))")
}
