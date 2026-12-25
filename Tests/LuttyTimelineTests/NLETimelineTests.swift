import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyTimeline

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NLETimelineTests {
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
        #expect(SingleClipShotNaming.formatVolume(4.0) == "+4.0 dB")
        #expect(SingleClipShotNaming.formatVolume(-3.0) == "−3.0 dB")
        #expect(SingleClipShotNaming.formatVolume(0.0) == "0.0 dB")
        #expect(SingleClipShotNaming.formatVolume(-0.04) == "0.0 dB")
        let volumes = [4.0, -3.0, -3.0, 2.5]
        for (shot, gain) in zip(shots, volumes) {
            try #require(timeline.setShotVolume(segmentID: shot.id, gainDB: gain, sourceDuration: source) == true)
        }
        let shotsWithVolumes = timeline.segments(sourceDuration: source)

        // A head trim, two cut rolls and a tail trim leave every cut in place, so every transition and volume stays.
        let trims: [(shot: Int, edge: NLETrimEdge, delta: Double)] = [
            (0, .leading, 0.5), (1, .trailing, 0.5), (2, .leading, -0.5), (3, .trailing, -0.5),
        ]
        for trim in trims {
            let outcome = try #require(SingleClipTimelineOperations.trimEdge(
                timeline: timeline, segments: shotsWithVolumes, segmentID: shotsWithVolumes[trim.shot].id, edge: trim.edge,
                deltaSeconds: trim.delta, sourceDuration: 12))
            #expect(outcome.timeline.transitions == transitions, "shot \(trim.shot) \(trim.edge)")
            #expect(outcome.timeline.segments(sourceDuration: source).map(\.gainDB) == volumes, "shot \(trim.shot) \(trim.edge)")
        }

        // Removing a cut takes only that cut's own transition and keeps the left shot's volume.
        func removing(_ left: Int) throws -> SingleClipTimelineOperations.ActionOutcome {
            let join = "join:\(shotsWithVolumes[left].id.uuidString)->\(shotsWithVolumes[left + 1].id.uuidString)"
            return try #require(SingleClipTimelineOperations.removeCut(
                timeline: timeline, segments: shotsWithVolumes, joinID: join, sourceDuration: 12))
        }
        let sameVolumeHeal = try removing(1)
        #expect(sameVolumeHeal.timeline.transitions == transitions)
        #expect(sameVolumeHeal.timeline.segments(sourceDuration: source).map(\.gainDB) == [4.0, -3.0, 2.5])
        #expect(sameVolumeHeal.confirmation == "Removed cut between Shot 2 and Shot 3 — ⌘Z restores it.")

        let differingVolumeHeal = try removing(0)
        #expect(differingVolumeHeal.timeline.transitions == [transitions[1]])
        #expect(differingVolumeHeal.timeline.segments(sourceDuration: source).map(\.gainDB) == [4.0, -3.0, 2.5])
        #expect(differingVolumeHeal.confirmation == "Removed the cut. The shot uses Shot 1's volume, +4.0 dB — ⌘Z restores it.")

        // Shots that differ in speed, sound or ramp can't be joined.
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        func joining(_ edit: (inout TimelineEdits, _ left: UUID, _ right: UUID) -> Bool) throws -> [TimelineSegment]? {
            var edits = TimelineEdits()
            _ = edits.split(at: CMTime(value: 6, timescale: 1), sourceDuration: source)
            let ids = edits.segments(sourceDuration: source).map(\.id)
            let changed = edit(&edits, ids[0], ids[1])
            try #require(changed)
            return SingleClipTimelineOperations.removeCut(in: edits, afterSegmentID: ids[0], beforeSegmentID: ids[1],
                                                          sourceDuration: source)?.timeline.segments(sourceDuration: source)
        }
        #expect(try joining { edits, _, right in
            edits.setSpeed(segmentID: right, rate: double, sourceDuration: source)
        } == nil, "different speeds")
        #expect(try joining { edits, left, _ in
            edits.setSpeedRamp(segmentID: left, ramp: .easeIn(), sourceDuration: source)
        } == nil, "a ramp on one side")
        #expect(try joining { edits, left, right in
            edits.setSpeed(segmentID: left, rate: double, audioMode: .mute, sourceDuration: source)
                && edits.setSpeed(segmentID: right, rate: double, audioMode: .keepPitch, sourceDuration: source)
        } == nil, "different sound")
        let joined = try #require(try joining { edits, left, right in
            edits.setSpeed(segmentID: left, rate: double, sourceDuration: source)
                && edits.setSpeed(segmentID: right, rate: double, sourceDuration: source)
        })
        #expect(joined.count == 1 && abs(joined[0].end - 6) < 0.05)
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

        // 4. Between two shots, a trim moves the cut and the total stays 10 s.
        var timeline = TimelineEdits()
        let cut = timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source)
        try #require(cut != nil)
        let shots = timeline.segments(sourceDuration: source)
        let rolled = try #require(SingleClipTimelineOperations.trimEdge(
            timeline: timeline, segments: shots, segmentID: shots[0].id, edge: .trailing, deltaSeconds: 1, sourceDuration: 10
        )).timeline
        let rolledShots = rolled.segments(sourceDuration: source)
        try #require(rolledShots.count == 2)
        #expect(abs(rolledShots[0].end - 5) < 0.05 && abs(rolledShots[1].end - 10) < 0.05)
        let headTrimmed = try #require(SingleClipTimelineOperations.trimEdge(
            timeline: rolled, segments: rolledShots, segmentID: rolledShots[0].id, edge: .leading, deltaSeconds: 1, sourceDuration: 10))
        let trimmedEnd = try #require(headTrimmed.timeline.segments(sourceDuration: source).last).end
        #expect(abs(trimmedEnd - 9) < 0.05)

        // Closing the gap a shot left moves the next one to the start.
        var gapped = rolled
        gapped.rippleDelete = false
        let deleted = gapped.delete(segmentID: rolledShots[0].id, sourceDuration: 10)
        #expect(deleted)
        let gappedShots = gapped.segments(sourceDuration: source)
        let gap = try #require(gappedShots.first { $0.isGap })
        let closed = try #require(SingleClipTimelineOperations.closeGap(
            timeline: gapped, segments: gappedShots, gapSegmentID: gap.id, sourceDuration: 10))
        let closedShots = closed.timeline.segments(sourceDuration: source)
        #expect(closedShots.allSatisfy { !$0.isGap } && closedShots.count == 1 && abs(closedShots[0].end - 5) < 0.05)
    }
}
