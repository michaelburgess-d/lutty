import CoreMedia
import Foundation
import LuttyCore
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

    @Test func movesByCutsAndStopsAtTheEnds() throws {
        let segments = try threeShots().segments(sourceDuration: 6.0)
        func target(_ time: Double, _ forward: Bool) -> Double? {
            TimelineEditNavigation.target(from: time, forward: forward, segments: segments, frameRate: 25)
        }
        #expect(target(0, true) == 2)
        #expect(target(2, true) == 4)
        #expect(target(4, true) == 6)
        #expect(target(6, true) == nil)
        #expect(target(3, false) == 2)
        #expect(target(2, false) == 0)
        #expect(target(0, false) == nil)
        // Less than half a frame from a cut counts as being on it.
        #expect(target(2.01, false) == 0)
        #expect(TimelineEditNavigation.target(from: 1, forward: true, segments: [], frameRate: 25) == nil)
    }

    @Test func transitionsUseTheCutYouAreAt() {
        let first = UUID(), second = UUID()
        let cuts = [(sectionID: first, time: 2.0), (sectionID: second, time: 4.0)]
        #expect(TimelineEditNavigation.nearestCut(to: 0, in: cuts) == first)
        #expect(TimelineEditNavigation.nearestCut(to: 3.5, in: cuts) == second)
        #expect(TimelineEditNavigation.nearestCut(to: 3, in: cuts) == first)
        #expect(TimelineEditNavigation.nearestCut(to: 3, in: []) == nil)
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

    @Test func aShotsLastFrameIsNotTheNextShotsFirst() throws {
        let shot = try #require(threeShots().segments(sourceDuration: 6.0).first)
        #expect(shot.end == 2)
        #expect(abs(shot.lastFrameTime(frameRate: 25) - 1.98) < 1e-9)
        #expect(shot.lastFrameTime(frameRate: 0.1) == 0)
    }

    @Test func trimToPlayheadRefusesAnythingThatIsNotACut() throws {
        var timeline = try threeShots()
        let before = timeline
        let unknownCut = timeline.dropShotPart(.start, atCut: UUID(), sourceDuration: 6.0)
        #expect(unknownCut == nil)
        let first = try #require(timeline.segments(sourceDuration: 6.0).first)
        let firstShot = timeline.dropShotPart(.end, atCut: first.id, sourceDuration: 6.0)
        #expect(firstShot == nil)
        #expect(timeline == before)
    }
}
