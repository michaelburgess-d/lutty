@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

private enum AudioMatchEditedPCMTestSupport {
    static func time(_ frame: Int64, sampleRate: Double) -> CMTime {
        CMTime(value: frame, timescale: CMTimeScale(sampleRate))
    }

    static func makeSegment(
        _ kind: TimelineSegment.Kind,
        sectionID: UUID = UUID(),
        edited: Range<Int64>,
        source: Range<Int64>,
        sampleRate: Double,
        rate: RationalRate? = nil
    ) -> TimelineSegment {
        let start = time(edited.lowerBound, sampleRate: sampleRate)
        let end = time(edited.upperBound, sampleRate: sampleRate)
        let sourceStart = time(source.lowerBound, sampleRate: sampleRate)
        let sourceEnd = time(source.upperBound, sampleRate: sampleRate)
        return TimelineSegment(
            id: UUID(),
            sectionID: sectionID,
            kind: kind,
            rationalRate: rate,
            start: start.seconds,
            end: end.seconds,
            sourceStart: sourceStart.seconds,
            sourceEnd: sourceEnd.seconds,
            startTime: start,
            endTime: end,
            sourceStartTime: sourceStart,
            sourceEndTime: sourceEnd,
            usesRetimeMath: true
        )
    }

    static func makeSine(
        frequency: Double,
        amplitude: Double,
        frames: Int,
        sampleRate: Double,
        startFrame: Int = 0
    ) -> [Float] {
        let step = 2.0 * .pi * frequency / sampleRate
        return (0..<frames).map { index in
            Float(amplitude * sin(step * Double(startFrame + index)))
        }
    }

