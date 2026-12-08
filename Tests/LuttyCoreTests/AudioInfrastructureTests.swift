import AVFoundation
import Foundation
import os
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioInfrastructureTests {
    enum WriterStall: CaseIterable {
        case readiness, read, finalization
    }

    @Test(arguments: WriterStall.allCases, [false, true])
    func writerWaitEndsIndependentlyOfItsWorker(_ mode: WriterStall, cancel: Bool) async throws {
        let releaseRead = DispatchSemaphore(value: 0)
        defer { releaseRead.signal() }
        let counts = OSAllocatedUnfairLock(initialState: (reads: 0, appends: 0, finals: 0, cleanup: 0))
        let callback = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        let (entered, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let limits: Duration = cancel ? .seconds(2) : .milliseconds(80)
        let sample = try infrastructureSample(rate: 48_000, at: .zero)
        let buffer = TestAudioBuffer(sample)
        let worker = Task {
            try await OfflineAudioEncode.run(timeout: limits) {
                OfflineAudioEncode.IO(request: { _, drain in
                    if mode == .readiness { signal.yield(()) }
                    drain()
                }, isReady: { mode != .readiness }, read: { _ in
                    let reads = counts.withLock { state in
                        state.reads += 1
                        return state.reads
                    }
                    if mode == .read {
                        signal.yield(())
                        _ = releaseRead.wait(timeout: .now() + 2)
                    }
                    return reads == 1 ? buffer.sample : nil
                }, append: { _ in counts.withLock { $0.appends += 1 } }, finish: { complete in
                    counts.withLock { $0.finals += 1 }
                    callback.withLock { $0 = complete }
                    signal.yield(())
                }, checkFinished: {
                    Issue.record("A late callback completed an aborted audio writer.")
                }, abort: {
                    counts.withLock { $0.cleanup += 1 }
                    callback.withLock { $0 }?()
                })
            }
        }
        let start = ContinuousClock.now
        if cancel {
            // Bound the fixture too if the writer fails to enter the injected stall.
            let timeout = Task {
                try? await Task.sleep(for: .milliseconds(500))
                signal.finish()
            }
            defer { timeout.cancel() }
            var events = entered.makeAsyncIterator()
            let event: Void? = await events.next()
            #expect(event != nil)
            worker.cancel()
            await #expect(throws: CancellationError.self) { try await worker.value }
        } else {
            await #expect(throws: LuttyError.self) { try await worker.value }
        }
        #expect(ContinuousClock.now - start < .seconds(3))
        if mode == .read {
            #expect(counts.withLock { $0.cleanup } == 0)
            releaseRead.signal()
        }
        for _ in 0..<250 {
            if counts.withLock({ $0.cleanup }) != 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let result = counts.withLock { $0 }
        #expect(result.cleanup == 1)
        #expect(result.appends == (mode == .finalization ? 1 : 0))
        #expect(result.finals == (mode == .finalization ? 1 : 0))
    }

    @Test func readbackRetainsTheStagedFileUntilTheReaderExits() async throws {
        let folder = try ExportStaging(beside: FileManager.default.temporaryDirectory.appending(path: "unused.mov"))
        defer { folder.finish() }
        let staged = folder.url.appending(path: "audio.mov")
        try Data([1]).write(to: staged)
        try folder.recordWritten(staged)
        let reader = HeldAudioRead()
        let start = ContinuousClock.now
        await #expect(throws: LuttyError.self) {
            try await AudioReadback.run(timeout: .milliseconds(60)) { [lease = folder.holdForReadback()] _ in
                defer { withExtendedLifetime(lease) {} }
                try await reader.block()
            }
        }
        #expect(ContinuousClock.now - start < .seconds(2))
        folder.finish()
        #expect(FileManager.default.fileExists(atPath: staged.path))
        reader.release.signal()
        for _ in 0..<250 {
            if !FileManager.default.fileExists(atPath: staged.path) { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func passthroughRejectionFailsSetupOnEitherSide() {
        #expect(throws: LuttyError.self) { try AudioPipe.requirePassthrough(readerAccepts: false, writerAccepts: true) }
        #expect(throws: LuttyError.self) { try AudioPipe.requirePassthrough(readerAccepts: true, writerAccepts: false) }
        #expect(throws: Never.self) { try AudioPipe.requirePassthrough(readerAccepts: true, writerAccepts: true) }
    }

    @Test func readbackMatchesTrackIDsAndFormatsBeforeUsingCeilings() throws {
        let mono = AudioWrittenTrack.Format(codec: kAudioFormatMPEG4AAC, rate: 48_000, channels: 1)
        let stereo = AudioWrittenTrack.Format(codec: kAudioFormatMPEG4AAC, rate: 48_000, channels: 2)
        let left = AudioWrittenTrack(id: 2, format: mono, ceilingDB: -1)
        let right = AudioWrittenTrack(id: 3, format: stereo, ceilingDB: -2)
        #expect(try AudioWrittenTrack.match(expected: [left, right], actual: [right, left]) == [1, 0])
        #expect(throws: LuttyError.self) { try AudioWrittenTrack.match(expected: [left, right], actual: [left]) }
        #expect(throws: LuttyError.self) { try AudioWrittenTrack.match(expected: [left, right], actual: [left, left]) }
        let swapped = [AudioWrittenTrack(id: 2, format: stereo, ceilingDB: nil),
                       AudioWrittenTrack(id: 3, format: mono, ceilingDB: nil)]
        #expect(throws: LuttyError.self) { try AudioWrittenTrack.match(expected: [left, right], actual: swapped) }
    }

    @Test func silentDecodeRequiresPCMFramesAndCleanReaderEnd() throws {
        let sample = try infrastructureSample(rate: 48_000, at: .zero, value: 0)
        let complete = FixturePCMSource(samples: [sample], completed: true)
        let state = ExportPumpState(trackCount: 1, onAbort: {})
        let levels = try AudioCodecCeiling.measureDecodedPCM(complete, expectedChannels: 1, meterLoudness: true, state: state)
        #expect(levels.truePeakDB == -.infinity)
        #expect(levels.integratedLUFS == nil)
        let empty = FixturePCMSource(samples: [], completed: true)
        #expect(throws: LuttyError.self) {
            try AudioCodecCeiling.measureDecodedPCM(empty, expectedChannels: 1, meterLoudness: true, state: state)
        }
        let stopped = FixturePCMSource(samples: [sample], completed: false)
        #expect(throws: LuttyError.self) {
            try AudioCodecCeiling.measureDecodedPCM(stopped, expectedChannels: 1, meterLoudness: true, state: state)
        }
    }

    @Test func unchangedAudioReusesCalibrationAndChangedAudioReMeasures() async throws {
        let sample = try infrastructureSample(rate: 48_000, at: .zero)
        let format = try #require(sample.formatDescription)
        let delivery = AudioDeliveryFormat(sampleRate: 48_000, sourceChannels: 1, outputChannels: 1,
                                           ceilingDB: -1, sourceLayout: nil, aac: nil)
        var edits = AudioEdits()
        let plan = AudioTrackPlan(format: format, isEnabled: true, languageCode: nil, extendedLanguageTag: nil,
                                  passthrough: false, processes: true, delivery: delivery,
                                  writerSettings: [:], hasBoundaryFades: false)
        var cache = AudioCalibrationCache()
        let key = AudioCalibrationCache.Key(delivery: delivery, edits: edits, gain: 1, range: nil)
        let first = try await cache.resolve(trackID: 1, key: key) {
            .init(plan: plan, gain: 0.5, loudnessShortfallLU: 0.8)
        }
        let retry = try await cache.resolve(trackID: 1, key: key) {
            Issue.record("A video-only budget retry re-measured the same audio.")
            return .init(plan: plan, gain: 0.6, loudnessShortfallLU: nil)
        }
        #expect(first.gain == retry.gain)
        #expect(retry.loudnessShortfallLU == 0.8)
        edits.gainDB = -3
        let changed = AudioCalibrationCache.Key(delivery: delivery, edits: edits, gain: 1, range: nil)
        let updated = try await cache.resolve(trackID: 1, key: changed) {
            .init(plan: plan, gain: 0.75, loudnessShortfallLU: nil)
        }
        #expect(updated.gain == 0.75)
        #expect(updated.loudnessShortfallLU == nil)
    }

    @Test func sparseLoudnessGapMatchesExplicitSilenceAndChecksCancellation() throws {
        let rate = 48_000.0
        let before: [Float] = (0..<23_731).map { Float(0.2 * sin(2 * .pi * 997 * Double($0) / rate)) }
        let after: [Float] = before.map { $0 * 0.2 }
        let gap = 87_391
        var explicit = AudioLoudnessMeter(rate: rate, channels: 1)
        var sparse = explicit
        before.withUnsafeBufferPointer {
            explicit.append($0.baseAddress, frames: $0.count, channels: 1)
            sparse.append($0.baseAddress, frames: $0.count, channels: 1)
        }
        explicit.append(nil, frames: gap, channels: 1)
        try sparse.appendSilence(frames: gap)
        after.withUnsafeBufferPointer {
            explicit.append($0.baseAddress, frames: $0.count, channels: 1)
            sparse.append($0.baseAddress, frames: $0.count, channels: 1)
        }
        let explicitLUFS = try #require(explicit.integratedLUFS)
        let sparseLUFS = try #require(sparse.integratedLUFS)
        #expect(abs(explicitLUFS - sparseLUFS) < 1e-8)
        #expect(abs(explicit.gain - sparse.gain) < 1e-8)

        var hour = AudioLoudnessMeter(rate: rate, channels: 1)
        let marker = Array(before.prefix(128))
        marker.withUnsafeBufferPointer { hour.append($0.baseAddress, frames: $0.count, channels: 1) }
        var checks = 0
        #expect(throws: CancellationError.self) {
            try hour.appendSilence(frames: Int(rate) * 3600) {
                checks += 1
                if checks == 2 { throw CancellationError() }
            }
        }
        #expect(checks == 2)
        let start = ContinuousClock.now
        try hour.appendSilence(frames: Int(rate) * 3600)
        marker.withUnsafeBufferPointer { hour.append($0.baseAddress, frames: $0.count, channels: 1) }
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(hour.integratedLUFS != nil)
    }

    @Test(arguments: [44_099.5, 48_000.0])
    func packagedPCMUsesItsDeliveredFrameRate(_ rate: Double) throws {
        let delivery = AudioDeliveryFormat(sampleRate: rate, sourceChannels: 1, outputChannels: 1,
                                           ceilingDB: -1, sourceLayout: nil, aac: nil)
        let renderer = try AudioExportRenderer(edits: AudioEdits(), gain: 1, delivery: delivery, channelLabels: nil,
                                               limits: false, engines: .basic)
        let index = Int64((7200 * rate).rounded()) + 17
        let expected = Double(index) / rate
        let first = try infrastructureSample(rate: rate, at: .zero)
        let last = try infrastructureSample(rate: rate, at: CMTime(seconds: expected, preferredTimescale: 1_000_000_000))
        let result = try renderer.render(first) + renderer.render(last) + renderer.finish()
        #expect(result.reduce(0) { $0 + $1.numSamples } == 256)
        #expect(result.first?.presentationTimeStamp == .zero)
        let written = try #require(result.last)
        #expect(abs(written.presentationTimeStamp.seconds - expected) < 1 / rate)
        if rate == 48_000 {
            #expect(written.presentationTimeStamp == CMTime(value: index, timescale: 48_000))
        }
    }

    @Test func stderrSummaryRequiresSuccessfulChildAndHonorsDeadline() async throws {
        let shell = URL(fileURLWithPath: "/bin/sh")
        let summary = "Summary: I: -16.0 LUFS Peak: -2.0 dBFS"
        let diagnostic = try await FFmpegCall.run(shell, arguments: [
            "-c", "printf '%17000s' '' >&2; printf '%s\\n' \"$1\" >&2", "fixture", summary,
        ], title: "measure test audio", timeout: .seconds(2), captureStandardError: true)
        #expect(diagnostic.count == 16 * 1024)
        #expect(String(decoding: diagnostic, as: UTF8.self).hasSuffix(summary + "\n"))

        await #expect(throws: LuttyError.self) {
            try await FFmpegCall.run(shell, arguments: ["-c", "printf '%s\\n' \"$1\" >&2; exit 1", "fixture", summary],
                                     title: "measure test audio", timeout: .seconds(2), captureStandardError: true)
        }
        let start = ContinuousClock.now
        await #expect(throws: LuttyError.self) {
            try await FFmpegCall.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["8"],
                                     title: "measure test audio", timeout: .milliseconds(200), captureStandardError: true)
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }
}

