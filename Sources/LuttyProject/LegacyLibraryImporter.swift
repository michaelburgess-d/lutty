import Darwin
import Foundation
import LuttyFoundation
import OSLog
import LuttyCore
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Summary of legacy per-file edits and folder defaults discovered in global `library.sqlite`
/// for a folder before seeding a new `.luttyproj` package.
public struct LegacyFolderDiscovery: Equatable, Sendable {
    public var folderPath: String
    public var editedFileCount: Int
    public var markedFileCount: Int
    public var momentFileCount: Int
    public var postNoteFileCount: Int
    public var hasFolderDefaults: Bool
    public var totalAffectedFiles: Int

    public init(
        folderPath: String,
        editedFileCount: Int,
        markedFileCount: Int,
        momentFileCount: Int,
        postNoteFileCount: Int,
        hasFolderDefaults: Bool,
        totalAffectedFiles: Int? = nil
    ) {
        self.folderPath = folderPath
        self.editedFileCount = editedFileCount
        self.markedFileCount = markedFileCount
        self.momentFileCount = momentFileCount
        self.postNoteFileCount = postNoteFileCount
        self.hasFolderDefaults = hasFolderDefaults
        self.totalAffectedFiles = totalAffectedFiles
            ?? max(editedFileCount, markedFileCount, momentFileCount, postNoteFileCount)
    }
}

/// Counts returned after non-destructively importing legacy edits into a project's `edits.sqlite`.
public struct LegacyImportResult: Equatable, Sendable {
    public var importedFileCount: Int
    public var importedFolderDefaultsCount: Int

    public init(
        importedFileCount: Int,
        importedFolderDefaultsCount: Int
    ) {
        self.importedFileCount = importedFileCount
        self.importedFolderDefaultsCount = importedFolderDefaultsCount
    }
}

/// Non-destructive migration helpers that read from Lutty v1.1's global `library.sqlite`, legacy
/// `.composite.json` files, and legacy Unify recipe folders (`files.json` + `options.json`) without
/// ever mutating or deleting the legacy source data.
public enum LegacyLibraryImporter: Sendable {

    // MARK: - Folder Edits Discovery & Import

