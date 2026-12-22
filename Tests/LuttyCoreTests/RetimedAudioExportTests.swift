@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RetimedAudioExportTests {
    @Test func normalizedAACUsesTheFullEditedTimeline() async throws {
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
        let id = UUID()
        return TimelineSegment(id: id, sectionID: id, kind: kind, rationalRate: rate,
                               start: start.seconds, end: end.seconds, sourceStart: sourceStart.seconds,
                               sourceEnd: sourceEnd.seconds, startTime: start, endTime: end,
                               sourceStartTime: sourceStart, sourceEndTime: sourceEnd, usesRetimeMath: true)
    }
}
