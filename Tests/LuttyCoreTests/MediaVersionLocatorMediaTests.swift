import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct MediaVersionLocatorMediaTests {
    @Test func confirmsTrimAndDuplicateWithEnvelopeAndCachesResults() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let keeperURL = dir.appending(path: "keeper.mov")
        let dupURL = dir.appending(path: "duplicate.mov")
        let trimURL = dir.appending(path: "trim.mov")
        let mismatchURL = dir.appending(path: "mismatch.mov")

        // Generate 3.0 s (90 frames @ 30 fps) 64x36 clip with time-varying colors + modulated audio.
        try await writeClip(
            to: keeperURL,
            startFrame: 0,
            frameCount: 90,
            audioStartSecond: 0.0,
            audioDuration: 3.0,
            colorShift: 0
        )
        // Re-encoded duplicate (same 0..3.0 s video & audio).
        try await writeClip(
            to: dupURL,
            startFrame: 0,
            frameCount: 90,
            audioStartSecond: 0.0,
            audioDuration: 3.0,
            colorShift: 0
        )
        // Trimmed copy starting at 1.0 s (frame 30), duration 1.5 s (45 frames).
        try await writeClip(
            to: trimURL,
            startFrame: 30,
            frameCount: 45,
            audioStartSecond: 1.0,
            audioDuration: 1.5,
            colorShift: 0
        )
        // Visually mismatched same-length clip (inverted colors, same audio) must NOT confirm as duplicate.
        try await writeClip(
            to: mismatchURL,
            startFrame: 0,
            frameCount: 90,
            audioStartSecond: 0.0,
            audioDuration: 3.0,
            colorShift: 120
        )

        let candidates = [
            MediaVersions.Stack(
                keeper: keeperURL.path,
                members: [
                    MediaVersions.Member(file: dupURL.path, relation: .duplicateCandidate),
                    MediaVersions.Member(file: mismatchURL.path, relation: .duplicateCandidate),
                    MediaVersions.Member(file: trimURL.path, relation: .trimCandidate),
                ]
            ),
        ]

        // Test cache: nil writes nothing.
        let cache = AnalysisCache(directory: dir.appending(path: "cache"))
        let uncached = try await MediaVersionLocator.confirm(candidates, strategy: .envelopeOnly, cache: nil)
        #expect(try cache.stats(feature: "media.version-confirm").entries == 0)

        let stack = try #require(uncached.first)
        #expect(stack.evidence == .audioEnvelopeAndFrames)

        let dup = try #require(stack.members.first { $0.file == dupURL.path })
        #expect(dup.relation == .duplicate)
        #expect(dup.evidence == .audioEnvelopeAndFrames)
        #expect((dup.frameMeanDiff ?? 99) <= MediaVersionLocator.maximumFrameMeanDiff)

        let mismatch = try #require(stack.members.first { $0.file == mismatchURL.path })
        #expect(mismatch.relation == .duplicateCandidate)
        #expect(mismatch.evidence == .metadataOnly)
        #expect((mismatch.frameMeanDiff ?? 0) > MediaVersionLocator.maximumFrameMeanDiff)

        let trim = try #require(stack.members.first { $0.file == trimURL.path })
        #expect(trim.relation == .trim)
        #expect(trim.evidence == .audioEnvelopeAndFrames)
        let range = try #require(trim.range)
        #expect(abs(range.start - 1.0) <= 0.15)
        #expect(abs(range.end - 2.5) <= 0.15)
        #expect((trim.frameMeanDiff ?? 99) <= MediaVersionLocator.maximumFrameMeanDiff)

        // Verify .auto path (ShazamKit attempt + envelope fallback) also confirms cleanly and populates AnalysisCache.
        let autoConfirmed = try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: cache)
        #expect(try cache.stats(feature: "media.version-confirm").entries == 3)
        let autoTrim = try #require(autoConfirmed.first?.members.first { $0.file == trimURL.path })
        #expect(autoTrim.relation == .trim)
        let autoRange = try #require(autoTrim.range)
        #expect(abs(autoRange.start - 1.0) <= 0.2)

        // Second run reuses AnalysisCache deterministically.
        let cachedRun = try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: cache)
        #expect(cachedRun == autoConfirmed)

        // Re-confirming already-confirmed stacks (with `.duplicate`/`.trim` relations) hits the exact same cache keys.
        let entriesBeforeReconfirm = try cache.stats(feature: "media.version-confirm").entries
        let reconfirmed = try await MediaVersionLocator.confirm(autoConfirmed, strategy: .auto, cache: cache)
        #expect(reconfirmed == autoConfirmed)
        #expect(try cache.stats(feature: "media.version-confirm").entries == entriesBeforeReconfirm)

        // Read-only cachedConfirmations lookup returns the cached results with zero media decode.
        let cachedLookup = MediaVersionLocator.cachedConfirmations(for: candidates, strategy: .auto, cache: cache)
        #expect(cachedLookup == autoConfirmed)

        // Modifying a member file's bytes invalidates the cache entry and recomputes instead of returning stale confirmation.
        try FileManager.default.removeItem(at: dupURL)
        try await writeClip(
            to: dupURL,
            startFrame: 0,
            frameCount: 90,
            audioStartSecond: 0.0,
            audioDuration: 3.0,
            colorShift: 120
        )
        let afterModify = try await MediaVersionLocator.confirm(
            [MediaVersions.Stack(keeper: keeperURL.path, members: [MediaVersions.Member(file: dupURL.path, relation: .duplicateCandidate)])],
            strategy: .envelopeOnly,
            cache: cache
        )
        let modifiedDup = try #require(afterModify.first?.members.first)
        #expect(modifiedDup.relation == .duplicateCandidate)
        #expect(modifiedDup.evidence == .metadataOnly)
        #expect((modifiedDup.frameMeanDiff ?? 0) > MediaVersionLocator.maximumFrameMeanDiff)
    }

    @Test func multiTrackFourChannelPlusStereoConfirmsWithoutMixing() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let keeperURL = dir.appending(path: "multitrack-keeper.mov")
        let dupURL = dir.appending(path: "multitrack-dup.mov")
        let trimURL = dir.appending(path: "multitrack-trim.mov")

        try await writeMultiTrackClip(
            to: keeperURL,
            startFrame: 0,
            frameCount: 90,
            audioStartSecond: 0.0,
            audioDuration: 3.0
        )
        try await writeMultiTrackClip(
            to: dupURL,
            startFrame: 0,
            frameCount: 90,
            audioStartSecond: 0.0,
            audioDuration: 3.0
        )
        try await writeMultiTrackClip(
            to: trimURL,
            startFrame: 30,
            frameCount: 45,
            audioStartSecond: 1.0,
            audioDuration: 1.5
        )

        let candidates = [
            MediaVersions.Stack(
                keeper: keeperURL.path,
                members: [
                    MediaVersions.Member(file: dupURL.path, relation: .duplicateCandidate),
                    MediaVersions.Member(file: trimURL.path, relation: .trimCandidate),
                ]
            ),
        ]

        let confirmed = try await MediaVersionLocator.confirm(candidates, strategy: .envelopeOnly, cache: nil)
        let stack = try #require(confirmed.first)
        let dup = try #require(stack.members.first { $0.file == dupURL.path })
        #expect(dup.relation == .duplicate)
        #expect(dup.evidence == .audioEnvelopeAndFrames)

        let trim = try #require(stack.members.first { $0.file == trimURL.path })
        #expect(trim.relation == .trim)
        let range = try #require(trim.range)
        #expect(abs(range.start - 1.0) <= 0.15)
        #expect(abs(range.end - 2.5) <= 0.15)
    }

    @Test func silentTrimStaysUnlocatedWhileSilentIdenticalDuplicateConfirmsByFrames() async throws {
        let dir = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let keeperURL = dir.appending(path: "silent-keeper.mp4")
        let dupURL = dir.appending(path: "silent-dup.mp4")
        let trimURL = dir.appending(path: "silent-trim.mp4")

        try await writeTestVideo(to: keeperURL, frameCount: 60, colorForFrame: Self.colorForFrame(shift: 0))
        try await writeTestVideo(to: dupURL, frameCount: 60, colorForFrame: Self.colorForFrame(shift: 0))
        try await writeTestVideo(to: trimURL, frameCount: 30, colorForFrame: { idx in Self.colorForFrame(shift: 0)(idx + 15) })

        let candidates = [
            MediaVersions.Stack(
                keeper: keeperURL.path,
                members: [
                    MediaVersions.Member(file: dupURL.path, relation: .duplicateCandidate),
                    MediaVersions.Member(file: trimURL.path, relation: .trimCandidate),
                ]
            ),
        ]

        let confirmed = try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: nil)
        let stack = try #require(confirmed.first)

        let dup = try #require(stack.members.first { $0.file == dupURL.path })
        #expect(dup.relation == .duplicate)
        #expect(dup.evidence == .framesOnly)

        let trim = try #require(stack.members.first { $0.file == trimURL.path })
        #expect(trim.relation == .trimCandidate)
        #expect(trim.range == nil)
        #expect(trim.evidence == .metadataOnly)
    }

    // MARK: - Fixture Builders

    private func scratchDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyVersionLocator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private static func colorForFrame(shift: Int) -> @Sendable (Int) -> (UInt8, UInt8, UInt8) {
        { frame in
            let r = UInt8((frame * 2 + 20 + shift) % 256)
            let g = UInt8(((90 - frame) * 2 + 40 + shift) % 256)
            let b = UInt8((frame * 3 + 10 + shift) % 256)
            return (r, g, b)
        }
    }

    private func writeClip(
        to outputURL: URL,
        startFrame: Int,
        frameCount: Int,
        audioStartSecond: Double,
        audioDuration: Double,
        colorShift: Int
    ) async throws {
        let dir = outputURL.deletingLastPathComponent()
        let videoOnly = dir.appending(path: "vid-\(UUID().uuidString).mp4")
        let audioOnly = dir.appending(path: "aud-\(UUID().uuidString).wav")
        defer {
            try? FileManager.default.removeItem(at: videoOnly)
            try? FileManager.default.removeItem(at: audioOnly)
        }

        try await writeTestVideo(
            to: videoOnly,
            frameCount: frameCount,
            colorForFrame: { index in Self.colorForFrame(shift: colorShift)(index + startFrame) }
        )
        try writeModulatedAudio(to: audioOnly, startSecond: audioStartSecond, duration: audioDuration)

        let composition = AVMutableComposition()
        let durationTime = CMTime(seconds: Double(frameCount) / 30.0, preferredTimescale: 600)

        let vAsset = AVURLAsset(url: videoOnly)
        let vTrack = try #require(try await vAsset.loadTracks(withMediaType: .video).first)
        let compVideo = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: durationTime), of: vTrack, at: .zero)

        let aAsset = AVURLAsset(url: audioOnly)
        let aTrack = try #require(try await aAsset.loadTracks(withMediaType: .audio).first)
        let compAudio = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try compAudio.insertTimeRange(CMTimeRange(start: .zero, duration: durationTime), of: aTrack, at: .zero)

        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        if #available(macOS 15.0, *) {
            try await session.export(to: outputURL, as: .mov)
        } else {
            session.outputURL = outputURL
            session.outputFileType = .mov
            await session.export()
            if let error = session.error { throw error }
            try #require(session.status == .completed)
        }
    }

    private func writeModulatedAudio(to url: URL, startSecond: Double, duration: Double) throws {
        let sampleRate = 48_000.0
        let totalFrames = Int((duration * sampleRate).rounded())
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)))
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        let samples = try #require(buffer.floatChannelData?[0])

        for i in 0..<totalFrames {
            let t = startSecond + Double(i) / sampleRate
            // Asymmetric bursts at distinct times so RMS envelope correlation has one sharp unique peak.
            let pulse1 = exp(-pow((t - 0.45) / 0.09, 2))
            let pulse2 = 0.85 * exp(-pow((t - 1.25) / 0.06, 2))
            let pulse3 = 1.0 * exp(-pow((t - 1.80) / 0.11, 2))
            let pulse4 = 0.7 * exp(-pow((t - 2.35) / 0.07, 2))
            let pulse5 = 0.9 * exp(-pow((t - 2.75) / 0.08, 2))
            let envelope = 0.04 + 0.75 * (pulse1 + pulse2 + pulse3 + pulse4 + pulse5)
            let carrier = sin(2.0 * .pi * 330.0 * t) + 0.5 * sin(2.0 * .pi * 660.0 * t) + 0.3 * sin(2.0 * .pi * 990.0 * t)
            samples[i] = Float(min(0.95, max(-0.95, envelope * carrier * 0.4)))
        }

        let writer = try AVAudioFile(forWriting: url, settings: format.settings)
        try writer.write(from: buffer)
    }

    private func writeMultiTrackClip(
        to outputURL: URL,
        startFrame: Int,
        frameCount: Int,
        audioStartSecond: Double,
        audioDuration: Double
    ) async throws {
        let dir = outputURL.deletingLastPathComponent()
        let videoOnly = dir.appending(path: "vid-mt-\(UUID().uuidString).mp4")
        let stereoOnly = dir.appending(path: "aud-st-\(UUID().uuidString).wav")
        let quadOnly = dir.appending(path: "aud-4ch-\(UUID().uuidString).wav")
        defer {
            try? FileManager.default.removeItem(at: videoOnly)
            try? FileManager.default.removeItem(at: stereoOnly)
            try? FileManager.default.removeItem(at: quadOnly)
        }

        try await writeTestVideo(
            to: videoOnly,
            frameCount: frameCount,
            colorForFrame: { index in Self.colorForFrame(shift: 0)(index + startFrame) }
        )
        try writeStereoModulatedAudio(to: stereoOnly, startSecond: audioStartSecond, duration: audioDuration)
        try writeFourChannelNoiseAudio(to: quadOnly, duration: audioDuration)

        let composition = AVMutableComposition()
        let durationTime = CMTime(seconds: Double(frameCount) / 30.0, preferredTimescale: 600)

        let vAsset = AVURLAsset(url: videoOnly)
        let vTrack = try #require(try await vAsset.loadTracks(withMediaType: .video).first)
        let compVideo = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: durationTime), of: vTrack, at: .zero)

        // Add 4-channel track first, then stereo track, matching iPhone Spatial + Stereo ordering.
        let qAsset = AVURLAsset(url: quadOnly)
        let qTrack = try #require(try await qAsset.loadTracks(withMediaType: .audio).first)
        let compQuad = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try compQuad.insertTimeRange(CMTimeRange(start: .zero, duration: durationTime), of: qTrack, at: .zero)

        let sAsset = AVURLAsset(url: stereoOnly)
        let sTrack = try #require(try await sAsset.loadTracks(withMediaType: .audio).first)
        let compStereo = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        try compStereo.insertTimeRange(CMTimeRange(start: .zero, duration: durationTime), of: sTrack, at: .zero)

        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        if #available(macOS 15.0, *) {
            try await session.export(to: outputURL, as: .mov)
        } else {
            session.outputURL = outputURL
            session.outputFileType = .mov
            await session.export()
            if let error = session.error { throw error }
            try #require(session.status == .completed)
        }
    }

    private func writeStereoModulatedAudio(to url: URL, startSecond: Double, duration: Double) throws {
        let sampleRate = 48_000.0
        let totalFrames = Int((duration * sampleRate).rounded())
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)))
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        let left = try #require(buffer.floatChannelData?[0])
        let right = try #require(buffer.floatChannelData?[1])

        for i in 0..<totalFrames {
            let t = startSecond + Double(i) / sampleRate
            let pulse1 = exp(-pow((t - 0.45) / 0.09, 2))
            let pulse2 = 0.85 * exp(-pow((t - 1.25) / 0.06, 2))
            let pulse3 = 1.0 * exp(-pow((t - 1.80) / 0.11, 2))
            let pulse4 = 0.7 * exp(-pow((t - 2.35) / 0.07, 2))
            let pulse5 = 0.9 * exp(-pow((t - 2.75) / 0.08, 2))
            let envelope = 0.04 + 0.75 * (pulse1 + pulse2 + pulse3 + pulse4 + pulse5)
            let carrier = sin(2.0 * .pi * 330.0 * t) + 0.5 * sin(2.0 * .pi * 660.0 * t)
            let sample = Float(min(0.95, max(-0.95, envelope * carrier * 0.4)))
            left[i] = sample
            right[i] = sample
        }

        let writer = try AVAudioFile(forWriting: url, settings: format.settings)
        try writer.write(from: buffer)
    }

    private func writeFourChannelNoiseAudio(to url: URL, duration: Double) throws {
        let sampleRate = 48_000.0
        let totalFrames = Int((duration * sampleRate).rounded())
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_AudioUnit_4)!
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)))
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        guard let channels = buffer.floatChannelData else { return }
        for ch in 0..<4 {
            let ptr = channels[ch]
            for i in 0..<totalFrames {
                ptr[i] = 0.02 * sin(Float(i) * 0.05 * Float(ch + 1))
            }
        }
        let writer = try AVAudioFile(forWriting: url, settings: format.settings)
        try writer.write(from: buffer)
    }
}
