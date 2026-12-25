import CoreGraphics
import Foundation

/// Pure, sendable resolver for missing library media entries (plan 58).
///
/// Shared by the app's startup library loader (`WorkspaceLibrary`), the CLI (`media missing`), and
/// `WorkspaceLibraryTests` so relocated `.app` bundle samples auto-rebind silently and unmodified stale
/// unbundled dev fixtures (`Sony-a7IV.ARW`) prune cleanly without alarming users.
public enum MissingMediaResolver {
    /// Known Lutty developer sample subpaths that are intentionally omitted from packaged `.app` bundles.
    public static let unbundledDevSampleSubpaths: Set<String> = [
        "media/sony-a7iv.arw",
    ]

    /// Index of media files present under an active `Samples/` directory (`Samples/Media` and `Samples/Extra`).
    public struct SampleIndex: Sendable, Equatable {
        /// Standardized sample URLs keyed by relative subpath under `Samples/` (e.g. `"Extra/Lavender-Rec709.mp4"`).
        public let byRelativeSubpath: [String: URL]
        private let byLowercasedSubpath: [String: URL]
        /// Unambiguous basename lookup (omits basenames that appear more than once across subfolders).
        public let byFilename: [String: URL]
        private let byLowercasedFilename: [String: URL]

        public var isEmpty: Bool { byRelativeSubpath.isEmpty }

        public init(samplesDirectory: URL?) {
            guard let samplesDirectory else {
                byRelativeSubpath = [:]
                byLowercasedSubpath = [:]
                byFilename = [:]
                byLowercasedFilename = [:]
                return
            }
            let root = samplesDirectory.standardizedFileURL
            let manager = FileManager.default
            var exactSubpath: [String: URL] = [:]
            var lowerSubpath: [String: URL] = [:]
            var exactNameCounts: [String: Int] = [:]
            var exactNameCandidate: [String: URL] = [:]
            var lowerNameCounts: [String: Int] = [:]
            var lowerNameCandidate: [String: URL] = [:]

            for folderName in ["Media", "Extra"] {
                let folder = root.appending(path: folderName).resolvingSymlinksInPath().standardizedFileURL
                guard manager.fileExists(atPath: folder.path),
                      let files = try? MediaFiles.scan(folder, recursive: true) else { continue }
                let folderPrefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
                for file in files {
                    let standardized = file.standardizedFileURL
                    guard standardized.path.hasPrefix(folderPrefix) else { continue }
                    let relativeToFolder = String(standardized.path.dropFirst(folderPrefix.count))
                    let relative = "\(folderName)/\(relativeToFolder)"
                    exactSubpath[relative] = standardized
                    lowerSubpath[relative.lowercased()] = standardized

                    let filename = standardized.lastPathComponent
                    exactNameCounts[filename, default: 0] += 1
                    exactNameCandidate[filename] = standardized

                    let lowerName = filename.lowercased()
                    lowerNameCounts[lowerName, default: 0] += 1
                    lowerNameCandidate[lowerName] = standardized
                }
            }

            byRelativeSubpath = exactSubpath
            byLowercasedSubpath = lowerSubpath
            byFilename = exactNameCandidate.filter { exactNameCounts[$0.key] == 1 }
            byLowercasedFilename = lowerNameCandidate.filter { lowerNameCounts[$0.key] == 1 }
        }

        /// Looks up a sample by relative subpath under `Samples/`, falling back to unambiguous basename.
        public func match(subpath: String) -> URL? {
            if let exact = byRelativeSubpath[subpath] { return exact }
            if let lower = byLowercasedSubpath[subpath.lowercased()] { return lower }
            let filename = (subpath as NSString).lastPathComponent
            guard !filename.isEmpty else { return nil }
            if let exact = byFilename[filename] { return exact }
            if let lower = byLowercasedFilename[filename.lowercased()] { return lower }
            return nil
        }
    }

