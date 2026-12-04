import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RetimedAudioPlanTests {
    @Test func trackLeadsAndTailsUseTheTracksOwnExactTimes() throws {
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let segments = [segment(edited: 0..<480_000, source: 0..<240_000, rate: half)]
        let first = try plan(segments, track: 24_000..<216_000)
        #expect(first.sampleRate == 48_000)
        #expect(first.totalFrames == 48_000)
        #expect(first.runs.map(\.editedFrames) == [0..<4_800, 4_800..<43_200, 43_200..<48_000])
        #expect(first.runs.map(\.sourceFrames) == [nil, 2_400..<21_600, nil])
        #expect(first.runs.map(\.rate) == [nil, half, nil])
        #expect(first.runs.map(\.fadeInFrames) == [0, 384, 0])
        #expect(first.runs.map(\.fadeOutFrames) == [0, 384, 0])

        // A 3,600.25-frame track start maps to 7,200.5 edited frames.
        let secondRange = CMTimeRange(start: CMTime(value: 14_401, timescale: 192_000),
                                      end: time(240_000))
        let second = try RetimedAudioPlan(segments: segments, trackRange: secondRange, sampleRate: 48_000)
        #expect(second.totalFrames == 48_000)
        #expect(second.runs.map(\.editedFrames) == [0..<7_201, 7_201..<48_000])
        #expect(second.runs.map(\.sourceFrames) == [nil, 3_601..<24_000])
    }

    @Test func audibleCutsRateChangesGapsAndHoldsKeepTheirOwnBoundaries() throws {
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let result = try plan([
            segment(edited: 0..<9_600, source: 0..<9_600),
            segment(edited: 9_600..<19_200, source: 19_200..<28_800),
            segment(.gap, edited: 19_200..<21_600, source: 28_800..<31_200),
            segment(.freeze, edited: 21_600..<26_400, source: 31_200..<31_200),
            segment(edited: 26_400..<36_000, source: 31_200..<36_000, rate: half),
            segment(edited: 36_000..<38_400, source: 36_000..<40_800, rate: double),
        ], track: 0..<40_800)
        #expect(result.totalFrames == 3_840)
        #expect(result.runs.map(\.editedFrames) == [
            0..<960, 960..<1_920, 1_920..<2_160, 2_160..<2_640, 2_640..<3_600, 3_600..<3_840,
        ])
        #expect(result.runs.map(\.sourceFrames) == [
            0..<960, 1_920..<2_880, nil, nil, 3_120..<3_600, 3_600..<4_080,
        ])
        #expect(result.runs.map(\.rate) == [nil, nil, nil, nil, half, double])
        #expect(result.runs.map(\.fadeInFrames) == [0, 384, 0, 0, 384, 108])
        #expect(result.runs.map(\.fadeOutFrames) == [384, 384, 0, 0, 384, 108])
    }

    @Test func fractionalTrackCoveragePadsTheUnitCopyWithoutShiftingIt() throws {
        let result = try plan([segment(edited: 0..<80, source: 0..<80)], track: 24..<66)
        #expect(result.totalFrames == 8)
        // Frame 2 is earlier than the physical track start at 2.4. Frame 6 is inside its end at 6.6.
        #expect(result.runs.map(\.editedFrames) == [0..<3, 3..<7, 7..<8])
        #expect(result.runs.map(\.sourceFrames) == [nil, 3..<7, nil])
        #expect(result.runs.map(\.fadeInFrames) == [0, 2, 0])
        #expect(result.runs.map(\.fadeOutFrames) == [0, 2, 0])
    }

    @Test func unitSplitRetainsTheAffineOffsetWithOneFrameOfAudio() throws {
        let unit = try #require(RationalRate(numerator: 1, denominator: 1))
        let hold = segment(.freeze, edited: 0..<2, source: 16..<16)
        let whole = try plan([hold, segment(edited: 2..<24, source: 16..<38)], track: 0..<100)
        let split = try plan([
            hold,
            segment(edited: 2..<9, source: 16..<23, rate: unit),
            segment(edited: 9..<24, source: 23..<38),
        ], track: 0..<100)
        #expect(split.totalFrames == 2)
        #expect(split.runs == whole.runs)
        // With a +1 frame affine offset, frame 0 would read before the cut and source
        // frame 3 would require extending the edited range. Silence fills the first frame.
        #expect(split.runs.map(\.editedFrames) == [0..<1, 1..<2])
        #expect(split.runs.map(\.sourceFrames) == [nil, 2..<3])
        #expect(split.runs.map(\.rate) == [nil, nil])
        #expect(split.runs.map(\.fadeInFrames) == [0, 0])
        #expect(split.runs.map(\.fadeOutFrames) == [0, 0])
    }

    @Test func negativeHalfFrameAffineOffsetRoundsAwayFromZero() throws {
        let result = try plan([
            segment(.freeze, edited: 0..<15, source: 0..<0),
            segment(edited: 15..<45, source: 0..<30),
        ], track: 0..<50)
        #expect(result.totalFrames == 5)
        #expect(result.runs.map(\.editedFrames) == [0..<2, 2..<5])
        #expect(result.runs.map(\.sourceFrames) == [nil, 0..<3])
    }

    @Test func fractionalSpeedSplitsMergeBeforeAnEditedSectionCollapses() throws {
        let rate = try #require(RationalRate(numerator: 2, denominator: 3))
        let whole = try plan([segment(edited: 0..<30, source: 0..<20, rate: rate)], track: 0..<20)
        let split = try plan([
            segment(edited: 0..<3, source: 0..<2, rate: rate),
            segment(edited: 3..<12, source: 2..<8, rate: rate),
            segment(edited: 12..<30, source: 8..<20, rate: rate),
        ], track: 0..<20)
        #expect(split.runs == whole.runs)
        #expect(split.totalFrames == 3)
        #expect(split.runs.map(\.editedFrames) == [0..<3])
        #expect(split.runs.map(\.sourceFrames) == [0..<2])
        #expect(split.runs.map(\.rate) == [rate])
        #expect(split.runs.map(\.fadeInFrames) == [0])
        #expect(split.runs.map(\.fadeOutFrames) == [1])
    }

    @Test func fractionalCutsTileByAbsoluteBoundariesWhenAMiddleSectionCollapses() throws {
        let result = try plan([
            segment(edited: 0..<15, source: 0..<15),
            segment(edited: 15..<16, source: 100..<101),
            segment(edited: 16..<25, source: 31..<40),
        ], track: 0..<200)
        #expect(result.totalFrames == 3)
        #expect(result.runs.map(\.editedFrames) == [0..<2, 2..<3])
        #expect(result.runs.map(\.sourceFrames) == [0..<2, nil])

        let vanished = try plan([segment(edited: 0..<4, source: 0..<4)], track: 0..<80)
        #expect(vanished.totalFrames == 0)
        #expect(vanished.runs.isEmpty)
        let disjoint = try plan([segment(edited: 0..<10, source: 0..<10)], track: 10..<20)
        #expect(disjoint.runs.map(\.editedFrames) == [0..<1])
        #expect(disjoint.runs.map(\.sourceFrames) == [nil])
    }

    @Test func stretchedSpanWithNoQuantizedSourceFramesIsSilence() throws {
        let slow = try #require(RationalRate(numerator: 1, denominator: 10))
        let result = try plan([segment(edited: 0..<40, source: 0..<4, rate: slow)], track: 0..<100)
        #expect(result.totalFrames == 4)
        #expect(result.runs.map(\.editedFrames) == [0..<4])
        #expect(result.runs.map(\.sourceFrames) == [nil])
        #expect(result.runs.map(\.rate) == [nil])
    }

    @Test func rejectsInvalidRatesTimelinesAndFrameOverflow() throws {
        let track = CMTimeRange(start: .zero, end: time(100))
        for sampleRate in [0, -48_000, 44_100.5, .nan, .infinity, Double(Int32.max) + 1] {
            #expect(throws: LuttyError.self) {
                try RetimedAudioPlan(segments: [], trackRange: track, sampleRate: sampleRate)
            }
        }
        for badSegments in [
            [segment(edited: 10..<20, source: 10..<20)],
            [segment(edited: 0..<20, source: 0..<10)],
            [segment(.freeze, edited: 0..<20, source: 10..<20)],
        ] {
            #expect(throws: LuttyError.self) {
                try RetimedAudioPlan(segments: badSegments, trackRange: track, sampleRate: 48_000)
            }
        }
        #expect(throws: LuttyError.self) {
            try RetimedAudioPlan(segments: [], trackRange: .invalid, sampleRate: 48_000)
        }
        let huge = CMTime(value: Int64.max, timescale: 2)
        let hold = segment(.freeze, start: .zero, end: huge, sourceStart: .zero, sourceEnd: .zero)
        let largest = try RetimedAudioPlan(segments: [hold], trackRange: track, sampleRate: 2)
        #expect(largest.totalFrames == Int64.max)
        #expect(largest.runs.map(\.editedFrames) == [0..<Int64.max])
        #expect(throws: LuttyError.self) {
            try RetimedAudioPlan(segments: [hold], trackRange: track, sampleRate: 3)
        }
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
        segment(kind, start: time(edited.lowerBound), end: time(edited.upperBound),
                sourceStart: time(source.lowerBound), sourceEnd: time(source.upperBound), rate: rate)
    }

    private func segment(_ kind: TimelineSegment.Kind, start: CMTime, end: CMTime,
                         sourceStart: CMTime, sourceEnd: CMTime, rate: RationalRate? = nil) -> TimelineSegment {
        let id = UUID()
        return TimelineSegment(id: id, sectionID: id, kind: kind, rationalRate: rate,
                               start: start.seconds, end: end.seconds,
                               sourceStart: sourceStart.seconds, sourceEnd: sourceEnd.seconds,
                               startTime: start, endTime: end, sourceStartTime: sourceStart, sourceEndTime: sourceEnd,
                               usesRetimeMath: true)
    }
}
