@preconcurrency import AVFoundation
import Foundation

public extension Unify {
    /// Fail early when a soundtrack cannot be mixed: unreadable, no audio track, or no decodable audio.
    /// Planning calls this whether or not Beat Sync is on, so a plan never succeeds for a soundtrack
    /// that the render would then reject. Silent audio is accepted and simply mixes as silence.
    static func validateSoundtrack(_ url: URL) async throws {
        try await validateSoundtrack(url, on: MediaReaderQueue("unify.soundtrack"))
    }

    private static func validateSoundtrack(_ url: URL, on queue: isolated MediaReaderQueue) async throws {
        try Task.checkCancellation()
        let name = url.lastPathComponent
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else {
            throw LuttyError.message("Could not read the soundtrack \(name).")
        }
        let tracks: [AVAssetTrack]
        let asset: AVURLAsset
        let duration: Double
        do {
            asset = try await AVURLAsset(url: MediaFormats.prepareVideo(url))
            tracks = try await asset.loadTracks(withMediaType: .audio)
            duration = try await asset.load(.duration).seconds
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not read the soundtrack \(name).")
        }
        guard !tracks.isEmpty else { throw LuttyError.message("The soundtrack \(name) has no audio.") }
        guard duration.isFinite, duration > 0 else { throw LuttyError.message("Could not read the soundtrack \(name).") }
        do {
            _ = try UnifyPCMReader(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2)
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not decode the audio in the soundtrack \(name).")
        }
        try Task.checkCancellation()
    }
}
