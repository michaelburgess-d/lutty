import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

/// Small metadata file (`draft.json`) stored inside a `.luttyproj` package while it waits in Drafts.
public struct ProjectDraftMetadata: Codable, Equatable, Sendable {
    public var asked: String
    public var decided: String
    public var ready: Bool
    public var finishMakes: [String]?
    /// Keyed by developed media ID, independent of pick order and relinks.
    package var burstRecipes: [String: RawBurstRecipe]?

    public init(asked: String, decided: String = "", ready: Bool = false) {
        self.asked = asked; self.decided = decided; self.ready = ready
    }
}

/// Snapshot of one entry in the Drafts folder, including damaged or busy entries.
public struct ProjectDraftSummary: Equatable, Identifiable, Sendable {
    public var id: String { packageURL.path }
    public var name: String
    public var kind: ProjectKind?
    public var packageURL: URL
    public var asked: String
    public var decided: String
    public var ready: Bool
    public var modifiedAt: Date
    public var pictureURL: URL?
    public var problem: String?
    public var isBusy: Bool
    public var isDamaged: Bool { problem != nil }

    public init(name: String, kind: ProjectKind? = nil, packageURL: URL, asked: String = "", decided: String = "",
                ready: Bool = false, modifiedAt: Date, pictureURL: URL? = nil, problem: String? = nil, isBusy: Bool = false) {
        self.name = name; self.kind = kind; self.packageURL = packageURL.standardizedFileURL
        self.asked = asked; self.decided = decided; self.ready = ready
        self.modifiedAt = modifiedAt; self.pictureURL = pictureURL; self.problem = problem; self.isBusy = isBusy
    }
}

/// Result of keeping a draft, holding everything needed to put it back.
public struct KeptDraft: Codable, Equatable, Sendable {
    public var projectID: UUID
    public var name: String
    public var fromURL: URL
    public var destinationURL: URL
    public var renamedForCollision: Bool
    public var draft: ProjectDraftMetadata

    public init(projectID: UUID, name: String, fromURL: URL, destinationURL: URL,
                renamedForCollision: Bool, draft: ProjectDraftMetadata) {
        self.projectID = projectID; self.name = name
        self.fromURL = fromURL.standardizedFileURL; self.destinationURL = destinationURL.standardizedFileURL
        self.renamedForCollision = renamedForCollision; self.draft = draft
    }
}

/// Result of discarding a draft to the Trash, holding everything needed to put it back.
public struct DiscardedDraft: Codable, Equatable, Sendable {
    public var projectID: UUID?
    public var device: Int32?
    public var inode: UInt64?
    public var name: String
    public var fromURL: URL
    public var trashURL: URL
    public var containedMediaPaths: [String]

    public init(projectID: UUID? = nil, device: Int32? = nil, inode: UInt64? = nil,
                name: String, fromURL: URL, trashURL: URL, containedMediaPaths: [String] = []) {
        self.projectID = projectID; self.device = device; self.inode = inode
        self.name = name; self.fromURL = fromURL.standardizedFileURL
        self.trashURL = trashURL.standardizedFileURL; self.containedMediaPaths = containedMediaPaths
    }
}

/// Manages `.luttyproj` drafts waiting in `<Lutty Projects>/Drafts/`.
public enum ProjectDraftStore: Sendable {
    private static let maximumDraftJSONBytes = 1024 * 1024

    // MARK: - Folders & Naming

    public static func defaultProjectsDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = nonEmptyEnv("LUTTY_PROJECTS_DIR", in: environment) {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Documents", directoryHint: .isDirectory)
        return docs.appending(path: "Lutty Projects", directoryHint: .isDirectory).standardizedFileURL
    }