    static func makeBuffer(
        _ samples: [Float],
        at start: Int64,
        sampleRate: Double,
        channels: Int = 1
    ) throws -> CMSampleBuffer {
        let frameBytes = UInt32(channels * MemoryLayout<Float>.stride)
        var stream = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: frameBytes,
            mFramesPerPacket: 1,
            mBytesPerFrame: frameBytes,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0,
            magicCookie: nil, extensions: nil, formatDescriptionOut: &description
        ) == noErr)
        let format = try #require(description)
        let byteCount = samples.count * MemoryLayout<Float>.stride
        var block: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr)
        let dataBlock = try #require(block)
        let copied = samples.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(
                with: bytes.baseAddress!,
                blockBuffer: dataBlock,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        try #require(copied == kCMBlockBufferNoErr)
        var sample: CMSampleBuffer?
        try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: dataBlock,
            formatDescription: format,
            sampleCount: samples.count / channels,
            presentationTimeStamp: time(start, sampleRate: sampleRate),
            packetDescriptions: nil,
            sampleBufferOut: &sample
        ) == noErr)
        return try #require(sample)
    }

    static func drain(_ source: AudioSampleSource, channels: Int) throws -> [Float] {
        defer { source.cancel() }
        try source.start()
        var output: [Float] = []
        while let sample = source.next() {
            try sample.withAudioBufferList { buffers, _ in
                guard let first = buffers.first,
                      let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
                let count = min(sample.numSamples, Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size))
                output.append(contentsOf: UnsafeBufferPointer(start: data, count: count * channels))
            }
        }
        if let error = source.error { throw error }
        try #require(source.completed)
        return output
    }

    static func makeTempDirectory(_ prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Lutty\(prefix)-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    static func writeMonoWAV(in directory: URL, name: String, samples: [Float], sampleRate: Double) throws -> URL {
        let url = directory.appending(path: "\(name).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        let channel = try #require(buffer.floatChannelData)[0]
        for index in samples.indices {
            channel[index] = samples[index]
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    static func expectProfilesClose(
        _ lhs: AudioMatchProfile,
        _ rhs: AudioMatchProfile,
        tolerance: Double
    ) throws {
        #expect(lhs.frameCount == rhs.frameCount)
        #expect(lhs.clipClass == rhs.clipClass)
        try expectOptionalClose(lhs.integratedLUFS, rhs.integratedLUFS, tolerance: tolerance)
        try expectOptionalClose(lhs.speechLUFS, rhs.speechLUFS, tolerance: tolerance)
        try expectOptionalClose(lhs.noiseFloorLUFS, rhs.noiseFloorLUFS, tolerance: tolerance)
        try expectOptionalClose(lhs.truePeakDBTP, rhs.truePeakDBTP, tolerance: tolerance)
        #expect(abs(lhs.speechFraction - rhs.speechFraction) <= tolerance)
        #expect(abs(lhs.rumbleRatio - rhs.rumbleRatio) <= tolerance)
        if let lb = lhs.bandLevelsDB, let rb = rhs.bandLevelsDB {
            for band in AudioEdits.EQBand.allCases {
                #expect(abs(lb[band] - rb[band]) <= tolerance)
            }
        } else {
            #expect(lhs.bandLevelsDB == nil && rhs.bandLevelsDB == nil)
        }
    }

    static func expectOptionalClose(_ lhs: Double?, _ rhs: Double?, tolerance: Double) throws {
        switch (lhs, rhs) {
        case let (a?, b?):
            #expect(abs(a - b) <= tolerance)
        case (nil, nil):
            break
        default:
            Issue.record("Expected optional values to match (\(String(describing: lhs)) vs \(String(describing: rhs))).")
        }
    }

    enum FixtureFailure: Error { case decode }

    final class FixtureSource: AudioSampleSource {
        private let buffers: [CMSampleBuffer]
        private let failure: FixtureFailure?
        private let onRead: ((Int) -> Void)?
        private(set) var started = false
        private(set) var reads = 0
        private(set) var cancelled = false

        var completed: Bool { started && reads > buffers.count && failure == nil && !cancelled }
        var error: Error? { reads > buffers.count ? failure : nil }

        init(
            _ buffers: [CMSampleBuffer],
            failure: FixtureFailure? = nil,
            onRead: ((Int) -> Void)? = nil
        ) {
            self.buffers = buffers
            self.failure = failure
            self.onRead = onRead
        }

        func start() throws {
            started = true
        }

        func next() -> CMSampleBuffer? {
            let index = reads
            reads += 1
            onRead?(index)
            return index < buffers.count ? buffers[index] : nil
        }

        func cancel() {
            cancelled = true
        }
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioMatchEditedPCMTests {
    private let fastSampleRate: Double = 16_000
    private let nominalSampleRate: Double = 48_000

    @Test func accumulatorMatchesSingleShotAcrossArbitraryChunkSplitsAndEndFlush() throws {
        let rate = fastSampleRate
        let frames = 9_600 // 0.6 s at 16 kHz (crosses 400 ms LUFS block, 50 ms half-windows, 20 ms micro-frames)
        let channels = 2
        var pcm = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let t = Double(frame) / rate
            let syllable = 0.08 + 0.92 * 0.5 * (1.0 - cos(2.0 * .pi * 4.0 * t))
            let left = 0.14 * syllable * (sin(2.0 * .pi * 700.0 * t) + 0.5 * sin(2.0 * .pi * 1_600.0 * t))
                + 0.06 * sin(2.0 * .pi * 75.0 * t)
            let right = 0.11 * syllable * (sin(2.0 * .pi * 880.0 * t + 0.4) + 0.4 * sin(2.0 * .pi * 2_400.0 * t))
                + 0.04 * sin(2.0 * .pi * 90.0 * t)
            pcm[frame * channels] = Float(left)
            pcm[frame * channels + 1] = Float(right)
        }
        // Place an intersample true-peak burst in the final 4 frames to exercise end flush.
        let tail = frames - 4
        pcm[tail * channels] = 0.72
        pcm[(tail + 1) * channels] = 0.72
        pcm[(tail + 2) * channels] = -0.72
        pcm[(tail + 3) * channels] = -0.72

        let singleShot = AudioMatchProfile.measure(interleaved: pcm, sampleRate: rate, channels: channels)

        let chunkPattern = [1, 13, 37, 319, 320, 799, 801, 1_024, 17, 255]
        var accumulator = AudioMatchProfile.Accumulator(sampleRate: rate, channels: channels)
        var cursor = 0
        var step = 0
        while cursor < frames {
            let count = min(chunkPattern[step % chunkPattern.count], frames - cursor)
            let slice = Array(pcm[(cursor * channels)..<((cursor + count) * channels)])
            accumulator.append(interleaved: slice)
            cursor += count
            step += 1
        }
        let chunked = accumulator.finish()
        let secondFinish = accumulator.finish()

        #expect(chunked == secondFinish)
        #expect(chunked.frameCount == singleShot.frameCount)
        #expect(chunked.clipClass == singleShot.clipClass)
        #expect(chunked.sampleRate == singleShot.sampleRate)
        #expect(chunked.channelCount == singleShot.channelCount)
        try AudioMatchEditedPCMTestSupport.expectProfilesClose(chunked, singleShot, tolerance: 1e-12)
    }

    @Test func accumulatorAppendSilenceMatchesExplicitZeroPCMForLeadingAndLongGaps() throws {
        // Compact 16 kHz fixture with non-aligned offsets forcing partial 20 ms / 50 ms boundaries
        // and a 1.20 s gap strictly crossing the > 1.0 s decay threshold.
        let rate = fastSampleRate
        let leadFrames = 3_217      // ~0.201 s leading silence
        let tone1Frames = 4_837     // ~0.302 s active audio
        let longGapFrames = 19_229  // ~1.202 s gap (> 1.0 s decay tail -> exercises filter reset + fast-path)
        let tone2Frames = 4_811     // ~0.301 s active audio
        let tailFrames = 1_613      // ~0.101 s trailing silence

        let tone1 = AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.18, frames: tone1Frames, sampleRate: rate)
        let tone2 = AudioMatchEditedPCMTestSupport.makeSine(frequency: 1_250.0, amplitude: 0.12, frames: tone2Frames, sampleRate: rate)

        var explicit: [Float] = []
        explicit.reserveCapacity(leadFrames + tone1Frames + longGapFrames + tone2Frames + tailFrames)
        explicit.append(contentsOf: repeatElement(0, count: leadFrames))
        explicit.append(contentsOf: tone1)
        explicit.append(contentsOf: repeatElement(0, count: longGapFrames))
        explicit.append(contentsOf: tone2)
        explicit.append(contentsOf: repeatElement(0, count: tailFrames))

        let reference = AudioMatchProfile.measure(interleaved: explicit, sampleRate: rate, channels: 1)

        var accumulator = AudioMatchProfile.Accumulator(sampleRate: rate, channels: 1)
        try accumulator.appendSilence(frames: leadFrames)
        accumulator.append(interleaved: tone1)
        try accumulator.appendSilence(frames: longGapFrames)
        accumulator.append(interleaved: tone2)
        try accumulator.appendSilence(frames: tailFrames)
        let streamed = accumulator.finish()

        #expect(streamed.frameCount == reference.frameCount)
        #expect(streamed.clipClass == reference.clipClass)
        try AudioMatchEditedPCMTestSupport.expectProfilesClose(streamed, reference, tolerance: 1e-6)
    }

    @Test func sampleGridRangeEnforcesHalfOpenBoundariesAndRejectsInvalidRanges() throws {
        let sampleRate = nominalSampleRate
        let duration = CMTime(value: 1, timescale: 1)
        #expect(try AudioMatchEditedPCM.sampleGridRange(for: nil, duration: duration, sampleRate: sampleRate) == 0..<48_000)

        let third = CMTimeRange(start: CMTime(value: 1, timescale: 3), duration: CMTime(value: 1, timescale: 3))
        #expect(try AudioMatchEditedPCM.sampleGridRange(for: third, duration: duration, sampleRate: sampleRate) == 16_000..<32_000)

        // Exact end has no playback pin in PCM: [end, end) is empty.
        let atEnd = CMTimeRange(start: duration, duration: .zero)
        #expect(try AudioMatchEditedPCM.sampleGridRange(for: atEnd, duration: duration, sampleRate: sampleRate) == 48_000..<48_000)

        let invalidRanges: [CMTimeRange] = [
            .invalid,
            CMTimeRange(start: .indefinite, duration: CMTime(value: 1, timescale: 2)),
            CMTimeRange(start: CMTime(value: -1, timescale: 10), duration: CMTime(value: 1, timescale: 2)),
            CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: -1, timescale: 10)),
            CMTimeRange(start: CMTime(value: 3, timescale: 4), duration: CMTime(value: 1, timescale: 2)),
            CMTimeRange(start: duration, duration: CMTime(value: 1, timescale: 48_000)),
            CMTimeRange(start: CMTime(value: 0, timescale: 48_000, flags: .valid, epoch: 1), duration: CMTime(value: 1, timescale: 2)),
        ]
        for bad in invalidRanges {
            #expect(throws: LuttyError.self) {
                _ = try AudioMatchEditedPCM.sampleGridRange(for: bad, duration: duration, sampleRate: sampleRate)
            }
        }
        #expect(throws: LuttyError.self) {
            _ = try AudioMatchEditedPCM.sampleGridRange(for: nil, duration: duration, sampleRate: 0)
        }
        let overflowing = CMTime(value: Int64.max / 4, timescale: 1)
        #expect(throws: LuttyError.self) {
            _ = try AudioMatchEditedPCM.sampleGridRange(for: nil, duration: overflowing, sampleRate: sampleRate)
        }
    }

    @Test func sampleSourceAdapterHandlesTrackLeadOverlapsGapsAndExclusiveEnd() throws {
        let rate = fastSampleRate
        let toneA1 = AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.15, frames: 4_000, sampleRate: rate)
        let toneA2 = AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.15, frames: 4_200, sampleRate: rate, startFrame: 3_800)
        let loudAfterEnd = AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.85, frames: 4_000, sampleRate: rate)

        // Lead silence 0..<4_000, overlap 7_800..<8_000, interior gap 12_000..<16_000,
        // and loud audio starting strictly at the exclusive end 16_000.
        let buffers = try [
            AudioMatchEditedPCMTestSupport.makeBuffer(toneA1, at: 4_000, sampleRate: rate),
            AudioMatchEditedPCMTestSupport.makeBuffer(toneA2, at: 7_800, sampleRate: rate),
            AudioMatchEditedPCMTestSupport.makeBuffer(loudAfterEnd, at: 16_000, sampleRate: rate),
        ]
        let source = AudioMatchEditedPCMTestSupport.FixtureSource(buffers)
        let profile = try AudioMatchEditedPCM.measure(
            source: source,
            sampleRate: rate,
            channels: 1,
            frameRange: 0..<16_000
        )

        var expectedPCM = [Float](repeating: 0, count: 4_000)
        expectedPCM.append(contentsOf: toneA1)
        expectedPCM.append(contentsOf: toneA2[200...])
        expectedPCM.append(contentsOf: repeatElement(0, count: 4_000))
        let expected = AudioMatchProfile.measure(interleaved: expectedPCM, sampleRate: rate, channels: 1)

        #expect(source.cancelled)
        #expect(profile.frameCount == 16_000)
        try AudioMatchEditedPCMTestSupport.expectProfilesClose(profile, expected, tolerance: 1e-12)

        // Clean short source pads trailing silence up to frameRange.upperBound.
        let shortSource = AudioMatchEditedPCMTestSupport.FixtureSource([
            try AudioMatchEditedPCMTestSupport.makeBuffer(toneA1, at: 0, sampleRate: rate),
        ])
        let padded = try AudioMatchEditedPCM.measure(
            source: shortSource,
            sampleRate: rate,
            channels: 1,
            frameRange: 0..<12_000
        )
        let expectedPadded = AudioMatchProfile.measure(
            interleaved: toneA1 + [Float](repeating: 0, count: 8_000),
            sampleRate: rate,
            channels: 1
        )
        #expect(padded.frameCount == 12_000)
        try AudioMatchEditedPCMTestSupport.expectProfilesClose(padded, expectedPadded, tolerance: 1e-12)
    }

    @Test func retimedPlanAdapterPreservesTrackLeadGapHoldSilenceAndOpensNoSourceInGaps() throws {
        let rate = fastSampleRate
        let heldSectionID = UUID()
        let segments = [
            AudioMatchEditedPCMTestSupport.makeSegment(.clip, edited: 0..<8_000, source: 0..<8_000, sampleRate: rate),
            AudioMatchEditedPCMTestSupport.makeSegment(.gap, edited: 8_000..<12_000, source: 8_000..<12_000, sampleRate: rate),
            AudioMatchEditedPCMTestSupport.makeSegment(.freeze, sectionID: heldSectionID, edited: 12_000..<16_000, source: 12_000..<12_000, sampleRate: rate),
            AudioMatchEditedPCMTestSupport.makeSegment(.clip, sectionID: heldSectionID, edited: 16_000..<20_000, source: 12_000..<16_000, sampleRate: rate),
        ]
        // Original track starts at 1,600 frames (0.1 s lead silence).
        let trackRange = CMTimeRange(
            start: AudioMatchEditedPCMTestSupport.time(1_600, sampleRate: rate),
            end: AudioMatchEditedPCMTestSupport.time(16_000, sampleRate: rate)
        )
        let plan = try RetimedAudioPlan(segments: segments, trackRange: trackRange, sampleRate: rate)
        let delivery = AudioDeliveryFormat(
            sampleRate: rate, sourceChannels: 1, outputChannels: 1,
            ceilingDB: AudioTruePeak.defaultCeilingDB, sourceLayout: nil, aac: nil
        )
        let sourceSamples = AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.2, frames: 16_000, sampleRate: rate)
        let fullBuffer = try AudioMatchEditedPCMTestSupport.makeBuffer(Array(sourceSamples[1_600..<16_000]), at: 1_600, sampleRate: rate)

        var requestedRanges: [Range<Int64>] = []
        let fullProfile = try AudioMatchEditedPCM.measure(plan: plan, delivery: delivery) { range in
            requestedRanges.append(range)
            return AudioMatchEditedPCMTestSupport.FixtureSource([fullBuffer])
        }
        // Only active clip ranges are decoded; track lead, gap, and freeze hold open no source branch.
        #expect(requestedRanges == [1_600..<8_000, 12_000..<16_000])
        #expect(fullProfile.frameCount == 20_000)

        // Compare directly against RetimedAudioSampleSource export PCM.
        let exportPCM = try AudioMatchEditedPCMTestSupport.drain(
            try RetimedAudioSampleSource(plan: plan, delivery: delivery) { _ in
                AudioMatchEditedPCMTestSupport.FixtureSource([fullBuffer])
            },
            channels: 1
        )
        let expectedFull = AudioMatchProfile.measure(interleaved: exportPCM, sampleRate: rate, channels: 1)
        try AudioMatchEditedPCMTestSupport.expectProfilesClose(fullProfile, expectedFull, tolerance: 1e-12)

        // Measuring strictly across the gap + freeze hold opens zero readers and returns exact silence.
        var gapRequests: [Range<Int64>] = []
        let gapAndHoldRange = CMTimeRange(
            start: AudioMatchEditedPCMTestSupport.time(8_000, sampleRate: rate),
            end: AudioMatchEditedPCMTestSupport.time(16_000, sampleRate: rate)
        )
        let silentProfile = try AudioMatchEditedPCM.measure(
            plan: plan,
            delivery: delivery,
            editedRange: gapAndHoldRange
        ) { range in
            gapRequests.append(range)
            return AudioMatchEditedPCMTestSupport.FixtureSource([fullBuffer])
        }
        #expect(gapRequests.isEmpty)
        #expect(silentProfile.clipClass == .silent)
        #expect(silentProfile.frameCount == 8_000)
        #expect(silentProfile.integratedLUFS == nil)
        #expect(silentProfile.truePeakDBTP == nil)
    }

    @Test func cancellationAndSourceErrorsPropagateCleanly() async throws {
        let rate = fastSampleRate
        // Pre-cancelled task never starts the underlying source.
        let preCancelled = Task { () throws -> AudioMatchProfile in
            withUnsafeCurrentTask { $0?.cancel() }
            let source = AudioMatchEditedPCMTestSupport.FixtureSource([])
            defer { #expect(!source.started) }
            return try AudioMatchEditedPCM.measure(
                source: source,
                sampleRate: rate,
                channels: 1,
                frameRange: 0..<16_000
            )
        }
        await #expect(throws: CancellationError.self) {
            _ = try await preCancelled.value
        }

        // Mid-stream cancellation halts before reading subsequent buffers and cancels the source.
        let midCancelled = Task { () throws -> AudioMatchProfile in
            let chunk1 = try AudioMatchEditedPCMTestSupport.makeBuffer(
                AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.2, frames: 2_048, sampleRate: rate),
                at: 0, sampleRate: rate
            )
            let chunk2 = try AudioMatchEditedPCMTestSupport.makeBuffer(
                AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.2, frames: 2_048, sampleRate: rate),
                at: 2_048, sampleRate: rate
            )
            let source = AudioMatchEditedPCMTestSupport.FixtureSource([chunk1, chunk2], onRead: { readIndex in
                if readIndex == 0 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            })
            defer {
                #expect(source.cancelled)
                #expect(source.reads == 1)
            }
            return try AudioMatchEditedPCM.measure(
                source: source,
                sampleRate: rate,
                channels: 1,
                frameRange: 0..<4_096
            )
        }
        await #expect(throws: CancellationError.self) {
            _ = try await midCancelled.value
        }

        // Underlying decode error propagates and cancels the source.
        let failChunk = try AudioMatchEditedPCMTestSupport.makeBuffer(
            AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.2, frames: 2_048, sampleRate: rate),
            at: 0, sampleRate: rate
        )
        let failing = AudioMatchEditedPCMTestSupport.FixtureSource([failChunk], failure: .decode)
        #expect(throws: AudioMatchEditedPCMTestSupport.FixtureFailure.decode) {
            _ = try AudioMatchEditedPCM.measure(
                source: failing,
                sampleRate: rate,
                channels: 1,
                frameRange: 0..<4_096
            )
        }
        #expect(failing.cancelled)
    }
}

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct AudioMatchEditedPCMMediaTests {
    private let sampleRate: Double = 48_000

    @Test func selectedTrackIsMeasuredWithoutSummingOrSwitchingToCompanionTrack() async throws {
        let directory = try AudioMatchEditedPCMTestSupport.makeTempDirectory("MatchTrackSelect")
        defer { try? FileManager.default.removeItem(at: directory) }

        // Quiet track (~-24 LUFS) and loud companion track (~-8 LUFS) inside one multi-track composition.
        let quietURL = try AudioMatchEditedPCMTestSupport.writeMonoWAV(
            in: directory, name: "quiet",
            samples: AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.09, frames: 38_400, sampleRate: sampleRate),
            sampleRate: sampleRate
        )
        let loudURL = try AudioMatchEditedPCMTestSupport.writeMonoWAV(
            in: directory, name: "loud",
            samples: AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.56, frames: 38_400, sampleRate: sampleRate),
            sampleRate: sampleRate
        )

        let composition = AVMutableComposition()
        let span = CMTimeRange(start: .zero, duration: AudioMatchEditedPCMTestSupport.time(38_400, sampleRate: sampleRate))

        let quietAsset = AVURLAsset(url: quietURL)
        let quietSource = try #require(try await quietAsset.loadTracks(withMediaType: .audio).first)
        let track1 = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: 1))
        try track1.insertTimeRange(span, of: quietSource, at: .zero)

        let loudAsset = AVURLAsset(url: loudURL)
        let loudSource = try #require(try await loudAsset.loadTracks(withMediaType: .audio).first)
        let track2 = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: 2))
        try track2.insertTimeRange(span, of: loudSource, at: .zero)

        let profile1 = try await AudioMatchEditedPCM.measure(asset: composition, track: track1)
        let profile2 = try await AudioMatchEditedPCM.measure(asset: composition, track: track2)

        let lufs1 = try #require(profile1.integratedLUFS)
        let lufs2 = try #require(profile2.integratedLUFS)
        // 997 Hz mono sine: 20*log10(0.09) - 3.01 ≈ -23.9 dB; 20*log10(0.56) - 3.01 ≈ -8.0 dB.
        #expect(abs(lufs1 - (-23.9)) < 0.6)
        #expect(abs(lufs2 - (-8.0)) < 0.6)
        #expect(lufs2 - lufs1 > 14.0)

        // Selecting a track from a different asset is rejected instead of silently switching tracks.
        await #expect(throws: LuttyError.self) {
            _ = try await AudioMatchEditedPCM.measure(asset: composition, track: quietSource)
        }
    }

    @Test func compositionRouteRetainsGapSilenceTrackOffsetAndExclusiveRange() async throws {
        let directory = try AudioMatchEditedPCMTestSupport.makeTempDirectory("MatchComposition")
        defer { try? FileManager.default.removeItem(at: directory) }

        // 1.5 s clip on exact 30 fps boundaries: quiet [0, 0.5s), middle [0.5s, 1.0s), loud [1.0s, 1.5s).
        let rate = sampleRate
        let clipURL = try await makeAudioClip(in: directory, name: "source", rate: rate, seconds: 1.5) { frame, _ in
            let amplitude: Double = frame < 48_000 ? 0.08 : 0.50
            return Float(amplitude * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
        }
        let sourceAsset = AVURLAsset(url: clipURL)
        let sourceDuration = try await sourceAsset.load(.duration)

        // Reject non-audio track explicitly.
        let videoTrack = try #require(try await sourceAsset.loadTracks(withMediaType: .video).first)
        await #expect(throws: LuttyError.self) {
            _ = try await AudioMatchEditedPCM.measure(asset: sourceAsset, track: videoTrack)
        }

        // Non-ripple gap over [0.5s, 1.0s) keeps [0, 0.5s) quiet and [1.0s, 1.5s) loud.
        var timeline = TimelineEdits()
        timeline.rippleDelete = false
        let firstSplit = timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let middleID = try #require(firstSplit)
        let secondSplit = timeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        _ = try #require(secondSplit)
        let deleted = timeline.delete(segmentID: middleID, sourceDuration: sourceDuration.seconds)
        #expect(deleted)

        let edited = try await timeline.asset(from: sourceAsset)
        let editedDuration = try await edited.load(.duration)
        let editedTrack = try #require(try await edited.loadTracks(withMediaType: .audio).first)
        let expectedFullFrames = try AudioMatchEditedPCM.sampleGridRange(
            for: nil, duration: editedDuration, sampleRate: rate
        ).count

        // Full edited timeline keeps gap silence (10th-percentile floor drops to -90 LUFS).
        let full = try await AudioMatchEditedPCM.measure(asset: edited, track: editedTrack)
        #expect(full.frameCount == expectedFullFrames)
        #expect(abs(full.frameCount - 72_000) <= 1_600)
        #expect((full.noiseFloorLUFS ?? 0) <= -85.0)

        // Gap-only sub-range returns exact silence without reading audio from adjacent segments.
        let gapRange = CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 1, timescale: 2))
        let gapProfile = try await AudioMatchEditedPCM.measure(asset: edited, track: editedTrack, editedRange: gapRange)
        #expect(gapProfile.clipClass == .silent)
        #expect(gapProfile.frameCount == 24_000)
        #expect(gapProfile.integratedLUFS == nil)

        // Exclusive upper boundary at 1.0s excludes the loud [1.0s, 1.5s) segment cleanly.
        let prefixRange = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
        let prefix = try await AudioMatchEditedPCM.measure(asset: edited, track: editedTrack, editedRange: prefixRange)
        #expect(prefix.frameCount == 48_000)
        let prefixLUFS = try #require(prefix.integratedLUFS)
        let fullLUFS = try #require(full.integratedLUFS)
        #expect(fullLUFS - prefixLUFS > 10.0)

        // Track start offset: 0.25 s empty lead + 0.50 s tone in a composition track.
        let toneURL = try AudioMatchEditedPCMTestSupport.writeMonoWAV(
            in: directory, name: "offset-tone",
            samples: AudioMatchEditedPCMTestSupport.makeSine(frequency: 997.0, amplitude: 0.20, frames: 24_000, sampleRate: rate),
            sampleRate: rate
        )
        let toneAsset = AVURLAsset(url: toneURL)
        let toneTrack = try #require(try await toneAsset.loadTracks(withMediaType: .audio).first)
        let offsetComp = AVMutableComposition()
        let compTrack = try #require(offsetComp.addMutableTrack(withMediaType: .audio, preferredTrackID: 1))
        compTrack.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: AudioMatchEditedPCMTestSupport.time(12_000, sampleRate: rate)))
        try compTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: AudioMatchEditedPCMTestSupport.time(24_000, sampleRate: rate)),
            of: toneTrack,
            at: AudioMatchEditedPCMTestSupport.time(12_000, sampleRate: rate)
        )

        let leadOnly = try await AudioMatchEditedPCM.measure(
            asset: offsetComp,
            track: compTrack,
            editedRange: CMTimeRange(start: .zero, duration: AudioMatchEditedPCMTestSupport.time(12_000, sampleRate: rate))
        )
        #expect(leadOnly.clipClass == .silent)
        #expect(leadOnly.frameCount == 12_000)

        let fullOffset = try await AudioMatchEditedPCM.measure(asset: offsetComp, track: compTrack)
        #expect(fullOffset.frameCount == 36_000)
        #expect((fullOffset.noiseFloorLUFS ?? 0) <= -85.0)
        #expect(fullOffset.integratedLUFS != nil)
    }

    @Test func retimedRouteMeasuresConstantRateAndHoldSilenceMatchingExportPCM() async throws {
        let directory = try AudioMatchEditedPCMTestSupport.makeTempDirectory("MatchRetimed")
        defer { try? FileManager.default.removeItem(at: directory) }

        let rate = sampleRate
        let clipURL = try await makeAudioClip(in: directory, name: "retimed", rate: rate, seconds: 0.8) { frame, _ in
            Float(0.20 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
        }
        let asset = AVURLAsset(url: clipURL)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let trackRange = try await track.load(.timeRange)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let delivery = try #require(AudioDeliveryFormat.preview(of: description))

        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        let doubleSpeed = try #require(RationalRate(numerator: 2, denominator: 1))
        let heldSectionID = UUID()
        // 0.5x on [0, 0.4s) -> [0, 0.8s); freeze hold -> [0.8s, 1.2s); 2.0x on [0.4s, 0.8s) -> [1.2s, 1.4s).
        let segments = [
            AudioMatchEditedPCMTestSupport.makeSegment(.clip, edited: 0..<38_400, source: 0..<19_200, sampleRate: rate, rate: halfSpeed),
            AudioMatchEditedPCMTestSupport.makeSegment(.freeze, sectionID: heldSectionID, edited: 38_400..<57_600, source: 19_200..<19_200, sampleRate: rate),
            AudioMatchEditedPCMTestSupport.makeSegment(.clip, sectionID: heldSectionID, edited: 57_600..<67_200, source: 19_200..<38_400, sampleRate: rate, rate: doubleSpeed),
        ]

        let adapted = try await AudioMatchEditedPCM.measure(asset: asset, track: track, segments: segments)
        #expect(adapted.frameCount == 67_200)
        #expect((adapted.noiseFloorLUFS ?? 0) <= -85.0)

        let exportInput = try RetimedAudioExportInput(
            asset: asset, track: track, segments: segments,
            trackRange: trackRange, sampleRate: delivery.sampleRate
        )
        let exportPCM = try AudioMatchEditedPCMTestSupport.drain(
            try exportInput.makeSource(delivery: delivery),
            channels: delivery.sourceChannels
        )
        let reference = AudioMatchProfile.measure(
            interleaved: exportPCM,
            sampleRate: delivery.sampleRate,
            channels: delivery.sourceChannels,
            channelWeights: AudioMatchProfile.channelWeights(
                forLayoutData: delivery.sourceLayout,
                channelCount: delivery.sourceChannels
            )
        )
        try AudioMatchEditedPCMTestSupport.expectProfilesClose(adapted, reference, tolerance: 0.05)

        // Hold-only sub-range carries silent audio and preserves exact frame count.
        let holdRange = CMTimeRange(
            start: AudioMatchEditedPCMTestSupport.time(38_400, sampleRate: rate),
            duration: AudioMatchEditedPCMTestSupport.time(19_200, sampleRate: rate)
        )
        let holdProfile = try await AudioMatchEditedPCM.measure(
            asset: asset, track: track, segments: segments, editedRange: holdRange
        )
        #expect(holdProfile.clipClass == .silent)
        #expect(holdProfile.frameCount == 19_200)
        #expect(holdProfile.integratedLUFS == nil)
    }
}
