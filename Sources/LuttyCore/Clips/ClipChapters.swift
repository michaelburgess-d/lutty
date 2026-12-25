@preconcurrency import AVFoundation
import CoreMedia
import Darwin
import Foundation
import LuttyFoundation

/// One line in a plain-text chapter list for the full edited film.
public struct ClipChapter: Codable, Equatable, Sendable {
    /// Whole-second position in the edited film.
    public var seconds: Int
    /// Formatted `m:ss` or `h:mm:ss` timestamp.
    public var timestamp: String
    public var title: String
    /// Nil for the synthetic `0:00 Opening` line added when the first clip starts after 0:00.
    public var clipID: UUID?

    public init(seconds: Int, timestamp: String, title: String, clipID: UUID? = nil) {
        self.seconds = seconds
        self.timestamp = timestamp
        self.title = title
        self.clipID = clipID
    }
}

public struct ClipChapterList: Codable, Equatable, Sendable {
    public var chapters: [ClipChapter]
    public var text: String
    public var warnings: [String]

    public init(chapters: [ClipChapter] = [], text: String = "", warnings: [String] = []) {
        self.chapters = chapters
        self.text = text
        self.warnings = warnings
    }
}

public enum ClipChapters {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Builds a plain-text chapter list for the full edited film, ordered by edited film time.
    public static func build(_ sequence: ClipSequence, grade: Grade) async throws -> ClipChapterList {
        try Task.checkCancellation()
        let (segments, sourceDuration) = try await editedSegments(of: URL(fileURLWithPath: sequence.path), grade: grade)
        return build(sequence, timeline: grade.timeline, segments: segments, sourceDuration: sourceDuration)
    }

    /// The film's timeline with its own cuts and speed changes, on real frame edges.
    static func editedSegments(of film: URL, grade: Grade) async throws -> (segments: [TimelineSegment], sourceDuration: CMTime) {
        guard film.isFileURL, FileManager.default.fileExists(atPath: film.path) else {
            throw LuttyError.message("The original file is missing.")
        }
        guard GradeEngine.isVideo(film) else {
            throw LuttyError.message("Clip sequences work on video files.")
        }
        let asset = try await MediaFormats.prepareVideoAsset(film, preciseTiming: grade.timeline.hasRetimeEdits)
        let sourceDuration = try await asset.load(.duration)
        guard sourceDuration.isNumeric, sourceDuration > .zero else {
            throw LuttyError.message("Video duration is unavailable for \(film.lastPathComponent).")
        }
        let segments: [TimelineSegment]
        if grade.timeline.changesPlayback, let videoTrack = try await asset.loadTracks(withMediaType: .video).first {
            segments = try await grade.timeline.snappedSegments(sourceDuration: sourceDuration, track: videoTrack)
        } else {
            segments = grade.timeline.segments(sourceDuration: sourceDuration)
        }
        return (segments, sourceDuration)
    }

