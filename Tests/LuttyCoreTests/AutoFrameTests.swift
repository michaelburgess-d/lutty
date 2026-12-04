import CoreImage
import Testing
@testable import LuttyCore

private let canvas = CGRect(x: 0, y: 0, width: 120, height: 100)
private let background = CIImage(color: .black).cropped(to: canvas)

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameAlignsToAnAsymmetricInternalFrame() throws {
    let panel = CGRect(x: 14, y: 8, width: 87, height: 69)
    let image = CIImage(color: .white).cropped(to: panel).composited(over: background)
    let suggestion = try #require(GradeEngine().suggestFrame(for: image, grade: Grade()))
    #expect(suggestion.reason == "Internal frame")
    #expect(abs(suggestion.rectangle.minY - 0.08) < 0.015)
    #expect(abs(suggestion.rectangle.maxY - 0.77) < 0.015)
    #expect(abs(suggestion.rectangle.minX - 14/120) < 0.015)
    #expect(suggestion.geometry.isIdentity)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameLevelsTiltedEdges() throws {
    let panel = CIImage(color: .white).cropped(to: CGRect(x: 20, y: 14, width: 80, height: 65))
        .transformed(by: CGAffineTransform(rotationAngle: 5 * .pi / 180))
    let suggestion = try #require(GradeEngine().suggestFrame(for: panel.composited(over: background), grade: Grade()))
    #expect(abs(suggestion.geometry.straighten + 5) <= 1)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func autoFrameComposesAroundSmallOffCentreDetailAndRespectsRatio() throws {
    let subject = CGRect(x: 13, y: 12, width: 12, height: 12)
    let image = CIImage(color: .white).cropped(to: subject).composited(over: background)
    var grade = Grade()
    grade.crop = .square
    let suggestion = try #require(GradeEngine().suggestFrame(for: image, grade: grade))
    #expect(suggestion.reason == "Composition")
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
    #expect(proposal.reason == "Aligned to interior edge")
    #expect(abs(proposal.rectangle.minX - 0.15) < 0.015)
    #expect(proposal.rectangle.maxX == 1)
    #expect(proposal.rectangle.height == 1)
}