    public static func draftsDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        defaultProjectsDirectory(environment: environment).appending(path: "Drafts", directoryHint: .isDirectory).standardizedFileURL
    }

    public static func pictureCacheDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base = nonEmptyEnv("LUTTY_CACHE_DIR", in: environment).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL.cachesDirectory.appending(path: "Lutty", directoryHint: .isDirectory)
        return base.appending(path: "Drafts", directoryHint: .isDirectory).standardizedFileURL
    }

    /// Refuses if `directory` exists as a symbolic link or non-directory.
    public static func validateDraftsDirectory(_ directory: URL = Self.draftsDirectory()) throws {
        let root = directory.standardizedFileURL
        guard let info = FileStatIdentity.stat(at: root) else { return }
        if (info.mode & S_IFMT) == S_IFLNK { throw ProjectError.symlinkRejected(root.path) }
        guard (info.mode & S_IFMT) == S_IFDIR else { throw ProjectError.invalidPackage("Expected a folder at ‘\(root.lastPathComponent)’.") }
    }

    /// Returns `true` when `packageURL` is a direct child of a non-symlink `draftsDirectory`.
    public static func isInDraftsDirectory(_ packageURL: URL, draftsDirectory: URL = Self.draftsDirectory()) -> Bool {
        guard (try? validateDraftsDirectory(draftsDirectory)) != nil else { return false }
        let parent = packageURL.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let root = draftsDirectory.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        return LibraryPathKey.normalizedFolderPath(parent.path) == LibraryPathKey.normalizedFolderPath(root.path)
    }

    /// Picks `<stem>.luttyproj` inside `directory`, or `<stem> 2.luttyproj`, `<stem> 3.luttyproj`, … if taken.
    public static func uniquePackageURL(stem: String, in directory: URL) -> (url: URL, didCollide: Bool) {
        let safeStem = ProjectExportPlan.sanitisedStem(stem, fallback: "Untitled Project")
        let folder = directory.standardizedFileURL, ext = ProjectPackageLayout.fileExtension
        let first = folder.appending(path: "\(safeStem).\(ext)", directoryHint: .isDirectory).standardizedFileURL
        if FileStatIdentity.stat(at: first) == nil { return (first, false) }
        var suffix = 2
        while true {
            let candidate = folder.appending(path: "\(safeStem) \(suffix).\(ext)", directoryHint: .isDirectory).standardizedFileURL
            if FileStatIdentity.stat(at: candidate) == nil { return (candidate, true) }
            suffix += 1
        }
    }

    // MARK: - Metadata I/O & Resolution

    public static func readMetadata(in packageURL: URL) throws -> ProjectDraftMetadata {
        let fileURL = packageURL.standardizedFileURL.appending(path: ProjectPackageLayout.draftFileName)
        guard let data = try ProjectPackageStore.readRegularFileNoFollowIfPresent(
            at: fileURL, fileName: ProjectPackageLayout.draftFileName, maxBytes: maximumDraftJSONBytes
        ) else { throw ProjectError.invalidPackage("Missing \(ProjectPackageLayout.draftFileName).") }
        do { return try JSONDecoder().decode(ProjectDraftMetadata.self, from: data) }
        catch { throw ProjectError.corruptFile(name: ProjectPackageLayout.draftFileName, detail: error.localizedDescription) }
    }

    public static func writeMetadata(_ metadata: ProjectDraftMetadata, in packageURL: URL) throws {
        let standardized = packageURL.standardizedFileURL
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(metadata); data.append(0x0A)
        guard data.count <= maximumDraftJSONBytes else {
            throw ProjectError.corruptFile(name: ProjectPackageLayout.draftFileName, detail: "Encoded file exceeds the 1 MiB limit.")
        }
        try ProjectPackageStore.writePrivateAtomicData(data, to: standardized.appending(path: ProjectPackageLayout.draftFileName), in: standardized)
    }

    public static func resolveDraftURL(_ rawTarget: String, draftsDirectory: URL = Self.draftsDirectory()) throws -> URL {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectError.invalidPackage("Draft name or path must not be empty.") }
        let root = draftsDirectory.standardizedFileURL
        try validateDraftsDirectory(root)
        if trimmed.contains("/") || trimmed.hasPrefix("~") {
            let candidate = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            guard isInDraftsDirectory(candidate, draftsDirectory: root) else { throw ProjectError.invalidPackage("‘\(trimmed)’ is outside the Drafts folder.") }
            guard FileStatIdentity.stat(at: candidate) != nil else { throw ProjectError.invalidPackage("Draft ‘\(candidate.lastPathComponent)’ was not found in Drafts.") }
            return candidate
        }
        let ext = ProjectPackageLayout.fileExtension
        let names = [trimmed.lowercased().hasSuffix(".\(ext)") ? trimmed : "\(trimmed).\(ext)",
                     "\(ProjectExportPlan.sanitisedStem(trimmed, fallback: "Untitled Project")).\(ext)"]
        for fileName in names {
            let url = root.appending(path: fileName, directoryHint: .isDirectory).standardizedFileURL
            if isInDraftsDirectory(url, draftsDirectory: root), FileStatIdentity.stat(at: url) != nil { return url }
        }
        if let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let matches = entries.filter {
                $0.pathExtension.caseInsensitiveCompare(ext) == .orderedSame
                    && (try? ProjectPackageStore.readValidatedManifest(in: $0).name)?.caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if matches.count == 1 { return matches[0].standardizedFileURL }
            if matches.count > 1 { throw ProjectError.invalidPackage("More than one draft is named ‘\(trimmed)’. Pass its path instead.") }
        }
        throw ProjectError.invalidPackage("Draft ‘\(trimmed)’ was not found in Drafts.")
    }

    /// Regular files inside `<package>/media/` and `<package>/takes/` that may be the only copy of media.
    public static func containedMediaPaths(in packageURL: URL) -> [String] {
        let standardized = packageURL.standardizedFileURL
        guard let rootStat = FileStatIdentity.stat(at: standardized), (rootStat.mode & S_IFMT) == S_IFDIR else { return [] }
        let prefix = standardized.path.hasSuffix("/") ? standardized.path : standardized.path + "/"
        var found: [String] = []
        for folder in [ProjectPackageLayout.mediaDirectoryName, ProjectPackageLayout.takesDirectoryName] {
            let subdir = standardized.appending(path: folder, directoryHint: .isDirectory)
            guard let subStat = FileStatIdentity.stat(at: subdir), (subStat.mode & S_IFMT) == S_IFDIR,
                  let enumerator = FileManager.default.enumerator(at: subdir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let itemURL as URL in enumerator {
                let item = itemURL.standardizedFileURL
                if let info = FileStatIdentity.stat(at: item), (info.mode & S_IFMT) == S_IFREG {
                    found.append(item.path.hasPrefix(prefix) ? String(item.path.dropFirst(prefix.count)) : "\(folder)/\(item.lastPathComponent)")
                }
            }
        }
        return found.sorted()
    }

    // MARK: - List (strictly read-only, never touches package files)

    public static func list(
        in draftsDirectory: URL = Self.draftsDirectory(),
        cacheDirectory: URL = Self.pictureCacheDirectory(),
        includePictures: Bool = true
    ) async -> [ProjectDraftSummary] {
        let root = draftsDirectory.standardizedFileURL
        guard let rootStat = FileStatIdentity.stat(at: root), (rootStat.mode & S_IFMT) == S_IFDIR,
              let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        let ext = ProjectPackageLayout.fileExtension
        var results: [ProjectDraftSummary] = []
        for url in children.map(\.standardizedFileURL) where url.pathExtension.caseInsensitiveCompare(ext) == .orderedSame {
            results.append(await inspectEntry(at: url, cacheDirectory: cacheDirectory, includePictures: includePictures))
        }
        return results.sorted { $0.modifiedAt != $1.modifiedAt ? $0.modifiedAt > $1.modifiedAt : $0.packageURL.path < $1.packageURL.path }
    }

    private static func inspectEntry(at packageURL: URL, cacheDirectory: URL, includePictures: Bool) async -> ProjectDraftSummary {
        let fallbackName = packageURL.deletingPathExtension().lastPathComponent
        let fsModified = entryModificationDate(at: packageURL)
        func summary(manifest: ProjectManifest? = nil, metadata: ProjectDraftMetadata? = nil,
                     pictureURL: URL? = nil, problem: String? = nil, isBusy: Bool = false) -> ProjectDraftSummary {
            let trimmed = manifest?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ProjectDraftSummary(
                name: trimmed.isEmpty ? fallbackName : trimmed, kind: manifest?.kind, packageURL: packageURL,
                asked: metadata?.asked ?? "", decided: metadata?.decided ?? "", ready: metadata?.ready ?? false,
                modifiedAt: max(fsModified, manifest?.modifiedAt ?? .distantPast),
                pictureURL: pictureURL, problem: problem, isBusy: isBusy
            )
        }
        guard let info = FileStatIdentity.stat(at: packageURL) else { return summary(problem: "Draft package could not be found.") }
        if (info.mode & S_IFMT) == S_IFLNK { return summary(problem: "Symbolic links aren’t supported in Drafts.") }
        guard (info.mode & S_IFMT) == S_IFDIR else { return summary(problem: "Expected a project package directory.") }

        let pictureKey = ProjectDraftPicture.cacheKey(for: packageURL)
        // Said on the Hub, so in plain words and without file names. The rest is for the log.
        func describe(_ error: any Error) -> String {
            LuttyLog.library.warning("A draft can't be read: \(error.localizedDescription, privacy: .private)")
            return switch error as? ProjectError {
            case .projectLocked, .unsupportedSchemaVersion, .unsupportedCapabilities: error.localizedDescription
            default: "This draft is damaged and can’t be opened."
            }
        }
        var problems: [String] = []
        var metadata: ProjectDraftMetadata?
        do { metadata = try readMetadata(in: packageURL) } catch { problems.append(describe(error)) }
        var opened: OpenedProjectPackage?
        var snapshot: LibrarySnapshot?
        var isBusy = false
        do {
            let pkg = try await ProjectPackageStore.open(at: packageURL, readOnly: true, isInUse: true)
            opened = pkg
            do { snapshot = try await loadIsolatedSnapshot(in: packageURL, pathRemap: pkg.pathRemap) }
            catch ProjectError.projectLocked { isBusy = true }
            catch { problems.append(describe(error)) }
        } catch { problems.append(describe(error)) }

        if !problems.isEmpty { return summary(manifest: opened?.manifest, metadata: metadata, problem: problems[0]) }
        if isBusy { return summary(manifest: opened?.manifest, metadata: metadata, isBusy: true) }
        var pictureURL: URL?
        if includePictures {
            pictureURL = await ProjectDraftPicture.cachedPicture(
                for: packageURL, cacheKey: pictureKey, opened: opened, snapshot: snapshot, cacheDirectory: cacheDirectory
            )
        }
        return summary(manifest: opened?.manifest, metadata: metadata, pictureURL: pictureURL)
    }

    /// Reads `edits.sqlite` (+ `-wal`) from a private temporary copy so the package is never modified.
    /// Retries once if a concurrent writer modifies the files mid-copy, then throws `.projectLocked` (busy).
    static func loadIsolatedSnapshot(in packageURL: URL, pathRemap: ProjectPathRemap) async throws -> LibrarySnapshot {
        let editsURL = packageURL.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        guard let initial = FileStatIdentity.stat(at: editsURL) else { return LibrarySnapshot() }
        guard (initial.mode & S_IFMT) == S_IFREG else { throw ProjectError.invalidPackage("Invalid \(ProjectPackageLayout.editsDatabaseFileName) in draft package.") }
        let walURL = URL(fileURLWithPath: editsURL.path + "-wal")
        func stats() -> (FileStatIdentity?, FileStatIdentity?) { (FileStatIdentity.stat(at: editsURL), FileStatIdentity.stat(at: walURL)) }
        for attempt in 0..<2 {
            let before = stats()
            let tempDir = FileManager.default.temporaryDirectory.appending(path: ".lutty-draft-read-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: tempDir) }
            let tempDB = tempDir.appending(path: ProjectPackageLayout.editsDatabaseFileName)
            do {
                try copyRegularNoFollow(from: editsURL, to: tempDB)
                try copyRegularNoFollow(from: walURL, to: URL(fileURLWithPath: tempDB.path + "-wal"), optional: true)
                if stats() != before { throw ProjectError.projectLocked(packageURL.lastPathComponent) }
                let store = LibraryStore(file: tempDB)
                await store.readFollowing(pathRemap)
                do { let snapshot = try await store.loadSnapshot(); await store.close(); return snapshot }
                catch { await store.close(); throw error }
            } catch {
                if stats() != before || (error as? ProjectError) == .projectLocked(packageURL.lastPathComponent) {
                    if attempt == 0 { continue }
                    throw ProjectError.projectLocked(packageURL.lastPathComponent)
                }
                throw error
            }
        }
        throw ProjectError.projectLocked(packageURL.lastPathComponent)
    }

    // MARK: - Create

    /// Makes a Photo & Video draft and closes it. `fill` saves the edits in `libraryStore`, under the paths in `media`.
    /// With `copiesMedia` the files are copied into the package, for a card or phone that will be disconnected.
    /// The draft appears in Drafts only when it is complete. If anything fails, nothing is left behind.
    public static func create(
        name: String, media: [URL], metadata: ProjectDraftMetadata, projectID: UUID = UUID(), copiesMedia: Bool = false,
        exportConfiguration: ProjectExportConfiguration = .newProject(.mediaEdit),
        draftsDirectory: URL = Self.draftsDirectory(),
        fill: @Sendable (inout OpenedProjectPackage) async throws -> Void = { _ in }
    ) async throws -> URL {
        try validateDraftsDirectory(draftsDirectory)
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: draftsDirectory)
        removeUnfinishedDrafts(in: draftsDirectory)
        let staging = draftsDirectory.appending(path: "\(unfinishedPrefix)\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }

        let stagedURL = uniquePackageURL(stem: name, in: staging).url
        var refs = ProjectPathResolver.makeMediaRefs(for: media, packageURL: stagedURL)
        for index in refs.indices { refs[index].addedIndividually = true }
        var manifest = ProjectManifest(id: projectID, name: name, kind: .mediaEdit, mediaItems: refs)
        manifest.viewState.selectedMediaID = refs.first?.id
        let created = try await ProjectPackageStore.create(
            at: stagedURL, manifest: manifest, exportConfiguration: exportConfiguration, batchState: ProjectBatchState()
        )
        let opened = try await ProjectPackageStore.complete(created) { opened in
            try writeMetadata(metadata, in: opened.packageURL)
            try await fill(&opened)
            guard copiesMedia else { return }
            let result = try await ProjectPackageStore.consolidateMedia(in: opened.packageURL, libraryStore: opened.libraryStore)
            // A file that has gone is skipped above, so every copy is compared with its original.
            for ref in refs {
                guard let copy = result.updatedManifest.mediaItems.first(where: { $0.id == ref.id }),
                      copy.packageRelativePath != nil,
                      FileManager.default.contentsEqual(atPath: ref.absolutePath, andPath: copy.absolutePath) else {
                    throw ProjectError.ioFailed("Could not copy ‘\(URL(fileURLWithPath: ref.absolutePath).lastPathComponent)’ into the draft.")
                }
            }
        }
        await opened.libraryStore.checkpointAndClose()
        let packageURL = uniquePackageURL(stem: name, in: draftsDirectory).url
        _ = try await ProjectPackageStore.movePackage(from: stagedURL, to: packageURL)
        return packageURL
    }

    private static let unfinishedPrefix = ".lutty-draft-"

    /// Drafts cut off by a crash would keep their copies for ever. A day is longer than any draft takes to make.
    private static func removeUnfinishedDrafts(in draftsDirectory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: draftsDirectory.path)) ?? []
        for name in names where name.hasPrefix(unfinishedPrefix) {
            let folder = draftsDirectory.appending(path: name, directoryHint: .isDirectory)
            guard let info = FileStatIdentity.stat(at: folder), (info.mode & S_IFMT) == S_IFDIR,
                  Date().timeIntervalSince1970 - TimeInterval(info.mtimeSeconds) > 86_400 else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Update, Keep, Discard & Undo

    public static func update(
        at packageURL: URL, draftsDirectory: URL = Self.draftsDirectory(),
        asked: String? = nil, decided: String? = nil, ready: Bool? = nil
    ) async throws -> ProjectDraftSummary {
        let standardized = try requireDraftPackage(packageURL, in: draftsDirectory)
        return try await withLock(on: standardized) {
            let manifest = try ProjectPackageStore.readValidatedManifest(in: standardized)
            var metadata = try readMetadata(in: standardized)
            if let asked { metadata.asked = asked }
            if let decided { metadata.decided = decided }
            if let ready { metadata.ready = ready }
            try writeMetadata(metadata, in: standardized)
            return ProjectDraftSummary(name: manifest.name, kind: manifest.kind, packageURL: standardized,
                                       asked: metadata.asked, decided: metadata.decided, ready: metadata.ready,
                                       modifiedAt: entryModificationDate(at: standardized))
        }
    }

    public static func keep(
        at packageURL: URL, draftsDirectory: URL = Self.draftsDirectory(),
        projectsDirectory: URL = Self.defaultProjectsDirectory(), recentStore: RecentProjectsStore = .shared,
        cacheDirectory: URL = Self.pictureCacheDirectory()
    ) async throws -> KeptDraft {
        let standardized = try requireDraftPackage(packageURL, in: draftsDirectory)
        return try await withLock(on: standardized) {
            let manifest = try ProjectPackageStore.readValidatedManifest(in: standardized)
            let metadata = try readMetadata(in: standardized)
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: projectsDirectory)
            let preferred = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = uniquePackageURL(stem: preferred.isEmpty ? standardized.deletingPathExtension().lastPathComponent : preferred, in: projectsDirectory)
            let picture = cacheDirectory.appending(path: "\(ProjectDraftPicture.cacheKey(for: standardized)).jpg")
            let moved = try await ProjectPackageStore.movePackage(from: standardized, to: target.url, holdLock: false)
            do { try ProjectPackageStore.removeRegularFileNoFollowIfPresent(at: target.url.appending(path: ProjectPackageLayout.draftFileName)) }
            catch { try await rollbackMove(from: target.url, backTo: standardized, originalError: error) }
            // The project has no picture of its own until it is opened, so it keeps the one the draft was shown with.
            if FileStatIdentity.stat(at: target.url.appending(path: ProjectPackageLayout.thumbnailFileName)) == nil,
               let data = try? Data(contentsOf: picture) {
                try? ProjectPackageStore.saveThumbnail(data, in: target.url)
            }
            _ = try? await recentStore.recordOpen(manifest: moved, packageURL: target.url)
            return KeptDraft(projectID: moved.id, name: moved.name, fromURL: standardized, destinationURL: target.url,
                             renamedForCollision: target.didCollide, draft: metadata)
        }
    }

    public static func undoKeep(
        _ kept: KeptDraft, draftsDirectory: URL = Self.draftsDirectory(), recentStore: RecentProjectsStore = .shared
    ) async throws -> URL {
        try validateDraftsDirectory(draftsDirectory)
        let source = kept.destinationURL.standardizedFileURL
        try requirePackageDirectory(at: source)
        return try await withLock(on: source) {
            let current = try ProjectPackageStore.readValidatedManifest(in: source)
            guard current.id == kept.projectID else { throw ProjectError.invalidPackage("A different project is now at ‘\(source.lastPathComponent)’.") }
            let restoreURL = try restoreDestination(preferred: kept.fromURL, fallbackStem: kept.name, in: draftsDirectory)
            _ = try await ProjectPackageStore.movePackage(from: source, to: restoreURL, holdLock: false)
            do { try writeMetadata(kept.draft, in: restoreURL) }
            catch { try await rollbackMove(from: restoreURL, backTo: source, originalError: error) }
            _ = try? await recentStore.remove(packagePath: source.path)
            _ = try? await recentStore.remove(id: kept.projectID)
            return restoreURL
        }
    }

    public static func discard(
        at packageURL: URL, draftsDirectory: URL = Self.draftsDirectory(),
        allowContainedMedia: Bool = false, confirmHint: String? = nil,
        moveToTrash: ScratchProjectManager.TrashOperation = ScratchProjectManager.systemTrash
    ) async throws -> DiscardedDraft {
        let standardized = try requireDraftPackage(packageURL, in: draftsDirectory)
        let statInfo = FileStatIdentity.stat(at: standardized)
        return try await withLock(on: standardized) {
            let contained = containedMediaPaths(in: standardized)
            if !contained.isEmpty && !allowContainedMedia {
                let count = contained.count
                let sample = contained.prefix(3).joined(separator: ", ") + (count > 3 ? " and \(count - 3) more" : "")
                let suffix = confirmHint.map { " \($0)" } ?? ""
                throw ProjectError.invalidPackage(
                    "This draft holds \(count) media \(count == 1 ? "file" : "files") inside its package (\(sample)), which may be the only copy.\(suffix)"
                )
            }
            let manifest = try? ProjectPackageStore.readValidatedManifest(in: standardized)
            let manifestName = manifest?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = manifestName.isEmpty ? standardized.deletingPathExtension().lastPathComponent : manifestName
            let trashURL: URL
            do { trashURL = try moveToTrash(standardized) }
            catch { throw ProjectError.ioFailed("Could not move draft to the Trash: \(error.localizedDescription)") }
            return DiscardedDraft(projectID: manifest?.id, device: statInfo?.device, inode: statInfo?.inode,
                                  name: name, fromURL: standardized, trashURL: trashURL, containedMediaPaths: contained)
        }
    }

    public static func undoDiscard(_ discarded: DiscardedDraft, draftsDirectory: URL = Self.draftsDirectory()) async throws -> URL {
        try validateDraftsDirectory(draftsDirectory)
        let source = discarded.trashURL.standardizedFileURL
        try requirePackageDirectory(at: source)
        return try await withLock(on: source) {
            let currentManifest = try? ProjectPackageStore.readValidatedManifest(in: source)
            if let expectedID = discarded.projectID {
                guard currentManifest?.id == expectedID else { throw ProjectError.invalidPackage("A different project is now at ‘\(source.lastPathComponent)’.") }
            } else if let dev = discarded.device, let ino = discarded.inode {
                guard let info = FileStatIdentity.stat(at: source), info.device == dev, info.inode == ino else {
                    throw ProjectError.invalidPackage("A different item is now at ‘\(source.lastPathComponent)’.")
                }
            }
            let restoreURL = try restoreDestination(preferred: discarded.fromURL, fallbackStem: discarded.name, in: draftsDirectory)
            if currentManifest != nil {
                _ = try await ProjectPackageStore.movePackage(from: source, to: restoreURL, holdLock: false)
            } else {
                do { try FileManager.default.moveItem(at: source, to: restoreURL) }
                catch { throw ProjectError.ioFailed("Could not put the draft back: \(error.localizedDescription)") }
            }
            return restoreURL
        }
    }

    // MARK: - Helpers

    private static func withLock<T>(on packageURL: URL, _ body: () async throws -> T) async throws -> T {
        let lock = try ProjectPackageStore.acquireLock(for: packageURL, exclusive: true, timeout: .milliseconds(250))
        defer { lock.release() }
        return try await body()
    }

    private static func rollbackMove(from current: URL, backTo original: URL, originalError: any Error) async throws -> Never {
        do { _ = try await ProjectPackageStore.movePackage(from: current, to: original, holdLock: false) }
        catch { throw ProjectError.ioFailed("\(originalError.localizedDescription) Could not put the package back; it is now at ‘\(current.path)’.") }
        throw originalError
    }

    private static func requireDraftPackage(_ url: URL, in draftsDirectory: URL) throws -> URL {
        try validateDraftsDirectory(draftsDirectory)
        let standardized = url.standardizedFileURL
        guard isInDraftsDirectory(standardized, draftsDirectory: draftsDirectory) else {
            throw ProjectError.invalidPackage("‘\(standardized.lastPathComponent)’ is outside the Drafts folder.")
        }
        try requirePackageDirectory(at: standardized)
        return standardized
    }

    private static func requirePackageDirectory(at url: URL) throws {
        guard url.pathExtension.caseInsensitiveCompare(ProjectPackageLayout.fileExtension) == .orderedSame,
              let info = FileStatIdentity.stat(at: url) else {
            throw ProjectError.invalidPackage("Draft ‘\(url.lastPathComponent)’ was not found.")
        }
        if (info.mode & S_IFMT) == S_IFLNK { throw ProjectError.symlinkRejected(url.path) }
        guard (info.mode & S_IFMT) == S_IFDIR else { throw ProjectError.invalidPackage("Expected a project package directory at ‘\(url.lastPathComponent)’.") }
    }

    private static func restoreDestination(preferred: URL, fallbackStem: String, in draftsDirectory: URL) throws -> URL {
        let root = draftsDirectory.standardizedFileURL
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: root)
        if isInDraftsDirectory(preferred, draftsDirectory: root), FileStatIdentity.stat(at: preferred) == nil { return preferred }
        return uniquePackageURL(stem: fallbackStem, in: root).url
    }

    private static func entryModificationDate(at packageURL: URL) -> Date {
        [packageURL, packageURL.appending(path: ProjectPackageLayout.manifestFileName),
         packageURL.appending(path: ProjectPackageLayout.draftFileName),
         packageURL.appending(path: ProjectPackageLayout.editsDatabaseFileName)]
            .compactMap { FileStatIdentity.stat(at: $0) }
            .map { Date(timeIntervalSince1970: TimeInterval($0.mtimeSeconds) + TimeInterval($0.mtimeNanoseconds) / 1_000_000_000) }
            .max() ?? Date()
    }

    private static func copyRegularNoFollow(from source: URL, to destination: URL, optional: Bool = false) throws {
        let srcFD = source.withUnsafeFileSystemRepresentation { $0.map { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1 }
        if srcFD < 0 {
            let code = errno
            if optional && code == ENOENT { return }
            if code == ELOOP { throw ProjectError.symlinkRejected(source.path) }
            throw ProjectError.ioFailed("Could not open ‘\(source.lastPathComponent)’: \(String(cString: strerror(code))).")
        }
        defer { _ = Darwin.close(srcFD) }
        var st = Darwin.stat()
        guard Darwin.fstat(srcFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw ProjectError.invalidPackage("Expected a regular file at ‘\(source.lastPathComponent)’.")
        }
        if destination.withUnsafeFileSystemRepresentation({ p in
            guard let p, fclonefileat(srcFD, AT_FDCWD, p, 0) == 0 else { return false }
            if chmod(p, 0o600) == 0 { return true }
            unlink(p); return false
        }) { return }
        let dstFD = destination.withUnsafeFileSystemRepresentation { $0.map { Darwin.open($0, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600) } ?? -1 }
        guard dstFD >= 0 else { throw ProjectError.ioFailed("Could not stage temporary copy of ‘\(source.lastPathComponent)’.") }
        defer { _ = Darwin.close(dstFD) }
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                var r: Int; repeat { r = Darwin.read(srcFD, base, raw.count) } while r < 0 && errno == EINTR; return r
            }
            if n == 0 { return }
            guard n > 0 else { throw ProjectError.ioFailed("Could not read ‘\(source.lastPathComponent)’.") }
            var off = 0
            while off < n {
                let w = buf.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    var r: Int; repeat { r = Darwin.write(dstFD, base.advanced(by: off), n - off) } while r < 0 && errno == EINTR; return r
                }
                guard w > 0 else { throw ProjectError.ioFailed("Could not write temporary copy of ‘\(source.lastPathComponent)’.") }
                off += w
            }
        }
    }

    private static func nonEmptyEnv(_ key: String, in env: [String: String]) -> String? {
        let trimmed = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
