@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import Darwin
import Foundation
import LuttyFoundation

public struct PlannedClip: Codable, Equatable, Identifiable, Sendable {
    /// The clip's ID.
    public var id: UUID
    /// 1-based position among included clips.
    public var index: Int
    public var title: String
    public var shape: ClipShape
    public var start: Double
    public var end: Double
    /// Exported duration in seconds, after the film's own cuts and speed changes.
    public var duration: Double
    public var file: URL
    /// Planned `.srt` caption sidecar beside `file`, when captions are enabled and this clip has spoken cues.
    public var captionsFile: URL?
    /// Note when captions are enabled but no `.srt` will be written for this clip (e.g. no spoken words).
    public var captionsNote: String?
    /// Why it can't be exported, such as being cut out of the edited film or a preset that cannot make this shape.
    public var problem: String?

    /// Unique key across multiple shapes of the same clip.
    public var planKey: String { "\(id.uuidString)-\(shape.rawValue)" }

    private enum CodingKeys: String, CodingKey {
        case id, index, title, shape, start, end, duration, file, captionsFile, captionsNote, problem
    }

    public init(
        id: UUID,
        index: Int,
        title: String,
        shape: ClipShape = .original,
        start: Double,
        end: Double,
        duration: Double,
        file: URL,
        captionsFile: URL? = nil,
        captionsNote: String? = nil,
        problem: String? = nil
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.shape = shape
        self.start = start
        self.end = end
        self.duration = duration
        self.file = file
        self.captionsFile = captionsFile
        self.captionsNote = captionsNote
        self.problem = problem
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        index = try container.decode(Int.self, forKey: .index)
        title = try container.decode(String.self, forKey: .title)
        shape = try container.decodeIfPresent(ClipShape.self, forKey: .shape) ?? .original
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        duration = try container.decode(Double.self, forKey: .duration)
        file = try container.decode(URL.self, forKey: .file)
        captionsFile = try container.decodeIfPresent(URL.self, forKey: .captionsFile)
        captionsNote = try container.decodeIfPresent(String.self, forKey: .captionsNote)
        problem = try container.decodeIfPresent(String.self, forKey: .problem)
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
        public var shape: ClipShape
        public var reason: String

        private enum CodingKeys: String, CodingKey {
            case id, title, shape, reason
        }

        public init(id: UUID, title: String, shape: ClipShape = .original, reason: String) {
            self.id = id
            self.title = title
            self.shape = shape
            self.reason = reason
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            title = try container.decode(String.self, forKey: .title)
            shape = try container.decodeIfPresent(ClipShape.self, forKey: .shape) ?? .original
            reason = try container.decode(String.self, forKey: .reason)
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
    private enum ShapeRoute: Sendable {
        case supported(aspect: String, settings: [String: String], cropToShape: Bool)
        case incompatible(reason: String)
    }

    private struct PreparedClip: Sendable {
        var planned: PlannedClip
        var grade: Grade?
        var aspect: String
        var settings: [String: String]
        var srtText: String?
    }

    /// Collision-safe allocator that can reserve a video file alone or a `(video, srt)` pair sharing one stem.
    private struct OutputNameAllocator {
        private var reserved: Set<String> = []
        private var nextSuffix: [String: Int] = [:]
        private var directories: [String: (path: String, caseSensitive: Bool)] = [:]

        mutating func allocate(in folder: URL, stem: String, videoExt: String, withSRT: Bool) -> (video: URL, srt: URL?) {
            let baseVideo = folder.appending(path: "\(stem).\(videoExt)")
            let baseKey = key(for: baseVideo)
            var suffix = nextSuffix[baseKey] ?? 0
            while true {
                let candidateStem = suffix == 0 ? stem : "\(stem)-\(suffix)"
                let videoURL = folder.appending(path: "\(candidateStem).\(videoExt)")
                let videoKey = suffix == 0 ? baseKey : key(for: videoURL)
                let srtURL = withSRT ? folder.appending(path: "\(candidateStem).srt") : nil
                let srtKey = srtURL.map { key(for: $0) }
                suffix += 1

                var videoStat = stat()
                guard !reserved.contains(videoKey), lstat(videoURL.path, &videoStat) != 0 else { continue }
                if let srtURL, let srtKey {
                    var srtStat = stat()
                    guard !reserved.contains(srtKey), lstat(srtURL.path, &srtStat) != 0 else { continue }
                    reserved.insert(srtKey)
                }
                reserved.insert(videoKey)
                nextSuffix[baseKey] = suffix
                return (videoURL, srtURL)
            }
        }

        private mutating func key(for url: URL) -> String {
            let parent = url.deletingLastPathComponent()
            let directory: (path: String, caseSensitive: Bool)
            if let cached = directories[parent.path] {
                directory = cached
            } else {
                var ancestor = parent.standardizedFileURL
                var missingComponents: [String] = []
                while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
                    missingComponents.append(ancestor.lastPathComponent)
                    ancestor.deleteLastPathComponent()
                }
                let values = try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                var resolved = ancestor.resolvingSymlinksInPath()
                for component in missingComponents.reversed() {
                    resolved.appendPathComponent(component, isDirectory: true)
                }
                directory = (resolved.path, values?.volumeSupportsCaseSensitiveNames ?? false)
                directories[parent.path] = directory
            }
            let path = directory.path + "/" + url.lastPathComponent
            return directory.caseSensitive
                ? path
                : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    private static let videoExtensions: Set<String> = ["mp4", "mov", "mkv"]

    public static func plan(_ sequence: ClipSequence, grade: Grade, to folder: URL,
                            options: ClipExportOptions) async throws -> [PlannedClip] {
        try await prepare(sequence, grade: grade, to: folder, options: options).map(\.planned)
    }

    /// One file that fails doesn't stop the rest. Cancelling keeps finished files and leaves no partial file.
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
                failed.append(ClipExportResult.Failure(
                    id: item.planned.id, title: item.planned.title, shape: item.planned.shape, reason: problem
                ))
                done += 1
                await progress?(done, total, Double(done) / Double(total))
                continue
            }
            guard let clipGrade = item.grade else {
                failed.append(ClipExportResult.Failure(
                    id: item.planned.id, title: item.planned.title, shape: item.planned.shape,
                    reason: "This clip could not be prepared for export."
                ))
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
                    aspect: item.aspect,
                    includeLocation: false,
                    settings: item.settings,
                    progress: forwardProgress
                )
                var completed = item.planned
                if let captionsURL = item.planned.captionsFile, let srtText = item.srtText {
                    do {
                        try ClipCaptions.writeSRT(srtText, to: captionsURL)
                    } catch {
                        completed.captionsFile = nil
                        failed.append(ClipExportResult.Failure(
                            id: item.planned.id,
                            title: item.planned.title,
                            shape: item.planned.shape,
                            reason: "Video saved, but captions could not be written: \(error.localizedDescription)"
                        ))
                    }
                }
                saved.append(completed)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                failed.append(ClipExportResult.Failure(
                    id: item.planned.id, title: item.planned.title, shape: item.planned.shape,
                    reason: error.localizedDescription
                ))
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
        let videoTrack = try await asset.loadTracks(withMediaType: .video).first
        let sourceBounds: CGRect?
        if let videoTrack {
            let (naturalSize, preferredTransform) = try await videoTrack.load(.naturalSize, .preferredTransform)
            let bounds = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform).bounds
            sourceBounds = (bounds.width > 0 && bounds.height > 0) ? bounds : nil
        } else {
            sourceBounds = nil
        }

        let sourceCues: [FrameCue]?
        if sequence.captions {
            sourceCues = try await ClipCaptions.loadCues(for: film, track: sequence.captionTrack).cues
        } else {
            sourceCues = nil
        }

        let shapes = ClipShape.normalized(sequence.shapes)
        let shapeRoutes = Dictionary(uniqueKeysWithValues: shapes.map { ($0, resolveShapeRoute($0, options: options)) })
        let oldTimeline = grade.timeline
        let oldSegments = oldTimeline.segments(sourceDuration: sourceDuration)
        let sourceStem = film.deletingPathExtension().lastPathComponent
        let pattern = sequence.namePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ClipSequence.defaultNamePattern : sequence.namePattern
        let patternHasShapeToken = pattern.contains("{shape}")
        let targetFolder = folder.standardizedFileURL

        var names = OutputNameAllocator()
        var prepared: [PreparedClip] = []
        let included = sequence.clips.filter(\.isIncluded)
        prepared.reserveCapacity(included.count * shapes.count)

        for (offset, clip) in included.enumerated() {
            try Task.checkCancellation()
            let index = offset + 1
            let title = sequence.displayTitle(clip)

            var clipProblem: String?
            var baseClipGrade: Grade?
            var exportedDuration = 0.0
            var clipSRT: String?
            var clipCaptionsNote: String?

            if !(clip.start.isFinite && clip.end.isFinite && clip.end > clip.start
                 && clip.start >= 0 && clip.start < sourceDuration.seconds) {
                clipProblem = "This clip’s range is outside the film."
            } else {
                let startTime = TimelineEdits.roundedTime(clip.start)
                let endTime = min(sourceDuration, TimelineEdits.roundedTime(clip.end))
                let overlapsVisible = oldSegments.contains { segment in
                    segment.kind == .clip && segment.sourceStartTime < endTime && segment.sourceEndTime > startTime
                }
                if !(startTime < endTime && overlapsVisible) {
                    clipProblem = "This clip was cut out of the edited film."
                } else {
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
                    exportedDuration = options.preset == "prototype" ? min(3.0, rawDuration) : rawDuration

                    if clipSegments.contains(where: { $0.kind == .clip }), exportedDuration > 0 {
                        baseClipGrade = clipGrade
                        if let sourceCues {
                            let clipTimeMap = TimelineTimeMap(
                                segments: clipSegments,
                                sourceDuration: sourceDuration,
                                conformedFrameRate: clipGrade.timeline.conformedFrameRate
                            )
                            let cutCues = ClipCaptions.cut(cues: sourceCues, using: clipTimeMap, maxDuration: exportedDuration)
                            if !cutCues.isEmpty {
                                clipSRT = ClipCaptions.formatSRT(cutCues)
                            } else {
                                clipCaptionsNote = "No captions in this clip."
                            }
                        }
                    } else {
                        clipProblem = "This clip was cut out of the edited film."
                    }
                }
            }

            for shape in shapes {
                try Task.checkCancellation()
                let stem = expandedFilenameStem(
                    pattern: pattern,
                    index: index,
                    title: title,
                    source: sourceStem,
                    shape: shape,
                    appendShapeSuffix: shapes.count > 1 && !patternHasShapeToken
                )
                let route = shapeRoutes[shape] ?? .incompatible(reason: "This preset can’t make a \(shape.title) clip.")

                let rowProblem: String?
                let aspect: String
                let settings: [String: String]
                let cropToShape: Bool
                if let clipProblem {
                    rowProblem = clipProblem
                    aspect = "keep"
                    settings = options.settings
                    cropToShape = false
                } else {
                    switch route {
                    case let .supported(resolvedAspect, resolvedSettings, needsShapeCrop):
                        rowProblem = nil
                        aspect = resolvedAspect
                        settings = resolvedSettings
                        cropToShape = needsShapeCrop
                    case let .incompatible(reason):
                        rowProblem = reason
                        aspect = "keep"
                        settings = options.settings
                        cropToShape = false
                    }
                }

                let wantsSRT = rowProblem == nil && clipSRT != nil
                let allocated = names.allocate(in: targetFolder, stem: stem, videoExt: ext, withSRT: wantsSRT)

                let finalGrade: Grade?
                if rowProblem == nil, let baseClipGrade {
                    if cropToShape {
                        finalGrade = applyShapeCrop(shape, to: baseClipGrade, bounds: sourceBounds)
                    } else {
                        finalGrade = baseClipGrade
                    }
                } else {
                    finalGrade = nil
                }

                prepared.append(PreparedClip(
                    planned: PlannedClip(
                        id: clip.id,
                        index: index,
                        title: title,
                        shape: shape,
                        start: clip.start,
                        end: clip.end,
                        duration: rowProblem == nil ? exportedDuration : 0,
                        file: allocated.video,
                        captionsFile: allocated.srt,
                        captionsNote: rowProblem == nil ? clipCaptionsNote : nil,
                        problem: rowProblem
                    ),
                    grade: finalGrade,
                    aspect: aspect,
                    settings: settings,
                    srtText: wantsSRT ? clipSRT : nil
                ))
            }
        }

        return prepared
    }

