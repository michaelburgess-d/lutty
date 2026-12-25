import Foundation
import LuttyFoundation

public extension FrameSearch {
    /// Lists supported embedded text subtitle streams in a local video container (such as MKV or MP4).
    ///
    /// Bitmap subtitle streams (PGS, DVD, DVB, XSUB, teletext) are omitted.
    static func tracks(_ video: URL) async throws -> [FrameTrack] {
        try await tracks(video, ffprobe: FFmpegTools.discovery.ffprobe)
    }

    /// Loads subtitles from an external SRT/WebVTT file (`track == nil`) or extracts an embedded
    /// text subtitle stream by container stream index (`track != nil`).
    static func load(_ file: URL, track: Int? = nil) async throws -> FrameSubtitles {
        if let track {
            let discovery = FFmpegTools.discovery
            return try await loadEmbedded(
                file,
                track: track,
                ffmpeg: discovery.ffmpeg,
                ffprobe: discovery.ffprobe
            )
        }
        return try loadExternal(file)
    }
}

extension FrameSearch {
    static func tracks(_ video: URL, ffprobe: URL?) async throws -> [FrameTrack] {
        try Task.checkCancellation()
        let source = try localReadableFile(video, kind: "video").url
        guard let ffprobe else {
            throw FFmpegTools.missing
        }
        let streams = try await probeSubtitleStreams(source, ffprobe: ffprobe)
        return streams.compactMap { stream in
            guard isSupportedTextSubtitleCodec(stream.codec) else { return nil }
            return FrameTrack(id: stream.index, language: stream.language, codec: stream.codec)
        }
    }

    static func loadEmbedded(
        _ file: URL,
        track: Int,
        ffmpeg: URL?,
        ffprobe: URL?
    ) async throws -> FrameSubtitles {
        try Task.checkCancellation()
        guard track >= 0 else {
            throw LuttyError.message("Subtitle track index must be zero or greater.")
        }
        let source = try localReadableFile(file, kind: "video").url
        guard let ffmpeg, let ffprobe else {
            throw FFmpegTools.missing
        }

        let streams = try await probeSubtitleStreams(source, ffprobe: ffprobe)
        guard let selected = streams.first(where: { $0.index == track }) else {
            throw LuttyError.message("Subtitle track \(track) was not found in \(file.lastPathComponent).")
        }
        guard isSupportedTextSubtitleCodec(selected.codec) else {
            throw LuttyError.message(
                "Subtitle track \(track) uses '\(selected.codec)', which is not a supported text subtitle format."
            )
        }

        let data = try await FFmpegCall.run(
            ffmpeg,
            arguments: [
                "-v", "error",
                "-nostdin",
                "-protocol_whitelist", "file",
                "-format_whitelist", subtitleContainerWhitelist,
                "-i", source.path,
                "-map", "0:\(track)",
                "-c:s", "srt",
                "-f", "srt",
                "-",
            ],
            title: "extract subtitle track \(track)"
        )
        let text = String(decoding: data, as: UTF8.self)
        return parse(text)
    }

    static func parseSubtitleProbe(_ data: Data) throws -> [FrameTrack] {
        try decodeSubtitleStreams(from: data).compactMap { stream in
            guard isSupportedTextSubtitleCodec(stream.codec) else { return nil }
            return FrameTrack(id: stream.index, language: stream.language, codec: stream.codec)
        }
    }
}

private extension FrameSearch {
    struct ProbedSubtitleStream: Sendable {
        let index: Int
        let language: String
        let codec: String
    }

    struct FFprobeSubtitleResponse: Decodable, Sendable {
        struct Stream: Decodable, Sendable {
            let index: Int
            var codec_type: String?
            var codec_name: String?
            var tags: [String: String]?
        }

        var streams: [Stream]?
    }

    static let maxExternalSubtitleBytes = 32 * 1024 * 1024

    static let subtitleContainerWhitelist = "matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,mpegts,ogg,avi"