private final class TestAudioBuffer: @unchecked Sendable {
    let sample: CMSampleBuffer
    init(_ sample: CMSampleBuffer) { self.sample = sample }
}

private final class HeldAudioRead: Sendable {
    let release = DispatchSemaphore(value: 0)

    func block() async throws {
        try await block(on: MediaReaderQueue("test.audio.readback"))
    }

    private func block(on worker: isolated MediaReaderQueue) throws {
        _ = release.wait(timeout: .now() + 4)
        try Task.checkCancellation()
    }
}

private final class FixturePCMSource: AudioSampleSource {
    private var samples: ArraySlice<CMSampleBuffer>
    let completed: Bool
    var error: Error? { nil }

    init(samples: [CMSampleBuffer], completed: Bool) {
        self.samples = samples[...]
        self.completed = completed
    }

    func start() throws {}
    func next() -> CMSampleBuffer? { samples.popFirst() }
    func cancel() {}
}

private func infrastructureSample(rate: Double, at time: CMTime, value: Float = 0.125) throws -> CMSampleBuffer {
    var stream = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
        mBitsPerChannel: 32, mReserved: 0)
    var description: CMAudioFormatDescription?
    try #require(CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil,
                                               magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                               formatDescriptionOut: &description) == noErr)
    let format = try #require(description)
    var block: CMBlockBuffer?
    let count = 128
    let byteCount = count * MemoryLayout<Float>.size
    try #require(CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil, customBlockSource: nil,
        offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
        blockBufferOut: &block) == noErr)
    let data = try #require(block)
    let samples = [Float](repeating: value, count: count)
    try samples.withUnsafeBytes { bytes in
        try #require(CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: data,
                                                   offsetIntoDestination: 0, dataLength: byteCount) == noErr)
    }
    var buffer: CMSampleBuffer?
    try #require(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: data, formatDescription: format, sampleCount: count,
        presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer) == noErr)
    return try #require(buffer)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(2)))
