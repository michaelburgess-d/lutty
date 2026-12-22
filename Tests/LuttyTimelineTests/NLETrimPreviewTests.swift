import CoreMedia
import Foundation
import LuttyTestSupport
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

    private struct Shown {
        var edge: Double?
        var duration: Double
        var removed: ClosedRange<Double>?
        var added: ClosedRange<Double>?
    }

    private func expect(_ preview: NLETrimPreview, _ name: String, _ expected: Shown,
                        sourceLocation: SourceLocation = #_sourceLocation) {
        if let edge = expected.edge { #expect(isClose(preview.edgeTime, edge), "\(name)", sourceLocation: sourceLocation) }
        #expect(isClose(preview.newDuration, expected.duration), "\(name)", sourceLocation: sourceLocation)
        for (range, wanted) in [(preview.removedRange, expected.removed), (preview.addedRange, expected.added)] {
            #expect((range == nil) == (wanted == nil), "\(name)", sourceLocation: sourceLocation)
            guard let wanted else { continue }
            #expect(isClose(range?.start, wanted.lowerBound) && isClose(range?.end, wanted.upperBound), "\(name)",
                    sourceLocation: sourceLocation)
        }
    }

    @Test func previewShadesWhatGoesAndShowsTheNewEndFrame() throws {
        let whole = TimelineEdits()
        let shot = try #require(whole.segments(sourceDuration: source).first).id
        func trimmed(_ edge: NLETrimEdge, _ delta: Double) throws -> TimelineEdits {
            try #require(SingleClipTimelineOperations.trimEdge(
                in: whole, segmentID: shot, edge: edge, deltaSeconds: delta, sourceDuration: source, rippleDelete: true)).timeline
        }

        let head = try preview(whole, shot: 0, .leading, by: 2)
        expect(head, "head in", Shown(edge: 2, duration: 8, removed: 0...2))
        #expect(head.changesItem && head.includesAudio && isClose(head.sourceTime, 2) && isClose(head.shownTime, 2))
        let tail = try preview(whole, shot: 0, .trailing, by: -3)
        expect(tail, "tail in", Shown(edge: 7, duration: 7, removed: 7...10))
        // The last frame shown is the one before the cut, not the first that goes.
        let tailFrame = try #require(tail.shownTime)
        #expect(tailFrame < 7 && isClose(tailFrame, 7))

        // Footage put back before the start has nowhere to be outlined, and the playhead can't reach its frame.
        let back = try preview(try trimmed(.leading, 2), shot: 0, .leading, by: -1)
        expect(back, "head out", Shown(edge: -1, duration: 9))
        #expect(isClose(back.sourceTime, 1) && back.shownTime == nil)
        expect(try preview(try trimmed(.trailing, -3), shot: 0, .trailing, by: 1), "tail out", Shown(duration: 8, added: 7...8))

        let past = try preview(whole, shot: 0, .trailing, by: 5)
        expect(past, "past the end", Shown(edge: 10, duration: 10))
        #expect(!past.changesItem)

        var frozen = TimelineEdits()
        #expect(frozen.insertFreezeFrame(at: CMTime(value: 5, timescale: 1), duration: CMTime(value: 2, timescale: 1),
                                         sourceDuration: source) != nil)
        let segments = frozen.segments(sourceDuration: source)
        let index = try #require(segments.firstIndex { $0.isFreeze })
        let longer = try preview(frozen, shot: index, .trailing, by: 1)
        #expect(isClose(longer.newDuration, 3) && !longer.includesAudio)
        #expect(longer.shownTime == segments[index].start && isClose(longer.sourceTime, 5))
    }

    @Test func previewMatchesTheTrimItStandsFor() throws {
        var even = TimelineEdits()
        #expect(even.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source) != nil)
        // The second shot plays 6 s of footage at double speed, so it lasts 3 s.
        var mixed = even
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let second = try #require(mixed.segments(sourceDuration: source).last).id
        let sped = mixed.setSpeed(segmentID: second, rate: double, sourceDuration: source)
        #expect(sped)

        // Moving the cut takes footage from the neighbour, as long as it is drawn there.
        expect(try preview(even, shot: 0, .trailing, by: 1), "same speed", Shown(edge: 5, duration: 5, removed: 4...5))
        expect(try preview(mixed, shot: 0, .trailing, by: 1), "into the faster shot", Shown(edge: 5, duration: 5, removed: 4...4.5))
        expect(try preview(mixed, shot: 1, .leading, by: 1), "the same from its other side",
               Shown(edge: 5, duration: 2.5, removed: 4...4.5))
        expect(try preview(mixed, shot: 1, .leading, by: -1), "into the slower shot", Shown(edge: 3, duration: 3.5, removed: 3...4))
        let shortest = try preview(even, shot: 0, .trailing, by: -30)
        #expect(shortest.newDuration > 0 && shortest.edgeTime > 0)

        for (name, timeline) in ["even": even, "mixed": mixed] {
            let shots = timeline.segments(sourceDuration: source)
            for (index, edge, delta) in [
                (0, NLETrimEdge.leading, 1.3), (0, .trailing, -0.7), (0, .trailing, 1), (0, .trailing, 30),
                (1, .leading, 0.4), (1, .leading, -1), (1, .leading, 30), (1, .trailing, -2.2),
            ] {
                let label: Comment = "\(name), shot \(index) \(edge.rawValue) by \(delta)"
                let shown = try preview(timeline, shot: index, edge, by: delta)
                let made = try #require(SingleClipTimelineOperations.trimEdge(
                    in: timeline, segmentID: shots[index].id, edge: edge, deltaSeconds: delta, sourceDuration: source,
                    frameRate: 30, rippleDelete: timeline.rippleDelete
                ))
                #expect(isClose(shown.newDuration, made.newDuration, within: 1e-3), label)
                let after = made.timeline.segments(sourceDuration: source)
                #expect(isClose(shown.newDuration, after[index].end - after[index].start, within: 1e-3), label)
                // The playhead resumes at the cut that moved.
                if (index, edge) == (0, .trailing) || (index, edge) == (1, .leading) {
                    #expect(isClose(made.resumeTime, after[1].start, within: 1e-6), label)
                }
            }
        }
    }
}
