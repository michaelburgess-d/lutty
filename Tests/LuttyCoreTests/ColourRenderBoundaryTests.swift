import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Testing
import simd
@testable import LuttyCore

// Render boundaries from the independent colour review (CD-01 and CD-03 to CD-08): empty inverse brushes and scene
// bloom, wide-gamut colour through near-neutral picture controls, the per-frame HDR output decision, text over a
// translucent crop, restored custom ratios, crops of one-pixel strips and translated viewport extents.
// CD-02 (RAW scene input) is covered by `linearRawLightRendersThroughTheSceneCurve` in ColourPipelineTests.
// Fixtures are generated: 64×36 frames, 4×4 patches and single rows.

private func rgba(_ image: CIImage, _ rect: CGRect, engine: GradeEngine,
                  colorSpace: CGColorSpace = GradeEngine.rec709) -> [SIMD4<Float>] {
    let width = Int(rect.width), height = Int(rect.height)
    var output = [SIMD4<Float>](repeating: .zero, count: width * height)
    engine.context.render(image, toBitmap: &output, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                          bounds: rect, format: .RGBAf, colorSpace: colorSpace)
    return output
}

private func pixel(_ image: CIImage, _ x: CGFloat, _ y: CGFloat, engine: GradeEngine,
                   colorSpace: CGColorSpace = GradeEngine.rec709) -> SIMD4<Float> {
    rgba(image, CGRect(x: x, y: y, width: 1, height: 1), engine: engine, colorSpace: colorSpace)[0]
}

private func rgb(_ value: SIMD4<Float>) -> SIMD3<Float> { SIMD3(value.x, value.y, value.z) }

private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float) -> Bool {
    simd_reduce_max(simd_abs(a - b)) <= tolerance
}

private func flat(_ value: SIMD4<Double>, _ rect: CGRect) -> CIImage {
    CIImage(color: CIColor(red: value.x, green: value.y, blue: value.z, alpha: value.w,
                           colorSpace: GradeEngine.rec709)!).cropped(to: rect)
}

// MARK: - CD-01 Empty inverse brush and scene bloom

@Test(.fastTest, .timeLimit(.minutes(1))) func emptyInverseBrushBloomsLikeTheWholeFrameInSceneRendering() {
    let engine = GradeEngine()
    let frame = CGRect(x: 0, y: 0, width: 64, height: 36)
    // A dark S-Log3 scene with a small lamp at scene level 8, three stops under the clip.
    let dark = Double(HDRMath.slog3Encode(0.02)), lamp = Double(HDRMath.slog3Encode(8))
    let source = flat(SIMD4(lamp, lamp, lamp, 1), CGRect(x: 16, y: 14, width: 8, height: 8))
        .composited(over: flat(SIMD4(dark, dark, dark, 1), frame)).cropped(to: frame)
    var grade = Grade()
    grade.input = .slog3Cine
    grade.autoMode = .off
    #expect(grade.rendersScene)
    let plain = engine.render(source, with: grade)
    // Just outside the lamp, and far from it in the opposite corner where an inverse dab goes.
    let probe = CGPoint(x: 25, y: 18)
    let far = StyleMaskPoint(x: 0.95, y: 0.9)
    func probed(_ layer: StyleLayerDecision?) -> SIMD3<Float> {
        var layered = grade
        layered.styleLayers = layer.map { [$0] } ?? []
        return rgb(pixel(engine.render(source, with: layered), probe.x, probe.y, engine: engine))
    }
    for texture in [StyleTexture(glow: 1), StyleTexture(halation: 1)] {
        let id = UUID()
        let whole = StyleLayerDecision(id: id, styleKey: "natural", texture: texture)
        var untextured = whole
        untextured.texture = nil
        var inverse = whole
        inverse.mask = .inverseBrush
        var brush = whole
        brush.mask = .brush
        var dabbed = inverse
        dabbed.strokes = [StyleBrushStroke(points: [far], radius: 0.05, hardness: 1)]

        let wholeValue = probed(whole), baseline = probed(untextured)
        // The texture really reaches the probe, so the comparisons below can tell bloom from no bloom.
        #expect(wholeValue.x > baseline.x + 0.01, "\(texture): whole \(wholeValue) baseline \(baseline)")
        // Inverse with no strokes styles every pixel, so it blooms like the whole frame.
        let inverseValue = probed(inverse)
        #expect(close(inverseValue, wholeValue, 0.002), "\(texture): empty inverse \(inverseValue) whole \(wholeValue)")
        // An ordinary brush with no strokes styles nothing, so the layer is skipped.
        let brushValue = probed(brush)
        #expect(close(brushValue, rgb(pixel(plain, probe.x, probe.y, engine: engine)), 0.002),
                "\(texture): empty brush \(brushValue)")
        // A first inverse dab far away leaves the probe's bloom as it was.
        let dabbedValue = probed(dabbed)
        #expect(close(dabbedValue, wholeValue, 0.002), "\(texture): far dab \(dabbedValue) whole \(wholeValue)")
    }
}

// MARK: - CD-03 Wide-gamut colour through near-neutral picture controls