    public static func build(
        _ sequence: ClipSequence,
        timeline: TimelineEdits,
        segments: [TimelineSegment],
        sourceDuration: CMTime
    ) -> ClipChapterList {
        let timeMap = TimelineTimeMap(
            segments: segments,
            sourceDuration: sourceDuration,
            conformedFrameRate: timeline.conformedFrameRate
        )
        let editedDuration = max(0, timeMap.editedDuration.seconds)
        let included: [(number: Int, clip: SequenceClip)] = sequence.clips.enumerated().compactMap { offset, clip in
            clip.isIncluded ? (offset + 1, clip) : nil
        }

        struct PlacedClip {
            var editedStart: Double
            var wholeSeconds: Int
            var title: String
            var clipID: UUID
            var order: Int
        }

        var placed: [PlacedClip] = []
        var warnings: [String] = []
        placed.reserveCapacity(included.count)

        for (order, entry) in included.enumerated() {
            let clip = entry.clip
            let title = singleLineTitle(sequence.displayTitle(clip, number: entry.number))
            guard clip.start.isFinite, clip.end.isFinite, clip.end > clip.start,
                  clip.start >= 0, clip.start < sourceDuration.seconds else {
                warnings.append("“\(title)” is outside the film and was left out of the chapter list.")
                continue
            }
            let startTime = TimelineEdits.roundedTime(clip.start)
            let endTime = min(sourceDuration, TimelineEdits.roundedTime(clip.end))
            guard endTime > startTime else {
                warnings.append("“\(title)” was cut out of the edited film and left out of the chapter list.")
                continue
            }
            let fragments = timeMap.visibleEditedRanges(
                forSourceRange: CMTimeRange(start: startTime, end: endTime),
                includeFreezes: true
            )
            guard let firstFragment = fragments.first else {
                warnings.append("“\(title)” was cut out of the edited film and left out of the chapter list.")
                continue
            }
            let editedStart = max(0, firstFragment.start.seconds)
            let wholeSeconds = Int(editedStart.rounded(.down))
            placed.append(PlacedClip(
                editedStart: editedStart,
                wholeSeconds: wholeSeconds,
                title: title,
                clipID: clip.id,
                order: order
            ))
        }

        placed.sort { lhs, rhs in
            if lhs.editedStart != rhs.editedStart { return lhs.editedStart < rhs.editedStart }
            return lhs.order < rhs.order
        }

        guard !placed.isEmpty else {
            warnings.append("Include at least one clip that appears in the edited film to build a chapter list.")
            return ClipChapterList(chapters: [], text: "", warnings: warnings)
        }

        var chapters: [ClipChapter] = []
        chapters.reserveCapacity(placed.count + 1)
        if placed[0].wholeSeconds > 0 {
            chapters.append(ClipChapter(seconds: 0, timestamp: formatTime(0), title: "Opening", clipID: nil))
        }
        for item in placed {
            if let previous = chapters.last, previous.seconds == item.wholeSeconds {
                let stamp = formatTime(item.wholeSeconds)
                warnings.append("“\(item.title)” starts in the same second as “\(previous.title)” (\(stamp)) and was left out of the chapter list.")
                continue
            }
            chapters.append(ClipChapter(
                seconds: item.wholeSeconds,
                timestamp: formatTime(item.wholeSeconds),
                title: item.title,
                clipID: item.clipID
            ))
        }

        if chapters.count < 3 {
            let count = chapters.count
            let noun = count == 1 ? "chapter" : "chapters"
            warnings.append("Only \(count) \(noun). YouTube requires at least 3 chapters.")
        }

        var shortChapters: [ClipChapter] = []
        for index in chapters.indices {
            let length: Double
            if index + 1 < chapters.count {
                length = Double(chapters[index + 1].seconds - chapters[index].seconds)
            } else {
                length = max(0, editedDuration - Double(chapters[index].seconds))
            }
            if length < 10.0 - 1e-6 {
                shortChapters.append(chapters[index])
            }
        }
        if shortChapters.count == 1 {
            warnings.append("“\(shortChapters[0].title)” is shorter than 10 seconds. YouTube requires chapters to be at least 10 seconds long.")
        } else if shortChapters.count > 1 {
            warnings.append("\(shortChapters.count) chapters are shorter than 10 seconds. YouTube requires chapters to be at least 10 seconds long.")
        }

        let text = chapters.map { "\($0.timestamp) \($0.title)" }.joined(separator: "\n") + "\n"
        return ClipChapterList(chapters: chapters, text: text, warnings: warnings)
    }

    /// Formats whole seconds as `m:ss`, switching to `h:mm:ss` at an hour and beyond.
    public static func formatTime(_ wholeSeconds: Int) -> String {
        let clamped = max(0, wholeSeconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", locale: posixLocale, hours, minutes, secs)
        }
        return String(format: "%d:%02d", locale: posixLocale, minutes, secs)
    }

    /// Writes the chapter list as UTF-8 plain text. When `overwrite` is false (default), refuses to overwrite an existing file.
    public static func write(_ list: ClipChapterList, to destination: URL, overwrite: Bool = false) throws {
        guard !list.chapters.isEmpty, !list.text.isEmpty else {
            throw LuttyError.message("Include at least one clip that appears in the edited film before saving a chapter list.")
        }
        try write(list.text, to: destination, overwrite: overwrite)
    }

    /// Writes UTF-8 `text` to a new file, or over an existing one only when `overwrite` is true.
    static func write(_ text: String, to destination: URL, overwrite: Bool) throws {
        let target = destination.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if overwrite {
            try Data(text.utf8).write(to: target, options: .atomic)
            return
        }
        switch UnifyPathState.at(target) {
        case .missing: break
        case .present: throw ExportPublication.error(EEXIST, at: target)
        case let .unreadable(code): throw ExportPublication.error(code, at: target)
        }
        let staging = try ExportStaging(beside: target, prefix: ".lutty-clip-list-")
        defer { staging.finish() }
        let staged = staging.url.appending(path: "list.\(target.pathExtension)")
        try staging.requireUnused(staged)
        try Data(text.utf8).write(to: staged, options: .withoutOverwriting)
        try staging.recordWritten(staged)
        try staging.publish(staged, to: target)
    }

    private static func singleLineTitle(_ raw: String) -> String {
        var cleaned = ""
        var previousSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.newlines.contains(scalar) {
                if !previousSpace, !cleaned.isEmpty {
                    cleaned.append(" ")
                    previousSpace = true
                }
            } else if CharacterSet.whitespaces.contains(scalar) {
                if !previousSpace, !cleaned.isEmpty {
                    cleaned.append(" ")
                    previousSpace = true
                }
            } else {
                cleaned.unicodeScalars.append(scalar)
                previousSpace = false
            }
        }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Chapter" : trimmed
    }
}
