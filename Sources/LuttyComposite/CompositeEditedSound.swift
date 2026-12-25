@preconcurrency import AVFoundation
import Foundation
import LuttyAudio
import LuttyCore

/// One Composite source's sound on its own edited clock, for the preview: the cuts, speeds, transitions and audio
/// adjustments that `CompositionAudioMixer` exports, from the same track and with the same Normalise Loudness gain.
///
/// The composition's levels (gain, ducking and fades) belong to the player that uses this.
package struct CompositeEditedSound: @unchecked Sendable {
    package let composition: AVComposition
    package let mix: AVAudioMix
    /// Keep this for as long as the mix plays.
    package let session: AudioEditing.PlaybackSession
    /// Where the last sound ends on the edited clock.
    package let end: CMTime

    /// Whether the picture's own player can't play this sound. That player reads the original file, so it is right
    /// only for one plain shot with no adjustments, at the file's own level or below.
    package static func isNeeded(timeMap: TimelineTimeMap?, audioEdits: AudioEdits, baseGain: Double = 1) -> Bool {
        guard audioEdits.isNeutral, baseGain <= 1 else { return true }
        guard let timeMap else { return false }
        guard timeMap.transitions.isEmpty, timeMap.segments.count <= 1 else { return true }
        return timeMap.segments.contains {
            $0.kind != .clip || $0.audioMode == .mute || $0.ramp != nil || ($0.rationalRate?.value ?? 1) != 1 || $0.gainDB != 0
        }
    }

    /// The adjustments to play. A player can't go above the file's own level, so a level over 100% is added to the gain,
    /// which can then be above what a person can set.
    package static func previewEdits(_ edits: AudioEdits, baseGain: Double) -> AudioEdits {
        guard baseGain > 1 else { return edits }
        var raised = edits
        raised.gainDB += 20 * log10(baseGain)
        return raised
    }

    /// Changes only the gain, in place. False when it has to be loaded again.
    package func updateGain(edits: AudioEdits, timeMap: TimelineTimeMap?) -> Bool {
        session.update(edits: edits, levels: ShotLevels(segments: timeMap?.segments ?? []))
    }

    /// Nil when the file has no sound, or its edits leave none. A nil `timeMap` plays the whole file.
    package static func load(url: URL, timeMap planned: TimelineTimeMap?, audioEdits: AudioEdits,
                             waitsForRenderer: Bool = false) async throws -> CompositeEditedSound? {
        guard !audioEdits.silencesTrack else { return nil }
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
        let timeMap: TimelineTimeMap = if let planned { planned } else {
            TimelineEdits().timeMap(sourceDuration: try await original.load(.duration))
        }
        guard !timeMap.segments.isEmpty, timeMap.editedDuration > .zero else { return nil }
        guard let sound = try await RetimedPlaybackCarrier.sound(of: track, in: original, timeMap: timeMap) else { return nil }
        try Task.checkCancellation()
        let gain = try await AudioVoiceGain.gain(of: track, in: original, url: url, timeMap: planned, edits: audioEdits)
        guard let playback = try await AudioEditing.playbackSession(
            for: sound.source, edits: audioEdits, levels: ShotLevels(segments: timeMap.segments), analysis: nil,
            measuredGain: gain, waitsForRenderer: waitsForRenderer) else { return nil }
        try Task.checkCancellation()
        return CompositeEditedSound(composition: sound.composition, mix: playback.mix, session: playback.session, end: sound.end)
    }
}
