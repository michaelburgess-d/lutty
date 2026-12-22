import CoreMedia
import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineEditNavigationTests {
    /// Three shots on a six-second clip, cut at 2 and 4 seconds.
    private func threeShots(ripple: Bool = true) throws -> TimelineEdits {
        var timeline = TimelineEdits()
        timeline.rippleDelete = ripple
        for time in [2.0, 4.0] {
            let cut = timeline.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        return timeline
    }

    @Test func trimToPlayheadDropsOneSideOfTheShot() throws {
        for side in [TimelineEdits.TrimSide.start, .end] {
            var timeline = try threeShots()
            let split = timeline.split(at: 3.0, sourceDuration: 6.0)
            let cut = try #require(split)
            let shotID = timeline.dropShotPart(side, atCut: cut, sourceDuration: 6.0)
            let kept = try #require(shotID)
            let segments = timeline.segments(sourceDuration: 6.0)
            #expect(segments.count == 3)
            let hasGap = segments.contains { $0.isGap }
            #expect(!hasGap)
            #expect(abs(timeline.duration(sourceDuration: 6.0) - 5) < 0.01)
            let shot = try #require(segments.first { $0.id == kept })
            #expect(abs(shot.start - 2) < 0.01 && abs(shot.end - 3) < 0.01)
        }
    }

    @Test func trimToPlayheadLeavesAGapWhenClosingIsOff() throws {
        var timeline = try threeShots(ripple: false)
        let split = timeline.split(at: 3.0, sourceDuration: 6.0)
        let cut = try #require(split)
        let kept = timeline.dropShotPart(.end, atCut: cut, sourceDuration: 6.0)
        #expect(kept != nil)
        let hasGap = timeline.segments(sourceDuration: 6.0).contains { $0.isGap }
        #expect(hasGap)
        #expect(abs(timeline.duration(sourceDuration: 6.0) - 6) < 0.01)
    }

    @Test func trimmingAShotsStartKeepsTheTransitionIntoIt() throws {
        for ripple in [true, false] {
            var timeline = try threeShots(ripple: ripple)
            let shots = timeline.segments(sourceDuration: 6.0)
            timeline.setTransition(TimelineTransition(incomingSectionID: shots[1].id, kind: .wipe, duration: 0.3,
                                                      audioSplitOffset: -0.2))
            timeline.setTransition(TimelineTransition(incomingSectionID: shots[2].id, kind: .dipBlack, duration: 0.4))
            let split = timeline.split(at: 3.0, sourceDuration: 6.0)
            let cut = try #require(split)
            let trimmed = timeline.dropShotPart(.start, atCut: cut, sourceDuration: 6.0)
            let kept = try #require(trimmed)

            let next = timeline.transition(forIncomingSectionID: shots[2].id)
            #expect(next?.kind == .dipBlack)
            let moved = timeline.transition(forIncomingSectionID: kept)
            if ripple {
                #expect(moved?.kind == .wipe && moved?.duration == 0.3 && moved?.audioSplitOffset == -0.2)
                #expect(timeline.transitions.count == 2)
            } else {
                #expect(moved == nil, "A gap has no cut for a transition to play on.")
            }
        }
    }
}
