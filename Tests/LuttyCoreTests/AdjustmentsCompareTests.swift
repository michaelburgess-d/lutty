import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AdjustmentsCompareTests {
    /// The parts of an edit that Adjustments and its Before/After could touch.
    private func expectSame(_ grade: Grade, _ other: Grade, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(grade.picture == other.picture, sourceLocation: sourceLocation)
        #expect(grade.shotGrades == other.shotGrades, sourceLocation: sourceLocation)
        #expect(grade.shotMatch == other.shotMatch, sourceLocation: sourceLocation)
        #expect(grade.autoMode == other.autoMode, sourceLocation: sourceLocation)
        #expect(grade.autoAdjustment == other.autoAdjustment, sourceLocation: sourceLocation)
    }

    @Test func normaliseIsNotAnAdjustment() {
        var grade = Grade()
        grade.autoMode = .auto
        grade.autoAdjustment = AutoAdjustment(mode: .auto, scope: .still, sampleCount: 64, exposureStops: 0.5)
        #expect(!EditState.hasAdjustmentsEdits(grade))
        // Before/After for Adjustments leaves the correction from Input Profile on.
        expectSame(EditState.bypassingAdjustments(grade), grade)
    }

    @Test func effectsFromOtherSectionsDontCount() {
        var grade = Grade()
        grade.picture.depth = DepthAdjustments(blur: LensBlurSettings(amount: 0.6))
        grade.picture.motionBlur = 0.4
        grade.picture.temporalNoiseReduction = true
        #expect(!EditState.hasAdjustmentsEdits(grade))
        expectSame(EditState.bypassingAdjustments(grade), grade)
    }

    @Test func aChangedValueCountsAndIsLeftOut() {
        var grade = Grade()
        grade.picture.motionBlur = 0.4
        let without = grade
        grade.picture.exposure = 1
        #expect(EditState.hasAdjustmentsEdits(grade))
        expectSame(EditState.bypassingAdjustments(grade), without)
    }
}
