import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineTimeMapTests {
    private static func seconds(_ value: Int64, scale: CMTimeScale = 600) -> CMTime {
        CMTime(value: value * Int64(scale), timescale: scale)
    }

    private static func fraction(_ numerator: Int64, _ denominator: Int32) -> CMTime {
        CMTime(value: numerator, timescale: denominator)
    }

    @Test func clipsAtHalfUnitAndDoubleSpeedUseExactRationalArithmetic() throws {
        let sourceDuration = Self.seconds(12)
        var edits = TimelineEdits()
        let splitAt4 = edits.split(at: Self.seconds(4), sourceDuration: sourceDuration)
        let secondID = try #require(splitAt4)
        let splitAt8 = edits.split(at: Self.seconds(8), sourceDuration: sourceDuration)
        let thirdID = try #require(splitAt8)
        let firstID = try #require(edits.segments(sourceDuration: sourceDuration).first?.id)

        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let setFirst = edits.setSpeed(segmentID: firstID, rate: half, sourceDuration: sourceDuration)
        let setThird = edits.setSpeed(segmentID: thirdID, rate: double, sourceDuration: sourceDuration)
        #expect(setFirst)
        #expect(setThird)

        // Seg 0 (0.5x): source [0, 4) -> edited [0, 8)
        // Seg 1 (1.0x): source [4, 8) -> edited [8, 12)
        // Seg 2 (2.0x): source [8, 12) -> edited [12, 14)
        let map = edits.timeMap(sourceDuration: sourceDuration, conformedFrameRate: .rate24)
        #expect(map.editedDuration == Self.seconds(14))
        #expect(map.conformedFrameRate == .rate24)

        let s0 = try #require(map.primarySample(atEditedTime: Self.seconds(3)))
        #expect(s0.segmentID == firstID)
        #expect(s0.kind == .clip)
        #expect(s0.sourceTime == Self.fraction(3, 2))
        #expect(s0.instantaneousRate == 0.5)
        #expect(s0.weight == 1.0)

        let s1 = try #require(map.primarySample(atEditedTime: Self.seconds(10)))
        #expect(s1.segmentID == secondID)
        #expect(s1.kind == .clip)
        #expect(s1.sourceTime == Self.seconds(6))
        #expect(s1.instantaneousRate == 1.0)

        let s2 = try #require(map.primarySample(atEditedTime: Self.seconds(13)))
        #expect(s2.segmentID == thirdID)
        #expect(s2.kind == .clip)
        #expect(s2.sourceTime == Self.seconds(10))
        #expect(s2.instantaneousRate == 2.0)

        // Exact rational inverse lookups.
        #expect(map.editedTimes(forSourceTime: Self.fraction(3, 2)) == [Self.seconds(3)])
        #expect(map.editedTimes(forSourceTime: Self.seconds(6)) == [Self.seconds(10)])
        #expect(map.editedTimes(forSourceTime: Self.seconds(10)) == [Self.seconds(13)])
        #expect(map.editedTimes(forSourceTime: Self.seconds(12)) == [Self.seconds(14)])

        // Continuous source range spanning all three speed sections merges into one edited range.
        let visible = map.visibleEditedRanges(
            forSourceRange: CMTimeRange(start: Self.seconds(2), duration: Self.seconds(8))
        )
        #expect(visible.count == 1)
        #expect(visible[0].start == Self.seconds(4))
        #expect(visible[0].end == Self.seconds(13))
    }

    @Test func freezeFramesExposeZeroRateAndMultipleEditedTimesForHeldSource() throws {
        let sourceDuration = Self.seconds(10)
        var edits = TimelineEdits()
        let insertedFreeze = edits.insertFreezeFrame(
            at: Self.seconds(4),
            duration: Self.seconds(2),
            sourceDuration: sourceDuration
        )
        let freezeID = try #require(insertedFreeze)

        // Seg 0 (clip):   edited [0, 4),  source [0, 4)
        // Seg 1 (freeze): edited [4, 6),  source [4, 4]
        // Seg 2 (clip):   edited [6, 12), source [4, 10)
        let map = edits.timeMap(sourceDuration: sourceDuration)
        #expect(map.editedDuration == Self.seconds(12))

        let duringFreeze = try #require(map.primarySample(atEditedTime: Self.seconds(5)))
        #expect(duringFreeze.segmentID == freezeID)
        #expect(duringFreeze.kind == .freeze)
        #expect(duringFreeze.sourceTime == Self.seconds(4))
        #expect(duringFreeze.instantaneousRate == 0)
        #expect(duringFreeze.weight == 1.0)

        // Join at 6s belongs to the resumed clip, not the freeze.
        let afterFreeze = try #require(map.primarySample(atEditedTime: Self.seconds(6)))
        #expect(afterFreeze.kind == .clip)
        #expect(afterFreeze.sourceTime == Self.seconds(4))
        #expect(afterFreeze.instantaneousRate == 1.0)

        // Held source frame 4s appears at both freeze start (4s) and resumed clip start (6s).
        #expect(map.editedTimes(forSourceTime: Self.seconds(4)) == [Self.seconds(4), Self.seconds(6)])

        // Source range [2, 7) includes the freeze of 4s seamlessly as [2, 9).
        let spanning = map.visibleEditedRanges(
            forSourceRange: CMTimeRange(start: Self.seconds(2), duration: Self.seconds(5))
        )
        #expect(spanning.count == 1)
        #expect(spanning[0].start == Self.seconds(2))
        #expect(spanning[0].end == Self.seconds(9))

        // Source range [0, 4) stops before the freeze (half-open upper bound excludes 4s).
        let beforeOnly = map.visibleEditedRanges(
            forSourceRange: CMTimeRange(start: .zero, duration: Self.seconds(4))
        )
        #expect(beforeOnly.count == 1)
        #expect(beforeOnly[0].start == .zero)
        #expect(beforeOnly[0].end == Self.seconds(4))
    }

    @Test func gapsReturnNoBranchesAndSplitVisibleRanges() throws {
        let sourceDuration = Self.seconds(12)
        var edits = TimelineEdits()
        let splitAt3 = edits.split(at: Self.seconds(3), sourceDuration: sourceDuration)
        let middleID = try #require(splitAt3)
        let splitAt7 = edits.split(at: Self.seconds(7), sourceDuration: sourceDuration)
        _ = try #require(splitAt7)
        edits.rippleDelete = false
        let deleted = edits.delete(segmentID: middleID, sourceDuration: sourceDuration.seconds)
        #expect(deleted)

        let map = edits.timeMap(sourceDuration: sourceDuration)
        #expect(map.editedDuration == Self.seconds(12))

        // Gap [3, 7) yields 0 branches and nil primarySample.
        #expect(map.samples(atEditedTime: Self.seconds(3)).isEmpty)
        #expect(map.samples(atEditedTime: Self.seconds(5)).isEmpty)
        #expect(map.primarySample(atEditedTime: Self.seconds(5)) == nil)

        // Boundary 7s begins the trailing clip.
        let resumed = try #require(map.primarySample(atEditedTime: Self.seconds(7)))
        #expect(resumed.kind == .clip)
        #expect(resumed.sourceTime == Self.seconds(7))

        // Source times inside the gap have no edited times.
        #expect(map.editedTimes(forSourceTime: Self.seconds(5)).isEmpty)

        // Source range [2, 9) splits into [2, 3) and [7, 9).
        let fragments = map.visibleEditedRanges(
            forSourceRange: CMTimeRange(start: Self.seconds(2), duration: Self.seconds(7))
        )
        #expect(fragments.count == 2)
        #expect(fragments[0].start == Self.seconds(2))
        #expect(fragments[0].end == Self.seconds(3))
        #expect(fragments[1].start == Self.seconds(7))
        #expect(fragments[1].end == Self.seconds(9))
    }

    @Test func repeatedSegmentsReturnMultipleEditedTimesAndFragments() throws {
        let copyA = UUID()
        let copyB = UUID()
        let segments = [
            TimelineSegment(
                id: copyA,
                kind: .clip,
                startTime: .zero,
                endTime: Self.seconds(5),
                sourceStartTime: .zero,
                sourceEndTime: Self.seconds(5)
            ),
            TimelineSegment(
                id: copyB,
                kind: .clip,
                startTime: Self.seconds(5),
                endTime: Self.seconds(10),
                sourceStartTime: .zero,
                sourceEndTime: Self.seconds(5)
            ),
        ]
        let map = TimelineTimeMap(segments: segments, sourceDuration: Self.seconds(5))
        #expect(map.editedDuration == Self.seconds(10))

        #expect(map.editedTimes(forSourceTime: Self.seconds(2)) == [Self.seconds(2), Self.seconds(7)])

        let fragments = map.visibleEditedRanges(
            forSourceRange: CMTimeRange(start: Self.seconds(1), duration: Self.seconds(2))
        )
        #expect(fragments.count == 2)
        #expect(fragments[0].start == Self.seconds(1) && fragments[0].end == Self.seconds(3))
        #expect(fragments[1].start == Self.seconds(6) && fragments[1].end == Self.seconds(8))

        // Remapping from the second repeated segment stays anchored to `copyB` when `copyA` trims.
        let updatedSegments = [
            TimelineSegment(
                id: copyA,
                kind: .clip,
                startTime: .zero,
                endTime: Self.seconds(4),
                sourceStartTime: Self.seconds(1),
                sourceEndTime: Self.seconds(5)
            ),
            TimelineSegment(
                id: copyB,
                kind: .clip,
                startTime: Self.seconds(4),
                endTime: Self.seconds(9),
                sourceStartTime: .zero,
                sourceEndTime: Self.seconds(5)
            ),
        ]
        let updatedMap = TimelineTimeMap(segments: updatedSegments, sourceDuration: Self.seconds(5))
        #expect(map.remapEditedTime(Self.seconds(7), to: updatedMap) == Self.seconds(6))
    }

    @Test func crossfadeOverlapSplitsWeightsAndIncomingWinsMidpointTie() throws {
        let outgoingID = UUID()
        let incomingID = UUID()
        // Outgoing [0, 6) overlaps incoming [4, 10) across [4, 6).
        let segments = [
            TimelineSegment(
                id: outgoingID,
                kind: .clip,
                startTime: .zero,
                endTime: Self.seconds(6),
                sourceStartTime: .zero,
                sourceEndTime: Self.seconds(6)
            ),
            TimelineSegment(
                id: incomingID,
                kind: .clip,
                startTime: Self.seconds(4),
                endTime: Self.seconds(10),
                sourceStartTime: Self.seconds(10),
                sourceEndTime: Self.seconds(16)
            ),
        ]
        let map = TimelineTimeMap(segments: segments, sourceDuration: Self.seconds(16))

        // Before midpoint (4.5s -> progress 0.25): outgoing dominates.
        let early = map.samples(atEditedTime: Self.fraction(9, 2))
        #expect(early.count == 2)
        #expect(abs(early[0].weight + early[1].weight - 1.0) < 1e-12)
        #expect(abs(early[0].weight - 0.75) < 1e-12)
        #expect(abs(early[1].weight - 0.25) < 1e-12)
        #expect(map.primarySample(atEditedTime: Self.fraction(9, 2))?.segmentID == outgoingID)

        // Exact midpoint (5s -> progress 0.5): incoming branch wins ties.
        let mid = map.samples(atEditedTime: Self.seconds(5))
        #expect(mid.count == 2)
        #expect(abs(mid[0].weight - 0.5) < 1e-12)
        #expect(abs(mid[1].weight - 0.5) < 1e-12)
        #expect(map.primarySample(atEditedTime: Self.seconds(5))?.segmentID == incomingID)

        // After midpoint (5.5s -> progress 0.75): incoming dominates.
        #expect(map.primarySample(atEditedTime: Self.fraction(11, 2))?.segmentID == incomingID)
    }

    @Test func remapEditedTimeTracksSourceAcrossRippleDeleteSpeedAndFreeze() throws {
        let sourceDuration = Self.seconds(12)
        var original = TimelineEdits()
        let splitMid = original.split(at: Self.seconds(3), sourceDuration: sourceDuration)
        let midID = try #require(splitMid)
        let splitTail = original.split(at: Self.seconds(7), sourceDuration: sourceDuration)
        let tailID = try #require(splitTail)
        let beforeMap = original.timeMap(sourceDuration: sourceDuration)

        // Ripple-delete [3, 7) and speed up tail [7, 12) to 2x.
        var edited = original
        let rippleDeleted = edited.delete(segmentID: midID, sourceDuration: sourceDuration.seconds)
        #expect(rippleDeleted)
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let spedUp = edited.setSpeed(segmentID: tailID, rate: doubleRate, sourceDuration: sourceDuration)
        #expect(spedUp)
        let afterMap = edited.timeMap(sourceDuration: sourceDuration)

        // Source 2s stays at edited 2s.
        #expect(beforeMap.remapEditedTime(Self.seconds(2), to: afterMap) == Self.seconds(2))
        // Source 5s was deleted -> nil.
        #expect(beforeMap.remapEditedTime(Self.seconds(5), to: afterMap) == nil)
        // Source 9s was at edited 9s, now sits at 3 + (9 - 7)/2 = 4s.
        #expect(beforeMap.remapEditedTime(Self.seconds(9), to: afterMap) == Self.seconds(4))
        // Terminal end 12s maps to new edited duration 3 + 5/2 = 5.5s.
        #expect(beforeMap.remapEditedTime(Self.seconds(12), to: afterMap) == Self.fraction(11, 2))

        // Ripple-deleted source range [2, 9) must stay split into two fragments [2, 3) and [3, 4).
        let splitFragments = afterMap.visibleEditedRanges(
            forSourceRange: CMTimeRange(start: Self.seconds(2), duration: Self.seconds(7))
        )
        #expect(splitFragments.count == 2)
        #expect(splitFragments[0].start == Self.seconds(2) && splitFragments[0].end == Self.seconds(3))
        #expect(splitFragments[1].start == Self.seconds(3) && splitFragments[1].end == Self.seconds(4))

        // Remapping from a gap always returns nil.
        var gapped = original
        gapped.rippleDelete = false
        let gapDeleted = gapped.delete(segmentID: midID, sourceDuration: sourceDuration.seconds)
        #expect(gapDeleted)
        let gapMap = gapped.timeMap(sourceDuration: sourceDuration)
        #expect(gapMap.remapEditedTime(Self.seconds(5), to: beforeMap) == nil)
    }

    @Test func boundariesOutOfRangeAndConformedFrameGrid() throws {
        let empty = TimelineTimeMap(segments: [], sourceDuration: .zero)
        #expect(empty.editedDuration == .zero)
        #expect(empty.samples(atEditedTime: .zero).isEmpty)
        #expect(empty.primarySample(atEditedTime: .zero) == nil)
        #expect(empty.editedTimes(forSourceTime: .zero).isEmpty)
        #expect(empty.visibleEditedRanges(forSourceRange: CMTimeRange(start: .zero, duration: Self.seconds(1))).isEmpty)

        // Trailing gap ends timeline with nil primarySample at editedDuration.
        let sourceDuration = Self.seconds(6)
        var edits = TimelineEdits()
        let splitTail = edits.split(at: Self.seconds(3), sourceDuration: sourceDuration)
        let tailID = try #require(splitTail)
        edits.rippleDelete = false
        let tailDeleted = edits.delete(segmentID: tailID, sourceDuration: sourceDuration.seconds)
        #expect(tailDeleted)

        let map = edits.timeMap(sourceDuration: sourceDuration, conformedFrameRate: .ntsc23_976)
        #expect(map.primarySample(atEditedTime: .zero)?.sourceTime == .zero)
        #expect(map.primarySample(atEditedTime: Self.seconds(6)) == nil)
        #expect(map.samples(atEditedTime: CMTime(value: -1, timescale: 600)).isEmpty)
        #expect(map.samples(atEditedTime: Self.seconds(7)).isEmpty)
        #expect(map.samples(atEditedTime: .invalid).isEmpty)
        #expect(map.samples(atEditedTime: .indefinite).isEmpty)
        #expect(map.samples(atEditedTime: .positiveInfinity).isEmpty)
        #expect(map.editedTimes(forSourceTime: .invalid).isEmpty)
        #expect(map.visibleEditedRanges(forSourceRange: .invalid).isEmpty)
        #expect(map.visibleEditedRanges(forSourceRange: CMTimeRange(start: .zero, duration: .zero)).isEmpty)

        // Exact rational NTSC 23.976 fps grid round-trip.
        let frame10 = try #require(map.editedTime(forFrameIndex: 10))
        #expect(frame10 == CMTime(value: 10_010, timescale: 24_000))
        #expect(map.frameIndex(atEditedTime: frame10) == 10)
        #expect(map.editedTime(forFrameIndex: -1) == nil)
        #expect(map.frameIndex(atEditedTime: Self.seconds(7)) == nil)
    }
}
