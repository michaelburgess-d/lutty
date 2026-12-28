import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

/// Resolved look choice for a prepared arrival draft.
public enum ArrivalLookChoice: Equatable, Sendable {
    case asShot
    case stock(rawValue: String, title: String)
    case file(url: URL, title: String)
    case missing(String)

    public var cliName: String? {
        switch self {
        case .asShot: "none"
        case .stock(let rawValue, _): rawValue
        case .file(let url, _): url.path
        case .missing: nil
        }
    }

    public var missingReason: String? {
        if case .missing(let reason) = self { return reason }
        return nil
    }
}

/// Resolved export destination for a prepared arrival draft.
public enum ArrivalTargetChoice: Equatable, Sendable {
    case preset(id: String, title: String, rawName: String, fillsFrame: Bool)
    case missing(String)

    public var rawName: String? {
        if case .preset(_, _, let rawName, _) = self { return rawName }
        return nil
    }

    public var displayTitle: String? {
        if case .preset(_, let title, _, _) = self { return title }
        return nil
    }

    public var missingReason: String? {
        if case .missing(let reason) = self { return reason }
        return nil
    }
}

/// Summary returned by `ArrivalDraftMaker.createDraft(...)`.
public struct PreparedArrivalDraft: Equatable, Sendable {
    public var projectID: UUID
    public var name: String
    public var packageURL: URL
    public var asked: String
    public var decided: String
    public var ready: Bool
    public var look: String?
    public var target: String?
    public var missing: [String]

    public init(
        projectID: UUID, name: String, packageURL: URL, asked: String, decided: String,
        ready: Bool, look: String? = nil, target: String? = nil, missing: [String] = []
    ) {
        self.projectID = projectID; self.name = name; self.packageURL = packageURL.standardizedFileURL
        self.asked = asked; self.decided = decided; self.ready = ready
        self.look = look; self.target = target; self.missing = missing
    }
}

/// Creates a Photo & Video draft for arriving photos using `ProjectDraftStore.create`,
/// applying the remembered look and destination from the Camera page (or explicit CLI overrides).
public enum ArrivalDraftMaker: Sendable {
    public static let appBundleIdentifier = "com.michaelburgess-d.lutty"
    public static let rememberedLookDefaultsKey = "LuttyCameraDeskLook.v1"
    public static let rememberedDestinationDefaultsKey = "LuttyCameraDeskDestination.v1"

    /// Reads the app's remembered Camera page preferences, including from `lutty-cli`.
    /// Returns `nil` when `LUTTY_CAMERA` or `LUTTY_SETTINGS_DIR` isolates tests from the developer's own settings.
    public static func defaultPreferences(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> UserDefaults? {
        for key in ["LUTTY_CAMERA", "LUTTY_SETTINGS_DIR"] {
            if let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return nil
            }
        }
        if Bundle.main.bundleIdentifier == appBundleIdentifier
            || UserDefaults.standard.string(forKey: rememberedLookDefaultsKey) != nil
            || UserDefaults.standard.string(forKey: rememberedDestinationDefaultsKey) != nil {
            return .standard
        }
        return UserDefaults(suiteName: appBundleIdentifier)
    }

