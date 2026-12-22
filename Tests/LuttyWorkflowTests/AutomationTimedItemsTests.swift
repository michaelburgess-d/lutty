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
    private func clip(_ words: String, at start: Double) throws -> Grade {
        var grade = Grade()
        grade.timeline.rippleDelete = true
        for time in [2.0, 4.0] {
            let cut = grade.timeline.split(at: time, sourceDuration: 6.0)
            _ = try #require(cut)
        }
        var title = TextOverlay()
        title.content = words
        title.start = start
        title.end = start + 0.5
        grade.textOverlays = [title]
        grade.videoFX = [VideoFXSpan(kind: .zoomPulse, startTime: start, endTime: start + 0.5)]
        return grade
    }

    /// Records a change to `before` that deletes its middle shot, then runs it on `target`.
    private func replay(on target: Grade, before: Grade, inStep: Bool) throws -> Grade {
        var after = before
        let middle = before.timeline.segments(sourceDuration: 6.0)[1].id
        let deleted = after.timeline.delete(segmentID: middle, sourceDuration: 6)
        try #require(deleted)
        if inStep {
            after.keepTimedItemsInStep(from: before.timeline, sourceDuration: CMTime(value: 6, timescale: 1))
        }
        let captured = try AutomationStep.capture(before: before, after: after, title: "Delete Shot 2",
                                                  leavesTimedItems: !inStep)
        let data = try JSONEncoder().encode(AutomationWorkflow(name: "Delete", steps: [try #require(captured)]))
        let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        return try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: true, sourceDuration: 6)
    }

    private func near(_ value: Double?, _ expected: Double) -> Bool {
        value.map { abs($0 - expected) < 1e-3 } ?? false
    }

    @Test func aRecordedDeleteMovesTheTargetsOwnTitlesAndEffects() throws {
        let recorded = try clip("Recorded", at: 4.5)
        var target = recorded
        target.textOverlays[0].content = "Mine"
        target.textOverlays[0].start = 5
        target.textOverlays[0].end = 5.8
        target.videoFX[0].startTime = 5
        target.videoFX[0].endTime = 5.8
        let result = try replay(on: target, before: recorded, inStep: true)
        #expect(result.textOverlays.map { $0.content } == ["Mine"])
        #expect(near(result.textOverlays.first?.start, 3) && near(result.textOverlays.first?.end, 3.8))
        #expect(near(result.videoFX.first?.startTime, 3) && near(result.videoFX.first?.endTime, 3.8))
    }

    @Test func aRecordedDeleteRemovesTheTitleOnTheShot() throws {
        let recorded = try clip("Recorded", at: 4.5)
        var target = recorded
        target.textOverlays[0].start = 2.5
        target.textOverlays[0].end = 3
        let result = try replay(on: target, before: recorded, inStep: true)
        #expect(result.textOverlays.isEmpty)
        #expect(near(result.videoFX.first?.startTime, 2.5))
    }

    @Test func anEditThatLeftTitlesAloneLeavesTheTargetsAlone() throws {
        let recorded = try clip("Recorded", at: 4.5)
        let result = try replay(on: recorded, before: recorded, inStep: false)
        #expect(result.textOverlays == recorded.textOverlays)
        #expect(result.videoFX == recorded.videoFX)
        #expect(result.timeline != recorded.timeline)
    }

    private func graded(at start: Double) throws -> Grade {
        var grade = try clip("Recorded", at: start)
        grade.styleLayers = [StyleLayerDecision(name: "Timed", styleKey: "warm", startTime: start, endTime: start + 0.5)]
        grade.retouch = [try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02,
                                         sourceOffset: CGPoint(x: 0.1, y: 0), start: start, end: start + 0.5)]
        return grade
    }

    /// The target's spots differ from the recorded ones, which a recorded retouch change would refuse.
    @Test func aRecordedDeleteMovesTheTargetsOwnStyleLayersAndRetouching() throws {
        var target = try graded(at: 5)
        target.styleLayers[0].name = "Mine"
        let result = try replay(on: target, before: try graded(at: 4.5), inStep: true)
        #expect(result.styleLayers.map { $0.name } == ["Mine"])
        #expect(near(result.styleLayers.first?.startTime, 3) && near(result.styleLayers.first?.endTime, 3.5))
        #expect(result.retouch.map { $0.id } == target.retouch.map { $0.id })
        #expect(near(result.retouch.first?.start, 3) && near(result.retouch.first?.end, 3.5))
    }

    @Test func anEditThatLeftStyleLayersAloneLeavesTheTargetsAlone() throws {
        let recorded = try graded(at: 4.5)
        let result = try replay(on: recorded, before: recorded, inStep: false)
        #expect(result.styleLayers == recorded.styleLayers)
        #expect(result.retouch == recorded.retouch)
    }

    /// A change of its own beside the timeline edit is still recorded, without copying what only moved.
    @Test func aStyleChangeMadeWithTheCutIsRecordedButTitlesStillMove() throws {
        let before = try graded(at: 4.5)
        var after = before
        let deleted = after.deleteTimelineSegment(id: before.timeline.segments(sourceDuration: 6.0)[1].id, sourceDuration: 6)
        #expect(deleted)
        after.styleLayers[0].strength = 0.5
        let captured = try AutomationStep.capture(before: before, after: after, title: "Delete and Soften")
        let workflow = AutomationWorkflow(name: "Both", steps: [try #require(captured)])
        var target = before
        target.textOverlays[0].start = 5
        target.textOverlays[0].end = 5.8
        let result = try workflow.prepared(availableStyles: [:]).apply(to: target, isVideo: true, sourceDuration: 6)
        #expect(result.styleLayers.first?.strength == 0.5)
        #expect(near(result.textOverlays.first?.start, 3) && near(result.textOverlays.first?.end, 3.8))
    }
}
