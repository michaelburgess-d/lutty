import CoreMedia
import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineEditsTests {
    @Test func timelineSplitsMapToSourceAfterRippleDeletion() throws {
        let sourceDuration = 12.0
        var edits = TimelineEdits()
        #expect(edits.rippleDelete)
        let splitAtThree = edits.split(at: 3, sourceDuration: sourceDuration)
        let middle = try #require(splitAtThree)
        let splitAtSeven = edits.split(at: 7, sourceDuration: sourceDuration)
        let last = try #require(splitAtSeven)

        // With closing off, the middle shot leaves a gap that can't be cut or deleted again.
        var gapped = edits
        gapped.rippleDelete = false
        let gapCreated = gapped.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(gapCreated)
        #expect(gapped.duration(sourceDuration: sourceDuration) == 12)
        #expect(gapped.isGap(at: 3, sourceDuration: sourceDuration))
        #expect(gapped.sourceTime(at: 5, sourceDuration: sourceDuration) == nil)
        #expect(gapped.sourceTime(at: 7, sourceDuration: sourceDuration) == 7)
        let splitInGap = gapped.split(at: 5, sourceDuration: sourceDuration)
        #expect(splitInGap == nil)
        let deletedAgain = gapped.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(!deletedAgain)
        gapped.rippleDelete = true
        let gapClosed = gapped.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(gapClosed)

        let deleted = edits.delete(segmentID: middle, sourceDuration: sourceDuration)
        #expect(deleted)
        for closed in [edits, gapped] {
            #expect(closed.segments(sourceDuration: sourceDuration).last?.id == last)
            #expect(closed.duration(sourceDuration: sourceDuration) == 8)
            #expect(closed.sourceTime(at: 3, sourceDuration: sourceDuration) == 7)
            #expect(closed.sourceTime(at: 8, sourceDuration: sourceDuration) == 12)
            #expect(closed.editedTime(forSourceTime: 8, sourceDuration: sourceDuration) == 4)
            #expect(closed.editedTime(forSourceTime: 4, sourceDuration: sourceDuration) == nil)
        }
        let existingCut = edits.split(at: 3, sourceDuration: sourceDuration)
        #expect(existingCut == nil)

        let splitAfterRipple = edits.split(at: 4, sourceDuration: sourceDuration)
        let next = try #require(splitAfterRipple)
        #expect(edits.segments(sourceDuration: sourceDuration).last?.sourceStart == 8)
        #expect(edits.segments(sourceDuration: sourceDuration).last?.id == next)
        let encoded = try JSONEncoder().encode(edits)
        #expect(try JSONDecoder().decode(TimelineEdits.self, from: encoded) == edits)
    }

    @Test(arguments: [TimelineEdits.TrimSide.start, .end], [true, false])
    func trimToPlayheadDropsOneSideAndKeepsTheTransitionIntoTheShot(side: TimelineEdits.TrimSide, ripple: Bool) throws {
        var timeline = TimelineEdits()
        timeline.rippleDelete = ripple
        for time in [2.0, 4.0] {
            let cut = timeline.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        let shots = timeline.segments(sourceDuration: 6.0)
        timeline.setTransition(TimelineTransition(incomingSectionID: shots[1].id, kind: .wipe, duration: 0.3,
                                                  audioSplitOffset: -0.2))
        timeline.setTransition(TimelineTransition(incomingSectionID: shots[2].id, kind: .dipBlack, duration: 0.4))
        let split = timeline.split(at: 3.0, sourceDuration: 6.0)
        let cut = try #require(split)
        let trimmed = timeline.dropShotPart(side, atCut: cut, sourceDuration: 6.0)
        let kept = try #require(trimmed)

        let segments = timeline.segments(sourceDuration: 6.0)
        #expect(segments.filter { $0.isGap }.count == (ripple ? 0 : 1))
        #expect(abs(timeline.duration(sourceDuration: 6.0) - (ripple ? 5 : 6)) < 0.01)
        let shot = try #require(segments.first { $0.id == kept })
        let start = side == .start && !ripple ? 3.0 : 2.0
        #expect(abs(shot.start - start) < 0.01 && abs(shot.end - start - 1) < 0.01)
        #expect(abs(shot.sourceStart - (side == .start ? 3 : 2)) < 0.01)

        // A gap has no cut for a transition to play on.
        let into = timeline.transition(forIncomingSectionID: kept)
        if side == .end || ripple {
            #expect(into?.kind == .wipe && into?.duration == 0.3 && into?.audioSplitOffset == -0.2)
        } else {
            #expect(into == nil)
        }
        let next = timeline.transition(forIncomingSectionID: shots[2].id)
        if side == .start || ripple {
            #expect(next?.kind == .dipBlack)
        } else {
            #expect(next == nil)
        }
    }

    @Test func keepOnlyMomentsCutsExactlyTheRest() throws {
        func seconds(_ value: Double) -> CMTime { TimelineEdits.roundedTime(value) }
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

        // Unsorted, overlapping, and out-of-bounds ranges are clamped, sorted, and merged.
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

        // Freeze frame at the start of a retained span is preserved; freeze outside retained span is dropped.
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

        // Automation replays it on a timeline that already has a shot removed, at the start or in the middle.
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

        // The kept parts keep their speed, and the scope chooses which moments count.
        func moment(_ start: Double, _ end: Double, _ state: Moment.State) throws -> Moment {
            try Moment(sourceTime: seconds(start + 1), sourceStart: seconds(start), sourceEnd: seconds(end),
                       origin: state == .kept ? .user : .auto, score: 1, reasons: [.manual], state: state)
        }
        let kept = try moment(2, 5, .kept), suggested = try moment(10, 14, .suggested)
        #expect(TimelineEdits.sourceRanges(for: [kept, suggested], scope: .kept).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [kept, suggested], scope: .all).count == 2)
        #expect(TimelineEdits.sourceRanges(for: [kept, suggested], scope: .auto).count == 1)
        #expect(TimelineEdits.sourceRanges(for: [suggested], scope: .auto).count == 1)
        var retimed = TimelineEdits()
        let whole = try #require(retimed.segments(sourceDuration: duration).first).id
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let hurried = retimed.setSpeed(segmentID: whole, rate: double, sourceDuration: duration)
        let cut = retimed.keepOnlyMoments([kept, suggested], scope: .all, sourceDuration: duration)
        #expect(hurried && cut)
        #expect(shapes(retimed, duration: duration) == [
            SegmentShape(kind: .clip, sourceStart: 2, sourceEnd: 5), SegmentShape(kind: .clip, sourceStart: 10, sourceEnd: 14),
        ])
        let retimedShots = retimed.segments(sourceDuration: duration)
        #expect(retimedShots.allSatisfy { $0.rationalRate == double } && abs((retimedShots.last?.end ?? 0) - 3.5) < 1e-6)
        let cutAgain = retimed.keepOnlyMoments([kept, suggested], scope: .all, sourceDuration: duration)
        var untouched = TimelineEdits()
        let cutToNothing = untouched.keepOnly(sourceRanges: [], sourceDuration: duration)
        #expect(!cutAgain && !cutToNothing && !untouched.hasEdits)
    }

    @Test func deleteActsOnWhateverIsSelected() {
        func segment(_ kind: TimelineSegment.Kind, from start: Double) -> TimelineSegment {
            let start = CMTime(seconds: start, preferredTimescale: 600)
            let end = start + CMTime(value: 1, timescale: 1)
            return TimelineSegment(kind: kind, startTime: start, endTime: end, sourceStartTime: start, sourceEndTime: end)
        }
        let first = segment(.clip, from: 0), second = segment(.clip, from: 1)
        let freeze = segment(.freeze, from: 2), gap = segment(.gap, from: 3)
        let title = UUID(), effect = UUID()
        func target(_ selection: TimelineSelection) -> TimelineDeleteTarget? {
            TimelineDeleteTarget.resolve(selection, segments: [first, second, freeze, gap], titles: [title], effects: [effect])
        }
        #expect(target(TimelineSelection(shot: second.id)) == .shot(second.id))
        #expect(target(TimelineSelection(shot: freeze.id)) == .freeze(freeze.id))
        #expect(target(TimelineSelection(shot: gap.id)) == .gap(gap.id))
        #expect(target(TimelineSelection(title: title)) == .title(title))
        #expect(target(TimelineSelection(effect: effect)) == .effect(effect))
        #expect(target(TimelineSelection(cut: second.sectionID)) == .cut(second.sectionID))
    }
}