    private static func resolveShapeRoute(_ shape: ClipShape, options: ClipExportOptions) -> ShapeRoute {
        guard shape != .original, let targetRatio = shape.ratio, let aspectText = shape.aspectString else {
            return .supported(aspect: "keep", settings: options.settings, cropToShape: false)
        }

        let baseID: String
        let presetTitle: String
        let savedSettings: [String: String]
        if options.preset.hasPrefix(UserExportPreset.idPrefix),
           let saved = UserExportPresetStore.shared.preset(id: options.preset) {
            baseID = saved.basePreset
            presetTitle = saved.name
            savedSettings = saved.settings
        } else {
            baseID = options.preset
            presetTitle = ExportPresetCatalog.definition(for: baseID)?.title ?? options.preset
            savedSettings = [:]
        }

        if baseID == "custom-video" || baseID == "custom" {
            if let lockedRaw = savedSettings["aspect"],
               !["original", "free"].contains(lockedRaw.lowercased()),
               let lockedRatio = FrameCrop.parseRatio(lockedRaw),
               abs(lockedRatio - targetRatio) / max(lockedRatio, targetRatio) > 0.02 {
                return .incompatible(reason: "\(presetTitle) exports \(lockedRaw) only and can’t make a \(shape.title) clip.")
            }
            var merged = options.settings
            merged["aspect"] = aspectText
            return .supported(aspect: "set", settings: merged, cropToShape: false)
        }

        if let definition = ExportPresetCatalog.definition(for: baseID),
           let presetRatio = definition.targetAspectRatio {
            if abs(presetRatio - targetRatio) / max(presetRatio, targetRatio) <= 0.02 {
                return .supported(aspect: "set", settings: options.settings, cropToShape: false)
            }
            return .incompatible(
                reason: "\(presetTitle) exports \(definition.aspect) only and can’t make a \(shape.title) clip."
            )
        }

        // Source-shaped video presets (Original, High-def video, WhatsApp, Prototype) match the clip's crop.
        return .supported(aspect: "keep", settings: options.settings, cropToShape: true)
    }

