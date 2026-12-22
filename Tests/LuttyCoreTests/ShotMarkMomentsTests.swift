import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// Shot Marks in clips made up in code. No real clip with one was at hand.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ShotMarkMomentsTests {
    private func clip(_ marks: [(Int, String)], _ body: (URL) throws -> Void) throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(SonyFixture.Clip(xml: SonyFixture.xml(marks: marks)).bytes).write(to: file)
        try body(file)
    }

    @Test func suggestsAMomentAtEachMark() throws {
        try clip([(100, "_ShotMark1"), (125, "_ShotMark2"), (249, "_ShotMark1")]) { file in
            let moments = ShotMarkMoments.suggestions(for: file)
            #expect(moments.map(\.sourceTime.seconds) == [4, 5, 9.96])
            #expect(moments.map(\.label) == ["Shot Mark 1", "Shot Mark 2", "Shot Mark 1"])
            #expect(moments.map(\.sourceStart.seconds) == [2, 3, 7.96] && moments.map(\.sourceEnd.seconds) == [7, 8, 10])
            #expect(moments.allSatisfy { $0.state == .suggested && $0.origin == .user && $0.reasons == [.manual] })
            #expect(Set(moments.map(\.id)).count == 3)
        }
        try clip([]) { #expect(ShotMarkMoments.suggestions(for: $0).isEmpty) }
    }

    @Test func readingAgainAddsNothing() throws {
        let marks = [(100, "_ShotMark1"), (125, "_ShotMark2")]
        var first: [Moment] = []
        try clip(marks) { first = ShotMarkMoments.suggestions(for: $0) }
        // A copy under another name gives the same moments.
        try clip(marks) { #expect(ShotMarkMoments.suggestions(for: $0) == first) }

        var committed = ClipMoments()
        try committed.upsert(first[0].withState(.dismissed))
        // The dismissed mark stays away. The other one shows, although most of it overlaps the first.
        #expect(ClipMoments.resolve(committed: committed, suggested: first).map(\.id) == [first[1].id])
        try committed.upsert(first[1].withState(.kept))
        let resolved = ClipMoments.resolve(committed: committed, suggested: first)
        #expect(resolved.map(\.id) == [first[1].id] && resolved.map(\.state) == [.kept])
        let stored = try JSONDecoder().decode(ClipMoments.self, from: JSONEncoder().encode(committed))
        #expect(ClipMoments.resolve(committed: stored, suggested: first).count == 1)
    }

    @Test func detectedMomentsStillYieldToDismissedOnes() throws {
        try clip([(100, "_ShotMark1")]) { file in
            let mark = try #require(ShotMarkMoments.suggestions(for: file).first)
            let detected = try Moment(sourceTime: mark.sourceTime, sourceStart: mark.sourceStart, sourceEnd: mark.sourceEnd,
                                      origin: .auto, score: 0.5, reasons: [.motion], state: .suggested)
            var committed = ClipMoments()
            try committed.upsert(mark.withState(.dismissed))
            #expect(ClipMoments.resolve(committed: committed, suggested: [detected]).isEmpty)
        }
    }

    @Test func leavesOutMarksInRemovedFootage() throws {
        try clip([(25, "_ShotMark1"), (200, "_ShotMark2")]) { file in
            var timeline = TimelineEdits()
            let duration = CMTime(value: 10, timescale: 1)
            let changed = timeline.keepOnly(sourceRanges: [CMTime(value: 7, timescale: 1)..<duration], sourceDuration: duration)
            #expect(changed)
            let moments = ShotMarkMoments.suggestions(for: file, timeline: timeline)
            #expect(moments.map(\.label) == ["Shot Mark 2"] && moments.first?.sourceStart.seconds == 7)
        }
    }
}
