import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// One file in a Photo & Video export scope, reduced to what plan summaries need.
public struct ProjectExportScopedFile: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var isVideo: Bool

    public init(name: String, isVideo: Bool) {
        self.name = name
        self.isVideo = isVideo
    }
}

/// Pure projection of what exporting the active project will do: button title, consequence line,
/// destination, example filename and any blocking reason. The app's pinned Export header and the CLI's
/// `project export --plan` both render this one value, so they can never disagree (Plan 103).
public struct ProjectExportPlan: Codable, Equatable, Sendable {
    public var kind: ProjectKind
    public var actionTitle: String
    public var consequenceLine: String
    public var destinationLabel: String
    public var exampleFilename: String?
    public var blockedReason: String?
    public var blockedFixSectionID: String?
    public var targetCount: Int
    public var photoCount: Int
    public var videoCount: Int
    /// Whether the exported files keep the place each photo or video was taken, when the source records one.
    public var includesLocation: Bool

    public init(
        kind: ProjectKind,
        actionTitle: String,
        consequenceLine: String,
        destinationLabel: String,
        exampleFilename: String? = nil,
        blockedReason: String? = nil,
        blockedFixSectionID: String? = nil,
        targetCount: Int = 0,
        photoCount: Int = 0,
        videoCount: Int = 0,
        includesLocation: Bool = false
    ) {
        self.kind = kind
        self.actionTitle = actionTitle
        self.consequenceLine = consequenceLine
        self.destinationLabel = destinationLabel
        self.exampleFilename = exampleFilename
        self.blockedReason = blockedReason
        self.blockedFixSectionID = blockedFixSectionID
        self.targetCount = targetCount
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.includesLocation = includesLocation
    }

    /// Whether the export can run right now.
    public var isBlocked: Bool { blockedReason != nil }

    // MARK: - Destination resolution

    /// Filesystem-safe form of a project name for use in export folder, package, and filename stems.
    package static func sanitisedStem(_ name: String, fallback: String = "Untitled") -> String {
        let replaced = name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.map {
            ($0 == "/" || $0 == ":") ? Character("-") : Character($0)
        }
        let result = String(replaced)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
        return result.isEmpty ? fallback : String(result.prefix(120))
    }

