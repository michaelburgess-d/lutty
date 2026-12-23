import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

private let canvas = CGRect(x: 0, y: 0, width: 120, height: 100)
private let background = CIImage(color: .black).cropped(to: canvas)

// These tests supply their own cues, so they do not run Vision.

/// A tilted white panel on black with some detail, the cue Auto Frame levels against.
private func tiltedPanel(degrees: Double) -> CIImage {
    let panel = CIImage(color: .white).cropped(to: CGRect(x: 20, y: 14, width: 80, height: 65))
        .transformed(by: CGAffineTransform(translationX: -60, y: -50))
        .transformed(by: CGAffineTransform(rotationAngle: degrees * .pi / 180))
        .transformed(by: CGAffineTransform(translationX: 60, y: 50))
    let dot = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2)).cropped(to: CGRect(x: 52, y: 40, width: 10, height: 10))
    return dot.composited(over: panel).composited(over: background).cropped(to: canvas)
}

/// Where part of the source lands in a suggestion's own canvas.
private func placed(_ area: CGRect, in suggestion: FrameSuggestion, size: CGSize) -> CGRect {
    let model = PictureFraming(source: CGRect(origin: .zero, size: size), geometry: suggestion.geometry)
    let points = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY),
                  CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.maxX, y: area.maxY)]
        .map { model.normalizedPoint(forSource: $0) }
    let xs = points.map(\.x), ys = points.map(\.y)
    return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        .intersection(CropGeometry.full)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func autoFrameNeverDeliversACropThatCutsOffAHead() throws {
    // The aspect is locked to another shape than the drawn rectangle, as after a recipe changes the aspect, so the
    // trim to the locked aspect comes after the steps checked their heads. The panel is tilted 5°, so levelling
    // turns the picture and its crop must stay inside it.
    let engine = GradeEngine()
    let image = tiltedPanel(degrees: 5)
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
            for shape: FrameCrop in face.midX > 0.3 && face.midX < 0.7 ? [.wide] : [.square, .vertical] {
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
                // A face box runs from brow to chin, so the head reaches well above it.
                let head = placed(CGRect(x: face.minX - 0.15 * face.width, y: face.minY - 0.15 * face.height,
                                         width: 1.3 * face.width, height: 1.6 * face.height).intersection(CropGeometry.full),
                                  in: suggestion, size: advice.sourceSize)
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
    #expect(checked > 6)

    // Someone facing away has no face to find, so every mode also looks for people, whose heads count too.
    for mode in AutoFrameMode.allCases {
        #expect(FrameCues.detections(for: mode).isSuperset(of: [.people, .faces]), "\(mode)")
    }
    let figure = CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.6)
    for shape: FrameCrop in [.square, .vertical, .wide] {
        var grade = Grade()
        grade.crop = shape
        grade.cropRectangle = CropGeometry.full
        let advice = engine.frameAdvice(for: image, grade: grade, mode: .level,
                                        cues: FrameCues(horizonTilt: 5, people: [figure]))
        #expect(advice.protectedHeads.count == 1)
        let suggestion = try #require(advice.suggestion, "\(shape): \(advice.summary)")
        // The top eighth of a figure, in the middle third of its width.
        let head = placed(CGRect(x: figure.minX + figure.width / 3, y: figure.maxY - figure.height / 8,
                                 width: figure.width / 3, height: figure.height / 8), in: suggestion, size: advice.sourceSize)
        #expect(suggestion.rectangle.insetBy(dx: -1e-6, dy: -1e-6).contains(head), "\(shape) cut the figure's head")
    }
    shapeCropsKeepPeopleWhole()
}

/// What Style & Send puts on a whole set at once: a crop that cuts a face there would go out unseen.
private func shapeCropsKeepPeopleWhole() {
    let size = CGSize(width: 300, height: 200)
    func subjects(_ faces: [CGRect], turned: Int = 0) -> CropSubjects {
        var geometry = PictureGeometry()
        geometry.quarterTurns = turned
        return CropSubjects(FrameCues(faces: faces), geometry: geometry, size: size)
    }
    let left = CGRect(x: 0.06, y: 0.5, width: 0.08, height: 0.12), beside = CGRect(x: 0.2, y: 0.5, width: 0.08, height: 0.12)
    let right = CGRect(x: 0.86, y: 0.5, width: 0.08, height: 0.12), distant = CGRect(x: 0.7, y: 0.5, width: 0.02, height: 0.03)
    for crop in FinishCrop.allCases {
        guard let aspect = crop.shape.ratio else { continue }
        // Faces beside each other fit in every shape, also at the edge. A face far away in the background decides nothing.
        let pair = subjects([left, beside, distant]), area = pair.crop(aspect: aspect)
        #expect(!pair.cutsFace(in: area), "\(crop) cut a face")
        #expect(area.height == 1 && abs(area.width * 300 / 200 - aspect) < 0.01, "\(crop) is not the largest of its shape: \(area)")
        // Two at opposite edges do not. One of them stays whole, and the photo is one to check.
        let apart = subjects([left, right]), narrow = apart.crop(aspect: aspect)
        #expect(apart.cutsFace(in: narrow) && [left, right].contains { narrow.contains($0) }, "\(crop)")
        // Turned a quarter, the same picture is 200 by 300.
        let upright = subjects([left], turned: 1).crop(aspect: 1)
        #expect(upright.width == 1 && abs(upright.height - 2.0 / 3) < 0.01)
    }
    // A crop the person moved is as they want it, and Lutty does not complain about it.
    var grade = FinishEdit(crop: .portrait).applied(to: Grade(), subjects: subjects([left, right]))
    #expect(grade.cropCutsFace(subjects([left, right])))
    grade.cropRectangle = CGRect(x: 0.3, y: 0, width: 0.8 / 1.5, height: 1)
    #expect(!grade.cropCutsFace(subjects([left, right])))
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

    // Frames that could not be read count against agreement: three of five is not four fifths, and one readable
    // frame cannot speak for five.
    let vote = agreeing[0]
    for (votes, agrees) in [([vote, vote, vote, nil, nil], false), ([vote, vote, vote, vote, nil], true),
                            ([vote, nil, nil, nil, nil], false), ([vote], true)] {
        #expect((GradeEngine.clipConsensus(votes, sourceSize: size).suggestion != nil) == agrees, "\(votes.map { $0 != nil })")
    }
}