    /// Inspects `legacyStore` read-only for existing per-file records and folder defaults belonging
    /// to `folderURL`. Returns `nil` when the legacy database does not exist or has no matching data.
    public static func discoverLegacyEdits(
        forFolder folderURL: URL,
        recursive: Bool,
        in legacyStore: LibraryStore = .shared
    ) async -> LegacyFolderDiscovery? {
        guard legacyDatabaseExists(for: legacyStore) else { return nil }
        let normalizedFolder = LibraryPathKey.normalizedFolderPath(folderURL.path)
        do {
            let slice = try await legacyStore.loadFolder(normalizedFolder, recursive: recursive)
            let global = try await legacyStore.loadGlobalState()
            let matchingDefaults = matchingFolderDefaults(
                from: global.defaults,
                folderPath: normalizedFolder,
                recursive: recursive
            )
            let affectedFiles = distinctFilePaths(in: slice)
            guard !affectedFiles.isEmpty || !matchingDefaults.isEmpty else {
                return nil
            }
            return LegacyFolderDiscovery(
                folderPath: normalizedFolder,
                editedFileCount: slice.edits.count,
                markedFileCount: slice.marks.count,
                momentFileCount: slice.momentsByFile.count,
                postNoteFileCount: slice.postNotes.count,
                hasFolderDefaults: !matchingDefaults.isEmpty,
                totalAffectedFiles: affectedFiles.count
            )
        } catch {
            LuttyLog.library.warning(
                "Could not inspect legacy library at \(LuttyLog.redactedPath(legacyStore.file), privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    /// Copies all matching per-file edits, moments, marks, enhance prefs, inherited defaults, post
    /// notes, and folder defaults for `folderURL` from `legacyStore` into `targetStore` without
    /// mutating `legacyStore`.
    public static func importFolderEdits(
        forFolder folderURL: URL,
        recursive: Bool,
        from legacyStore: LibraryStore = .shared,
        into targetStore: LibraryStore
    ) async throws -> LegacyImportResult {
        guard legacyDatabaseExists(for: legacyStore) else {
            return LegacyImportResult(importedFileCount: 0, importedFolderDefaultsCount: 0)
        }
        let normalizedFolder = LibraryPathKey.normalizedFolderPath(folderURL.path)
        let slice = try await legacyStore.loadFolder(normalizedFolder, recursive: recursive)
        let global = try await legacyStore.loadGlobalState()
        let matchingDefaults = matchingFolderDefaults(
            from: global.defaults,
            folderPath: normalizedFolder,
            recursive: recursive
        )
        let affectedCount = distinctFilePaths(in: slice).count
        let defaultsCount = matchingDefaults.count
        guard affectedCount > 0 || defaultsCount > 0 else {
            return LegacyImportResult(importedFileCount: 0, importedFolderDefaultsCount: 0)
        }
        try await targetStore.importSlice(slice, folderDefaults: matchingDefaults)
        return LegacyImportResult(
            importedFileCount: affectedCount,
            importedFolderDefaultsCount: defaultsCount
        )
    }

    // MARK: - Legacy Composite Projects

    /// Returns saved `CompositeProject` entries stored in `legacyStore`'s global metadata without
    /// mutating `legacyStore`. Returns `[]` when the legacy database is absent or unreadable.
    public static func discoverLegacyCompositeProjects(
        in legacyStore: LibraryStore = .shared
    ) async -> [CompositeProject] {
        guard legacyDatabaseExists(for: legacyStore) else { return [] }
        do {
            let global = try await legacyStore.loadGlobalState()
            return global.compositeProjects ?? []
        } catch {
            LuttyLog.library.warning(
                "Could not read legacy composite projects from \(LuttyLog.redactedPath(legacyStore.file), privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return []
        }
    }

    /// Creates a `.composite` `.luttyproj` package from a legacy `CompositeProject` and copies any
    /// matching per-source edits from `legacyStore` into the new project's `edits.sqlite`.
    public static func importLegacyCompositeProject(
        _ composite: CompositeProject,
        to packageURL: URL,
        legacyStore: LibraryStore = .shared,
        overwrite: Bool = false
    ) async throws -> OpenedProjectPackage {
        try await createCompositePackage(
            from: composite,
            baseDirectory: nil,
            to: packageURL,
            legacyStore: legacyStore,
            overwrite: overwrite
        )
    }

    /// Loads a standalone legacy `.composite.json` file, creates a `.composite` `.luttyproj` package
    /// at `packageURL`, and copies any matching per-source edits from `legacyStore` into `edits.sqlite`.
    public static func importLegacyCompositeJSON(
        from jsonURL: URL,
        to packageURL: URL,
        legacyStore: LibraryStore = .shared,
        overwrite: Bool = false
    ) async throws -> OpenedProjectPackage {
        let data: Data
        do {
            data = try BoundedInput.readRegularFile(
                jsonURL,
                limit: BoundedInput.manifestByteLimit,
                limitMessage: "The Composite project file exceeds the 16 MiB limit."
            )
        } catch let error as BoundedInput.Invalid {
            throw CompositeProjectError.ioFailed(error.message)
        } catch {
            throw CompositeProjectError.ioFailed(
                "Could not read '\(jsonURL.lastPathComponent)': \(error.localizedDescription)"
            )
        }
        let composite = try CompositeProject.decodeJSON(data)
        return try await createCompositePackage(
            from: composite,
            baseDirectory: jsonURL.deletingLastPathComponent(),
            to: packageURL,
            legacyStore: legacyStore,
            overwrite: overwrite
        )
    }

    // MARK: - Legacy Unify Recipe Folder

    /// Reads a legacy Unify recipe folder (`files.json` + `options.json`) via `UnifyCommit.read(from:)`,
    /// creates a `.reel` `.luttyproj` package at `packageURL`, and copies any matching legacy per-file
    /// edits from `legacyStore` into the project's `edits.sqlite`.
    public static func importLegacyUnifyRecipeFolder(
        from recipeFolderURL: URL,
        to packageURL: URL,
        name: String? = nil,
        legacyStore: LibraryStore = .shared,
        overwrite: Bool = false
    ) async throws -> OpenedProjectPackage {
        let commit = try UnifyCommit.read(from: recipeFolderURL)

        let projectName = resolveReelProjectName(
            explicitName: name,
            commit: commit,
            recipeFolderURL: recipeFolderURL,
            packageURL: packageURL
        )

        var seenPaths: Set<String> = []
        var mediaItems: [ProjectMediaRef] = []
        var filePathsToImport: [String] = []

        for fileURL in commit.files {
            let normalized = LibraryPathKey.normalizedFilePath(fileURL.path)
            guard seenPaths.insert(normalized).inserted else { continue }
            mediaItems.append(
                ProjectPathResolver.makeMediaRef(
                    for: fileURL,
                    packageURL: packageURL,
                    roleHint: "reel-item",
                    createBookmark: true
                )
            )
            filePathsToImport.append(normalized)
        }

        if let soundtrackURL = commit.options.audio.soundtrack {
            let normalized = LibraryPathKey.normalizedFilePath(soundtrackURL.path)
            if seenPaths.insert(normalized).inserted {
                mediaItems.append(
                    ProjectPathResolver.makeMediaRef(
                        for: soundtrackURL,
                        packageURL: packageURL,
                        roleHint: "soundtrack",
                        createBookmark: true
                    )
                )
                filePathsToImport.append(normalized)
            }
        }

        let manifest = ProjectManifest(
            name: projectName,
            kind: .reel,
            mediaItems: mediaItems
        )
        let exportConfiguration = ProjectExportConfiguration.newProject(.reel)
        let unifyState = ProjectUnifyState(commit: commit)

        let created = try await ProjectPackageStore.create(
            at: packageURL,
            manifest: manifest,
            exportConfiguration: exportConfiguration,
            unifyState: unifyState,
            overwrite: overwrite,
            keepsReplaced: true
        )
        return try await ProjectPackageStore.complete(created) {
            try await copyPerFileLegacyEdits(forPaths: filePathsToImport, from: legacyStore, into: $0.libraryStore)
        }
    }

    // MARK: - Private Helpers

    private static func createCompositePackage(
        from composite: CompositeProject,
        baseDirectory: URL?,
        to packageURL: URL,
        legacyStore: LibraryStore,
        overwrite: Bool
    ) async throws -> OpenedProjectPackage {
        try composite.validate()

        var normalizedComposite = composite
        var seenPaths: Set<String> = []
        var mediaItems: [ProjectMediaRef] = []
        var filePathsToImport: [String] = []

        for index in normalizedComposite.sources.indices {
            let source = normalizedComposite.sources[index]
            let resolvedURL = source.resolvedURL(relativeTo: baseDirectory)
            let normalizedPath = LibraryPathKey.normalizedFilePath(resolvedURL.path)
            if baseDirectory != nil {
                normalizedComposite.sources[index].path = normalizedPath
                if let pointerURL = source.resolvedPointerLogURL(relativeTo: baseDirectory) {
                    normalizedComposite.sources[index].pointerLogPath = LibraryPathKey.normalizedFilePath(pointerURL.path)
                }
            }
            if seenPaths.insert(normalizedPath).inserted {
                mediaItems.append(
                    ProjectPathResolver.makeMediaRef(
                        for: resolvedURL,
                        packageURL: packageURL,
                        roleHint: source.role.rawValue,
                        createBookmark: true
                    )
                )
                filePathsToImport.append(normalizedPath)
            }
        }

        if let baseDirectory {
            for index in normalizedComposite.ignoreRegions.indices {
                let rawPath = normalizedComposite.ignoreRegions[index].sourcePath
                let resolved = CompositeSource.resolveFilePath(rawPath, relativeTo: baseDirectory)
                normalizedComposite.ignoreRegions[index].sourcePath = LibraryPathKey.normalizedFilePath(resolved.path)
            }
            for index in normalizedComposite.scenes.indices {
                if case let .image(imagePath) = normalizedComposite.scenes[index].titleCard?.background {
                    let resolved = CompositeSource.resolveFilePath(imagePath, relativeTo: baseDirectory)
                    let normalizedPath = LibraryPathKey.normalizedFilePath(resolved.path)
                    normalizedComposite.scenes[index].titleCard?.background = .image(path: normalizedPath)
                    if seenPaths.insert(normalizedPath).inserted {
                        mediaItems.append(
                            ProjectPathResolver.makeMediaRef(
                                for: resolved,
                                packageURL: packageURL,
                                roleHint: "title-card-background",
                                createBookmark: true
                            )
                        )
                        filePathsToImport.append(normalizedPath)
                    }
                }
            }
        } else {
            for scene in normalizedComposite.scenes {
                if case let .image(imagePath) = scene.titleCard?.background {
                    let resolved = CompositeSource.resolveFilePath(imagePath, relativeTo: nil)
                    let normalizedPath = LibraryPathKey.normalizedFilePath(resolved.path)
                    if seenPaths.insert(normalizedPath).inserted {
                        mediaItems.append(
                            ProjectPathResolver.makeMediaRef(
                                for: resolved,
                                packageURL: packageURL,
                                roleHint: "title-card-background",
                                createBookmark: true
                            )
                        )
                        filePathsToImport.append(normalizedPath)
                    }
                }
            }
        }

        let trimmedName = normalizedComposite.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName = trimmedName.isEmpty ? ProjectKind.composite.untitledName : trimmedName

        let manifest = ProjectManifest(
            name: projectName,
            kind: .composite,
            mediaItems: mediaItems
        )
        let exportConfiguration = ProjectExportConfiguration.newProject(.composite)

        let created = try await ProjectPackageStore.create(
            at: packageURL,
            manifest: manifest,
            exportConfiguration: exportConfiguration,
            compositeProject: normalizedComposite,
            overwrite: overwrite,
            keepsReplaced: true
        )
        return try await ProjectPackageStore.complete(created) {
            try await copyPerFileLegacyEdits(forPaths: filePathsToImport, from: legacyStore, into: $0.libraryStore)
        }
    }

    private static func copyPerFileLegacyEdits(
        forPaths paths: [String],
        from legacyStore: LibraryStore,
        into targetStore: LibraryStore
    ) async throws {
        guard !paths.isEmpty, legacyDatabaseExists(for: legacyStore) else { return }
        let slice = try await legacyStore.loadFiles(paths)
        guard !distinctFilePaths(in: slice).isEmpty else { return }
        try await targetStore.importSlice(slice)
    }

    private static func legacyDatabaseExists(for store: LibraryStore) -> Bool {
        var info = Darwin.stat()
        let rc = store.file.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.lstat(path, &info)
        }
        return rc == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func matchingFolderDefaults(
        from allDefaults: [String: LibrarySnapshot.FolderSettings],
        folderPath: String,
        recursive: Bool
    ) -> [String: LibrarySnapshot.FolderSettings] {
        let emptyDefaults = LibrarySnapshot.FolderSettings()
        var matched: [String: LibrarySnapshot.FolderSettings] = [:]
        for (rawFolder, settings) in allDefaults {
            guard settings != emptyDefaults else { continue }
            let normalized = LibraryPathKey.normalizedFolderPath(rawFolder)
            if normalized == folderPath ||
                (recursive && LibraryPathKey.isDescendant(filePath: normalized, ofFolderPath: folderPath)) {
                matched[normalized] = settings
            }
        }
        return matched
    }

    private static func distinctFilePaths(in slice: LibraryFolderSlice) -> Set<String> {
        var paths = Set(slice.edits.keys)
        paths.formUnion(slice.momentsByFile.keys)
        paths.formUnion(slice.marks.keys)
        paths.formUnion(slice.enhanceByFile.keys)
        paths.formUnion(slice.inheritedDefaults.keys)
        paths.formUnion(slice.postNotes.keys)
        return paths
    }

    private static func resolveReelProjectName(
        explicitName: String?,
        commit: UnifyCommit,
        recipeFolderURL: URL,
        packageURL: URL
    ) -> String {
        if let explicit = explicitName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let cardTitle = commit.options.title?.title.trimmingCharacters(in: .whitespacesAndNewlines), !cardTitle.isEmpty {
            return cardTitle
        }
        let folderName = recipeFolderURL.standardizedFileURL.lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !folderName.isEmpty, folderName != "/" {
            return folderName
        }
        let packageStem = packageURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !packageStem.isEmpty {
            return packageStem
        }
        return ProjectKind.reel.untitledName
    }
}