/// A Display P3 red bitmap. Its Rec.709 working value has negative green and blue.
private func p3Red() -> CIImage {
    var bytes = [UInt8](repeating: 0, count: 4 * 4 * 4)
    for pixel in 0..<16 {
        bytes[pixel * 4] = 255
        bytes[pixel * 4 + 3] = 255
    }
    return CIImage(bitmapData: Data(bytes), bytesPerRow: 16, size: CGSize(width: 4, height: 4),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func nearNeutralPictureControlsKeepWideGamutColourInP3Delivery() {
    let engine = GradeEngine()
    let red = p3Red()
    let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    func delivered(_ picture: PictureAdjustments, _ source: CIImage = red) -> SIMD3<Float> {
        var grade = Grade()
        grade.autoMode = .off
        grade.picture = picture
        let still = StillGamutMapping.apply(engine.render(source, with: grade), to: .displayP3)
        return rgb(pixel(still, 1, 1, engine: engine, colorSpace: linearP3))
    }
    let neutral = delivered(PictureAdjustments())
    #expect(close(neutral, SIMD3(1, 0, 0), 0.01), "neutral \(neutral)")
    // Rec.709 red, which a floor on the negative channels would leave, is far from P3 red in P3 delivery.
    let working = rgb(pixel(red, 1, 1, engine: engine))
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
    let gray = flat(SIMD4(0.3, 0.3, 0.3, 1), CGRect(x: 0, y: 0, width: 4, height: 4))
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

// MARK: - CD-04 Per-frame HDR output decision

private func taggedBuffer(rgb: SIMD3<UInt8>, transfer: CFString?, primaries: CFString?) throws -> CVPixelBuffer {
    var created: CVPixelBuffer?
    #expect(CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &created) == kCVReturnSuccess)
    let pixels = try #require(created)
    if let transfer { CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate) }
    if let primaries { CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate) }
    CVPixelBufferLockBaseAddress(pixels, [])
    defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
    let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
    let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
    for y in 0..<4 {
        for x in 0..<4 {
            let pixel = base.advanced(by: y * rowBytes + x * 4)
            (pixel[0], pixel[1], pixel[2], pixel[3]) = (rgb.z, rgb.y, rgb.x, 255)
        }
    }
    return pixels
}

@Test(.fastTest, .timeLimit(.minutes(1))) func explicitHLGOverridesTransferAndKeepsTaggedPrimaries() throws {
    let engine = GradeEngine()
    let code = SIMD3<UInt8>(175, 125, 100)
    let rec709 = kCVImageBufferColorPrimaries_ITU_R_709_2
    let mistagged = try taggedBuffer(rgb: code, transfer: kCVImageBufferTransferFunction_ITU_R_709_2, primaries: rec709)
    let taggedHLG = try taggedBuffer(rgb: code, transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG, primaries: rec709)
    let taggedPQ = try taggedBuffer(rgb: code, transfer: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, primaries: rec709)
    let untagged = try taggedBuffer(rgb: code, transfer: nil, primaries: nil)
    func working(_ pixels: CVPixelBuffer, input: InputProfile) -> SIMD3<Float> {
        let image = engine.videoFrame(pixels, orientation: .identity, input: input)
        return rgb(pixel(image, 1, 1, engine: engine))
    }

    let signal = SIMD3(Float(code.x), Float(code.y), Float(code.z)) / 255
    let decoded = working(mistagged, input: .hlg)
    #expect(close(working(mistagged, input: .display), signal, 0.003))
    #expect(!close(decoded, signal, 0.03))
    #expect(close(decoded, HDRToneMapping.workingValue(signal: signal, transfer: .hlg, primaries: .rec709), 0.003))
    #expect(close(working(taggedHLG, input: .display), decoded, 0.003))
    #expect(close(working(taggedHLG, input: .hlg), decoded, 0.003))
    #expect(close(working(taggedPQ, input: .hlg), decoded, 0.003))
    #expect(close(working(untagged, input: .hlg), HDRToneMapping.workingValue(signal: signal, transfer: .hlg), 0.003))
    #expect(VideoTransfer.of(mistagged) == .sdr)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func hlgOutputRestoresHighlightsOnlyForFramesThatReceivedTheHDRShoulder() throws {
    let engine = GradeEngine()
    // Two frames of one track described as both SDR and HLG.
    let sdr = try taggedBuffer(rgb: SIMD3(repeating: 255), transfer: kCVImageBufferTransferFunction_ITU_R_709_2,
                               primaries: kCVImageBufferColorPrimaries_ITU_R_709_2)
    let hlg = try taggedBuffer(rgb: SIMD3(repeating: 255), transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG,
                               primaries: kCVImageBufferColorPrimaries_ITU_R_2020)
    func signal(_ pixels: CVPixelBuffer, input: InputProfile, expands: Bool? = nil) -> Float {
        let working = engine.videoFrame(pixels, orientation: .identity, input: input)
        let decision = expands ?? GradeEngine.receivesHDRInputTransform(pixels, input: input)
        return pixel(HDRTransform.hlgSignal(working, sourceIsHDR: decision), 1, 1, engine: engine).x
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

// MARK: - CD-05 Text over a translucent picture while the crop is edited

@Test(.fastTest, .timeLimit(.minutes(1))) func textInTheDeliveredFrameCompositesATranslucentPictureOnce() {
    let engine = GradeEngine()
    let frame = CGRect(x: 0, y: 0, width: 64, height: 36)
    let source = flat(SIMD4(0.4, 0.4, 0.4, 0.5), frame)
    var grade = Grade()
    grade.autoMode = .off
    grade.cropRectangle = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
    let baseline = rgba(engine.render(source, with: grade, showFullCanvas: true), frame, engine: engine)
    var text = TextOverlay(kind: .text)
    text.content = "M"
    text.fontScale = 0.45
    grade.textOverlays = [text]
    let output = rgba(engine.render(source, with: grade, showFullCanvas: true), frame, engine: engine)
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

// MARK: - CD-06 Restored and formatted custom ratios

@Test(.fastTest, .timeLimit(.minutes(1))) func customRatiosFormatTotallyAndRestoreOnlyInRange() {
    let extremes: [Double] = [1e20, 1e300, .greatestFiniteMagnitude, 1e-20, .leastNonzeroMagnitude, 6250.5]
    for ratio in extremes {
        #expect(!FrameCrop.formatRatio(ratio).isEmpty)
    }
    #expect(FrameCrop.formatRatio(4.0 / 5) == "4:5")
    #expect(FrameCrop.formatRatio(16.0 / 9) == "16:9")
    #expect(FrameCrop.formatRatio(1.6) == "8:5")
    #expect(FrameCrop.formatRatio(.nan) == "1:1")
    let invalid: [Double?] = [nil, .nan, .infinity, 1e20, 0.1, 5.5, -1]
    for ratio in invalid {
        #expect(FrameCrop.validCustomRatio(ratio) == nil)
    }
    for ratio in [0.2, 1.6, 5.0] {
        #expect(FrameCrop.validCustomRatio(ratio) == ratio)
    }
    // A custom crop whose ratio was dropped keeps the whole picture, as rendering already did.
    var grade = Grade()
    grade.crop = .custom
    grade.customCropRatio = FrameCrop.validCustomRatio(1e20)
    #expect(grade.cropBounds(in: CGRect(x: 0, y: 0, width: 64, height: 36)) == CGRect(x: 0, y: 0, width: 64, height: 36))
}

// MARK: - CD-07 Fixed-aspect crops of one-pixel strips

@Test(.fastTest, .timeLimit(.minutes(1))) func fixedAspectCropsOfOnePixelStripsStayNonempty() {
    let wideStrip = CGRect(x: 10, y: 5, width: 64, height: 1)
    let tallStrip = CGRect(x: 3, y: 7, width: 1, height: 64)
    let cases: [(FrameCrop, CGRect)] = [(.portrait, wideStrip), (.wide, tallStrip), (.vertical, wideStrip), (.cinema, tallStrip)]
    for (crop, bounds) in cases {
        let rect = crop.rectangle(in: bounds)
        #expect(rect.width >= 1 && rect.height >= 1, "\(crop) in \(bounds): \(rect)")
        #expect(bounds.contains(rect), "\(crop) in \(bounds): \(rect)")
    }
    #expect(FrameCrop.portrait.rectangle(in: wideStrip) == CGRect(x: 41, y: 5, width: 1, height: 1))
    #expect(FrameCrop.wide.rectangle(in: tallStrip) == CGRect(x: 3, y: 38, width: 1, height: 1))
    // Ordinary frames crop as before.
    #expect(FrameCrop.wide.rectangle(in: CGRect(x: 0, y: 0, width: 1920, height: 1440))
            == CGRect(x: 0, y: 180, width: 1920, height: 1080))
    #expect(FrameCrop.portrait.rectangle(in: CGRect(x: 0, y: 0, width: 64, height: 36))
            == CGRect(x: 18, y: 0, width: 28, height: 36))
    // The delivered picture of a strip keeps a pixel.
    let engine = GradeEngine()
    var grade = Grade()
    grade.autoMode = .off
    grade.crop = .portrait
    let strip = flat(SIMD4(0.5, 0.5, 0.5, 1), wideStrip)
    #expect(engine.render(strip, with: grade).extent == CGRect(x: 0, y: 0, width: 1, height: 1))
}

// MARK: - CD-08 Viewport of a translated extent

/// A picture narrower than the viewer is centred across. One shorter than the viewer sits on its bottom edge, on the
/// transport below it, while the tray shows a region, and in the middle when it does not (plan 57). Zoomed past the
/// view, the picture is centred and pans the same either way.
@Test(.fastTest, .timeLimit(.minutes(1))) func viewportPlacesAShortPictureByItsAnchorAndCentresANarrowOne() {
    let wideExtent = CGRect(x: 0, y: 0, width: 160, height: 90), wideView = CGSize(width: 320, height: 400)
    let tallExtent = CGRect(x: 0, y: 0, width: 90, height: 160), tallView = CGSize(width: 400, height: 320)
    for anchor in PictureAnchor.allCases {
        let wide = GradeEngine.viewportTransform(for: wideExtent, in: wideView, zoom: 1, pan: .zero, anchor: anchor)
        #expect(wide?.a == 2 && wide?.d == 2 && wide?.tx == 0, "\(anchor)")
        #expect(wide?.ty == (anchor == .bottom ? 0 : 110), "\(anchor)")
        let tall = GradeEngine.viewportTransform(for: tallExtent, in: tallView, zoom: 1, pan: .zero, anchor: anchor)
        #expect(tall?.a == 2 && tall?.tx == 110 && tall?.ty == 0, "\(anchor)")
        let zoomed = GradeEngine.viewportTransform(for: wideExtent, in: CGSize(width: 160, height: 90), zoom: 2,
                                                   pan: .zero, anchor: anchor)
        #expect(zoomed?.tx == -80 && zoomed?.ty == -45, "\(anchor)")
        // A picture exactly as tall as the view has no slack to place.
        let exact = GradeEngine.viewportTransform(for: wideExtent, in: CGSize(width: 400, height: 90), zoom: 1,
                                                  pan: .zero, anchor: anchor)
        #expect(exact?.tx == 120 && exact?.ty == 0, "\(anchor)")
    }
}

/// The shared fit (`PictureFit`) gives the viewport transform, the frame in view units (y up) and the same frame in
/// top-left coordinates, which the crop overlay and style brush use (`Workspace.fittedCanvasFrame`).
@Test(.fastTest, .timeLimit(.minutes(1))) func pictureFitFramesMatchItsTransformInBothCoordinateSystems() throws {
    let view = CGSize(width: 320, height: 400)
    // Landscape, letterboxed top and bottom, from an extent whose origin is not zero.
    let translated = CGRect(x: 10, y: 20, width: 160, height: 90)
    let placements: [(PictureAnchor, CGFloat)] = [(.bottom, 0), (.center, 110)]
    for (anchor, minY) in placements {
        let fit = try #require(PictureFit(extent: translated, in: view, zoom: 1, pan: .zero, anchor: anchor))
        #expect(fit.scale == 2 && fit.viewSize == view)
        #expect(fit.frame == CGRect(x: 0, y: minY, width: 320, height: 180), "\(anchor)")
        #expect(translated.applying(fit.transform) == fit.frame, "\(anchor)")
        #expect(CGPoint(x: 10, y: 20).applying(fit.transform) == fit.frame.origin, "\(anchor)")
        // Top-left: bottom is 400 - 180 = 220 down; centred is 110 down, the same as y up.
        #expect(fit.flippedFrame == CGRect(x: 0, y: anchor == .bottom ? 220 : 110, width: 320, height: 180), "\(anchor)")
        #expect(PictureFit.flipped(fit.flippedFrame, height: view.height) == fit.frame, "\(anchor)")
    }
    // Portrait, pillarboxed, including a translated negative-origin extent: centred across, and no vertical slack, so
    // both anchors agree and the displayed rect equals the transformed extent.
    let translatedPortrait = CGRect(x: -12, y: 15, width: 90, height: 160)
    let portrait = try #require(PictureFit(extent: translatedPortrait,
                                           in: CGSize(width: 400, height: 320), zoom: 1, pan: .zero, anchor: .bottom))
    #expect(portrait.frame == CGRect(x: 110, y: 0, width: 180, height: 320))
    #expect(portrait.frame == translatedPortrait.applying(portrait.transform))
    #expect(portrait.flippedFrame == CGRect(x: 110, y: 0, width: 180, height: 320))
    #expect(portrait == PictureFit(extent: translatedPortrait,
                                   in: CGSize(width: 400, height: 320), zoom: 1, pan: .zero, anchor: .center))
    func closeRect(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1e-9) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
    // Non-integer scale (100/64 = 1.5625) with a translated extent: pixel-snapped literal frame, flippedFrame and
    // transform at both anchors.
    let oddExtent = CGRect(x: 7, y: 13, width: 64, height: 36)
    let oddView = CGSize(width: 100, height: 100)
    let expectedOddScaleY = CGFloat(56) / CGFloat(36)
    let oddCases: [(PictureAnchor, CGRect, CGRect, CGFloat)] = [
        (.bottom, CGRect(x: 0, y: 0, width: 100, height: 56), CGRect(x: 0, y: 44, width: 100, height: 56),
         -13 * expectedOddScaleY),
        (.center, CGRect(x: 0, y: 22, width: 100, height: 56), CGRect(x: 0, y: 22, width: 100, height: 56),
         22 - 13 * expectedOddScaleY),
    ]
    for (anchor, expectedFrame, expectedFlipped, expectedTy) in oddCases {
        let odd = try #require(PictureFit(extent: oddExtent, in: oddView, zoom: 1, pan: .zero, anchor: anchor))
        #expect(abs(odd.scale - 1.5625) <= 1e-9, "\(anchor)")
        #expect(abs(odd.scaleX - 1.5625) <= 1e-9 && abs(odd.scaleY - expectedOddScaleY) <= 1e-9, "\(anchor)")
        #expect(odd.frame == expectedFrame && odd.frame == odd.frame.integral, "\(anchor): \(odd.frame) vs \(expectedFrame)")
        #expect(odd.flippedFrame == expectedFlipped, "\(anchor): \(odd.flippedFrame) vs \(expectedFlipped)")
        #expect(closeRect(oddExtent.applying(odd.transform), odd.frame), "\(anchor)")
        #expect(abs(odd.transform.tx - (-10.9375)) <= 1e-9 && abs(odd.transform.ty - expectedTy) <= 1e-9, "\(anchor)")
    }
    // Repeating-binary non-integer scale (100/60 = 5/3) with a translated extent: 60×36 scales to 100×60.
    let thirdExtent = CGRect(x: 7, y: 13, width: 60, height: 36)
    for (anchor, expectedFrame, expectedFlipped) in [
        (PictureAnchor.bottom, CGRect(x: 0, y: 0, width: 100, height: 60), CGRect(x: 0, y: 40, width: 100, height: 60)),
        (.center, CGRect(x: 0, y: 20, width: 100, height: 60), CGRect(x: 0, y: 20, width: 100, height: 60)),
    ] {
        let fit = try #require(PictureFit(extent: thirdExtent, in: oddView, zoom: 1, pan: .zero, anchor: anchor))
        #expect(closeRect(fit.frame, expectedFrame), "\(anchor): \(fit.frame) vs \(expectedFrame)")
        #expect(closeRect(fit.flippedFrame, expectedFlipped), "\(anchor): \(fit.flippedFrame) vs \(expectedFlipped)")
    }
    // Entry-point contract: `GradeEngine.viewportTransform` forwards to `PictureFit.transform`.
    let forwardedFit = try #require(PictureFit(extent: oddExtent, in: oddView, zoom: 1, pan: .zero, anchor: .center))
    #expect(GradeEngine.viewportTransform(for: oddExtent, in: oddView, zoom: 1, pan: .zero, anchor: .center)
            == forwardedFit.transform)
    // Pan is clamped so a zoomed picture still covers the view, at both signs and unclamped in between, whatever the
    // anchor. When zoomed horizontally past the view while still shorter than it, X pans and Y keeps its anchor.
    for anchor in PictureAnchor.allCases {
        let zoomed = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90),
                                             in: CGSize(width: 160, height: 90), zoom: 2,
                                             pan: CGSize(width: 500, height: -500), anchor: anchor))
        #expect(zoomed.frame == CGRect(x: 0, y: -90, width: 320, height: 180), "\(anchor)")
        let opposite = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90),
                                               in: CGSize(width: 160, height: 90), zoom: 2,
                                               pan: CGSize(width: -500, height: 500), anchor: anchor))
        #expect(opposite.frame == CGRect(x: -160, y: 0, width: 320, height: 180), "\(anchor)")
        let gentle = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90),
                                             in: CGSize(width: 160, height: 90), zoom: 2,
                                             pan: CGSize(width: 25, height: -15), anchor: anchor))
        #expect(gentle.frame == CGRect(x: -55, y: -60, width: 320, height: 180), "\(anchor)")
        // Zoomed to 1.5x in a tall view: 480x270 in 320x400 -> X clamps to [-80, 80], Y stays anchored and unpanned.
        let partial = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90), in: view, zoom: 1.5,
                                              pan: CGSize(width: 500, height: 500), anchor: anchor))
        #expect(partial.frame == CGRect(x: 0, y: anchor == .bottom ? 0 : 65, width: 480, height: 270), "\(anchor)")
        // At a fit there is nothing to pan.
        let fitted = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90), in: view, zoom: 1,
                                             pan: CGSize(width: 40, height: 40), anchor: anchor))
        #expect(fitted.frame.minX == 0 && fitted.frame.minY == (anchor == .bottom ? 0 : 110), "\(anchor)")
        // NaN pan settles to zero rather than propagating NaN.
        let nanPan = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90),
                                             in: CGSize(width: 160, height: 90), zoom: 2,
                                             pan: CGSize(width: CGFloat.nan, height: CGFloat.nan), anchor: anchor))
        #expect(nanPan.frame == CGRect(x: -80, y: -45, width: 320, height: 180), "\(anchor)")
    }
    // Point flipping is its own inverse and agrees with rect flipping.
    let samplePoint = CGPoint(x: 12, y: 70)
    #expect(PictureFit.flipped(samplePoint, height: view.height) == CGPoint(x: 12, y: 330))
    #expect(PictureFit.flipped(PictureFit.flipped(samplePoint, height: view.height), height: view.height) == samplePoint)
    // Delivery frames for distinct aspects at both anchors, verified against hand-computed whole-pixel rects.
    let deliveryCases: [(Int, Int, CGSize, PictureAnchor, CGRect)] = [
        (1920, 1080, CGSize(width: 100, height: 80), .bottom, CGRect(x: 0, y: 0, width: 100, height: 56)),
        (1920, 1080, CGSize(width: 100, height: 80), .center, CGRect(x: 0, y: 12, width: 100, height: 56)),
        (64, 24, view, .bottom, CGRect(x: 0, y: 0, width: 320, height: 120)),
        (64, 24, view, .center, CGRect(x: 0, y: 140, width: 320, height: 120)),
        (24, 32, view, .bottom, CGRect(x: 10, y: 0, width: 300, height: 400)),
        (24, 32, view, .center, CGRect(x: 10, y: 0, width: 300, height: 400)),
        (32, 32, view, .bottom, CGRect(x: 0, y: 0, width: 320, height: 320)),
        (32, 32, view, .center, CGRect(x: 0, y: 40, width: 320, height: 320)),
    ]
    for (w, h, targetView, anchor, expected) in deliveryCases {
        let delivery = try #require(PictureFit.deliveryFrame(width: w, height: h, in: targetView, anchor: anchor))
        #expect(delivery == expected && delivery == delivery.integral,
                "\(w)x\(h) in \(targetView) \(anchor): \(delivery) vs \(expected)")
    }
    // Odd viewport + 1-ulp limiting axis (1920×1080 in 977×801 and portrait 1080×1920 in 801×977): exact whole pixels
    // for both `PictureFit` and `deliveryFrame`.
    for (anchor, expectedFrame, expectedFlipped) in [
        (PictureAnchor.bottom, CGRect(x: 0, y: 0, width: 977, height: 550), CGRect(x: 0, y: 251, width: 977, height: 550)),
        (.center, CGRect(x: 0, y: 125, width: 977, height: 550), CGRect(x: 0, y: 126, width: 977, height: 550)),
    ] {
        let wideFit = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                              in: CGSize(width: 977, height: 801), zoom: 1, pan: .zero, anchor: anchor))
        #expect(wideFit.frame == expectedFrame && wideFit.flippedFrame == expectedFlipped, "\(anchor)")
        let wideDelivery = try #require(PictureFit.deliveryFrame(width: 1920, height: 1080,
                                                                 in: CGSize(width: 977, height: 801), anchor: anchor))
        #expect(wideDelivery == expectedFrame, "\(anchor)")
        let tallFit = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 1080, height: 1920),
                                              in: CGSize(width: 801, height: 977), zoom: 1, pan: .zero, anchor: anchor))
        let expectedTall = CGRect(x: 125, y: 0, width: 550, height: 977)
        #expect(tallFit.frame == expectedTall && tallFit.flippedFrame == expectedTall, "\(anchor)")
        let tallDelivery = try #require(PictureFit.deliveryFrame(width: 1080, height: 1920,
                                                                 in: CGSize(width: 801, height: 977), anchor: anchor))
        #expect(tallDelivery == expectedTall, "\(anchor)")
    }
    // Empty, sub-pixel, null, infinite or non-finite bounds/extents, or unusable zooms, have no fit.
    let extent = CGRect(x: 0, y: 0, width: 16, height: 9)
    #expect(PictureFit(extent: extent, in: .zero, zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(PictureFit(extent: extent, in: CGSize(width: 0.5, height: 10), zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(PictureFit(extent: extent, in: CGSize(width: 10, height: 0), zoom: 1, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit(extent: extent, in: CGSize(width: -10, height: 10), zoom: 1, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit(extent: extent, in: CGSize(width: CGFloat.infinity, height: 10), zoom: 1, pan: .zero,
                       anchor: .center) == nil)
    #expect(PictureFit(extent: .zero, in: view, zoom: 1, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit(extent: .null, in: view, zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(PictureFit(extent: .infinite, in: view, zoom: 1, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit(extent: CGRect(x: CGFloat.nan, y: 0, width: 16, height: 9), in: view, zoom: 1, pan: .zero,
                       anchor: .center) == nil)
    #expect(PictureFit(extent: extent, in: view, zoom: 0, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit(extent: extent, in: view, zoom: -1, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit(extent: extent, in: view, zoom: .nan, pan: .zero, anchor: .center) == nil)
    #expect(PictureFit(extent: extent, in: view, zoom: .infinity, pan: .zero, anchor: .center) == nil)
    // Extreme finite inputs that would overflow scale or transform return nil cleanly.
    #expect(PictureFit(extent: extent, in: CGSize(width: 1000, height: 1000), zoom: 1e308, pan: .zero,
                       anchor: .center) == nil)
    #expect(PictureFit(extent: CGRect(x: 0, y: 0, width: 1e-307, height: 10), in: CGSize(width: 1000, height: 1000),
                       zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(PictureFit(extent: CGRect(x: 0, y: 0, width: 1e-307, height: 1e-307), in: CGSize(width: 1000, height: 1000),
                       zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(PictureFit(extent: CGRect(x: 1e308, y: 0, width: 10, height: 10), in: CGSize(width: 1000, height: 1000),
                       zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(GradeEngine.viewportTransform(for: extent, in: .zero, zoom: 1, pan: .zero, anchor: .center) == nil)
    #expect(GradeEngine.viewportTransform(for: .infinite, in: view, zoom: 1, pan: .zero, anchor: .bottom) == nil)
    #expect(PictureFit.deliveryFrame(width: -1, height: 18, in: view, anchor: .center) == nil)
    #expect(PictureFit.deliveryFrame(width: 16, height: 9, in: CGSize(width: CGFloat.nan, height: 10),
                                     anchor: .bottom) == nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func pictureFitSnapsZoomPanExtremesAndProjectsToPoints() throws {
    func closeRect(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1e-9) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    // Odd zoomed pan clamp (100×100 in 100×100, zoom = 2.01 -> fitted 201×201): reaches both edges with no 1 px gap.
    let square = CGRect(x: 0, y: 0, width: 100, height: 100)
    let squareView = CGSize(width: 100, height: 100)
    for anchor in PictureAnchor.allCases {
        let zero = try #require(PictureFit(extent: square, in: squareView, zoom: 2.01, pan: .zero, anchor: anchor))
        #expect(zero.frame == CGRect(x: -51, y: -51, width: 201, height: 201), "\(anchor)")
        #expect(zero.flippedFrame == CGRect(x: -51, y: -50, width: 201, height: 201), "\(anchor)")
        let maxPosXMinY = try #require(PictureFit(extent: square, in: squareView, zoom: 2.01,
                                                  pan: CGSize(width: 500, height: -500), anchor: anchor))
        #expect(maxPosXMinY.frame == CGRect(x: 0, y: -101, width: 201, height: 201), "\(anchor)")
        let minNegXMaxY = try #require(PictureFit(extent: square, in: squareView, zoom: 2.01,
                                                  pan: CGSize(width: -500, height: 500), anchor: anchor))
        #expect(minNegXMaxY.frame == CGRect(x: -101, y: 0, width: 201, height: 201), "\(anchor)")
    }

    // Fractional pan rounding (160×90 in 160×90, zoom = 2, pan = (12.4, -7.6)).
    let fracPan = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 160, height: 90),
                                          in: CGSize(width: 160, height: 90), zoom: 2,
                                          pan: CGSize(width: 12.4, height: -7.6), anchor: .center))
    #expect(fracPan.frame == CGRect(x: -68, y: -53, width: 320, height: 180))
    #expect(fracPan.flippedFrame == CGRect(x: -68, y: -37, width: 320, height: 180))

    // Partial zoom on odd viewport with translated extent (64×36 at (7, 13) in 97×99, zoom = 1.5, pan = (+500, +500)).
    let translated = CGRect(x: 7, y: 13, width: 64, height: 36)
    let oddPartialView = CGSize(width: 97, height: 99)
    let partialBottom = try #require(PictureFit(extent: translated, in: oddPartialView, zoom: 1.5,
                                                pan: CGSize(width: 500, height: 500), anchor: .bottom))
    #expect(partialBottom.frame == CGRect(x: 0, y: 0, width: 146, height: 82))
    #expect(partialBottom.flippedFrame == CGRect(x: 0, y: 17, width: 146, height: 82))
    #expect(closeRect(translated.applying(partialBottom.transform), partialBottom.frame))
    let partialCenter = try #require(PictureFit(extent: translated, in: oddPartialView, zoom: 1.5,
                                                pan: CGSize(width: 500, height: 500), anchor: .center))
    #expect(partialCenter.frame == CGRect(x: 0, y: 8, width: 146, height: 82))
    #expect(partialCenter.flippedFrame == CGRect(x: 0, y: 9, width: 146, height: 82))
    #expect(closeRect(translated.applying(partialCenter.transform), partialCenter.frame))

    // Zoomed out (`zoom < 1`): 64×36 in 100×100 at zoom 0.5 centres horizontally and obeys anchor vertically.
    let zoomedOutExtent = CGRect(x: 0, y: 0, width: 64, height: 36)
    let zoomedOutView = CGSize(width: 100, height: 100)
    let zoomedOutBottom = try #require(PictureFit(extent: zoomedOutExtent, in: zoomedOutView, zoom: 0.5, pan: .zero,
                                                  anchor: .bottom))
    #expect(zoomedOutBottom.frame == CGRect(x: 25, y: 0, width: 50, height: 28))
    #expect(zoomedOutBottom.flippedFrame == CGRect(x: 25, y: 72, width: 50, height: 28))
    let zoomedOutCenter = try #require(PictureFit(extent: zoomedOutExtent, in: zoomedOutView, zoom: 0.5, pan: .zero,
                                                  anchor: .center))
    #expect(zoomedOutCenter.frame == CGRect(x: 25, y: 36, width: 50, height: 28))
    #expect(zoomedOutCenter.flippedFrame == CGRect(x: 25, y: 36, width: 50, height: 28))

    // Non-integer `size` floors to whole raster pixels (`viewSize`), matching `GradeEngine.viewport` cropping.
    let fractionalFit = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                                in: CGSize(width: 977.8, height: 801.6), zoom: 1, pan: .zero,
                                                anchor: .center))
    #expect(fractionalFit.viewSize == CGSize(width: 977, height: 801))
    #expect(fractionalFit.frame == CGRect(x: 0, y: 125, width: 977, height: 550))
    let engine = GradeEngine()
    let fractionalPicture = flat(SIMD4(0.9, 0.1, 0.1, 1), CGRect(x: 0, y: 0, width: 64, height: 36))
    let fractionalViewport = engine.viewport(fractionalPicture, size: CGSize(width: 32.7, height: 36.8), zoom: 1,
                                             pan: .zero, anchor: .center)
    #expect(fractionalViewport.extent == CGRect(x: 0, y: 0, width: 32, height: 36))

    // Extreme aspect ratio (10000×1 in 100×100, zoom = 1, .center) stays invertible with height 1.
    let extreme = try #require(PictureFit(extent: CGRect(x: 0, y: 0, width: 10_000, height: 1),
                                          in: CGSize(width: 100, height: 100), zoom: 1, pan: .zero, anchor: .center))
    #expect(extreme.frame == CGRect(x: 0, y: 49, width: 100, height: 1))
    #expect(extreme.flippedFrame == CGRect(x: 0, y: 50, width: 100, height: 1))
    #expect(extreme.transform.a == 0.01 && extreme.transform.d == 1.0)

    // Point-space projection preserves exact Retina sub-point alignment and fractional split widths.
    let hdExtent = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let retinaFit = try #require(PictureFit(extent: hdExtent, in: CGSize(width: 977, height: 801),
                                            zoom: 1, pan: .zero, anchor: .center))
    #expect(retinaFit.frame == CGRect(x: 0, y: 125, width: 977, height: 550))
    let projected = try #require(retinaFit.projected(to: CGSize(width: 488.5, height: 400.5)))
    #expect(closeRect(projected.frame, CGRect(x: 0, y: 62.5, width: 488.5, height: 275.0)))
    #expect(closeRect(projected.flippedFrame, CGRect(x: 0, y: 63.0, width: 488.5, height: 275.0)))
    #expect(closeRect(hdExtent.applying(projected.transform), projected.frame))

    let splitProjected = try #require(retinaFit.projected(to: CGSize(width: 488.3, height: 400.5)))
    #expect(abs(splitProjected.frame.width - 488.3) <= 1e-9)
    #expect(retinaFit.projected(to: .zero) == nil)
    #expect(retinaFit.projected(to: CGSize(width: -1, height: 400)) == nil)
    #expect(retinaFit.projected(to: CGSize(width: CGFloat.nan, height: 400)) == nil)
}

