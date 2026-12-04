import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

private let canvas = CGRect(x: 0, y: 0, width: 120, height: 100)
private let background = CIImage(color: .black).cropped(to: canvas)

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameAlignsToAnAsymmetricInternalFrame() throws {
    let panel = CGRect(x: 14, y: 8, width: 87, height: 69)
    let image = CIImage(color: .white).cropped(to: panel).composited(over: background)
    let suggestion = try #require(GradeEngine().suggestFrame(for: image, grade: Grade()))
    // The wording may change; what was done, and where, may not.
    #expect(suggestion.steps == [.frame])
    #expect(abs(suggestion.rectangle.minY - 0.08) < 0.015)
    #expect(abs(suggestion.rectangle.maxY - 0.77) < 0.015)
    #expect(abs(suggestion.rectangle.minX - 14/120) < 0.015)
    #expect(abs(suggestion.rectangle.maxX - 101/120) < 0.015)
    #expect(suggestion.geometry.isIdentity)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameLevelsTiltedEdges() throws {
    let panel = CIImage(color: .white).cropped(to: CGRect(x: 20, y: 14, width: 80, height: 65))
        .transformed(by: CGAffineTransform(rotationAngle: 5 * .pi / 180))
    let suggestion = try #require(GradeEngine().suggestFrame(for: panel.composited(over: background), grade: Grade()))
    #expect(suggestion.steps.first == .level || suggestion.steps.first == .frame)
    #expect(abs(suggestion.geometry.straighten + 5) <= 1)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameComposesAroundSmallOffCentreDetailAndRespectsRatio() throws {
    let subject = CGRect(x: 13, y: 12, width: 12, height: 12)
    let image = CIImage(color: .white).cropped(to: subject).composited(over: background)
    var grade = Grade()
    grade.crop = .square
    let suggestion = try #require(GradeEngine().suggestFrame(for: image, grade: grade))
    #expect(suggestion.steps.contains(.compose))
    #expect(suggestion.geometry.isIdentity)
    #expect(abs(suggestion.rectangle.width * 120 - suggestion.rectangle.height * 100) < 0.1)
    #expect(suggestion.rectangle.contains(CGPoint(x: subject.midX/120, y: subject.midY/100)))
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameLeavesAFeaturelessImageAlone() {
    #expect(GradeEngine().suggestFrame(for: background, grade: Grade()) == nil)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameCanUseASingleBoundary() throws {
    let image = CIImage(color: .white).cropped(to: CGRect(x: 18, y: 0, width: 102, height: 100))
        .composited(over: background)
    let proposal = try #require(GradeEngine().suggestFrame(for: image, grade: Grade(), mode: .frame))
    #expect(proposal.steps == [.frame])
    #expect(proposal.geometry.isIdentity)
    #expect(abs(proposal.rectangle.minX - 0.15) < 0.015)
    #expect(proposal.rectangle.maxX == 1)
    #expect(proposal.rectangle.height == 1)
}

// MARK: Heads, clip consensus and cancellation. These supply their own cues, so they do not run Vision.

/// A tilted white panel on black with some detail, the cue Auto Frame levels against.
private func tiltedPanel(degrees: Double) -> CIImage {
    let panel = CIImage(color: .white).cropped(to: CGRect(x: 20, y: 14, width: 80, height: 65))
        .transformed(by: CGAffineTransform(translationX: -60, y: -50))
        .transformed(by: CGAffineTransform(rotationAngle: degrees * .pi / 180))
        .transformed(by: CGAffineTransform(translationX: 60, y: 50))
    let dot = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2)).cropped(to: CGRect(x: 52, y: 40, width: 10, height: 10))
    return dot.composited(over: panel).composited(over: background).cropped(to: canvas)
}