func writtenMultiTrackAACIncludesVerifiedDigitalSilence() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyAudioTracks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }

    let tone = try await makeAudioClip(in: directory, name: "mono-tone", seconds: 0.5) { frame, _ in
        Float(0.15 * sin(2 * .pi * 440 * Double(frame) / 48_000))
    }
    let silence = try await makeAudioClip(in: directory, name: "stereo-zero", channels: 2, seconds: 0.5) { _, _ in 0 }
    let composition = AVMutableComposition()
    for (url, type): (URL, AVMediaType) in [(tone, .video), (tone, .audio), (silence, .audio)] {
        let asset = AVURLAsset(url: url)
        let source = try #require(try await asset.loadTracks(withMediaType: type).first)
        let track = try #require(composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid))
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 2))
        try track.insertTimeRange(range, of: source, at: .zero)
    }
    let fixture = directory.appending(path: "tracks.mov")
    let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    if #available(macOS 15.0, *) {
        try await session.export(to: fixture, as: .mov)
    } else {
        session.outputURL = fixture
        session.outputFileType = .mov
        await session.export()
        if let error = session.error { throw error }
        try #require(session.status == .completed)
    }

    let mono = AudioWrittenTrack.Format(codec: kAudioFormatMPEG4AAC, rate: 48_000, channels: 1)
    let stereo = AudioWrittenTrack.Format(codec: kAudioFormatMPEG4AAC, rate: 48_000, channels: 2)
    let expected = [AudioWrittenTrack(id: 2, format: mono, ceilingDB: -1),
                    AudioWrittenTrack(id: 3, format: stereo, ceilingDB: -2)]
    let staging = try ExportStaging(beside: fixture)
    defer { staging.finish() }
    for container in ["mp4", "mov"] {
        let output = staging.url.appending(path: "delivered.\(container)")
        try await ProductionExport.run(source: fixture, grade: Grade(), destination: output, preset: "custom",
                                       aspect: "keep", includeLocation: false,
                                       settings: ["container": container, "codec": "h264", "audioMode": "automatic",
                                                  "audioKbps": "96"])
        try staging.recordWritten(output)
        try await AudioCodecCeiling.verify(of: output, expected: expected, timeout: .seconds(10),
                                           keeping: staging.holdForReadback())
        let silenceRequired = [AudioWrittenTrack(id: 2, format: mono, ceilingDB: -200),
                               AudioWrittenTrack(id: 3, format: stereo, ceilingDB: -2)]
        await #expect(throws: LuttyError.self) {
            try await AudioCodecCeiling.verify(of: output, expected: silenceRequired, timeout: .seconds(10),
                                               keeping: staging.holdForReadback())
        }
        let pictureOnly = directory.appending(path: "mono-tone-picture.mp4")
        await #expect(throws: LuttyError.self) {
            try await AudioCodecCeiling.verify(of: pictureOnly, expected: expected, timeout: .seconds(10),
                                               keeping: staging.holdForReadback())
        }
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func neutralPCMMasterPreservesSampleLevel() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyPCMUnity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try await makeAudioClip(in: directory, name: "near-full-scale", seconds: 0.5) { frame, _ in
        Float(0.97 * sin(2 * .pi * Double(frame) / 20))
    }
    let output = directory.appending(path: "master.mov")
    try await ProductionExport.run(source: source, grade: Grade(), destination: output, preset: "high-def-video",
                                   aspect: "keep", includeLocation: false, settings: [:])
    let decoded = try await decodeAudio(output)
    #expect(decoded.formatID == kAudioFormatLinearPCM)
    #expect((decoded.samples.map { abs($0) }.max() ?? 0) > 0.96)
}