    public static func resolveLook(
        explicit: String?, defaults: UserDefaults? = defaultPreferences()
    ) -> ArrivalLookChoice {
        let raw: String
        let isExplicit: Bool
        if let explicit {
            raw = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
            isExplicit = true
            guard !raw.isEmpty else { return .missing("the look name must not be empty") }
        } else {
            guard let saved = defaults?.string(forKey: rememberedLookDefaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty else {
                return .missing("no remembered look from the Camera page")
            }
            raw = saved
            isExplicit = false
        }

        let lowered = raw.lowercased()
        if ["none", "original", "as-shot", "as shot"].contains(lowered) { return .asShot }
        if let stock = StockLook(rawValue: lowered) ?? StockLook(name: raw) {
            return .stock(rawValue: stock.rawValue, title: stock.title)
        }
        let fileURL = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        if FileManager.default.fileExists(atPath: fileURL.path), let cube = try? Cube(file: fileURL) {
            return .file(url: fileURL, title: cube.title)
        }
        if isExplicit { return .missing("the look ‘\(raw)’ could not be found") }
        let shortName = fileURL.deletingPathExtension().lastPathComponent
        return .missing("the remembered look ‘\(shortName.isEmpty ? raw : shortName)’ is no longer available")
    }

    public static func resolveTarget(
        explicit: String?, defaults: UserDefaults? = defaultPreferences()
    ) -> ArrivalTargetChoice {
        let raw: String
        let isExplicit: Bool
        if let explicit {
            raw = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
            isExplicit = true
            guard !raw.isEmpty else { return .missing("the target name must not be empty") }
        } else {
            guard let saved = defaults?.string(forKey: rememberedDestinationDefaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty else {
                return .missing("no remembered destination from the Camera page")
            }
            raw = saved
            isExplicit = false
        }

        let lowered = raw.lowercased()
        switch lowered {
        case "whatsapp": return makePresetChoice(id: "whatsapp", title: "WhatsApp", rawName: "whatsapp")
        case "whatsapp-hd": return makePresetChoice(id: "portfolio-4k", title: "WhatsApp HD", rawName: "whatsapp-hd")
        case "instagram-post", "instagram-feed":
            return makePresetChoice(id: "instagram-feed", title: "Instagram", rawName: "instagram-feed")
        case "instagram-story": return makePresetChoice(id: "instagram-story", title: "Instagram Story", rawName: "instagram-story")
        case "instagram-portrait": return makePresetChoice(id: "instagram-portrait", title: nil, rawName: "instagram-portrait")
        case "instagram-square": return makePresetChoice(id: "instagram-square", title: nil, rawName: "instagram-square")
        case "full-size", "original", "import", "open":
            return makePresetChoice(id: ExportPresetCatalog.originalID, title: "Original", rawName: lowered)
        case "photos": return makePresetChoice(id: ExportPresetCatalog.originalID, title: "Photos", rawName: "photos")
        case "share": return makePresetChoice(id: ExportPresetCatalog.originalID, title: "Share", rawName: "share")
        default:
            if let def = ExportPresetCatalog.definition(for: lowered), def.supportsPhoto {
                return .preset(
                    id: def.id, title: def.title, rawName: def.id,
                    fillsFrame: ExportPresetCatalog.defaultsToFillFrameForPhoto(def.id)
                )
            }
            return isExplicit
                ? .missing("unknown destination ‘\(raw)’")
                : .missing("the remembered destination ‘\(raw)’ is no longer available")
        }
    }

    private static func makePresetChoice(id: String, title: String?, rawName: String) -> ArrivalTargetChoice {
        let resolvedTitle = title ?? ExportPresetCatalog.definition(for: id)?.title ?? id
        return .preset(id: id, title: resolvedTitle, rawName: rawName, fillsFrame: ExportPresetCatalog.defaultsToFillFrameForPhoto(id))
    }

    public static func makeDraftName(sourceTitle: String, now: Date = Date()) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_GB")
        day.dateFormat = "d MMM"
        return "\(sourceTitle) · \(day.string(from: now))"
    }

    public static func describe(
        sourcePhrase: String, photoCount: Int, fiveStarOnly: Bool,
        look: ArrivalLookChoice, target: ArrivalTargetChoice, skippedIncompleteCount: Int = 0, shoot: Bool = false
    ) -> (asked: String, decided: String, ready: Bool, missing: [String]) {
        let noun = shoot ? (photoCount == 1 ? "capture" : "captures") : (photoCount == 1 ? "photo" : "photos")
        let asked = "\(photoCount) new \(fiveStarOnly ? "five-star " : "")\(noun) from \(sourcePhrase)"

        var missingFields: [String] = [], missingReasons: [String] = []
        if let reason = look.missingReason { missingFields.append("look"); missingReasons.append(reason) }
        if let reason = target.missingReason { missingFields.append("target"); missingReasons.append(reason) }

        var doneParts = ["Copied \(photoCount) \(noun)"]
        switch look {
        case .asShot: doneParts.append("kept as shot")
        case .stock(_, let title), .file(_, let title): doneParts.append("applied \(title)")
        case .missing: break
        }
        if let targetTitle = target.displayTitle { doneParts.append("set export to \(targetTitle)") }

        var sentences = [joinClauses(doneParts) + "."]
        if skippedIncompleteCount > 0 {
            sentences.append(skippedIncompleteCount == 1
                ? "Skipped 1 incomplete file." : "Skipped \(skippedIncompleteCount) incomplete files.")
        }
        if !missingReasons.isEmpty {
            sentences.append("Missing: \(missingReasons.joined(separator: "; ")).")
        }
        return (asked, sentences.joined(separator: " "), missingFields.isEmpty, missingFields)
    }

    private static func joinClauses(_ parts: [String]) -> String {
        switch parts.count {
        case 0: ""
        case 1: parts[0]
        case 2: "\(parts[0]) and \(parts[1])"
        default: parts.dropLast().joined(separator: ", ") + ", and " + (parts.last ?? "")
        }
    }

    /// Checks Drafts and the projects folder for a completed package whose manifest holds `id`.
    /// Hidden staging folders (`.lutty-draft-*`) are skipped so half-built drafts never count.
    public static func projectExists(
        id: UUID,
        draftsDirectory: URL = ProjectDraftStore.draftsDirectory(),
        projectsDirectory: URL = ProjectDraftStore.defaultProjectsDirectory()
    ) -> Bool {
        let ext = ProjectPackageLayout.fileExtension
        for folder in [draftsDirectory.standardizedFileURL, projectsDirectory.standardizedFileURL] {
            guard let rootStat = FileStatIdentity.stat(at: folder), (rootStat.mode & S_IFMT) == S_IFDIR,
                  let entries = try? FileManager.default.contentsOfDirectory(
                      at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                  ) else { continue }
            for entry in entries where entry.pathExtension.caseInsensitiveCompare(ext) == .orderedSame {
                if let manifest = try? ProjectPackageStore.readValidatedManifest(in: entry), manifest.id == id {
                    return true
                }
            }
        }
        return false
    }

    /// Creates one Photo & Video draft in Drafts with the photos copied in and verified, the look saved in
    /// `edits.sqlite`, and the destination saved in `export.json`.
    public static func createDraft(
        sourceTitle: String, sourcePhrase: String, media: [URL], starredPaths: Set<String> = [],
        companions: [URL] = [], offsets: [Int] = [], ratings: [Int] = [], suggestionLimit: Int? = nil, reel: Bool = false,
        fiveStarOnly: Bool, skippedIncompleteCount: Int = 0, projectID: UUID,
        look: ArrivalLookChoice, target: ArrivalTargetChoice, now: Date = Date(),
        draftsDirectory: URL = ProjectDraftStore.draftsDirectory()
    ) async throws -> PreparedArrivalDraft {
        let name = makeDraftName(sourceTitle: sourceTitle, now: now)
        let primary = media.map(\.standardizedFileURL)
        let finish: ArrivalFinish
        if let suggestionLimit {
            finish = try await ArrivalFinish.prepare(primary, offsets: offsets, ratings: ratings, starred: starredPaths,
                limit: suggestionLimit, target: target, reel: reel)
        } else { finish = ArrivalFinish() }
        var description = describe(
            sourcePhrase: sourcePhrase, photoCount: media.count, fiveStarOnly: fiveStarOnly,
            look: look, target: target, skippedIncompleteCount: skippedIncompleteCount, shoot: suggestionLimit != nil
        )
        var exportConfiguration = ProjectExportConfiguration.newProject(.mediaEdit)
        if case .preset(let presetID, _, _, let fillsFrame) = target {
            exportConfiguration.mediaEdit.photoPresetID = presetID
            exportConfiguration.mediaEdit.activePresetID = presetID
            exportConfiguration.mediaEdit.aspect = fillsFrame ? "set" : "keep"
            exportConfiguration.mediaEdit.dpi = nil
        }

        let standardizedMedia = primary + companions.map(\.standardizedFileURL)
        if suggestionLimit != nil {
            description.decided += " Kept \(companions.count) companion files. " + finish.explanation
        }
        var metadata = ProjectDraftMetadata(asked: description.asked, decided: description.decided, ready: description.ready)

        metadata.finishMakes = finish.makes
        let order = finish.picks.map { LibraryPathKey.normalizedFilePath($0.path) }
        let originals = Set(primary)
        let picked = suggestionLimit == nil ? starredPaths : Set(order)
        let packageURL = try await ProjectDraftStore.create(
            name: name, media: standardizedMedia, metadata: metadata, projectID: projectID,
            copiesMedia: true, exportConfiguration: exportConfiguration, draftsDirectory: draftsDirectory
        ) { opened in
            var upsertEdits = finish.edits
            var upsertMarks: [String: MediaMark] = [:]
            var styles: [String]?

            var styleLayer: StyleLayerDecision?
            switch look {
            case .stock(let rawValue, let title):
                styleLayer = StyleLayerDecision(name: title, styleKey: rawValue, strength: 1, enabled: true, mask: .whole)
            case .file(let url, let title):
                let token = url.standardizedFileURL.path
                styles = [token]
                styleLayer = StyleLayerDecision(name: title, styleKey: token, strength: 1, enabled: true, mask: .whole)
            case .asShot, .missing:
                styleLayer = nil
            }

            for url in standardizedMedia {
                let key = LibraryPathKey.normalizedFilePath(url.path)
                if picked.contains(key) { upsertMarks[key] = .pick }
                else if suggestionLimit != nil { upsertMarks[key] = .unmarked }
                // An edited JPEG would stop being hidden behind its RAW in PicturePairs.
                if let styleLayer, originals.contains(url) {
                    var edit = upsertEdits[key] ?? LibrarySnapshot.Edit()
                    edit.input = PreviewMedia.defaultInput(for: url, inherited: nil).rawValue
                    edit.styleLayers = [styleLayer]
                    upsertEdits[key] = edit
                }
            }
            if !upsertEdits.isEmpty || !upsertMarks.isEmpty || styles != nil {
                try await opened.libraryStore.saveMutations(LibraryMutationBatch(
                    upsertEdits: upsertEdits, upsertMarks: upsertMarks, styles: styles,
                    profileGridOrder: order.isEmpty ? nil : .some([CameraClocks.finishOrderKey: order]),
                    cameraClocks: finish.clocks.isEmpty ? nil : .some(finish.clocks.stored)
                ))
            }

            #if DEBUG
            // Fail inside the staged package without ever modifying the source.
            if ProcessInfo.processInfo.environment["LUTTY_TEST_ARRIVAL_PULL_CARD"] == "1" {
                throw ProjectError.ioFailed("The card was disconnected before copying.")
            }
            #endif
        }

        return PreparedArrivalDraft(
            projectID: projectID, name: name, packageURL: packageURL,
            asked: description.asked, decided: description.decided, ready: description.ready,
            look: look.cliName, target: target.rawName, missing: description.missing
        )
    }
}
