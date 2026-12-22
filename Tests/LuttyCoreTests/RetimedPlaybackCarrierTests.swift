@preconcurrency import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RetimedPlaybackCarrierTests {
    @Test @MainActor func nativeCarrierMapsPictureAndPlaysReplacingMixOnEditedClock() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyPlaybackCarrier-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sample: @Sendable (Int, Int) -> Float = { frame, _ in
            let (frequency, amplitude): (Double, Double)
            switch frame {
            case 12_000..<19_200: (frequency, amplitude) = (997, 0.12)
            case 24_000...: (frequency, amplitude) = (431, 0.08)
            default: (frequency, amplitude) = (257, 0.015)
            }
            return Float(amplitude * sin(2 * .pi * frequency * Double(frame) / 48_000))
        }

        let url = try await makeAudioClip(in: directory, name: "carrier", seconds: 1, sample: sample)

        // Source cuts snap to frames 3, 12 and 15 on the fixture's 30 fps grid.
        // The edited clock has a lead, 0.6 s at half speed, a gap, a hold, and 0.5 s at 1×.
        let sections: [[String: Any]] = [
            ["id": UUID().uuidString, "start": 0, "disposition": "gap"],
            ["id": UUID().uuidString, "start": 0.096, "disposition": "keep",
             "rateNumerator": 1, "rateDenominator": 2],
            ["id": UUID().uuidString, "start": 0.407, "disposition": "gap"],
            ["id": UUID().uuidString, "start": 0.509, "disposition": "keep",
             "holdID": UUID().uuidString, "holdDurationValue": 1, "holdDurationTimeScale": 5],
        ]
        let stored = try JSONSerialization.data(withJSONObject: ["rippleDelete": false, "sections": sections])
        let timeline = try JSONDecoder().decode(TimelineEdits.self, from: stored)
        let carrier = try await RetimedPlaybackCarrier(url, timeline: timeline)
        let asset = carrier.composition
        let end = time(72_000)
        #expect(carrier.duration == end)
        #expect(try await asset.load(.duration) == end)
        #expect(carrier.snappedSegments.map(\.kind) == [.gap, .clip, .gap, .freeze, .clip])
        #expect(carrier.snappedSegments.map(\.startTime) == [0, 4_800, 33_600, 38_400, 48_000].map(time))

        let sourceVideo = try #require(try await carrier.original.loadTracks(withMediaType: .video).first)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first as? AVCompositionTrack)
        let originalTransform = try await sourceVideo.load(.preferredTransform)
        #expect(try await video.load(.preferredTransform) == originalTransform)
        let videoEdits = video.segments
        let pictures = videoEdits.filter { !$0.isEmpty }
        #expect(pictures.map(\.sourceTrackID) == [sourceVideo.trackID, sourceVideo.trackID, sourceVideo.trackID])
        #expect(pictures.map(\.timeMapping.target) == [range(4_800..<33_600), range(38_400..<48_000), range(48_000..<72_000)])
        #expect(pictures.map(\.timeMapping.source.duration) == [time(14_400), CMTime(value: 1, timescale: 30), time(24_000)])
        #expect(pictures.dropFirst().first?.timeMapping.source.start == pictures.last?.timeMapping.source.start)
        for gap in [range(0..<4_800), range(33_600..<38_400)] {
            #expect(videoEdits.contains { $0.isEmpty && $0.timeMapping.target == gap })
        }

        let sourceAudio = try #require(try await carrier.original.loadTracks(withMediaType: .audio).first)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        try #require(audioTracks.count == 1)
        let audio = try #require(audioTracks.first as? AVCompositionTrack)
        let sourceLanguage = try await sourceAudio.load(.languageCode)
        let sourceLanguageTag = try await sourceAudio.load(.extendedLanguageTag)
        #expect(try await audio.load(.languageCode) == sourceLanguage)
        #expect(try await audio.load(.extendedLanguageTag) == sourceLanguageTag)
        let description = try #require(try await audio.load(.formatDescriptions).first)
        let format = try #require(AudioDeliveryFormat.preview(of: description))
        #expect(format.sampleRate == 48_000)
        #expect(format.sourceChannels == 1)
        let slices = audio.segments.filter { !$0.isEmpty }
        try #require(slices.count == 3)
        #expect(slices.allSatisfy {
            $0.sourceTrackID == sourceAudio.trackID && $0.timeMapping.source.duration == $0.timeMapping.target.duration
        })
        #expect(slices.map(\.timeMapping.target) == [range(4_800..<19_200), range(19_200..<33_600), range(48_000..<72_000)])
        #expect(slices[0].timeMapping.source == slices[1].timeMapping.source)

        let assembled = try await carrier.makePlayerItem(edits: AudioEdits())
        #expect(assembled.audioSession?.matches(assembled.item.asset) == true)
        #expect(assembled.item.audioMix?.inputParameters.first?.trackID == audio.trackID)
        #expect(assembled.item.audioMix?.inputParameters.first?.audioTapProcessor != nil)

        let playback = try #require(try await carrier.replacingAudio(edits: AudioEdits(), waitsForRenderer: true))
        let samples = try readMix(playback.mix, asset: asset, track: audio, frames: 0..<72_000)
        checkSlice(samples[22_560..<24_960], peak: 0.04...0.2, crossings: 47...53, "Sequential half speed")
        #expect(samples[1_200..<3_600].allSatisfy { abs($0) < 0.001 })
        #expect(samples[34_800..<37_200].allSatisfy { abs($0) < 0.001 })
        #expect(samples[40_800..<45_600].allSatisfy { abs($0) < 0.001 })
        checkSlice(samples[52_800..<55_200], peak: 0.04...0.13, crossings: 20...23, "Resumed normal speed")
        #expect(playback.session.issue == nil)

        // The same half-speed window begins inside the repeated carrier edit. Its carrier
        // source has the quiet 257 Hz tone, while its mapped original has the loud 997 Hz tone.
        let seek = try #require(try await carrier.replacingAudio(edits: AudioEdits(), waitsForRenderer: true,
                                                                startingAt: time(21_601)))
        let afterSeek = try readMix(seek.mix, asset: asset, track: audio, frames: 21_601..<72_000)
        checkSlice(afterSeek[(22_560 - 21_601)..<(24_960 - 21_601)], peak: 0.04...0.2, crossings: 47...53, "Half speed after seek")
        #expect(seek.session.issue == nil)

        let waveform = try #require(try await AudioEditing.waveform(from: url, timeline: timeline, bins: 15))
        #expect(waveform.channelCount == 1)
        try #require(waveform.left.count == 15)
        #expect(waveform.left[0] == 0)
        #expect(waveform.left[5] > 0.04)
        #expect(waveform.left[7..<10].allSatisfy { $0 < 0.001 })
        #expect(waveform.left[11] > 0.04)
        #expect(waveform.right.allSatisfy { $0 == 0 })
    }

    @Test func rampsMutedClipsAndConformedClipsPlay() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            for (name, frameRate) in [("24", FrameRate.rate24), ("29.97", .ntsc29_97), ("30", .rate30)] {
                let clip = try await makeAudioClip(in: folder, name: name, seconds: 1, frameRate: frameRate) { frame, _ in
                    Float(0.35 * sin(2 * .pi * 440 * Double(frame) / 48_000))
                }
                let duration = try await AVURLAsset(url: clip).load(.duration)
                var ramped = TimelineEdits()
                let shot = try #require(ramped.segments(sourceDuration: duration).first).id
                let changed = ramped.setSpeedRamp(segmentID: shot, ramp: .easeIn(), audioMode: .varispeed, sourceDuration: duration)
                try #require(changed)
                let carrier = try await RetimedPlaybackCarrier(clip, timeline: ramped)
                let end = try #require(carrier.snappedSegments.last?.endTime)
                #expect(carrier.duration == end, "\(name) fps")
                #expect(try await carrier.composition.load(.duration) == end, "\(name) fps")

                let audio = try #require(try await carrier.composition.loadTracks(withMediaType: .audio).first)
                let middle = Int64(end.seconds * 24_000)
                let playback = try #require(try await carrier.replacingAudio(edits: AudioEdits(), waitsForRenderer: true,
                                                                             startingAt: time(middle)))
                let sound = try readMix(playback.mix, asset: carrier.composition, track: audio, frames: middle..<(middle + 4_800))
                #expect(sound.contains { abs($0) > 0.02 } && playback.session.issue == nil, "\(name) fps after a seek")

                guard frameRate == .rate30 else { continue }
                var muted = TimelineEdits()
                let half = try #require(RationalRate(numerator: 1, denominator: 2))
                let owner = try #require(muted.segments(sourceDuration: duration).first).id
                let silenced = muted.setSpeed(segmentID: owner, rate: half, audioMode: .mute, sourceDuration: duration)
                try #require(silenced)
                let silent = try await RetimedPlaybackCarrier(clip, timeline: muted)
                #expect(try await silent.composition.loadTracks(withMediaType: .audio).isEmpty)
                #expect(try await silent.replacingAudio(edits: AudioEdits(), waitsForRenderer: true) == nil)
            }

            let fast = folder.appending(path: "120.mov")
            try await writeTestVideo(to: fast, frameRate: FrameRate(numerator: 120), frameCount: 60)
            var conformed = TimelineEdits()
            let didConform = conformed.conform(sourceFPS: 120, sourceFrameDuration: CMTime(value: 1, timescale: 120),
                                               to: .rate30, sourceDuration: CMTime(value: 60, timescale: 120))
            try #require(didConform)
            let carrier = try await RetimedPlaybackCarrier(fast, timeline: conformed)
            #expect(abs(carrier.duration.seconds - 2) < 1e-4)
            #expect(carrier.steppedTime(from: .zero, by: 30) == CMTime(value: 1, timescale: 1))
        }
    }

    @Test func videoOnlyCarrierKeepsATrailingGap() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimeTail-\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try await writeTestVideo(to: url, frameCount: 6)
        let stored = try JSONSerialization.data(withJSONObject: [
            "rippleDelete": false,
            "sections": [
                ["id": UUID().uuidString, "start": 0, "disposition": "keep",
                 "rateNumerator": 1, "rateDenominator": 2],
                ["id": UUID().uuidString, "start": 0.1, "disposition": "gap"],
            ],
        ])
        let timeline = try JSONDecoder().decode(TimelineEdits.self, from: stored)
        let carrier = try await RetimedPlaybackCarrier(url, timeline: timeline)
        let end = CMTime(value: 3, timescale: 10)
        #expect(carrier.duration == end)
        #expect(try await carrier.composition.load(.duration) == end)
        let picture = try #require(try await carrier.composition.loadTracks(withMediaType: .video).first)
        let segments = try await picture.load(.segments)
        let gap = try #require(carrier.snappedSegments.last)
        #expect(gap.isGap)
        #expect(gap.startTime == CMTime(value: 1, timescale: 5))
        #expect(gap.endTime == end)
        let anchor = try #require(segments.last)
        #expect(!anchor.isEmpty)
        #expect(anchor.timeMapping.target.start >= gap.startTime)
        #expect(anchor.timeMapping.target.end == end)
        #expect(carrier.isPictureGap(at: anchor.timeMapping.target.start.seconds))
        var grade = Grade()
        grade.timeline = timeline
        let capture = try await GradeEngine().editedVideoFrame(from: url, at: end.seconds, with: grade)
        #expect(capture.isGap && capture.time == CMTime(value: 8, timescale: 30).seconds)
    }

    @Test func clockAnchorKeepsTheUncoveredTailOfThePrimaryTrackBlack() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyRetimePictureTail-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.mp4")
        try await writeTestVideo(to: original, frameCount: 6)
        let input = AVURLAsset(url: original)
        let video = try #require(try await input.loadTracks(withMediaType: .video).first)
        let composed = AVMutableComposition()
        for count: Int64 in [3, 6] {
            let track = try #require(composed.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: count, timescale: 30)), of: video, at: .zero)
        }
        let url = folder.appending(path: "two-tracks.mov")
        let session = try #require(AVAssetExportSession(asset: composed, presetName: AVAssetExportPresetPassthrough))
        session.outputURL = url
        session.outputFileType = .mov
        await session.export()
        if let error = session.error { throw error }
        try #require(session.status == .completed)

        var timeline = TimelineEdits()
        let originalEnd = CMTime(value: 6, timescale: 30)
        let owner = try #require(timeline.segments(sourceDuration: originalEnd).first).id
        let slow = try #require(RationalRate(numerator: 1, denominator: 2))
        try #require(timeline.setSpeed(segmentID: owner, rate: slow, sourceDuration: originalEnd) == true)
        let carrier = try await RetimedPlaybackCarrier(url, timeline: timeline)
        #expect(carrier.duration == CMTime(value: 12, timescale: 30))
        #expect(!carrier.isPictureGap(at: 0.1))
        #expect(carrier.isPictureGap(at: 0.3))
        #expect(carrier.isPictureGap(at: 0.39))
    }

    private func readMix(_ mix: AVAudioMix, asset: AVComposition, track: AVAssetTrack,
                         frames: Range<Int64>) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        defer { if reader.status == .reading { reader.cancelReading() } }
        var settings = AudioEditing.floatPCM
        settings[AVSampleRateKey] = 48_000
        settings[AVNumberOfChannelsKey] = 1
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        output.audioMix = mix
        reader.timeRange = range(frames)
        try #require(reader.canAdd(output))
        reader.add(output)
        try #require(reader.startReading())
        var result: [Float] = []
        result.reserveCapacity(frames.count)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard sample.numSamples > 0 else { continue }
            let start = CMTimeConvertScale(sample.presentationTimeStamp, timescale: 48_000,
                                           method: .roundHalfAwayFromZero).value
            try #require(start == frames.lowerBound + Int64(result.count))
            try #require(sample.numSamples <= frames.count - result.count)
            try sample.withAudioBufferList { buffers, _ in
                let buffer = try #require(buffers.first)
                try #require(buffers.count == 1 && buffer.mNumberChannels == 1)
                try #require(Int(buffer.mDataByteSize) >= sample.numSamples * MemoryLayout<Float>.stride)
                let data = try #require(buffer.mData).assumingMemoryBound(to: Float.self)
                result.append(contentsOf: UnsafeBufferPointer(start: data, count: sample.numSamples))
            }
        }
        if let error = reader.error { throw error }
        try #require(reader.status == .completed)
        try #require(result.count == frames.count)
        return result
    }

    private func checkSlice(_ samples: ArraySlice<Float>, peak: ClosedRange<Float>, crossings: ClosedRange<Int>,
                            _ label: String, location: SourceLocation = #_sourceLocation) {
        #expect(peak.contains(samples.map { abs($0) }.max() ?? 0), "\(label)", sourceLocation: location)
        let upwardCrossings = zip(samples, samples.dropFirst()).filter { $0.0 <= 0 && $0.1 > 0 }.count
        #expect(crossings.contains(upwardCrossings), "\(label)", sourceLocation: location)
    }

    private func time(_ frame: Int64) -> CMTime {
        CMTime(value: frame, timescale: 48_000)
    }

    private func range(_ frames: Range<Int64>) -> CMTimeRange {
        CMTimeRange(start: time(frames.lowerBound), end: time(frames.upperBound))
    }
}
