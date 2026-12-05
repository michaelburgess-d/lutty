import AudioToolbox
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioTrackSelectionTests {
    private static let apacFormatID: UInt32 = 0x61706163
    private static let ac4FormatID: UInt32 = 0x61632d34
    private static let mlpaFormatID: UInt32 = 0x6d6c7061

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

    private static func layoutData(tag: AudioChannelLayoutTag) -> Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = tag
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    private static func layoutData(labels: [AudioChannelLabel]) -> Data {
        let byteCount = AudioChannelLayoutLabels.byteCount(descriptions: labels.count)
        let buffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: byteCount,
            alignment: MemoryLayout<AudioChannelLayout>.alignment
        )
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0)

        let tagOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelLayoutTag)!
        let countOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mNumberChannelDescriptions)!
        let descriptionsOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
        let stride = MemoryLayout<AudioChannelDescription>.stride
        let labelOffset = MemoryLayout<AudioChannelDescription>.offset(of: \.mChannelLabel)!

        buffer.storeBytes(of: kAudioChannelLayoutTag_UseChannelDescriptions, toByteOffset: tagOffset, as: AudioChannelLayoutTag.self)
        buffer.storeBytes(of: UInt32(labels.count), toByteOffset: countOffset, as: UInt32.self)
        for (index, label) in labels.enumerated() {
            buffer.storeBytes(of: label, toByteOffset: descriptionsOffset + index * stride + labelOffset, as: AudioChannelLabel.self)
        }
        return Data(bytes: buffer.baseAddress!, count: byteCount)
    }

    @Test func emptyTracksReturnsNoAudioOrInvalidPreferredTrack() {
        #expect(AudioTrackSelection.select(from: []) == .noAudio)
        #expect(
            AudioTrackSelection.select(from: [], preferredTrackID: 3)
                == .invalidPreferredTrack(requested: 3, available: [])
        )
    }

    @Test func singleTrackAlwaysSelectedIncludingSpatialAndMultichannel() {
        let stereo = Self.makeTrack(id: 2, channels: 2)
        #expect(AudioTrackSelection.select(from: [stereo]) == .selected(stereo))

        let spatialAPAC = Self.makeTrack(
            id: 4,
            isEnabled: false,
            channels: 4,
            formatID: Self.apacFormatID,
            isSpatial: true
        )
        #expect(!spatialAPAC.isNonSpatialMonoOrStereo)
        #expect(AudioTrackSelection.select(from: [spatialAPAC]) == .selected(spatialAPAC))
    }

    @Test func spatialBeforeStereoSelectsStereoRegardlessOfOrderOrEnabledFlag() {
        let spatialAPAC = Self.makeTrack(
            id: 1,
            isEnabled: true,
            channels: 4,
            formatID: Self.apacFormatID,
            isSpatial: true
        )
        let enabledStereo = Self.makeTrack(id: 2, isEnabled: true, channels: 2, formatID: kAudioFormatMPEG4AAC)
        let disabledStereo = Self.makeTrack(id: 2, isEnabled: false, channels: 2, formatID: kAudioFormatMPEG4AAC)

        // Spatial first + enabled stereo second -> stereo selected.
        #expect(AudioTrackSelection.select(from: [spatialAPAC, enabledStereo]) == .selected(enabledStereo))
        // Spatial first + disabled stereo second -> stereo still selected.
        #expect(AudioTrackSelection.select(from: [spatialAPAC, disabledStereo]) == .selected(disabledStereo))
        // Enabled stereo first + spatial second -> stereo selected.
        #expect(AudioTrackSelection.select(from: [enabledStereo, spatialAPAC]) == .selected(enabledStereo))

        // 2-channel spatial (e.g., binaural/spatial APAC) + regular 2-channel stereo -> regular stereo selected.
        let spatialTwoCh = Self.makeTrack(id: 5, isEnabled: true, channels: 2, formatID: Self.apacFormatID, isSpatial: true)
        #expect(!spatialTwoCh.isNonSpatialMonoOrStereo)
        #expect(AudioTrackSelection.select(from: [spatialTwoCh, disabledStereo]) == .selected(disabledStereo))
    }

    @Test func multipleNonSpatialCandidatesOrNoNonSpatialCandidatesAreAmbiguous() {
        let stereo1 = Self.makeTrack(id: 1, channels: 2)
        let stereo2 = Self.makeTrack(id: 2, channels: 2)
        let spatial = Self.makeTrack(id: 3, channels: 4, formatID: Self.apacFormatID, isSpatial: true)
        #expect(
            AudioTrackSelection.select(from: [stereo1, stereo2, spatial])
                == .ambiguous(candidates: [stereo1, stereo2], allTracks: [stereo1, stereo2, spatial])
        )

        let mono = Self.makeTrack(id: 10, channels: 1)
        #expect(
            AudioTrackSelection.select(from: [mono, stereo2])
                == .ambiguous(candidates: [mono, stereo2], allTracks: [mono, stereo2])
        )

        // Multiple spatial / surround tracks with no non-spatial mono/stereo -> ambiguous over all tracks.
        let surround = Self.makeTrack(id: 20, channels: 6, formatID: kAudioFormatLinearPCM, isSpatial: false)
        let spatial2 = Self.makeTrack(id: 21, channels: 4, formatID: Self.apacFormatID, isSpatial: true)
        #expect(
            AudioTrackSelection.select(from: [surround, spatial2])
                == .ambiguous(candidates: [surround, spatial2], allTracks: [surround, spatial2])
        )
    }

    @Test func explicitPreferredTrackSelectsAnyValidTrackAndRejectsInvalidID() {
        let spatial = Self.makeTrack(id: 1, channels: 4, formatID: Self.apacFormatID, isSpatial: true)
        let stereo1 = Self.makeTrack(id: 2, channels: 2)
        let stereo2 = Self.makeTrack(id: 3, channels: 2)
        let all = [spatial, stereo1, stereo2]

        #expect(AudioTrackSelection.select(from: all, preferredTrackID: 1) == .selected(spatial))
        #expect(AudioTrackSelection.select(from: all, preferredTrackID: 3) == .selected(stereo2))
        #expect(
            AudioTrackSelection.select(from: all, preferredTrackID: 99)
                == .invalidPreferredTrack(requested: 99, available: all)
        )
    }

    @Test func spatialFormatAndChannelLayoutDetection() {
        // Spatial codec FourCCs.
        #expect(AudioTrackSelection.isSpatialFormat(formatID: Self.apacFormatID, layoutData: nil, channelCount: 4))
        #expect(AudioTrackSelection.isSpatialFormat(formatID: Self.apacFormatID, layoutData: nil, channelCount: 2))
        #expect(AudioTrackSelection.isSpatialFormat(formatID: kAudioFormatEnhancedAC3, layoutData: nil, channelCount: 6))
        #expect(AudioTrackSelection.isSpatialFormat(formatID: kAudioFormatAC3, layoutData: nil, channelCount: 6))
        #expect(AudioTrackSelection.isSpatialFormat(formatID: Self.ac4FormatID, layoutData: nil, channelCount: 2))
        #expect(AudioTrackSelection.isSpatialFormat(formatID: Self.mlpaFormatID, layoutData: nil, channelCount: 8))

        // Standard non-spatial codecs and layouts.
        #expect(!AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatMPEG4AAC,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_Stereo),
            channelCount: 2
        ))
        #expect(!AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_Mono),
            channelCount: 1
        ))
        #expect(!AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_DiscreteInOrder | 2),
            channelCount: 2
        ))
        #expect(!AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_MPEG_5_1_A),
            channelCount: 6
        ))

        // Spatial channel layout tags (HOA SN3D/N3D, Ambisonic B-format, Binaural, Atmos).
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_HOA_ACN_SN3D | 4),
            channelCount: 4
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_HOA_ACN_N3D | 4),
            channelCount: 4
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_Ambisonic_B_Format),
            channelCount: 4
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatMPEG4AAC,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_Binaural),
            channelCount: 2
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(tag: kAudioChannelLayoutTag_Atmos_5_1_2),
            channelCount: 8
        ))

        // Explicit channel description labels (Ambisonic, HOA, height/top, object, haptic).
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(labels: [
                kAudioChannelLabel_Ambisonic_W,
                kAudioChannelLabel_Ambisonic_X,
                kAudioChannelLabel_Ambisonic_Y,
                kAudioChannelLabel_Ambisonic_Z,
            ]),
            channelCount: 4
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(labels: [
                kAudioChannelLabel_HOA_SN3D | 0,
                kAudioChannelLabel_HOA_SN3D | 1,
            ]),
            channelCount: 2
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(labels: [
                kAudioChannelLabel_VerticalHeightLeft,
                kAudioChannelLabel_VerticalHeightRight,
            ]),
            channelCount: 2
        ))
        #expect(AudioTrackSelection.isSpatialFormat(
            formatID: kAudioFormatLinearPCM,
            layoutData: Self.layoutData(labels: [
                kAudioChannelLabel_Object | 0,
                kAudioChannelLabel_Object | 1,
            ]),
            channelCount: 2
        ))

        // FourCC formatting.
        #expect(AudioTrackSelection.fourCCString(Self.apacFormatID) == "apac")
        #expect(AudioTrackSelection.fourCCString(kAudioFormatMPEG4AAC) == "aac ")
        #expect(AudioTrackSelection.fourCCString(0) == "0x00000000")
    }

    @Test func selectionErrorDescriptionsNameClipAndTrackDetails() throws {
        let clipURL = URL(fileURLWithPath: "/tmp/folder/interview.mov")
        let t1 = Self.makeTrack(id: 2, isEnabled: true, channels: 2, formatID: kAudioFormatMPEG4AAC)
        let t2 = Self.makeTrack(id: 5, isEnabled: false, channels: 1, formatID: kAudioFormatLinearPCM)

        let ambiguous = AudioTrackSelection.SelectionError.ambiguous(url: clipURL, candidates: [t1, t2])
        let ambDesc = try #require(ambiguous.errorDescription)
        #expect(ambDesc.contains("interview.mov"))
        #expect(ambDesc.contains("track 2"))
        #expect(ambDesc.contains("2ch"))
        #expect(ambDesc.contains("aac "))
        #expect(ambDesc.contains("enabled"))
        #expect(ambDesc.contains("track 5"))
        #expect(ambDesc.contains("1ch"))
        #expect(ambDesc.contains("lpcm"))
        #expect(ambDesc.contains("disabled"))

        let invalid = AudioTrackSelection.SelectionError.invalidPreferredTrack(url: clipURL, trackID: 7, available: [t1])
        let invDesc = try #require(invalid.errorDescription)
        #expect(invDesc.contains("interview.mov"))
        #expect(invDesc.contains("7"))
        #expect(invDesc.contains("track 2"))
        #expect(invDesc.contains("aac "))
    }
}
