import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineRetimeTests {
    private let firstID = "00000000-0000-0000-0000-000000000000"
    private let secondID = "00000000-0000-0000-0000-000000000001"
    private let holdID = "00000000-0000-0000-0000-000000000002"

    private func section(_ id: String, at time: CMTime? = nil, disposition: String = "keep") -> [String: Any] {
        var fields: [String: Any] = ["id": id, "start": time?.seconds ?? 0, "disposition": disposition]
        if let time {
            fields["startValue"] = time.value
            fields["startTimeScale"] = time.timescale
        }
        return fields
    }

    private func decode(_ sections: [[String: Any]], ripple: Bool = true) throws -> TimelineEdits {
        let data = try JSONSerialization.data(withJSONObject: ["sections": sections, "rippleDelete": ripple])
        return try JSONDecoder().decode(TimelineEdits.self, from: data)
    }

    private func hold(_ duration: CMTime, id: String? = nil) -> [String: Any] {
        ["holdID": id ?? holdID, "holdDurationValue": duration.value, "holdDurationTimeScale": duration.timescale]
    }

    @Test func rateLimitsAndWideArithmetic() throws {
        #expect(RationalRate(numerator: 1, denominator: 10)?.value == 0.1)
        #expect(RationalRate(numerator: 16, denominator: 1)?.value == 16)
        #expect(RationalRate(numerator: Int32.max, denominator: Int32.max)?.isUnit == true)
        let rate = try #require(RationalRate(numerator: 3, denominator: 1))
        let wide = CMTime(value: Int64.max, timescale: 3)
        #expect(rate.sourceTime(at: wide, editedStart: .zero, sourceStart: .zero) == CMTime(value: Int64.max, timescale: 1))
        let left = CMTime(value: 1, timescale: 1_200_000_000)
        let right = CMTime(value: 1, timescale: 1_800_000_000)
        let sum = CMTime(value: 1, timescale: 720_000_000)
        #expect(TimelineTimeMath.add(left, right) == sum)
        #expect(TimelineTimeMath.offset(.zero, from: left, to: sum) == right)
        #expect(TimelineTimeMath.offset(.zero, from: sum, to: left) == CMTime(value: -1, timescale: right.timescale))
        // The unscaled difference is 1/3,600,000,000, beyond CMTime's timescale.
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        #expect(halfSpeed.editedTime(at: left, sourceStart: right, editedStart: .zero) == right)
        let anchor = CMTime(value: 1, timescale: 1_200_000_000)
        let sourceDuration = CMTime(value: 1, timescale: 1_800_000_000)
        let expected = CMTime(value: 1, timescale: 900_000_000)
        let first = section(firstID).merging(hold(anchor)) { _, new in new }
            .merging(["rateNumerator": 2, "rateDenominator": 1]) { _, new in new }
        let resolved = try #require(try decode([first]).segments(sourceDuration: sourceDuration).last)
        #expect(resolved.endTime == expected && !resolved.endTime.hasBeenRounded)
    }

    @Test func fractionalRateAndHoldJoinsAreExact() throws {
        let cut = CMTime(value: 1001, timescale: 30_000)
        let holdDuration = CMTime(value: 1, timescale: 7)
        let first = section(firstID).merging(["rateNumerator": 6, "rateDenominator": 2]) { _, new in new }
        let second = section(secondID, at: cut).merging(hold(holdDuration)) { _, new in new }
        let edits = try decode([first, second])
        let duration = CMTime(value: 3_003, timescale: 30_000)
        let segments = edits.segments(sourceDuration: duration)
        try #require(segments.count == 3)
        let join = CMTime(value: 1001, timescale: 90_000)
        let play = join + holdDuration
        #expect(segments.map(\.kind) == [.clip, .freeze, .clip])
        #expect(segments[0].endTime == join)
        #expect(segments[1].id.uuidString == holdID)
        #expect(segments[1].sectionID == segments[2].id)
        #expect(segments[1].sourceStartTime == cut && segments[1].sourceEndTime == cut)
        #expect(TimelineSegment.containing(join, in: segments)?.kind == .freeze)
        #expect(TimelineSegment.containing(play, in: segments)?.kind == .clip)
        #expect(edits.sourceTime(at: join, sourceDuration: duration) == cut)
        #expect(edits.sourceTime(at: join + CMTime(value: 1, timescale: 14), sourceDuration: duration) == cut)
        #expect(edits.sourceTime(at: play, sourceDuration: duration) == cut)
        #expect(edits.editedTime(forSourceTime: cut, sourceDuration: duration) == play)
        let halfway = CMTime(value: 1001, timescale: 180_000)
        let sourceHalfway = CMTime(value: 1001, timescale: 60_000)
        #expect(edits.sourceTime(at: halfway, sourceDuration: duration) == sourceHalfway)
        #expect(edits.editedTime(forSourceTime: sourceHalfway, sourceDuration: duration) == halfway)
        #expect(edits.sourceTime(at: play + CMTime(value: 1001, timescale: 30_000), sourceDuration: duration)
                == CMTime(value: 2002, timescale: 30_000))
        #expect(edits.sourceTime(at: segments[2].endTime, sourceDuration: duration) == duration)
        let seconds = edits.segments(sourceDuration: duration.seconds)
        #expect(TimelineSegment.containing(join.seconds, in: seconds)?.kind == .freeze)
        #expect(TimelineSegment.containing(play.seconds, in: seconds)?.kind == .clip)
        #expect(edits.editedTime(forSourceTime: cut.seconds, sourceDuration: duration.seconds) == play.seconds)
        #expect(try JSONDecoder().decode(TimelineEdits.self, from: JSONEncoder().encode(edits)) == edits)
    }

    @Test func splitKeepsTheHoldOnlyOnTheLeadingHalf() throws {
        let holdDuration = CMTime(value: 2, timescale: 7)
        let first = section(firstID).merging(hold(holdDuration)) { _, new in new }
        let both = first.merging(["rateNumerator": 3, "rateDenominator": 2]) { _, new in new }
        var edits = try decode([both])
        #expect(edits != TimelineEdits())
        #expect(edits != (try decode([first])))
        #expect(edits.hasEdits && edits.changesPlayback)
        let duration = CMTime(value: 3, timescale: 1)
        let owner = try #require(UUID(uuidString: firstID))
        let deletedOnlySection = edits.delete(segmentID: owner, sourceDuration: duration.seconds)
        let cutAtStart = edits.split(at: .zero, sourceDuration: duration)
        let cutAtHoldEnd = edits.split(at: holdDuration, sourceDuration: duration)
        #expect(!deletedOnlySection)
        #expect(cutAtStart == nil)
        #expect(cutAtHoldEnd == nil)
        let split = holdDuration + CMTime(value: 1001, timescale: 45_000)
        let rightCut = edits.split(at: split, sourceDuration: duration)
        let right = try #require(rightCut)
        let segments = edits.segments(sourceDuration: duration)
        try #require(segments.count == 3)
        #expect(segments.map(\.kind) == [.freeze, .clip, .clip])
        #expect(segments[0].sectionID == segments[1].id)
        #expect(segments[1].rationalRate == segments[2].rationalRate)
        #expect(segments[2].id == right)
        #expect(segments[2].sourceStartTime == CMTime(value: 1001, timescale: 30_000))
        #expect(segments[2].startTime == split)
        #expect(segments[2].endTime == holdDuration + CMTime(value: 2, timescale: 1))
        edits.reset()
        #expect(edits == TimelineEdits())
    }

    @Test func replaySplitsAndCompatibleMergesPreserveRetimeData() throws {
        let empty = TimelineEdits()
        var cut = empty
        let inserted = cut.split(at: 1, sourceDuration: 3)
        try #require(inserted != nil)
        let split = try #require(cut.automationChange(from: empty, resetCuts: false))
        let merge = try #require(empty.automationChange(from: cut, resetCuts: false))
        let rate: [String: Any] = ["rateNumerator": 2, "rateDenominator": 1]
        let first = section(firstID).merging(rate) { _, new in new }
            .merging(hold(CMTime(value: 1, timescale: 3))) { _, new in new }
        let original = try decode([first])
        var target = original
        try target.applyAutomationChange(split, sourceDuration: 3)
        let segments = target.segments(sourceDuration: 3)
        #expect(segments.map(\.kind) == [.freeze, .clip, .clip])
        #expect(segments.map(\.rate) == [0, 2, 2])
        try target.applyAutomationChange(merge, sourceDuration: 3)
        #expect(target == original)

        let second = section(secondID, at: CMTime(value: 1, timescale: 1))
        let heldSecond = second.merging(rate) { _, new in new }
            .merging(hold(CMTime(value: 1, timescale: 2), id: "00000000-0000-0000-0000-000000000003")) { _, new in new }
        for trailing in [second, heldSecond] {
            let conflicting = try decode([first, trailing])
            target = conflicting
            #expect(throws: LuttyError.self) { try target.applyAutomationChange(merge, sourceDuration: 3) }
            #expect(target == conflicting)
        }
    }
}
