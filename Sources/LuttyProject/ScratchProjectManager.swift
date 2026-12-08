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
            exportConfiguration: ProjectExportConfiguration.defaultConfiguration(for: kind),
            overwrite: false
        )
    }

    /// Saves a scratch project to a permanent `.luttyproj` destination and removes the scratch bundle.
    public static func promoteScratch(
        at scratchURL: URL,
        libraryStore: LibraryStore?,
        to destinationURL: URL,
        newName: String? = nil,
        consolidateMedia: Bool = false,
        overwrite: Bool = false
    ) async throws -> OpenedProjectPackage {
        let standardizedScratch = scratchURL.standardizedFileURL
        let promoted = try await ProjectPackageStore.saveAs(
            from: standardizedScratch,
            sourceLibraryStore: libraryStore,
            to: destinationURL,
            newName: newName,
            consolidateMedia: consolidateMedia,
            overwrite: overwrite
        )

        // Only remove the scratch bundle after the destination has been safely created and opened.
        if isRegularProjectDirectory(at: standardizedScratch),
           standardizedScratch.pathExtension == ProjectPackageLayout.fileExtension {
            try? FileManager.default.removeItem(at: standardizedScratch)
        }

        return promoted
    }

    /// Checkpoints and closes `libraryStore`, then deletes `scratchURL` only when it is a non-symlink
    /// `.luttyproj` directory directly inside `root` (and not locked exclusively by another session).
    public static func discardScratch(
        at scratchURL: URL,
        libraryStore: LibraryStore?,
        root: URL = defaultScratchRoot
    ) async {
        if let libraryStore {
            await libraryStore.checkpointAndClose()
        }

        let standardizedScratch = scratchURL.standardizedFileURL
        let standardizedRoot = root.standardizedFileURL

        guard standardizedScratch.pathExtension == ProjectPackageLayout.fileExtension,
              isRegularProjectDirectory(at: standardizedScratch),
              isDirectChild(standardizedScratch, ofDirectory: standardizedRoot),
              !ProjectPackageStore.isLockedExclusively(at: standardizedScratch) else {
            return
        }

        try? FileManager.default.removeItem(at: standardizedScratch)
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

        let queries = [
            "SELECT 1 FROM media_edits LIMIT 1",
            "SELECT 1 FROM media_marks LIMIT 1",
            "SELECT 1 FROM media_moments LIMIT 1",
            "SELECT 1 FROM media_post_notes LIMIT 1",
            "SELECT 1 FROM folder_defaults LIMIT 1",
        ]
        for sql in queries {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                let hasRow = sqlite3_step(stmt) == SQLITE_ROW
                sqlite3_finalize(stmt)
                if hasRow { return true }
            }
        }
        return false
    }
}
