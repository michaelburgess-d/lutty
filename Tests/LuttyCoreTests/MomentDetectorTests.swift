import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MomentDetectorTests {
    private func seconds(_ value: Double) -> CMTime {
        TimelineEdits.roundedTime(value)
    }

    @Test func timelineKeepOnlyMomentsHandlesScopesPreservesSpeedAndGuardsNoOp() throws {
        let duration = CMTime(value: 20, timescale: 1)
        let keptMoment = try Moment(
            sourceTime: seconds(3),
            sourceStart: seconds(2),
            sourceEnd: seconds(5),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept
        )
        let suggestedMoment = try Moment(
            sourceTime: seconds(12),
            sourceStart: seconds(10),
            sourceEnd: seconds(14),
            origin: .auto,
            score: 0.75,
            reasons: [.speech],
            state: .suggested
        )

        // Scope selection rules:
        #expect(TimelineEdits.sourceRanges(for: [keptMoment, suggestedMoment], scope: .kept).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [keptMoment, suggestedMoment], scope: .all).count == 2)
        #expect(TimelineEdits.sourceRanges(for: [keptMoment, suggestedMoment], scope: .auto).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [suggestedMoment], scope: .auto).count == 1)

        // Preserve speed rate inside retained spans!
        var retimed = TimelineEdits()
        let initialID = try #require(retimed.segments(sourceDuration: duration).first?.id)
        let twoX = try #require(RationalRate(numerator: 2, denominator: 1))
        let speedApplied = retimed.setSpeed(segmentID: initialID, rate: twoX, sourceDuration: duration)
        #expect(speedApplied)

        let changed = retimed.keepOnlyMoments([keptMoment, suggestedMoment], scope: .all, sourceDuration: duration)
        #expect(changed)
        let segs = retimed.segments(sourceDuration: duration)
        #expect(segs.count == 2)
        #expect(segs[0].sourceStart == 2 && segs[0].sourceEnd == 5 && segs[0].rationalRate == twoX)
        #expect(segs[1].sourceStart == 10 && segs[1].sourceEnd == 14 && segs[1].rationalRate == twoX)
        // Edited duration: (3 s + 4 s) / 2x = 3.5 s.
        #expect(abs((segs.last?.end ?? 0) - 3.5) < 1e-6)

        // Calling keepOnly again with the exact same ranges is a no-op.
        let changedAgain = retimed.keepOnlyMoments([keptMoment, suggestedMoment], scope: .all, sourceDuration: duration)
        #expect(!changedAgain)

        // Empty moments is a no-op.
        var fresh = TimelineEdits()
        let emptyChanged = fresh.keepOnly(sourceRanges: [], sourceDuration: duration)
        #expect(!emptyChanged)
        #expect(!fresh.hasEdits)
    }

    @Test func keepOnlyHandlesUnsortedOverlappingOOBFreezesAndPreCutAutomationReplay() throws {
        struct SegmentShape: Equatable {
            let kind: TimelineSegment.Kind
            let sourceStart: Double
            let sourceEnd: Double
        }
        func shapes(_ timeline: TimelineEdits, duration: CMTime) -> [SegmentShape] {
            timeline.segments(sourceDuration: duration).map {
                SegmentShape(kind: $0.kind, sourceStart: $0.sourceStart, sourceEnd: $0.sourceEnd)
            }
        }

        let duration = CMTime(value: 20, timescale: 1)

        // 1. Unsorted, overlapping, and out-of-bounds ranges are clamped, sorted, and merged.
        var unsortedTL = TimelineEdits()
        let changed = unsortedTL.keepOnly(sourceRanges: [
            seconds(14)..<seconds(25),
            seconds(-2)..<seconds(1),
            seconds(6)..<seconds(9),
            seconds(4)..<seconds(7),
        ], sourceDuration: duration)
        #expect(changed)
        let mergedSegs = unsortedTL.segments(sourceDuration: duration)
        #expect(mergedSegs.count == 3)
        #expect(mergedSegs[0].sourceStart == 0 && mergedSegs[0].sourceEnd == 1)
        #expect(mergedSegs[1].sourceStart == 4 && mergedSegs[1].sourceEnd == 9)
        #expect(mergedSegs[2].sourceStart == 14 && mergedSegs[2].sourceEnd == 20)

        // 2. Freeze frame at the start of a retained span is preserved; freeze outside retained span is dropped.
        var freezeTL = TimelineEdits()
        let f1 = freezeTL.insertFreezeFrame(at: seconds(2), duration: seconds(1), sourceDuration: duration)
        let f2 = freezeTL.insertFreezeFrame(at: seconds(5), duration: seconds(1), sourceDuration: duration)
        #expect(f1 != nil && f2 != nil)
        let keptFreeze = freezeTL.keepOnly(sourceRanges: [seconds(5)..<seconds(10)], sourceDuration: duration)
        #expect(keptFreeze)
        let freezeSegs = freezeTL.segments(sourceDuration: duration)
        #expect(freezeSegs.count == 2)
        #expect(freezeSegs[0].kind == .freeze && freezeSegs[0].sourceStart == 5)
        #expect(freezeSegs[1].kind == .clip && freezeSegs[1].sourceStart == 5 && freezeSegs[1].sourceEnd == 10)

        // 3. R7: keepOnly + automationChange + applyAutomationChange round-trip on pre-cut timelines
        // (both leading .remove -> .keep and middle .keep -> .remove -> .keep).
        var leadingRemoved = TimelineEdits()
        let leadSplit = leadingRemoved.split(at: seconds(4), sourceDuration: duration)
        _ = try #require(leadSplit)
        let leadID = try #require(leadingRemoved.segments(sourceDuration: duration).first?.id)
        let deletedLead = leadingRemoved.delete(segmentID: leadID, sourceDuration: duration.seconds)
        #expect(deletedLead)
        var afterLeading = leadingRemoved
        let keptLeading = afterLeading.keepOnly(sourceRanges: [seconds(10)..<seconds(14)], sourceDuration: duration)
        #expect(keptLeading)
        let leadChange = try #require(afterLeading.automationChange(from: leadingRemoved, resetCuts: false))
        var replayedLeading = leadingRemoved
        try replayedLeading.applyAutomationChange(leadChange, sourceDuration: duration.seconds)
        #expect(shapes(replayedLeading, duration: duration) == shapes(afterLeading, duration: duration))

        var middleRemoved = TimelineEdits()
        let midCutOpt = middleRemoved.split(at: seconds(4), sourceDuration: duration)
        let midCut = try #require(midCutOpt)
        let midCut2 = middleRemoved.split(at: seconds(8), sourceDuration: duration)
        _ = try #require(midCut2)
        let deletedMid = middleRemoved.delete(segmentID: midCut, sourceDuration: duration.seconds)
        #expect(deletedMid)
        var afterMiddle = middleRemoved
        let keptMiddle = afterMiddle.keepOnly(sourceRanges: [seconds(10)..<seconds(14)], sourceDuration: duration)
        #expect(keptMiddle)
        let midChange = try #require(afterMiddle.automationChange(from: middleRemoved, resetCuts: false))
        var replayedMiddle = middleRemoved
        try replayedMiddle.applyAutomationChange(midChange, sourceDuration: duration.seconds)
        #expect(shapes(replayedMiddle, duration: duration) == shapes(afterMiddle, duration: duration))
    }
}
