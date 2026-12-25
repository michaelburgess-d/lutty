import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import LuttyFoundation
import ImageIO
import ObjectiveC
import os
import UniformTypeIdentifiers
import VideoToolbox

public enum MediaFormats {
    public enum StillFormat: String, CaseIterable, Codable, Sendable {
        case jpeg, heif, png, tiff

        public init?(name: String) {
            switch name.lowercased() {
            case "jpg", "jpeg": self = .jpeg
            case "heif", "heic": self = .heif
            case "png": self = .png
            case "tif", "tiff": self = .tiff
            default: return nil
            }
        }

        public var fileExtension: String {
            switch self {
            case .jpeg: "jpg"
            case .heif: "heic"
            case .png, .tiff: rawValue
            }
        }

        public var preservesAlpha: Bool { self == .png || self == .tiff }

        var type: UTType {
            switch self {
            case .jpeg: .jpeg
            case .heif: .heic
            case .png: .png
            case .tiff: .tiff
            }
        }
    }

    public enum VideoContainer: String, CaseIterable, Codable, Sendable {
        case mp4, mov, mkv

        package var avFileType: AVFileType { self == .mov ? .mov : .mp4 }
    }

    public enum VideoCodec: String, CaseIterable, Codable, Sendable {
        case h264, hevc
        case hevc10 = "hevc-10bit"
        case proRes = "prores-422"
        case proResHQ = "prores-422-hq"

        public init?(setting: String) {
            switch setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "h264": self = .h264
            case "hevc", "h265": self = .hevc
            case "hevc-10bit", "h265-10bit": self = .hevc10
            case "prores", "prores-422", "prores422": self = .proRes
            case "prores-422-hq", "prores422hq", "prores422-hq": self = .proResHQ
            default:
                return nil
            }
        }

        init?(name: String) {
            self.init(setting: name)
        }

        package var isProRes: Bool { self == .proRes || self == .proResHQ }
        package var isHEVC: Bool { self == .hevc || self == .hevc10 }
        /// Codecs Lutty writes with 10-bit samples, which HLG delivery requires.
        package var isTenBit: Bool { self == .hevc10 || isProRes }
        package var avCodec: AVVideoCodecType {
            switch self {
            case .h264: .h264
            case .hevc, .hevc10: .hevc
            case .proRes: .proRes422
            case .proResHQ: .proRes422HQ
            }
        }

