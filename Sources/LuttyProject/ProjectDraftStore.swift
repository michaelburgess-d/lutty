import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

/// Small metadata file (`draft.json`) stored inside a `.luttyproj` package while it waits in Drafts.
public struct ProjectDraftMetadata: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var asked: String
    public var decided: String
    public var ready: Bool
    public var updatedAt: Date

    public init(schemaVersion: Int = Self.currentSchemaVersion, asked: String, decided: String = "",
                ready: Bool = false, updatedAt: Date = Date()) {
        self.schemaVersion = schemaVersion
        self.asked = asked
        self.decided = decided
        self.ready = ready
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, asked, decided, ready, updatedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        guard (1...Self.currentSchemaVersion).contains(version) else {
            throw ProjectError.unsupportedSchemaVersion(found: version, maxSupported: Self.currentSchemaVersion)
        }
        schemaVersion = version
        asked = try c.decode(String.self, forKey: .asked)
        decided = try c.decodeIfPresent(String.self, forKey: .decided) ?? ""
        ready = try c.decodeIfPresent(Bool.self, forKey: .ready) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

/// Snapshot of one entry in the Drafts folder, including damaged entries with their problem.
public struct ProjectDraftSummary: Equatable, Identifiable, Sendable {
    public var id: String { packageURL.path }
    public var projectID: UUID?
    public var name: String
    public var kind: ProjectKind?
    public var packageURL: URL
    public var asked: String
    public var decided: String
    public var ready: Bool
    public var modifiedAt: Date
    public var mediaCount: Int
    public var pictureURL: URL?
    public var pictureNote: String?
    public var problem: String?
    public var isDamaged: Bool { problem != nil }

    public init(projectID: UUID? = nil, name: String, kind: ProjectKind? = nil, packageURL: URL,
                asked: String = "", decided: String = "", ready: Bool = false, modifiedAt: Date,
                mediaCount: Int = 0, pictureURL: URL? = nil, pictureNote: String? = nil, problem: String? = nil) {
        self.projectID = projectID; self.name = name; self.kind = kind
        self.packageURL = packageURL.standardizedFileURL; self.asked = asked; self.decided = decided
        self.ready = ready; self.modifiedAt = modifiedAt; self.mediaCount = mediaCount
        self.pictureURL = pictureURL; self.pictureNote = pictureNote; self.problem = problem
    }
}

/// Result of keeping a draft, holding everything needed to undo it.
public struct KeptDraft: Codable, Equatable, Sendable {
    public var projectID: UUID
    public var name: String
    public var kind: ProjectKind
    public var fromURL: URL
    public var destinationURL: URL
    public var renamedForCollision: Bool
    public var recentAdded: Bool
    public var draft: ProjectDraftMetadata

    public init(projectID: UUID, name: String, kind: ProjectKind, fromURL: URL, destinationURL: URL,
                renamedForCollision: Bool, recentAdded: Bool, draft: ProjectDraftMetadata) {
        self.projectID = projectID; self.name = name; self.kind = kind
        self.fromURL = fromURL.standardizedFileURL; self.destinationURL = destinationURL.standardizedFileURL
        self.renamedForCollision = renamedForCollision; self.recentAdded = recentAdded; self.draft = draft
    }
}

/// Result of discarding a draft to the Trash, holding everything needed to put it back.
public struct DiscardedDraft: Codable, Equatable, Sendable {
    public var name: String
    public var fromURL: URL
    public var trashURL: URL
    public var containedMediaPaths: [String]

    public init(name: String, fromURL: URL, trashURL: URL, containedMediaPaths: [String] = []) {
        self.name = name; self.fromURL = fromURL.standardizedFileURL
        self.trashURL = trashURL.standardizedFileURL; self.containedMediaPaths = containedMediaPaths
    }
}

/// Manages `.luttyproj` drafts waiting in `<Lutty Projects>/Drafts/`.
public enum ProjectDraftStore: Sendable {
    private static let maximumDraftJSONBytes = 1024 * 1024

    // MARK: - Metadata I/O

    public static func readMetadata(in packageURL: URL) throws -> ProjectDraftMetadata {
        let fileURL = packageURL.standardizedFileURL.appending(path: ProjectPackageLayout.draftFileName)
        guard let data = try ProjectPackageStore.readRegularFileNoFollowIfPresent(
            at: fileURL, fileName: ProjectPackageLayout.draftFileName, maxBytes: maximumDraftJSONBytes
        ) else {
            throw ProjectError.invalidPackage("Missing \(ProjectPackageLayout.draftFileName).")
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(ProjectDraftMetadata.self, from: data)
        } catch let error as ProjectError {
            throw error
        } catch {
            throw ProjectError.corruptFile(name: ProjectPackageLayout.draftFileName, detail: error.localizedDescription)
        }
    }

    public static func writeMetadata(_ metadata: ProjectDraftMetadata, in packageURL: URL) throws {
        let standardized = packageURL.standardizedFileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(metadata)
        data.append(0x0A)
        guard data.count <= maximumDraftJSONBytes else {
            throw ProjectError.corruptFile(name: ProjectPackageLayout.draftFileName, detail: "Encoded file exceeds the 1 MiB limit.")
        }
        try ProjectPackageStore.writePrivateAtomicData(
            data, to: standardized.appending(path: ProjectPackageLayout.draftFileName), in: standardized
        )
    }

    // MARK: - Resolution & Contained Media

    /// Resolves a draft path or name inside `draftsDirectory`, rejecting anything outside Drafts.
    public static func resolveDraftURL(
        _ rawTarget: String,
        draftsDirectory: URL = ProjectFolders.draftsDirectory()
    ) throws -> URL {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProjectError.invalidPackage("Draft name or path must not be empty.") }
        let root = draftsDirectory.standardizedFileURL
        if trimmed.contains("/") || trimmed.hasPrefix("~") {
            let candidate = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            guard ProjectFolders.isInDraftsDirectory(candidate, draftsDirectory: root) else {
                throw ProjectError.invalidPackage("‘\(trimmed)’ is outside the Drafts folder.")
            }
            guard FileStatIdentity.stat(at: candidate) != nil else {
                throw ProjectError.invalidPackage("Draft ‘\(candidate.lastPathComponent)’ was not found in Drafts.")
            }
            return candidate
        }

        let ext = ProjectPackageLayout.fileExtension
        let names = [
            trimmed.lowercased().hasSuffix(".\(ext)") ? trimmed : "\(trimmed).\(ext)",
            "\(ProjectFolders.sanitisedPackageStem(trimmed)).\(ext)",
        ]
        for fileName in names {
            let candidate = root.appending(path: fileName, directoryHint: .isDirectory).standardizedFileURL
            if ProjectFolders.isInDraftsDirectory(candidate, draftsDirectory: root),
               FileStatIdentity.stat(at: candidate) != nil {
                return candidate
            }
        }
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) {
            let matches = entries.filter { entry in
                entry.pathExtension.caseInsensitiveCompare(ext) == .orderedSame
                    && (try? ProjectPackageStore.readValidatedManifest(in: entry).name)?
                        .caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if matches.count == 1 { return matches[0].standardizedFileURL }
            if matches.count > 1 {
                throw ProjectError.invalidPackage("More than one draft is named ‘\(trimmed)’. Pass its path instead.")
            }
        }
        throw ProjectError.invalidPackage("Draft ‘\(trimmed)’ was not found in Drafts.")
    }

    /// Lists regular files inside `<package>/media/` and `<package>/takes/` that may be the only copy of media.
    public static func containedMediaPaths(in packageURL: URL) -> [String] {
        let standardized = packageURL.standardizedFileURL
        guard let rootStat = FileStatIdentity.stat(at: standardized), (rootStat.mode & S_IFMT) == S_IFDIR else { return [] }
        let prefix = standardized.path.hasSuffix("/") ? standardized.path : standardized.path + "/"
        var found: [String] = []
        for folderName in [ProjectPackageLayout.mediaDirectoryName, ProjectPackageLayout.takesDirectoryName] {
            let subdir = standardized.appending(path: folderName, directoryHint: .isDirectory)
            guard let subStat = FileStatIdentity.stat(at: subdir), (subStat.mode & S_IFMT) == S_IFDIR,
                  let enumerator = FileManager.default.enumerator(
                      at: subdir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                  ) else { continue }
            for case let itemURL as URL in enumerator {
                let item = itemURL.standardizedFileURL
                guard let info = FileStatIdentity.stat(at: item), (info.mode & S_IFMT) == S_IFREG else { continue }
                found.append(item.path.hasPrefix(prefix) ? String(item.path.dropFirst(prefix.count)) : "\(folderName)/\(item.lastPathComponent)")
            }
        }
        return found.sorted()
    }

    // MARK: - List (strictly read-only)

    /// Lists every `.luttyproj` entry in `draftsDirectory`, newest first, without changing any project.
    public static func list(
        in draftsDirectory: URL = ProjectFolders.draftsDirectory(),
        cacheDirectory: URL = ProjectFolders.draftPictureCacheDirectory(),
        includePictures: Bool = true
    ) async -> [ProjectDraftSummary] {
        let root = draftsDirectory.standardizedFileURL
        guard let rootStat = FileStatIdentity.stat(at: root), (rootStat.mode & S_IFMT) == S_IFDIR,
              let children = try? FileManager.default.contentsOfDirectory(
                  at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
              ) else { return [] }

        let ext = ProjectPackageLayout.fileExtension
        let candidates = children.map(\.standardizedFileURL)
            .filter { $0.pathExtension.caseInsensitiveCompare(ext) == .orderedSame }
        var results: [ProjectDraftSummary] = []
        for packageURL in candidates {
            results.append(await inspectEntry(at: packageURL, cacheDirectory: cacheDirectory, includePictures: includePictures))
        }
        return results.sorted { lhs, rhs in
            lhs.modifiedAt != rhs.modifiedAt ? lhs.modifiedAt > rhs.modifiedAt : lhs.packageURL.path < rhs.packageURL.path
        }
    }

    private static func inspectEntry(
        at packageURL: URL, cacheDirectory: URL, includePictures: Bool
    ) async -> ProjectDraftSummary {
        let fallbackName = packageURL.deletingPathExtension().lastPathComponent
        let fsModified = entryModificationDate(at: packageURL)

        guard let statInfo = FileStatIdentity.stat(at: packageURL) else {
            return ProjectDraftSummary(name: fallbackName, packageURL: packageURL, modifiedAt: fsModified,
                                       pictureNote: "No picture could be made because this draft is missing.",
                                       problem: "Draft package could not be found.")
        }
        let fileType = statInfo.mode & S_IFMT
        if fileType == S_IFLNK {
            return ProjectDraftSummary(name: fallbackName, packageURL: packageURL, modifiedAt: fsModified,
                                       pictureNote: "No picture could be made because symbolic links aren’t supported.",
                                       problem: "Symbolic links aren’t supported in Drafts.")
        }
        guard fileType == S_IFDIR else {
            return ProjectDraftSummary(name: fallbackName, packageURL: packageURL, modifiedAt: fsModified,
                                       pictureNote: "No picture could be made because this item is not a project package.",
                                       problem: "Expected a project package directory.")
        }

        var problems: [String] = []
        var manifest: ProjectManifest?
        do { manifest = try ProjectPackageStore.readValidatedManifest(in: packageURL) }
        catch { problems.append(error.localizedDescription) }

        var metadata: ProjectDraftMetadata?
        do { metadata = try readMetadata(in: packageURL) }
        catch { problems.append(error.localizedDescription) }

        if problems.isEmpty {
            let editsURL = packageURL.appending(path: ProjectPackageLayout.editsDatabaseFileName)
            if let editsStat = FileStatIdentity.stat(at: editsURL) {
                if (editsStat.mode & S_IFMT) != S_IFREG {
                    problems.append("Invalid \(ProjectPackageLayout.editsDatabaseFileName) in draft package.")
                } else {
                    let store = LibraryStore(file: editsURL, isReadOnly: true, isInUse: true)
                    do { _ = try await store.loadGlobalState(); await store.close() }
                    catch { await store.close(); problems.append("Could not read edits database: \(error.localizedDescription)") }
                }
            }
        }

        let trimmedName = manifest?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmedName.isEmpty ? fallbackName : trimmedName
        let modifiedAt = max(fsModified, max(manifest?.modifiedAt ?? .distantPast, metadata?.updatedAt ?? .distantPast))
        var pictureURL: URL?
        var pictureNote: String? = problems.isEmpty ? nil : "No picture could be made because this draft is damaged."
        if problems.isEmpty && includePictures {
            let rendered = await ProjectDraftPicture.cachedPicture(for: packageURL, cacheDirectory: cacheDirectory)
            pictureURL = rendered.url
            pictureNote = rendered.note
        }
        return ProjectDraftSummary(
            projectID: manifest?.id, name: name, kind: manifest?.kind, packageURL: packageURL,
            asked: metadata?.asked ?? "", decided: metadata?.decided ?? "", ready: metadata?.ready ?? false,
            modifiedAt: modifiedAt, mediaCount: manifest?.mediaItems.count ?? 0,
            pictureURL: pictureURL, pictureNote: pictureNote,
            problem: problems.isEmpty ? nil : problems.joined(separator: " ")
        )
    }

    // MARK: - Update, Keep, Discard & Undo

    public static func update(
        at packageURL: URL, draftsDirectory: URL = ProjectFolders.draftsDirectory(),
        asked: String? = nil, decided: String? = nil, ready: Bool? = nil
    ) async throws -> ProjectDraftSummary {
        let standardized = try requireDraftPackage(packageURL, in: draftsDirectory)
        let lock = try ProjectPackageStore.acquireLock(for: standardized, exclusive: true, timeout: .milliseconds(250))
        defer { lock.release() }

        var manifest = try ProjectPackageStore.readValidatedManifest(in: standardized)
        var metadata = try readMetadata(in: standardized)
        if let asked { metadata.asked = asked }
        if let decided { metadata.decided = decided }
        if let ready { metadata.ready = ready }
        let now = Date()
        metadata.updatedAt = now
        try writeMetadata(metadata, in: standardized)
        manifest.modifiedAt = now
        try ProjectPackageStore.saveManifest(manifest, in: standardized)

        return ProjectDraftSummary(
            projectID: manifest.id, name: manifest.name, kind: manifest.kind, packageURL: standardized,
            asked: metadata.asked, decided: metadata.decided, ready: metadata.ready,
            modifiedAt: now, mediaCount: manifest.mediaItems.count
        )
    }

    public static func keep(
        at packageURL: URL,
        draftsDirectory: URL = ProjectFolders.draftsDirectory(),
        projectsDirectory: URL = ProjectFolders.defaultProjectsDirectory(),
        recentStore: RecentProjectsStore = .shared
    ) async throws -> KeptDraft {
        let standardized = try requireDraftPackage(packageURL, in: draftsDirectory)
        let lock = try ProjectPackageStore.acquireLock(for: standardized, exclusive: true, timeout: .milliseconds(250))
        defer { lock.release() }

        let manifest = try ProjectPackageStore.readValidatedManifest(in: standardized)
        let metadata = try readMetadata(in: standardized)
        let preferredStem = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: projectsDirectory)
        let target = ProjectFolders.uniquePackageURL(
            stem: preferredStem.isEmpty ? standardized.deletingPathExtension().lastPathComponent : preferredStem,
            in: projectsDirectory
        )
        let movedManifest = try await ProjectPackageStore.movePackage(from: standardized, to: target.url, holdLock: false)
        try ProjectPackageStore.removeRegularFileNoFollowIfPresent(at: target.url.appending(path: ProjectPackageLayout.draftFileName))
        let recentAdded = (try? await recentStore.recordOpen(manifest: movedManifest, packageURL: target.url)) != nil

        return KeptDraft(
            projectID: movedManifest.id, name: movedManifest.name, kind: movedManifest.kind,
            fromURL: standardized, destinationURL: target.url,
            renamedForCollision: target.didCollide, recentAdded: recentAdded, draft: metadata
        )
    }

    public static func undoKeep(
        _ kept: KeptDraft,
        draftsDirectory: URL = ProjectFolders.draftsDirectory(),
        recentStore: RecentProjectsStore = .shared
    ) async throws -> URL {
        let source = kept.destinationURL.standardizedFileURL
        let lock = try ProjectPackageStore.acquireLock(for: source, exclusive: true, timeout: .milliseconds(250))
        defer { lock.release() }

        let restoreURL = try restoreDestination(preferred: kept.fromURL, fallbackStem: kept.name, in: draftsDirectory)
        _ = try await ProjectPackageStore.movePackage(from: source, to: restoreURL, holdLock: false)
        try writeMetadata(kept.draft, in: restoreURL)
        _ = try? await recentStore.remove(packagePath: source.path)
        _ = try? await recentStore.remove(id: kept.projectID)
        return restoreURL
    }

    public static func discard(
        at packageURL: URL,
        draftsDirectory: URL = ProjectFolders.draftsDirectory(),
        moveToTrash: ScratchProjectManager.TrashOperation? = nil
    ) async throws -> DiscardedDraft {
        let standardized = try requireDraftPackage(packageURL, in: draftsDirectory)
        try requirePackageDirectory(at: standardized)
        let lock = try ProjectPackageStore.acquireLock(for: standardized, exclusive: true, timeout: .milliseconds(250))
        defer { lock.release() }

        let manifestName = (try? ProjectPackageStore.readValidatedManifest(in: standardized).name)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = manifestName.isEmpty ? standardized.deletingPathExtension().lastPathComponent : manifestName
        let contained = containedMediaPaths(in: standardized)
        let trashOperation = moveToTrash ?? ProjectFolders.defaultTrashOperation()
        let trashURL: URL
        do { trashURL = try trashOperation(standardized) }
        catch { throw ProjectError.ioFailed("Could not move draft to the Trash: \(error.localizedDescription)") }
        return DiscardedDraft(name: name, fromURL: standardized, trashURL: trashURL, containedMediaPaths: contained)
    }

    public static func undoDiscard(
        _ discarded: DiscardedDraft,
        draftsDirectory: URL = ProjectFolders.draftsDirectory()
    ) async throws -> URL {
        let source = discarded.trashURL.standardizedFileURL
        try requirePackageDirectory(at: source)
        let lock = try ProjectPackageStore.acquireLock(for: source, exclusive: true, timeout: .milliseconds(250))
        defer { lock.release() }

        let restoreURL = try restoreDestination(preferred: discarded.fromURL, fallbackStem: discarded.name, in: draftsDirectory)
        if (try? ProjectPackageStore.readValidatedManifest(in: source)) != nil {
            _ = try await ProjectPackageStore.movePackage(from: source, to: restoreURL, holdLock: false)
        } else {
            do { try FileManager.default.moveItem(at: source, to: restoreURL) }
            catch { throw ProjectError.ioFailed("Could not put the draft back: \(error.localizedDescription)") }
        }
        return restoreURL
    }

    // MARK: - Helpers

    private static func requireDraftPackage(_ url: URL, in draftsDirectory: URL) throws -> URL {
        let standardized = url.standardizedFileURL
        guard ProjectFolders.isInDraftsDirectory(standardized, draftsDirectory: draftsDirectory) else {
            throw ProjectError.invalidPackage("‘\(standardized.lastPathComponent)’ is outside the Drafts folder.")
        }
        return standardized
    }

    private static func requirePackageDirectory(at url: URL) throws {
        guard url.pathExtension.caseInsensitiveCompare(ProjectPackageLayout.fileExtension) == .orderedSame,
              let info = FileStatIdentity.stat(at: url) else {
            throw ProjectError.invalidPackage("Draft ‘\(url.lastPathComponent)’ was not found.")
        }
        if (info.mode & S_IFMT) == S_IFLNK { throw ProjectError.symlinkRejected(url.path) }
        guard (info.mode & S_IFMT) == S_IFDIR else {
            throw ProjectError.invalidPackage("Expected a project package directory at ‘\(url.lastPathComponent)’.")
        }
    }

    private static func restoreDestination(preferred: URL, fallbackStem: String, in draftsDirectory: URL) throws -> URL {
        let root = draftsDirectory.standardizedFileURL
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: root)
        if ProjectFolders.isInDraftsDirectory(preferred, draftsDirectory: root), FileStatIdentity.stat(at: preferred) == nil {
            return preferred
        }
        return ProjectFolders.uniquePackageURL(stem: fallbackStem, in: root).url
    }

    private static func entryModificationDate(at packageURL: URL) -> Date {
        let urls = [
            packageURL,
            packageURL.appending(path: ProjectPackageLayout.manifestFileName),
            packageURL.appending(path: ProjectPackageLayout.draftFileName),
            packageURL.appending(path: ProjectPackageLayout.editsDatabaseFileName),
        ]
        var latest = Date.distantPast
        for url in urls {
            if let info = FileStatIdentity.stat(at: url) {
                let date = Date(timeIntervalSince1970: TimeInterval(info.mtimeSeconds) + TimeInterval(info.mtimeNanoseconds) / 1_000_000_000)
                if date > latest { latest = date }
            }
        }
        return latest == .distantPast ? Date() : latest
    }
}
