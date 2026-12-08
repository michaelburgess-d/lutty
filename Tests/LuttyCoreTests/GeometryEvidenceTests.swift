import AVFoundation
import CoreImage
import Foundation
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

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct GeometryEvidenceFullResMediaTests {
    @Test func fringingRemovalOnFullResPreviewMatchesDownsampledExport() throws {
        // Full-resolution 4800x3200 check verifying both RAW preview (2400 px) and quarter-size sourceScale parity.
        let engine = GradeEngine()
        var grade = Grade()
        grade.geometry.removeFringing = true
        let width = 4800, height = 3200
        let full = try #require(aberratedBoard(width: width, height: height, cell: 120, ca: 0.0015))
        let renderedFull = engine.render(full, with: grade)

        for (factor, passSourceScale, gap) in [
            (GradeEngine.rawPreviewLongEdge / CGFloat(width), false, 0.06),
            (CGFloat(0.25), true, 0.08),
        ] {
            let reduced = PreviewMedia.downscale(full, scaleX: factor, scaleY: factor)
            let export = PreviewMedia.downscale(renderedFull, scaleX: factor, scaleY: factor)
            let preview = passSourceScale
                ? engine.render(reduced, with: grade, sourceScale: factor)
                : engine.render(reduced, with: grade)
            let size = reduced.extent.size
            let window = CGRect(x: (size.width * 0.78).rounded(), y: (size.height * 0.74).rounded(),
                                width: (size.width * 0.18).rounded(), height: (size.height * 0.2).rounded())
            let fringe = fringeColour(values(reduced, in: window, engine: engine))
            #expect(fringe > 1000, "the fixture has no fringes to remove (\(fringe))")
            let p = values(preview, in: window, engine: engine)
            let e = values(export, in: window, engine: engine)
            let previewResidual = fringeColour(p) / fringe
            let exportResidual = fringeColour(e) / fringe
            #expect(previewResidual < 0.7 && exportResidual < 0.7)
            #expect(abs(previewResidual - exportResidual) < gap,
                    "\(width)x\(height) at \(factor): preview \(previewResidual), export \(exportResidual)")
            var worstLuma: Float = 0
            for i in stride(from: 0, to: p.count, by: 4) {
                worstLuma = max(worstLuma, abs(fringeLuma(p, i) - fringeLuma(e, i)))
            }
            #expect(worstLuma < 0.004, "\(width)x\(height) at \(factor): luma difference \(worstLuma)")
        }
    }
}

// MARK: 2. A head in one sampled frame, reached through a cut

/// 512x288: an asymmetric white panel on black. With `portrait`, a head-and-shoulders photo sits near the left
/// edge from source 2.35 s to 2.65 s only.
private func panelFrame(_ index: Int, portrait: CIImage?) -> CIImage {
    let bounds = CGRect(x: 0, y: 0, width: 512, height: 288)
    let panel = CGRect(x: 0.30 * 512, y: 0.12 * 288, width: 0.64 * 512, height: 0.74 * 288).integral
    var image = CIImage(color: .white).cropped(to: panel).composited(over: CIImage(color: .black).cropped(to: bounds))
    let seconds = Double(index) / 30
    if let portrait, seconds >= 2.35, seconds <= 2.65 {
        let scale = 150 / portrait.extent.height
        image = portrait.transformed(by: CGAffineTransform(translationX: -portrait.extent.minX, y: -portrait.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: 6, y: (288 - 150) / 2)).composited(over: image)
    }
    return image.cropped(to: bounds)
}

