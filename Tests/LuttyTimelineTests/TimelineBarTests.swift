import Foundation
import LuttyCore
@testable import LuttyTimeline
import Testing

/// Moving and trimming a title or effect bar, and stretching a transition.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimelineBarTests {
    private let bar = NLETimeRange(start: 2, end: 3)

    @Test func movingKeepsTheLengthAndStopsAtTheEnds() {
        #expect(bar.moved(by: 0.5, within: 6) == NLETimeRange(start: 2.5, end: 3.5))
        #expect(bar.moved(by: -9, within: 6) == NLETimeRange(start: 0, end: 1))
        #expect(bar.moved(by: 9, within: 6) == NLETimeRange(start: 5, end: 6))
        // A very short one stays as short as it was.
        let short = NLETimeRange(start: 1, end: 1.05).moved(by: 1, within: 6)
        #expect(abs(short.duration - 0.05) < 1e-9)
    }

    @Test func trimmingStopsAtTheShortestLengthAndTheEnds() {
        #expect(bar.trimmed(.leading, by: 0.25, within: 6) == NLETimeRange(start: 2.25, end: 3))
        #expect(bar.trimmed(.leading, by: 5, within: 6).start == 3 - NLETimeRange.shortestBar)
        #expect(bar.trimmed(.leading, by: -5, within: 6).start == 0)
        #expect(bar.trimmed(.trailing, by: -5, within: 6).end == 2 + NLETimeRange.shortestBar)
        #expect(bar.trimmed(.trailing, by: 5, within: 6).end == 6)
    }

    @Test func anEdgeThatCannotMoveChangesNothing() {
        let whole = NLETimeRange(start: 0, end: 6)
        #expect(!whole.trimmed(.leading, by: -0.04, within: 6).differs(from: whole))
        #expect(!whole.trimmed(.trailing, by: 0.04, within: 6).differs(from: whole))
        #expect(!whole.moved(by: 0.04, within: 6).differs(from: whole))
        let shortest = NLETimeRange(start: 1, end: 1 + NLETimeRange.shortestBar)
        #expect(!shortest.trimmed(.leading, by: 0.04, within: 6).differs(from: shortest))
        let shorter = NLETimeRange(start: 1, end: 1.1)
        #expect(!shorter.trimmed(.leading, by: 0.04, within: 6).differs(from: shorter))
        #expect(!shorter.trimmed(.trailing, by: -0.04, within: 6).differs(from: shorter))
        #expect(bar.trimmed(.leading, by: 0.04, within: 6).differs(from: bar))
    }

    @Test func aTransitionStretchesOnlyAsFarAsItsShotsAllow() {
        let join = NLETransitionItem(
            id: "join:a:b", afterItemID: "a", beforeItemID: "b", joinTime: 2, duration: 0.4,
            kind: .crossfade, kindTitle: "Crossfade", icon: "arrow.left.and.right", isEditable: true,
            maximumDuration: 0.8
        )
        #expect(join.limitedDuration(2.5) == 0.8)
        #expect(join.limitedDuration(0.5) == 0.5)
        #expect(join.limitedDuration(0) == TimelineTransition.durationRange.lowerBound)
    }
}