    /// Mirrors `ProductionExport.Configuration.resolve` aspect trimming for source-shaped presets:
    /// prefers a saved crop variant matching `shape`, otherwise centre-trims the film's own crop.
    private static func applyShapeCrop(_ shape: ClipShape, to grade: Grade, bounds: CGRect?) -> Grade {
        guard let targetAspect = shape.ratio else { return grade }
        guard let bounds, bounds.width > 0, bounds.height > 0 else {
            var shaped = grade
            shaped.crop = shape.frameCrop
            shaped.customCropRatio = nil
            shaped.cropRectangle = nil
            return shaped
        }
        let framing = grade.framing(in: bounds)
        let canvas = framing.canvas
        guard canvas.width > 0, canvas.height > 0 else { return grade }

        var trims = true
        var crop = grade.cropBounds(in: bounds)
        if let variant = grade.cropVariant(matchingAspect: targetAspect) {
            let saved = framing.pixels(framing.fit(variant))
            let drift = abs(saved.width / saved.height - targetAspect) / targetAspect
            if drift <= 0.1 {
                crop = saved
                trims = drift > 0.005
            }
        }
        if trims {
            let width = max(1, min(crop.width, crop.height * targetAspect).rounded(.down))
            let height = max(1, min(crop.height, crop.width / targetAspect).rounded(.down))
            crop = CGRect(
                x: (crop.midX - width / 2).rounded(.down),
                y: (crop.midY - height / 2).rounded(.down),
                width: width,
                height: height
            )
        }
        let x = min(1, max(0, (crop.minX - canvas.minX) / canvas.width))
        let y = min(1, max(0, (crop.minY - canvas.minY) / canvas.height))
        let w = min(1 - x, max(1e-6, crop.width / canvas.width))
        let h = min(1 - y, max(1e-6, crop.height / canvas.height))
        var shaped = grade
        shaped.crop = shape.frameCrop
        shaped.customCropRatio = nil
        shaped.cropRectangle = CGRect(x: x, y: y, width: w, height: h)
        return shaped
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

    static func expandedFilenameStem(
        pattern: String,
        index: Int,
        title: String,
        source: String,
        shape: ClipShape = .original,
        appendShapeSuffix: Bool = false
    ) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        var result = ""
        var cursor = pattern.startIndex
        while cursor < pattern.endIndex {
            if pattern[cursor] == "{",
               let close = pattern[cursor...].firstIndex(of: "}") {
                let token = String(pattern[pattern.index(after: cursor)..<close])
                if let replacement = expandToken(token, index: index, title: title, source: source, shape: shape, locale: locale) {
                    result.append(replacement)
                    cursor = pattern.index(after: close)
                    continue
                }
            }
            result.append(pattern[cursor])
            cursor = pattern.index(after: cursor)
        }
        if appendShapeSuffix {
            result.append(" (\(shape.rawValue))")
        }
        let fallback = appendShapeSuffix ? "Clip \(index) (\(shape.rawValue))" : "Clip \(index)"
        return cleanFilenameStem(result, fallback: fallback)
    }

    private static func expandToken(_ token: String, index: Int, title: String, source: String, shape: ClipShape,
                                    locale: Locale) -> String? {
        switch token {
        case "index":
            return String(index)
        case "title":
            return title
        case "source":
            return source
        case "shape":
            return shape.rawValue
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
