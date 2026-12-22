@preconcurrency import AVFoundation
import Dispatch
import Foundation
import MediaToolbox
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RetimedAudioPlaybackTests {
    @Test func tapPlaysRetimedPCMAndSilencesTheCarrier() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimedPlayback-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = try await makeAudioClip(in: directory, name: "playback", seconds: 0.75) { frame, _ in
            let selected = (7_200..<26_400).contains(frame)
            let amplitude = selected ? 0.025 : 0.6
            let frequency = selected ? 997.0 : 257.0
            return Float(amplitude * sin(2 * .pi * frequency * Double(frame) / 48_000))
        }
        let original = AVURLAsset(url: url)
        let track = try #require(try await original.loadTracks(withMediaType: .audio).first)
        let carrier = AVMutableComposition()
        let carrierTrack = try #require(carrier.addMutableTrack(withMediaType: .audio, preferredTrackID: 901))
        // Repeated 1× slices with an interior empty edit, on the edited clock.
        for start: Int64 in [0, 19_200, 33_600, 48_000] {
            let length: Int64 = start == 48_000 ? 4_800 : 14_400
            try carrierTrack.insertTimeRange(CMTimeRange(start: .zero, duration: time(length)), of: track, at: time(start))
        }
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        let segments = [
            segment(.freeze, edited: 0..<9_600, source: 7_200..<7_200),
            segment(.clip, edited: 9_600..<48_000, source: 7_200..<26_400, rate: halfSpeed),
            segment(.gap, edited: 48_000..<52_800, source: 26_400..<31_200),
        ]
        let source = AudioEditing.PlaybackSource(retimedCarrier: carrier, original: original,
                                                 snappedSegments: segments,
                                                 originalTracksByCarrierID: [carrierTrack.trackID: track])
        var edits = AudioEdits()
        edits.normalizeLoudness = true
        edits.loudnessTarget = .podcast
        let analysis = try #require(try await AudioEditing.measureLoudness(for: source, edits: edits))
        let description = try #require(try await track.load(.formatDescriptions).first)
        let delivery = try #require(AudioDeliveryFormat.preview(of: description))
        let input = try RetimedAudioExportInput(asset: original, track: track, segments: segments,
                                                trackRange: try await track.load(.timeRange), sampleRate: delivery.sampleRate)
        let exportGain = try await AudioEditing.gain(for: input, edits: edits, delivery: delivery)
        #expect(exportGain > 2)
        let previewGainDB = try #require(analysis.gainDB)
        #expect(abs(previewGainDB - 20 * log10(exportGain)) < 1e-6)

        let playback = try #require(try await AudioEditing.playbackSession(for: source, edits: edits, analysis: analysis,
                                                                         waitsForRenderer: true))
        #expect(playback.mix.inputParameters.first?.trackID == carrierTrack.trackID)
        #expect(playback.mix.inputParameters.first?.audioTapProcessor != nil)
        let client = try #require(playback.session.primaryTap)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        client.rendererWaitLimit = 0.5
        client.prepare(maxFrames: 1_024, format: format.streamDescription.pointee)
        defer { client.unprepare() }

        let sliceDuration = time(1_024)
        let silence = [Float](repeating: 0, count: 1_024)
        #expect(slice(client, start: 0, duration: sliceDuration) == silence)
        // Seek past the original asset's end, where half-speed playback still has the selected tone.
        let played = slice(client, start: 38_400, duration: sliceDuration, newStream: true)
        try #require(played.count == 1_024)
        let peak = played.map { abs($0) }.max() ?? 0
        let crossings = zip(played, played.dropFirst()).filter { $0.0 <= 0 && $0.1 > 0 }.count
        #expect(peak > 0.04 && peak < 0.4)
        #expect((18...24).contains(crossings))
        #expect(slice(client, start: 50_000, duration: sliceDuration) == silence)
        #expect(playback.session.issue == nil)

        for duration in [CMTime.invalid, .indefinite, .zero, time(-1)] {
            #expect(slice(client, start: 39_424, duration: duration) == silence)
        }
        let wrongRate = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        client.prepare(maxFrames: 1_024, format: wrongRate.streamDescription.pointee)
        #expect(client.issue != nil)
        #expect(slice(client, start: 38_400, duration: sliceDuration) == silence)
        var unsupported = format.streamDescription.pointee
        unsupported.mFormatFlags = 0
        client.prepare(maxFrames: 1_024, format: unsupported)
        #expect(slice(client, start: 38_400, duration: sliceDuration).isEmpty)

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

    private func segment(_ kind: TimelineSegment.Kind, edited: Range<Int64>, source: Range<Int64>,
                         rate: RationalRate? = nil) -> TimelineSegment {
        let id = UUID()
        let start = time(edited.lowerBound), end = time(edited.upperBound)
        let sourceStart = time(source.lowerBound), sourceEnd = time(source.upperBound)
        return TimelineSegment(id: id, sectionID: id, kind: kind, rationalRate: rate,
                               start: start.seconds, end: end.seconds, sourceStart: sourceStart.seconds,
                               sourceEnd: sourceEnd.seconds, startTime: start, endTime: end,
                               sourceStartTime: sourceStart, sourceEndTime: sourceEnd, usesRetimeMath: true)
    }

    private func time(_ frame: Int64) -> CMTime {
        CMTime(value: frame, timescale: 48_000)
    }
}
