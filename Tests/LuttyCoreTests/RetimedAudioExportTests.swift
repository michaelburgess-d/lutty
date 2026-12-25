@preconcurrency import AVFoundation
import Dispatch
import Foundation
import LuttyTestSupport
import MediaToolbox
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RetimedAudioExportTests {
    @Test func normalizeUsesTheFullEditedTimelineInExportAndPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimedAudio-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let rate: Double = 48_000
        let source = try await makeAudioClip(in: directory, name: "source", rate: rate, seconds: 0.75) { frame, _ in
            let amplitude = (4_800..<28_800).contains(frame) ? 0.025 : 0.6
            return Float(amplitude * sin(2 * .pi * 997 * Double(frame) / rate))
        }
        let asset = AVURLAsset(url: source)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let trackRange = try await track.load(.timeRange)
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        // All audible frames follow the input asset's end time. Metering to that end would only see the hold.
        let hold = time(44_160)
        let endFrame: Int64 = 92_160
        let segments = [
            segment(.freeze, start: .zero, end: hold, sourceStart: time(4_800), sourceEnd: time(4_800)),
            segment(.clip, start: hold, end: time(endFrame),
                    sourceStart: time(4_800), sourceEnd: time(28_800), rate: halfSpeed),
        ]
        var edits = AudioEdits()
        edits.normalizeLoudness = true
        edits.loudnessTarget = .podcast
        edits.gainDB = -3
        let plan = try await AudioTrackPlan.resolve(track: track, bitrate: 96_000, requestedChannels: 1,
                                                    container: "mp4", edits: edits, timelineChangesPlayback: true,
                                                    truncated: false)
        try #require(plan.verifiesAAC && plan.delivery.sampleRate == rate)
        let input = try RetimedAudioExportInput(asset: asset, track: track, segments: segments, trackRange: trackRange,
                                                sampleRate: plan.delivery.sampleRate)
        let gain = try await AudioEditing.gain(for: input, edits: edits, delivery: plan.delivery)
        #expect(gain > 2)
        let reference = try #require(try await AudioEditing.deliveredLoudnessLUFS(
            of: input, edits: edits, gain: gain, delivery: plan.delivery))
        #expect(abs(reference - (edits.resolvedLoudnessTarget.lufs + edits.gainDB)) < 0.3)

        let output = directory.appending(path: "retimed.m4a")
        let staging = try ExportStaging(beside: output)
        defer { staging.finish() }
        let timeout: Duration = .seconds(8)
        let calibrated = try await AudioCodecCeiling.calibrate(plan, retimed: input, edits: edits, gain: gain,
                                                               in: staging, stallTimeout: timeout)
        #expect(calibrated.loudnessShortfallLU == nil)
        try await write(input, plan: calibrated.plan, edits: edits, gain: calibrated.gain, to: output,
                        endFrame: endFrame, timeout: timeout)

        let written = AVURLAsset(url: output)
        let writtenTrack = try #require(try await written.loadTracks(withMediaType: .audio).first)
        let writtenRange = try await writtenTrack.load(.timeRange)
        #expect(writtenRange.start == .zero)
        #expect(abs(writtenRange.duration.seconds - input.duration.seconds) <= 1 / 600.0)

        let decoded = try await decodeAudio(output)
        try #require(decoded.channels == 1 && decoded.rate == rate && decoded.frames >= 76_800)
        // The PCM sent to the writer is exact. Allow one packet of decoder padding.
        #expect(abs(decoded.frames - Int(endFrame)) <= 1_024)
        #expect(decoded.samples[4_800..<38_400].allSatisfy { abs($0) < 0.001 })
        #expect(decoded.samples[57_600..<76_800].contains { abs($0) > 0.04 })
        var meter = AudioLoudnessMeter(rate: rate, channels: decoded.channels)
        decoded.samples.withUnsafeBufferPointer {
            meter.append($0.baseAddress, frames: decoded.frames, channels: decoded.channels)
        }
        let delivered = try #require(meter.integratedLUFS)
        #expect(abs(delivered - reference) < 0.5)

        try await expectPreview(of: segments, asset: asset, track: track, edits: edits, matches: input)
    }

    /// Previews the same edit: the gain is the export's, and only the retimed sound is heard, never the carrier's.
    private func expectPreview(of segments: [TimelineSegment], asset: AVURLAsset, track: AVAssetTrack, edits: AudioEdits,
                               matches input: RetimedAudioExportInput) async throws {
        let carrier = AVMutableComposition()
        let carrierTrack = try #require(carrier.addMutableTrack(withMediaType: .audio, preferredTrackID: 901))
        for start: Int64 in [0, 30_720, 61_440] {
            try carrierTrack.insertTimeRange(CMTimeRange(start: .zero, duration: time(30_720)), of: track, at: time(start))
        }
        let source = AudioEditing.PlaybackSource(retimedCarrier: carrier, original: asset, snappedSegments: segments,
                                                 originalTracksByCarrierID: [carrierTrack.trackID: track])
        let analysis = try #require(try await AudioEditing.measureLoudness(for: source, edits: edits, levels: .none))
        let description = try #require(try await track.load(.formatDescriptions).first)
        let delivery = try #require(AudioDeliveryFormat.preview(of: description))
        let exportGain = try await AudioEditing.gain(for: input, edits: edits, delivery: delivery)
        #expect(exportGain > 2)
        let previewGainDB = try #require(analysis.gainDB)
        #expect(abs(previewGainDB - 20 * log10(exportGain)) < 1e-6)

        let playback = try #require(try await AudioEditing.playbackSession(for: source, edits: edits, levels: .none, analysis: analysis,
                                                                         waitsForRenderer: true))
        #expect(playback.mix.inputParameters.first?.trackID == carrierTrack.trackID)
        #expect(playback.mix.inputParameters.first?.audioTapProcessor != nil)
        let client = try #require(playback.session.primaryTap)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        client.rendererWaitLimit = 5
        client.prepare(maxFrames: 1_024, format: format.streamDescription.pointee)
        defer { client.unprepare() }

        let sliceDuration = time(1_024)
        let silence = [Float](repeating: 0, count: 1_024)
        #expect(slice(client, start: 0, duration: sliceDuration) == silence)
        // Past the original file's end, where half-speed playback still has the quiet tone.
        let played = slice(client, start: 70_000, duration: sliceDuration, newStream: true)
        try #require(played.count == 1_024)
        let peak = played.map { abs($0) }.max() ?? 0
        let crossings = zip(played, played.dropFirst()).filter { $0.0 <= 0 && $0.1 > 0 }.count
        #expect(peak > 0.04 && peak < 0.4)
        #expect((18...24).contains(crossings))
        #expect(playback.session.issue == nil)

        // Anything the tap can't place or convert is silent.
        for duration in [CMTime.invalid, .indefinite, .zero, time(-1)] {
            #expect(slice(client, start: 71_024, duration: duration) == silence)
        }
        let wrongRate = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        client.prepare(maxFrames: 1_024, format: wrongRate.streamDescription.pointee)
        #expect(client.issue != nil)
        #expect(slice(client, start: 70_000, duration: sliceDuration) == silence)
        var unsupported = format.streamDescription.pointee
        unsupported.mFormatFlags = 0
        client.prepare(maxFrames: 1_024, format: unsupported)
        #expect(slice(client, start: 70_000, duration: sliceDuration).isEmpty)

        let blocked = BlockedFeed()
        let underrun = AudioPlayerTap.makeClient(
            edits: AudioEdits(), gain: 1, boundaries: .empty, channelLabels: nil, channels: 1,
            meterOutput: false, stages: nil,
            previewSource: AudioPreviewSource(layout: nil, layoutChannels: 1, silencesFallback: true) { _, _ in blocked })
        underrun.prepare(maxFrames: 1_024, format: format.streamDescription.pointee)
        defer {
            underrun.unprepare()
            blocked.resume.signal()
        }
        #expect(slice(underrun, start: 0, duration: sliceDuration) == silence)
        #expect(underrun.previewStats?.missingFrames == 1_024)
    }

    private final class BlockedFeed: AudioPreviewFeed {
        let resume = DispatchSemaphore(value: 0)

        func start(at frame: Int64) throws -> AudioPreviewFeedReader {
            _ = resume.wait(timeout: .now() + .seconds(2))
            throw AudioPreviewFeedError.cannotDecode
        }
    }

    /// The real tap calls the same client with these timestamps, flags and source buffers.
    private func slice(_ client: AudioPlayerTap, start: Int64, duration: CMTime, newStream: Bool = false) -> [Float] {
        let frames = 1_024
        var samples = [Float](repeating: -1, count: frames)
        let received = samples.withUnsafeMutableBytes { bytes in
            var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            var flags: MTAudioProcessingTapFlags = 0
            return withUnsafeMutablePointer(to: &output) { list in
                client.process(frames: frames, output: UnsafeMutableAudioBufferListPointer(list),
                               flags: &flags) { count, buffers in
                    buffers[0].mData!.assumingMemoryBound(to: Float.self).update(repeating: 0.6, count: count)
                    return AudioTapPull(status: noErr, frames: count,
                                        flags: newStream ? kMTAudioProcessingTapFlag_StartOfStream : 0,
                                        timeRange: CMTimeRange(start: time(start), duration: duration))
                }
            }
        }
        return Array(samples.prefix(received))
    }

    private func write(_ input: RetimedAudioExportInput, plan: AudioTrackPlan, edits: AudioEdits, gain: Double,
                       to output: URL, endFrame: Int64, timeout: Duration) async throws {
        let setup = UncheckedBox {
            let writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
            let range = CMTimeRange(start: .zero, end: CMTime(value: 1, timescale: 1))
            #expect(throws: LuttyError.self) {
                try AudioPipe.setup(retimed: input, plan: plan, writer: writer, timeRange: range)
            }
            let route = try AudioPipe.setup(retimed: input, plan: plan, writer: writer)
            let pipe = try AudioPipe(route, edits: edits, gain: gain, limiterCeilingDB: plan.delivery.limiterCeilingDB)
            try #require(writer.startWriting())
            writer.startSession(atSourceTime: .zero)
            var frames: Int64 = 0
            let scale = CMTimeScale(plan.delivery.sampleRate)
            return OfflineAudioEncode.IO(
                request: { queue, drain in pipe.input.requestMediaDataWhenReady(on: queue, using: drain) },
                isReady: { pipe.input.isReadyForMoreMediaData },
                read: { state in try pipe.readNextSample(isCancelled: { state.isAborted }) },
                append: { sample in
                    try #require(sample.presentationTimeStamp == CMTime(value: frames, timescale: scale))
                    frames += Int64(sample.numSamples)
                    try #require(pipe.input.append(sample))
                },
                finish: { completion in
                    #expect(frames == endFrame)
                    pipe.input.markAsFinished()
                    writer.endSession(atSourceTime: input.duration)
                    writer.finishWriting(completionHandler: completion)
                },
                checkFinished: { try #require(writer.status == .completed) },
                abort: {
                    pipe.stopReading()
                    if writer.status == .writing { writer.cancelWriting() }
                }
            )
        }
        try await OfflineAudioEncode.run(timeout: timeout, setup: { try setup.value() })
    }

    private func time(_ frame: Int64) -> CMTime {
        CMTime(value: frame, timescale: 48_000)
    }

    private func segment(_ kind: TimelineSegment.Kind, start: CMTime, end: CMTime,
                         sourceStart: CMTime, sourceEnd: CMTime, rate: RationalRate? = nil) -> TimelineSegment {
        TimelineSegment(kind: kind, rationalRate: rate, startTime: start, endTime: end,
                        sourceStartTime: sourceStart, sourceEndTime: sourceEnd)
    }
}
