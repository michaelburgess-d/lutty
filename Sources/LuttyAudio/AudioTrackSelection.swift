import AudioToolbox
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation

/// Deterministic primary audio track selection for Match Audio profiling and multi-track clips.
///
/// Chooses by channel layout and format rather than track order or `isEnabled`, so dual-track
/// camera clips (for example iPhone clips carrying a 4-channel APAC spatial track alongside a
/// 2-channel stereo AAC track, in either order) select the non-spatial stereo track without
/// summing tracks or silently guessing among ambiguous mono/stereo alternatives.
public enum AudioTrackSelection {
    /// Immutable metadata describing one audio track in an `AVAsset`.
    public struct TrackInfo: Codable, Equatable, Hashable, Sendable {
        public let trackID: CMPersistentTrackID
        public let isEnabled: Bool
        public let channelCount: Int
        public let formatID: UInt32
        public let formatFourCC: String
        public let isSpatial: Bool
        public let languageCode: String?

        /// True when the track is a non-spatial mono or stereo track eligible as an automatic primary candidate.
        public var isNonSpatialMonoOrStereo: Bool {
            (channelCount == 1 || channelCount == 2) && !isSpatial
        }

        public init(
            trackID: CMPersistentTrackID,
            isEnabled: Bool = true,
            channelCount: Int,
            formatID: UInt32,
            formatFourCC: String? = nil,
            isSpatial: Bool = false,
            languageCode: String? = nil
        ) {
            self.trackID = trackID
            self.isEnabled = isEnabled
            self.channelCount = channelCount
            self.formatID = formatID
            self.formatFourCC = formatFourCC ?? AudioTrackSelection.fourCCString(formatID)
            self.isSpatial = isSpatial
            self.languageCode = languageCode
        }
    }

    /// Outcome of evaluating candidate audio tracks.
    public enum Decision: Equatable, Sendable {
        case noAudio
        case selected(TrackInfo)
        case ambiguous(candidates: [TrackInfo], allTracks: [TrackInfo])
        case invalidPreferredTrack(requested: CMPersistentTrackID, available: [TrackInfo])
    }

    /// User-facing selection errors thrown when automatic or preferred track selection cannot resolve one track.
    public enum SelectionError: LocalizedError, Equatable, Sendable {
        case ambiguous(url: URL, candidates: [TrackInfo])
        case invalidPreferredTrack(url: URL, trackID: CMPersistentTrackID, available: [TrackInfo])

        public var errorDescription: String? {
            switch self {
            case .ambiguous(let url, let candidates):
                let summary = candidates.map(Self.describeTrack).joined(separator: ", ")
                return "Multiple candidate audio tracks in \(url.lastPathComponent): \(summary). Specify a preferred track ID."
            case .invalidPreferredTrack(let url, let trackID, let available):
                if available.isEmpty {
                    return "Requested audio track \(trackID) was not found in \(url.lastPathComponent) (no audio tracks available)."
                }
                let summary = available.map(Self.describeTrack).joined(separator: ", ")
                return "Requested audio track \(trackID) was not found in \(url.lastPathComponent). Available tracks: \(summary)."
            }
        }

        private static func describeTrack(_ info: TrackInfo) -> String {
            let state = info.isEnabled ? "enabled" : "disabled"
            return "track \(info.trackID) (\(info.channelCount)ch, \(info.formatFourCC), \(state))"
        }
    }

    /// Apple Positional Audio Codec ('apac'), defined as raw FourCC for macOS 14 compatibility.
    private static let formatIDAPAC: UInt32 = 0x61706163
    /// Dolby AC-4 ('ac-4').
    private static let formatIDAC4: UInt32 = 0x61632d34
    /// Dolby TrueHD / MLP ('mlpa').
    private static let formatIDMLPA: UInt32 = 0x6d6c7061

    /// Pure deterministic track selection rule.
    public static func select(
        from tracks: [TrackInfo],
        preferredTrackID: CMPersistentTrackID? = nil
    ) -> Decision {
        if tracks.isEmpty {
            if let preferred = preferredTrackID {
                return .invalidPreferredTrack(requested: preferred, available: [])
            }
            return .noAudio
        }

        if let preferred = preferredTrackID {
            if let match = tracks.first(where: { $0.trackID == preferred }) {
                return .selected(match)
            }
            return .invalidPreferredTrack(requested: preferred, available: tracks)
        }

        if tracks.count == 1 {
            return .selected(tracks[0])
        }

        let candidates = tracks.filter(\.isNonSpatialMonoOrStereo)
        if candidates.count == 1 {
            return .selected(candidates[0])
        }
        if candidates.count > 1 {
            return .ambiguous(candidates: candidates, allTracks: tracks)
        }
        return .ambiguous(candidates: tracks, allTracks: tracks)
    }

