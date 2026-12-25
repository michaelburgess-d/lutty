@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import LuttyFoundation

public struct PlannedClip: Codable, Equatable, Identifiable, Sendable {
    /// The clip's ID.
    public var id: UUID
    /// 1-based position among included clips.
    public var index: Int
    public var title: String
    public var start: Double
    public var end: Double
    /// Exported duration in seconds, after the film's own cuts and speed changes.
    public var duration: Double
    public var file: URL
    /// Why it can't be exported, such as being cut out of the edited film.
    public var problem: String?

    public init(id: UUID, index: Int, title: String, start: Double, end: Double, duration: Double, file: URL,
                problem: String? = nil) {
        self.id = id
        self.index = index
        self.title = title
        self.start = start
        self.end = end
        self.duration = duration
        self.file = file
        self.problem = problem
    }
}

public struct ClipExportOptions: Sendable {
    /// An `ExportPresetCatalog` video preset identifier.
    public var preset: String
    public var settings: [String: String]

    public init(preset: String, settings: [String: String] = [:]) {
        self.preset = preset
        self.settings = settings
    }
}

public struct ClipExportResult: Codable, Equatable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public var id: UUID
        public var title: String
        public var reason: String

        public init(id: UUID, title: String, reason: String) {
            self.id = id
            self.title = title
            self.reason = reason
        }
    }

    public var saved: [PlannedClip]
    public var failed: [Failure]

    public init(saved: [PlannedClip] = [], failed: [Failure] = []) {
        self.saved = saved
        self.failed = failed
    }
}

public enum ClipExport {
    private struct PreparedClip: Sendable {
        var planned: PlannedClip
        var grade: Grade?
    }

    private static let videoExtensions: Set<String> = ["mp4", "mov", "mkv"]

    public static func plan(_ sequence: ClipSequence, grade: Grade, to folder: URL,
                            options: ClipExportOptions) async throws -> [PlannedClip] {
        try await prepare(sequence, grade: grade, to: folder, options: options).map(\.planned)
    }

