@preconcurrency import AVFoundation
import Foundation
import LuttyAudio
import LuttyCore

/// One Composite source's sound on its own edited clock, for the preview: the cuts, speeds and transitions that
/// `CompositionAudioMixer` exports, from the same track.
///
/// Composite exports ignore Normalise, so the preview does too. The composition's levels (gain, ducking and fades)
/// belong to the player that uses this.
package struct CompositeEditedSound: @unchecked Sendable {
    package let composition: AVComposition
    package let mix: AVAudioMix
    /// Keep this for as long as the mix plays.
    package let session: AudioEditing.PlaybackSession
    /// Where the last sound ends on the edited clock.
    package let end: CMTime

    /// Whether the picture's own player can't play these edits: it knows no transitions and no shot volumes.
    package static func isNeeded(for timeMap: TimelineTimeMap) -> Bool {
        !timeMap.transitions.isEmpty || ShotLevels(segments: timeMap.segments).isActive
    }

    /// Nil when the file has no sound, or its edits leave none.
    package static func load(url: URL, timeMap: TimelineTimeMap, audioEdits: AudioEdits,
                             waitsForRenderer: Bool = false) async throws -> CompositeEditedSound? {
        guard !audioEdits.silencesTrack, !timeMap.segments.isEmpty, timeMap.editedDuration > .zero else { return nil }
        let original = MediaFormats.isVideo(url)
            ? try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
            : AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let track: AVAssetTrack
        let selection = try await AudioTrackSelection.select(in: original)
        switch selection.decision {
        case .noAudio:
            return nil
        case let .ambiguous(candidates, _):
            throw AudioTrackSelection.SelectionError.ambiguous(url: url, candidates: candidates)
        case let .invalidPreferredTrack(requested, available):
            throw AudioTrackSelection.SelectionError.invalidPreferredTrack(url: url, trackID: requested, available: available)
        case .selected:
            guard let selected = selection.track else { return nil }
            track = selected
        }
        guard let sound = try await RetimedPlaybackCarrier.sound(of: track, in: original, timeMap: timeMap) else { return nil }
        try Task.checkCancellation()
        var edits = audioEdits
        edits.normalizeLoudness = false
        guard let playback = try await AudioEditing.playbackSession(
            for: sound.source, edits: edits, levels: ShotLevels(segments: timeMap.segments), analysis: nil, waitsForRenderer: waitsForRenderer) else { return nil }
        try Task.checkCancellation()
        return CompositeEditedSound(composition: sound.composition, mix: playback.mix, session: playback.session, end: sound.end)
    }
}
