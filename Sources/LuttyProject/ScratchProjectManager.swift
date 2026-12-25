import Darwin
import Foundation
import LuttyFoundation
import SQLite3
import LuttyCore
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Lightweight summary of a recoverable unsaved scratch project under `Lutty/Scratch/`.
public struct ScratchProjectSummary: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let packageURL: URL
    public let name: String
    public let kind: ProjectKind
    public let modifiedAt: Date
    public let mediaCount: Int

    public init(
        id: UUID,
        packageURL: URL,
        name: String,
        kind: ProjectKind,
        modifiedAt: Date,
        mediaCount: Int
    ) {
        self.id = id
        self.packageURL = packageURL
        self.name = name
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.mediaCount = mediaCount
    }
}

/// A project that was moved to the Trash, with what is needed to put it back.
public struct TrashedProject: Equatable, Sendable {
    public let name: String
    /// Where the project was, and where `ScratchProjectManager.putBack(_:)` returns it.
    public let originalURL: URL
    public let trashURL: URL

    public init(name: String, originalURL: URL, trashURL: URL) {
        self.name = name
        self.originalURL = originalURL
        self.trashURL = trashURL
    }
}

/// Why a project could not be moved to the Trash or put back. The project is left where it was.
public enum ProjectTrashError: LocalizedError, Equatable, Sendable {
    case notFound
    case openElsewhere
    case trashUnavailable(String)
    case putBackFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: "This project was already moved or deleted."
        case .openElsewhere: "This project is open in another copy of Lutty. Close it there first."
        case .trashUnavailable(let reason): "The project couldn’t be moved to the Trash. \(reason)"
        case .putBackFailed(let reason): "The project couldn’t be put back. \(reason)"
        }
    }
}

