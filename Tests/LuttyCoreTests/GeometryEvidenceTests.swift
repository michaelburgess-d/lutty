import AVFoundation
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

// Extra §2 evidence for geometry and Auto Frame (OPEN_ISSUES.md §2):
//  1. Fringing removal on a reduced preview against the full-size correction downsampled.
//  2. A clip with a real head in exactly one of Auto Frame's sampled frames, reached only through a timeline cut.
//  3. Time and cancellation latency of video sampling at the entry point the app and CLI use.
//  4. Crop, style-brush and text positions on a decoded video export after nontrivial geometry.
// Every clip is generated here, small and short. Only test 2 reads a file: a public-domain portrait crop
// (Samples/Fixtures/Portrait-PD-Gardner-1863.jpg; provenance in Samples/Fixtures/README.md).

private let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

private func scratch(_ name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// Writes an H.264 clip at 30 fps whose frames come from `frame`. A long key-frame interval makes exact seeks
/// decode from far back, as camera and phone footage can.
private func writeClip(to url: URL, width: Int, height: Int, frameCount: Int, keyFrameInterval: Int = 30,
                       frame: @escaping @Sendable (Int) -> CIImage) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoMaxKeyFrameIntervalKey: keyFrameInterval],
    ])
    input.expectsMediaDataInRealTime = false
    input.mediaTimeScale = 30
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? LuttyError.message("Could not start the clip writer.") }
    writer.startSession(atSourceTime: .zero)
    defer { if writer.status == .writing { writer.cancelWriting() } }
    let context = CIContext(options: [.workingColorSpace: GradeEngine.rec709, .cacheIntermediates: false])
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    for index in 0..<frameCount {
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .seconds(5)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, ContinuousClock.now < deadline else {
                throw writer.error ?? LuttyError.message("The clip writer stalled at frame \(index).")
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer else { throw LuttyError.message("Could not allocate a frame.") }
        context.render(frame(index).cropped(to: bounds), to: buffer, bounds: bounds, colorSpace: GradeEngine.rec709)
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 30)) else {
            throw writer.error ?? LuttyError.message("Could not append frame \(index).")
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: 30))
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? LuttyError.message("The clip writer did not finish.") }
}

