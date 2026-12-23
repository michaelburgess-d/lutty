import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineTimeMapTests {
    private func t(_ value: Int64, _ timescale: Int32 = 1) -> CMTime { CMTime(value: value, timescale: timescale) }

    private struct Sample: Equatable {
        var kind: TimelineSegment.Kind
        var source: CMTime
        var rate: Double
    }

    /// Checks a map's three lookups. `samples` gives the picture at an edited time, nil in a gap or outside the
    /// timeline. `places` gives every edited time of a source time. `ranges` gives the edited ranges of a source range.
    private func expect(_ map: TimelineTimeMap, _ name: String, samples: [(CMTime, Sample?)],
                        places: [(CMTime, [CMTime])], ranges: [(CMTimeRange, [CMTimeRange])],
                        sourceLocation: SourceLocation = #_sourceLocation) {
        for (time, expected) in samples {
            let branches = map.samples(atEditedTime: time)
            #expect(branches.map { Sample(kind: $0.kind, source: $0.sourceTime, rate: $0.instantaneousRate) }
                == (expected.map { [$0] } ?? []), "\(name) at \(time.seconds) s", sourceLocation: sourceLocation)
            #expect(branches.allSatisfy { $0.weight == 1 }, sourceLocation: sourceLocation)
            #expect(map.primarySample(atEditedTime: time)?.sourceTime == expected?.source,
                    "\(name) at \(time.seconds) s", sourceLocation: sourceLocation)
        }
        for (source, expected) in places {
            #expect(map.editedTimes(forSourceTime: source) == expected, "\(name), source \(source.seconds) s",
                    sourceLocation: sourceLocation)
        }
        for (range, expected) in ranges {
            #expect(map.visibleEditedRanges(forSourceRange: range) == expected,
                    "\(name), source \(range.start.seconds)–\(range.end.seconds) s", sourceLocation: sourceLocation)
        }
    }

    private func range(_ start: CMTime, _ end: CMTime) -> CMTimeRange { CMTimeRange(start: start, end: end) }

    @Test func speedsFreezesAndGapsMapToExactTimes() throws {
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))

        // Edited 0–8 s at half speed, 8–12 s at normal speed and 12–14 s at double speed.
        var speeds = TimelineEdits()
        let second = speeds.split(at: t(4), sourceDuration: t(12))
        let third = speeds.split(at: t(8), sourceDuration: t(12))
        let first = try #require(speeds.segments(sourceDuration: t(12)).first).id
        let slowed = speeds.setSpeed(segmentID: first, rate: half, sourceDuration: t(12))
        let hurried = speeds.setSpeed(segmentID: try #require(third), rate: double, sourceDuration: t(12))
        try #require(second != nil && slowed && hurried)
        let speedMap = speeds.timeMap(sourceDuration: t(12), conformedFrameRate: .rate24)
        #expect(speedMap.editedDuration == t(14) && speedMap.conformedFrameRate == .rate24)
        expect(speedMap, "speeds", samples: [
            (t(3), Sample(kind: .clip, source: t(3, 2), rate: 0.5)),
            (t(10), Sample(kind: .clip, source: t(6), rate: 1)),
            (t(13), Sample(kind: .clip, source: t(10), rate: 2)),
        ], places: [(t(3, 2), [t(3)]), (t(6), [t(10)]), (t(10), [t(13)]), (t(12), [t(14)])],
        ranges: [(range(t(2), t(10)), [range(t(4), t(13))])])

        // Edited 4–6 s holds the frame at 4 s, which is also the first frame after the freeze.
        var freeze = TimelineEdits()
        let held = freeze.insertFreezeFrame(at: t(4), duration: t(2), sourceDuration: t(10))
        try #require(held != nil)
        let freezeMap = freeze.timeMap(sourceDuration: t(10))
        #expect(freezeMap.editedDuration == t(12))
        expect(freezeMap, "freeze", samples: [
            (t(5), Sample(kind: .freeze, source: t(4), rate: 0)),
            (t(6), Sample(kind: .clip, source: t(4), rate: 1)),
        ], places: [(t(4), [t(4), t(6)])],
        ranges: [(range(t(2), t(7)), [range(t(2), t(9))]), (range(.zero, t(4)), [range(.zero, t(4))])])

        // Edited 3–7 s is a gap, and so is everything after 10 s.
        var gaps = TimelineEdits()
        gaps.rippleDelete = false
        let cuts = [3, 7, 10].map { gaps.split(at: t($0), sourceDuration: t(12)) }
        for index in [0, 2] {
            let deleted = gaps.delete(segmentID: try #require(cuts[index]), sourceDuration: 12)
            try #require(deleted)
        }
        let gapMap = gaps.timeMap(sourceDuration: t(12), conformedFrameRate: .ntsc23_976)
        #expect(gapMap.editedDuration == t(12))
        expect(gapMap, "gaps", samples: [
            (.zero, Sample(kind: .clip, source: .zero, rate: 1)),
            (t(3), nil), (t(5), nil),
            (t(7), Sample(kind: .clip, source: t(7), rate: 1)),
            (t(12), nil), (t(-1, 600), nil), (t(13), nil), (.invalid, nil), (.indefinite, nil), (.positiveInfinity, nil),
        ], places: [(t(5), []), (.invalid, [])],
        ranges: [(range(t(2), t(9)), [range(t(2), t(3)), range(t(7), t(9))]), (.invalid, []), (.zero, [])])

        let tenth = CMTime(value: 10_010, timescale: 24_000)
        #expect(gapMap.editedTime(forFrameIndex: 10) == tenth && gapMap.frameIndex(atEditedTime: tenth) == 10)
        #expect(gapMap.editedTime(forFrameIndex: -1) == nil && gapMap.frameIndex(atEditedTime: t(13)) == nil)

        expect(TimelineTimeMap(segments: [], sourceDuration: .zero), "empty", samples: [(.zero, nil)],
               places: [(.zero, [])], ranges: [(range(.zero, t(1)), [])])
    }

    @Test func aTimeFollowsItsFootageThroughAnEdit() throws {
        var original = TimelineEdits()
        let middleCut = original.split(at: t(3), sourceDuration: t(12))
        let tailCut = original.split(at: t(7), sourceDuration: t(12))
        let middle = try #require(middleCut), tail = try #require(tailCut)
        let before = original.timeMap(sourceDuration: t(12))

        // The middle goes, and the tail plays at double speed.
        var edited = original
        let deleted = edited.delete(segmentID: middle, sourceDuration: 12)
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let hurried = edited.setSpeed(segmentID: tail, rate: double, sourceDuration: t(12))
        try #require(deleted && hurried)
        let after = edited.timeMap(sourceDuration: t(12))
        #expect(before.remapEditedTime(t(2), to: after) == t(2))
        #expect(before.remapEditedTime(t(5), to: after) == nil)
        #expect(before.remapEditedTime(t(9), to: after) == t(4))
        #expect(before.remapEditedTime(t(12), to: after) == t(11, 2))
        // The ranges either side of the cut touch, but they are different footage.
        #expect(after.visibleEditedRanges(forSourceRange: range(t(2), t(9))) == [range(t(2), t(3)), range(t(3), t(4))])

        var gapped = original
        gapped.rippleDelete = false
        let left = gapped.delete(segmentID: middle, sourceDuration: 12)
        try #require(left)
        #expect(gapped.timeMap(sourceDuration: t(12)).remapEditedTime(t(5), to: before) == nil)
    }

    @Test func fractionalRateAndHoldJoinsAreExact() throws {
        let cut = t(1001, 30_000)
        let holdDuration = t(1, 7)
        let duration = t(3_003, 30_000)
        var edits = TimelineEdits()
        let triple = try #require(RationalRate(numerator: 6, denominator: 2))
        let split = edits.split(at: cut, sourceDuration: duration)
        let first = try #require(edits.segments(sourceDuration: duration).first).id
        let hurried = edits.setSpeed(segmentID: first, rate: triple, sourceDuration: duration)
        let hold = edits.insertFreezeFrame(at: cut, duration: holdDuration, sourceDuration: duration)
        try #require(split != nil && hurried && hold != nil)

        let segments = edits.segments(sourceDuration: duration)
        try #require(segments.count == 3)
        let join = t(1001, 90_000)
        let play = join + holdDuration
        #expect(segments.map(\.kind) == [.clip, .freeze, .clip])
        #expect(segments[0].endTime == join)
        #expect(segments[1].id == hold)
        #expect(segments[1].sectionID == segments[2].id)
        #expect(segments[1].sourceStartTime == cut && segments[1].sourceEndTime == cut)
        #expect(TimelineSegment.containing(join, in: segments)?.kind == .freeze)
        #expect(TimelineSegment.containing(play, in: segments)?.kind == .clip)
        #expect(edits.sourceTime(at: join, sourceDuration: duration) == cut)
        #expect(edits.sourceTime(at: join + t(1, 14), sourceDuration: duration) == cut)
        #expect(edits.sourceTime(at: play, sourceDuration: duration) == cut)
        #expect(edits.editedTime(forSourceTime: cut, sourceDuration: duration) == play)
        let halfway = t(1001, 180_000)
        let sourceHalfway = t(1001, 60_000)
        #expect(edits.sourceTime(at: halfway, sourceDuration: duration) == sourceHalfway)
        #expect(edits.editedTime(forSourceTime: sourceHalfway, sourceDuration: duration) == halfway)
        #expect(edits.sourceTime(at: play + t(1001, 30_000), sourceDuration: duration) == t(2002, 30_000))
        #expect(edits.sourceTime(at: segments[2].endTime, sourceDuration: duration) == duration)
        let seconds = edits.segments(sourceDuration: duration.seconds)
        #expect(TimelineSegment.containing(join.seconds, in: seconds)?.kind == .freeze)
        #expect(TimelineSegment.containing(play.seconds, in: seconds)?.kind == .clip)
        #expect(edits.editedTime(forSourceTime: cut.seconds, sourceDuration: duration.seconds) == play.seconds)

        // Values near the limits of CMTime stay exact too.
        #expect(RationalRate(numerator: 1, denominator: 10)?.value == 0.1)
        #expect(RationalRate(numerator: 16, denominator: 1)?.value == 16)
        #expect(RationalRate(numerator: Int32.max, denominator: Int32.max)?.isUnit == true)
        #expect(triple.sourceTime(at: t(Int64.max, 3), editedStart: .zero, sourceStart: .zero) == t(Int64.max))
        let left = t(1, 1_200_000_000), right = t(1, 1_800_000_000), sum = t(1, 720_000_000)
        #expect(TimelineTimeMath.add(left, right) == sum)
        #expect(TimelineTimeMath.offset(.zero, from: left, to: sum) == right)
        #expect(TimelineTimeMath.offset(.zero, from: sum, to: left) == t(-1, right.timescale))
        // The unscaled difference is 1/3,600,000,000, beyond CMTime's timescale.
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        #expect(half.editedTime(at: left, sourceStart: right, editedStart: .zero) == right)
        // Too short to make by editing, but a saved project can hold it.
        let saved = """
        {"rippleDelete": true, "sections": [{
            "id": "00000000-0000-0000-0000-000000000000", "start": 0, "disposition": "keep",
            "rateNumerator": 2, "rateDenominator": 1, "holdID": "00000000-0000-0000-0000-000000000002",
            "holdDurationValue": 1, "holdDurationTimeScale": 1200000000
        }]}
        """
        let tiny = try JSONDecoder().decode(TimelineEdits.self, from: Data(saved.utf8))
        let end = try #require(tiny.segments(sourceDuration: right).last).endTime
        #expect(end == t(1, 900_000_000) && !end.hasBeenRounded)
    }
}
