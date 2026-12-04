import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ClipMomentsTests {
    private let duration = CMTime(value: 12, timescale: 1)

    private func seconds(_ value: Int64) -> CMTime {
        CMTime(value: value, timescale: 1)
    }

    private func moment(at time: CMTime = CMTime(value: 1, timescale: 1), start: CMTime = .zero,
                        end: CMTime = CMTime(value: 2, timescale: 1), score: Double = 0.75) throws -> Moment {
        try Moment(sourceTime: time, sourceStart: start, sourceEnd: end, origin: .trim,
                   score: score, reasons: [.trim, .speech], state: .kept, label: "First take")
    }

    @Test func exactSourceTimesRoundTripWithIdentityAndProvenance() throws {
        let stored = try moment(at: CMTime(value: 2_002, timescale: 30_000),
                                start: CMTime(value: 1_001, timescale: 30_000),
                                end: CMTime(value: 3_003, timescale: 30_000))
        var clip = ClipMoments()
        try clip.upsert(stored)
        let data = try JSONEncoder().encode(clip)
        let decoded = try JSONDecoder().decode(ClipMoments.self, from: data)
        #expect(decoded == clip)
        let roundTripped = try #require(decoded.moments.first)
        #expect(roundTripped.id == stored.id)
        #expect(roundTripped.sourceStart.value == 1_001 && roundTripped.sourceStart.timescale == 30_000)
        #expect(roundTripped.sourceTime.value == 2_002 && roundTripped.sourceTime.timescale == 30_000)
        #expect(roundTripped.sourceEnd.value == 3_003 && roundTripped.sourceEnd.timescale == 30_000)
    }

    @Test func rejectsInvalidSourceTimesRangesAndScores() throws {
        let foreignEpoch = CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1)
        let negativeScale = CMTime(value: 1, timescale: -1, flags: .valid, epoch: 0)
        let zeroScale = CMTime(value: 1, timescale: 0, flags: .valid, epoch: 0)
        for time in [.invalid, .indefinite, .positiveInfinity, .negativeInfinity, foreignEpoch, negativeScale, zeroScale] {
            #expect(throws: LuttyError.self) { try moment(at: time) }
            #expect(throws: LuttyError.self) { try moment(start: time) }
            #expect(throws: LuttyError.self) { try moment(end: time) }
        }
        #expect(throws: LuttyError.self) { try moment(start: seconds(-1)) }
        #expect(throws: LuttyError.self) { try moment(at: .zero, start: seconds(1)) }
        #expect(throws: LuttyError.self) { try moment(at: seconds(2)) }
        #expect(throws: LuttyError.self) { try moment(at: .zero, end: .zero) }
        #expect(throws: LuttyError.self) { try moment(start: seconds(2), end: seconds(1)) }
        for score in [Double.nan, .infinity, -0.01, 1.01] {
            #expect(throws: LuttyError.self) { try moment(score: score) }
        }
        let atStart = try moment(at: .zero, score: 0)
        #expect(atStart.sourceTime == atStart.sourceStart)

        let encoded = try JSONEncoder().encode(moment())
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for invalid in [
            ["sourceTime": ["value": 1, "timescale": 0]],
            ["sourceEnd": ["value": 1, "timescale": 1]],
            ["score": 2],
        ] as [[String: Any]] {
            let corrupt = try JSONSerialization.data(withJSONObject: object.merging(invalid) { _, invalid in invalid })
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(Moment.self, from: corrupt) }
        }
    }

    @Test func manualDefaultsAreAsymmetricAndClampToTrimmedFootage() throws {
        var timeline = TimelineEdits()
        let headSplit = timeline.split(at: seconds(2), sourceDuration: duration)
        try #require(headSplit != nil)
        let tailSplit = timeline.split(at: seconds(10), sourceDuration: duration)
        let tail = try #require(tailSplit)
        let head = try #require(timeline.segments(sourceDuration: duration).first)
        let removedTail = timeline.delete(segmentID: tail, sourceDuration: duration.seconds)
        try #require(removedTail)
        let removedHead = timeline.delete(segmentID: head.id, sourceDuration: duration.seconds)
        try #require(removedHead)

        let half = CMTime(value: 1, timescale: 2)
        let first = try Moment.manual(at: half, label: "Opening", timeline: timeline, sourceDuration: duration)
        #expect(first.sourceTime == CMTime(value: 5, timescale: 2))
        #expect(first.sourceStart == seconds(2))
        #expect(first.sourceEnd == CMTime(value: 11, timescale: 2))
        #expect(first.origin == .user && first.state == .kept && first.reasons == [.manual])
        #expect(first.score == 1 && first.label == "Opening")

        let middle = try Moment.manual(at: seconds(3), timeline: timeline, sourceDuration: duration)
        #expect(middle.sourceStart == seconds(3) && middle.sourceTime == seconds(5) && middle.sourceEnd == seconds(8))
        let last = try Moment.manual(at: CMTime(value: 15, timescale: 2),
                                     timeline: timeline, sourceDuration: duration)
        #expect(last.sourceStart == CMTime(value: 15, timescale: 2))
        #expect(last.sourceEnd == seconds(10))
        #expect(throws: LuttyError.self) {
            try Moment.manual(at: seconds(8), timeline: timeline, sourceDuration: duration)
        }
        #expect(throws: LuttyError.self) {
            try Moment.manual(at: half, start: seconds(-1), timeline: timeline, sourceDuration: duration)
        }
    }

    @Test func manualRangeRejectsBlackGapsAndRippleJoins() throws {
        var timeline = TimelineEdits()
        let middleSplit = timeline.split(at: seconds(3), sourceDuration: duration)
        let middle = try #require(middleSplit)
        let tailSplit = timeline.split(at: seconds(6), sourceDuration: duration)
        try #require(tailSplit != nil)
        let acrossSplits = try Moment.manual(at: seconds(4), start: seconds(2), end: seconds(7),
                                             timeline: timeline, sourceDuration: duration)
        #expect(acrossSplits.sourceStart == seconds(2) && acrossSplits.sourceEnd == seconds(7))

        timeline.rippleDelete = false
        let gappedMiddle = timeline.delete(segmentID: middle, sourceDuration: duration.seconds)
        try #require(gappedMiddle)
        #expect {
            try Moment.manual(at: seconds(3), timeline: timeline, sourceDuration: duration)
        } throws: {
            $0.localizedDescription == "A moment point cannot be placed in a timeline gap."
        }
        #expect {
            try Moment.manual(at: seconds(2), start: seconds(1), end: seconds(7),
                              timeline: timeline, sourceDuration: duration)
        } throws: {
            $0.localizedDescription == "A moment range cannot cross a timeline gap or cut over removed footage."
        }
        let beforeGap = try Moment.manual(at: seconds(2), timeline: timeline, sourceDuration: duration)
        #expect(beforeGap.sourceStart == .zero && beforeGap.sourceEnd == seconds(3))

        timeline.rippleDelete = true
        let removedMiddle = timeline.delete(segmentID: middle, sourceDuration: duration.seconds)
        try #require(removedMiddle)
        #expect {
            try Moment.manual(at: seconds(2), start: seconds(1), end: seconds(4),
                              timeline: timeline, sourceDuration: duration)
        } throws: {
            $0.localizedDescription == "A moment range cannot cross a timeline gap or cut over removed footage."
        }
        let left = try Moment.manual(at: seconds(2), end: seconds(3), timeline: timeline, sourceDuration: duration)
        #expect(left.sourceEnd == seconds(3))
        let right = try Moment.manual(at: seconds(3), timeline: timeline, sourceDuration: duration)
        #expect(right.sourceStart == seconds(6) && right.sourceTime == seconds(6) && right.sourceEnd == seconds(9))
    }

    @Test func projectionPreservesFragmentsAndHidesARemovedPoint() throws {
        var timeline = TimelineEdits()
        let middleSplit = timeline.split(at: seconds(3), sourceDuration: duration)
        let middle = try #require(middleSplit)
        let tailSplit = timeline.split(at: seconds(6), sourceDuration: duration)
        try #require(tailSplit != nil)
        let stored = try moment(at: seconds(4), start: seconds(1), end: seconds(8))
        let before = try stored.projection(timeline: timeline, sourceDuration: duration)
        #expect(before.time == seconds(4))
        #expect(before.fragments == [seconds(1)..<seconds(8)])
        #expect(before.editableBounds == .zero..<duration)

        timeline.rippleDelete = false
        let gappedMiddle = timeline.delete(segmentID: middle, sourceDuration: duration.seconds)
        try #require(gappedMiddle)
        let withGap = try stored.projection(timeline: timeline, sourceDuration: duration)
        #expect(withGap.time == nil)
        #expect(withGap.editableBounds == nil)
        #expect(withGap.fragments == [seconds(1)..<seconds(3), seconds(6)..<seconds(8)])

        timeline.rippleDelete = true
        let removedMiddle = timeline.delete(segmentID: middle, sourceDuration: duration.seconds)
        try #require(removedMiddle)
        let withJoin = try stored.projection(timeline: timeline, sourceDuration: duration)
        #expect(withJoin.time == nil)
        #expect(withJoin.fragments == [seconds(1)..<seconds(3), seconds(3)..<seconds(5)])

        let editedPoint = CMTime(value: 91_001, timescale: 30_000)
        let visible = try Moment.manual(at: editedPoint, start: seconds(3), end: seconds(4),
                                        timeline: timeline, sourceDuration: duration)
        #expect(visible.sourceTime == CMTime(value: 181_001, timescale: 30_000))
        let shifted = try visible.projection(timeline: timeline, sourceDuration: duration)
        #expect(shifted.time == editedPoint)
        #expect(shifted.fragments == [seconds(3)..<seconds(4)])

        let hidden = try moment(at: seconds(4), start: seconds(3), end: seconds(5))
        let hiddenProjection = try hidden.projection(timeline: timeline, sourceDuration: duration)
        #expect(hiddenProjection.time == nil && hiddenProjection.fragments.isEmpty)
        #expect(throws: LuttyError.self) {
            try hidden.adjusted(start: seconds(1), end: seconds(3), timeline: timeline, sourceDuration: duration)
        }

        timeline.reset()
        #expect(try stored.projection(timeline: timeline, sourceDuration: duration) == before)
    }

    @Test func retimedMomentsKeepSourceRangesAndSkipTheHold() throws {
        var timeline = TimelineEdits()
        let owner = try #require(timeline.segments(sourceDuration: duration).first).id
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        try #require(timeline.setSpeed(segmentID: owner, rate: halfSpeed, sourceDuration: duration) == true)
        try #require(timeline.insertFreezeFrame(at: seconds(4), duration: seconds(1), sourceDuration: duration) != nil)

        let stored = try moment(at: seconds(5), start: seconds(3), end: seconds(6))
        let projected = try stored.projection(timeline: timeline, sourceDuration: duration)
        #expect(projected.time == seconds(11))
        #expect(projected.fragments == [seconds(6)..<seconds(8), seconds(9)..<seconds(13)])
        #expect(projected.editableBounds == seconds(9)..<seconds(25))
        let manual = try Moment.manual(at: seconds(11), timeline: timeline, sourceDuration: duration)
        #expect(manual.sourceTime == seconds(5) && manual.sourceStart == seconds(4))
        #expect(manual.sourceEnd == CMTime(value: 13, timescale: 2))
        let adjusted = try stored.adjusted(start: seconds(10), end: seconds(13),
                                           timeline: timeline, sourceDuration: duration)
        #expect(adjusted.id == stored.id && adjusted.sourceTime == stored.sourceTime)
        #expect(adjusted.sourceStart == CMTime(value: 9, timescale: 2) && adjusted.sourceEnd == seconds(6))
        #expect(throws: LuttyError.self) {
            try Moment.manual(at: seconds(8), timeline: timeline, sourceDuration: duration)
        }
        #expect(throws: LuttyError.self) {
            try stored.adjusted(start: seconds(7), end: seconds(13), timeline: timeline, sourceDuration: duration)
        }
    }

    @Test func adjustingDismissingAndDeletingKeepStableIdentity() throws {
        var timeline = TimelineEdits()
        let headSplit = timeline.split(at: seconds(2), sourceDuration: duration)
        try #require(headSplit != nil)
        let head = try #require(timeline.segments(sourceDuration: duration).first)
        let removedHead = timeline.delete(segmentID: head.id, sourceDuration: duration.seconds)
        try #require(removedHead)
        var draft = try moment(at: CMTime(value: 10_010, timescale: 3_000), start: seconds(3), end: seconds(4))
        draft.state = .suggested
        var clip = ClipMoments()
        #expect(throws: LuttyError.self) { try clip.upsert(draft) }
        #expect(clip.moments.isEmpty)

        let kept = try draft.adjusted(start: seconds(1), end: seconds(5), timeline: timeline, sourceDuration: duration)
        try clip.upsert(kept)
        #expect(kept.id == draft.id && kept.state == .kept)
        #expect(kept.sourceStart == seconds(3) && kept.sourceEnd == seconds(7))
        #expect(kept.sourceTime.value == draft.sourceTime.value && kept.sourceTime.timescale == draft.sourceTime.timescale)
        #expect(kept.origin == draft.origin && kept.score == draft.score && kept.reasons == draft.reasons)
        #expect(kept.label == draft.label)

        var dismissed = kept
        dismissed.state = .dismissed
        dismissed.label = nil
        try clip.upsert(dismissed)
        #expect(clip.moments == [dismissed])
        let restored = try JSONDecoder().decode(ClipMoments.self, from: JSONEncoder().encode(clip))
        #expect(restored.moments == [dismissed])
        let removed = clip.remove(id: draft.id)
        #expect(removed == dismissed)
        #expect(clip.moments.isEmpty)

        struct Payload: Encodable { let moments: [Moment] }
        for invalid in [[draft], [kept, dismissed]] {
            let corrupt = try JSONEncoder().encode(Payload(moments: invalid))
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(ClipMoments.self, from: corrupt) }
        }
    }
}
