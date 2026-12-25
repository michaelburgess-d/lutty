import CoreMedia
import Foundation
import LuttyFoundation

/// Where subtitles for a film's clip sequence come from, or why they are unavailable.
public enum ClipSubtitleSource: Equatable, Sendable {
    case external(URL)
    case embedded(tracks: [FrameTrack])
    case unavailable(reason: String)

    public var isAvailable: Bool {
        switch self {
        case .external: true
        case .embedded(let tracks): !tracks.isEmpty
        case .unavailable: false
        }
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }

    public func resolvedTrack(preferred: Int?) -> FrameTrack? {
        guard case .embedded(let tracks) = self else { return nil }
        if let preferred, let match = tracks.first(where: { $0.id == preferred }) {
            return match
        }
        return tracks.first
    }

    public func summary(selectedTrack: Int?) -> String? {
        switch self {
        case .external(let url):
            return "Using \(url.lastPathComponent)"
        case .embedded:
            guard let track = resolvedTrack(preferred: selectedTrack) else { return nil }
            let language = track.language.isEmpty || track.language == "und" ? "" : " (\(track.language))"
            return "Using subtitle track \(track.id)\(language)"
        case .unavailable:
            return nil
        }
    }
}

/// One subtitle cue already mapped to an exported clip's own clock (starting at 0).
public struct ClipCaptionCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public enum ClipCaptions {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxTimestampSeconds = 359_999.999

    /// Finds the subtitle file beside `film` if there is one, otherwise any embedded text subtitle streams.
    public static func inspect(film: URL) async -> ClipSubtitleSource {
        let standardised = film.standardizedFileURL
        guard standardised.isFileURL, FileManager.default.fileExists(atPath: standardised.path) else {
            return .unavailable(reason: "The original video file is missing.")
        }
        if let sidecar = externalSubtitleFile(beside: standardised) {
            return .external(sidecar)
        }
        do {
            let tracks = try await FrameSearch.tracks(standardised)
            if !tracks.isEmpty {
                return .embedded(tracks: tracks)
            }
            return .unavailable(reason: "This video has no subtitle file beside it or subtitle track inside it.")
        } catch is CancellationError {
            return .unavailable(reason: "Subtitle inspection was cancelled.")
        } catch {
            if FFmpegTools.discovery.ffprobe == nil {
                return .unavailable(reason: "No subtitle file beside this video. Install FFmpeg to read subtitle tracks inside it.")
            }
            return .unavailable(reason: "No subtitle file beside this video, and its subtitle tracks could not be read.")
        }
    }

    /// Loads source-timed subtitle cues for `film`, preferring a subtitle file beside it over embedded streams.
    public static func loadCues(for film: URL, track: Int? = nil) async throws -> (source: ClipSubtitleSource, cues: [FrameCue]) {
        try Task.checkCancellation()
        let source = await inspect(film: film)
        switch source {
        case .external(let url):
            let parsed = try await FrameSearch.load(url)
            return (source, parsed.cues)
        case .embedded(let tracks):
            guard let chosen = source.resolvedTrack(preferred: track) ?? tracks.first else {
                throw LuttyError.message("This video has no subtitle track.")
            }
            let parsed = try await FrameSearch.load(film, track: chosen.id)
            return (source, parsed.cues)
        case .unavailable(let reason):
            throw LuttyError.message(reason)
        }
    }

    /// Cuts and retimes source-timed cues onto a clip's exported timeline (starting at 0).
    /// Cues crossing a clip edge are trimmed to it; cues whose moment was cut out are omitted.
    public static func cut(cues: [FrameCue], using timeMap: TimelineTimeMap, maxDuration: Double? = nil) -> [ClipCaptionCue] {
        guard !cues.isEmpty else { return [] }
        let durationCap = maxDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        struct OrderedCue {
            var startMillis: Int64
            var endMillis: Int64
            var order: Int
            var cue: ClipCaptionCue
        }
        var output: [OrderedCue] = []
        output.reserveCapacity(cues.count)

        for (index, cue) in cues.enumerated() {
            let normalisedText = normaliseCueText(cue.text)
            guard !normalisedText.isEmpty,
                  cue.start.isFinite, cue.end.isFinite,
                  cue.end > cue.start else { continue }

            let sourceStart = TimelineEdits.roundedTime(max(0, cue.start))
            let sourceEnd = TimelineEdits.roundedTime(max(0, cue.end))
            guard sourceEnd > sourceStart else { continue }

            let fragments = timeMap.visibleEditedRanges(
                forSourceRange: CMTimeRange(start: sourceStart, end: sourceEnd),
                includeFreezes: true
            )
            guard !fragments.isEmpty else { continue }

            // Merge fragments that touch across a ripple-deleted cut so the same line does not flash twice.
            var merged: [(start: Double, end: Double)] = []
            for fragment in fragments {
                let rawStart = max(0, fragment.start.seconds)
                let rawEnd = max(0, fragment.end.seconds)
                let clippedStart = durationCap.map { min($0, rawStart) } ?? rawStart
                let clippedEnd = durationCap.map { min($0, rawEnd) } ?? rawEnd
                guard clippedEnd > clippedStart else { continue }
                if let last = merged.last, clippedStart <= last.end + 0.001 {
                    merged[merged.count - 1].end = max(last.end, clippedEnd)
                } else {
                    merged.append((clippedStart, clippedEnd))
                }
            }

            for span in merged {
                let startMillis = roundedMillis(span.start)
                let endMillis = roundedMillis(span.end)
                guard endMillis > startMillis else { continue }
                output.append(OrderedCue(
                    startMillis: startMillis,
                    endMillis: endMillis,
                    order: index,
                    cue: ClipCaptionCue(
                        start: Double(startMillis) / 1000.0,
                        end: Double(endMillis) / 1000.0,
                        text: normalisedText
                    )
                ))
            }
        }

        output.sort { lhs, rhs in
            if lhs.startMillis != rhs.startMillis { return lhs.startMillis < rhs.startMillis }
            if lhs.endMillis != rhs.endMillis { return lhs.endMillis < rhs.endMillis }
            return lhs.order < rhs.order
        }
        return output.map(\.cue)
    }