    /// Sanitised filename stem from an optional custom stem, falling back to the project name.
    static func resolvedStem(customStem: String?, fallbackName: String) -> String {
        if let customStem {
            let trimmed = customStem.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return sanitisedStem(trimmed) }
        }
        return sanitisedStem(fallbackName)
    }

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Documents")
    }

    /// Folder exports will be written to. Saved projects default to `Exports/<Project Name>/` beside the
    /// package; scratch projects keep the long-standing `export/` behaviour beside the opened files (or
    /// `Documents/export/` for bundled examples, whose folder may be read-only).
    public static func resolveDestinationURL(
        configuration: ProjectExportConfiguration,
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        firstSourceURL: URL?,
        isBundledExample: Bool
    ) -> URL {
        switch configuration.destination {
        case .customFolder(let folder):
            return URL(fileURLWithPath: folder.absolutePath)
        case .besideSource:
            if let firstSourceURL {
                return firstSourceURL.deletingLastPathComponent().appending(path: "export")
            }
            return projectExportsFolderURL(projectName: projectName, packageURL: packageURL)
        case .projectExportsFolder:
            if isScratch {
                if isBundledExample {
                    return documentsURL.appending(path: "export")
                }
                if let firstSourceURL {
                    return firstSourceURL.deletingLastPathComponent().appending(path: "export")
                }
                return documentsURL.appending(path: "export")
            }
            return projectExportsFolderURL(projectName: projectName, packageURL: packageURL)
        }
    }

    private static func projectExportsFolderURL(projectName: String, packageURL: URL?) -> URL {
        let base = packageURL?.deletingLastPathComponent() ?? documentsURL
        return base.appending(path: "Exports").appending(path: sanitisedStem(projectName))
    }

    /// Short user-facing destination label matching `resolveDestinationURL`, for consequence lines.
    public static func resolveDestinationLabel(
        configuration: ProjectExportConfiguration,
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        isBundledExample: Bool
    ) -> String {
        switch configuration.destination {
        case .customFolder(let folder):
            let name = URL(fileURLWithPath: folder.absolutePath).lastPathComponent
            return name.isEmpty ? folder.absolutePath : "\(name)/"
        case .besideSource:
            return "export/ beside each source"
        case .projectExportsFolder:
            if isScratch {
                return isBundledExample ? "Documents/export/" : "export/"
            }
            return "Exports/\(sanitisedStem(projectName))/"
        }
    }

    /// Carousel folder destination matching `configuration.destination` (Plan 114 §2.5).
    /// Saved projects use `Exports/<Project>/<Project>-carousel/`; scratch uses `export-carousel/`.
    public static func resolveCarouselDestinationURL(
        configuration: ProjectExportConfiguration,
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        firstSourceURL: URL?,
        isBundledExample: Bool
    ) -> URL {
        let stem = sanitisedStem(projectName)
        switch configuration.destination {
        case .customFolder(let folder):
            return URL(fileURLWithPath: folder.absolutePath, isDirectory: true)
        case .besideSource:
            if let firstSourceURL {
                return firstSourceURL.deletingLastPathComponent().appending(path: "export-carousel", directoryHint: .isDirectory)
            }
            return projectExportsFolderURL(projectName: projectName, packageURL: packageURL)
                .appending(path: "\(stem)-carousel", directoryHint: .isDirectory)
        case .projectExportsFolder:
            if isScratch {
                if isBundledExample {
                    return documentsURL.appending(path: "export-carousel", directoryHint: .isDirectory)
                }
                if let firstSourceURL {
                    return firstSourceURL.deletingLastPathComponent().appending(path: "export-carousel", directoryHint: .isDirectory)
                }
                return documentsURL.appending(path: "export-carousel", directoryHint: .isDirectory)
            }
            return projectExportsFolderURL(projectName: projectName, packageURL: packageURL)
                .appending(path: "\(stem)-carousel", directoryHint: .isDirectory)
        }
    }

    /// Short user-facing carousel destination label matching `resolveCarouselDestinationURL`.
    public static func resolveCarouselDestinationLabel(
        configuration: ProjectExportConfiguration,
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        isBundledExample: Bool
    ) -> String {
        let stem = sanitisedStem(projectName)
        switch configuration.destination {
        case .customFolder(let folder):
            let name = URL(fileURLWithPath: folder.absolutePath).lastPathComponent
            return name.isEmpty ? folder.absolutePath : "\(name)/"
        case .besideSource:
            return "export-carousel/ beside source"
        case .projectExportsFolder:
            if isScratch {
                return isBundledExample ? "Documents/export-carousel/" : "export-carousel/"
            }
            return "Exports/\(stem)/\(stem)-carousel/"
        }
    }

    // MARK: - Per-kind plans

    /// Formats whole seconds as `m:ss` (or `h:mm:ss` past an hour) for consequence lines.
    static func formattedDuration(seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        let paddedMinutes = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        let paddedSeconds = remainder < 10 ? "0\(remainder)" : "\(remainder)"
        if hours > 0 {
            return "\(hours):\(paddedMinutes):\(paddedSeconds)"
        }
        return "\(minutes):\(paddedSeconds)"
    }

    /// Why a carousel of one file can't be exported. A split panorama makes its slides from one photo, so it can.
    public static let carouselNeedsMoreFiles = "A carousel needs at least 2 files. Add at least one more."

    /// How an export summary says that location is kept. Nothing is said when it is left out.
    public static let includesLocationNote = "Includes location"

    /// Export plan for a Photo & Video project across presets, carousel and export-set modes, including
    /// the split Photo → / Video → summary for mixed scopes (Plan 103 §3.1).
    public static func resolveMediaEdit(
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        config: ProjectExportConfiguration,
        scopedFiles: [ProjectExportScopedFile],
        currentFileName: String?,
        exportSetName: String?,
        exportSetOutputCount: Int,
        photoPresetTitle: String,
        videoPresetTitle: String,
        activePresetTitle: String,
        isBundledExample: Bool = false,
        exportSetIncludesLocation: Bool? = nil,
        carouselOrderTitle: String? = nil
    ) -> ProjectExportPlan {
        let destination: String
        if config.mediaEdit.mode == .carousel {
            destination = resolveCarouselDestinationLabel(
                configuration: config, projectName: projectName, packageURL: packageURL,
                isScratch: isScratch, isBundledExample: isBundledExample
            )
        } else {
            destination = resolveDestinationLabel(
                configuration: config, projectName: projectName, packageURL: packageURL,
                isScratch: isScratch, isBundledExample: isBundledExample
            )
        }
        let photoCount = scopedFiles.count(where: { !$0.isVideo })
        let videoCount = scopedFiles.count(where: { $0.isVideo })
        let targetCount = scopedFiles.count

        guard targetCount > 0 else {
            return ProjectExportPlan(
                kind: .mediaEdit,
                actionTitle: "Export",
                consequenceLine: "No files in scope · → \(destination)",
                destinationLabel: destination,
                blockedReason: "Select at least one photo or clip to export.",
                blockedFixSectionID: "media"
            )
        }

        let settings = config.mediaEdit
        // Leaving out all metadata removes location from photos too; videos only have the location switch.
        let projectIncludesLocation = !settings.stripGPS && (settings.includeMetadata || videoCount > 0)
        let includesLocation = settings.mode == .exportSet
            ? exportSetIncludesLocation ?? projectIncludesLocation
            : projectIncludesLocation
        let locationNote = includesLocation ? "\(includesLocationNote) · " : ""
        switch settings.mode {
        case .carousel:
            // The order the slides will really have. A caller that knows it says so: the saved flag can ask for the
            // grid's order when no grid order has been made.
            let order = carouselOrderTitle ?? (settings.carouselUseGridOrder ? "Profile Grid order" : "Library order")
            return ProjectExportPlan(
                kind: .mediaEdit,
                actionTitle: "Export Carousel (\(targetCount) \(targetCount == 1 ? "Slide" : "Slides"))",
                consequenceLine: "\(settings.carouselFrame) · \(order) · \(locationNote)→ \(destination)",
                destinationLabel: destination,
                exampleFilename: currentFileName ?? scopedFiles.first?.name,
                blockedReason: targetCount < 2 ? carouselNeedsMoreFiles : nil,
                blockedFixSectionID: targetCount < 2 ? "media" : nil,
                targetCount: targetCount,
                photoCount: photoCount,
                videoCount: videoCount,
                includesLocation: includesLocation
            )
        case .exportSet:
            let outputs = max(exportSetOutputCount, 0)
            let trimmedSetName = exportSetName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = trimmedSetName.isEmpty ? "Export Set" : trimmedSetName
            let fileWord = targetCount == 1 ? "file" : "files"
            return ProjectExportPlan(
                kind: .mediaEdit,
                actionTitle: "Export Set (\(outputs) \(outputs == 1 ? "Output" : "Outputs"))",
                consequenceLine: "\(label) · \(targetCount) \(fileWord) · \(locationNote)→ \(destination)",
                destinationLabel: destination,
                exampleFilename: currentFileName ?? scopedFiles.first?.name,
                blockedReason: outputs == 0 ? "Choose an export set with at least one output." : nil,
                blockedFixSectionID: outputs == 0 ? "export" : nil,
                targetCount: targetCount,
                photoCount: photoCount,
                videoCount: videoCount,
                includesLocation: includesLocation
            )
        case .presets:
            if targetCount == 1 {
                let name = currentFileName ?? scopedFiles[0].name
                return ProjectExportPlan(
                    kind: .mediaEdit,
                    actionTitle: "Export",
                    consequenceLine: "\(name) · \(activePresetTitle) · \(locationNote)→ \(destination)",
                    destinationLabel: destination,
                    exampleFilename: name,
                    targetCount: 1,
                    photoCount: photoCount,
                    videoCount: videoCount,
                    includesLocation: includesLocation
                )
            }
            let summary: String
            if photoCount > 0, videoCount > 0 {
                let photoWord = photoCount == 1 ? "photo" : "photos"
                let videoWord = videoCount == 1 ? "video" : "videos"
                summary = "\(photoCount) \(photoWord) → \(photoPresetTitle) · \(videoCount) \(videoWord) → \(videoPresetTitle)"
            } else if videoCount > 0 {
                summary = "\(videoCount) videos → \(videoPresetTitle)"
            } else {
                summary = "\(photoCount) photos → \(photoPresetTitle)"
            }
            return ProjectExportPlan(
                kind: .mediaEdit,
                actionTitle: "Export \(targetCount) Files",
                consequenceLine: "\(summary) · \(locationNote)→ \(destination)",
                destinationLabel: destination,
                exampleFilename: currentFileName ?? scopedFiles.first?.name,
                targetCount: targetCount,
                photoCount: photoCount,
                videoCount: videoCount,
                includesLocation: includesLocation
            )
        }
    }

    /// Export plan for a Reel project: one finished Reel movie (Plan 103 §3.2).
    public static func resolveReel(
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        config: ProjectExportConfiguration,
        shotCount: Int,
        durationSeconds: Double,
        resolutionLabel: String,
        fpsLabel: String,
        codecLabel: String,
        dynamicRangeLabel: String,
        hasFailedItems: Bool,
        isBundledExample: Bool = false
    ) -> ProjectExportPlan {
        let destination = resolveDestinationLabel(
            configuration: config, projectName: projectName, packageURL: packageURL,
            isScratch: isScratch, isBundledExample: isBundledExample
        )
        let stem = resolvedStem(customStem: config.reel.filenameStem, fallbackName: projectName)
        let filename = "\(stem).mp4"
        let blockedReason: String?
        if shotCount <= 0 {
            blockedReason = "Add at least one photo or clip — Open Reel"
        } else if hasFailedItems {
            blockedReason = "Fix unreadable clip — Open Reel"
        } else {
            blockedReason = nil
        }
        let duration = formattedDuration(seconds: durationSeconds)
        let shotWord = shotCount == 1 ? "shot" : "shots"
        return ProjectExportPlan(
            kind: .reel,
            actionTitle: "Export Reel",
            consequenceLine: "\(filename) · \(resolutionLabel) · \(fpsLabel) · \(codecLabel) \(dynamicRangeLabel) · \(duration) (\(max(shotCount, 0)) \(shotWord)) · → \(destination)",
            destinationLabel: destination,
            exampleFilename: filename,
            blockedReason: blockedReason,
            blockedFixSectionID: blockedReason == nil ? nil : "unify",
            targetCount: max(shotCount, 0)
        )
    }

    /// Export plan for a Talk & Composite project: one Composite programme movie (Plan 103 §3.3).
    public static func resolveComposite(
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        config: ProjectExportConfiguration,
        sceneCount: Int,
        sourceCount: Int,
        durationSeconds: Double,
        resolutionLabel: String,
        fpsLabel: String,
        codecLabel: String,
        containerExtension: String,
        dynamicRangeLabel: String,
        missingSourceCount: Int,
        isBundledExample: Bool = false,
        privacyBlockedReason: String? = nil
    ) -> ProjectExportPlan {
        let destination = resolveDestinationLabel(
            configuration: config, projectName: projectName, packageURL: packageURL,
            isScratch: isScratch, isBundledExample: isBundledExample
        )
        let stem = resolvedStem(customStem: config.composite.filenameStem, fallbackName: projectName)
        let ext = containerExtension.hasPrefix(".") ? String(containerExtension.dropFirst()) : containerExtension
        let filename = ext.isEmpty ? stem : "\(stem).\(ext)"
        let blockedReason: String?
        if sourceCount <= 0 {
            blockedReason = "Add at least one source — Open Sources"
        } else if missingSourceCount == 1 {
            blockedReason = "Missing source file — Open Sources"
        } else if missingSourceCount > 1 {
            blockedReason = "\(missingSourceCount) missing source files — Open Sources"
        } else if let privacyBlockedReason, !privacyBlockedReason.isEmpty {
            blockedReason = privacyBlockedReason
        } else {
            blockedReason = nil
        }
        let duration = formattedDuration(seconds: durationSeconds)
        let sceneWord = sceneCount == 1 ? "scene" : "scenes"
        return ProjectExportPlan(
            kind: .composite,
            actionTitle: "Export Composite",
            consequenceLine: "\(filename) · \(resolutionLabel) · \(fpsLabel) · \(codecLabel) \(dynamicRangeLabel) · \(duration) (\(max(sceneCount, 0)) \(sceneWord)) · → \(destination)",
            destinationLabel: destination,
            exampleFilename: filename,
            blockedReason: blockedReason,
            blockedFixSectionID: blockedReason == nil ? nil : "composite",
            targetCount: max(sourceCount, 0)
        )
    }

    /// Plan for a Live Stream project, whose deliverable is the On Air programme feed rather than a
    /// file (Plan 103 §3.4). Recorded takes can spawn a Talk & Composite project.
    public static func resolveStream(
        projectName: String,
        recordedTakeCount: Int
    ) -> ProjectExportPlan {
        let takes = max(recordedTakeCount, 0)
        let consequence = takes > 0
            ? "\(projectName) · live programme feed · \(takes) recorded \(takes == 1 ? "take" : "takes") ready to open in a Talk & Composite project"
            : "\(projectName) · live programme feed — no file export"
        return ProjectExportPlan(
            kind: .stream,
            actionTitle: "Go On Air",
            consequenceLine: consequence,
            destinationLabel: "Virtual display (On Air)",
            targetCount: takes
        )
    }
}
