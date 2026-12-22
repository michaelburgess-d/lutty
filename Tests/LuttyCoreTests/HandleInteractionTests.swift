import Foundation
import Testing
@testable import LuttyCore

/// Keys that act when tapped and show a tool when held, and points moved without a pointer.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct HandleInteractionTests {
    @Test func aTapActsAndAHoldOrAUsedToolDoesNot() {
        var key = TapOrHold(pressedAt: 100)
        #expect(key.isTap(releasedAt: 100.05))
        #expect(key.isTap(releasedAt: 100.29))
        #expect(!key.isTap(releasedAt: 100.6))
        key.useTool()
        #expect(!key.isTap(releasedAt: 100.05))
    }

    @Test func trimKeysRepeatAndSplitOnlyWaitsForReleaseWithoutCommand() {
        for action in [ShortcutAction.trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater] {
            #expect(action.repeats && action.trimsByFrame && !action.holds)
        }
        #expect(!ShortcutAction.trimStartToPlayhead.repeats)
        #expect(!ShortcutAction.split.repeats && !ShortcutAction.split.holds)
        #expect(ShortcutAction.split.usesRelease(of: ShortcutChord("b")))
        #expect(!ShortcutAction.split.usesRelease(of: ShortcutChord("b", .command)))
        #expect(ShortcutAction.compareNormalized.usesRelease(of: ShortcutChord("`")))
        #expect(!ShortcutAction.playPause.usesRelease(of: ShortcutChord("space")))
    }

    @Test func speedPointsMoveBetweenTheirNeighbours() {
        let points = [
            SpeedRampPoint(sourceFraction: 0, rate: 1), SpeedRampPoint(sourceFraction: 0.5, rate: 2),
            SpeedRampPoint(sourceFraction: 1, rate: 1),
        ]
        let moved = SpeedRamp.movingPoint(1, in: points, toFraction: 5, rate: 99)
        #expect(abs(moved[1].sourceFraction - 0.98) < 1e-9 && moved[1].rate == SpeedRamp.maxRate)
        let end = SpeedRamp.movingPoint(2, in: points, toFraction: 0.3, rate: 0.5)
        #expect(end[2] == SpeedRampPoint(sourceFraction: 1, rate: 0.5))
        #expect(SpeedRamp.movingPoint(7, in: points, toFraction: 0.3, rate: 1) == points)
        #expect(SpeedRamp.steppedRate(0.1, by: 1) >= 0.11 - 1e-9)
        #expect(SpeedRamp.steppedRate(2, by: -1) < 2)
    }

    @Test func addingASpeedPointFillsTheWidestGapUpToTheLimit() throws {
        var points = [
            SpeedRampPoint(sourceFraction: 0, rate: 1), SpeedRampPoint(sourceFraction: 0.2, rate: 1),
            SpeedRampPoint(sourceFraction: 1, rate: 1),
        ]
        points = try #require(SpeedRamp.addingPoint(to: points))
        #expect(points.count == 4 && abs(points[2].sourceFraction - 0.6) < 1e-9)
        while let more = SpeedRamp.addingPoint(to: points) { points = more }
        #expect(points.count == SpeedRamp.maxPoints)
        #expect(SpeedRamp(points: points) != nil)
    }
}
