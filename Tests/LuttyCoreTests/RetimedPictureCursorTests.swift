import AVFoundation
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)))
struct RetimedPictureCursorTests {
    @Test(.fastTest, arguments: [Int32(1), 3])
    func offGridJoinUsesOriginalDecodedPTS(rateDenominator: Int32) throws {
        let rate = try #require(RationalRate(numerator: 7, denominator: rateDenominator))
        let join = CMTime(value: 7 + Int64(rateDenominator), timescale: 7)
        let lead = segment(edited: span(0..<30), source: span(0..<30))
        let fast = segment(edited: time(30)..<join, source: span(30..<60), rate: rate)
        let tail = segment(edited: join..<(join + time(15)), source: span(60..<75))
        let source = SyntheticSource(Array(0..<75))
        let cursor = try RetimedPictureCursor(segments: [lead, fast, tail], frameDuration: time(1),
                                              readSample: source.next)

        let expectedIDs = rateDenominator == 1
            ? [28, 29, 30, 37, 44, 51, 58, 60, 61, 62, 63, 64]
            : [28, 29, 30, 32, 34, 37, 39, 41, 44, 46, 48, 51, 53, 55, 58, 60, 61]
        let incomingTick = rateDenominator == 1 ? 35 : 43
        let frames = try take(28 + expectedIDs.count, from: cursor)
        for (index, id) in expectedIDs.enumerated() {
            let tick = 28 + index
            let frame = frames[tick]
            #expect(frame.editedTime == time(Int64(tick)))
            #expect(frame.sample?.time == time(Int64(id)))
            #expect(try Self.frameID(frame) == id)
            let owner = tick < 30 ? lead : (tick < incomingTick ? fast : tail)
            #expect(frame.sectionID == owner.sectionID)
        }
        let exactTick = rateDenominator == 1 ? 32 : 36
        #expect(frames[exactTick].sourceTime == time(44))
        let incomingSourceTime = CMTime(value: rateDenominator == 1 ? 425 : 421, timescale: 210)
        #expect(frames[incomingTick].sourceTime == incomingSourceTime)
    }