/// Manages lifecycle and crash recovery for temporary unsaved `.luttyproj` scratch packages.
public enum ScratchProjectManager: Sendable {
    public static var defaultScratchRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Lutty/Scratch", directoryHint: .isDirectory)
    }

    /// Creates a new isolated scratch `.luttyproj` package inside `root`.
    public static func createScratch(
        kind: ProjectKind,
        name: String? = nil,
        root: URL = defaultScratchRoot
    ) async throws -> OpenedProjectPackage {
        let standardizedRoot = root.standardizedFileURL
        try ProjectPackageStore.ensureNonSymlinkDirectory(at: standardizedRoot)

        let projectID = UUID()
        let packageURL = standardizedRoot.appending(
            path: "\(projectID.uuidString).\(ProjectPackageLayout.fileExtension)",
            directoryHint: .isDirectory
        ).standardizedFileURL

        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (trimmedName?.isEmpty == false) ? trimmedName! : kind.untitledName
        let now = Date()
        let manifest = ProjectManifest(
            id: projectID,
            name: resolvedName,
            kind: kind,
            createdAt: now,
            modifiedAt: now
        )

        return try await ProjectPackageStore.create(
            at: packageURL,
            manifest: manifest,
            exportConfiguration: ProjectExportConfiguration.newProject(kind),
            overwrite: false
        )
    }

    /// Saves a scratch project to a permanent `.luttyproj` destination and removes the scratch bundle. With
    /// `removesScratch` false it stays, so its project can still be used until the copy is ready to take over. Call
    /// `removePromotedScratch(at:libraryStore:)` then.
    public static func promoteScratch(
        at scratchURL: URL,
        libraryStore: LibraryStore?,
        to destinationURL: URL,
        newName: String? = nil,
        consolidateMedia: Bool = false,
        overwrite: Bool = false,
        keepsReplaced: Bool = false,
        removesScratch: Bool = true
    ) async throws -> OpenedProjectPackage {
        let standardizedScratch = scratchURL.standardizedFileURL
        let promoted = try await ProjectPackageStore.saveAs(
            from: standardizedScratch,
            sourceLibraryStore: libraryStore,
            to: destinationURL,
            newName: newName,
            consolidateMedia: consolidateMedia,
            overwrite: overwrite,
            keepsReplaced: keepsReplaced
        )

        // Only remove the scratch bundle after the destination has been safely created and opened.
        if removesScratch {
            await removePromotedScratch(at: standardizedScratch, libraryStore: libraryStore)
        }

        return promoted
    }

    /// Deletes a scratch bundle whose project now lives somewhere else, with everything in it.
    public static func removePromotedScratch(at scratchURL: URL, libraryStore: LibraryStore?) async {
        let standardized = scratchURL.standardizedFileURL
        guard isRegularProjectDirectory(at: standardized),
              standardized.pathExtension == ProjectPackageLayout.fileExtension else { return }
        await libraryStore?.retire()
        try? FileManager.default.removeItem(at: standardized)
    }

    /// Clears up after a project that was made to be opened straight away, when it wasn’t: the person cancelled a
    /// question about the project they had open. Left behind, it would come back on the Project Hub as unsaved work.
    /// Returns `true` when `packageURL` is the open project, so there was nothing to clear up.
    public static func settleNewScratch(
        at packageURL: URL,
        openProject: URL?,
        root: URL = defaultScratchRoot
    ) async -> Bool {
        if openProject?.standardizedFileURL == packageURL.standardizedFileURL { return true }
        await discardScratch(at: packageURL, libraryStore: nil, root: root)
        return false
    }

    /// Moves a file to the Trash and returns where it went. Tests pass their own, so they never use the real Trash.
    public typealias TrashOperation = @Sendable (URL) throws -> URL

    public static let systemTrash: TrashOperation = { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        guard let trashed else { throw CocoaError(.fileNoSuchFile) }
        return (trashed as URL).standardizedFileURL
    }

    /// Trash mover honouring `LUTTY_TRASH_DIR` in tests and CLI scenarios so they never touch the real Trash.
    public static func defaultTrash(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TrashOperation {
        guard let raw = environment["LUTTY_TRASH_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return systemTrash }
        let trashRoot = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        return { url in
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: trashRoot)
            let target = ProjectDraftStore.uniquePackageURL(stem: url.deletingPathExtension().lastPathComponent, in: trashRoot).url
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    /// Moves any project file to the Trash. `libraryStore` is closed for good first and project files are only
    /// written into a folder that exists, so nothing can write to `packageURL` afterwards. Throws, leaving the
    /// project in place, when it can't be moved.
    public static func trashProject(
        at packageURL: URL,
        libraryStore: LibraryStore?,
        moveToTrash: TrashOperation = systemTrash
    ) async throws -> URL {
        await libraryStore?.retire()
        let standardized = packageURL.standardizedFileURL
        guard standardized.pathExtension == ProjectPackageLayout.fileExtension,
              isRegularProjectDirectory(at: standardized) else {
            throw ProjectTrashError.notFound
        }
        guard !ProjectPackageStore.isLockedExclusively(at: standardized) else {
            throw ProjectTrashError.openElsewhere
        }
        do {
            return try moveToTrash(standardized)
        } catch {
            throw ProjectTrashError.trashUnavailable(error.localizedDescription)
        }
    }

    /// Moves an unsaved project to the Trash, as `trashProject` does, under the name the person knows it by.
    public static func trashScratch(
        at scratchURL: URL,
        libraryStore: LibraryStore?,
        root: URL = defaultScratchRoot,
        moveToTrash: TrashOperation = systemTrash
    ) async throws -> TrashedProject {
        await libraryStore?.retire()
        let original = scratchURL.standardizedFileURL
        guard original.pathExtension == ProjectPackageLayout.fileExtension,
              isRegularProjectDirectory(at: original),
              isDirectChild(original, ofDirectory: root.standardizedFileURL) else {
            throw ProjectTrashError.notFound
        }
        guard !ProjectPackageStore.isLockedExclusively(at: original) else {
            throw ProjectTrashError.openElsewhere
        }

        let name = (try? ProjectPackageStore.readValidatedManifest(in: original).name)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = name.isEmpty ? "Untitled Project" : name
        // Unsaved projects are stored under an ID, which nobody would recognise in the Trash.
        let fileName = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines))
        let named = root.standardizedFileURL.appending(
            path: "\(fileName.isEmpty ? "Untitled Project" : String(fileName.prefix(60))).\(ProjectPackageLayout.fileExtension)",
            directoryHint: .isDirectory
        )
        var item = original
        if FileStatIdentity.stat(at: named) == nil,
           (try? FileManager.default.moveItem(at: original, to: named)) != nil {
            item = named
        }
        do {
            return TrashedProject(name: title, originalURL: original, trashURL: try await trashProject(at: item, libraryStore: nil, moveToTrash: moveToTrash))
        } catch {
            if item != original {
                try? FileManager.default.moveItem(at: item, to: original)
            }
            throw error
        }
    }

    /// Returns a trashed project to where it was, ready to be opened again.
    public static func putBack(_ project: TrashedProject) throws {
        guard isRegularProjectDirectory(at: project.trashURL) else { throw ProjectTrashError.notFound }
        do {
            try ProjectPackageStore.ensureNonSymlinkDirectory(at: project.originalURL.deletingLastPathComponent())
            try FileManager.default.moveItem(at: project.trashURL, to: project.originalURL)
        } catch {
            throw ProjectTrashError.putBackFailed(error.localizedDescription)
        }
    }

    /// Whether an unsaved project on disk holds anything a person made.
    public static func hasWork(at scratchURL: URL) -> Bool {
        let standardized = scratchURL.standardizedFileURL
        guard let manifest = try? ProjectPackageStore.readValidatedManifest(in: standardized) else { return true }
        return hasRecoverableWork(manifest: manifest, in: standardized)
    }

    /// Deletes an unsaved project for good. Only for projects nobody changed, or after the person agreed to a
    /// permanent delete; everything else goes through `trashScratch`.
    ///
    /// Closes `libraryStore` for good, then deletes `scratchURL` only when it is a non-symlink
    /// `.luttyproj` directory directly inside `root` (and not locked exclusively by another session). Returns
    /// `false` when it is still there.
    @discardableResult
    public static func discardScratch(
        at scratchURL: URL,
        libraryStore: LibraryStore?,
        root: URL = defaultScratchRoot
    ) async -> Bool {
        await libraryStore?.retire()

        let standardizedScratch = scratchURL.standardizedFileURL
        let standardizedRoot = root.standardizedFileURL

        guard standardizedScratch.pathExtension == ProjectPackageLayout.fileExtension,
              isRegularProjectDirectory(at: standardizedScratch),
              isDirectChild(standardizedScratch, ofDirectory: standardizedRoot),
              !ProjectPackageStore.isLockedExclusively(at: standardizedScratch) else {
            return !FileManager.default.fileExists(atPath: standardizedScratch.path)
        }

        try? FileManager.default.removeItem(at: standardizedScratch)
        return !FileManager.default.fileExists(atPath: standardizedScratch.path)
    }

    /// Discovers abandoned, non-empty/mutated scratch projects in `root` that are not currently locked
    /// exclusively by a live process, sorted by `modifiedAt` descending.
    public static func discoverRecoverableScratchProjects(
        in root: URL = defaultScratchRoot
    ) -> [ScratchProjectSummary] {
        let standardizedRoot = root.standardizedFileURL
        guard isRegularProjectDirectory(at: standardizedRoot) else {
            return []
        }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: standardizedRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var summaries: [ScratchProjectSummary] = []
        for childURL in children {
            let standardizedChild = childURL.standardizedFileURL
            guard standardizedChild.pathExtension == ProjectPackageLayout.fileExtension,
                  isRegularProjectDirectory(at: standardizedChild),
                  !ProjectPackageStore.isLockedExclusively(at: standardizedChild),
                  let manifest = try? ProjectPackageStore.readValidatedManifest(in: standardizedChild),
                  hasRecoverableWork(manifest: manifest, in: standardizedChild) else {
                continue
            }

            summaries.append(
                ScratchProjectSummary(
                    id: manifest.id,
                    packageURL: standardizedChild,
                    name: manifest.name,
                    kind: manifest.kind,
                    modifiedAt: manifest.modifiedAt,
                    mediaCount: manifest.mediaItems.count
                )
            )
        }

        return summaries.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    // MARK: - Private Helpers

    private static func isRegularProjectDirectory(at url: URL) -> Bool {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &st)
        }
        return rc == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isDirectChild(_ childURL: URL, ofDirectory rootURL: URL) -> Bool {
        guard let realRoot = ProjectPathResolver.realPath(of: rootURL),
              let realParent = ProjectPathResolver.realPath(of: childURL.deletingLastPathComponent()) else {
            return false
        }
        return realParent == realRoot
    }

    private static func hasRecoverableWork(manifest: ProjectManifest, in packageURL: URL) -> Bool {
        if !manifest.mediaItems.isEmpty || manifest.linkedFolder != nil {
            return true
        }
        if manifest.modifiedAt.timeIntervalSince(manifest.createdAt) > 0.5 {
            return true
        }

        let sidecarNames = [
            ProjectPackageLayout.unifyStateFileName,
            ProjectPackageLayout.compositeProjectFileName,
            ProjectPackageLayout.recordStateFileName,
            ProjectPackageLayout.batchStateFileName,
            ProjectPackageLayout.collectionsFileName,
        ]
        for fileName in sidecarNames {
            if FileStatIdentity.stat(at: packageURL.appending(path: fileName)) != nil {
                return true
            }
        }

        let managedSubdirs = [
            ProjectPackageLayout.mediaDirectoryName,
            ProjectPackageLayout.takesDirectoryName,
        ]
        for subdir in managedSubdirs {
            let dirURL = packageURL.appending(path: subdir)
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path), !contents.isEmpty {
                return true
            }
        }

        return hasPersistedSQLiteEdits(in: packageURL)
    }

    private static func hasPersistedSQLiteEdits(in packageURL: URL) -> Bool {
        let editsURL = packageURL.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        guard let statInfo = FileStatIdentity.stat(at: editsURL),
              (statInfo.mode & S_IFMT) == S_IFREG else {
            return false
        }

        var conn: OpaquePointer?
        let status = editsURL.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(path, &conn, SQLITE_OPEN_READONLY, nil)
        }
        guard status == SQLITE_OK, let conn else {
            if let conn { sqlite3_close(conn) }
            return false
        }
        defer { sqlite3_close(conn) }

        /// Whether the query has a row, or nil when the database has no such tables.
        func hasRow(_ sql: String) -> Bool? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW
        }
        let tables = ["media_edits", "media_moments", "media_post_notes", "folder_defaults"]
        if tables.contains(where: { hasRow("SELECT 1 FROM \($0) LIMIT 1") == true }) { return true }
        // Five stars that Lutty read from a photo are not the person's work. Every other mark is, and so is clearing them.
        let marked = hasRow("""
            SELECT 1 FROM media_marks LEFT JOIN media_stars USING (file_path)
            WHERE mark <> 'pick' OR stars IS NULL OR stars < 5 LIMIT 1
            """) ?? hasRow("SELECT 1 FROM media_marks LIMIT 1") ?? false
        return marked || hasRow("""
            SELECT 1 FROM media_stars LEFT JOIN media_marks USING (file_path)
            WHERE shows_both = 1 OR (stars >= 5 AND mark IS NULL) LIMIT 1
            """) == true
    }
}