/// Working-space values of a region, four floats per pixel with the top row first.
private func values(_ image: CIImage, in rect: CGRect, engine: GradeEngine) -> [Float] {
    let bounds = rect.integral
    var result = [Float](repeating: 0, count: Int(bounds.width) * Int(bounds.height) * 4)
    engine.context.render(image, toBitmap: &result, rowBytes: Int(bounds.width) * 16, bounds: bounds,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return result
}

// MARK: 1. Fringing removal: source-scale math & reduced preview against downsampled export

/// A softened grey checkerboard with lateral chromatic aberration: red magnified by 1 + `ca` and blue shrunk by
/// the same about the centre. Procedural, so only the regions a test reads are ever rendered.
private func aberratedBoard(width: Int, height: Int, cell: CGFloat, ca: CGFloat) -> CIImage? {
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

private func fringeLuma(_ v: [Float], _ i: Int) -> Float {
    0.2126 * v[i] + 0.7152 * v[i + 1] + 0.0722 * v[i + 2]
}

private func fringeColour(_ v: [Float]) -> Double {
    var total = 0.0
    for i in stride(from: 0, to: v.count, by: 4) {
        let l = fringeLuma(v, i)
        total += Double(abs(v[i] - l) + abs(v[i + 1] - l) + abs(v[i + 2] - l))
    }
    return total
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct GeometryEvidenceFastTests {
    @Test func fringeScaleIsJudgedInSourcePixels() {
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

    @Test func fringingRemovalOnCompactPreviewMatchesShrunkExport() throws {
        // Compact 960x640 / 640x426 boards exercise the exact same source-scaled defringing math
        // (1.5 px source blur -> 0.75 px at 0.5x vs unscaled 1.5 px over-correction) ~50x faster than 32 MP.
        let engine = GradeEngine()
        var grade = Grade()
        grade.geometry.removeFringing = true
        let cases: [(width: Int, height: Int, cell: CGFloat, factor: CGFloat, ca: CGFloat, gap: Double)] = [
            (960, 640, 24, 0.5, 0.004, 0.12),
            (1200, 800, 30, 0.5, 0.003, 0.12),
        ]
        for item in cases {
            let full = try #require(aberratedBoard(width: item.width, height: item.height, cell: item.cell, ca: item.ca))
            let reduced = PreviewMedia.downscale(full, scaleX: item.factor, scaleY: item.factor)
            let export = PreviewMedia.downscale(engine.render(full, with: grade), scaleX: item.factor, scaleY: item.factor)
            let preview = engine.render(reduced, with: grade, sourceScale: item.factor)
            let unscaled = engine.render(reduced, with: grade)
            let size = reduced.extent.size
            let window = CGRect(x: (size.width * 0.72).rounded(), y: (size.height * 0.68).rounded(),
                                width: (size.width * 0.24).rounded(), height: (size.height * 0.26).rounded())
            let fringe = fringeColour(values(reduced, in: window, engine: engine))
            #expect(fringe > 20, "the fixture has no fringes to remove (\(fringe))")
            let p = values(preview, in: window, engine: engine)
            let e = values(export, in: window, engine: engine)
            let previewResidual = fringeColour(p) / fringe
            let exportResidual = fringeColour(e) / fringe
            let unscaledResidual = fringeColour(values(unscaled, in: window, engine: engine)) / fringe
            let label = "\(item.width)x\(item.height) at \(item.factor)"
            #expect(previewResidual < 0.85 && exportResidual < 0.85,
                    "\(label): preview \(previewResidual), export \(exportResidual)")
            #expect(abs(previewResidual - exportResidual) < item.gap,
                    "\(label): preview \(previewResidual), export \(exportResidual)")
            #expect(abs(unscaledResidual - exportResidual) > abs(previewResidual - exportResidual),
                    "\(label): unscaled \(unscaledResidual), scaled \(previewResidual), export \(exportResidual)")
            var worstLuma: Float = 0
            for i in stride(from: 0, to: p.count, by: 4) {
                worstLuma = max(worstLuma, abs(fringeLuma(p, i) - fringeLuma(e, i)))
            }
            #expect(worstLuma < 0.01, "\(label): luma difference \(worstLuma)")
        }
    }
}

// MARK: 4. Crop, brush and text on a decoded export after geometry

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func cropBrushAndTextLandWherePredictedInADecodedExport() async throws {
    let width = 384, height = 216
    let green = CGPoint(x: 0.35, y: 0.62), blue = CGPoint(x: 0.66, y: 0.40)   // normalized, lower left
    let directory = try scratch("LuttyGeometryExport")
    defer { try? FileManager.default.removeItem(at: directory) }
    let clip = directory.appending(path: "markers.mp4")
    try await writeClip(to: clip, width: width, height: height, frameCount: 30) { _ in
        func square(_ centre: CGPoint, _ colour: CIColor) -> CIImage {
            CIImage(color: colour).cropped(to: CGRect(x: centre.x * 384 - 10, y: centre.y * 216 - 10, width: 20, height: 20))
        }
        return square(green, CIColor(red: 0, green: 0.8, blue: 0)).composited(over: square(blue, CIColor(red: 0.1, green: 0.2, blue: 0.9)))
            .composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 384, height: 216)))
    }
    var turned = PictureGeometry()
    turned.quarterTurns = 1
    turned.straighten = 6
    turned.vertical = 5
    turned.distortion = -0.25
    var narrowed = PictureGeometry()
    narrowed.flipHorizontal = true
    narrowed.stretch = 0.75
    narrowed.straighten = -4

    for geometry in [turned, narrowed] {
        var grade = Grade()
        grade.geometry = geometry
        grade.cropRectangle = CGRect(x: 0.12, y: 0.12, width: 0.76, height: 0.76)
        // Brush the blue square to monochrome, in source coordinates as the brush canvas stores them.
        grade.styleLayers = [StyleLayerDecision(styleKey: "mono", mask: .brush, strokes: [
            StyleBrushStroke(points: [StyleMaskPoint(x: blue.x, y: blue.y)], radius: 0.1, hardness: 1),
        ])]
        // Magenta text. (A text `background` is only drawn for titles, and fills the frame, so it cannot mark a box.)
        var caption = TextOverlay(kind: .text)
        caption.content = "MARK"
        caption.fontScale = 0.08
        caption.color = OverlayColor(red: 1, green: 0, blue: 1)
        caption.position = CGPoint(x: 0.25, y: 0.75)
        grade.textOverlays = [caption]

        let output = directory.appending(path: "export-\(UUID().uuidString).mov")
        let plan = try await ProductionExport.plan(source: clip, grade: grade, destination: output, preset: "high-def-video", aspect: "keep")
        try await ProductionExport.run(source: clip, grade: grade, destination: output, preset: "high-def-video", aspect: "keep",
                                       includeLocation: false, settings: [:])

        // Prediction from the geometry model the crop overlay and brush canvas use, then the export placement.
        let sourceRect = CGRect(x: 0, y: 0, width: width, height: height)
        let framing = grade.framing(in: sourceRect)
        var placed = grade
        placed.crop = .original
        placed.cropRectangle = plan.normalizedCrop
        let crop = placed.cropBounds(in: sourceRect)
        let outW = CGFloat(plan.width), outH = CGFloat(plan.height)
        let scale = max(outW / crop.width, outH / crop.height)
        func predicted(_ normalized: CGPoint) -> CGPoint {
            let p = framing.point(CGPoint(x: normalized.x * CGFloat(width), y: normalized.y * CGFloat(height)))
            return CGPoint(x: (p.x - crop.minX) * scale + (outW - crop.width * scale) / 2,
                           y: (p.y - crop.minY) * scale + (outH - crop.height * scale) / 2)
        }
        #expect(grade.normalizedCrop(in: framing).contains(framing.normalizedPoint(forSource: green)), "\(geometry)")
        #expect(grade.normalizedCrop(in: framing).contains(framing.normalizedPoint(forSource: blue)), "\(geometry)")

        // Decode the exported frame at 0.5 s as RGBA8 sRGB, rows from the top.
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let decoded = try await generator.image(at: CMTime(value: 15, timescale: 30)).image
        #expect(decoded.width == plan.width && decoded.height == plan.height)
        let w = decoded.width, h = decoded.height
        /// RGBA8 sRGB pixels of an image of the export's size, rows from the top.
        func pixels(of image: CGImage) -> [UInt8]? {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = data.withUnsafeMutableBytes { bytes -> Bool in
                guard let bitmap = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                             space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            return drawn ? data : nil
        }
        let rgba = try #require(pixels(of: decoded))
        func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
        /// Pixels near `around` that pass `test`: their centroid and bounding-box centre in lower-left pixel
        /// coordinates, and their mean chroma.
        func find(around: CGPoint, radius: CGFloat, in rgba: [UInt8], _ test: (Double, Double, Double) -> Bool)
            -> (centroid: CGPoint, box: CGRect, chroma: Double)? {
            var sx = 0.0, sy = 0.0, count = 0, chroma = 0.0, box = CGRect.null
            for row in 0..<h {
                let y = Double(h - 1 - row) + 0.5
                for column in 0..<w {
                    let x = Double(column) + 0.5
                    guard abs(x - around.x) <= radius, abs(y - around.y) <= radius else { continue }
                    let i = (row * w + column) * 4
                    let r = Double(rgba[i]) / 255, g = Double(rgba[i + 1]) / 255, b = Double(rgba[i + 2]) / 255
                    guard test(r, g, b) else { continue }
                    sx += x; sy += y; count += 1; chroma += max(r, g, b) - min(r, g, b)
                    box = box.union(CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1))
                }
            }
            guard count > 0 else { return nil }
            return (CGPoint(x: sx / Double(count), y: sy / Double(count)), box, chroma / Double(count))
        }
        /// Median luma of the window, which is mostly the grey background (after any brushed style).
        func backgroundLuma(around: CGPoint, radius: CGFloat) -> Double {
            var all: [Double] = []
            for row in 0..<h {
                let y = Double(h - 1 - row) + 0.5
                for column in 0..<w where abs(Double(column) + 0.5 - around.x) <= radius && abs(y - around.y) <= radius {
                    let i = (row * w + column) * 4
                    all.append(luma(Double(rgba[i]) / 255, Double(rgba[i + 1]) / 255, Double(rgba[i + 2]) / 255))
                }
            }
            return all.sorted()[all.count / 2]
        }

        // The untouched green square: the crop and the warp.
        let expectedGreen = predicted(green)
        let foundGreen = try #require(find(around: expectedGreen, radius: 30, in: rgba) { r, g, b in g - max(r, b) > 0.3 }, "\(geometry)")
        #expect(hypot(foundGreen.centroid.x - expectedGreen.x, foundGreen.centroid.y - expectedGreen.y) < 1.5,
                "\(geometry): green at \(foundGreen.centroid), predicted \(expectedGreen)")
        // The brushed blue square: dark against the grey, and no longer blue, at its predicted place.
        let expectedBlue = predicted(blue)
        let grey = backgroundLuma(around: expectedBlue, radius: 30)
        let foundBlue = try #require(find(around: expectedBlue, radius: 30, in: rgba) { r, g, b in
            luma(r, g, b) < grey - 0.12 && !(r > 0.6 && b > 0.6)
        }, "\(geometry)")
        #expect(hypot(foundBlue.centroid.x - expectedBlue.x, foundBlue.centroid.y - expectedBlue.y) < 1.5,
                "\(geometry): brushed square at \(foundBlue.centroid), predicted \(expectedBlue)")
        #expect(foundBlue.chroma < 0.08, "\(geometry): the brushed square kept colour \(foundBlue.chroma)")
        // Text is laid out in the delivered frame after geometry, upright and unwarped: its ink matches the same
        // overlay composited straight onto a blank frame of the export's size.
        let engine = GradeEngine()
        let blank = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
        let reference = try #require(engine.context.createCGImage(engine.compositeText(over: blank, overlays: [caption]),
                                                                  from: blank.extent, format: .RGBA8, colorSpace: GradeEngine.sRGB))
        let referencePixels = try #require(pixels(of: reference))
        func magenta(_ r: Double, _ g: Double, _ b: Double) -> Bool { r > 0.6 && b > 0.6 && g < 0.4 }
        let centre = CGPoint(x: outW / 2, y: outH / 2), everywhere = max(outW, outH)
        let expectedInk = try #require(find(around: centre, radius: everywhere, in: referencePixels, magenta)).box
        let foundInk = try #require(find(around: centre, radius: everywhere, in: rgba, magenta), "\(geometry): no text in the export").box
        #expect(expectedInk.minX < 0.25 * outW && expectedInk.maxX > 0.25 * outW, "reference text \(expectedInk)")
        #expect(hypot(foundInk.midX - expectedInk.midX, foundInk.midY - expectedInk.midY) < 1.5,
                "\(geometry): text ink \(foundInk), expected \(expectedInk)")
        #expect(abs(foundInk.width - expectedInk.width) <= 3 && abs(foundInk.height - expectedInk.height) <= 3,
                "\(geometry): text ink \(foundInk), expected \(expectedInk)")
        print("decoded export \(plan.width)x\(plan.height) \(geometry): green \(foundGreen.centroid) vs \(expectedGreen), brushed \(foundBlue.centroid) vs \(expectedBlue), text \(foundInk) vs \(expectedInk)")
    }
}