        package func supports(_ container: VideoContainer) -> Bool { !isProRes || container == .mov }
    }

    public struct Capabilities: Codable, Sendable {
        public struct Video: Codable, Sendable {
            public let container: VideoContainer
            public let codecs: [VideoCodec]
            public let backend: String
            public let available: Bool
        }

        public let stillFormats: [StillFormat]
        public let videoFormats: [Video]
        public let ffmpegAvailable: Bool
        public let ffmpegPath: String?
        public let ffprobePath: String?
    }

    public struct Probe: Codable, Sendable {
        public struct Track: Codable, Sendable {
            public let index: Int
            public let codec: String
            public let language: String?
            public let channels: Int?
            public let width: Int?
            public let height: Int?
            public let colorPrimaries: String?
            public let colorTransfer: String?
            public let colorMatrix: String?
        }

        public let container: String
        public let duration: Double?
        public let fps: Double?
        public let width: Int?
        public let height: Int?
        public let colorSpace: String?
        public let hasAlpha: Bool?
        public let decoderAvailable: Bool
        public let backend: String
        public let videoTracks: [Track]
        public let audioTracks: [Track]
        public let warnings: [String]
    }

    public struct PreparedVideo: Sendable {
        public let url: URL
        public let warnings: [String]
        /// Keeps a prepared MKV remux from being evicted while any copy of this value is alive.
        /// Hold the value, not only `url`, for as long as the file is read.
        var lease: MatroskaCacheLease? = nil

        /// The asset carries the lease even when a reader keeps it beyond the caller's scope.
        package func makeAsset(preciseTiming: Bool = false) -> AVURLAsset {
            let options: [String: Any]? = preciseTiming ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil
            let asset = AVURLAsset(url: url.mediaFile, options: options)
            if let lease {
                objc_setAssociatedObject(asset, MediaFormats.leaseAssociation, lease, .OBJC_ASSOCIATION_RETAIN)
            }
            return asset
        }
    }

    private final class LeaseKey: Sendable {}
    private static let leaseKey = LeaseKey()
    private static var leaseAssociation: UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(leaseKey).toOpaque())
    }

    static func retainVideoLease(from source: AVURLAsset, in composition: AVComposition) {
        if let lease = objc_getAssociatedObject(source, leaseAssociation) as? MatroskaCacheLease {
            objc_setAssociatedObject(composition, leaseAssociation, lease, .OBJC_ASSOCIATION_RETAIN)
        }
    }

    package static func prepareVideoAsset(_ source: URL, preciseTiming: Bool = false) async throws -> AVURLAsset {
        try await prepareVideoWithWarnings(source).makeAsset(preciseTiming: preciseTiming)
    }

    public static let videoExtensions: Set<String> = Set(VideoContainer.allCases.map(\.rawValue)).union(["m4v"])
    public static let stillExtensions: Set<String> = Set(StillFormat.allCases.map(\.fileExtension))
        .union(["arw", "jpeg", "heic", "heif", "hif", "tif"])

    public static func isVideo(_ url: URL) -> Bool { videoExtensions.contains(url.pathExtension.lowercased()) }
    public static func isStill(_ url: URL) -> Bool { stillExtensions.contains(url.pathExtension.lowercased()) }
    public static func isMatroska(_ url: URL) -> Bool { url.pathExtension.lowercased() == VideoContainer.mkv.rawValue }

    public static func setToolPaths(ffmpeg: String?, ffprobe: String?) {
        FFmpegTools.setPaths(ffmpeg: ffmpeg, ffprobe: ffprobe)
    }

    /// `capabilities.ffmpegAvailable` without probing the encoders, which takes a quarter of a second.
    public static var ffmpegAvailable: Bool { isAvailable(FFmpegTools.discovery) }

    private static func isAvailable(_ tools: FFmpegTools.Discovery) -> Bool {
        tools.ffmpeg != nil && tools.ffprobe != nil
    }

    public static var capabilities: Capabilities {
        let tools = FFmpegTools.discovery
        let available = isAvailable(tools)
        return Capabilities(stillFormats: stillWriters,
                            videoFormats: VideoContainer.allCases.map { container in
            let backend = container == .mkv ? "ffmpeg" : "avfoundation"
            let codecs = videoWriters[container] ?? []
            return .init(container: container, codecs: codecs, backend: backend,
                         available: !codecs.isEmpty && (container != .mkv || available))
        }, ffmpegAvailable: available, ffmpegPath: tools.ffmpeg?.path, ffprobePath: tools.ffprobe?.path)
    }

    private static let stillWriters = {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return StillFormat.allCases.filter { types.contains($0.type.identifier) }
    }()

    private static let videoWriters: [VideoContainer: [VideoCodec]] = Dictionary(
        uniqueKeysWithValues: VideoContainer.allCases.map { container in
            let fileType = container.avFileType
            let ext = fileType == .mov ? "mov" : "mp4"
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: fileType) else { return (container, []) }
            let codecs = VideoCodec.allCases.filter { codec in
                guard codec.supports(container) else { return false }
                var settings: [String: Any] = [AVVideoCodecKey: codec.avCodec, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080]
                if codec == .hevc10 {
                    settings[AVVideoCompressionPropertiesKey] = [
                        AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                    ]
                }
                return writer.canApply(outputSettings: settings, forMediaType: .video)
            }
            return (container, codecs)
        }
    )

    /// Resolve Matroska to an AVFoundation-readable local file. The bare URL does not carry a cache lease.
    /// Use `prepareVideoWithWarnings` to hold the remux for the entire read.
    public static func prepareVideo(_ source: URL) async throws -> URL {
        let prepared = try await prepareVideoWithWarnings(source)
        if let lease = prepared.lease { lastBareURLLease.withLock { $0 = lease } }
        return prepared.url
    }

    // Preserve the short handoff window for legacy callers that request only a URL.
    private static let lastBareURLLease = OSAllocatedUnfairLock<MatroskaCacheLease?>(initialState: nil)

    public static func prepareVideoWithWarnings(_ source: URL) async throws -> PreparedVideo {
        guard isMatroska(source) else { return PreparedVideo(url: source, warnings: []) }
        return try await MatroskaMedia.prepare(source, tools: FFmpegTools())
    }

    public static func probe(_ source: URL) async throws -> Probe {
        if isMatroska(source) {
            let tools = FFmpegTools.discovery
            guard let ffprobe = tools.ffprobe else { throw FFmpegTools.missing }
            return try await MatroskaMedia.inspect(source, ffprobe: ffprobe).probe(backendAvailable: tools.ffmpeg != nil)
        }
        let probe = Task.detached(priority: .utility) {
            if isVideo(source) { return try await probeNativeVideo(source) }
            return try probeStill(source)
        }
        return try await withTaskCancellationHandler {
            try await probe.value
        } onCancel: {
            probe.cancel()
        }
    }

    private static func probeStill(_ source: URL) throws -> Probe {
        try Task.checkCancellation()
        guard source.isFileURL, isStill(source),
              try source.mediaFile.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              let image = CGImageSourceCreateWithURL(source.mediaFile as CFURL, nil),
              let identifier = CGImageSourceGetType(image) as String?,
              let attributes = CGImageSourceCopyPropertiesAtIndex(image, CGImageSourceGetPrimaryImageIndex(image), nil) as? [String: Any],
              let width = attributes[kCGImagePropertyPixelWidth as String] as? Int,
              let height = attributes[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0 else {
            throw LuttyError.message("Could not identify a supported image in this file.")
        }
        let type = UTType(identifier)
        let format = StillFormat.allCases.first { type?.conforms(to: $0.type) == true }?.rawValue
            ?? type?.preferredFilenameExtension ?? identifier
        let orientation = attributes[kCGImagePropertyOrientation as String] as? Int ?? 1
        let available = CGImageSourceGetStatus(image) == .statusComplete
            && (CGImageSourceCopyTypeIdentifiers() as? [String])?.contains(identifier) == true
        return Probe(container: format, duration: nil, fps: nil, width: orientation >= 5 ? height : width,
                     height: orientation >= 5 ? width : height,
                     colorSpace: (attributes[kCGImagePropertyProfileName as String] as? String)
                        ?? (attributes[kCGImagePropertyColorModel as String] as? String),
                     hasAlpha: attributes[kCGImagePropertyHasAlpha as String] as? Bool,
                     decoderAvailable: available, backend: "imageio", videoTracks: [], audioTracks: [],
                     warnings: available ? [] : ["The image decoder could not validate this file."])
    }

    private static func probeNativeVideo(_ source: URL) async throws -> Probe {
        guard source.isFileURL,
              try source.mediaFile.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a local video file.")
        }
        let container = try nativeContainer(source)
        let asset = AVURLAsset(url: source.mediaFile)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        guard !videos.isEmpty else { throw LuttyError.message("This file has no readable video track.") }
        var videoTracks: [Probe.Track] = []
        var audioTracks: [Probe.Track] = []
        for track in videos {
            try Task.checkCancellation()
            let (size, transform, formats, language) = try await track.load(
                .naturalSize, .preferredTransform, .formatDescriptions, .languageCode)
            let bounds = CGRect(origin: .zero, size: size).applying(transform).integral
            let format = formats.first
            guard bounds.width.isFinite, bounds.height.isFinite, bounds.width >= 0, bounds.height >= 0,
                  bounds.width <= CGFloat(Int32.max), bounds.height <= CGFloat(Int32.max) else {
                throw LuttyError.message("The video track dimensions are unavailable.")
            }
            videoTracks.append(.init(index: Int(track.trackID), codec: format.map(codecName) ?? "unknown",
                                     language: language, channels: nil, width: Int(bounds.width), height: Int(bounds.height),
                                     colorPrimaries: color(format, key: kCMFormatDescriptionExtension_ColorPrimaries),
                                     colorTransfer: color(format, key: kCMFormatDescriptionExtension_TransferFunction),
                                     colorMatrix: color(format, key: kCMFormatDescriptionExtension_YCbCrMatrix)))
        }
        for track in sound {
            try Task.checkCancellation()
            let (formats, language) = try await track.load(.formatDescriptions, .languageCode)
            let format = formats.first
            let channels = format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame }
            audioTracks.append(.init(index: Int(track.trackID), codec: format.map(codecName) ?? "unknown",
                                     language: language, channels: channels.map(Int.init), width: nil, height: nil,
                                     colorPrimaries: nil, colorTransfer: nil, colorMatrix: nil))
        }
        let (duration, playable) = try await asset.load(.duration, .isPlayable)
        let (fps, decodable) = try await videos[0].load(.nominalFrameRate, .isDecodable)
        let available = playable && decodable
        let first = videoTracks.first
        return Probe(container: container, duration: duration.isNumeric ? duration.seconds : nil,
                     fps: fps.isFinite && fps > 0 ? Double(fps) : nil, width: first?.width,
                     height: first?.height, colorSpace: first?.colorPrimaries, hasAlpha: nil, decoderAvailable: available,
                     backend: "avfoundation", videoTracks: videoTracks, audioTracks: audioTracks,
                     warnings: available ? [] : ["AVFoundation cannot decode the primary video track."])
    }

    private static func color(_ format: CMFormatDescription?, key: CFString) -> String? {
        format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String }
    }

    private static func codecName(_ format: CMFormatDescription) -> String {
        switch format.mediaSubType.rawValue {
        case kCMVideoCodecType_H264: "h264"
        case kCMVideoCodecType_HEVC: "hevc"
        case kCMVideoCodecType_AppleProRes422: "prores-422"
        case kCMVideoCodecType_AppleProRes422HQ: "prores-422-hq"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "aac"
        default: format.mediaSubType.description.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Recognize ISO BMFF brands without relying on a filename suffix. Older QuickTime files omit ftyp.
    private static func nativeContainer(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url.mediaFile)
        defer { try? handle.close() }
        let count = try handle.seekToEnd()
        var offset: UInt64 = 0
        var movieAtom = false
        for _ in 0..<32 where offset + 8 <= count {
            try handle.seek(toOffset: offset)
            guard let bytes = try handle.read(upToCount: 16), bytes.count >= 8 else { break }
            let length = UInt64(bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            let type = String(decoding: bytes[4..<8], as: UTF8.self)
            let header = length == 1 ? 16 : 8
            let size: UInt64
            if length == 1, bytes.count >= 16 {
                size = bytes[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            } else {
                size = length == 0 ? count - offset : length
            }
            guard size >= UInt64(header), size <= count - offset else { break }
            if type == "ftyp", size >= UInt64(header + 8) {
                try handle.seek(toOffset: offset + UInt64(header))
                let brand = String(decoding: try handle.read(upToCount: 4) ?? Data(), as: UTF8.self)
                if brand == "qt  " { return "mov" }
                if brand == "M4V " { return "m4v" }
                return "mp4"
            }
            if type == "moov" { movieAtom = true }
            offset += size
        }
        if movieAtom { return "mov" }
        throw LuttyError.message("The file is not a readable QuickTime or MP4 movie.")
    }
}