/// The head box Auto Frame derives from a face, in a suggestion's own canvas.
private func headBox(face: CGRect, in suggestion: FrameSuggestion, size: CGSize) -> CGRect {
    let head = CGRect(x: face.minX - 0.15 * face.width, y: face.minY - 0.15 * face.height,
                      width: 1.3 * face.width, height: 1.6 * face.height).intersection(CropGeometry.full)
    let model = PictureFraming(source: CGRect(origin: .zero, size: size), geometry: suggestion.geometry)
    let points = [CGPoint(x: head.minX, y: head.minY), CGPoint(x: head.maxX, y: head.minY),
                  CGPoint(x: head.minX, y: head.maxY), CGPoint(x: head.maxX, y: head.maxY)]
        .map { model.normalizedPoint(forSource: $0) }
    let xs = points.map(\.x), ys = points.map(\.y)
    return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        .intersection(CropGeometry.full)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoFrameNeverDeliversACropThatCutsOffAHead() {
    // The aspect is locked to another shape than the drawn rectangle, as after a recipe changes the aspect, so the
    // trim to the locked aspect comes after the steps checked their heads. The panel is tilted 5°, so levelling
    // turns the picture and its crop must stay inside it.
    let engine = GradeEngine()
    let image = tiltedPanel(degrees: 5)
    let shapes: [FrameCrop] = [.square, .vertical, .wide]
    // Near a side, so trimming the levelled crop about its centre to the locked shape cuts the head: a side face
    // for 1:1 and 9:16, a top or bottom face for 16:9. A crop of that shape that keeps the head still fits.
    let reachable = [CGRect(x: 0.12, y: 0.42, width: 0.1, height: 0.12), CGRect(x: 0.78, y: 0.42, width: 0.1, height: 0.12),
                     CGRect(x: 0.45, y: 0.70, width: 0.1, height: 0.12), CGRect(x: 0.45, y: 0.14, width: 0.1, height: 0.12)]
    // At a side, where no crop inside the picture levelled by 5° can hold the head.
    let unreachable = [CGRect(x: 0.02, y: 0.42, width: 0.1, height: 0.12), CGRect(x: 0.86, y: 0.42, width: 0.1, height: 0.12),
                       CGRect(x: 0.45, y: 0.82, width: 0.1, height: 0.12), CGRect(x: 0.45, y: 0.04, width: 0.1, height: 0.12)]
    var checked = 0
    for face in reachable + unreachable {
        for mode in [AutoFrameMode.auto, .level, .compose] {
            for shape in shapes {
                var grade = Grade()
                grade.crop = shape
                grade.cropRectangle = CropGeometry.full
                let advice = engine.frameAdvice(for: image, grade: grade, mode: mode,
                                                cues: FrameCues(horizonTilt: 5, faces: [face]))
                #expect(advice.protectedHeads.count == 1)
                let canReach = reachable.contains(face)
                if mode == .level {
                    // Levelling keeps a head it can reach, and declines rather than cut one it cannot.
                    #expect((advice.suggestion != nil) == canReach, "level \(shape) at \(face): \(advice.summary)")
                }
                guard let suggestion = advice.suggestion else { continue }
                checked += 1
                let head = headBox(face: face, in: suggestion, size: advice.sourceSize)
                #expect(suggestion.rectangle.insetBy(dx: -1e-6, dy: -1e-6).contains(head),
                        "\(mode) \(shape) cut the head at \(face)")
                // Keeping the head must not cost the locked shape.
                let canvas = PictureFraming(source: CGRect(origin: .zero, size: advice.sourceSize), geometry: suggestion.geometry).canvas
                let aspect = suggestion.rectangle.width * canvas.width / (suggestion.rectangle.height * canvas.height)
                #expect(abs(aspect / (shape.ratio ?? aspect) - 1) < 0.02, "\(mode) \(shape) at \(face) is \(aspect):1")
            }
        }
    }
    // The invariant must have been exercised, not only met by declining everything.
    #expect(checked >= reachable.count * shapes.count)
}