    /// Inspects every `.audio` track in `asset` and returns paired `(AVAssetTrack, TrackInfo)` entries in asset order.
    public static func inspect(asset: AVAsset) async throws -> [(track: AVAssetTrack, info: TrackInfo)] {
        try Task.checkCancellation()
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var results: [(track: AVAssetTrack, info: TrackInfo)] = []
        results.reserveCapacity(tracks.count)

        for track in tracks {
            try Task.checkCancellation()
            let (isEnabled, formatDescriptions, languageCode) = try await track.load(
                .isEnabled, .formatDescriptions, .languageCode
            )
            let description = formatDescriptions.first
            let asbd = description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            let richest = description.flatMap { CMAudioFormatDescriptionGetRichestDecodableFormat($0)?.pointee.mASBD }

            let formatID: UInt32 = asbd?.mFormatID ?? richest?.mFormatID ?? 0
            let rawChannels = asbd?.mChannelsPerFrame ?? 0
            let channelCount = Int(rawChannels > 0 ? rawChannels : (richest?.mChannelsPerFrame ?? 0))

            var layoutData: Data?
            if let description {
                var layoutSize = 0
                if let layoutPtr = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize),
                   layoutSize > 0 {
                    layoutData = Data(bytes: layoutPtr, count: layoutSize)
                }
            }

            let spatial = isSpatialFormat(formatID: formatID, layoutData: layoutData, channelCount: channelCount)
            let info = TrackInfo(
                trackID: track.trackID,
                isEnabled: isEnabled,
                channelCount: channelCount,
                formatID: formatID,
                formatFourCC: fourCCString(formatID),
                isSpatial: spatial,
                languageCode: languageCode
            )
            results.append((track: track, info: info))
        }

        return results
    }

    /// Inspects `asset` and applies `select(from:preferredTrackID:)`, returning the matched `AVAssetTrack` when `.selected`.
    public static func select(
        in asset: AVAsset,
        preferredTrackID: CMPersistentTrackID? = nil
    ) async throws -> (decision: Decision, track: AVAssetTrack?, allTracks: [TrackInfo]) {
        let inspected = try await inspect(asset: asset)
        let allTracks = inspected.map(\.info)
        let decision = select(from: allTracks, preferredTrackID: preferredTrackID)
        let selectedTrack: AVAssetTrack?
        switch decision {
        case .selected(let info):
            selectedTrack = inspected.first(where: { $0.info.trackID == info.trackID })?.track
        case .noAudio, .ambiguous, .invalidPreferredTrack:
            selectedTrack = nil
        }
        return (decision: decision, track: selectedTrack, allTracks: allTracks)
    }

    /// Formats a Core Audio `AudioFormatID` as a printable 4-character FourCC string, or hex fallback if non-printable.
    public static func fourCCString(_ formatID: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((formatID >> 24) & 0xFF),
            UInt8((formatID >> 16) & 0xFF),
            UInt8((formatID >> 8) & 0xFF),
            UInt8(formatID & 0xFF),
        ]
        if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
           let text = String(bytes: bytes, encoding: .ascii) {
            return text
        }
        return String(format: "0x%08x", formatID)
    }

    /// Returns true when the format ID, channel layout tag, or expanded channel labels identify spatial/immersive audio.
    package static func isSpatialFormat(
        formatID: UInt32,
        layoutData: Data?,
        channelCount: Int
    ) -> Bool {
        switch formatID {
        case formatIDAPAC, kAudioFormatEnhancedAC3, kAudioFormatAC3, formatIDAC4, formatIDMLPA:
            return true
        default:
            break
        }

        guard let layoutData, layoutData.count >= MemoryLayout<AudioChannelLayoutTag>.size else {
            return false
        }

        let tag = layoutData.withUnsafeBytes { $0.loadUnaligned(as: AudioChannelLayoutTag.self) }
        let tagHigh = tag & 0xFFFF_0000
        if tagHigh == kAudioChannelLayoutTag_HOA_ACN_SN3D
            || tagHigh == kAudioChannelLayoutTag_HOA_ACN_N3D
            || tag == kAudioChannelLayoutTag_Ambisonic_B_Format
            || tag == kAudioChannelLayoutTag_Binaural
            || tag == kAudioChannelLayoutTag_Atmos_5_1_2
            || tag == kAudioChannelLayoutTag_Atmos_5_1_4
            || tag == kAudioChannelLayoutTag_Atmos_7_1_2
            || tag == kAudioChannelLayoutTag_Atmos_7_1_4
            || tag == kAudioChannelLayoutTag_Atmos_9_1_6 {
            return true
        }

        guard channelCount > 0,
              let labels = AudioChannelLayoutLabels.labels(in: layoutData, channelCount: channelCount) else {
            return false
        }
        return labels.contains(where: isSpatialLabel)
    }

    private static func isSpatialLabel(_ label: AudioChannelLabel) -> Bool {
        let high = label & 0xFFFF_0000
        if label == kAudioChannelLabel_HOA_ACN
            || high == kAudioChannelLabel_HOA_SN3D
            || high == kAudioChannelLabel_HOA_N3D
            || high == kAudioChannelLabel_Object {
            return true
        }
        if label >= kAudioChannelLabel_Ambisonic_W && label <= kAudioChannelLabel_Ambisonic_Z {
            return true
        }
        switch label {
        case kAudioChannelLabel_TopCenterSurround,
             kAudioChannelLabel_VerticalHeightLeft,
             kAudioChannelLabel_VerticalHeightCenter,
             kAudioChannelLabel_VerticalHeightRight,
             kAudioChannelLabel_TopBackLeft,
             kAudioChannelLabel_TopBackCenter,
             kAudioChannelLabel_TopBackRight,
             kAudioChannelLabel_LeftTopMiddle,
             kAudioChannelLabel_RightTopMiddle,
             kAudioChannelLabel_LeftTopRear,
             kAudioChannelLabel_CenterTopRear,
             kAudioChannelLabel_RightTopRear,
             kAudioChannelLabel_LeftTopSurround,
             kAudioChannelLabel_RightTopSurround,
             kAudioChannelLabel_Haptic:
            return true
        default:
            return false
        }
    }
}