    @Test(.fastTest)
    func framesRepeatSkipOrStayBlackAsTheSourceAllows() throws {
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        struct Case {
            var name: String
            var segments: [TimelineSegment]
            var decoded: [Int64]
            var gaps: [CMTimeRange] = []
            /// The source frame shown at each output frame. Nil is black.
            var shown: [Int?]
            var sourceTimes: [Int: CMTime]
        }
        let cases = [
            Case(name: "half speed repeats and double speed skips", segments: [
                segment(edited: span(0..<6), source: span(0..<3), rate: half),
                segment(edited: span(6..<9), source: span(3..<9), rate: double),
            ], decoded: Array(0..<9), shown: [0, 0, 1, 1, 2, 2, 3, 5, 7],
               sourceTimes: [1: CMTime(value: 1, timescale: 60), 7: time(5)]),
            Case(name: "the track starts late and has no frame at the cut", segments: [
                segment(edited: span(0..<4), source: span(0..<4)), segment(edited: span(4..<7), source: span(5..<8)),
            ], decoded: [2, 3, 6, 7], shown: [nil, nil, 2, 3, nil, 6, 7], sourceTimes: [0: .zero, 4: time(5)]),
            Case(name: "the track stops and resumes late", segments: [segment(edited: span(0..<8), source: span(0..<8))],
                 decoded: [0, 1, 6, 7], gaps: [CMTimeRange(start: time(2), end: time(5))],
                 shown: [0, 1, nil, nil, nil, nil, 6, 7], sourceTimes: [2: time(2)]),
            Case(name: "the source ends early, and only its own section holds the last frame", segments: [
                segment(edited: span(0..<3), source: span(0..<3)), segment(edited: span(3..<5), source: span(3..<5)),
            ], decoded: [0], shown: [0, 0, 0, nil, nil], sourceTimes: [2: time(2), 3: time(3)]),
        ]
        for test in cases {
            let source = SyntheticSource(test.decoded)
            let cursor = try RetimedPictureCursor(segments: test.segments, frameDuration: time(1),
                                                  sourceGaps: test.gaps, readSample: source.next)
            let frames = try take(test.shown.count, from: cursor)
            #expect(try frames.map(Self.frameID) == test.shown, "\(test.name)")
            for frame in frames {
                let owner = try #require(TimelineSegment.containing(frame.editedTime, in: test.segments))
                #expect(frame.sectionID == owner.sectionID, "\(test.name)")
            }
            for (index, time) in test.sourceTimes { #expect(frames[index].sourceTime == time, "\(test.name)") }
            #expect(try cursor.next() == nil, "\(test.name)")
            #expect(source.readCount <= test.decoded.count + 1, "\(test.name) reads on after the source ends")
        }
    }

    @Test(.fastTest)
    func outputFramesAndSteppingShareOneExactGrid() throws {
        let step = CMTime(value: 1_001, timescale: 30_000)
        let timeline = [segment(edited: span(0..<10), source: span(0..<10))]
        // A frame that starts exactly at the end isn't shown.
        for (end, count) in [
            (CMTime(value: 5_005, timescale: 30_000), 5), (CMTime(value: 5_006, timescale: 30_000), 6), (.zero, 0),
        ] {
            let source = SyntheticSource(Array(0..<10))
            let cursor = try RetimedPictureCursor(segments: timeline, frameDuration: step, truncateAt: end,
                                                  readSample: source.next)
            let frames = try take(count, from: cursor)
            for (index, frame) in frames.enumerated() {
                let expected = CMTime(value: Int64(index) * 1_001, timescale: 30_000)
                #expect(frame.editedTime == expected && frame.sourceTime == expected)
                #expect(!frame.editedTime.hasBeenRounded)
                #expect(try Self.frameID(frame) == index)
                #expect(TimelineTimeMath.steppedOutputTime(from: .zero, by: index, end: end, step: step) == expected)
            }
            #expect(try cursor.next() == nil)
            #expect(source.readCount == (count == 0 ? 0 : count + 1))
            guard let last = frames.last?.editedTime else { continue }
            #expect(TimelineTimeMath.steppedOutputTime(from: end, by: Int.max, end: end, step: step) == last)
            #expect(TimelineTimeMath.steppedOutputTime(from: end, by: Int.min, end: end, step: step) == .zero)
        }
        #expect(TimelineTimeMath.steppedOutputTime(from: step, by: 1, end: step, step: step) == .zero)
    }

    private func take(_ count: Int, from cursor: RetimedPictureCursor) throws -> [RetimedPictureCursor.Frame] {
        try (0..<count).map { _ in try #require(try cursor.next()) }
    }

    private func time(_ index: Int64) -> CMTime { CMTime(value: index, timescale: 30) }

    private func span(_ frames: Range<Int64>) -> Range<CMTime> {
        time(frames.lowerBound)..<time(frames.upperBound)
    }

    private func segment(edited: Range<CMTime>, source: Range<CMTime>, rate: RationalRate? = nil) -> TimelineSegment {
        TimelineSegment(kind: .clip, rationalRate: rate, startTime: edited.lowerBound, endTime: edited.upperBound,
                        sourceStartTime: source.lowerBound, sourceEndTime: source.upperBound)
    }

    private static func frameID(_ frame: RetimedPictureCursor.Frame) throws -> Int? {
        guard let pixels = frame.sample?.pixels else { return nil }
        try #require(CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels))
        return Int(base.load(as: UInt8.self))
    }

    private final class SyntheticSource {
        private let ids: [Int64]
        private(set) var readCount = 0

        init(_ ids: [Int64]) { self.ids = ids }

        func next() throws -> RetimedPictureCursor.Sample? {
            let index = readCount
            readCount += 1
            guard index < ids.count else { return nil }
            let id = ids[index]
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, 1, 1, kCVPixelFormatType_32BGRA, nil, &buffer)
            try #require(status == kCVReturnSuccess)
            let pixels = try #require(buffer)
            try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            base.storeBytes(of: UInt8(id), as: UInt8.self)
            return RetimedPictureCursor.Sample(time: CMTime(value: id, timescale: 30), pixels: pixels)
        }
    }
}