    /// Pure projection of a saved per-file edit record for checking whether a sample has any user edits.
    public struct SavedEditState: Sendable, Equatable {
        public var input: String
        public var look: String?
        public var lookLink: UUID?
        public var technical: String?
        public var strength: Double
        public var crop: String
        public var rectangle: CGRect?
        public var customCropRatio: Double?
        public var cropVariants: [String: CGRect]?
        public var geometry: PictureGeometry?
        public var auto: String
        public var autoBias: AutoBias?
        public var shotMatch: ShotMatchLayer?
        public var picture: PictureAdjustments?
        public var retouch: [RetouchSpot]?
        public var retouchOperations: [RetouchOperation]?
        public var styleLayers: [StyleLayerDecision]?
        public var textOverlays: [TextOverlay]?
        public var timeline: TimelineEdits?
        public var shotGrades: ShotGrades?
        public var audio: AudioEdits?
        public var rendering: String?
        public var stabilisation: StabilisationSettings?
        public var clipMotion: ClipMotion?
        public var videoFX: [VideoFXSpan]?
        public var pictureReplacements: [PictureReplacement]?
        public var reelCover: ReelCover?
        public var hasUnknownFields: Bool

        public init(
            input: String = InputProfile.display.rawValue,
            look: String? = nil,
            lookLink: UUID? = nil,
            technical: String? = nil,
            strength: Double = 1,
            crop: String = FrameCrop.original.rawValue,
            rectangle: CGRect? = nil,
            customCropRatio: Double? = nil,
            cropVariants: [String: CGRect]? = nil,
            geometry: PictureGeometry? = nil,
            auto: String = AutoMode.folderDefault.rawValue,
            autoBias: AutoBias? = nil,
            shotMatch: ShotMatchLayer? = nil,
            picture: PictureAdjustments? = nil,
            retouch: [RetouchSpot]? = nil,
            retouchOperations: [RetouchOperation]? = nil,
            styleLayers: [StyleLayerDecision]? = nil,
            textOverlays: [TextOverlay]? = nil,
            timeline: TimelineEdits? = nil,
            shotGrades: ShotGrades? = nil,
            audio: AudioEdits? = nil,
            rendering: String? = nil,
            stabilisation: StabilisationSettings? = nil,
            clipMotion: ClipMotion? = nil,
            videoFX: [VideoFXSpan]? = nil,
            pictureReplacements: [PictureReplacement]? = nil,
            reelCover: ReelCover? = nil,
            hasUnknownFields: Bool = false
        ) {
            self.input = input
            self.look = look
            self.lookLink = lookLink
            self.technical = technical
            self.strength = strength
            self.crop = crop
            self.rectangle = rectangle
            self.customCropRatio = customCropRatio
            self.cropVariants = cropVariants
            self.geometry = geometry
            self.auto = auto
            self.autoBias = autoBias
            self.shotMatch = shotMatch
            self.picture = picture
            self.retouch = retouch
            self.retouchOperations = retouchOperations
            self.styleLayers = styleLayers
            self.textOverlays = textOverlays
            self.timeline = timeline
            self.shotGrades = shotGrades
            self.audio = audio
            self.rendering = rendering
            self.stabilisation = stabilisation
            self.clipMotion = clipMotion
            self.videoFX = videoFX
            self.pictureReplacements = pictureReplacements
            self.reelCover = reelCover
            self.hasUnknownFields = hasUnknownFields
        }
    }

    public enum PruneReason: String, Sendable, Equatable {
        /// Stale unmodified developer sample (`Sony-a7IV.ARW`) not bundled in packaged `.app` builds.
        case unbundledDevSample
        /// Stale unmodified relocated sample whose active bundle path already has a saved record.
        case duplicateRelocatedSample
    }

    public enum Resolution: Sendable, Equatable {
        case relink(to: URL)
        case prune(reason: PruneReason)
        case missing
    }

    public struct MissingEntry: Sendable, Equatable {
        public let path: String
        public let bookmarkResolvedURL: URL?
        public let isUnmodified: Bool

