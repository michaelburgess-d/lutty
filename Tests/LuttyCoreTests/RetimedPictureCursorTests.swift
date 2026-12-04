import AVFoundation
import CoreVideo
import Foundation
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
    func halfSpeedRepeatsAndDoubleSpeedSkips() throws {
        let half = try #require(RationalRate(numerator: 1, denominator: 2))
        let double = try #require(RationalRate(numerator: 2, denominator: 1))
        let slow = segment(edited: span(0..<6), source: span(0..<3), rate: half)
        let fast = segment(edited: span(6..<9), source: span(3..<9), rate: double)
        let source = SyntheticSource(Array(0..<9))
        let cursor = try RetimedPictureCursor(segments: [slow, fast], frameDuration: time(1), readSample: source.next)

        let frames = try take(9, from: cursor)
        #expect(try frames.map(Self.frameID) == [0, 0, 1, 1, 2, 2, 3, 5, 7])
        #expect(frames[1].sourceTime == CMTime(value: 1, timescale: 60))
        #expect(frames[5].sectionID == slow.sectionID)
        #expect(frames[6].sectionID == fast.sectionID)
        #expect(try cursor.next() == nil)
    }

    @Test(.fastTest)
    func trackLeadAndMissingCutSampleStayBlack() throws {
        let lead = segment(edited: span(0..<4), source: span(0..<4))
        let incoming = segment(edited: span(4..<7), source: span(5..<8))
        // The track starts late and the feed has no sample at the snapped incoming cut.
        let source = SyntheticSource([2, 3, 6, 7])
        let cursor = try RetimedPictureCursor(segments: [lead, incoming], frameDuration: time(1),
                                              readSample: source.next)
        let frames = try take(7, from: cursor)
        #expect(try frames.map(Self.frameID) == [nil, nil, 2, 3, nil, 6, 7])
        #expect(frames[0].sourceTime == .zero)
        #expect(frames[4].sourceTime == time(5))
        #expect(frames[4].sectionID == incoming.sectionID)
        #expect(try cursor.next() == nil)
    }

    @Test(.fastTest)
    func gapAndFreezeReuseTheReaderState() throws {
        let lead = segment(edited: span(0..<1), source: span(0..<1))
        let gap = segment(.gap, edited: span(1..<3), source: span(1..<3))
        let tail = segment(edited: span(6..<8), source: span(3..<5))
        let hold = segment(.freeze, edited: span(3..<6), source: span(3..<3), sectionID: tail.sectionID)
        let source = SyntheticSource(Array(0..<5))
        let cursor = try RetimedPictureCursor(segments: [lead, gap, hold, tail], frameDuration: time(1),
                                              readSample: source.next)

        let first = try #require(try cursor.next())
        #expect(try Self.frameID(first) == 0)
        let readsBeforeGap = source.readCount
        let gaps = try take(2, from: cursor)
        #expect(gaps.allSatisfy { $0.sourceTime == nil && $0.sample == nil && $0.sectionID == gap.sectionID })
        #expect(source.readCount == readsBeforeGap)

        let held = try #require(try cursor.next())
        let heldPixels = try #require(held.sample?.pixels)
        #expect(try Self.frameID(held) == 3)
        let readsAtHold = source.readCount
        for frame in [held] + (try take(2, from: cursor)) {
            #expect(frame.sourceTime == time(3))
            #expect(frame.sample?.time == time(3))
            #expect(frame.sample?.pixels === heldPixels)
            #expect(frame.sectionID == tail.sectionID)
        }
        #expect(source.readCount == readsAtHold)

        let playing = try take(2, from: cursor)
        #expect(playing[0].sample?.pixels === heldPixels)
        #expect(try Self.frameID(playing[1]) == 4)
        #expect(try cursor.next() == nil)
    }

    @Test(.fastTest)
    func sourceEditGapAndLateResumptionStayBlack() throws {
        let clip = segment(edited: span(0..<8), source: span(0..<8))
        let sourceGap = CMTimeRange(start: time(2), end: time(5))
        let source = SyntheticSource([0, 1, 6, 7])
        let cursor = try RetimedPictureCursor(segments: [clip], frameDuration: time(1),
                                              sourceGaps: [sourceGap], readSample: source.next)
        let frames = try take(8, from: cursor)
        #expect(try frames.map(Self.frameID) == [0, 1, nil, nil, nil, nil, 6, 7])
        #expect(frames[2].sourceTime == time(2))
        #expect(try cursor.next() == nil)
    }

    @Test(.fastTest)
    func sourceExhaustionHoldsOnlyWithinTheCurrentSection() throws {
        let clip = segment(edited: span(0..<3), source: span(0..<3))
        let incoming = segment(edited: span(3..<5), source: span(3..<5))
        let source = SyntheticSource([0])
        let cursor = try RetimedPictureCursor(segments: [clip, incoming], frameDuration: time(1),
                                              readSample: source.next)

        let frames = try take(5, from: cursor)
        #expect(try frames.map(Self.frameID) == [0, 0, 0, nil, nil])
        #expect(try cursor.next() == nil)
        #expect(source.readCount == 2)
    }

    @Test(.fastTest)
    func fractionalCadenceAndExclusiveTruncation() throws {
        let step = CMTime(value: 1_001, timescale: 30_000)
        let timeline = [segment(edited: span(0..<10), source: span(0..<10))]
        for (end, count) in [
            (CMTime(value: 5_005, timescale: 30_000), 5),
            (CMTime(value: 5_006, timescale: 30_000), 6),
            (.zero, 0),
        ] {
            let source = SyntheticSource(Array(0..<10))
            let cursor = try RetimedPictureCursor(segments: timeline, frameDuration: step, truncateAt: end,
                                                  readSample: source.next)
            let frames = try take(count, from: cursor)
            for (index, frame) in frames.enumerated() {
                let expected = CMTime(value: Int64(index) * 1_001, timescale: 30_000)
                #expect(frame.editedTime == expected)
                #expect(frame.sourceTime == expected)
                #expect(!frame.editedTime.hasBeenRounded)
                #expect(try Self.frameID(frame) == index)
            }
            #expect(try cursor.next() == nil)
            #expect(source.readCount == (count == 0 ? 0 : count + 1))
        }
    }

    @Test(.fastTest)
    func cancellationIsObservedDuringSourceSkip() throws {
        let source = SyntheticSource(Array(0..<120))
        let late = segment(edited: span(0..<1), source: span(100..<101))
        let cursor = try RetimedPictureCursor(segments: [late], frameDuration: time(1),
                                              isAborted: { source.readCount == 8 }, readSample: source.next)
        #expect(throws: CancellationError.self) { try cursor.next() }
        #expect(source.readCount == 8)
    }

    @Test(.fastTest)
    func propagatesDecoderError() throws {
        let source = SyntheticSource([0])
        let clip = segment(edited: span(0..<3), source: span(0..<3))
        let cursor = try RetimedPictureCursor(segments: [clip], frameDuration: time(1)) {
            if source.readCount > 0 { throw FixtureFailure.decode }
            return try source.next()
        }
        #expect(try cursor.next()?.sample?.time == .zero)
        #expect(throws: FixtureFailure.decode) { try cursor.next() }
    }

    @Test(.fastTest)
    func rejectsInvalidGridAndBackwardSourcePositions() throws {
        let clip = segment(edited: span(0..<3), source: span(0..<3))
        let backward = segment(edited: span(3..<4), source: span(2..<3))
        #expect(throws: LuttyError.self) {
            try RetimedPictureCursor(segments: [clip], frameDuration: .zero, readSample: { nil })
        }
        #expect(throws: LuttyError.self) {
            try RetimedPictureCursor(segments: [clip, backward], frameDuration: time(1), readSample: { nil })
        }

        // A late join has to skip both samples, exposing the backward decoder PTS in one tick.
        let late = segment(edited: span(0..<1), source: span(2..<3))
        let source = SyntheticSource([1, 0])
        let cursor = try RetimedPictureCursor(segments: [late], frameDuration: time(1), readSample: source.next)
        #expect(throws: LuttyError.self) { try cursor.next() }
    }

    @Test(.tags(.media), .mediaTest)
    func readsOriginalPicturesThroughAssetReader() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "LuttyRetime-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await writeTestVideo(to: url, frameCount: 12)
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        defer { reader.cancelReading() }
        let fastSection = UUID()
        let stored = try JSONSerialization.data(withJSONObject: [
            "rippleDelete": true,
            "sections": [
                ["id": UUID().uuidString, "start": 0, "disposition": "keep"],
                ["id": fastSection.uuidString, "start": 0.135, "disposition": "keep",
                 "rateNumerator": 2, "rateDenominator": 1],
            ],
        ])
        let timeline = try JSONDecoder().decode(TimelineEdits.self, from: stored)
        let segments = try await timeline.snappedSegments(sourceDuration: asset.load(.duration), track: track)
        #expect(segments.last?.sourceStartTime == time(4))
        #expect(segments.last?.endTime == time(8))
        let cursor = try RetimedPictureCursor(segments: segments, frameDuration: time(1)) {
            guard let decoded = output.copyNextSampleBuffer() else {
                if let error = reader.error { throw error }
                return nil
            }
            return RetimedPictureCursor.Sample(time: decoded.presentationTimeStamp,
                                               pixels: try #require(decoded.imageBuffer))
        }

        let expected: [Int64] = [0, 1, 2, 3, 4, 6, 8, 10]
        let frames = try take(expected.count, from: cursor)
        for (index, frame) in frames.enumerated() {
            #expect(frame.editedTime == time(Int64(index)))
            #expect(frame.sample?.time == time(expected[index]))
            if index >= 4 { #expect(frame.sectionID == fastSection) }
            let pixels = try #require(frame.sample?.pixels)
            #expect(CVPixelBufferGetWidth(pixels) == 64)
            #expect(CVPixelBufferGetHeight(pixels) == 36)
        }
        #expect(try cursor.next() == nil)
    }

    private func take(_ count: Int, from cursor: RetimedPictureCursor) throws -> [RetimedPictureCursor.Frame] {
        try (0..<count).map { _ in try #require(try cursor.next()) }
    }

    private func time(_ index: Int64) -> CMTime { CMTime(value: index, timescale: 30) }

    private func span(_ frames: Range<Int64>) -> Range<CMTime> {
        time(frames.lowerBound)..<time(frames.upperBound)
    }

    private func segment(_ kind: TimelineSegment.Kind = .clip, edited: Range<CMTime>, source: Range<CMTime>,
                         rate: RationalRate? = nil, sectionID: UUID = UUID()) -> TimelineSegment {
        TimelineSegment(id: kind == .freeze ? UUID() : sectionID, sectionID: sectionID, kind: kind, rationalRate: rate,
                        start: edited.lowerBound.seconds, end: edited.upperBound.seconds,
                        sourceStart: source.lowerBound.seconds, sourceEnd: source.upperBound.seconds,
                        startTime: edited.lowerBound, endTime: edited.upperBound,
                        sourceStartTime: source.lowerBound, sourceEndTime: source.upperBound, usesRetimeMath: true)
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

    private enum FixtureFailure: Error, Equatable { case decode }
}
