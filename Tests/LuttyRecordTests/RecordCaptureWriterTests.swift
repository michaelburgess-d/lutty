import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RecordCaptureWriterTests {
    private static let frameWidth = 64
    private static let frameHeight = 36

    private struct DecodedVideoSummary: Sendable {
        let frameCount: Int
        let width: Int
        let height: Int
        let presentationSeconds: [Double]
        let assetDurationSeconds: Double
    }

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LuttyRecordCaptureWriter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makePixelBuffer(
        width: Int = RecordCaptureWriterTests.frameWidth,
        height: Int = RecordCaptureWriterTests.frameHeight,
        rgb: (UInt8, UInt8, UInt8)
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = ptr.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                row[x * 4 + 0] = rgb.2
                row[x * 4 + 1] = rgb.1
                row[x * 4 + 2] = rgb.0
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }

    private func makeToneBuffer(
        sampleRate: Double = 48_000,
        channels: Int = 1,
        frameCount: Int,
        startSampleIndex: Int,
        frequencyHz: Double = 440,
        amplitude: Float = 0.25
    ) throws -> AVAudioPCMBuffer {
        let format = try #require(
            AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels))
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let channelData = try #require(buffer.floatChannelData)
        for ch in 0..<channels {
            let samples = channelData[ch]
            for index in 0..<frameCount {
                let phase = 2.0 * Double.pi * frequencyHz * Double(startSampleIndex + index) / sampleRate
                samples[index] = amplitude * Float(sin(phase))
            }
        }
        return buffer
    }

    private func decodeVideoFile(at url: URL, timeout: Duration = .seconds(15)) async throws -> DecodedVideoSummary {
        try await RecordCaptureWriter.withOperationTimeout(timeout, operationName: "testDecodeVideo") {
            let asset = AVURLAsset(url: url)
            let (isReadable, duration) = try await asset.load(.isReadable, .duration)
            try #require(isReadable)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            )
            output.alwaysCopiesSampleData = false
            try #require(reader.canAdd(output))
            reader.add(output)
            try #require(reader.startReading())
            defer { reader.cancelReading() }

            var timestamps: [Double] = []
            var width = 0
            var height = 0
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let pixels = try #require(sample.imageBuffer)
                width = CVPixelBufferGetWidth(pixels)
                height = CVPixelBufferGetHeight(pixels)
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                try #require(pts.isNumeric)
                timestamps.append(pts.seconds)
            }
            return DecodedVideoSummary(
                frameCount: timestamps.count,
                width: width,
                height: height,
                presentationSeconds: timestamps,
                assetDurationSeconds: duration.seconds
            )
        }
    }

    @Test func normalSampleFeedWritesSyncedMediaAndManifestCheckpoints() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("Talk 2026-12-05", isDirectory: true)

        let origin = CMTime(value: 100, timescale: 1) // 100.000 s
        let configuration = RecordCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Talk",
            clockKind: .syntheticMonotonic,
            originTime: origin,
            camera: RecordCaptureVideoConfig(
                width: Self.frameWidth,
                height: Self.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                colorSpace: .deviceNative,
                isVariableFrameRate: false,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                sourceDevice: RecordDeviceMetadata(deviceID: "cam-synth", displayName: "Synthetic Camera")
            ),
            screen: RecordCaptureVideoConfig(
                width: Self.frameWidth,
                height: Self.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10),
                sourceDevice: RecordDeviceMetadata(
                    deviceID: "disp-synth",
                    displayName: "Synthetic Display",
                    screenTargetKind: .display
                )
            ),
            microphone: RecordCaptureAudioConfig(
                sampleRate: 48_000,
                channels: 1,
                sourceDevice: RecordDeviceMetadata(deviceID: "mic-synth", displayName: "Synthetic Mic")
            ),
            operationTimeout: .seconds(15)
        )

        let writer = try RecordCaptureWriter.start(configuration: configuration)
        let takeDir = writer.takeDirectory
        #expect(writer.takeNumber == 1)
        #expect(takeDir.lastPathComponent == "Take 1")

        // Initial checkpoint: take claimed and manifest written BEFORE any media file is created.
        let initialOnDisk = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(initialOnDisk.status == .inProgress)
        #expect(initialOnDisk.clock.originNanoseconds == 100_000_000_000)
        #expect(initialOnDisk.clock.endNanoseconds == nil)
        #expect(initialOnDisk.streams.camera?.status == .pending)
        #expect(initialOnDisk.streams.camera?.writerOutcome == .absent)
        #expect(initialOnDisk.streams.camera?.fileName == nil)
        #expect(initialOnDisk.streams.screen?.status == .pending)
        #expect(initialOnDisk.streams.microphone?.status == .pending)
        #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("camera.mov").path))
        #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("screen.mov").path))
        #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("voice.wav").path))

        // Distinct first-sample host timestamps:
        // - microphone: +50 ms (100.050 s), 48 kHz mono PCM, 3 buffers x 4800 frames = 300 ms
        // - camera:     +120 ms (100.120 s), 30 fps regular cadence, 10 frames = 333.333 ms
        // - screen:     +250 ms (100.250 s), irregular VFR offsets: 0, 50, 230, 260, 410 ms
        let micStart = CMTime(value: 100_050, timescale: 1000)
        let cameraStart = CMTime(value: 100_120, timescale: 1000)
        let screenStart = CMTime(value: 100_250, timescale: 1000)

        // Feed first sample for each stream and confirm first-accepted-sample checkpoints on disk.
        try await writer.appendAudio(
            RecordCaptureAudioSample(
                buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: 0),
                presentationTime: micStart
            )
        )
        let afterMicFirst = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(afterMicFirst.streams.microphone?.status == .recording)
        #expect(afterMicFirst.streams.microphone?.writerOutcome == .unfinalized)
        #expect(afterMicFirst.streams.microphone?.fileName == "voice.wav")
        #expect(afterMicFirst.streams.microphone?.timing.startOffsetNanoseconds == 50_000_000)
        #expect(afterMicFirst.streams.camera?.status == .pending)
        #expect(afterMicFirst.streams.screen?.status == .pending)

        let cameraFrameStep = CMTime(value: 1, timescale: 30)
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (220, 40, 40)),
                presentationTime: cameraStart,
                duration: cameraFrameStep
            ),
            to: .camera
        )
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (40, 120, 220)),
                presentationTime: screenStart
            ),
            to: .screen
        )

        let afterAllFirst = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(afterAllFirst.status == .inProgress)
        #expect(afterAllFirst.streams.camera?.status == .recording)
        #expect(afterAllFirst.streams.camera?.timing.startOffsetNanoseconds == 120_000_000)
        #expect(afterAllFirst.streams.screen?.status == .recording)
        #expect(afterAllFirst.streams.screen?.timing.startOffsetNanoseconds == 250_000_000)
        #expect(afterAllFirst.streams.screen?.timing.isVariableFrameRate == true)

        // Feed remaining samples (interleaved across streams).
        for index in 1..<10 {
            let pts = cameraStart + CMTime(value: Int64(index), timescale: 30)
            let shade = UInt8(min(255, 60 + index * 18))
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (shade, 80, 180)),
                    presentationTime: pts,
                    duration: cameraFrameStep
                ),
                to: .camera
            )
        }

        let screenOffsetsMs: [Int64] = [0, 50, 230, 260, 410]
        for (idx, offsetMs) in screenOffsetsMs.dropFirst().enumerated() {
            let pts = CMTime(value: 100_250 + offsetMs, timescale: 1000)
            let shade = UInt8(min(255, 50 + (idx + 1) * 40))
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (40, shade, 200)),
                    presentationTime: pts
                ),
                to: .screen
            )
        }

        for chunk in 1..<3 {
            let pts = CMTime(value: 100_050 + Int64(chunk * 100), timescale: 1000)
            try await writer.appendAudio(
                RecordCaptureAudioSample(
                    buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: chunk * 4800),
                    presentationTime: pts
                )
            )
        }

        let stopTime = CMTime(value: 100_710, timescale: 1000) // +710 ms from origin (460 ms after screenStart)
        let finished = try await writer.finish(at: stopTime)
        let reloaded = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(reloaded == finished)
        #expect(finished.status == .completed)
        #expect(finished.interruption == nil)
        #expect(finished.clock.originNanoseconds == 100_000_000_000)
        #expect(finished.clock.endNanoseconds == 100_710_000_000)

        // Manifest offsets & actual written durations.
        let cameraStream = try #require(finished.streams.camera)
        #expect(cameraStream.status == .completed)
        #expect(cameraStream.writerOutcome == .finalized)
        #expect(cameraStream.isFragmented == true)
        #expect(cameraStream.timing.startOffsetNanoseconds == 120_000_000)
        let cameraDurationNS = try #require(cameraStream.timing.durationNanoseconds)
        #expect(abs(cameraDurationNS - 333_333_333) <= 5_000_000)

        let screenStream = try #require(finished.streams.screen)
        #expect(screenStream.status == .completed)
        #expect(screenStream.writerOutcome == .finalized)
        #expect(screenStream.isFragmented == true)
        #expect(screenStream.timing.isVariableFrameRate == true)
        #expect(screenStream.timing.startOffsetNanoseconds == 250_000_000)
        let screenDurationNS = try #require(screenStream.timing.durationNanoseconds)
        #expect(abs(screenDurationNS - 460_000_000) <= 5_000_000)

        let micStream = try #require(finished.streams.microphone)
        #expect(micStream.status == .completed)
        #expect(micStream.writerOutcome == .finalized)
        #expect(micStream.container == .wav)
        #expect(micStream.timing.startOffsetNanoseconds == 50_000_000)
        #expect(micStream.timing.durationNanoseconds == 300_000_000)

        // Independent playability verification confirms all three outputs are codec-level playable.
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)

        // Independent media decode: local time origin starts at 0 and irregular VFR cadence is preserved.
        let cameraURL = takeDir.appendingPathComponent("camera.mov")
        let decodedCamera = try await decodeVideoFile(at: cameraURL)
        #expect(decodedCamera.frameCount == 10)
        #expect(decodedCamera.width == Self.frameWidth)
        #expect(decodedCamera.height == Self.frameHeight)
        #expect(abs((decodedCamera.presentationSeconds.first ?? -1)) <= 0.001)
        #expect(abs(decodedCamera.assetDurationSeconds - (10.0 / 30.0)) <= 0.01)
        let cameraBytes = try Data(contentsOf: cameraURL)
        #expect(cameraBytes.range(of: Data("moof".utf8)) != nil)

        let screenURL = takeDir.appendingPathComponent("screen.mov")
        let decodedScreen = try await decodeVideoFile(at: screenURL)
        #expect(decodedScreen.frameCount == screenOffsetsMs.count)
        #expect(decodedScreen.width == Self.frameWidth)
        #expect(decodedScreen.height == Self.frameHeight)
        for (decodedSeconds, expectedMs) in zip(decodedScreen.presentationSeconds, screenOffsetsMs) {
            #expect(abs(decodedSeconds - Double(expectedMs) / 1000.0) <= 0.002)
        }
        #expect(abs(decodedScreen.assetDurationSeconds - 0.460) <= 0.01)
        let screenBytes = try Data(contentsOf: screenURL)
        #expect(screenBytes.range(of: Data("moof".utf8)) != nil)

        // Independent WAV decode: 48 kHz mono, 14_400 frames, non-zero sine waveform.
        let wavURL = takeDir.appendingPathComponent("voice.wav")
        let wavFile = try AVAudioFile(forReading: wavURL)
        let expectedFrames: AVAudioFramePosition = 14_400
        #expect(wavFile.fileFormat.sampleRate == 48_000)
        #expect(wavFile.fileFormat.channelCount == 1)
        #expect(wavFile.length == expectedFrames)
        let readBuffer = try #require(
            AVAudioPCMBuffer(pcmFormat: wavFile.processingFormat, frameCapacity: AVAudioFrameCount(expectedFrames))
        )
        var decodedFrames: AVAudioFramePosition = 0
        var peak: Float = 0
        let maxReadAttempts = 1024
        var readAttempts = 0
        while decodedFrames < expectedFrames && readAttempts < maxReadAttempts {
            readAttempts += 1
            let remainingFrames = expectedFrames - decodedFrames
            let framesToRead = AVAudioFrameCount(min(remainingFrames, AVAudioFramePosition(readBuffer.frameCapacity)))
            readBuffer.frameLength = 0
            try wavFile.read(into: readBuffer, frameCount: framesToRead)
            let chunkFrames = readBuffer.frameLength
            try #require(
                chunkFrames > 0,
                "WAV decode reached EOF/no progress after \(decodedFrames) of \(expectedFrames) frames (fileLength=\(wavFile.length), framePosition=\(wavFile.framePosition), reads=\(readAttempts))."
            )
            let samples = try #require(readBuffer.floatChannelData?[0])
            for i in 0..<Int(chunkFrames) {
                peak = max(peak, abs(samples[i]))
            }
            decodedFrames += AVAudioFramePosition(chunkFrames)
        }
        #expect(decodedFrames == expectedFrames)
        #expect(peak > 0.2 && peak <= 0.26)
    }

    @Test func injectedStreamInterruptionAndMissingStreamPreserveSurvivingMedia() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("InterruptedSession", isDirectory: true)

        let origin = CMTime(value: 50, timescale: 1) // 50.000 s
        let configuration = RecordCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Interrupted Demo",
            clockKind: .syntheticMonotonic,
            originTime: origin,
            camera: RecordCaptureVideoConfig(
                width: Self.frameWidth,
                height: Self.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            screen: RecordCaptureVideoConfig(
                width: Self.frameWidth,
                height: Self.frameHeight,
                codec: .h264,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            operationTimeout: .seconds(15)
        )

        let writer = try RecordCaptureWriter.start(configuration: configuration)
        let takeDir = writer.takeDirectory

        // Camera accepts 4 frames, then suffers an injected device disconnect.
        let cameraStart = CMTime(value: 50_100, timescale: 1000)
        for index in 0..<4 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (200, UInt8(40 + index * 30), 60)),
                    presentationTime: cameraStart + CMTime(value: Int64(index), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }

        // Screen starts with irregular VFR frames while microphone stays pending (never receives a sample).
        let screenOffsetsMs: [Int64] = [0, 40, 170, 220]
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (40, 100, 220)),
                presentationTime: CMTime(value: 50_180, timescale: 1000)
            ),
            to: .screen
        )

        let disconnectTime = CMTime(value: 50_250, timescale: 1000)
        try await writer.interruptStream(
            .camera,
            reason: .deviceDisconnected,
            at: disconnectTime,
            detail: "Synthetic camera unplugged"
        )

        // Mid-take checkpoint keeps take .inProgress while camera is .interrupted with finalized partial MOV.
        let midTake = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(midTake.status == .inProgress)
        #expect(midTake.streams.camera?.status == .interrupted)
        #expect(midTake.streams.camera?.writerOutcome == .finalized)
        #expect(midTake.streams.camera?.interruption?.reason == .deviceDisconnected)
        #expect(midTake.streams.camera?.interruption?.offsetNanoseconds == 250_000_000)
        #expect(midTake.streams.screen?.status == .recording)
        #expect(midTake.streams.microphone?.status == .pending)

        // Subsequent sample to interrupted camera is rejected cleanly without disturbing screen.
        do {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (255, 255, 255)),
                    presentationTime: CMTime(value: 50_300, timescale: 1000)
                ),
                to: .camera
            )
            Issue.record("Expected interrupted camera stream to reject subsequent video frames.")
        } catch let error as RecordCaptureWriterError {
            #expect(error == .streamNotAcceptingSamples(stream: .camera, status: .interrupted))
        }

        // Screen continues recording normally.
        for offsetMs in screenOffsetsMs.dropFirst() {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (40, 160, 220)),
                    presentationTime: CMTime(value: 50_180 + offsetMs, timescale: 1000)
                ),
                to: .screen
            )
        }

        let finished = try await writer.finish(at: CMTime(value: 50_500, timescale: 1000))
        #expect(finished.status == .interrupted)
        #expect(finished.clock.endNanoseconds == 50_500_000_000)

        #expect(finished.streams.camera?.status == .interrupted)
        #expect(finished.streams.camera?.writerOutcome == .finalized)
        #expect(finished.streams.camera?.fileName == "camera.mov")
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 100_000_000)
        #expect((finished.streams.camera?.timing.durationNanoseconds ?? 0) > 0)

        #expect(finished.streams.screen?.status == .completed)
        #expect(finished.streams.screen?.writerOutcome == .finalized)
        #expect(finished.streams.screen?.fileName == "screen.mov")
        #expect(finished.streams.screen?.timing.startOffsetNanoseconds == 180_000_000)

        // Missing stream reports missingFirstSample honestly with no fabricated WAV file.
        #expect(finished.streams.microphone?.status == .missingFirstSample)
        #expect(finished.streams.microphone?.writerOutcome == .absent)
        #expect(finished.streams.microphone?.fileName == nil)
        #expect(finished.streams.microphone?.timing.firstSampleNanoseconds == nil)
        #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("voice.wav").path))

        // Both surviving video files independently verify as codec-level playable.
        let inspection = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(inspection[.camera]?.isVerifiedPlayable == true)
        #expect(inspection[.screen]?.isVerifiedPlayable == true)
        #expect(inspection[.microphone]?.fileObservation == .noDeclaredFile)
        #expect(inspection[.microphone]?.codecPlayability == .unverified)

        let decodedCamera = try await decodeVideoFile(at: takeDir.appendingPathComponent("camera.mov"))
        #expect(decodedCamera.frameCount == 4)
        let decodedScreen = try await decodeVideoFile(at: takeDir.appendingPathComponent("screen.mov"))
        #expect(decodedScreen.frameCount == screenOffsetsMs.count)
    }

    @Test func unfinishedTakeRecoveryIndependentlyVerifiesSurvivingMediaAndRejectsCorruptFiles() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("RecoverySession", isDirectory: true)
        let origin = CMTime(value: 20, timescale: 1)

        // Take 1: produce a real small fragmented MOV to represent surviving flushed fragments.
        let seedWriter = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Recovery Talk",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                )
            )
        )
        for index in 0..<6 {
            try await seedWriter.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (180, UInt8(30 + index * 30), 90)),
                    presentationTime: origin + CMTime(value: Int64(index), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }
        _ = try await seedWriter.finish(at: origin + CMTime(value: 250, timescale: 1000))
        let validFragmentedMOV = try Data(contentsOf: seedWriter.takeDirectory.appendingPathComponent("camera.mov"))
        #expect(validFragmentedMOV.range(of: Data("moof".utf8)) != nil)

        // Take 2: start recording camera + screen + microphone, publish .inProgress checkpoint, then abandon.
        let crashedWriter = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Recovery Talk",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                ),
                screen: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    colorSpace: .sRGB,
                    isVariableFrameRate: true,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                ),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )
        let take2Dir = crashedWriter.takeDirectory
        #expect(crashedWriter.takeNumber == 2)

        try await crashedWriter.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (120, 180, 60)),
                presentationTime: CMTime(value: 20_080, timescale: 1000)
            ),
            to: .camera
        )
        try await crashedWriter.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (60, 120, 180)),
                presentationTime: CMTime(value: 20_150, timescale: 1000)
            ),
            to: .screen
        )
        await crashedWriter.abandon()

        // Model post-crash disk state deterministically:
        // - camera.mov has playable flushed fragmented MOV bytes
        // - screen.mov has non-empty corrupt bytes (must NOT be misclassified as playable)
        // - microphone never received a first sample (no voice.wav)
        try validFragmentedMOV.write(to: take2Dir.appendingPathComponent("camera.mov"), options: .atomic)
        try Data("corrupt-unplayable-mov-payload".utf8).write(
            to: take2Dir.appendingPathComponent("screen.mov"),
            options: .atomic
        )

        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: take2Dir,
            reason: .processTerminated,
            detail: "Simulated crash recovery"
        )
        let reloadedTake2 = try RecordSession.load(fromTakeDirectory: take2Dir)
        #expect(reloadedTake2 == recovered.session)
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered.session.clock.endNanoseconds == nil)
        #expect(recovered.session.interruption?.reason == .processTerminated)

        #expect(recovered[.camera]?.stream.status == .partiallyRecovered)
        #expect(recovered[.camera]?.stream.writerOutcome == .unfinalized)
        #expect(recovered[.camera]?.stream.fileName == "camera.mov")
        #expect(recovered[.camera]?.stream.timing.startOffsetNanoseconds == 80_000_000)
        #expect((recovered[.camera]?.stream.timing.durationNanoseconds ?? 0) > 0)
        #expect(recovered[.camera]?.isVerifiedPlayable == true)

        #expect(recovered[.screen]?.stream.status == .failed)
        #expect(recovered[.screen]?.isVerifiedPlayable == false)
        if case .unplayable = recovered[.screen]?.codecPlayability {
            // Expected: non-empty corrupt file failed independent codec verification.
        } else {
            Issue.record("Expected corrupt screen.mov to report .unplayable.")
        }

        #expect(recovered[.microphone]?.stream.status == .missingFirstSample)
        #expect(recovered[.microphone]?.stream.writerOutcome == .absent)
        #expect(recovered[.microphone]?.stream.fileName == nil)

        // Recovering an already-recovered take is rejected cleanly.
        do {
            _ = try await RecordCaptureWriter.recoverUnfinishedTake(at: take2Dir)
            Issue.record("Expected recovery of a non-inProgress take to be rejected.")
        } catch let error as RecordCaptureWriterError {
            if case .recoveryRejected = error {
                // Expected.
            } else {
                Issue.record("Expected recoveryRejected, got \(error).")
            }
        }

        // Take 3: unfinished take where zero surviving files are playable recovers honestly as .failed.
        let totalLossWriter = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Recovery Talk",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                screen: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )
        let take3Dir = totalLossWriter.takeDirectory
        #expect(totalLossWriter.takeNumber == 3)
        try await totalLossWriter.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (30, 30, 30)),
                presentationTime: CMTime(value: 20_050, timescale: 1000)
            ),
            to: .screen
        )
        await totalLossWriter.abandon()
        try Data("unplayable-bytes".utf8).write(to: take3Dir.appendingPathComponent("screen.mov"), options: .atomic)

        let failedRecovery = try await RecordCaptureWriter.recoverUnfinishedTake(at: take3Dir)
        #expect(failedRecovery.session.status == .failed)
        #expect(failedRecovery[.screen]?.stream.status == .failed)
        #expect(failedRecovery[.microphone]?.stream.status == .missingFirstSample)
    }

    @Test func serializationValidationAndHangGuardsEnforceContracts() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("GuardsSession", isDirectory: true)
        let origin = CMTime(value: 10, timescale: 1)

        // Invalid config (no streams) fails before creating any take directory.
        do {
            _ = try RecordCaptureWriter.start(
                configuration: RecordCaptureConfiguration(
                    sessionDirectory: sessionDir,
                    name: "Empty",
                    clockKind: .syntheticMonotonic,
                    originTime: origin
                )
            )
            Issue.record("Expected configuration with no streams to fail.")
        } catch let error as RecordCaptureWriterError {
            if case .invalidConfiguration = error {
                // Expected.
            } else {
                Issue.record("Expected invalidConfiguration, got \(error).")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))

        // Active writer holds exclusive RecordTakeOwner lock until finish.
        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Guards",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    nominalFrameRate: 30
                )
            )
        )
        let takeDir = writer.takeDirectory
        do {
            _ = try RecordTakeOwner.openExisting(at: takeDir)
            Issue.record("Expected active take directory to reject concurrent RecordTakeOwner.")
        } catch let error as RecordSessionError {
            if case .takeAlreadyOwned = error {
                // Expected.
            } else {
                Issue.record("Expected takeAlreadyOwned, got \(error).")
            }
        }

        // Non-monotonic timestamp is rejected cleanly without corrupting the active stream.
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (100, 150, 200)),
                presentationTime: CMTime(value: 10_100, timescale: 1000)
            ),
            to: .camera
        )
        do {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (100, 150, 200)),
                    presentationTime: CMTime(value: 10_100, timescale: 1000)
                ),
                to: .camera
            )
            Issue.record("Expected duplicate video timestamp to be rejected.")
        } catch let error as RecordCaptureWriterError {
            if case .invalidSample(stream: .camera, detail: _) = error {
                // Expected.
            } else {
                Issue.record("Expected invalidSample for camera, got \(error).")
            }
        }

        // Stream still accepts a valid later frame.
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (140, 150, 200)),
                presentationTime: CMTime(value: 10_150, timescale: 1000)
            ),
            to: .camera
        )

        // Invalid stop time preceding last accepted sample is rejected without closing the take.
        do {
            _ = try await writer.finish(at: CMTime(value: 10_120, timescale: 1000))
            Issue.record("Expected stop timestamp earlier than last accepted sample to fail.")
        } catch let error as RecordCaptureWriterError {
            if case .invalidStopTime = error {
                // Expected.
            } else {
                Issue.record("Expected invalidStopTime, got \(error).")
            }
        }

        // Valid finish succeeds and releases the exclusive take lock.
        let finished = try await writer.finish(at: CMTime(value: 10_200, timescale: 1000))
        #expect(finished.status == .completed)
        let reopened = try RecordTakeOwner.openExisting(at: takeDir)
        reopened.close()

        // Hang guard fails promptly when an AVFoundation completion handler never invokes.
        do {
            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                .milliseconds(50),
                operationName: "stalledFinish",
                stream: .camera
            ) { _ in
                // Intentionally never invoke completion to verify hang guard.
            }
            Issue.record("Expected stalled callback to time out.")
        } catch let error as RecordCaptureWriterError {
            #expect(error == .writerTimedOut(operation: "stalledFinish", stream: .camera))
        }
    }

    private final class CallbackBox: @unchecked Sendable {
        private let lock = NSLock()
        private var callback: (@Sendable () -> Void)?

        func store(_ callback: @escaping @Sendable () -> Void) {
            lock.lock()
            self.callback = callback
            lock.unlock()
        }

        var hasStoredCallback: Bool {
            lock.lock()
            defer { lock.unlock() }
            return callback != nil
        }

        func invoke() {
            lock.lock()
            let current = callback
            lock.unlock()
            current?()
        }
    }

    @Test func awaitCallbackWithTimeoutDistinguishesCallbacksTimeoutAndCancellation() async throws {
        // Stalled callbacks must consistently throw writerTimedOut rather than racing with stream termination.
        for iteration in 0..<5 {
            let lateCallback = CallbackBox()
            do {
                try await RecordCaptureWriter.awaitCallbackWithTimeout(
                    .milliseconds(20),
                    operationName: "stalledCallback-\(iteration)",
                    stream: .camera
                ) { completion in
                    lateCallback.store(completion)
                }
                Issue.record("Expected stalled callback iteration \(iteration) to time out.")
            } catch let error as RecordCaptureWriterError {
                #expect(error == .writerTimedOut(operation: "stalledCallback-\(iteration)", stream: .camera))
            } catch {
                Issue.record("Expected writerTimedOut on iteration \(iteration), got \(error).")
            }
            #expect(lateCallback.hasStoredCallback)
            // Late and duplicate callback deliveries after timeout must remain safe no-ops.
            lateCallback.invoke()
            lateCallback.invoke()
        }

        // Real synchronous callback delivery succeeds immediately and tolerates duplicate invokes.
        try await RecordCaptureWriter.awaitCallbackWithTimeout(
            .seconds(5),
            operationName: "syncCallback",
            stream: .camera
        ) { completion in
            completion()
            completion()
        }

        // Real asynchronous callback delivery before the deadline succeeds cleanly.
        try await RecordCaptureWriter.awaitCallbackWithTimeout(
            .seconds(5),
            operationName: "asyncCallback",
            stream: .screen
        ) { completion in
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(15)) {
                completion()
            }
        }

        // Cancelling the parent task while awaiting a stalled callback throws CancellationError promptly.
        let (startedStream, startedContinuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let cancelledCallback = CallbackBox()
        let cancelledTask = Task {
            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                .seconds(10),
                operationName: "cancelledCallback",
                stream: .camera
            ) { completion in
                cancelledCallback.store(completion)
                startedContinuation.yield(true)
                startedContinuation.finish()
            }
        }
        var startedIterator = startedStream.makeAsyncIterator()
        let started = await startedIterator.next()
        #expect(started == true)

        let clock = ContinuousClock()
        let cancelStart = clock.now
        cancelledTask.cancel()
        do {
            try await cancelledTask.value
            Issue.record("Expected parent-cancelled callback wait to throw CancellationError.")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError, got \(error).")
        }
        #expect(cancelStart.duration(to: clock.now) < .seconds(2))
        // Late callback delivery after parent cancellation must remain a safe no-op.
        cancelledCallback.invoke()

        // A pre-cancelled parent task throws CancellationError immediately without invoking start.
        let (gateStream, gateContinuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let preCancelledCallback = CallbackBox()
        let preCancelledTask = Task {
            var iterator = gateStream.makeAsyncIterator()
            _ = await iterator.next()
            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                .seconds(10),
                operationName: "preCancelledCallback",
                stream: .camera
            ) { completion in
                preCancelledCallback.store(completion)
                completion()
            }
        }
        preCancelledTask.cancel()
        gateContinuation.finish()
        do {
            try await preCancelledTask.value
            Issue.record("Expected pre-cancelled callback wait to throw CancellationError.")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError for pre-cancelled task, got \(error).")
        }
        #expect(!preCancelledCallback.hasStoredCallback)
    }

    @Test func videoReadinessWaiterThrowsTimeoutBeforeCleanupAndHonorsCancellationAndRecheck() async throws {
        // Stalled readiness waits must consistently throw waitForReadyForMoreMediaData writerTimedOut
        // without waking as false success, and must clear any pending callback before exiting.
        for iteration in 0..<5 {
            let waiter = RecordCaptureWriter.VideoReadinessWaiter()
            do {
                try await waiter.waitUntilReady(stream: .camera, timeout: .milliseconds(20)) {
                    false
                }
                Issue.record("Expected stalled readiness wait iteration \(iteration) to time out.")
            } catch let error as RecordCaptureWriterError {
                #expect(error == .writerTimedOut(operation: "waitForReadyForMoreMediaData", stream: .camera))
            } catch {
                Issue.record("Expected writerTimedOut on readiness iteration \(iteration), got \(error).")
            }
            #expect(!waiter.hasPendingCallback)
            // Late readiness notifications after timeout must remain safe no-ops.
            waiter.notifyReady()
        }

        // Real readiness or writer-status transition observed on the post-install recheck returns immediately.
        let immediateWaiter = RecordCaptureWriter.VideoReadinessWaiter()
        try await immediateWaiter.waitUntilReady(stream: .screen, timeout: .milliseconds(20)) {
            true
        }
        #expect(!immediateWaiter.hasPendingCallback)

        // A readiness notification firing between callback installation and recheck is never missed.
        let installedBeforeRecheck = CallbackBox()
        let raceWaiter = RecordCaptureWriter.VideoReadinessWaiter()
        try await raceWaiter.waitUntilReady(stream: .camera, timeout: .milliseconds(50)) {
            if raceWaiter.hasPendingCallback {
                installedBeforeRecheck.store {}
            }
            raceWaiter.notifyReady()
            return false
        }
        #expect(installedBeforeRecheck.hasStoredCallback)
        #expect(!raceWaiter.hasPendingCallback)

        // Real asynchronous readiness delivery before the deadline wakes cleanly and clears state.
        let asyncWaiter = RecordCaptureWriter.VideoReadinessWaiter()
        try await asyncWaiter.waitUntilReady(stream: .screen, timeout: .seconds(5)) {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(15)) {
                asyncWaiter.notifyReady()
            }
            return false
        }
        #expect(!asyncWaiter.hasPendingCallback)

        // Cancelling the parent task while stalled throws CancellationError promptly and cleans up.
        let cancelledWaiter = RecordCaptureWriter.VideoReadinessWaiter()
        let (installedStream, installedContinuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let cancelledTask = Task {
            try await cancelledWaiter.waitUntilReady(stream: .camera, timeout: .seconds(10)) {
                installedContinuation.yield(true)
                installedContinuation.finish()
                return false
            }
        }
        var installedIterator = installedStream.makeAsyncIterator()
        let installed = await installedIterator.next()
        #expect(installed == true)
        #expect(cancelledWaiter.hasPendingCallback)

        let clock = ContinuousClock()
        let cancelStart = clock.now
        cancelledTask.cancel()
        do {
            try await cancelledTask.value
            Issue.record("Expected parent-cancelled readiness wait to throw CancellationError.")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError, got \(error).")
        }
        #expect(cancelStart.duration(to: clock.now) < .seconds(2))
        #expect(!cancelledWaiter.hasPendingCallback)
        cancelledWaiter.notifyReady()

        // A pre-cancelled parent task throws CancellationError immediately without installing or rechecking.
        let (gateStream, gateContinuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let preCancelledWaiter = RecordCaptureWriter.VideoReadinessWaiter()
        let preCancelledRecheck = CallbackBox()
        let preCancelledTask = Task {
            var iterator = gateStream.makeAsyncIterator()
            _ = await iterator.next()
            try await preCancelledWaiter.waitUntilReady(stream: .camera, timeout: .seconds(10)) {
                preCancelledRecheck.store {}
                return true
            }
        }
        preCancelledTask.cancel()
        gateContinuation.finish()
        do {
            try await preCancelledTask.value
            Issue.record("Expected pre-cancelled readiness wait to throw CancellationError.")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError for pre-cancelled readiness wait, got \(error).")
        }
        #expect(!preCancelledRecheck.hasStoredCallback)
        #expect(!preCancelledWaiter.hasPendingCallback)
    }

    @Test func perStreamConcurrencyAndDropWhenNotReadyBackpressure() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("ConcurrencySession", isDirectory: true)
        let origin = CMTime(value: 10, timescale: 1)

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Concurrent Streams",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10),
                    backpressurePolicy: .dropWhenNotReady
                ),
                screen: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    colorSpace: .sRGB,
                    isVariableFrameRate: true,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                ),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )

        // Seed first frames so all streams are active.
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (100, 100, 100)),
                presentationTime: CMTime(value: 10_050, timescale: 1000)
            ),
            to: .camera
        )
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (50, 100, 150)),
                presentationTime: CMTime(value: 10_050, timescale: 1000)
            ),
            to: .screen
        )
        try await writer.appendAudio(
            RecordCaptureAudioSample(
                buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: 0),
                presentationTime: CMTime(value: 10_050, timescale: 1000)
            )
        )

        // Stall .screen's second append while verifying .camera and .microphone both complete immediately!
        let (screenBlocked, screenBlockedCont) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (unblockScreen, unblockScreenCont) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        writer.setVideoAppendHookForTesting { kind in
            guard kind == .screen else { return }
            screenBlockedCont.yield(())
            screenBlockedCont.finish()
            var iter = unblockScreen.makeAsyncIterator()
            _ = await iter.next()
        }

        let screenPB = try makePixelBuffer(rgb: (60, 120, 180))
        let screenTask = Task {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: screenPB,
                    presentationTime: CMTime(value: 10_150, timescale: 1000)
                ),
                to: .screen
            )
        }
        var blockedIter = screenBlocked.makeAsyncIterator()
        _ = await blockedIter.next()

        // While screen is blocked inside its gate, camera, microphone, and appendCue must complete promptly!
        let clock = ContinuousClock()
        let start = clock.now
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (120, 120, 120)),
                presentationTime: CMTime(value: 10_100, timescale: 1000)
            ),
            to: .camera
        )
        try await writer.appendAudio(
            RecordCaptureAudioSample(
                buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: 4800),
                presentationTime: CMTime(value: 10_150, timescale: 1000)
            )
        )
        try await writer.appendCue(RecordCue(kind: .mark, clockNanoseconds: 10_150_000_000))
        #expect(start.duration(to: clock.now) < .seconds(2))

        // Unblock screen and clear hook.
        unblockScreenCont.yield(())
        unblockScreenCont.finish()
        try await screenTask.value
        writer.setVideoAppendHookForTesting(nil)

        // Force backpressure on .camera with .dropWhenNotReady -> drops immediately without blocking!
        writer.setVideoReadinessOverrideForTesting { kind in kind != .camera }
        let dropStart = clock.now
        for idx in 0..<3 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (180, 90, 60)),
                    presentationTime: CMTime(value: 10_200 + Int64(idx * 33), timescale: 1000)
                ),
                to: .camera
            )
        }
        #expect(dropStart.duration(to: clock.now) < .seconds(1))
        #expect(writer.droppedVideoFrameCount(for: .camera) == 3)
        writer.setVideoReadinessOverrideForTesting(nil)

        // Resume accepting frames and verify droppedVideoFrameCount persists in session.json.
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (200, 100, 80)),
                presentationTime: CMTime(value: 10_350, timescale: 1000)
            ),
            to: .camera
        )
        let finished = try await writer.finish(at: CMTime(value: 10_400, timescale: 1000))
        #expect(finished.status == .completed)
        #expect(finished.streams.camera?.timing.droppedVideoFrameCount == 3)
        #expect(finished.streams.screen?.timing.droppedVideoFrameCount == nil)
    }

    @Test func deviceNative420vMOVWritesExplicitNCLCExtensionsAndMetadata() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("NCLCSession", isDirectory: true)
        let origin = CMTime(value: 5, timescale: 1)

        func make420vRec709Buffer() throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                Self.frameWidth,
                Self.frameHeight,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                nil,
                &pb
            )
            try #require(status == kCVReturnSuccess)
            let buffer = try #require(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                let yBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * CVPixelBufferGetHeightOfPlane(buffer, 0)
                memset(yBase, 128, yBytes)
            }
            if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
                let uvBytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1)
                memset(uvBase, 128, uvBytes)
            }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            return buffer
        }

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "NCLC Camera",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    colorSpace: .deviceNative,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                )
            )
        )
        for i in 0..<4 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try make420vRec709Buffer(),
                    presentationTime: origin + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }
        let finished = try await writer.finish(at: origin + CMTime(value: 200, timescale: 1000))
        let camMeta = try #require(finished.streams.camera?.video)
        #expect(camMeta.colorPrimaries == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(camMeta.transferFunction == AVVideoTransferFunction_ITU_R_709_2)
        #expect(camMeta.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_709_2)
        #expect(camMeta.bitDepth == 8)

        // Inspect decoded AVAssetTrack CMFormatDescription for explicit NCLC color atoms!
        let asset = AVURLAsset(url: writer.takeDirectory.appendingPathComponent("camera.mov"))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let descriptions = try await track.load(.formatDescriptions)
        let desc = try #require(descriptions.first)
        let primaries = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
        let transfer = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        let matrix = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String
        #expect(primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String))
        #expect(transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String))
        #expect(matrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String))
    }

    @Test func earlyAudioDurationCapRetains600SmallBuffersWithoutDroppingOpeningAudio() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("EarlyAudioCap", isDirectory: true)
        let origin = CMTime(value: 1, timescale: 1)

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Pro Audio Early Buffers",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10),
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                        content: .microphone,
                        codec: .aac,
                        sampleRate: 48_000,
                        channels: 1,
                        maxEarlyBufferSamples: 128, // Legacy count cap would drop 472 buffers!
                        maxEarlyBufferDurationSeconds: 8.0
                    )
                )
            )
        )

        // Feed 600 x 64-frame (800 ms) early audio buffers before first video frame arrives.
        let bufferCount = 600
        let framesPerBuffer = 64
        for i in 0..<bufferCount {
            let pts = CMTime(value: 48_000 + Int64(i * framesPerBuffer), timescale: 48_000)
            let pcm = try makeToneBuffer(
                sampleRate: 48_000,
                channels: 1,
                frameCount: framesPerBuffer,
                startSampleIndex: i * framesPerBuffer
            )
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(buffer: pcm, presentationTime: pts),
                to: .camera
            )
        }

        // Now deliver first video frames after the 800 ms wake delay.
        for i in 0..<4 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (100, 180, 120)),
                    presentationTime: CMTime(value: 1_800 + Int64(i * 33), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }

        let finished = try await writer.finish(at: CMTime(value: 2_000, timescale: 1000))
        #expect(finished.status == .completed)
        // Session origin must remain at firstAudioHostTime (startOffset == 0), proving opening buffers were NOT dropped!
        #expect(finished.streams.camera?.timing.firstSampleNanoseconds == 1_000_000_000)
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 0)

        let asset = AVURLAsset(url: writer.takeDirectory.appendingPathComponent("camera.mov"))
        let audioTrack = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let audioDuration = try await audioTrack.load(.timeRange).duration.seconds
        #expect(audioDuration >= 0.78)
    }

    @Test func sigkillWAVHeaderRepairRecoversExactFrameCount() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("SigkillWAV", isDirectory: true)
        let origin = CMTime(value: 1, timescale: 1)

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "SIGKILL WAV",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )
        let takeDir = writer.takeDirectory
        let expectedFrames: AVAudioFramePosition = 4800
        try await writer.appendAudio(
            RecordCaptureAudioSample(
                buffer: try makeToneBuffer(frameCount: Int(expectedFrames), startSampleIndex: 0),
                presentationTime: CMTime(value: 1_020, timescale: 1000)
            )
        )
        await writer.abandon()

        // Simulate SIGKILL unfinalized RIFF WAV: zero RIFF size (offset 4) and data chunk size,
        // and append 3 trailing partial-frame bytes (not aligned to 4-byte Float32 blockAlign).
        let wavURL = takeDir.appendingPathComponent("voice.wav")
        var wavData = try Data(contentsOf: wavURL)
        let dataMarker = try #require(wavData.range(of: Data("data".utf8)))
        let dataSizeOffset = dataMarker.upperBound
        wavData.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        wavData.replaceSubrange(dataSizeOffset..<(dataSizeOffset + 4), with: [0, 0, 0, 0])
        wavData.append(contentsOf: [0xAB, 0xCD, 0xEF])
        try wavData.write(to: wavURL, options: .atomic)

        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: takeDir,
            reason: .processTerminated,
            detail: "Simulated SIGKILL WAV recovery"
        )
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered[.microphone]?.stream.status == .partiallyRecovered)
        #expect(recovered[.microphone]?.isVerifiedPlayable == true)

        let readBack = try AVAudioFile(forReading: wavURL)
        #expect(readBack.length == expectedFrames)
        #expect(recovered[.microphone]?.stream.timing.durationNanoseconds == 100_000_000)
    }

    @Test func verifyVideoMediaFileCatchesMissingExpectedEmbeddedAudioTrack() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("MissingAudioCheck", isDirectory: true)
        let origin = CMTime(value: 1, timescale: 1)

        // Take 1: produce a valid video-only MOV.
        let videoOnlyWriter = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "VideoOnly",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10)
                )
            )
        )
        for i in 0..<3 {
            try await videoOnlyWriter.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (80, 140, 200)),
                    presentationTime: origin + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }
        _ = try await videoOnlyWriter.finish(at: origin + CMTime(value: 200, timescale: 1000))
        let videoOnlyMOV = try Data(contentsOf: videoOnlyWriter.takeDirectory.appendingPathComponent("camera.mov"))

        // Take 2: create a completed take with embedded audio, then overwrite camera.mov with video-only MOV.
        let muxedWriter = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "MuxedCheck",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10),
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                        content: .microphone,
                        codec: .aac,
                        sampleRate: 48_000,
                        channels: 1
                    )
                )
            )
        )
        for i in 0..<3 {
            try await muxedWriter.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (100, 150, 200)),
                    presentationTime: origin + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }
        try await muxedWriter.appendEmbeddedAudio(
            RecordCaptureAudioSample(
                buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: 0),
                presentationTime: origin
            ),
            to: .camera
        )
        let muxedSession = try await muxedWriter.finish(at: origin + CMTime(value: 200, timescale: 1000))
        #expect(muxedSession.streams.camera?.audio != nil)

        // Initially playable with audio track present.
        let goodInspection = try await RecordCaptureWriter.verifyTakePlayability(at: muxedWriter.takeDirectory)
        #expect(goodInspection[.camera]?.isVerifiedPlayable == true)

        // Overwrite camera.mov with video-only MOV while manifest still expects embedded audio.
        try videoOnlyMOV.write(to: muxedWriter.takeDirectory.appendingPathComponent("camera.mov"), options: .atomic)
        let badInspection = try await RecordCaptureWriter.verifyTakePlayability(at: muxedWriter.takeDirectory)
        #expect(badInspection[.camera]?.isVerifiedPlayable == false)
        if case let .unplayable(detail) = badInspection[.camera]?.codecPlayability {
            #expect(detail.contains("embedded audio"))
        } else {
            Issue.record("Expected missing embedded audio track to report .unplayable.")
        }
    }

    @Test func interruptEmbeddedAudioMarksTakeInterruptedWhileKeepingVideoCompletedAndPlayable() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("EmbeddedAudioInterrupt", isDirectory: true)
        let origin = CMTime(value: 10, timescale: 1)

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Embedded Mic Loss",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10),
                    embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                        content: .microphone,
                        codec: .aac,
                        sampleRate: 48_000,
                        channels: 1
                    )
                )
            )
        )

        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (100, 120, 140)),
                presentationTime: CMTime(value: 10_000, timescale: 1000),
                duration: CMTime(value: 1, timescale: 30)
            ),
            to: .camera
        )
        try await writer.appendEmbeddedAudio(
            RecordCaptureAudioSample(
                buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: 0),
                presentationTime: CMTime(value: 10_000, timescale: 1000)
            ),
            to: .camera
        )
        await writer.recordClockDrift(for: .camera, driftPPM: -18.25, rateRatio: 0.99998175)

        // Disconnect embedded mic mid-take while camera video keeps recording.
        try await writer.interruptEmbeddedAudio(
            on: .camera,
            reason: .deviceDisconnected,
            at: CMTime(value: 10_120, timescale: 1000),
            detail: "USB mic unplugged"
        )

        // Further embedded audio is rejected cleanly without disturbing camera video.
        do {
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(
                    buffer: try makeToneBuffer(frameCount: 4800, startSampleIndex: 4800),
                    presentationTime: CMTime(value: 10_150, timescale: 1000)
                ),
                to: .camera
            )
            Issue.record("Expected appendEmbeddedAudio after interruptEmbeddedAudio to throw.")
        } catch let error as RecordCaptureWriterError {
            #expect(error == .streamNotAcceptingSamples(stream: .camera, status: .interrupted))
        }

        // Camera video continues cleanly.
        for i in 1..<5 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (120, UInt8(100 + i * 20), 180)),
                    presentationTime: CMTime(value: 10_000 + Int64(i * 40), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .camera
            )
        }

        let finished = try await writer.finish(at: CMTime(value: 10_250, timescale: 1000))
        #expect(finished.status == .interrupted)
        #expect(finished.streams.camera?.status == .completed)
        #expect(finished.streams.camera?.writerOutcome == .finalized)
        #expect(finished.streams.camera?.interruption == nil)
        #expect(finished.streams.camera?.embeddedAudioInterruption?.reason == .deviceDisconnected)
        #expect(finished.streams.camera?.embeddedAudioInterruption?.offsetNanoseconds == 120_000_000)
        #expect(finished.streams.camera?.timing.clockDriftPPM == -18.25)
        #expect(finished.streams.camera?.timing.clockRateRatio == 0.99998175)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: writer.takeDirectory)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
    }

    @Test func appendAudioToleratesGentleSlowClockDriftWhileRejectingLargeUnfilledGap() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("DriftTolerance", isDirectory: true)
        let origin = CMTime(value: 1, timescale: 1)

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Slow Clock Drift",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )

        // Simulate -500 ppm slow mic clock: each 100.00 ms PCM buffer (4800 frames) advances host time by 100.05 ms.
        // Over 40 buffers (4.0 s), cumulative host span creeps 2.0 ms ahead of written PCM duration without throwing!
        let startNS: Int64 = 1_000_000_000
        let bufferFrames = 4800
        let driftedStepNS: Int64 = 100_050_000 // +50 us per 100 ms = -500 ppm slow mic crystal
        for i in 0..<40 {
            let hostNS = startNS + Int64(i) * driftedStepNS
            try await writer.appendAudio(
                RecordCaptureAudioSample(
                    buffer: try makeToneBuffer(frameCount: bufferFrames, startSampleIndex: i * bufferFrames),
                    presentationTime: CMTime(value: hostNS, timescale: 1_000_000_000)
                )
            )
        }

        // A huge unfilled gap (> 500 ms beyond written PCM duration) is still rejected with .invalidSample.
        let hugeGapNS = startNS + 40 * driftedStepNS + 800_000_000
        do {
            try await writer.appendAudio(
                RecordCaptureAudioSample(
                    buffer: try makeToneBuffer(frameCount: bufferFrames, startSampleIndex: 40 * bufferFrames),
                    presentationTime: CMTime(value: hugeGapNS, timescale: 1_000_000_000)
                )
            )
            Issue.record("Expected huge unfilled gap (> 500 ms) in appendAudio to throw invalidSample.")
        } catch let error as RecordCaptureWriterError {
            if case .invalidSample(stream: .microphone, detail: _) = error {
                // Expected.
            } else {
                Issue.record("Expected invalidSample(.microphone), got \(error).")
            }
        }

        let finished = try await writer.finish(at: CMTime(value: startNS + 41 * driftedStepNS, timescale: 1_000_000_000))
        #expect(finished.status == .completed)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: writer.takeDirectory)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)
    }

    @Test func abandonWakesBlockedWaitForReadyAppendPromptly() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("AbandonWakesWaiter", isDirectory: true)
        let origin = CMTime(value: 10, timescale: 1)

        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Abandon Prompt Wake",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                camera: RecordCaptureVideoConfig(
                    width: Self.frameWidth,
                    height: Self.frameHeight,
                    codec: .h264,
                    nominalFrameRate: 30,
                    fragmentInterval: CMTime(value: 1, timescale: 10),
                    backpressurePolicy: .waitForReady
                ),
                operationTimeout: .seconds(15)
            )
        )

        // Append first frame so VideoStreamWriter is live.
        try await writer.appendVideo(
            RecordCaptureVideoSample(
                pixelBuffer: try makePixelBuffer(rgb: (80, 120, 200)),
                presentationTime: CMTime(value: 10_000, timescale: 1000),
                duration: CMTime(value: 1, timescale: 30)
            ),
            to: .camera
        )

        // Force readiness false so the second .waitForReady append parks in waitUntilReady.
        writer.setVideoReadinessOverrideForTesting { _ in false }
        let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
        writer.setVideoAppendHookForTesting { _ in
            enteredContinuation.yield()
            enteredContinuation.finish()
        }

        let secondFrame = try makePixelBuffer(rgb: (100, 140, 220))
        let blockedAppend = Task<Error?, Never> {
            do {
                try await writer.appendVideo(
                    RecordCaptureVideoSample(
                        pixelBuffer: secondFrame,
                        presentationTime: CMTime(value: 10_040, timescale: 1000),
                        duration: CMTime(value: 1, timescale: 30)
                    ),
                    to: .camera
                )
                return nil
            } catch {
                return error
            }
        }

        for await _ in enteredStream { break }
        // Brief yield so the task has parked inside waitUntilReady.
        try await Task.sleep(for: .milliseconds(50))

        let abandonStart = ContinuousClock.now
        await writer.abandon()
        let appendError = await blockedAppend.value
        let elapsed = ContinuousClock.now - abandonStart

        #expect(elapsed < .seconds(2))
        let writerError = try #require(appendError as? RecordCaptureWriterError)
        #expect(writerError == .takeAlreadyClosed)
    }

    @Test func recoverUnfinishedTakePreservesPlayableSilentDesktopScreenMOVWithoutAudioBuffers() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("SilentDesktopRecovery", isDirectory: true)
        let origin = CMTime(value: 20, timescale: 1)

        let screenConfig = RecordCaptureVideoConfig(
            width: Self.frameWidth,
            height: Self.frameHeight,
            codec: .h264,
            nominalFrameRate: 30,
            isVariableFrameRate: true,
            fragmentInterval: CMTime(value: 1, timescale: 10),
            embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                content: .systemAudio,
                codec: .aac,
                sampleRate: 48_000,
                channels: 2
            )
        )

        // Take 1: produce a real fragmented silent-desktop screen.mov (video frames with zero audio buffers).
        let seedWriter = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Silent Desktop Recovery",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                screen: screenConfig
            )
        )
        for i in 0..<8 {
            try await seedWriter.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (UInt8(40 + i * 20), 140, 210)),
                    presentationTime: origin + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .screen
            )
        }
        _ = try await seedWriter.finish(at: origin + CMTime(value: 350, timescale: 1000))
        let silentDesktopMOV = try Data(contentsOf: seedWriter.takeDirectory.appendingPathComponent("screen.mov"))
        #expect(!silentDesktopMOV.isEmpty)

        // Take 2: start recording screen with embeddedAudio != nil (systemAudio: true), write video frames
        // with ZERO audio buffers, and abandon (leaving session.json .inProgress and screen .unfinalized).
        let writer = try RecordCaptureWriter.start(
            configuration: RecordCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Silent Desktop Recovery",
                clockKind: .syntheticMonotonic,
                originTime: origin,
                screen: screenConfig
            )
        )
        for i in 0..<6 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makePixelBuffer(rgb: (UInt8(50 + i * 20), 150, 220)),
                    presentationTime: origin + CMTime(value: Int64(i), timescale: 30),
                    duration: CMTime(value: 1, timescale: 30)
                ),
                to: .screen
            )
        }
        await writer.abandon()

        // Model flushed playable silent-desktop fragmented MOV bytes (zero audio buffers) on disk.
        try silentDesktopMOV.write(
            to: writer.takeDirectory.appendingPathComponent("screen.mov"),
            options: .atomic
        )

        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: writer.takeDirectory,
            reason: .processTerminated
        )
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered.session.streams.screen?.status == .partiallyRecovered)
        #expect(recovered.session.streams.screen?.writerOutcome == .unfinalized)
        #expect(recovered[.screen]?.isVerifiedPlayable == true)
    }
}