/// A white panel on black with perfectly sharp, square edges, as a rendered mat, slide or letterbox has.
private func sharpPanel(_ panel: CGRect) -> CIImage {
    CIImage(color: .white).cropped(to: panel).composited(over: background)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoFrameKeepsASharpSquareBorderSquare() throws {
    // Every tilt within about a degree piles a perfectly sharp straight edge into the same projection bins with the
    // same weight. Taking the first of those tied tilts once rotated these by 1.3°, and stopped a single black bar
    // from standing alone as a border. Measured lines only, so Vision cannot change the answer.
    let panels = [CGRect(x: 14, y: 8, width: 87, height: 69), CGRect(x: 13, y: 7, width: 88, height: 70),
                  CGRect(x: 15, y: 9, width: 86, height: 68),
                  // A single bar on either side, and a letterbox.
                  CGRect(x: 40, y: 0, width: 80, height: 100), CGRect(x: 0, y: 0, width: 101, height: 100),
                  CGRect(x: 0, y: 12, width: 120, height: 76)]
    for panel in panels {
        let advice = GradeEngine().frameAdvice(for: sharpPanel(panel), grade: Grade(), mode: .frame, cues: FrameCues.none)
        let suggestion = try #require(advice.suggestion, "\(panel): \(advice.summary)")
        #expect(suggestion.steps == [.frame])
        #expect(suggestion.geometry.isIdentity, "\(panel) turned by \(suggestion.geometry.straighten)°")
        // Each found side sits just inside its edge. A side at the frame's own edge stays there.
        let target = CGRect(x: panel.minX / 120, y: panel.minY / 100, width: panel.width / 120, height: panel.height / 100)
        let rect = suggestion.rectangle
        #expect(abs(rect.minX - target.minX) < 0.01 && abs(rect.maxX - target.maxX) < 0.01, "\(panel) gave \(rect)")
        #expect(abs(rect.minY - target.minY) < 0.01 && abs(rect.maxY - target.maxY) < 0.01, "\(panel) gave \(rect)")
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoFrameProtectsTheHeadOfSomeoneFacingAway() {
    // Every mode asks Vision for people, so a figure without a visible face still protects its head.
    for mode in AutoFrameMode.allCases {
        #expect(FrameCues.detections(for: mode).contains(.people))
        #expect(FrameCues.detections(for: mode).contains(.faces))
    }
    #expect(FrameCues.detections(for: .level).contains(.horizon))
    var grade = Grade()
    grade.crop = .square
    grade.cropRectangle = CropGeometry.full
    let person = CGRect(x: 0.0, y: 0.1, width: 0.2, height: 0.8)
    let advice = GradeEngine().frameAdvice(for: tiltedPanel(degrees: 5), grade: grade, mode: .level,
                                           cues: FrameCues(horizonTilt: 5, people: [person]))
    #expect(advice.protectedHeads.count == 1)
    if let suggestion = advice.suggestion {
        #expect(GradeEngine.keepsHeads(advice.protectedHeads, in: suggestion, sourceSize: advice.sourceSize))
    }
}

private func proposal(_ rect: CGRect, straighten: Double = 0) -> FrameSuggestion {
    var geometry = PictureGeometry()
    geometry.straighten = straighten
    return FrameSuggestion(geometry: geometry, rectangle: rect, reason: "Levelled", steps: [.level])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func clipConsensusKeepsAHeadSeenInJustOneSampledFrame() {
    let size = CGSize(width: 120, height: 100)
    let crop = CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8)
    let agreeing = (0..<4).map { _ in FrameAdvice(suggestion: proposal(crop), summary: "", sourceSize: size) }
    // The fifth frame saw a face at the left edge and so suggested nothing.
    let edgeHead = [CGPoint(x: 0.02, y: 0.4), CGPoint(x: 0.12, y: 0.4), CGPoint(x: 0.02, y: 0.55), CGPoint(x: 0.12, y: 0.55)]
    let refusing = FrameAdvice(suggestion: nil, summary: "", sourceSize: size, protectedHeads: [edgeHead])
    let outcome = GradeEngine.clipConsensus(agreeing + [refusing], sourceSize: size)
    #expect(outcome.suggestion == nil)
    #expect(outcome.cutsHead)
    #expect(outcome.agreeing == 4)

    // A head the agreed crop keeps does not stand in the way, and the count says how many frames agreed.
    let keptHead = [CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.5, y: 0.4), CGPoint(x: 0.4, y: 0.55), CGPoint(x: 0.5, y: 0.55)]
    let keeping = FrameAdvice(suggestion: nil, summary: "", sourceSize: size, protectedHeads: [keptHead])
    let kept = GradeEngine.clipConsensus(agreeing + [keeping], sourceSize: size)
    #expect(kept.suggestion?.rectangle == crop)
    #expect(kept.agreeing == 4)
    #expect(!kept.cutsHead)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func clipConsensusCountsUnreadableFramesAgainstAgreement() {
    let size = CGSize(width: 120, height: 100)
    let crop = CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8)
    let vote = FrameAdvice(suggestion: proposal(crop), summary: "", sourceSize: size)
    // Three agreeing frames out of five sampled are not four fifths, even when the other two could not be read.
    #expect(GradeEngine.clipConsensus([vote, vote, vote, nil, nil], sourceSize: size).suggestion == nil)
    #expect(GradeEngine.clipConsensus([vote, vote, vote, vote, nil], sourceSize: size).suggestion != nil)
    // One readable frame alone cannot speak for five.
    #expect(GradeEngine.clipConsensus([vote, nil, nil, nil, nil], sourceSize: size).suggestion == nil)
    #expect(GradeEngine.clipConsensus([vote], sourceSize: size).suggestion != nil)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoFrameThrowsWhenCancelledInsteadOfReportingNoChange() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAutoFrameCancel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = GradeEngine()
    let file = try saveTiltedPanel(in: directory, engine: engine)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await engine.frameAdvice(for: file, grade: Grade(), mode: .auto)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func enhanceUsesNativeFramingAndLoudness() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyEnhance-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = GradeEngine()
    let analyzers = Enhance.Analyzers.live(engine: engine)
    let photo = try saveTiltedPanel(in: directory, engine: engine)

    let framed = try await Enhance.run(Grade(), source: photo, options: .init(steps: [.frame]), analyzers: analyzers)
    #expect(framed.outcomes.first?.state == .applied)
    #expect(abs(framed.after.geometry.straighten + 5) <= 1)
    #expect(framed.after.cropRectangle != nil)

    let clip = try await makeAudioClip(in: directory, name: "quiet", seconds: 1) { frame, _ in
        Float(0.01 * sin(2 * .pi * 997 * Double(frame) / 48_000))
    }
    var grade = Grade()
    grade.audio.trebleDB = -1
    let enhanced = try await Enhance.run(grade, source: clip, options: .init(steps: [.audio]), analyzers: analyzers)
    #expect(enhanced.outcomes.first?.state == .applied)
    #expect(enhanced.after.audio.normalizeLoudness)
    #expect(enhanced.after.audio.loudnessTarget == nil)
    #expect(enhanced.after.audio.trebleDB == -1)
}

private func saveTiltedPanel(in directory: URL, engine: GradeEngine) throws -> URL {
    let file = directory.appending(path: "panel.png")
    let image = try #require(engine.context.createCGImage(tiltedPanel(degrees: 5), from: canvas, format: .RGBA8,
                                                          colorSpace: GradeEngine.sRGB))
    let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return file
}
