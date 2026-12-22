import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RecordAVCaptureAdapterTests {
    private typealias Kit = CaptureTestKit

    /// Packed Float32 sound whose bytes sit in separate, misaligned blocks.
    private func makeSplitSampleBuffer(
        _ samples: [Float], channels: Int, firstBlockFrames: Int, declaredFrames: Int? = nil
    ) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * channels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(4 * channels),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
        ) == noErr)

        var joined: CMBlockBuffer?
        try #require(CMBlockBufferCreateEmpty(
            allocator: kCFAllocatorDefault, capacity: 2, flags: 0, blockBufferOut: &joined
        ) == kCMBlockBufferNoErr)
        let composite = try #require(joined)
        let split = firstBlockFrames * channels
        for (part, padding) in [(samples[..<split], 1), (samples[split...], 7)] where !part.isEmpty {
            let bytes = part.count * 4
            var block: CMBlockBuffer?
            try #require(CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes + padding,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: padding,
                dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
            ) == kCMBlockBufferNoErr)
            let filled = try #require(block)
            try #require(Array(part).withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(
                    with: $0.baseAddress!, blockBuffer: filled, offsetIntoDestination: 0, dataLength: bytes
                )
            } == kCMBlockBufferNoErr)
            try #require(CMBlockBufferAppendBufferReference(
                composite, targetBBuf: filled, offsetToData: 0, dataLength: bytes, flags: 0
            ) == kCMBlockBufferNoErr)
        }

        var sampleBuffer: CMSampleBuffer?
        try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: composite, formatDescription: try #require(description),
            sampleCount: declaredFrames ?? samples.count / channels, presentationTimeStamp: Kit.ms(1_000),
            packetDescriptions: nil, sampleBufferOut: &sampleBuffer
        ) == noErr)
        return try #require(sampleBuffer)
    }

    @Test func clockConversionHandlesOffsetDriftAndRejectsInvalidTimestamps() throws {
        // Identity mapper validation
        let identity = RecordCaptureIdentityClockMapper()
        #expect(try identity.convertToHostNanoseconds(CMTime(value: 250, timescale: 1000)) == 250_000_000)
        for badTime in [
            CMTime.invalid,
            CMTime.indefinite,
            CMTime.positiveInfinity,
            CMTime(value: -1, timescale: 1_000_000_000),
            CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1),
        ] {
            #expect(throws: RecordCaptureAdapterError.self) {
                _ = try identity.convertToHostTime(badTime)
            }
        }

        // CMClock mapper against live host clock (self-consistent, zero hardware required)
        let hostClock = CMClockGetHostTimeClock()
        let cmMapper = RecordCaptureCMClockMapper(sourceClock: hostClock, targetClock: hostClock)
        let sampleHost = CMTime(value: 12_345, timescale: 1000)
        let convertedHost = try cmMapper.convertToHostTime(sampleHost)
        #expect(try RecordClock.normalizeHostTimestamp(convertedHost) == 12_345_000_000)
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try cmMapper.convertToHostTime(CMTime(value: -5, timescale: 1000))
        }

        // Single-anchor affine mapper with offset + +500 ppm drift
        let driftedMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 10, timescale: 1),
            hostAnchor: CMTime(value: 100, timescale: 1),
            driftPPM: 500
        )
        // +2.000 s on source -> +2.001 s on host = 102.001 s
        #expect(try driftedMapper.convertToHostNanoseconds(CMTime(value: 12, timescale: 1)) == 102_001_000_000)

        // Large Int64 rate (> Int32.max) exercises exact 320-bit rational arithmetic + half-to-even rounding
        let bigRateMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: .zero,
            hostAnchor: .zero,
            rateNumerator: 4_000_000_001,
            rateDenominator: 4_000_000_000
        )
        // At source = 2 s: 2 * (1 + 0.25e-9) s = 2_000_000_000.5 ns -> exact tie rounds to even (2_000_000_000)
        #expect(try bigRateMapper.convertToHostNanoseconds(CMTime(value: 2, timescale: 1)) == 2_000_000_000)
        // At source = 6 s: 6 * (1 + 0.25e-9) s = 6_000_000_001.5 ns -> exact tie rounds to even (6_000_000_002)
        #expect(try bigRateMapper.convertToHostNanoseconds(CMTime(value: 6, timescale: 1)) == 6_000_000_002)

        // CRITICAL: Sub-nanosecond negative extrapolation MUST reject BEFORE rounding (never round to 0)
        let subNanoNegativeMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 1, timescale: 1),
            hostAnchor: CMTime(value: 0, timescale: 1),
            rateNumerator: 1,
            rateDenominator: 1_000_000_000_000 // 1e-12 rate
        )
        // source = 0 -> host = 0 + (-1) * 1e-12 s = -1e-12 s (would round to 0 if sign checked after rounding!)
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try subNanoNegativeMapper.convertToHostTime(.zero)
        }

        // Piecewise multi-anchor mapper across segments + extrapolation
        let a0 = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 10, timescale: 1),
            hostTime: CMTime(value: 100, timescale: 1)
        )
        let a1 = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 20, timescale: 1),
            hostTime: CMTime(value: 110_010, timescale: 1000) // +1000 ppm on [10, 20]
        )
        let a2 = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 30, timescale: 1),
            hostTime: CMTime(value: 119_990, timescale: 1000) // -2000 ppm on [20, 30]
        )
        let piecewise = try RecordCaptureAffineClockMapper(anchors: [a0, a1, a2])
        // Midpoint of segment 0 (source = 15s) -> 105.005 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 15, timescale: 1)) == 105_005_000_000)
        // Midpoint of segment 1 (source = 25s) -> 115.000 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 25, timescale: 1)) == 115_000_000_000)
        // Forward extrapolation past a2 (source = 35s) -> 119.990 + 4.990 = 124.980 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 35, timescale: 1)) == 124_980_000_000)
        // Backward extrapolation above 0 (source = 5s) -> 100 - 5.005 = 94.995 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 5, timescale: 1)) == 94_995_000_000)

        // Reject equal/inverted anchors even across disparate timescales
        let equalA = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 1, timescale: 2),
            hostTime: CMTime(value: 1, timescale: 1)
        )
        let equalB = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 2, timescale: 4),
            hostTime: CMTime(value: 2, timescale: 1)
        )
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try RecordCaptureAffineClockMapper(anchors: [equalA, equalB])
        }

        // Drift observation & tracker
        var tracker = RecordCaptureClockDriftTracker()
        let firstObs = try tracker.observe(
            sourceTime: CMTime(value: 10, timescale: 1),
            hostTime: CMTime(value: 100, timescale: 1)
        )
        #expect(firstObs == nil)
        let secondObs = try #require(
            try tracker.observe(
                sourceTime: CMTime(value: 20, timescale: 1),
                hostTime: CMTime(value: 110_005, timescale: 1000)
            )
        )
        #expect(secondObs.sourceElapsedNanoseconds == 10_000_000_000)
        #expect(secondObs.hostElapsedNanoseconds == 10_005_000_000)
        #expect(secondObs.driftNanoseconds == 5_000_000)
        #expect(abs(secondObs.driftPPM - 500.0) < 0.001)
        #expect(abs(secondObs.rateRatio - 1.0005) < 1e-9)

        // Monotonic progression enforced in RecordCaptureClockDriftTracker.observe:
        // regressive or equal source/host timestamps throw and leave latestAnchor unchanged.
        let latestBeforeInvalid = tracker.latestAnchor
        let regressivePairs: [(CMTime, CMTime)] = [
            // Source regresses below latest (20s) even though still > initial (10s)
            (CMTime(value: 15, timescale: 1), CMTime(value: 115, timescale: 1)),
            // Source equal to latest (20s)
            (CMTime(value: 20, timescale: 1), CMTime(value: 115, timescale: 1)),
            // Host regresses below latest (110.005s) even though still > initial (100s)
            (CMTime(value: 25, timescale: 1), CMTime(value: 105, timescale: 1)),
            // Host equal to latest (110.005s)
            (CMTime(value: 25, timescale: 1), CMTime(value: 110_005, timescale: 1000)),
        ]
        for (badSource, badHost) in regressivePairs {
            #expect(throws: RecordCaptureAdapterError.self) {
                _ = try tracker.observe(sourceTime: badSource, hostTime: badHost)
            }
            #expect(tracker.latestAnchor == latestBeforeInvalid)
        }
        let thirdObs = try #require(
            try tracker.observe(
                sourceTime: CMTime(value: 30, timescale: 1),
                hostTime: CMTime(value: 120_010, timescale: 1000)
            )
        )
        #expect(thirdObs.sourceElapsedNanoseconds == 20_000_000_000)
        #expect(thirdObs.driftNanoseconds == 10_000_000)
        #expect(tracker.latestAnchor?.sourceTime == CMTime(value: 30, timescale: 1))

        // Invalid driftPPM <= -1_000_000 rejected
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try RecordCaptureAffineClockMapper(hostAnchor: .zero, driftPPM: -1_000_000)
        }
    }

    @Test func syntheticCameraAndMicrophoneDeliverSyncedSamplesToRecordCaptureWriter() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Each device has its own clock: the camera's 10 s is 120 ms into the take, the microphone's 5 s is 50 ms in.
        let studio = Kit.Studio(at: 100_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("Synced"),
            camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig, maxAudioGapDuration: .seconds(2)
        ))
        let cameraClock = try RecordCaptureAffineClockMapper(sourceAnchor: Kit.ms(10_000), hostAnchor: Kit.ms(100_120))
        let micClock = try RecordCaptureAffineClockMapper(sourceAnchor: Kit.ms(5_000), hostAnchor: Kit.ms(100_050))
        try studio.sendCamera(at: 10_000, clockMapper: cameraClock)
        try studio.sendCamera(at: 10_000, clockMapper: cameraClock) // The same time again is dropped.
        try studio.sendCamera(at: 10_040, frames: 5, clockMapper: cameraClock)
        // 250 ms of sound is lost between the second and third buffers.
        try studio.sendVoice(at: [5_000, 5_100, 5_450, 5_550], clockMapper: micClock)

        let finished = try await studio.stop(at: 100_800)
        #expect(finished.status == .completed)
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 120_000_000)
        #expect(finished.streams.camera?.sourceDevice == studio.cameraDevice.resolvedDeviceMetadata)
        #expect(finished.streams.microphone?.timing.startOffsetNanoseconds == 50_000_000)
        #expect(finished.streams.microphone?.sourceDevice == studio.micDevice.resolvedDeviceMetadata)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)

        // Silence stands in for the lost sound, so what follows still lines up with the picture. It fades back in.
        let voice = try Kit.readSamples(from: takeDir.appendingPathComponent("voice.wav"))
        try #require(voice.count == 31_200)
        #expect(voice[9_600...21_600].allSatisfy { $0 == 0 })
        #expect(voice[21_600..<21_612].allSatisfy { abs($0) < 0.05 })
        #expect(voice[21_696..<26_400].contains { abs($0) > 0.35 })

        // In a long take a slow microphone falls further and further behind. Here each buffer is 10 ms later than the
        // last one ended, which packs an hour of drift into seconds. When 200 ms is then lost, the silence makes up for
        // everything that is missing, so the last buffer is back in step with the picture.
        let slow = Kit.Studio(at: 300_000)
        let slowDir = try await slow.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("Slow"), microphone: Kit.microphoneConfig
        ))
        try slow.sendVoice(at: (0..<10).map { 300_000 + $0 * 110 } + [301_290])
        #expect(try await slow.stop(at: 301_400).status == .completed)
        let slowVoice = try Kit.readSamples(from: slowDir.appendingPathComponent("voice.wav"))
        #expect(slowVoice.count == 1_390 * 48)

        // With nothing lost, the sound may still never end up half a second out.
        let long = Kit.Studio(at: 400_000)
        let longDir = try await long.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("Long"), microphone: Kit.microphoneConfig
        ))
        try long.sendVoice(at: (0..<65).map { 400_000 + $0 * 110 })
        let longSession = try await long.stop(at: 407_200)
        let longVoice = try Kit.readSamples(from: longDir.appendingPathComponent("voice.wav"))
        withKnownIssue("The microphone stops for good when it falls 500 ms behind") {
            #expect(longSession.status == .completed, "\(long.faults.values.map(\.1))")
            #expect(abs(Double(longVoice.count) / 48_000 - 7.14) <= 0.5)
        }

        // A gap too long to fill stops the microphone only.
        let gap = Kit.Studio(at: 200_000)
        let gapDir = try await gap.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("LongGap"),
            camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig, maxAudioGapDuration: .milliseconds(200)
        ))
        try gap.sendVoice(at: [200_050, 200_650])
        #expect(await gap.waitForFault(.microphone))
        try gap.sendCamera(at: 200_700, frames: 3)
        let gapSession = try await gap.stop(at: 200_900)
        #expect(gap.faults.values.map(\.0) == [.microphone])
        #expect(gap.faults.values.first?.1.reason == .captureError)
        #expect(gapSession.status == .interrupted)
        #expect(gapSession.streams.microphone?.status == .interrupted)
        #expect(gapSession.streams.camera?.status == .completed)
        let gapVerified = try await RecordCaptureWriter.verifyTakePlayability(at: gapDir)
        #expect(gapVerified[.camera]?.isVerifiedPlayable == true)
    }

    /// `RecordAVCaptureController` runs the microphone meter that shows before a take.
    @Test func cancellationAndTeardownStopBackendsPromptlyAndReleaseTakeOwnership() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Cancelling while a device is still opening closes the one already open and leaves no take behind.
        let (entered, enteredContinuation) = AsyncStream<Void>.makeStream()
        let openingMic = Kit.SyntheticStreamBackend(streamKind: .microphone, prepareBehavior: {
            enteredContinuation.finish()
            try await Task.sleep(for: .seconds(30))
        })
        let studio = Kit.Studio(at: 900_000, mic: openingMic)
        let cancelledDir = scratch.appendingPathComponent("Cancelled")
        let configuration = Kit.takeConfiguration(
            in: cancelledDir, camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig,
            operationTimeout: .seconds(30)
        )
        let start = Task { try await studio.coordinator.start(configuration: configuration) }
        for await _ in entered {}
        start.cancel()
        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(studio.cameraDevice.stopCount == 1)
        #expect(!FileManager.default.fileExists(atPath: cancelledDir.path))
        #expect(await studio.coordinator.currentState() == .idle)

        // The meter turns the microphone off when it is cancelled, and when it is let go without being cancelled.
        for letGo in [false, true] {
            let mic = Kit.SyntheticStreamBackend(streamKind: .microphone)
            var meter: RecordAVCaptureController? = RecordAVCaptureController(
                authorizer: Kit.StubAuthorizer(),
                backendFactory: Kit.SyntheticAVFactory(micBackend: mic),
                hostClock: Kit.StubHostClock(Kit.ms(960_000))
            )
            try await meter?.startMonitoring(
                configuration: RecordAVMonitorConfiguration(microphone: Kit.microphoneConfig)
            )
            #expect(mic.startCount == 1 && mic.stopCount == 0)
            if !letGo { await meter?.cancel() }
            meter = nil
            #expect(await Kit.waitUntil { mic.stopCount == 1 }, "Let go: \(letGo)")
        }
    }

    @Test func audioBufferExtractorHandlesFourChannelExplicitAndDiscreteFallbackLayouts() throws {
        /// Different in every frame and channel.
        func marker(_ frame: Int, _ channel: Int) -> Float { Float(channel + 1) * 0.1 + Float(frame) * 0.001 }

        // Sound can arrive in pieces that aren't aligned in memory. Without a layout, extra channels stay separate.
        for (channels, expectedTag) in [(2, nil), (4, kAudioChannelLayoutTag_DiscreteInOrder | 4)]
            as [(Int, AudioChannelLayoutTag?)] {
            let samples = (0..<12).flatMap { frame in (0..<channels).map { marker(frame, $0) } }
            let split = try makeSplitSampleBuffer(samples, channels: channels, firstBlockFrames: 5)
            let data = try #require(CMSampleBufferGetDataBuffer(split))
            #expect(!CMBlockBufferIsRangeContiguous(data, atOffset: 0, length: samples.count * 4))
            for copy in [
                try AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: split),
                try RecordScreenCaptureHelpers.copyAudioPCMBuffer(from: split),
            ] {
                #expect(copy.frameLength == 12)
                #expect(copy.format.channelCount == AVAudioChannelCount(channels))
                if let expectedTag { #expect(copy.format.channelLayout?.layoutTag == expectedTag) }
                let raw = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)[0]
                let copied = try #require(raw.mData).assumingMemoryBound(to: Float.self)
                #expect(Array(UnsafeBufferPointer(start: copied, count: samples.count)) == samples)
            }
        }

        // One plane per channel, with a layout that is only a tag: CoreMedia gives 12 bytes for it, fewer than
        // the size Swift reports for the type.
        let tagOnlySize = try #require(MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions))
        for tag in [
            kAudioChannelLayoutTag_DiscreteInOrder | 4, kAudioChannelLayoutTag_Quadraphonic,
            kAudioChannelLayoutTag_MPEG_5_1_A,
        ] {
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false,
                channelLayout: try #require(AVAudioChannelLayout(layoutTag: tag))
            )
            let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
            source.frameLength = 64
            let channels = Int(format.channelCount)
            let planes = try #require(source.floatChannelData)
            for channel in 0..<channels {
                for frame in 0..<64 { planes[channel][frame] = marker(frame, channel) }
            }
            var asbd = format.streamDescription.pointee
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = tag
            var description: CMAudioFormatDescription?
            try #require(CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: tagOnlySize, layout: &layout,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
            ) == noErr)
            let sample = try Kit.makeSampleBuffer(from: source, at: Kit.ms(1_000), formatDescription: description)
            let copy = try RecordAudioBufferExtractor.copyAudioPCMBuffer(from: sample, stream: .microphone)
            #expect(copy.format.channelLayout?.layoutTag == tag)
            let copied = try #require(copy.floatChannelData)
            for channel in 0..<channels {
                #expect((0..<64).map { copied[channel][$0] } == (0..<64).map { marker($0, channel) })
            }
        }

        // Whole-number formats are copied as they are.
        let int16 = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true))
        let int32 = try #require(AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 2, interleaved: false))
        let short = try #require(AVAudioPCMBuffer(pcmFormat: int16, frameCapacity: 16))
        short.frameLength = 16
        short.int16ChannelData![0][5] = 12_345
        let shortCopy = try RecordScreenCaptureHelpers.copyAudioPCMBuffer(from: Kit.makeSampleBuffer(from: short, at: .zero))
        #expect(shortCopy.int16ChannelData?[0][5] == 12_345)
        let long = try #require(AVAudioPCMBuffer(pcmFormat: int32, frameCapacity: 16))
        long.frameLength = 16
        long.int32ChannelData![1][3] = -2_000_000
        let longCopy = try RecordScreenCaptureHelpers.copyAudioPCMBuffer(from: Kit.makeSampleBuffer(from: long, at: .zero))
        #expect(longCopy.int32ChannelData?[1][3] == -2_000_000)

        // Fewer bytes than the buffer says it has must not be read past the end.
        let truncated = try makeSplitSampleBuffer([0.25, -0.5], channels: 1, firstBlockFrames: 2, declaredFrames: 4)
        let error = #expect(throws: RecordCaptureAdapterError.self) {
            _ = try AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: truncated)
        }
        guard case let .deviceSetupFailed(stream, detail) = error else {
            Issue.record("Expected deviceSetupFailed, got \(String(describing: error))")
            return
        }
        #expect(stream == .microphone)
        #expect(detail.contains("invalid byte size (8 vs 16)"))
    }

    /// Two devices never run at quite the same speed. A positive drift is a slow device: more time passes on the
    /// shared clock than the device has counted.
    @Test(arguments: [500, -500] as [Int64])
    func realisticCrystalDriftSlowAndFastClocksInjectZeroDropoutsAndPersistDriftInSessionJSON(
        driftPPM: Int64
    ) async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let studio = Kit.Studio(at: 300_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch, camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig
        ))

        // The real devices send their own time along with its place on the shared clock.
        let drift = try RecordCaptureAffineClockMapper(
            sourceAnchor: Kit.ms(10_000), hostAnchor: Kit.ms(300_050), driftPPM: driftPPM
        )
        func mapped(_ milliseconds: Int64) throws -> any RecordCaptureClockMapping {
            let timing = try #require(AVFoundationCaptureHelpers.makeTimestampMapping(
                rawPTS: Kit.ms(milliseconds), sourceClock: nil, clockMapper: drift
            ))
            #expect(timing.rawPresentationTime == Kit.ms(milliseconds))
            return timing.clockMapper
        }
        for frame in 0..<6 {
            let time = 10_000 + Int64(frame * 100)
            try studio.sendCamera(at: time, clockMapper: mapped(time))
        }
        let buffers = 30
        for index in 0..<buffers {
            let time = 10_000 + Int64(index * 100)
            studio.micDevice.emit(.audioBuffer(
                buffer: try Kit.makeToneBuffer(
                    channels: 1, frameCount: 4800, startSampleIndex: index * 4800, amplitude: 0.4
                ),
                presentationTime: Kit.ms(time),
                clockMapper: try mapped(time)
            ))
        }
        let finished = try await studio.stop(at: 305_000)
        #expect(finished.status == .completed)

        // No sound is added or cut for a drift this small: every 5 ms still has the tone in it.
        let voice = try Kit.readSamples(from: takeDir.appendingPathComponent("voice.wav"))
        #expect(voice.count == buffers * 4800)
        let quietest = stride(from: 0, to: voice.count - 239, by: 240)
            .map { voice[$0..<($0 + 240)].map(abs).max() ?? 0 }.min()
        #expect(try #require(quietest) > 0.2)

        // The drift is saved with the take, for lining the files up later.
        let saved = try RecordSession.load(fromTakeDirectory: takeDir)
        for timing in [saved.streams.camera?.timing, saved.streams.microphone?.timing] {
            #expect(abs(try #require(timing?.clockDriftPPM) - Double(driftPPM)) < 1)
            #expect(abs(try #require(timing?.clockRateRatio) - (1 + Double(driftPPM) / 1_000_000)) < 1e-6)
        }
    }
}
