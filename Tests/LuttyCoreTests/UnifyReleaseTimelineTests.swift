import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify

struct UnifyReleaseTimelineTests {
    @Test(.fastTest, .timeLimit(.minutes(1)))
    func matchesScanAtOverlapCutGapAndEndAfterDecodeAndRandomSeeks() throws {
        var original = try planWithPhotos(4)
        original.segments[0].duration = 1.25
        original.segments[3].start = 3.5
        let data = try JSONEncoder().encode(original)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["hasOrderedBoundaries"] == nil)
        let decoded = try JSONDecoder().decode(UnifyPlan.self, from: data)
        #expect(decoded == original && decoded.hasOrderedBoundaries)

        var boundary = UnifyTimelineBoundary()
        var previous: Double?
        let times: [Double] = [-1, 0, 1 - 0.5e-9, 1, 1.125, 1.25 - 1e-9, 1.25,
                               2, 3.2, 3.5, 4.5, 8, 0.5, 1.125, 1.25, 2, 4.5]
        for time in times {
            let expected = legacySegments(decoded, at: time)
            #expect(decoded.activeSegments(at: time) == expected)
            #expect(decoded.activeSegments(at: time, cursor: &boundary, previousTime: previous) == expected)
            previous = max(0, time)
        }
        #expect(decoded.activeSegments(at: 1.125).map(\.index) == [0, 1])
        #expect(decoded.activeSegments(at: 2).map(\.index) == [2])
        #expect(decoded.activeSegments(at: 4.5).map(\.index) == [3])

        // An older or externally edited storyboard can have a long overlapping interval or out-of-order starts.
        original.segments[0].duration = 3.8
        original.segments.swapAt(1, 2)
        let unordered = try JSONDecoder().decode(UnifyPlan.self, from: JSONEncoder().encode(original))
        #expect(!unordered.hasOrderedBoundaries)
        for time in times {
            let expected = legacySegments(unordered, at: time)
            #expect(unordered.activeSegments(at: time) == expected)
            #expect(unordered.activeSegments(at: time, cursor: &boundary, previousTime: previous) == expected)
        }
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func watchdogStopsUnreadyInputsAndRestartsOnEachProgressTransition() async throws {
        let epoch = ContinuousClock.now
        let pump = UnifyWriterPump(timeout: .milliseconds(5))
        var time = epoch
        var polls = 0
        do {
            try await pump.run(now: { time }) {
                polls += 1
                time = time.advanced(by: .milliseconds(1))
                return (false, false)
            }
            Issue.record("A permanently unready input should time out")
        } catch {
            #expect(error.localizedDescription.contains("encoder stalled"))
            #expect(polls == 5)
        }

        time = epoch
        polls = 0
        try await pump.run(now: { time }) {
            polls += 1
            time = time.advanced(by: .milliseconds(1))
            return (polls % 4 == 0, polls == 12)
        }
        #expect(polls == 12)
    }

    private func planWithPhotos(_ count: Int) throws -> UnifyPlan {
        var options = UnifyOptions(style: .slideshow)
        options.fps = 30
        options.photoSeconds = 1
        options.transition = .cut
        let items = (0..<count).map {
            UnifyItem(url: URL(fileURLWithPath: "/photo-\($0).jpg"), kind: .photo, width: 64, height: 36)
        }
        return try Unify.plan(items: items, options: options)
    }

    private func legacySegments(_ plan: UnifyPlan, at seconds: Double) -> [UnifyPlan.Segment] {
        let time = max(0, seconds)
        let visible = plan.segments.filter { $0.start <= time + 1e-9 && time < $0.end - 1e-9 }.suffix(2)
        if visible.isEmpty, let last = plan.segments.last(where: { $0.start <= time }) { return [last] }
        return Array(visible)
    }
}
