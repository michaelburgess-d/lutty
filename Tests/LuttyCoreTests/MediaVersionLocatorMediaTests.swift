import AVFoundation
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// `cli_tests` covers finding trims and duplicates that have sound.
@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct MediaVersionLocatorMediaTests {
    @Test func soundAloneNeverConfirmsADuplicateAndSilentClipsGoByPicture() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-versions") { dir in
            // The same sound over another picture, as when one camera's audio is laid under two angles.
            let keeper = try await makeAudioClip(in: dir, name: "keeper", seconds: 1) { frame, _ in
                let time = Double(frame) / 48_000
                return Float((0.05 + 0.6 * pow(sin(.pi * 2 * time), 2)) * sin(2 * .pi * 330 * time))
            }
            let otherAngle = dir.appending(path: "other-angle.mov")
            try await write(to: otherAngle, soundOf: keeper, color: (20, 20, 20))
            let withSound = try await MediaVersionLocator.confirm(
                [.init(keeper: keeper.path, members: [.init(file: otherAngle.path, relation: .duplicateCandidate)])],
                strategy: .envelopeOnly, cache: nil)
            let angle = try #require(withSound.first?.members.first)
            #expect(angle.relation == .duplicateCandidate)
            #expect(angle.evidence == .metadataOnly)
            #expect(try #require(angle.audioCorrelation) >= MediaVersionLocator.minimumAudioCorrelation)
            #expect(try #require(angle.frameMeanDiff) > MediaVersionLocator.maximumFrameMeanDiff)

            // Without sound a copy is confirmed by its frames, but nothing says where a trim came from.
            let silent = dir.appending(path: "silent.mp4")
            let copy = dir.appending(path: "copy.mp4")
            let trim = dir.appending(path: "trim.mp4")
            for (url, frames) in [(silent, 30), (copy, 30), (trim, 15)] { try await writeTestVideo(to: url, frameCount: frames) }
            let candidates = [MediaVersions.Stack(keeper: silent.path, members: [
                .init(file: copy.path, relation: .duplicateCandidate), .init(file: trim.path, relation: .trimCandidate),
            ])]
            let cache = AnalysisCache(directory: dir.appending(path: "cache"))
            let confirmed = try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: cache)
            let members = try #require(confirmed.first?.members)
            #expect(members.map(\.relation) == [.duplicate, .trimCandidate])
            #expect(members.map(\.evidence) == [.framesOnly, .metadataOnly])
            #expect(members.last?.range == nil)

            // Results are kept until a file changes, and confirming a confirmed stack finds the same ones.
            #expect(try cache.stats(feature: "media.version-confirm").entries == 2)
            #expect(MediaVersionLocator.cachedConfirmations(for: candidates, strategy: .auto, cache: cache) == confirmed)
            #expect(try await MediaVersionLocator.confirm(confirmed, strategy: .auto, cache: cache) == confirmed)
            #expect(try cache.stats(feature: "media.version-confirm").entries == 2)
            try FileManager.default.removeItem(at: copy)
            try await writeTestVideo(to: copy, frameCount: 30) { _ in (20, 20, 20) }
            let changed = try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: cache)
            #expect(changed.first?.members.first?.relation == .duplicateCandidate)
        }
    }

    /// A clip of one colour with the sound of `source`.
    private func write(to url: URL, soundOf source: URL, color: (UInt8, UInt8, UInt8)) async throws {
        let picture = url.deletingLastPathComponent().appending(path: "picture-\(UUID().uuidString).mp4")
        try await writeTestVideo(to: picture, frameCount: 30) { _ in color }
        let composition = AVMutableComposition()
        for (file, type) in [(picture, AVMediaType.video), (source, .audio)] {
            let asset = AVURLAsset(url: file)
            let input = try #require(try await asset.loadTracks(withMediaType: type).first)
            let track = try #require(composition.addMutableTrack(withMediaType: type,
                                                                preferredTrackID: kCMPersistentTrackID_Invalid))
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: input, at: .zero)
        }
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        session.outputURL = url
        session.outputFileType = .mov
        await session.export()
        try #require(session.status == .completed)
    }
}
