import CoreGraphics
import CoreMedia
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyTimeline
@testable import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NLETimelineTests {
    // MARK: - Plan 62 UX Overhaul (UX-080, UX-083, UX-084, UX-087, UX-091, UX-283)

    @Test func singleClipTimelineOperationsTrimRollHealAndCloseGap() throws {
        var timeline = TimelineEdits()
        let source = CMTime(value: 10, timescale: 1)
        let splitID = timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source)
        #expect(splitID != nil)
        let initialSegs = timeline.segments(sourceDuration: source)
        #expect(initialSegs.count == 2)

        // 1. Interior cut roll: dragging Shot 1's trailing edge by +1.0 s moves cut from 4 s -> 5 s, preserving 10 s total.
        let rolled = try #require(
            SingleClipTimelineOperations.trimEdge(
                timeline: timeline,
                segments: initialSegs,
                segmentID: initialSegs[0].id,
                edge: .trailing,
                deltaSeconds: 1.0,
                sourceDuration: 10.0
            )
        )
        let rolledSegs = rolled.timeline.segments(sourceDuration: source)
        #expect(rolledSegs.count == 2)
        #expect(abs(rolledSegs[0].end - 5.0) < 0.05)
        #expect(abs((rolledSegs.last?.end ?? 0) - 10.0) < 0.05)

        // 2. Outer head trim: trimming Shot 1's leading edge by +1.0 s trims 1 s off the head.
        let headTrimmed = try #require(
            SingleClipTimelineOperations.trimEdge(
                timeline: rolled.timeline,
                segments: rolledSegs,
                segmentID: rolledSegs[0].id,
                edge: .leading,
                deltaSeconds: 1.0,
                sourceDuration: 10.0
            )
        )
        let headSegs = headTrimmed.timeline.segments(sourceDuration: source)
        #expect(abs((headSegs.last?.end ?? 0) - 9.0) < 0.05)

        // 3. Remove Cut heals contiguous join between Shot 1 and Shot 2.
        let joinID = "join:\(rolledSegs[0].id.uuidString)->\(rolledSegs[1].id.uuidString)"
        let healed = try #require(
            SingleClipTimelineOperations.removeCut(
                timeline: rolled.timeline,
                segments: rolledSegs,
                joinID: joinID,
                sourceDuration: 10.0
            )
        )
        let healedSegs = healed.timeline.segments(sourceDuration: source)
        #expect(healedSegs.count == 1)
        #expect(abs(healedSegs[0].end - 10.0) < 0.05)

        // 4. Retained gap + Close Gap (`UX-087`): delete Shot 1 with rippleDelete == false, then closeGap.
        var gapped = rolled.timeline
        gapped.rippleDelete = false
        let deleted = gapped.delete(segmentID: rolledSegs[0].id, sourceDuration: 10.0)
        #expect(deleted)
        let gappedSegs = gapped.segments(sourceDuration: source)
        let gapSeg = try #require(gappedSegs.first { $0.isGap })
        let closed = try #require(
            SingleClipTimelineOperations.closeGap(
                timeline: gapped,
                segments: gappedSegs,
                gapSegmentID: gapSeg.id,
                sourceDuration: 10.0
            )
        )
        let closedSegs = closed.timeline.segments(sourceDuration: source)
        #expect(closedSegs.allSatisfy { !$0.isGap })
        #expect(abs((closedSegs.last?.end ?? 0) - 5.0) < 0.05)
    }

    @Test func trimmingAndRemovingCutsKeepTheOtherTransitions() throws {
        let source = CMTime(value: 12, timescale: 1)
        var timeline = TimelineEdits()
        for cut in [3, 6, 9] {
            _ = timeline.split(at: CMTime(value: CMTimeValue(cut), timescale: 1), sourceDuration: source)
        }
        let shots = timeline.segments(sourceDuration: source)
        try #require(shots.count == 4)
        let transitions = [1, 3].map {
            TimelineTransition(incomingSectionID: shots[$0].sectionID, duration: 0.4, audioSplitOffset: -0.2)
        }
        timeline.transitions = transitions

        // A head trim, two cut rolls and a tail trim leave every cut in place, so every transition stays.
        let trims: [(shot: Int, edge: NLETrimEdge, delta: Double)] = [
            (0, .leading, 0.5), (1, .trailing, 0.5), (2, .leading, -0.5), (3, .trailing, -0.5),
        ]
        for trim in trims {
            let outcome = try #require(SingleClipTimelineOperations.trimEdge(
                timeline: timeline, segments: shots, segmentID: shots[trim.shot].id, edge: trim.edge,
                deltaSeconds: trim.delta, sourceDuration: 12))
            #expect(outcome.timeline.transitions == transitions, "shot \(trim.shot) \(trim.edge)")
        }

        // Removing a cut takes only that cut's own transition.
        func removing(_ left: Int) throws -> [TimelineTransition] {
            let join = "join:\(shots[left].id.uuidString)->\(shots[left + 1].id.uuidString)"
            return try #require(SingleClipTimelineOperations.removeCut(
                timeline: timeline, segments: shots, joinID: join, sourceDuration: 12)).timeline.transitions
        }
        #expect(try removing(1) == transitions)
        #expect(try removing(0) == [transitions[1]])
    }

    @Test func trimEdgePreservesOppositeDispositionSpansAndProtectsAttachedFreeze() throws {
        let source = CMTime(value: 10, timescale: 1)

        // 1. Leading trim inward with rippleDelete=true next to a retained "gap" span preserves the gap
        //    and removes ONLY the newly trimmed delta.
        var leadingGapTimeline = TimelineEdits()
        leadingGapTimeline.rippleDelete = false
        let initialSeg = try #require(leadingGapTimeline.segments(sourceDuration: source).first)
        let afterGapHead = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: leadingGapTimeline,
                segmentID: initialSeg.id,
                edge: .leading,
                deltaSeconds: 2.0,
                sourceDuration: source,
                rippleDelete: false
            )
        )
        let gapHeadSegs = afterGapHead.timeline.segments(sourceDuration: source)
        #expect(gapHeadSegs.count == 2)
        #expect(gapHeadSegs[0].isGap && abs(gapHeadSegs[0].end - 2.0) < 0.05)
        #expect(gapHeadSegs[1].kind == .clip && abs(gapHeadSegs[1].sourceStart - 2.0) < 0.05)

        // Now trim the clip's leading edge inward by +1.0 s with rippleDelete=true ("remove").
        // Existing [0..2] gap MUST remain a 2.0 s gap, while [2..3] is ripple-removed (total edited = 9.0 s).
        let afterOppositeLeading = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: afterGapHead.timeline,
                segmentID: gapHeadSegs[1].id,
                edge: .leading,
                deltaSeconds: 1.0,
                sourceDuration: source,
                rippleDelete: true
            )
        )
        let oppLeadSegs = afterOppositeLeading.timeline.segments(sourceDuration: source)
        #expect(oppLeadSegs.count == 2)
        #expect(oppLeadSegs[0].isGap && abs((oppLeadSegs[0].end - oppLeadSegs[0].start) - 2.0) < 0.05)
        #expect(oppLeadSegs[1].kind == .clip && abs(oppLeadSegs[1].sourceStart - 3.0) < 0.05)
        #expect(abs((oppLeadSegs.last?.end ?? 0) - 9.0) < 0.05)

        // Outward untrim (-0.5 s) into an existing gap with rippleDelete=true preserves the remaining gap.
        let afterUntrimGap = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: afterGapHead.timeline,
                segmentID: gapHeadSegs[1].id,
                edge: .leading,
                deltaSeconds: -0.5,
                sourceDuration: source,
                rippleDelete: true
            )
        )
        let untrimGapSegs = afterUntrimGap.timeline.segments(sourceDuration: source)
        #expect(untrimGapSegs.count == 2)
        #expect(untrimGapSegs[0].isGap && abs((untrimGapSegs[0].end - untrimGapSegs[0].start) - 1.5) < 0.05)

        // 2. Trailing trim inward with rippleDelete=false ("gap") next to a ripple-removed tail preserves
        //    the existing removed tail and inserts a gap ONLY for the newly trimmed delta.
        var trailingRemovedTimeline = TimelineEdits()
        trailingRemovedTimeline.rippleDelete = true
        let tailInitSeg = try #require(trailingRemovedTimeline.segments(sourceDuration: source).first)
        let afterRemovedTail = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: trailingRemovedTimeline,
                segmentID: tailInitSeg.id,
                edge: .trailing,
                deltaSeconds: -2.0,
                sourceDuration: source,
                rippleDelete: true
            )
        )
        let remTailSegs = afterRemovedTail.timeline.segments(sourceDuration: source)
        #expect(remTailSegs.count == 1 && abs(remTailSegs[0].end - 8.0) < 0.05)

        let afterOppositeTrailing = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: afterRemovedTail.timeline,
                segmentID: remTailSegs[0].id,
                edge: .trailing,
                deltaSeconds: -1.0,
                sourceDuration: source,
                rippleDelete: false
            )
        )
        let oppTailSegs = afterOppositeTrailing.timeline.segments(sourceDuration: source)
        #expect(oppTailSegs.count == 2)
        #expect(oppTailSegs[0].kind == .clip && abs(oppTailSegs[0].end - 7.0) < 0.05)
        #expect(oppTailSegs[1].isGap && abs((oppTailSegs[1].end - oppTailSegs[1].start) - 1.0) < 0.05)
        #expect(abs((oppTailSegs.last?.end ?? 0) - 8.0) < 0.05)

        // 3. Leading trim on a section carrying an attached freeze frame (`holdID != nil`) is rejected.
        var freezeTimeline = TimelineEdits()
        let freezeID = freezeTimeline.insertFreezeFrame(
            at: CMTime(value: 4, timescale: 1),
            duration: CMTime(value: 2, timescale: 1),
            sourceDuration: source
        )
        #expect(freezeID != nil)
        let freezeSegs = freezeTimeline.segments(sourceDuration: source)
        let postFreezeClip = try #require(freezeSegs.last { $0.kind == .clip })
        let rejected = SingleClipTimelineOperations.trimEdge(
            in: freezeTimeline,
            segmentID: postFreezeClip.id,
            edge: .leading,
            deltaSeconds: 0.5,
            sourceDuration: source,
            rippleDelete: true
        )
        #expect(rejected == nil)
    }

    @Test func removeCutRejectsMismatchedSpeedAudioOrRamp() throws {
        let source = CMTime(value: 10, timescale: 1)

        // 1. Mismatched speed (2x vs 1x) must be rejected.
        var speedTimeline = TimelineEdits()
        _ = speedTimeline.split(at: CMTime(value: 5, timescale: 1), sourceDuration: source)
        let speedSegs = speedTimeline.segments(sourceDuration: source)
        #expect(speedSegs.count == 2)
        let setRight2x = speedTimeline.setSpeed(
            segmentID: speedSegs[1].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            sourceDuration: source
        )
        #expect(setRight2x)
        let updatedSpeedSegs = speedTimeline.segments(sourceDuration: source)
        #expect(
            SingleClipTimelineOperations.removeCut(
                in: speedTimeline,
                afterSegmentID: updatedSpeedSegs[0].id,
                beforeSegmentID: updatedSpeedSegs[1].id,
                sourceDuration: source
            ) == nil
        )

        // Matching speed (2x and 2x) heals cleanly and preserves total duration.
        let setLeft2x = speedTimeline.setSpeed(
            segmentID: updatedSpeedSegs[0].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            sourceDuration: source
        )
        #expect(setLeft2x)
        let matchedSegs = speedTimeline.segments(sourceDuration: source)
        let healedMatched = try #require(
            SingleClipTimelineOperations.removeCut(
                in: speedTimeline,
                afterSegmentID: matchedSegs[0].id,
                beforeSegmentID: matchedSegs[1].id,
                sourceDuration: source
            )
        )
        let healedMatchedSegs = healedMatched.timeline.segments(sourceDuration: source)
        #expect(healedMatchedSegs.count == 1)
        #expect(abs(healedMatchedSegs[0].end - 5.0) < 0.05)

        // 2. Speed ramp on either side must be rejected (even if both sides have a ramp).
        var rampTimeline = TimelineEdits()
        _ = rampTimeline.split(at: CMTime(value: 5, timescale: 1), sourceDuration: source)
        let rampSegs = rampTimeline.segments(sourceDuration: source)
        let setRamp = rampTimeline.setSpeedRamp(segmentID: rampSegs[0].id, ramp: .easeIn(), sourceDuration: source)
        #expect(setRamp)
        let rampedSegs = rampTimeline.segments(sourceDuration: source)
        #expect(
            SingleClipTimelineOperations.removeCut(
                in: rampTimeline,
                afterSegmentID: rampedSegs[0].id,
                beforeSegmentID: rampedSegs[1].id,
                sourceDuration: source
            ) == nil
        )

        // 3. Mismatched audioMode (.mute vs .keepPitch) must be rejected.
        var audioTimeline = TimelineEdits()
        _ = audioTimeline.split(at: CMTime(value: 5, timescale: 1), sourceDuration: source)
        let audioSegs = audioTimeline.segments(sourceDuration: source)
        let setLeftMute = audioTimeline.setSpeed(
            segmentID: audioSegs[0].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            audioMode: .mute,
            sourceDuration: source
        )
        #expect(setLeftMute)
        let setRightKeepPitch = audioTimeline.setSpeed(
            segmentID: audioSegs[1].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            audioMode: .keepPitch,
            sourceDuration: source
        )
        #expect(setRightKeepPitch)
        let mismatchedAudioSegs = audioTimeline.segments(sourceDuration: source)
        #expect(
            SingleClipTimelineOperations.removeCut(
                in: audioTimeline,
                afterSegmentID: mismatchedAudioSegs[0].id,
                beforeSegmentID: mismatchedAudioSegs[1].id,
                sourceDuration: source
            ) == nil
        )
    }
}
