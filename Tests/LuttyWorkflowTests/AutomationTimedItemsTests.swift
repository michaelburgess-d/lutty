import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyWorkflow
import LuttyTestSupport
import Testing

/// A recorded timeline edit moves each clip's own titles and effects, not the ones it was recorded with.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AutomationTimedItemsTests {
    /// A six-second clip in three shots, with a title, an effect, a style and a retouched spot from `start`.
    private func clip(at start: Double) throws -> Grade {
        var grade = Grade()
        grade.timeline.rippleDelete = true
        for time in [2.0, 4.0] {
            let cut = grade.timeline.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        var title = TextOverlay()
        title.content = "Recorded"
        title.start = start
        title.end = start + 0.5
        grade.textOverlays = [title]
        grade.videoFX = [VideoFXSpan(kind: .zoomPulse, startTime: start, endTime: start + 0.5)]
        grade.styleLayers = [StyleLayerDecision(name: "Recorded", styleKey: "warm", startTime: start, endTime: start + 0.5)]
        grade.retouch = [try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02,
                                         sourceOffset: CGPoint(x: 0.1, y: 0), start: start, end: start + 0.5)]
        return grade
    }

    private func middleShot(of grade: Grade) -> UUID { grade.timeline.segments(sourceDuration: 6.0)[1].id }

    /// Saves the change from `before` to `after` as a workflow, loads it and runs it on `target`.
    private func replay(before: Grade, after: Grade, on target: Grade, leavesTimedItems: Bool = false) throws -> Grade {
        let captured = try AutomationStep.capture(before: before, after: after, title: "Delete Shot 2",
                                                  leavesTimedItems: leavesTimedItems)
        let data = try JSONEncoder().encode(AutomationWorkflow(name: "Delete", steps: [try #require(captured)]))
        let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        return try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: true, sourceDuration: 6)
    }

    private func near(_ times: (Double?, Double?), _ start: Double, _ end: Double) -> Bool {
        guard let from = times.0, let to = times.1 else { return false }
        return abs(from - start) < 1e-3 && abs(to - end) < 1e-3
    }

    @Test func aRecordedDeleteMovesTheTargetsOwnTitlesAndEffects() throws {
        let recorded = try clip(at: 4.5)
        var after = recorded
        let deleted = after.timeline.delete(segmentID: middleShot(of: recorded), sourceDuration: 6)
        #expect(deleted)
        after.keepTimedItemsInStep(from: recorded.timeline, sourceDuration: CMTime(value: 6, timescale: 1))

        // The target's items are its own: another place, another name, another spot.
        var target = try clip(at: 5)
        target.textOverlays[0].content = "Mine"
        target.styleLayers[0].name = "Mine"
        let moved = try replay(before: recorded, after: after, on: target)
        #expect(moved.textOverlays.map { $0.content } == ["Mine"])
        #expect(near((moved.textOverlays.first?.start, moved.textOverlays.first?.end), 3, 3.5))
        #expect(near((moved.videoFX.first?.startTime, moved.videoFX.first?.endTime), 3, 3.5))
        #expect(moved.styleLayers.map { $0.name } == ["Mine"])
        #expect(near((moved.styleLayers.first?.startTime, moved.styleLayers.first?.endTime), 3, 3.5))
        #expect(moved.retouch.map { $0.id } == target.retouch.map { $0.id })
        #expect(near((moved.retouch.first?.start, moved.retouch.first?.end), 3, 3.5))

        // A title on the deleted shot goes with it. The effect after it moves.
        var onTheShot = recorded
        onTheShot.textOverlays[0].start = 2.5
        onTheShot.textOverlays[0].end = 3
        let removed = try replay(before: recorded, after: after, on: onTheShot)
        #expect(removed.textOverlays.isEmpty)
        #expect(near((removed.videoFX.first?.startTime, removed.videoFX.first?.endTime), 2.5, 3))

        // A style change made together with the cut is recorded too, without copying what only moved.
        var softened = recorded
        let alsoDeleted = softened.deleteTimelineSegment(id: middleShot(of: recorded), sourceDuration: 6)
        #expect(alsoDeleted)
        softened.styleLayers[0].strength = 0.5
        var sameStyle = recorded
        sameStyle.textOverlays[0].start = 5
        sameStyle.textOverlays[0].end = 5.8
        let both = try replay(before: recorded, after: softened, on: sameStyle)
        #expect(both.styleLayers.first?.strength == 0.5)
        #expect(near((both.textOverlays.first?.start, both.textOverlays.first?.end), 3, 3.8))
    }

    @Test func anEditThatLeftTitlesAloneLeavesTheTargetsAlone() throws {
        let recorded = try clip(at: 4.5)
        var after = recorded
        let deleted = after.timeline.delete(segmentID: middleShot(of: recorded), sourceDuration: 6)
        #expect(deleted)
        let result = try replay(before: recorded, after: after, on: recorded, leavesTimedItems: true)
        #expect(result.timeline != recorded.timeline)
        #expect(result.textOverlays == recorded.textOverlays)
        #expect(result.videoFX == recorded.videoFX)
        #expect(result.styleLayers == recorded.styleLayers)
        #expect(result.retouch == recorded.retouch)
    }
}