        public init(path: String, bookmarkResolvedURL: URL? = nil, isUnmodified: Bool = false) {
            self.path = path
            self.bookmarkResolvedURL = bookmarkResolvedURL
            self.isUnmodified = isUnmodified
        }
    }

    /// Extracts the relative subpath under `Samples/` when `path` points into a Lutty `.app` bundle's
    /// `Contents/Resources/Samples/...` or a repository/folder `Samples/Media/...` or `Samples/Extra/...` path.
    public static func sampleSubpath(from path: String) -> String? {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if let range = standardized.range(of: "/Contents/Resources/Samples/", options: .backwards) {
            let suffix = String(standardized[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return isSafeRelativeSubpath(suffix) ? suffix : nil
        }
        for folder in ["Media", "Extra"] {
            let marker = "/Samples/\(folder)/"
            if let range = standardized.range(of: marker, options: .backwards) {
                let rest = String(standardized[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let candidate = "\(folder)/\(rest)"
                return !rest.isEmpty && isSafeRelativeSubpath(candidate) ? candidate : nil
            }
        }
        return nil
    }

    /// Resolves a missing Lutty sample path against `index`, checking exact subpath first and unambiguous
    /// basename second, verifying the target exists on disk and shares the same media kind.
    public static func resolveRelocatedSample(missingPath: String, in index: SampleIndex) -> URL? {
        guard !index.isEmpty, let subpath = sampleSubpath(from: missingPath) else { return nil }
        guard let candidate = index.match(subpath: subpath)?.standardizedFileURL else { return nil }
        let missingURL = URL(fileURLWithPath: missingPath).standardizedFileURL
        guard candidate.path != missingURL.path,
              FileManager.default.fileExists(atPath: candidate.path),
              GradeEngine.isVideo(missingURL) == GradeEngine.isVideo(candidate) else {
            return nil
        }
        return candidate
    }

    /// Returns `true` when `missingPath` refers to an unbundled developer sample (e.g. `Samples/Media/Sony-a7IV.ARW`)
    /// that is absent from the active `SampleIndex`.
    public static func isUnbundledDevSample(missingPath: String, in index: SampleIndex) -> Bool {
        guard let subpath = sampleSubpath(from: missingPath) else { return false }
        guard unbundledDevSampleSubpaths.contains(subpath.lowercased()) else { return false }
        return resolveRelocatedSample(missingPath: missingPath, in: index) == nil
    }

    /// Returns `true` when a missing file's persisted edit, moments, mark, enhance, and post notes carry no user modifications.
    /// For `.arw` RAW samples (such as `Sony-a7IV.ARW`), both `.display` and `.cameraRaw` inputs count as default.
    public static func isUnmodifiedSampleEdit(
        path: String,
        edit: SavedEditState?,
        moments: ClipMoments? = nil,
        mark: MediaMark? = nil,
        enhance: EnhanceRecord? = nil,
        postNotes: PostNotes? = nil
    ) -> Bool {
        if let moments, !moments.moments.isEmpty { return false }
        if let mark, mark != .unmarked { return false }
        if let enhance, !enhance.isEmpty { return false }
        if let postNotes, !(postNotes.caption.isEmpty && postNotes.altText.isEmpty) { return false }
        guard let edit else { return true }
        if edit.hasUnknownFields { return false }

        let url = URL(fileURLWithPath: path)
        let defaultInput = PreviewMedia.defaultInput(for: url, inherited: nil)
        let allowedInputs: Set<InputProfile> = url.pathExtension.lowercased() == "arw"
            ? [defaultInput, .display, .cameraRaw]
            : [defaultInput]
        guard let parsedInput = InputProfile(rawValue: edit.input),
              allowedInputs.contains(parsedInput) else { return false }

        if edit.look != nil || edit.lookLink != nil || edit.technical != nil { return false }
        if abs(edit.strength - 1) > 1e-6 { return false }
        if let rendering = edit.rendering, rendering != LogRendering.standard.rawValue { return false }
        if edit.crop != FrameCrop.original.rawValue && edit.crop.lowercased() != "original" { return false }
        if edit.rectangle != nil || edit.customCropRatio != nil { return false }
        if let variants = edit.cropVariants, !variants.isEmpty { return false }
        if let geometry = edit.geometry, !geometry.isIdentity { return false }
        if edit.auto != AutoMode.folderDefault.rawValue && edit.auto != AutoMode.off.rawValue { return false }
        if edit.autoBias != nil || edit.shotMatch != nil { return false }
        if let picture = edit.picture, picture != PictureAdjustments() { return false }
        if let retouch = edit.retouch, !retouch.isEmpty { return false }
        if let retouchOperations = edit.retouchOperations, !retouchOperations.isEmpty { return false }
        if let layers = edit.styleLayers, !layers.isEmpty { return false }
        if let overlays = edit.textOverlays, !overlays.isEmpty { return false }
        if let timeline = edit.timeline, timeline.hasEdits { return false }
        if let shotGrades = edit.shotGrades, !shotGrades.isEmpty { return false }
        if let audio = edit.audio, !audio.isNeutral { return false }
        if let stabilisation = edit.stabilisation, !stabilisation.isDefault { return false }
        if let clipMotion = edit.clipMotion, !clipMotion.isNeutral { return false }
        if let videoFX = edit.videoFX, !videoFX.isEmpty { return false }
        if let replacements = edit.pictureReplacements, !replacements.isEmpty { return false }
        if edit.reelCover != nil { return false }
        return true
    }

    /// Classifies each missing library entry into `.relink(to:)`, `.prune(reason:)`, or `.missing`.
    public static func resolveMissingPaths(
        _ entries: [MissingEntry],
        index: SampleIndex,
        existingRecordPaths: Set<String>
    ) -> [String: Resolution] {
        let existing = Set(existingRecordPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let ordered = entries.sorted { $0.path < $1.path }

        struct Candidate {
            let entry: MissingEntry
            let target: URL?
            let isRelocatedSample: Bool
        }

        let candidates: [Candidate] = ordered.map { entry in
            let missingURL = URL(fileURLWithPath: entry.path).standardizedFileURL
            let bookmarkTarget: URL? = entry.bookmarkResolvedURL.flatMap { raw in
                let standardized = raw.standardizedFileURL
                guard standardized.path != missingURL.path,
                      FileManager.default.fileExists(atPath: standardized.path),
                      GradeEngine.isVideo(missingURL) == GradeEngine.isVideo(standardized) else {
                    return nil
                }
                return standardized
            }
            let sampleTarget = bookmarkTarget == nil
                ? resolveRelocatedSample(missingPath: entry.path, in: index)
                : nil
            return Candidate(
                entry: entry,
                target: bookmarkTarget ?? sampleTarget,
                isRelocatedSample: sampleSubpath(from: entry.path) != nil
            )
        }

        var results: [String: Resolution] = [:]
        var groupedByTarget: [URL: [Candidate]] = [:]

        for item in candidates {
            guard let target = item.target else {
                if isUnbundledDevSample(missingPath: item.entry.path, in: index), item.entry.isUnmodified {
                    results[item.entry.path] = .prune(reason: .unbundledDevSample)
                } else {
                    results[item.entry.path] = .missing
                }
                continue
            }
            if existing.contains(target.path) {
                if item.isRelocatedSample, item.entry.isUnmodified {
                    results[item.entry.path] = .prune(reason: .duplicateRelocatedSample)
                } else {
                    results[item.entry.path] = .missing
                }
            } else {
                groupedByTarget[target, default: []].append(item)
            }
        }

        for (target, group) in groupedByTarget {
            if group.count == 1 {
                results[group[0].entry.path] = .relink(to: target)
                continue
            }
            let edited = group.filter { !($0.isRelocatedSample && $0.entry.isUnmodified) }
            let unmodifiedSamples = group.filter { $0.isRelocatedSample && $0.entry.isUnmodified }
            if edited.count == 1 {
                results[edited[0].entry.path] = .relink(to: target)
                for dup in unmodifiedSamples {
                    results[dup.entry.path] = .prune(reason: .duplicateRelocatedSample)
                }
            } else if edited.isEmpty, let first = unmodifiedSamples.first {
                results[first.entry.path] = .relink(to: target)
                for dup in unmodifiedSamples.dropFirst() {
                    results[dup.entry.path] = .prune(reason: .duplicateRelocatedSample)
                }
            } else {
                // Multiple edited missing entries point to the same target; keep them missing so the user resolves them.
                for item in edited {
                    results[item.entry.path] = .missing
                }
                for dup in unmodifiedSamples {
                    results[dup.entry.path] = .prune(reason: .duplicateRelocatedSample)
                }
            }
        }

        return results
    }

    // MARK: Relinking a folder

    /// What relinking every missing file from one folder would do. Nothing changes until it is applied.
    public struct FolderRelinkPlan: Sendable, Equatable {
        public struct Match: Sendable, Equatable {
            public let missing: URL
            public let replacement: URL

            public init(missing: URL, replacement: URL) {
                self.missing = missing
                self.replacement = replacement
            }
        }

        /// A missing file and the files with its name, none of which is clearly it.
        public struct Unclear: Sendable, Equatable {
            public let missing: URL
            public let candidates: [URL]

            public init(missing: URL, candidates: [URL]) {
                self.missing = missing
                self.candidates = candidates
            }
        }

        /// Files with one clear replacement.
        public var matches: [Match] = []
        /// Files whose name was found, but where nothing else says which file is the right one.
        public var unclear: [Unclear] = []
        /// Files whose clear replacement is in the project already, so relinking would merge two files.
        public var alreadyInProject: [Match] = []
        public var notFound: [URL] = []

        public init(matches: [Match] = [], unclear: [Unclear] = [], alreadyInProject: [Match] = [],
                    notFound: [URL] = []) {
            self.matches = matches
            self.unclear = unclear
            self.alreadyInProject = alreadyInProject
            self.notFound = notFound
        }
    }

    /// The replacements a person can choose from a plan, and the ones that are ticked. Clear ones start ticked. A file
    /// with the same name and nothing else to go by is listed but starts unticked.
    public struct FolderRelinkSelection: Sendable, Equatable {
        public struct Choice: Sendable, Equatable, Identifiable {
            public let match: FolderRelinkPlan.Match
            /// More than the name agrees.
            public let isClear: Bool

            public var id: URL { match.missing }
        }

        public let choices: [Choice]
        private var ticked: Set<URL>

        public init(_ plan: FolderRelinkPlan) {
            choices = plan.matches.map { Choice(match: $0, isClear: true) }
                + plan.unclear.filter { $0.candidates.count == 1 }.map {
                    Choice(match: .init(missing: $0.missing, replacement: $0.candidates[0]), isClear: false)
                }
            ticked = Set(plan.matches.map(\.missing))
        }

        public func isTicked(_ choice: Choice) -> Bool { ticked.contains(choice.id) }

        /// One file can't replace two, so ticking a choice unticks another that uses the same file.
        public mutating func set(_ choice: Choice, ticked isTicked: Bool) {
            guard isTicked else {
                ticked.remove(choice.id)
                return
            }
            for other in choices where other.match.replacement == choice.match.replacement { ticked.remove(other.id) }
            ticked.insert(choice.id)
        }
    }

    /// Looks through `folder` and its subfolders for files named like the missing ones. It reads names, and the size
    /// and dates of files that match, so a large folder has no file limit.
    /// - Parameters:
    ///   - projectFiles: Files in the project already. They never replace a missing file.
    ///   - fingerprints: What the project recorded about each missing file, by path.
    public static func folderRelinkPlan(missing: [URL], in folder: URL, projectFiles: Set<String> = [],
                                        fingerprints: [String: UnifyFileFingerprint] = [:]) throws -> FolderRelinkPlan {
        let root = folder.standardizedFileURL
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw LuttyError.message("Choose a folder.")
        }
        let names = Set(missing.map { $0.lastPathComponent.lowercased() })
        var candidates: [URL] = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let file = walker?.nextObject() as? URL {
            try Task.checkCancellation()
            guard names.contains(file.lastPathComponent.lowercased()),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            candidates.append(file)
        }
        return folderRelinkPlan(missing: missing, candidates: candidates, projectFiles: projectFiles,
                                fingerprints: fingerprints)
    }

    /// Matches by name, ignoring capitals, when something else agrees too. That is the recorded size and dates when
    /// there are any, and otherwise the folder: `Day 2/IMG_0001.jpg` finds the copy in `Day 2`. Cameras reuse names,
    /// so the name alone is never enough.
    public static func folderRelinkPlan(missing: [URL], candidates: [URL], projectFiles: Set<String> = [],
                                        fingerprints: [String: UnifyFileFingerprint] = [:]) -> FolderRelinkPlan {
        let missingFiles = missing.map(\.standardizedFileURL)
        let missingPaths = Set(missingFiles.map(\.path))
        let byName = Dictionary(
            grouping: candidates.map(\.standardizedFileURL).filter {
                MediaFiles.isMedia($0) && !missingPaths.contains($0.path)
            },
            by: { $0.lastPathComponent.lowercased() }
        )
        var plan = FolderRelinkPlan()
        for file in missingFiles {
            let named = byName[file.lastPathComponent.lowercased()] ?? []
            let free = named.filter { !projectFiles.contains($0.path) }
            let recorded = fingerprints[file.path]
            if let replacement = clearReplacement(for: file, among: free, recorded: recorded) {
                plan.matches.append(.init(missing: file, replacement: replacement))
            } else if !free.isEmpty {
                plan.unclear.append(.init(missing: file, candidates: free))
            } else if let used = clearReplacement(for: file, among: named, recorded: recorded) {
                plan.alreadyInProject.append(.init(missing: file, replacement: used))
            } else {
                plan.notFound.append(file)
            }
        }
        // One file can't replace two.
        let uses = Dictionary(grouping: plan.matches, by: \.replacement)
        let shared = plan.matches.filter { uses[$0.replacement, default: []].count > 1 }
        plan.unclear += shared.map { FolderRelinkPlan.Unclear(missing: $0.missing, candidates: [$0.replacement]) }
        plan.matches.removeAll { shared.contains($0) }
        return plan
    }

    private static func clearReplacement(for file: URL, among named: [URL],
                                         recorded: UnifyFileFingerprint?) -> URL? {
        var agreeing = named
        if let recorded {
            agreeing = named.filter { UnifyFileFingerprint.resolved($0)?.isLikelySameFile(as: recorded) == true }
            if agreeing.count == 1 { return agreeing[0] }
        }
        let furthest = agreeing.map { sharedTrailingComponents(file, $0) }.max() ?? 0
        let best = agreeing.filter { sharedTrailingComponents(file, $0) == furthest }
        // The file name is the first shared part, so 2 means the folder agrees as well.
        return furthest >= 2 && best.count == 1 ? best[0] : nil
    }

    private static func sharedTrailingComponents(_ a: URL, _ b: URL) -> Int {
        zip(a.pathComponents.reversed(), b.pathComponents.reversed())
            .prefix { $0.lowercased() == $1.lowercased() }.count
    }

    private static func isSafeRelativeSubpath(_ subpath: String) -> Bool {
        guard !subpath.isEmpty else { return false }
        let components = subpath.split(separator: "/")
        return !components.isEmpty && !components.contains("..") && !components.contains(".")
    }
}