/// The source times Auto Frame samples: fifths of the retained footage, mapped through the edit.
private func sampledSourceTimes(_ grade: Grade, duration: Double) -> [Double] {
    let sections = grade.timeline.segments(sourceDuration: duration).filter { !$0.isGap }
    let length = sections.reduce(0.0) { $0 + $1.sourceEnd - $1.sourceStart }
    return [0.1, 0.3, 0.5, 0.7, 0.9].compactMap { fraction in
        var offset = length * fraction
        for section in sections {
            let span = section.sourceEnd - section.sourceStart
            if offset >= span { offset -= span; continue }
            return section.sourceStart + offset
        }
        return nil
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameKeepsAHeadSeenInOneSampledFrameAcrossACut() async throws {
    let portraitURL = repoRoot.appending(path: "Samples/Fixtures/Portrait-PD-Gardner-1863.jpg")
    let portrait = try #require(CIImage(contentsOf: portraitURL), "Missing fixture \(portraitURL.path)")
    let directory = try scratch("LuttyAutoFrameCut")
    defer { try? FileManager.default.removeItem(at: directory) }
    let faceClip = directory.appending(path: "face.mp4"), control = directory.appending(path: "control.mp4")
    try await writeClip(to: faceClip, width: 512, height: 288, frameCount: 120) { panelFrame($0, portrait: portrait) }
    try await writeClip(to: control, width: 512, height: 288, frameCount: 120) { panelFrame($0, portrait: nil) }

    // Remove source [1, 2). The retained 3 s are sampled at source 0.3, 0.9, 2.5, 3.1 and 3.7 s, so only 2.5 s
    // shows the head. Without the cut the samples are 0.4, 1.2, 2.0, 2.8 and 3.6 s, and none shows it.
    var grade = Grade()
    let first = grade.timeline.split(at: 1, sourceDuration: 4)
    let second = grade.timeline.split(at: 2, sourceDuration: 4)
    let middle = try #require(first)
    try #require(second != nil)
    let deleted = grade.timeline.delete(segmentID: middle, sourceDuration: 4)
    try #require(deleted)
    let cutTimes = sampledSourceTimes(grade, duration: 4), plainTimes = sampledSourceTimes(Grade(), duration: 4)
    #expect(cutTimes.filter { (2.35...2.65).contains($0) }.count == 1, "\(cutTimes)")
    #expect(plainTimes.allSatisfy { !(2.3...2.7).contains($0) }, "\(plainTimes)")

    // Honesty check: the head must be visible to Vision in the decoded frame Auto Frame samples, at its size.
    let engine = GradeEngine()
    let sampled = try await VideoScrubber(source: faceClip, longEdge: 512, input: .display).frame(at: 2.5, precision: .exact)
    let cues = FrameCues.detect(in: sampled.image, mode: .frame, context: engine.context)
    let heads = cues.faces + cues.people
    guard let head = heads.first else {
        Issue.record("Vision found no face or person in the fixture's 2.5 s frame, so head protection was not exercised.")
        return
    }
    #expect(head.maxX < 0.28, "the head should sit left of the panel: \(head)")

    // Control: with no head, every sampled frame agrees on the panel, a crop that would cut the head off.
    let plain = try #require(try await engine.frameAdvice(for: control, grade: grade, mode: .frame).suggestion,
                             "the control clip should be cropped to its panel")
    #expect(abs(plain.rectangle.minX - 0.30) < 0.02 && plain.rectangle.minX > head.maxX, "\(plain.rectangle)")

    // With the head in one sampled frame, the clip either keeps it or declines and says why.
    let corners = [CGPoint(x: head.minX, y: head.minY), CGPoint(x: head.maxX, y: head.minY),
                   CGPoint(x: head.minX, y: head.maxY), CGPoint(x: head.maxX, y: head.maxY)]
    for mode in [AutoFrameMode.frame, .auto] {
        let advice = try await engine.frameAdvice(for: faceClip, grade: grade, mode: mode)
        if let suggestion = advice.suggestion {
            #expect(GradeEngine.keepsHeads([corners], in: suggestion, sourceSize: CGSize(width: 512, height: 288)),
                    "\(mode): \(suggestion.rectangle) cuts the head at \(head)")
        } else {
            #expect(advice.summary.contains("face"), "\(mode): \(advice.summary)")
        }
        print("auto frame across a cut, \(mode): \(advice.summary)")
    }
}

// MARK: 3. Sampling time and cancellation at the app and CLI entry point

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameVideoSamplingIsBoundedAndCancelsPromptly() async throws {
    // 1280x720, 6 s, one key frame: every exact seek decodes from the start. The panel drifts, so frames disagree
    // and .auto also runs its level-only fallback over every sample: the most work one analysis does.
    let directory = try scratch("LuttyAutoFrameTiming")
    defer { try? FileManager.default.removeItem(at: directory) }
    let clip = directory.appending(path: "drift.mp4")
    let noise = try #require(CIFilter(name: "CIRandomGenerator")?.outputImage)
    try await writeClip(to: clip, width: 1280, height: 720, frameCount: 180, keyFrameInterval: 180) { index in
        let shift = CGFloat(index) * 2.5
        let texture = noise.transformed(by: CGAffineTransform(translationX: shift, y: 0))
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.3, kCIInputBrightnessKey: -0.35])
        return CIImage(color: .white).cropped(to: CGRect(x: 300 + shift, y: 120, width: 640, height: 480)).composited(over: texture)
    }
    let engine = GradeEngine()
    // The app runs the analysis detached and cancels it through a cancellation handler (WorkspaceFraming.runAutoFrame);
    // the CLI awaits the same call directly.
    func start() -> Task<FrameSuggestion?, Error> {
        Task {
            let analysis = Task.detached(priority: .userInitiated) { try await engine.suggestFrame(for: clip, grade: Grade(), mode: .auto) }
            return try await withTaskCancellationHandler { try await analysis.value } onCancel: { analysis.cancel() }
        }
    }
    let clock = ContinuousClock()
    let began = clock.now
    _ = try await start().value
    let whole = clock.now - began
    #expect(whole < .seconds(20), "one Auto Frame analysis took \(whole)")
    let seconds = Double(whole.components.seconds) + Double(whole.components.attoseconds) / 1e18

    var latencies: [String] = []
    for delay in [0.0, 0.05, 0.2, seconds * 0.5, seconds * 0.8] {
        let task = start()
        try await Task.sleep(for: .seconds(delay))
        let cancelled = clock.now
        task.cancel()
        let outcome = await task.result
        let latency = clock.now - cancelled
        latencies.append("\(String(format: "%.2f", delay)) s -> \(latency)")
        switch outcome {
        case .failure(let error): #expect(error is CancellationError, "after \(delay) s: \(error)")
        case .success:
            // Only acceptable if the analysis had already finished when it was cancelled.
            #expect(latency < .milliseconds(50), "a cancelled analysis after \(delay) s reported a result instead of throwing")
        }
        #expect(latency < .seconds(1), "cancelling after \(delay) s took \(latency)")
    }
    print("auto frame on 1280x720 6 s single-GOP: \(whole); cancellation latencies: \(latencies.joined(separator: ", "))")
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
