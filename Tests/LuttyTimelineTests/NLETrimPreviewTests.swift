import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyTimeline

/// What a drag on a shot's edge shows before anything is changed.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NLETrimPreviewTests {
    private let source = CMTime(value: 10, timescale: 1)

    private func preview(_ timeline: TimelineEdits, shot index: Int, _ edge: NLETrimEdge, by delta: Double) throws -> NLETrimPreview {
        let segments = timeline.segments(sourceDuration: source)
        return try #require(SingleClipTimelineOperations.trimPreview(
            from: .init(timeline), segments: segments, segmentID: segments[index].id, edge: edge, deltaSeconds: delta,
            sourceDuration: 10, frameRate: 30
        ))
    }

    private func isClose(_ value: Double?, _ expected: Double, within tolerance: Double = 0.05) -> Bool {
        value.map { abs($0 - expected) < tolerance } ?? false
    }

    @Test func trimmingInShadesWhatGoesAndShowsTheNewEndFrame() throws {
        let timeline = TimelineEdits()

        let head = try preview(timeline, shot: 0, .leading, by: 2)
        #expect(head.changesItem && head.addedRange == nil && head.includesAudio)
        #expect(isClose(head.edgeTime, 2) && isClose(head.newDuration, 8))
        #expect(isClose(head.removedRange?.start, 0) && isClose(head.removedRange?.end, 2))
        #expect(isClose(head.sourceTime, 2) && isClose(head.shownTime, 2))

        let tail = try preview(timeline, shot: 0, .trailing, by: -3)
        #expect(isClose(tail.edgeTime, 7) && isClose(tail.newDuration, 7))
        #expect(isClose(tail.removedRange?.start, 7) && isClose(tail.removedRange?.end, 10))
        // The last frame shown is the one before the cut, not the first that goes.
        #expect(try #require(tail.shownTime) < 7)
        #expect(isClose(tail.shownTime, 7))
    }

    @Test func puttingFootageBackOutlinesItAndReadsItFromTheSource() throws {
        let whole = TimelineEdits()
        let segments = whole.segments(sourceDuration: source)
        let trimmed = try #require(SingleClipTimelineOperations.trimEdge(
            in: whole, segmentID: segments[0].id, edge: .leading, deltaSeconds: 2, sourceDuration: source, rippleDelete: true
        )).timeline

        let back = try preview(trimmed, shot: 0, .leading, by: -1)
        #expect(back.removedRange == nil)
        #expect(isClose(back.edgeTime, -1) && isClose(back.newDuration, 9))
        #expect(back.addedRange == nil, "There is no room to outline footage before the start of the timeline.")
        #expect(isClose(back.sourceTime, 1))
        #expect(back.shownTime == nil, "The frame isn't in the edit, so the playhead can't reach it.")

        let short = try #require(SingleClipTimelineOperations.trimEdge(
            in: whole, segmentID: segments[0].id, edge: .trailing, deltaSeconds: -3, sourceDuration: source, rippleDelete: true
        )).timeline
        let longer = try preview(short, shot: 0, .trailing, by: 1)
        #expect(longer.removedRange == nil && isClose(longer.newDuration, 8))
        #expect(isClose(longer.addedRange?.start, 7) && isClose(longer.addedRange?.end, 8))
    }

    @Test func movingACutShadesWhatTheNeighbourLoses() throws {
        var timeline = TimelineEdits()
        #expect(timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source) != nil)

        let longer = try preview(timeline, shot: 0, .trailing, by: 1)
        #expect(isClose(longer.newDuration, 5) && longer.addedRange == nil)
        #expect(isClose(longer.removedRange?.start, 4) && isClose(longer.removedRange?.end, 5))
    }

    /// The first shot is 4 s at normal speed. The second plays 6 s of footage at double speed, so it lasts 3 s.
    private func cutBetweenSpeeds() throws -> TimelineEdits {
        var timeline = TimelineEdits()
        let split = timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source)
        let second = try #require(split)
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let changed = timeline.setSpeed(segmentID: second, rate: double, sourceDuration: source)
        #expect(changed)
        return timeline
    }

    @Test func movingACutBetweenSpeedsShadesOnlyTheFootageThatGoes() throws {
        let timeline = try cutBetweenSpeeds()

        // One more second of the first shot takes half a second of the second as it is drawn.
        let longer = try preview(timeline, shot: 0, .trailing, by: 1)
        #expect(isClose(longer.edgeTime, 5) && isClose(longer.newDuration, 5))
        #expect(isClose(longer.removedRange?.start, 4) && isClose(longer.removedRange?.end, 4.5))

        // From the other side of the cut, the same drag is the same edit.
        let later = try preview(timeline, shot: 1, .leading, by: 1)
        #expect(isClose(later.edgeTime, 5) && isClose(later.newDuration, 2.5))
        #expect(isClose(later.removedRange?.start, 4) && isClose(later.removedRange?.end, 4.5))

        let earlier = try preview(timeline, shot: 1, .leading, by: -1)
        #expect(isClose(earlier.edgeTime, 3) && isClose(earlier.newDuration, 3.5))
        #expect(isClose(earlier.removedRange?.start, 3) && isClose(earlier.removedRange?.end, 4))
    }

    @Test func aMovedCutReportsWhereItLanded() throws {
        let timeline = try cutBetweenSpeeds()
        let segments = timeline.segments(sourceDuration: source)
        for (index, edge, delta) in [(0, NLETrimEdge.trailing, 1.0), (0, .trailing, 30), (1, .leading, -1), (1, .leading, 30)] {
            let trimmed = SingleClipTimelineOperations.trimEdge(
                in: timeline, segmentID: segments[index].id, edge: edge, deltaSeconds: delta, sourceDuration: source,
                frameRate: 30, rippleDelete: true
            )
            let made = try #require(trimmed)
            let after = made.timeline.segments(sourceDuration: source)
            #expect(isClose(made.resumeTime, after[1].start, within: 1e-6), "shot \(index) by \(delta)")
            #expect(isClose(made.resumeTime, after[0].end, within: 1e-6))
        }
    }

    @Test func aDragPastTheLimitStopsThere() throws {
        let past = try preview(TimelineEdits(), shot: 0, .trailing, by: 5)
        #expect(!past.changesItem && past.removedRange == nil && past.addedRange == nil)
        #expect(isClose(past.edgeTime, 10))

        var split = TimelineEdits()
        #expect(split.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source) != nil)
        let shortest = try preview(split, shot: 0, .trailing, by: -30)
        #expect(shortest.newDuration > 0 && shortest.edgeTime > 0)
    }

    @Test func aFreezeKeepsItsFrameAndHasNoSound() throws {
        var timeline = TimelineEdits()
        let inserted = timeline.insertFreezeFrame(at: CMTime(value: 5, timescale: 1), duration: CMTime(value: 2, timescale: 1),
                                                  sourceDuration: source)
        #expect(inserted != nil)
        let segments = timeline.segments(sourceDuration: source)
        let index = try #require(segments.firstIndex { $0.isFreeze })
        let longer = try preview(timeline, shot: index, .trailing, by: 1)
        #expect(isClose(longer.newDuration, 3) && !longer.includesAudio)
        #expect(longer.shownTime == segments[index].start)
        #expect(isClose(longer.sourceTime, 5))
    }

    @Test func previewMatchesTheTrimItStandsFor() throws {
        var timeline = TimelineEdits()
        #expect(timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source) != nil)
        let segments = timeline.segments(sourceDuration: source)
        for (index, edge, delta) in [(0, NLETrimEdge.leading, 1.3), (0, .trailing, -0.7), (1, .leading, 0.4), (1, .trailing, -2.2)] {
            let shown = try preview(timeline, shot: index, edge, by: delta)
            let made = try #require(SingleClipTimelineOperations.trimEdge(
                in: timeline, segmentID: segments[index].id, edge: edge, deltaSeconds: delta, sourceDuration: source,
                frameRate: 30, rippleDelete: timeline.rippleDelete
            ))
            #expect(isClose(shown.newDuration, made.newDuration, within: 1e-3), "shot \(index) \(edge.rawValue)")
        }
    }

    // MARK: - Snapping, handles and the tooltip

    @Test func draggedEdgeSnapsToThePlayheadButNotToWhereItStarted() {
        let targets = [NLESnapTarget(time: 4, kind: .cut), NLESnapTarget(time: 6, kind: .cut)]
        func snapped(_ time: Double, playhead: Double? = nil, enabled: Bool = true) -> Double? {
            NLETimelineGeometry.dragSnap(time: time, from: [4], targets: targets, playhead: playhead,
                                         pixelsPerSecond: 100, enabled: enabled)?.snappedTime
        }
        #expect(snapped(4.02) == nil)
        #expect(snapped(5.98) == 6)
        #expect(snapped(5.02, playhead: 5) == 5)
        #expect(snapped(5.98, enabled: false) == nil)
        #expect(snapped(4.02, playhead: 4) == nil, "A playhead on the edge is still where the edge started.")
    }

    @Test func handlesGrowInwardOnlyWhereTheShotIsWideEnough() {
        #expect(NLETimelineGeometry.trimHandleWidth(itemWidth: 200) == 24)
        #expect(NLETimelineGeometry.trimHandleWidth(itemWidth: 72) == 24)
        #expect(NLETimelineGeometry.trimHandleWidth(itemWidth: 60) == 18)
        #expect(NLETimelineGeometry.trimHandleWidth(itemWidth: 30) == 8)
        #expect(NLETimelineGeometry.trimHandleWidth(itemWidth: 20) == nil)
        #expect(NLETimelineGeometry.trimHandleWidth(itemWidth: 72, leadingCover: 12) == 18)
    }

    @Test func tooltipStaysInView() {
        func origin(_ center: Double) -> Double {
            NLETimelineGeometry.tooltipOrigin(center: center, width: 100, visibleStart: 200, visibleEnd: 600)
        }
        #expect(origin(400) == 350)
        #expect(origin(210) == 200)
        #expect(origin(595) == 500)
        #expect(origin(-50) == 200)
    }
}