/// The overlay frame lines up with the rendered picture: inside the fit's frame is the picture, outside it the
/// letterbox, and a point inside the top-left frame, converted to the view's y-up pixels, is on the picture.
@Test(.fastTest, .timeLimit(.minutes(1))) func renderedPictureFillsExactlyTheFitFrame() throws {
    let engine = GradeEngine()
    let picture = flat(SIMD4(0.9, 0.1, 0.1, 1), CGRect(x: 5, y: 7, width: 32, height: 18))
    let size = CGSize(width: 32, height: 36)
    for anchor in PictureAnchor.allCases {
        let fit = try #require(PictureFit(extent: picture.extent, in: size, zoom: 1, pan: .zero, anchor: anchor))
        let image = engine.viewport(picture, size: size, zoom: 1, pan: .zero, anchor: anchor)
        let inside = fit.frame, top = fit.flippedFrame
        #expect(inside == CGRect(x: 0, y: anchor == .bottom ? 0 : 9, width: 32, height: 18), "\(anchor)")
        // The first and last rows of the frame (y up) are the picture; the row above it is the letterbox, and so is
        // the row below it when centred.
        #expect(pixel(image, 1, inside.minY, engine: engine).x > 0.8, "\(anchor)")
        #expect(pixel(image, 30, inside.maxY - 1, engine: engine).x > 0.8, "\(anchor)")
        #expect(pixel(image, 16, inside.maxY, engine: engine).x < 0.05, "\(anchor)")
        if anchor == .center { #expect(pixel(image, 16, inside.minY - 1, engine: engine).x < 0.05) }
        // Row r from the top is y-up pixel row height - 1 - r: the top-left frame's first row is the picture's top
        // row, and the row before it is the letterbox.
        #expect(pixel(image, top.midX, size.height - 1 - top.minY, engine: engine).x > 0.8, "\(anchor)")
        #expect(pixel(image, top.midX, size.height - top.minY, engine: engine).x < 0.05, "\(anchor)")
        #expect(pixel(image, top.midX, size.height - top.maxY, engine: engine).x > 0.8, "\(anchor)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func viewportPlacesATranslatedExtentLikeItsZeroOriginCopy() {
    let engine = GradeEngine()
    func patch(at origin: CGPoint) -> CIImage {
        flat(SIMD4(0.9, 0.1, 0.1, 1), CGRect(x: origin.x, y: origin.y, width: 4, height: 4))
            .composited(over: flat(SIMD4(0.1, 0.1, 0.9, 1), CGRect(x: origin.x + 4, y: origin.y, width: 4, height: 4)))
    }
    let translated = patch(at: CGPoint(x: 10, y: 20)), zero = patch(at: .zero)
    let size = CGSize(width: 8, height: 4)
    for anchor in PictureAnchor.allCases {
        let transform = GradeEngine.viewportTransform(for: translated.extent, in: size, zoom: 1, pan: .zero, anchor: anchor)
        #expect(CGPoint(x: 10, y: 20).applying(transform ?? .identity) == .zero)
        let views: [(Double, CGSize)] = [(1, .zero), (2, CGSize(width: 3, height: 1)), (2, CGSize(width: 50, height: -50))]
        for (zoom, pan) in views {
            let bounds = CGRect(origin: .zero, size: size)
            let moved = rgba(engine.viewport(translated, size: size, zoom: zoom, pan: pan, anchor: anchor), bounds,
                             engine: engine)
            let reference = rgba(engine.viewport(zero, size: size, zoom: zoom, pan: pan, anchor: anchor), bounds,
                                 engine: engine)
            #expect(zip(moved, reference).allSatisfy { simd_reduce_max(simd_abs($0 - $1)) < 0.002 },
                    "zoom \(zoom) pan \(pan) \(anchor)")
            // The picture covers the viewport rather than leaving the black background: red plus blue is 1 throughout.
            #expect(moved.allSatisfy { $0.x + $0.z > 0.8 }, "zoom \(zoom) pan \(pan) \(anchor)")
        }
    }
}
