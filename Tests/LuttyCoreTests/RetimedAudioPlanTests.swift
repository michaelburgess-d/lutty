import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RetimedAudioPlanTests {
    private struct Run: Equatable, CustomStringConvertible {
        var edited: Range<Int64>
        var source: Range<Int64>?
        var rate: RationalRate?
        var fadeIn = 0
        var fadeOut = 0
        var description: String {
            "\(edited) from \(source.map { "\($0)" } ?? "silence"), rate \(rate?.value ?? 1), fades \(fadeIn) and \(fadeOut)"
        }
    }

    private func expect(_ plan: RetimedAudioPlan, _ name: String, frames: Int, _ runs: [Run],
                        sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(plan.totalFrames == frames, "\(name)", sourceLocation: sourceLocation)
        #expect(plan.runs.map {
            Run(edited: $0.editedFrames, source: $0.sourceFrames, rate: $0.rate, fadeIn: $0.fadeInFrames,
                fadeOut: $0.fadeOutFrames)
        } == runs, "\(name)", sourceLocation: sourceLocation)
    }

    @Test func audibleCutsRateChangesGapsAndHoldsKeepTheirOwnBoundaries() throws {
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        expect(try plan([
            segment(edited: 0..<9_600, source: 0..<9_600),
            segment(edited: 9_600..<19_200, source: 19_200..<28_800),
            segment(.gap, edited: 19_200..<21_600, source: 28_800..<31_200),
            segment(.freeze, edited: 21_600..<26_400, source: 31_200..<31_200),
            segment(edited: 26_400..<36_000, source: 31_200..<36_000, rate: half),
            segment(edited: 36_000..<38_400, source: 36_000..<40_800, rate: double),
        ], track: 0..<40_800), "cuts, a gap, a hold and two speeds", frames: 3_840, [
            Run(edited: 0..<960, source: 0..<960, fadeOut: 384),
            Run(edited: 960..<1_920, source: 1_920..<2_880, fadeIn: 384, fadeOut: 384),
            Run(edited: 1_920..<2_160), Run(edited: 2_160..<2_640),
            Run(edited: 2_640..<3_600, source: 3_120..<3_600, rate: half, fadeIn: 384, fadeOut: 384),
            Run(edited: 3_600..<3_840, source: 3_600..<4_080, rate: double, fadeIn: 108, fadeOut: 108),
        ])

        // The sound can start later and end earlier than the picture.
        let slowed = [segment(edited: 0..<480_000, source: 0..<240_000, rate: half)]
        expect(try plan(slowed, track: 24_000..<216_000), "a short track at half speed", frames: 48_000, [
            Run(edited: 0..<4_800),
            Run(edited: 4_800..<43_200, source: 2_400..<21_600, rate: half, fadeIn: 384, fadeOut: 384),
            Run(edited: 43_200..<48_000),
        ])
        // A track that starts at frame 3,600.25 is heard from edited frame 7,200.5.
        let late = try RetimedAudioPlan(segments: slowed, trackRange: CMTimeRange(
            start: CMTime(value: 14_401, timescale: 192_000), end: time(240_000)), sampleRate: 48_000)
        #expect(late.totalFrames == 48_000)
        #expect(late.runs.map(\.editedFrames) == [0..<7_201, 7_201..<48_000])
        #expect(late.runs.map(\.sourceFrames) == [nil, 3_601..<24_000])
        // Frame 2 is before the track's start at 2.4. Frame 6 is inside its end at 6.6.
        expect(try plan([segment(edited: 0..<80, source: 0..<80)], track: 24..<66), "a track between frames", frames: 8, [
            Run(edited: 0..<3), Run(edited: 3..<7, source: 3..<7, fadeIn: 2, fadeOut: 2), Run(edited: 7..<8),
        ])
    }

    @Test func fractionalSpeedSplitsMergeBeforeAnEditedSectionCollapses() throws {
        let rate = try #require(RationalRate(numerator: 2, denominator: 3))
        for (name, segments) in [
            "whole": [segment(edited: 0..<30, source: 0..<20, rate: rate)],
            "split": [
                segment(edited: 0..<3, source: 0..<2, rate: rate), segment(edited: 3..<12, source: 2..<8, rate: rate),
                segment(edited: 12..<30, source: 8..<20, rate: rate),
            ],
        ] {
            expect(try plan(segments, track: 0..<20), "\(name) clip at two thirds speed", frames: 3,
                   [Run(edited: 0..<3, source: 0..<2, rate: rate, fadeOut: 1)])
        }

        // With a +1 frame offset, frame 0 would read before the cut and source frame 3 would need a longer
        // edited range. Silence fills the first frame.
        let unit = try #require(RationalRate(numerator: 1, denominator: 1))
        let hold = segment(.freeze, edited: 0..<2, source: 16..<16)
        for (name, segments) in [
            "whole": [hold, segment(edited: 2..<24, source: 16..<38)],
            "split": [hold, segment(edited: 2..<9, source: 16..<23, rate: unit), segment(edited: 9..<24, source: 23..<38)],
        ] {
            expect(try plan(segments, track: 0..<100), "\(name) clip after a short hold", frames: 2,
                   [Run(edited: 0..<1), Run(edited: 1..<2, source: 2..<3)])
        }

        let offset = try plan([
            segment(.freeze, edited: 0..<15, source: 0..<0), segment(edited: 15..<45, source: 0..<30),
        ], track: 0..<50)
        #expect(offset.totalFrames == 5, "A negative half frame rounds away from zero.")
        #expect(offset.runs.map(\.editedFrames) == [0..<2, 2..<5])
        #expect(offset.runs.map(\.sourceFrames) == [nil, 0..<3])

        let collapsed = try plan([
            segment(edited: 0..<15, source: 0..<15), segment(edited: 15..<16, source: 100..<101),
            segment(edited: 16..<25, source: 31..<40),
        ], track: 0..<200)
        #expect(collapsed.totalFrames == 3, "A middle section shorter than a frame doesn't move the ones around it.")
        #expect(collapsed.runs.map(\.editedFrames) == [0..<2, 2..<3])
        #expect(collapsed.runs.map(\.sourceFrames) == [0..<2, nil])

        expect(try plan([segment(edited: 0..<4, source: 0..<4)], track: 0..<80), "a clip under half a frame", frames: 0, [])
        expect(try plan([segment(edited: 0..<10, source: 0..<10)], track: 10..<20), "a track after the clip", frames: 1,
               [Run(edited: 0..<1)])
        let slow = try #require(RationalRate(numerator: 1, denominator: 10))
        expect(try plan([segment(edited: 0..<40, source: 0..<4, rate: slow)], track: 0..<100),
               "slow motion with less than a source frame", frames: 4, [Run(edited: 0..<4)])
    }

    // Fixtures use tenths of a 48 kHz sample to express exact sub-sample cuts.
    private func time(_ ticks: Int64) -> CMTime { CMTime(value: ticks, timescale: 480_000) }

    private func plan(_ segments: [TimelineSegment], track: Range<Int64>) throws -> RetimedAudioPlan {
        try RetimedAudioPlan(segments: segments,
                             trackRange: CMTimeRange(start: time(track.lowerBound), end: time(track.upperBound)),
                             sampleRate: 48_000)
    }

    private func segment(_ kind: TimelineSegment.Kind = .clip, edited: Range<Int64>,
                         source: Range<Int64>, rate: RationalRate? = nil) -> TimelineSegment {
        TimelineSegment(kind: kind, rationalRate: rate, startTime: time(edited.lowerBound), endTime: time(edited.upperBound),
                        sourceStartTime: time(source.lowerBound), sourceEndTime: time(source.upperBound))
    }
}
