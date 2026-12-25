@preconcurrency import AVFoundation
import Foundation
import LuttyAudio
import LuttyMLRuntime
import os

/// The Normalise Loudness gain of one voice in a stereo mix.
///
/// The voice is measured as the mix plays it: edited, at the mix's rate, and in stereo, because a mono voice sounds
/// about 3 LU louder on two channels. A preview and its export both ask here, so they use the same gain.
package enum AudioVoiceGain {
    package static let sampleRate = 48_000.0
    private static let limit = 32

    /// Everything the measured sound depends on. The manual gain isn't here, because it is a trim on top.
    private struct Key: Equatable {
        let file: SourceFingerprint
        let track: CMPersistentTrackID
        let timeMap: TimelineTimeMap?
        let edits: AudioEdits
    }

    private static let measured = OSAllocatedUnfairLock(initialState: [(key: Key, gain: Double)]())

    /// 1 when the edits don't normalise. A nil `timeMap` plays the whole file.
    package static func gain(of track: AVAssetTrack, in asset: AVAsset, url: URL, timeMap: TimelineTimeMap?,
                             edits: AudioEdits) async throws -> Double {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return 1 }
        let key = SourceFingerprint(url).map {
            Key(file: $0, track: track.trackID, timeMap: timeMap, edits: edits.loudnessSource)
        }
        if let key, let known = measured.withLock({ $0.first { $0.key == key }?.gain }) { return known }

        let (descriptions, trackRange) = try await track.load(.formatDescriptions, .timeRange)
        guard let description = descriptions.first, let source = AudioDeliveryFormat.preview(of: description) else {
            throw LuttyError.message("The audio format can't be measured.")
        }
        let map: TimelineTimeMap = if let timeMap { timeMap } else {
            TimelineEdits().timeMap(sourceDuration: try await asset.load(.duration))
        }
        let input = try RetimedAudioExportInput(asset: asset, track: track, segments: map.segments, trackRange: trackRange,
                                                sampleRate: sampleRate, transitions: map.transitions)
        let delivery = AudioDeliveryFormat(sampleRate: sampleRate, sourceChannels: source.sourceChannels, outputChannels: 2,
                                           ceilingDB: AudioTruePeak.defaultCeilingDB, sourceLayout: source.sourceLayout, aac: nil)
        let gain = try await AudioEditing.gain(for: input, edits: edits, delivery: delivery)
        if let key {
            measured.withLock {
                $0.append((key, gain))
                if $0.count > limit { $0.removeFirst() }
            }
        }
        return gain
    }
}
