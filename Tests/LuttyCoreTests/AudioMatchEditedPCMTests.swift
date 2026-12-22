@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

enum AudioMatchEditedPCMTestSupport {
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
}