    static let supportedTextSubtitleCodecs: Set<String> = [
        "subrip",
        "srt",
        "webvtt",
        "mov_text",
        "ass",
        "ssa",
        "text",
        "utf8",
        "eia_608",
        "sami",
        "realtext",
        "subviewer",
        "subviewer1",
        "microdvd",
        "jacosub",
        "mpl2",
        "pjs",
        "vplayer",
        "stl",
        "ttml",
        "hdmv_text_subtitle",
    ]

    static func isSupportedTextSubtitleCodec(_ codec: String) -> Bool {
        supportedTextSubtitleCodecs.contains(codec.lowercased())
    }

    static func localReadableFile(_ url: URL, kind: String) throws -> (url: URL, size: Int?) {
        guard url.isFileURL else {
            throw LuttyError.message("Choose a local \(kind) file.")
        }
        let resolved = url.mediaFile.standardizedFileURL.resolvingSymlinksInPath()
        let values: URLResourceValues
        do {
            values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey])
        } catch {
            throw LuttyError.message("The selected \(kind) file could not be opened: \(url.lastPathComponent).")
        }
        guard values.isRegularFile == true, values.isReadable == true else {
            throw LuttyError.message("The selected \(kind) must be a readable local file.")
        }
        return (resolved, values.fileSize)
    }

    static func loadExternal(_ file: URL) throws -> FrameSubtitles {
        try Task.checkCancellation()
        let (resolved, size) = try localReadableFile(file, kind: "subtitle")
        if let size, size > maxExternalSubtitleBytes {
            throw LuttyError.message("The subtitle file \(file.lastPathComponent) exceeds the supported size.")
        }
        let data: Data
        do {
            data = try Data(contentsOf: resolved)
        } catch {
            throw LuttyError.message("Could not read subtitle file \(file.lastPathComponent).")
        }
        if data.count > maxExternalSubtitleBytes {
            throw LuttyError.message("The subtitle file \(file.lastPathComponent) exceeds the supported size.")
        }
        if let text = String(data: data, encoding: .utf8) { return parse(text) }
        let bom = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let encoding: String.Encoding = bom ? .utf16 : .windowsCP1252
        if let text = String(data: data, encoding: encoding), !text.contains("\0") {
            var document = parse(text)
            if !document.cues.isEmpty {
                if !bom {
                    document.warnings.insert("Assumed Windows-1252 for \(file.lastPathComponent). Check dialogue or convert to UTF-8.", at: 0)
                }
                return document
            }
        }
        throw LuttyError.message("Could not decode \(file.lastPathComponent) as timed text. Convert it to UTF-8.")
    }

    static func probeSubtitleStreams(_ source: URL, ffprobe: URL) async throws -> [ProbedSubtitleStream] {
        let data = try await FFmpegCall.run(
            ffprobe,
            arguments: [
                "-v", "error",
                "-protocol_whitelist", "file",
                "-format_whitelist", subtitleContainerWhitelist,
                "-select_streams", "s",
                "-show_entries", "stream=index,codec_type,codec_name:stream_tags=language",
                "-of", "json",
                "-i", source.path,
            ],
            title: "inspect subtitle tracks"
        )
        return try decodeSubtitleStreams(from: data)
    }

    static func decodeSubtitleStreams(from data: Data) throws -> [ProbedSubtitleStream] {
        guard let decoded = try? JSONDecoder().decode(FFprobeSubtitleResponse.self, from: data) else {
            throw LuttyError.message("Could not read subtitle stream details from ffprobe.")
        }
        return (decoded.streams ?? []).compactMap { stream in
            if let codecType = stream.codec_type, codecType != "subtitle" {
                return nil
            }
            let codec = (stream.codec_name ?? "unknown").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let language = MatroskaMedia.languageTag(from: stream.tags) ?? "und"
            return ProbedSubtitleStream(index: stream.index, language: language, codec: codec)
        }
    }
}
