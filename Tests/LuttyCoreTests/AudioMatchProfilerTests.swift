import AudioToolbox
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.serialized, .timeLimit(.minutes(2)))
struct AudioMatchProfilerTests {
    private let sampleRate: Double = 48_000

    private struct AudioTrackSpec {
        let name: String
        let channels: Int
        let layoutTag: AudioChannelLayoutTag
        let isEnabled: Bool
        let sample: (Int, Int) -> Float

        init(
            name: String,
            channels: Int,
            layoutTag: AudioChannelLayoutTag,
            isEnabled: Bool = true,
            sample: @escaping (Int, Int) -> Float
        ) {
            self.name = name
            self.channels = channels
            self.layoutTag = layoutTag
            self.isEnabled = isEnabled
            self.sample = sample
        }
    }

    @Test(.tags(.media), .mediaTest) func loudSpatialFourChannelBeforeQuietStereoSelectsStereoTrackWithoutPollution() async throws {
        let dir = try makeTempDirectory("ProfilerSpatialFirst")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rate = sampleRate
        let movURL = try await makeMultiTrackMOV(
            in: dir,
            name: "spatial-first",
            seconds: 1.0,
            tracks: [
                // Track 1: loud 4-channel Ambisonic B-format (~-2 LUFS) placed FIRST.
                AudioTrackSpec(
                    name: "spatial-loud",
                    channels: 4,
                    layoutTag: kAudioChannelLayoutTag_Ambisonic_B_Format,
                    isEnabled: true
                ) { frame, _ in
                    Float(0.60 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
                // Track 2: quiet 2-channel stereo (~-24 LUFS) placed SECOND and disabled.
                AudioTrackSpec(
                    name: "stereo-quiet",
                    channels: 2,
                    layoutTag: kAudioChannelLayoutTag_Stereo,
                    isEnabled: false
                ) { frame, _ in
                    Float(0.06 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
            ]
        )

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let result = try await AudioMatchProfiler.profile(url: movURL, cache: cache)

        #expect(result.url == movURL.standardizedFileURL)
        #expect(result.availableTracks.count == 2)
        #expect(result.availableTracks[0].channelCount == 4)
        #expect(result.availableTracks[0].isSpatial)
        #expect(result.availableTracks[1].channelCount == 2)
        #expect(!result.availableTracks[1].isSpatial)

        let selected = try #require(result.selectedTrack)
        #expect(selected == result.availableTracks[1])
        #expect(result.snapshotToken == "track:\(selected.trackID)")
        #expect(result.sourceRevision != nil)
        #expect(!result.cacheHit)

        // Stereo 997 Hz sine at amplitude 0.06: mean square per ch = 0.06^2 / 2 = 0.0018;
        // 2 channels sum = 0.0036 -> 10*log10(0.0036) ≈ -24.4 dB (~-25.1 LUFS with BS.1770 offset).
        // Loud 4-ch track (~-1.5 LUFS) must NOT pollute the measured loudness.
        let lufs = try #require(result.profile.integratedLUFS)
        #expect(lufs < -20.0)
        #expect(abs(lufs - (-24.4)) < 1.5)

        let identity = result.clipIdentity(timeline: TimelineEdits())
        #expect(identity.sourceRevision == result.sourceRevision)
        #expect(identity.snapshotToken == result.snapshotToken)
    }

    @Test(.tags(.media), .mediaTest) func dualStereoThrowsAmbiguousAndPreferredTrackProfilesEachIndependently() async throws {
        let dir = try makeTempDirectory("ProfilerDualStereo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rate = sampleRate
        let movURL = try await makeMultiTrackMOV(
            in: dir,
            name: "dual-stereo",
            seconds: 1.0,
            tracks: [
                // Loud stereo track (~-9 LUFS).
                AudioTrackSpec(
                    name: "loud-stereo",
                    channels: 2,
                    layoutTag: kAudioChannelLayoutTag_Stereo
                ) { frame, _ in
                    Float(0.35 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
                // Quiet stereo track (~-25 LUFS).
                AudioTrackSpec(
                    name: "quiet-stereo",
                    channels: 2,
                    layoutTag: kAudioChannelLayoutTag_Stereo
                ) { frame, _ in
                    Float(0.05 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
            ]
        )

        let asset = AVURLAsset(url: movURL)
        let inspected = try await AudioTrackSelection.inspect(asset: asset)
        try #require(inspected.count == 2)
        let track1ID = inspected[0].info.trackID
        let track2ID = inspected[1].info.trackID

        // Automatic selection must reject dual stereo as ambiguous.
        do {
            _ = try await AudioMatchProfiler.profile(url: movURL, cache: nil)
            Issue.record("Expected AudioTrackSelection.SelectionError.ambiguous for dual-stereo clip.")
        } catch let error as AudioTrackSelection.SelectionError {
            switch error {
            case .ambiguous(let url, let candidates):
                #expect(url == movURL.standardizedFileURL)
                #expect(candidates.map(\.trackID) == [track1ID, track2ID])
            case .invalidPreferredTrack:
                Issue.record("Expected ambiguous error, got invalidPreferredTrack.")
            }
        }

        // Invalid preferred track ID throws invalidPreferredTrack.
        do {
            _ = try await AudioMatchProfiler.profile(url: movURL, preferredTrackID: 999, cache: nil)
            Issue.record("Expected AudioTrackSelection.SelectionError.invalidPreferredTrack.")
        } catch let error as AudioTrackSelection.SelectionError {
            switch error {
            case .invalidPreferredTrack(let url, let trackID, let available):
                #expect(url == movURL.standardizedFileURL)
                #expect(trackID == 999)
                #expect(available.map(\.trackID) == [track1ID, track2ID])
            case .ambiguous:
                Issue.record("Expected invalidPreferredTrack error, got ambiguous.")
            }
        }

        // Explicit preferred track IDs profile each track independently.
        let r1 = try await AudioMatchProfiler.profile(url: movURL, preferredTrackID: track1ID, cache: nil)
        let r2 = try await AudioMatchProfiler.profile(url: movURL, preferredTrackID: track2ID, cache: nil)

        #expect(r1.selectedTrack?.trackID == track1ID)
        #expect(r2.selectedTrack?.trackID == track2ID)
        #expect(r1.snapshotToken == "track:\(track1ID)")
        #expect(r2.snapshotToken == "track:\(track2ID)")
        #expect(r1.snapshotToken != r2.snapshotToken)

        let lufs1 = try #require(r1.profile.integratedLUFS)
        let lufs2 = try #require(r2.profile.integratedLUFS)
        #expect(lufs1 - lufs2 > 14.0)
    }

    @Test(.tags(.media), .mediaTest) func analysisCacheHitsMissesAndBypassBehavior() async throws {
        let dir = try makeTempDirectory("ProfilerCache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rate = sampleRate
        let movURL = try await makeMultiTrackMOV(
            in: dir,
            name: "cached-dual",
            seconds: 1.0,
            tracks: [
                AudioTrackSpec(
                    name: "track-a",
                    channels: 2,
                    layoutTag: kAudioChannelLayoutTag_Stereo
                ) { frame, _ in
                    // Quiet first half, loud second half so trimming changes profile clearly.
                    let amp = frame < 24_000 ? 0.08 : 0.45
                    return Float(amp * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
                AudioTrackSpec(
                    name: "track-b",
                    channels: 2,
                    layoutTag: kAudioChannelLayoutTag_Stereo
                ) { frame, _ in
                    Float(0.15 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
            ]
        )

        let asset = AVURLAsset(url: movURL)
        let duration = try await asset.load(.duration)
        let inspected = try await AudioTrackSelection.inspect(asset: asset)
        try #require(inspected.count == 2)
        let track1ID = inspected[0].info.trackID
        let track2ID = inspected[1].info.trackID

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))

        // First call -> cache miss and writes entry.
        let first = try await AudioMatchProfiler.profile(url: movURL, preferredTrackID: track1ID, cache: cache)
        #expect(!first.cacheHit)
        #expect(try cache.stats(feature: AudioMatchProfiler.featureID).entries == 1)

        // Second identical call -> cache hit with identical profile.
        let second = try await AudioMatchProfiler.profile(url: movURL, preferredTrackID: track1ID, cache: cache)
        #expect(second.cacheHit)
        #expect(second.profile == first.profile)
        #expect(second.snapshotToken == first.snapshotToken)

        // Toggling rippleDelete only (UI-only flag) still hits cache.
        var rippleToggled = TimelineEdits()
        rippleToggled.rippleDelete = false
        let third = try await AudioMatchProfiler.profile(
            url: movURL,
            timeline: rippleToggled,
            preferredTrackID: track1ID,
            cache: cache
        )
        #expect(third.cacheHit)
        #expect(third.profile == first.profile)

        // Changing TimelineEdits (cut + delete second half) misses cache and produces quieter profile.
        var trimmed = TimelineEdits()
        let splitSecondHalf = trimmed.split(at: CMTime(value: 1, timescale: 2), sourceDuration: duration)
        let secondHalfID = try #require(splitSecondHalf)
        let deletedSecondHalf = trimmed.delete(segmentID: secondHalfID, sourceDuration: duration.seconds)
        #expect(deletedSecondHalf)

        let trimmedFirst = try await AudioMatchProfiler.profile(
            url: movURL,
            timeline: trimmed,
            preferredTrackID: track1ID,
            cache: cache
        )
        #expect(!trimmedFirst.cacheHit)
        let fullLUFS = try #require(first.profile.integratedLUFS)
        let trimmedLUFS = try #require(trimmedFirst.profile.integratedLUFS)
        #expect(fullLUFS - trimmedLUFS > 8.0)

        // Repeating the same trimmed timeline hits cache.
        let trimmedSecond = try await AudioMatchProfiler.profile(
            url: movURL,
            timeline: trimmed,
            preferredTrackID: track1ID,
            cache: cache
        )
        #expect(trimmedSecond.cacheHit)
        #expect(trimmedSecond.profile == trimmedFirst.profile)

        // Switching preferredTrackID misses cache and updates snapshotToken.
        let otherTrack = try await AudioMatchProfiler.profile(
            url: movURL,
            preferredTrackID: track2ID,
            cache: cache
        )
        #expect(!otherTrack.cacheHit)
        #expect(otherTrack.snapshotToken == "track:\(track2ID)")
        #expect(otherTrack.snapshotToken != first.snapshotToken)

        // Bypassing cache (`cache: nil`) neither reads nor writes the cache.
        let entriesBeforeBypass = try cache.stats(feature: AudioMatchProfiler.featureID).entries
        let bypassed = try await AudioMatchProfiler.profile(
            url: movURL,
            preferredTrackID: track1ID,
            cache: nil
        )
        #expect(!bypassed.cacheHit)
        #expect(bypassed.profile == first.profile)
        #expect(try cache.stats(feature: AudioMatchProfiler.featureID).entries == entriesBeforeBypass)

        // Separate empty cache verifies `cache: nil` does not write anything.
        let emptyCache = AnalysisCache(directory: dir.appending(path: "empty-cache", directoryHint: .isDirectory))
        let uncached = try await AudioMatchProfiler.profile(url: movURL, preferredTrackID: track1ID, cache: nil)
        #expect(!uncached.cacheHit)
        #expect(try emptyCache.stats(feature: AudioMatchProfiler.featureID).entries == 0)
    }

    @Test(.tags(.media), .mediaTest) func editedAndRetimedProfilingMatchesDirectAudioMatchEditedPCM() async throws {
        let dir = try makeTempDirectory("ProfilerEditedRetimed")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rate = sampleRate
        let movURL = try await makeMultiTrackMOV(
            in: dir,
            name: "edited-retimed",
            seconds: 1.5,
            tracks: [
                // Spatial track first to ensure composition/retime mapping still resolves the selected stereo track.
                AudioTrackSpec(
                    name: "spatial-loud",
                    channels: 4,
                    layoutTag: kAudioChannelLayoutTag_Ambisonic_B_Format
                ) { frame, _ in
                    Float(0.70 * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
                AudioTrackSpec(
                    name: "stereo-primary",
                    channels: 2,
                    layoutTag: kAudioChannelLayoutTag_Stereo
                ) { frame, _ in
                    let amp: Double = frame < 48_000 ? 0.10 : 0.35
                    return Float(amp * sin(2.0 * .pi * 997.0 * Double(frame) / rate))
                },
            ]
        )

        let originalAsset = try await MediaFormats.prepareVideoAsset(movURL, preciseTiming: true)
        let sourceDuration = try await originalAsset.load(.duration)
        let selection = try await AudioTrackSelection.select(in: originalAsset)
        let primaryTrack = try #require(selection.track)

        // 1. Non-ripple delete gap over [0.5s, 1.0s).
        var gapTimeline = TimelineEdits()
        gapTimeline.rippleDelete = false
        let splitMiddle = gapTimeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let middleID = try #require(splitMiddle)
        let splitEnd = gapTimeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        _ = try #require(splitEnd)
        let deletedMiddle = gapTimeline.delete(segmentID: middleID, sourceDuration: sourceDuration.seconds)
        #expect(deletedMiddle)

        let profiledGap = try await AudioMatchProfiler.profile(url: movURL, timeline: gapTimeline, cache: nil)

        var normalizedGap = gapTimeline
        normalizedGap.rippleDelete = true
        let composition = try await normalizedGap.asset(from: originalAsset)
        let compAudioTracks = try await composition.loadTracks(withMediaType: .audio)
        let matchedCompTrack = try #require(compAudioTracks.last) // second audio track corresponds to stereo-primary
        let directGap = try await AudioMatchEditedPCM.measure(asset: composition, track: matchedCompTrack)

        #expect(profiledGap.profile == directGap)
        #expect((profiledGap.profile.noiseFloorLUFS ?? 0) <= -85.0)

        // 2. Retimed timeline: 2x speed on second segment + 0.25s freeze hold.
        let frames = try await VideoFrameTimeline.load(from: movURL)
        var retimedTimeline = TimelineEdits()
        let splitRetimed = retimedTimeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let secondSegID = try #require(splitRetimed)
        let doubleSpeed = try #require(RationalRate(numerator: 2, denominator: 1))
        let speedApplied = retimedTimeline.setSpeed(segmentID: secondSegID, rate: doubleSpeed, sourceDuration: sourceDuration)
        #expect(speedApplied)
        let freezeID = try await retimedTimeline.insertFreezeFrame(
            atEditedTime: CMTime(value: 1, timescale: 2),
            duration: CMTime(value: 1, timescale: 4),
            sourceDuration: sourceDuration,
            using: frames
        )
        #expect(freezeID != nil)
        #expect(retimedTimeline.hasRetimeEdits)

        let profiledRetimed = try await AudioMatchProfiler.profile(url: movURL, timeline: retimedTimeline, cache: nil)
        let expectedSegments = try await frames.retimedSegments(for: retimedTimeline)
        let directRetimed = try await AudioMatchEditedPCM.measure(
            asset: originalAsset,
            track: primaryTrack,
            segments: expectedSegments
        )

        #expect(profiledRetimed.profile == directRetimed)
        #expect((profiledRetimed.profile.noiseFloorLUFS ?? 0) <= -85.0)
    }

    @Test(.tags(.media), .mediaTest) func videoOnlyClipReturnsSilentWithNoneSnapshotToken() async throws {
        let dir = try makeTempDirectory("ProfilerNoAudio")
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appending(path: "silent-video.mov")
        try await writeTestVideo(to: videoURL, frameCount: 15)

        let result = try await AudioMatchProfiler.profile(url: videoURL, cache: nil)
        #expect(result.profile == .silent)
        #expect(result.selectedTrack == nil)
        #expect(result.availableTracks.isEmpty)
        #expect(result.snapshotToken == "track:none")
        #expect(!result.cacheHit)

        do {
            _ = try await AudioMatchProfiler.profile(url: videoURL, preferredTrackID: 1, cache: nil)
            Issue.record("Expected invalidPreferredTrack for video-only clip with explicit preferredTrackID.")
        } catch let error as AudioTrackSelection.SelectionError {
            #expect(error == .invalidPreferredTrack(url: videoURL.standardizedFileURL, trackID: 1, available: []))
        }
    }

    // MARK: - Helpers

    private func makeTempDirectory(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Lutty\(prefix)-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private func makeMultiTrackMOV(
        in directory: URL,
        name: String,
        seconds: Double,
        tracks: [AudioTrackSpec]
    ) async throws -> URL {
        let frames = Int((seconds * sampleRate).rounded())
        let duration = CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(sampleRate))

        let videoURL = directory.appending(path: "\(name)-video.mp4")
        try await writeTestVideo(to: videoURL, frameCount: max(2, Int((seconds * 30).rounded(.up))))

        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let videoInput = try #require(try await videoAsset.loadTracks(withMediaType: .video).first)
        let videoTrack = try #require(composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ))
        let videoDuration = try await videoAsset.load(.duration)
        try videoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: min(duration, videoDuration)),
            of: videoInput,
            at: .zero
        )

        for spec in tracks {
            let audioURL = directory.appending(path: "\(name)-\(spec.name).caf")
            let layout = try #require(AVAudioChannelLayout(layoutTag: spec.layoutTag))
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = buffer.frameCapacity
            let data = try #require(buffer.floatChannelData)
            for channel in 0..<spec.channels {
                for frame in 0..<frames {
                    data[channel][frame] = spec.sample(frame, channel)
                }
            }
            do {
                let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
                try file.write(from: buffer)
            }

            let audioAsset = AVURLAsset(url: audioURL)
            let audioInput = try #require(try await audioAsset.loadTracks(withMediaType: .audio).first)
            let audioTrack = try #require(composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ))
            audioTrack.isEnabled = spec.isEnabled
            let audioDuration = try await audioAsset.load(.duration)
            try audioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: min(duration, audioDuration)),
                of: audioInput,
                at: .zero
            )
        }

        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let outputURL = directory.appending(path: "\(name).mov")
        session.outputURL = outputURL
        session.outputFileType = .mov
        await session.export()
        guard session.status == .completed else {
            throw session.error ?? LuttyError.message("Could not export multi-track MOV fixture \(name).")
        }
        return outputURL
    }
}
