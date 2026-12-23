import Foundation
import LuttyFoundation
import LuttyCore
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Makes a `.luttyproj` package from a Composite, a standalone `.composite.json` file, or a folder of Reel settings
/// (`files.json` + `options.json`). What it reads from is never changed.
public enum ProjectImporter: Sendable {

    // MARK: - Composite

    /// The sources' saved edits in `editsFrom`, if any, are copied into the new project.
    public static func importComposite(
        _ composite: CompositeProject,
        to packageURL: URL,
        editsFrom: LibraryStore? = nil,
        overwrite: Bool = false
    ) async throws -> OpenedProjectPackage {
        try await createCompositePackage(
            from: composite,
            baseDirectory: nil,
            to: packageURL,
            editsFrom: editsFrom,
            overwrite: overwrite
        )
    }

    public static func importCompositeFile(
        from jsonURL: URL,
        to packageURL: URL,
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
            editsFrom: nil,
            overwrite: overwrite
        )
    }

    // MARK: - Reel

    public static func importReelFolder(
        from recipeFolderURL: URL,
        to packageURL: URL,
        name: String? = nil,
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
                }
        }

        let manifest = ProjectManifest(
            name: projectName,
            kind: .reel,
            mediaItems: mediaItems
        )
        let exportConfiguration = ProjectExportConfiguration.newProject(.reel)
        let unifyState = ProjectUnifyState(commit: commit)

        return try await ProjectPackageStore.create(
            at: packageURL,
            manifest: manifest,
            exportConfiguration: exportConfiguration,
            unifyState: unifyState,
            overwrite: overwrite
        )
    }

    // MARK: - Private Helpers

    private static func createCompositePackage(
        from composite: CompositeProject,
        baseDirectory: URL?,
        to packageURL: URL,
        editsFrom: LibraryStore?,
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
            guard let editsFrom else { return }
            try await copyEdits(forPaths: filePathsToImport, from: editsFrom, into: $0.libraryStore)
        }
    }

    private static func copyEdits(
        forPaths paths: [String], from source: LibraryStore, into target: LibraryStore
    ) async throws {
        guard !paths.isEmpty else { return }
        let slice = try await source.loadFiles(paths)
        if slice != LibraryFolderSlice() { try await target.importSlice(slice) }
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
