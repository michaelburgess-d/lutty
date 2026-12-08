@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

public extension Unify {
    /// Fail early when a soundtrack cannot be mixed: unreadable, no audio track, or no decodable audio.
    /// Planning calls this whether or not Beat Sync is on, so a plan never succeeds for a soundtrack
    /// that the render would then reject. Silent audio is accepted and simply mixes as silence.
    /// This is an initial check: it decodes the first block of the stream the mixer reads, not the whole file.
    static func validateSoundtrack(_ url: URL) async throws {
        try await validateSoundtrack(url, on: MediaReaderQueue("unify.soundtrack"))
    }

    /// Opens the soundtrack stream over one loop and returns its first-block reader. Tests substitute readers
    /// that start and then end or fail at once.
    internal typealias SoundtrackFirstBlock = @Sendable (_ asset: AVAsset, _ tracks: [AVAssetTrack], _ loop: CMTimeRange)
        throws -> () throws -> [Float]?

    internal static func validateSoundtrack(_ url: URL, on queue: isolated MediaReaderQueue,
                                            open: SoundtrackFirstBlock = { asset, tracks, loop in
                                                let reader = try UnifyPCMStream(asset: asset, tracks: tracks,
                                                                                rate: UnifyAudioMixer.rate,
                                                                                channels: 2, timeRange: loop)
                                                return { try reader.next()?.samples }
                                            }) async throws {
        try Task.checkCancellation()
        let name = url.lastPathComponent
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else {
            throw LuttyError.message("Could not read the soundtrack \(name).")
        }
        let tracks: [AVAssetTrack]
        let asset: AVURLAsset
        let duration: CMTime
        do {
            asset = try await MediaFormats.prepareVideoAsset(url)
            tracks = try await asset.loadTracks(withMediaType: .audio)
            duration = try await asset.load(.duration)
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not read the soundtrack \(name).")
        }
        guard !tracks.isEmpty else { throw LuttyError.message("The soundtrack \(name) has no audio.") }
        guard duration.isNumeric, duration > .zero else { throw LuttyError.message("Could not read the soundtrack \(name).") }
        let first: [Float]?
        do {
            // The same loop and stream the mixer uses, so validation and rendering agree on what is decodable.
            let loop = try await UnifySoundtrackLoop(tracks: tracks, container: duration)
            let read = try open(asset, tracks, loop.range)
            first = try read()
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not decode the audio in the soundtrack \(name).")
        }
        try Task.checkCancellation()
        // A reader that starts and then ends at once has nothing to mix.
        guard let first, !first.isEmpty else {
            throw LuttyError.message("The soundtrack \(name) contains no decoded audio.")
        }
    }
}
