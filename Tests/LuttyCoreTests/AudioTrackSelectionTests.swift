import AudioToolbox
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioTrackSelectionTests {
    private static let apacFormatID: UInt32 = 0x61706163

    private static func makeTrack(
        id: CMPersistentTrackID,
        isEnabled: Bool = true,
        channels: Int = 2,
        formatID: UInt32 = kAudioFormatMPEG4AAC,
        isSpatial: Bool = false,
        languageCode: String? = nil
    ) -> AudioTrackSelection.TrackInfo {
        AudioTrackSelection.TrackInfo(
            trackID: id,
            isEnabled: isEnabled,
            channelCount: channels,
            formatID: formatID,
            isSpatial: isSpatial,
            languageCode: languageCode
        )
    }

    @Test func theOrdinaryTrackIsUsedUnlessAnotherIsAskedFor() {
        func spatial(_ id: CMPersistentTrackID, enabled: Bool = true, channels: Int = 4) -> AudioTrackSelection.TrackInfo {
            Self.makeTrack(id: id, isEnabled: enabled, channels: channels, formatID: Self.apacFormatID, isSpatial: true)
        }
        let apac = spatial(1)
        let binaural = spatial(5, channels: 2)
        let lone = spatial(4, enabled: false)
        let stereo = Self.makeTrack(id: 2)
        let disabled = Self.makeTrack(id: 2, isEnabled: false)
        let second = Self.makeTrack(id: 3)
        let mono = Self.makeTrack(id: 10, channels: 1)
        let surround = Self.makeTrack(id: 20, channels: 6, formatID: kAudioFormatLinearPCM)
        let choices: [(tracks: [AudioTrackSelection.TrackInfo], preferred: CMPersistentTrackID?, result: AudioTrackSelection.Decision)] = [
            // An iPhone's spatial track comes first. Neither order nor the enabled flag decides.
            ([apac, stereo], nil, .selected(stereo)), ([apac, disabled], nil, .selected(disabled)),
            ([stereo, apac], nil, .selected(stereo)), ([binaural, disabled], nil, .selected(disabled)),
            // A track on its own is used whatever it is.
            ([stereo], nil, .selected(stereo)), ([lone], nil, .selected(lone)), ([], nil, .noAudio),
            // Several as good as each other have to be chosen between.
            ([stereo, second, apac], nil, .ambiguous(candidates: [stereo, second], allTracks: [stereo, second, apac])),
            ([mono, stereo], nil, .ambiguous(candidates: [mono, stereo], allTracks: [mono, stereo])),
            ([surround, apac], nil, .ambiguous(candidates: [surround, apac], allTracks: [surround, apac])),
            // Asking for a track gets that one or nothing.
            ([apac, stereo, second], 1, .selected(apac)), ([apac, stereo, second], 3, .selected(second)),
            ([apac, stereo], 99, .invalidPreferredTrack(requested: 99, available: [apac, stereo])),
            ([], 3, .invalidPreferredTrack(requested: 3, available: [])),
        ]
        for choice in choices {
            #expect(AudioTrackSelection.select(from: choice.tracks, preferredTrackID: choice.preferred) == choice.result)
        }
    }
}