    /// Formats clip-relative cues as standard SubRip (`.srt`) text.
    public static func formatSRT(_ cues: [ClipCaptionCue]) -> String {
        guard !cues.isEmpty else { return "" }
        var blocks: [String] = []
        blocks.reserveCapacity(cues.count)
        for (offset, cue) in cues.enumerated() {
            let start = formatSRTTimestamp(cue.start)
            let end = formatSRTTimestamp(cue.end)
            blocks.append("\(offset + 1)\n\(start) --> \(end)\n\(cue.text)")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// Atomically publishes UTF-8 `.srt` text to `destination` without ever overwriting an existing file.
    public static func writeSRT(_ text: String, to destination: URL) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LuttyError.message("There are no captions to write.")
        }
        let target = destination.standardizedFileURL
        switch UnifyPathState.at(target) {
        case .missing: break
        case .present: throw LuttyError.message("Caption file already exists at \(target.path).")
        case let .unreadable(code): throw ExportPublication.error(code, at: target)
        }
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = try ExportStaging(beside: target, prefix: ".lutty-captions-")
        defer { staging.finish() }
        let staged = staging.url.appending(path: "captions.srt")
        try staging.requireUnused(staged)
        try Data(text.utf8).write(to: staged, options: .withoutOverwriting)
        try staging.recordWritten(staged)
        try staging.publish(staged, to: target)
    }

    /// Finds the best matching `.srt` or `.vtt` file beside `film`, ignoring subtitles owned by a longer-named video.
    static func externalSubtitleFile(beside film: URL) -> URL? {
        let baseStem = film.deletingPathExtension().lastPathComponent.lowercased()
        let prefix = baseStem + "."
        let directory = film.deletingLastPathComponent()
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: .skipsHiddenFiles
        )) ?? []

        // "Film.2.srt" belongs to "Film.2.mov" when there is one, not to "Film.mov".
        let longerVideos = entries.filter(MediaFormats.isVideo)
            .map { $0.deletingPathExtension().lastPathComponent.lowercased() + "." }
            .filter { $0.count > prefix.count && $0.hasPrefix(prefix) }

        let candidates = entries.filter { file in
            let ext = file.pathExtension.lowercased()
            guard ext == "srt" || ext == "vtt" else { return false }
            let name = file.lastPathComponent.lowercased()
            guard name.hasPrefix(prefix), !longerVideos.contains(where: name.hasPrefix) else { return false }
            let isRegular = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? true
            return isRegular
        }

        func rank(_ url: URL) -> Int {
            let name = url.lastPathComponent.lowercased()
            if name == "\(baseStem).srt" { return 0 }
            if name == "\(baseStem).vtt" { return 1 }
            return url.pathExtension.lowercased() == "srt" ? 2 : 3
        }

        return candidates.min { lhs, rhs in
            let lhsRank = rank(lhs)
            let rhsRank = rank(rhs)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
        }
    }

    static func formatSRTTimestamp(_ seconds: Double) -> String {
        let totalMillis = roundedMillis(seconds)
        let millis = totalMillis % 1000
        let totalSeconds = totalMillis / 1000
        let secs = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        return String(format: "%02lld:%02lld:%02lld,%03lld", locale: posixLocale, hours, minutes, secs, millis)
    }

    private static func roundedMillis(_ seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64((min(seconds, maxTimestampSeconds) * 1000.0).rounded())
    }

    private static func normaliseCueText(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return unified.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