    /// One clip that fails doesn't stop the rest. Cancelling keeps finished clips and leaves no partial file.
    public static func run(_ sequence: ClipSequence, grade: Grade, to folder: URL, options: ClipExportOptions,
                           progress: (@Sendable (_ done: Int, _ total: Int, _ fraction: Double) async -> Void)? = nil) async throws -> ClipExportResult {
        try Task.checkCancellation()
        let prepared = try await prepare(sequence, grade: grade, to: folder, options: options)
        let total = prepared.count
        guard total > 0 else { return ClipExportResult() }

        let targetFolder = folder.standardizedFileURL
        if prepared.contains(where: { $0.planned.problem == nil }) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: targetFolder.path, isDirectory: &isDir) {
                guard isDir.boolValue else {
                    throw LuttyError.message("The destination \(targetFolder.lastPathComponent) is not a folder.")
                }
            } else {
                try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            }
        }

        let film = URL(fileURLWithPath: sequence.path)
        var saved: [PlannedClip] = []
        var failed: [ClipExportResult.Failure] = []
        var done = 0

        for item in prepared {
            try Task.checkCancellation()
            if let problem = item.planned.problem {
                failed.append(ClipExportResult.Failure(id: item.planned.id, title: item.planned.title, reason: problem))
                done += 1
                await progress?(done, total, Double(done) / Double(total))
                continue
            }
            guard let clipGrade = item.grade else {
                failed.append(ClipExportResult.Failure(id: item.planned.id, title: item.planned.title,
                                                       reason: "This clip could not be prepared for export."))
                done += 1
                await progress?(done, total, Double(done) / Double(total))
                continue
            }
            let finishedBefore = done
            let forwardProgress: (@Sendable (ProductionExport.Progress) async -> Void)? = progress.map { sink in
                { @Sendable stage in
                    let clipFraction = Self.stageFraction(stage)
                    let overall = (Double(finishedBefore) + clipFraction) / Double(total)
                    await sink(finishedBefore, total, min(1, max(0, overall)))
                }
            }
            do {
                try await ProductionExport.run(
                    source: film,
                    grade: clipGrade,
                    destination: item.planned.file,
                    preset: options.preset,
                    aspect: "keep",
                    includeLocation: false,
                    settings: options.settings,
                    progress: forwardProgress
                )
                saved.append(item.planned)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                failed.append(ClipExportResult.Failure(id: item.planned.id, title: item.planned.title,
                                                       reason: error.localizedDescription))
            }
            done += 1
            await progress?(done, total, Double(done) / Double(total))
        }

        return ClipExportResult(saved: saved, failed: failed)
    }

    // MARK: - Planning & Grade Isolation

    private static func prepare(_ sequence: ClipSequence, grade: Grade, to folder: URL,
                                options: ClipExportOptions) async throws -> [PreparedClip] {
        try Task.checkCancellation()
        let film = URL(fileURLWithPath: sequence.path)
        guard film.isFileURL, FileManager.default.fileExists(atPath: film.path) else {
            throw LuttyError.message("The original file is missing.")
        }
        guard GradeEngine.isVideo(film) else {
            throw LuttyError.message("Clip sequences work on video files.")
        }

        let ext = try videoExtension(for: film, options: options)
        let asset = try await MediaFormats.prepareVideoAsset(film, preciseTiming: grade.timeline.hasRetimeEdits)
        let sourceDuration = try await asset.load(.duration)
        guard sourceDuration.isNumeric, sourceDuration > .zero else {
            throw LuttyError.message("Video duration is unavailable for \(film.lastPathComponent).")
        }
        let videoTrack: AVAssetTrack? = grade.timeline.hasRetimeEdits
            ? try await asset.loadTracks(withMediaType: .video).first : nil

        let oldTimeline = grade.timeline
        let oldSegments = oldTimeline.segments(sourceDuration: sourceDuration)
        let sourceStem = film.deletingPathExtension().lastPathComponent
        let pattern = sequence.namePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ClipSequence.defaultNamePattern : sequence.namePattern
        let targetFolder = folder.standardizedFileURL

        var names = ExportNames()
        var prepared: [PreparedClip] = []
        let included = sequence.clips.filter(\.isIncluded)
        prepared.reserveCapacity(included.count)

        for (offset, clip) in included.enumerated() {
            try Task.checkCancellation()
            let index = offset + 1
            let title = sequence.displayTitle(clip)
            let stem = expandedFilenameStem(pattern: pattern, index: index, title: title, source: sourceStem)
            let file = names.allocate(targetFolder.appending(path: "\(stem).\(ext)"))

            guard clip.start.isFinite, clip.end.isFinite, clip.end > clip.start,
                  clip.start >= 0, clip.start < sourceDuration.seconds else {
                prepared.append(PreparedClip(
                    planned: PlannedClip(id: clip.id, index: index, title: title,
                                         start: clip.start, end: clip.end, duration: 0, file: file,
                                         problem: "This clip’s range is outside the film."),
                    grade: nil
                ))
                continue
            }

            let startTime = TimelineEdits.roundedTime(clip.start)
            let endTime = min(sourceDuration, TimelineEdits.roundedTime(clip.end))
            let overlapsVisible = oldSegments.contains { segment in
                segment.kind == .clip && segment.sourceStartTime < endTime && segment.sourceEndTime > startTime
            }
            guard startTime < endTime, overlapsVisible else {
                prepared.append(PreparedClip(
                    planned: PlannedClip(id: clip.id, index: index, title: title,
                                         start: clip.start, end: clip.end, duration: 0, file: file,
                                         problem: "This clip was cut out of the edited film."),
                    grade: nil
                ))
                continue
            }

            var clipGrade = grade
            let changed = clipGrade.timeline.keepOnly(sourceRanges: [startTime..<endTime], sourceDuration: sourceDuration)
            if changed {
                TimelineEdits.syncShotGrades(&clipGrade.shotGrades, from: oldTimeline, to: clipGrade.timeline)
                clipGrade.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceDuration)
                // Re-solve stabilisation against this clip's trimmed time map when exporting.
                clipGrade.stabilisationSolution = nil
            }

            let clipSegments: [TimelineSegment]
            if clipGrade.timeline.hasRetimeEdits, let videoTrack {
                clipSegments = try await clipGrade.timeline.snappedSegments(sourceDuration: sourceDuration, track: videoTrack)
            } else {
                clipSegments = clipGrade.timeline.segments(sourceDuration: sourceDuration)
            }
            let rawDuration = clipSegments.last?.end ?? 0
            let exportedDuration = options.preset == "prototype" ? min(3.0, rawDuration) : rawDuration

            guard clipSegments.contains(where: { $0.kind == .clip }), exportedDuration > 0 else {
                prepared.append(PreparedClip(
                    planned: PlannedClip(id: clip.id, index: index, title: title,
                                         start: clip.start, end: clip.end, duration: 0, file: file,
                                         problem: "This clip was cut out of the edited film."),
                    grade: nil
                ))
                continue
            }

            prepared.append(PreparedClip(
                planned: PlannedClip(id: clip.id, index: index, title: title,
                                     start: clip.start, end: clip.end, duration: exportedDuration,
                                     file: file, problem: nil),
                grade: clipGrade
            ))
        }

        return prepared
    }

    private static func videoExtension(for film: URL, options: ClipExportOptions) throws -> String {
        if let reason = ProductionExport.incompatibilityReason(preset: options.preset, isVideo: true) {
            throw LuttyError.message(reason)
        }
        if options.preset == "poster-frame" {
            throw LuttyError.message("Poster Frame exports a still image. Choose a video preset for clip sequences.")
        }
        let extensions = try ProductionExport.outputExtensions(source: film, preset: options.preset, settings: options.settings)
        guard let ext = extensions.first(where: { videoExtensions.contains($0.lowercased()) }) else {
            throw LuttyError.message("Choose a video export preset for clip sequences.")
        }
        return ext.lowercased()
    }

    private static func stageFraction(_ stage: ProductionExport.Progress) -> Double {
        switch stage {
        case .analysing(let value): 0.15 * min(1, max(0, value))
        case .encoding(let value): 0.15 + 0.75 * min(1, max(0, value))
        case .finalizing: 0.95
        case .remuxing: 0.97
        case .retrying: 0.15
        }
    }

    // MARK: - Deterministic Filename Cleaning

    static func expandedFilenameStem(pattern: String, index: Int, title: String, source: String) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        var result = ""
        var cursor = pattern.startIndex
        while cursor < pattern.endIndex {
            if pattern[cursor] == "{",
               let close = pattern[cursor...].firstIndex(of: "}") {
                let token = String(pattern[pattern.index(after: cursor)..<close])
                if let replacement = expandToken(token, index: index, title: title, source: source, locale: locale) {
                    result.append(replacement)
                    cursor = pattern.index(after: close)
                    continue
                }
            }
            result.append(pattern[cursor])
            cursor = pattern.index(after: cursor)
        }
        return cleanFilenameStem(result, fallback: "Clip \(index)")
    }

    private static func expandToken(_ token: String, index: Int, title: String, source: String,
                                    locale: Locale) -> String? {
        switch token {
        case "index":
            return String(index)
        case "title":
            return title
        case "source":
            return source
        default:
            guard token.hasPrefix("index:0"), token.count >= 8 else { return nil }
            let widthText = String(token.dropFirst("index:0".count))
            guard let width = Int(widthText), (1...9).contains(width) else { return nil }
            return String(format: "%0\(width)d", locale: locale, index)
        }
    }

    static func cleanFilenameStem(_ raw: String, fallback: String) -> String {
        let forbidden: Set<Unicode.Scalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        var cleaned = ""
        var previousWasSpace = false
        for scalar in raw.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { continue }
            if forbidden.contains(scalar) {
                cleaned.append("-")
                previousWasSpace = false
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !previousWasSpace {
                    cleaned.append(" ")
                    previousWasSpace = true
                }
            } else {
                cleaned.unicodeScalars.append(scalar)
                previousWasSpace = false
            }
        }
        var trimmed = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Keep well inside APFS/HFS+ 255-byte component limits, leaving room for collision suffixes and extension.
        if trimmed.utf8.count > 200 {
            var truncated = ""
            for character in trimmed {
                if truncated.utf8.count + String(character).utf8.count > 200 { break }
                truncated.append(character)
            }
            trimmed = truncated.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        }
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return fallback
        }
        return trimmed
    }
}
