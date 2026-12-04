import Foundation
import Testing
@testable import LuttyCore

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
    func thousandSegmentsOperationCount() throws {
        guard ProcessInfo.processInfo.environment["LUTTY_UNIFY_TIMELINE_BENCHMARK"] == "1" else { return }
        let plan = try planWithPhotos(1_000)
        #expect(plan.segments.count == 1_000 && plan.frameCount == 30_000 && plan.hasOrderedBoundaries)
        var cursor = UnifyTimelineBoundary()
        var startChecks = 0
        var pictureCandidates = 0
        var production = UnifyTimelineBoundary()
        var previous: Double?
        for frame in 0..<plan.frameCount {
            let time = Double(frame) / Double(plan.fps)
            cursor.advance(upTo: plan.segments.count) {
                startChecks += 1
                return plan.segments[$0].start <= time + 1e-9
            }
            pictureCandidates += min(2, cursor.index)
            let visible = plan.activeSegments(at: time, cursor: &production, previousTime: previous)
            #expect(production.index == cursor.index)
            #expect(visible.first?.index == frame / plan.fps)
            previous = time
        }
        #expect(startChecks <= plan.frameCount + plan.segments.count)
        #expect(startChecks + pictureCandidates < 100_000)

        var started = UnifyTimelineBoundary()
        var ended = UnifyTimelineBoundary()
        var audioCandidates = 0
        var audioChecks = 0
        let blocks = Array(stride(from: 0, to: plan.segments.count * 48_000, by: 4_096))
        for sample in blocks {
            let start = Double(sample) / 48_000
            let end = Double(sample + 4_096) / 48_000
            started.advance(upTo: plan.segments.count) {
                audioChecks += 1
                return plan.segments[$0].start < end
            }
            ended.advance(upTo: started.index) {
                audioChecks += 1
                return plan.segments[$0].end <= start
            }
            audioCandidates += started.index - ended.index
        }
        #expect(audioChecks + audioCandidates < 4 * blocks.count)
        print("Unify 1,000 segments, \(plan.frameCount) frames, \(blocks.count) blocks: picture \(startChecks + pictureCandidates) checks, audio \(audioChecks + audioCandidates) checks")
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
