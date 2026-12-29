import Darwin
import Foundation
import LuttyFoundation
import os
import LuttyCollection
import LuttyCore
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Canonical filenames, subdirectories, extension, and UTType for a `.luttyproj` directory package.
public enum ProjectPackageLayout: Sendable {
    public static let fileExtension = "luttyproj"
    public static let utTypeIdentifier = "com.michaelburgess-d.lutty.project"
    public static let manifestFileName = "project.json"
    public static let editsDatabaseFileName = "edits.sqlite"
    public static let exportConfigFileName = "export.json"
    public static let unifyStateFileName = "unify.json"
    public static let compositeProjectFileName = "composite.json"
    public static let recordStateFileName = "record.json"
    public static let batchStateFileName = "batch.json"
    public static let collectionsFileName = "collections.json"
    public static let clipsFileName = "clips.json"
    public static let cliHistoryFileName = "cli-history.json"
    public static let draftFileName = "draft.json"
    public static let thumbnailFileName = "thumbnail.jpg"
    public static let lockFileName = ".project.lock"
    public static let mediaDirectoryName = "media"
    public static let takesDirectoryName = "takes"
    public static let stylesDirectoryName = "styles"
    public static let workflowsDirectoryName = "workflows"
}

/// Structural and media-resolution validation report for a `.luttyproj` package.
public struct ProjectValidationReport: Codable, Equatable, Sendable {
    public var packagePath: String
    public var isValid: Bool
    public var schemaVersion: Int?
    public var kind: ProjectKind?
    public var name: String?
    public var mediaCount: Int
    public var resolvedCount: Int
    public var missingCount: Int
    public var issues: [String]
    public var diskUsageBytes: Int64

    public init(
        packagePath: String,
        isValid: Bool,
        schemaVersion: Int? = nil,
        kind: ProjectKind? = nil,
        name: String? = nil,
        mediaCount: Int = 0,
        resolvedCount: Int = 0,
        missingCount: Int = 0,
        issues: [String] = [],
        diskUsageBytes: Int64 = 0
    ) {
        self.packagePath = packagePath
        self.isValid = isValid
        self.schemaVersion = schemaVersion
        self.kind = kind
        self.name = name
        self.mediaCount = mediaCount
        self.resolvedCount = resolvedCount
        self.missingCount = missingCount
        self.issues = issues
        self.diskUsageBytes = diskUsageBytes
    }
}

/// Summary returned by `ProjectPackageStore.consolidateMedia(...)`.
public struct ProjectConsolidationResult: Codable, Equatable, Sendable {
    public var copiedMediaCount: Int
    public var copiedStyleCount: Int
    public var skippedCount: Int
    public var bytesCopied: Int64
    public var updatedManifest: ProjectManifest
    public var dryRun: Bool
    /// Where the copied files went, for anything held in memory that names them.
    public var pathRemap: ProjectPathRemap

    public init(
        copiedMediaCount: Int,
        copiedStyleCount: Int,
        skippedCount: Int,
        bytesCopied: Int64,
        updatedManifest: ProjectManifest,
        dryRun: Bool,
        pathRemap: ProjectPathRemap = ProjectPathRemap()
    ) {
        self.copiedMediaCount = copiedMediaCount
        self.copiedStyleCount = copiedStyleCount
        self.skippedCount = skippedCount
        self.bytesCopied = bytesCopied
        self.updatedManifest = updatedManifest
        self.dryRun = dryRun
        self.pathRemap = pathRemap
    }
}

/// Loaded `.luttyproj` package state paired with its project-scoped `LibraryStore`.
public struct OpenedProjectPackage: Sendable {
    public var packageURL: URL
    public var manifest: ProjectManifest
    public var exportConfiguration: ProjectExportConfiguration
    public var unifyState: ProjectUnifyState?
    public var compositeProject: CompositeProject?
    public var recordState: ProjectRecordState?
    public var batchState: ProjectBatchState?
    public var collections: ProjectCollections?
    public var clips: ProjectClipSequences?
    public var resolvedMedia: [ResolvedMediaRef]
    public var resolvedLinkedFolder: URL?
    public var libraryStore: LibraryStore
    public var remappedEditCount: Int
    /// What moved since the project was last written, already applied to everything here.
    public var pathRemap: ProjectPathRemap
    /// Nothing may be written to this package.
    public var isReadOnly: Bool
    /// Where the project this one replaced is kept until the copy is in use. See `ProjectPackageStore.saveAs`.
    public var replacedPackageURL: URL?

    public init(
        packageURL: URL,
        manifest: ProjectManifest,
        exportConfiguration: ProjectExportConfiguration,
        unifyState: ProjectUnifyState? = nil,
        compositeProject: CompositeProject? = nil,
        recordState: ProjectRecordState? = nil,
        batchState: ProjectBatchState? = nil,
        collections: ProjectCollections? = nil,
        clips: ProjectClipSequences? = nil,
        resolvedMedia: [ResolvedMediaRef] = [],
        resolvedLinkedFolder: URL? = nil,
        libraryStore: LibraryStore,
        remappedEditCount: Int = 0,
        pathRemap: ProjectPathRemap = ProjectPathRemap(),
        isReadOnly: Bool = false
    ) {
        self.packageURL = packageURL
        self.manifest = manifest
        self.exportConfiguration = exportConfiguration
        self.unifyState = unifyState
        self.compositeProject = compositeProject
        self.recordState = recordState
        self.batchState = batchState
        self.collections = collections
        self.clips = clips
        self.resolvedMedia = resolvedMedia
        self.resolvedLinkedFolder = resolvedLinkedFolder
        self.libraryStore = libraryStore
        self.remappedEditCount = remappedEditCount
        self.pathRemap = pathRemap
        self.isReadOnly = isReadOnly
    }
}

/// Cross-process POSIX `flock` lease on `<Project>.luttyproj/.project.lock`.
/// Holds the open descriptor until `release()` is called or the handle deallocates.
public final class ProjectPackageLockHandle: @unchecked Sendable {
    public let lockFileURL: URL
    public let isExclusive: Bool
    private let descriptor: OSAllocatedUnfairLock<Int32>

    internal init(lockFileURL: URL, descriptor: Int32, isExclusive: Bool) {
        self.lockFileURL = lockFileURL
        self.isExclusive = isExclusive
        self.descriptor = OSAllocatedUnfairLock(initialState: descriptor)
    }

    public var isActive: Bool {
        descriptor.withLock { $0 >= 0 }
    }

    public func release() {
        let fd = descriptor.withLock { current -> Int32 in
            let old = current
            current = -1
            return old
        }
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            _ = Darwin.close(fd)
        }
    }

    deinit {
        release()
    }
}

/// Hardened atomic reader/writer and lifecycle store for `.luttyproj` directory packages.
public enum ProjectPackageStore: Sendable {
    public static let maximumJSONBytes = 32 * 1024 * 1024
    private static let readChunkSize = 64 * 1024

    // MARK: - Create & Open

    /// Creates a new `.luttyproj` package at `packageURL`, writes `project.json`, `export.json`, optional
    /// sidecars, and initializes the project-scoped `edits.sqlite` database.
    ///
    /// With `overwrite`, a project already there is put back if this fails. When there is more to fill in, pass
    /// `keepsReplaced` and finish with `complete(_:_:)`.
    public static func create(
        at packageURL: URL,
        manifest: ProjectManifest,
        exportConfiguration: ProjectExportConfiguration? = nil,
        unifyState: ProjectUnifyState? = nil,
        compositeProject: CompositeProject? = nil,
        recordState: ProjectRecordState? = nil,
        batchState: ProjectBatchState? = nil,
        overwrite: Bool = false,
        keepsReplaced: Bool = false
    ) async throws -> OpenedProjectPackage {
        let standardizedPackage = packageURL.standardizedFileURL
        var validatedManifest = try validateManifest(manifest, supportedCapabilities: ProjectCapability.supported)
        validatedManifest.packagePath = storedPackagePath(standardizedPackage)
        let effectiveExport = exportConfiguration ?? ProjectExportConfiguration.newProject(validatedManifest.kind)

        try validateDestinationForReplace(at: standardizedPackage, overwrite: overwrite)
        let parentDirectory = standardizedPackage.deletingLastPathComponent()
        try ensureNonSymlinkDirectory(at: parentDirectory)
        let stagingURL = parentDirectory.appending(
            path: ".lutty-create-\(UUID().uuidString).tmp",
            directoryHint: .isDirectory
        )

        var stagingPublished = false
        defer {
            if !stagingPublished {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }
        try createPrivateDirectory(at: stagingURL)

        try writeJSON(
            validatedManifest,
            to: stagingURL.appending(path: ProjectPackageLayout.manifestFileName),
            in: stagingURL,
            fileName: ProjectPackageLayout.manifestFileName
        )
        try writeJSON(
            effectiveExport,
            to: stagingURL.appending(path: ProjectPackageLayout.exportConfigFileName),
            in: stagingURL,
            fileName: ProjectPackageLayout.exportConfigFileName
        )
        if let unifyState {
            try writeJSON(
                unifyState,
                to: stagingURL.appending(path: ProjectPackageLayout.unifyStateFileName),
                in: stagingURL,
                fileName: ProjectPackageLayout.unifyStateFileName
            )
        }
        if let compositeProject {
            try saveCompositeProject(compositeProject, in: stagingURL)
        }
        if let recordState {
            try writeJSON(
                recordState,
                to: stagingURL.appending(path: ProjectPackageLayout.recordStateFileName),
                in: stagingURL,
                fileName: ProjectPackageLayout.recordStateFileName
            )
        }
        if let batchState {
            try writeJSON(
                batchState,
                to: stagingURL.appending(path: ProjectPackageLayout.batchStateFileName),
                in: stagingURL,
                fileName: ProjectPackageLayout.batchStateFileName
            )
        }

        let stagedEditsURL = stagingURL.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        let stagedLibraryStore = LibraryStore(file: stagedEditsURL)
        do {
            _ = try await stagedLibraryStore.loadGlobalState()
        } catch {
            await stagedLibraryStore.close()
            throw ProjectError.ioFailed("Could not initialise project edits database: \(error.localizedDescription)")
        }
        await stagedLibraryStore.checkpointAndClose()

        let replaced = try publish(stagingURL, at: standardizedPackage, overwrite: overwrite)
        stagingPublished = true

        let editsURL = standardizedPackage.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        let libraryStore = LibraryStore(file: editsURL)
        do {
            _ = try await libraryStore.loadGlobalState()
        } catch {
            await libraryStore.close()
            if let replaced {
                putBack(replaced, at: standardizedPackage)
            } else {
                try? FileManager.default.removeItem(at: standardizedPackage)
            }
            throw ProjectError.ioFailed("Could not initialise project edits database: \(error.localizedDescription)")
        }

        let resolvedMedia = ProjectPathResolver.resolve(
            mediaRefs: validatedManifest.mediaItems, packageURL: standardizedPackage)
        let resolvedFolder = validatedManifest.linkedFolder.flatMap {
            ProjectPathResolver.resolve(folderRef: $0, packageURL: standardizedPackage).url
        }

        var opened = OpenedProjectPackage(
            packageURL: standardizedPackage,
            manifest: validatedManifest,
            exportConfiguration: effectiveExport,
            unifyState: unifyState,
            compositeProject: compositeProject,
            recordState: recordState,
            batchState: batchState,
            resolvedMedia: resolvedMedia,
            resolvedLinkedFolder: resolvedFolder,
            libraryStore: libraryStore,
            remappedEditCount: 0,
            isReadOnly: false
        )
        opened.replacedPackageURL = replaced
        if !keepsReplaced { finishReplacing(&opened) }
        return opened
    }

    /// Opens an existing `.luttyproj` package, validates its manifest and capabilities, loads sidecars,
    /// resolves media references, opens `edits.sqlite`, and remaps relocated paths unless `readOnly` is true.
    public static func open(
        at packageURL: URL,
        readOnly: Bool = false,
        isInUse: Bool = false,
        supportedCapabilities: Set<String> = ProjectCapability.supported
    ) async throws -> OpenedProjectPackage {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)

        let manifestURL = standardizedPackage.appending(path: ProjectPackageLayout.manifestFileName)
        let rawManifest: ProjectManifest = try readRequiredJSON(
            ProjectManifest.self,
            from: manifestURL,
            fileName: ProjectPackageLayout.manifestFileName,
            missingError: .invalidPackage("Missing \(ProjectPackageLayout.manifestFileName).")
        )
        var manifest = try validateManifest(rawManifest, supportedCapabilities: supportedCapabilities)

        let exportURL = standardizedPackage.appending(path: ProjectPackageLayout.exportConfigFileName)
        let exportConfiguration: ProjectExportConfiguration
        if let loadedExport: ProjectExportConfiguration = try readOptionalJSON(
            ProjectExportConfiguration.self,
            from: exportURL,
            fileName: ProjectPackageLayout.exportConfigFileName
        ) {
            try validateSidecarSchemaVersion(
                loadedExport.schemaVersion,
                maxSupported: ProjectExportConfiguration.currentSchemaVersion
            )
            exportConfiguration = loadedExport
        } else {
            exportConfiguration = ProjectExportConfiguration.savedProjectConfiguration(for: manifest.kind)
        }

        let unifyState: ProjectUnifyState? = try readOptionalJSON(
            ProjectUnifyState.self,
            from: standardizedPackage.appending(path: ProjectPackageLayout.unifyStateFileName),
            fileName: ProjectPackageLayout.unifyStateFileName
        )
        if let unifyState {
            try validateSidecarSchemaVersion(
                unifyState.schemaVersion,
                maxSupported: ProjectUnifyState.currentSchemaVersion
            )
        }

        let compositeProject = try readOptionalCompositeProject(
            from: standardizedPackage.appending(path: ProjectPackageLayout.compositeProjectFileName)
        )

        let recordState: ProjectRecordState? = try readOptionalJSON(
            ProjectRecordState.self,
            from: standardizedPackage.appending(path: ProjectPackageLayout.recordStateFileName),
            fileName: ProjectPackageLayout.recordStateFileName
        )
        if let recordState {
            try validateSidecarSchemaVersion(
                recordState.schemaVersion,
                maxSupported: ProjectRecordState.currentSchemaVersion
            )
        }

        let batchState: ProjectBatchState? = try readOptionalJSON(
            ProjectBatchState.self,
            from: standardizedPackage.appending(path: ProjectPackageLayout.batchStateFileName),
            fileName: ProjectPackageLayout.batchStateFileName
        )
        if let batchState {
            try validateSidecarSchemaVersion(
                batchState.schemaVersion,
                maxSupported: ProjectBatchState.currentSchemaVersion
            )
        }

        let collections: ProjectCollections? = try readOptionalJSON(
            ProjectCollections.self,
            from: standardizedPackage.appending(path: ProjectPackageLayout.collectionsFileName),
            fileName: ProjectPackageLayout.collectionsFileName
        )
        if let collections {
            try validateSidecarSchemaVersion(
                collections.schemaVersion,
                maxSupported: ProjectCollections.currentSchemaVersion
            )
        }

        let clips: ProjectClipSequences? = try readOptionalJSON(
            ProjectClipSequences.self,
            from: standardizedPackage.appending(path: ProjectPackageLayout.clipsFileName),
            fileName: ProjectPackageLayout.clipsFileName
        )
        if let clips {
            try validateSidecarSchemaVersion(
                clips.schemaVersion,
                maxSupported: ProjectClipSequences.currentSchemaVersion
            )
        }

        let packageMove = manifest.packagePath.flatMap {
            ProjectPathRemap.PackageMove(from: $0, to: standardizedPackage.path)
        }
        let movedWithPackage = ProjectPathRemap(packageMove: packageMove)
        let resolvedMedia = ProjectPathResolver.resolve(
            mediaRefs: manifest.mediaItems, packageURL: standardizedPackage
        ).map { followMove($0, movedWithPackage) }
        let folderResolution = manifest.linkedFolder.map {
            ProjectPathResolver.resolve(folderRef: $0, packageURL: standardizedPackage)
        }
        let resolvedLinkedFolder = folderResolution?.url

        let editsURL = standardizedPackage.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        try validateNotSymlinkIfPresent(at: editsURL, expectDirectory: false)
        let libraryStore = LibraryStore(file: editsURL, isReadOnly: readOnly, isInUse: isInUse)

        // Files relinked just before the project closed, which its edits may not have followed yet.
        let relinked = manifest.pendingMoves ?? ProjectPathRemap()
        let remap = relinked.followed(by: ProjectPathRemap(
            files: ProjectPathResolver.pathRemapping(from: resolvedMedia),
            packageMove: packageMove
        ))
        var remappedEditCount = 0

        let originalManifest = manifest
        manifest.mediaItems = resolvedMedia.map(\.updatedRef)
        manifest.packagePath = storedPackagePath(standardizedPackage)
        manifest.pendingMoves = nil
        if var folderRef = manifest.linkedFolder, let newFolderURL = resolvedLinkedFolder {
            let newFolderPath = LibraryPathKey.normalizedFolderPath(newFolderURL.path)
            let oldFolderPath = LibraryPathKey.normalizedFolderPath(folderRef.absolutePath)
            if newFolderPath != oldFolderPath {
                // Files removed from the folder stay removed where it is now.
                let moved = ProjectPathRemap(packageMove: .init(from: oldFolderPath, to: newFolderPath))
                manifest.removedMedia = manifest.removedMedia.map { $0.following(moved) }
                folderRef.absolutePath = newFolderPath
                folderRef.siblingRelativePath = ProjectPathResolver.relativePath(
                    from: standardizedPackage.deletingLastPathComponent(),
                    to: newFolderURL
                )
                if let refreshed = try? newFolderURL.bookmarkData(options: .minimalBookmark) {
                    folderRef.bookmarkData = refreshed
                }
                manifest.linkedFolder = folderRef
            }
        }

        var opened = OpenedProjectPackage(
            packageURL: standardizedPackage,
            manifest: manifest,
            exportConfiguration: exportConfiguration,
            unifyState: unifyState,
            compositeProject: compositeProject,
            recordState: recordState,
            batchState: batchState,
            collections: collections,
            clips: clips,
            resolvedMedia: resolvedMedia,
            resolvedLinkedFolder: resolvedLinkedFolder,
            libraryStore: libraryStore,
            pathRemap: remap,
            isReadOnly: readOnly
        )
        do {
            // Once, with both moves in one: a file relinked to where another used to be mustn't follow that one too.
            try remap.applyRelink(to: &opened)
        } catch {
            throw ProjectError.ioFailed("Could not update where this project’s files are: \(error.localizedDescription)")
        }

        if readOnly {
            await libraryStore.readFollowing(remap)
        } else {
            if !remap.isEmpty {
                #if os(macOS)
                try SpatialStore.relink(remap, in: standardizedPackage)
                #endif
                // Its steps name files where they used to be.
                try? removeRegularFileNoFollowIfPresent(
                    at: standardizedPackage.appending(path: ProjectPackageLayout.cliHistoryFileName))
                do {
                    remappedEditCount = try await remap.apply(to: libraryStore)
                } catch {
                    await libraryStore.close()
                    throw ProjectError.ioFailed("Could not remap relocated media edits: \(error.localizedDescription)")
                }
                if opened.exportConfiguration != exportConfiguration {
                    try saveExportConfiguration(opened.exportConfiguration, in: standardizedPackage)
                }
                if let state = opened.unifyState, state != unifyState {
                    try saveUnifyState(state, in: standardizedPackage)
                }
                if let composite = opened.compositeProject, composite != compositeProject {
                    try saveCompositeProject(composite, in: standardizedPackage)
                }
                if let state = opened.recordState, state != recordState {
                    try saveRecordState(state, in: standardizedPackage)
                }
                if let state = opened.batchState, state != batchState {
                    try saveBatchState(state, in: standardizedPackage)
                }
                if let state = opened.collections, state != collections {
                    try saveCollections(state, in: standardizedPackage)
                }
                if let state = opened.clips, state != clips {
                    try saveClipSequences(state, in: standardizedPackage)
                }
            }

            // Last, because it records where the paths written above are.
            if opened.manifest != originalManifest {
                try saveManifest(opened.manifest, in: standardizedPackage)
            }
        }
        opened.remappedEditCount = remappedEditCount
        return opened
    }

    /// A file inside the package that can't be found is still expected inside the package where it is now, not where it
    /// used to be.
    private static func followMove(_ resolved: ResolvedMediaRef, _ move: ProjectPathRemap) -> ResolvedMediaRef {
        guard resolved.resolvedURL == nil, let path = move.newPath(for: resolved.ref.absolutePath) else {
            return resolved
        }
        var moved = resolved.ref
        moved.absolutePath = path
        return ResolvedMediaRef(ref: moved, resolvedURL: nil, tier: .missing, didRelocate: false, updatedRef: moved)
    }

    private static func storedPackagePath(_ packageURL: URL) -> String {
        LibraryPathKey.normalizedFolderPath(packageURL.path)
    }

    // MARK: - Atomic Persistence Helpers

    public static func saveManifest(_ manifest: ProjectManifest, in packageURL: URL) throws {
        try writeManifest(manifest, pathsFrom: storedPackagePath(packageURL.standardizedFileURL), in: packageURL)
    }

    /// `pathsFrom` is the package that the full paths in this one's files point into.
    private static func writeManifest(_ manifest: ProjectManifest, pathsFrom: String, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        var validated = try validateManifest(manifest, supportedCapabilities: ProjectCapability.supported)
        validated.packagePath = pathsFrom
        try writeJSON(
            validated,
            to: standardizedPackage.appending(path: ProjectPackageLayout.manifestFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.manifestFileName
        )
    }

    public static func saveExportConfiguration(_ config: ProjectExportConfiguration, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        try writeJSON(
            config,
            to: standardizedPackage.appending(path: ProjectPackageLayout.exportConfigFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.exportConfigFileName
        )
    }

    public static func saveUnifyState(_ state: ProjectUnifyState, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        try writeJSON(
            state,
            to: standardizedPackage.appending(path: ProjectPackageLayout.unifyStateFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.unifyStateFileName
        )
    }

    public static func saveCompositeProject(_ project: CompositeProject, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        let data: Data
        do {
            data = try project.encodeJSON()
        } catch {
            throw ProjectError.corruptFile(
                name: ProjectPackageLayout.compositeProjectFileName,
                detail: error.localizedDescription
            )
        }
        guard data.count <= maximumJSONBytes else {
            throw ProjectError.corruptFile(
                name: ProjectPackageLayout.compositeProjectFileName,
                detail: "Encoded file exceeds the 32 MiB limit."
            )
        }
        try writePrivateAtomicData(
            data,
            to: standardizedPackage.appending(path: ProjectPackageLayout.compositeProjectFileName),
            in: standardizedPackage
        )
        removeThumbnail(hiddenBy: project, in: standardizedPackage)
    }

    /// An uncovered picture of the recording doesn't stay in the project once Hide Participants is on.
    public static func removeThumbnail(hiddenBy project: CompositeProject, in packageURL: URL) {
        guard project.hideIgnoredRegions else { return }
        try? FileManager.default.removeItem(at: packageURL.appending(path: ProjectPackageLayout.thumbnailFileName))
    }

    public static func saveRecordState(_ state: ProjectRecordState, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        try writeJSON(
            state,
            to: standardizedPackage.appending(path: ProjectPackageLayout.recordStateFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.recordStateFileName
        )
    }

    public static func saveBatchState(_ state: ProjectBatchState, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        try writeJSON(
            state,
            to: standardizedPackage.appending(path: ProjectPackageLayout.batchStateFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.batchStateFileName
        )
    }

    public static func saveCollections(_ collections: ProjectCollections, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        try writeJSON(
            collections,
            to: standardizedPackage.appending(path: ProjectPackageLayout.collectionsFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.collectionsFileName
        )
    }

    public static func saveClipSequences(_ sequences: ProjectClipSequences, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        try writeJSON(
            sequences,
            to: standardizedPackage.appending(path: ProjectPackageLayout.clipsFileName),
            in: standardizedPackage,
            fileName: ProjectPackageLayout.clipsFileName
        )
    }

    public static func saveThumbnail(_ jpegData: Data, in packageURL: URL) throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)
        guard jpegData.count <= maximumJSONBytes else {
            throw ProjectError.ioFailed("Thumbnail exceeds the 32 MiB size limit.")
        }
        try writePrivateAtomicData(
            jpegData,
            to: standardizedPackage.appending(path: ProjectPackageLayout.thumbnailFileName),
            in: standardizedPackage
        )
    }

    // MARK: - Cross-Process Package Locking

    /// Acquires a shared (`LOCK_SH`) or exclusive (`LOCK_EX`) POSIX `flock` on `.project.lock` using `O_NOFOLLOW`.
    public static func acquireLock(
        for packageURL: URL,
        exclusive: Bool,
        timeout: Duration? = .seconds(2)
    ) throws -> ProjectPackageLockHandle {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)

        let lockURL = standardizedPackage.appending(path: ProjectPackageLayout.lockFileName)
        let fd = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_CREAT | O_CLOEXEC | O_RDWR | O_NOFOLLOW, mode_t(0o600))
        }
        guard fd >= 0 else {
            let code = errno
            if code == ELOOP {
                throw ProjectError.symlinkRejected(lockURL.path)
            }
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not open project lock file: \(reason).")
        }

        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            _ = Darwin.close(fd)
            throw ProjectError.ioFailed("Project lock file is not a regular file.")
        }

        let operation: Int32 = exclusive ? LOCK_EX : LOCK_SH
        let shouldWait: Bool
        if let timeout {
            shouldWait = timeout > .zero
        } else {
            shouldWait = true
        }
        do {
            try POSIXFileLock.acquireFlock(
                descriptor: fd,
                operation: operation,
                timeout: shouldWait ? timeout : nil,
                wait: shouldWait
            )
        } catch let error as POSIXError where error.code == .EWOULDBLOCK {
            _ = Darwin.close(fd)
            throw ProjectError.projectLocked(standardizedPackage.lastPathComponent)
        } catch {
            _ = Darwin.close(fd)
            throw ProjectError.ioFailed("Could not acquire project lock: \(error.localizedDescription)")
        }

        return ProjectPackageLockHandle(lockFileURL: lockURL, descriptor: fd, isExclusive: exclusive)
    }

    /// Returns `true` when another open file description currently holds an exclusive `flock` on `.project.lock`.
    public static func isLockedExclusively(at packageURL: URL) -> Bool {
        let standardizedPackage = packageURL.standardizedFileURL
        let lockURL = standardizedPackage.appending(path: ProjectPackageLayout.lockFileName)
        let fd = lockURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }

        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return false
        }

        while flock(fd, LOCK_SH | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            return code == EWOULDBLOCK
        }
        _ = flock(fd, LOCK_UN)
        return false
    }

    // MARK: - Move, Save As, Consolidate & Spawn

    /// Moves a `.luttyproj` package without replacing anything, refreshing sibling-relative paths
    /// and remapping package-internal paths in `edits.sqlite` and sidecars so links and edits keep working.
    public static func movePackage(
        from sourceURL: URL,
        to destinationURL: URL,
        holdLock: Bool = true
    ) async throws -> ProjectManifest {
        let source = sourceURL.standardizedFileURL
        let destination = destinationURL.standardizedFileURL
        try validatePackageDirectory(at: source, mustExist: true)
        if source == destination { return try readValidatedManifest(in: source) }
        let sourcePrefix = source.path == "/" ? "/" : source.path + "/"
        if destination.path.hasPrefix(sourcePrefix) {
            throw ProjectError.ioFailed("Destination cannot be placed inside the source project package.")
        }
        try validateDestinationForReplace(at: destination, overwrite: false)
        let destinationParent = destination.deletingLastPathComponent()
        try ensureNonSymlinkDirectory(at: destinationParent)

        let lock: ProjectPackageLockHandle? = holdLock ? try acquireLock(for: source, exclusive: true) : nil
        defer { lock?.release() }

        let oldManifest = try readValidatedManifest(in: source)
        var updatedManifest = oldManifest
        refreshSiblingPaths(in: &updatedManifest, from: source, to: destinationParent)
        let pathsFrom = oldManifest.packagePath ?? storedPackagePath(source)
        let wroteManifest = updatedManifest != oldManifest || oldManifest.packagePath == nil
        if wroteManifest {
            try writeManifest(updatedManifest, pathsFrom: pathsFrom, in: source)
        }
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            if wroteManifest { try? writeManifest(oldManifest, pathsFrom: pathsFrom, in: source) }
            throw ProjectError.ioFailed(
                "Could not move project package to ‘\(destination.lastPathComponent)’: \(error.localizedDescription)"
            )
        }
        do {
            let reopened = try await open(at: destination, readOnly: false)
            await reopened.libraryStore.checkpointAndClose()
            return reopened.manifest
        } catch {
            do {
                try FileManager.default.moveItem(at: destination, to: source)
            } catch {
                throw ProjectError.ioFailed(
                    "Could not finish moving ‘\(destination.lastPathComponent)’ and could not put it back; the project is now at ‘\(destination.path)’: \(error.localizedDescription)"
                )
            }
            // Any edits/sidecars already remapped to `destination` must remap back to `source`.
            try? writeManifest(oldManifest, pathsFrom: storedPackagePath(destination), in: source)
            if let rolledBack = try? await open(at: source, readOnly: false) {
                await rolledBack.libraryStore.checkpointAndClose()
            }
            throw error
        }
    }

    private static func refreshSiblingPaths(in manifest: inout ProjectManifest, from source: URL, to destinationParent: URL) {
        manifest.mediaItems = manifest.mediaItems.map { ref in
            var copy = ref
            if ref.packageRelativePath == nil,
               let target = ProjectPathResolver.resolve(mediaRef: ref, packageURL: source, checkSymlinkEscape: true).resolvedURL {
                copy.siblingRelativePath = ProjectPathResolver.relativePath(from: destinationParent, to: target)
            }
            return copy
        }
        if var folder = manifest.linkedFolder,
           let target = ProjectPathResolver.resolve(folderRef: folder, packageURL: source).url {
            folder.siblingRelativePath = ProjectPathResolver.relativePath(from: destinationParent, to: target)
            manifest.linkedFolder = folder
        }
    }

    /// Clones the package cleanly to `destinationURL` (excluding `.project.lock` and transient SQLite WAL/SHM
    /// files), assigns a fresh project identity, updates every path that points into the package, and optionally
    /// consolidates external media. The source is only read, and stays usable while it is copied.
    ///
    /// With `overwrite`, a project already at the destination stays until the copy is complete, and is put back if that
    /// fails. With `keepsReplaced` it stays even longer, until `finishReplacing(_:)`; `discardCopy(_:)` puts it back.
    public static func saveAs(
        from sourceURL: URL,
        sourceLibraryStore: LibraryStore?,
        to destinationURL: URL,
        newName: String? = nil,
        consolidateMedia: Bool = false,
        includeStyles: Bool = false,
        overwrite: Bool = false,
        keepsReplaced: Bool = false
    ) async throws -> OpenedProjectPackage {
        let standardizedSource = sourceURL.standardizedFileURL
        let standardizedDestination = destinationURL.standardizedFileURL

        try validatePackageDirectory(at: standardizedSource, mustExist: true)
        if standardizedSource == standardizedDestination {
            throw ProjectError.ioFailed("Destination path must be different from the source project.")
        }
        let sourcePrefix = standardizedSource.path == "/" ? "/" : standardizedSource.path + "/"
        if standardizedDestination.path.hasPrefix(sourcePrefix) {
            throw ProjectError.ioFailed("Destination cannot be placed inside the source project package.")
        }

        try validateDestinationForReplace(at: standardizedDestination, overwrite: overwrite)

        let destinationParent = standardizedDestination.deletingLastPathComponent()
        try ensureNonSymlinkDirectory(at: destinationParent)

        let stagingURL = destinationParent.appending(
            path: ".lutty-saveas-\(UUID().uuidString).tmp",
            directoryHint: .isDirectory
        )
        try createPrivateDirectory(at: stagingURL)

        var stagingPublished = false
        defer {
            if !stagingPublished {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }

        try copyPackageContents(from: standardizedSource, to: stagingURL, isRoot: true)
        let sourceEdits = standardizedSource.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        try validateNotSymlinkIfPresent(at: sourceEdits, expectDirectory: false)
        do {
            try await (sourceLibraryStore ?? LibraryStore(file: sourceEdits)).copyDatabase(
                to: stagingURL.appending(path: ProjectPackageLayout.editsDatabaseFileName))
        } catch {
            throw ProjectError.ioFailed("Could not copy this project’s edits: \(error.localizedDescription)")
        }

        let stagedManifestURL = stagingURL.appending(path: ProjectPackageLayout.manifestFileName)
        var manifest: ProjectManifest = try readRequiredJSON(
            ProjectManifest.self,
            from: stagedManifestURL,
            fileName: ProjectPackageLayout.manifestFileName,
            missingError: .invalidPackage("Missing \(ProjectPackageLayout.manifestFileName).")
        )
        manifest = try validateManifest(manifest, supportedCapabilities: ProjectCapability.supported)
        manifest.id = UUID()
        if let explicitName = newName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitName.isEmpty {
            manifest.name = explicitName
        }
        manifest.modifiedAt = Date()

        // Recompute sibling-relative paths relative to the new destination's parent directory.
        // Everything inside the package keeps its previous full path here. `open(at:)` updates them all, because the
        // manifest still says which package they point into.
        refreshSiblingPaths(in: &manifest, from: standardizedSource, to: destinationParent)

        try writeManifest(
            manifest,
            pathsFrom: manifest.packagePath ?? storedPackagePath(standardizedSource),
            in: stagingURL
        )

        // Media is copied in before the copy takes its place, so a full disk or a crash halfway leaves whatever is at
        // the destination alone.
        var movesInStaging = ProjectPathRemap()
        var movedEditsInStaging = 0
        if consolidateMedia {
            let staged = try await open(at: stagingURL, readOnly: false)
            do {
                let consolidation = try await Self.consolidateMedia(
                    in: stagingURL, libraryStore: staged.libraryStore, stylePaths: [], includeStyles: includeStyles)
                movesInStaging = staged.pathRemap.followed(by: consolidation.pathRemap)
                movedEditsInStaging = staged.remappedEditCount + consolidation.pathRemap.files.count
            } catch {
                await staged.libraryStore.retire()
                throw error
            }
            await staged.libraryStore.checkpointAndClose()
        }
        try Task.checkCancellation()

        let replaced = try publish(stagingURL, at: standardizedDestination, overwrite: overwrite)
        stagingPublished = true

        var opened: OpenedProjectPackage
        do {
            opened = try await open(at: standardizedDestination, readOnly: false)
        } catch {
            if let replaced {
                putBack(replaced, at: standardizedDestination)
            } else {
                try? FileManager.default.removeItem(at: standardizedDestination)
            }
            throw error
        }
        opened.replacedPackageURL = replaced
        opened.pathRemap = movesInStaging.followed(by: opened.pathRemap)
        opened.remappedEditCount += movedEditsInStaging
        if !keepsReplaced { finishReplacing(&opened) }
        return opened
    }

    /// The copy is in use, so the project it replaced can go.
    public static func finishReplacing(_ copy: inout OpenedProjectPackage) {
        guard let replaced = copy.replacedPackageURL else { return }
        try? FileManager.default.removeItem(at: replaced)
        copy.replacedPackageURL = nil
    }

    /// Removes a copy that was never used, and puts back the project it replaced.
    public static func discardCopy(_ copy: OpenedProjectPackage) async {
        await copy.libraryStore.retire()
        if let replaced = copy.replacedPackageURL {
            putBack(replaced, at: copy.packageURL)
        } else {
            try? FileManager.default.removeItem(at: copy.packageURL)
        }
    }

    /// Fills in a project made with `keepsReplaced`. If that fails, it is removed and the project it replaced is back.
    public static func complete(
        _ project: OpenedProjectPackage, _ fill: (inout OpenedProjectPackage) async throws -> Void
    ) async throws -> OpenedProjectPackage {
        var project = project
        do {
            try await fill(&project)
        } catch {
            await discardCopy(project)
            throw error
        }
        finishReplacing(&project)
        return project
    }

    /// Trades places atomically between two items on the same volume.
    private static func swapItems(_ first: URL, _ second: URL) -> Bool {
        let result = first.withUnsafeFileSystemRepresentation { from in
            second.withUnsafeFileSystemRepresentation { to in
                from.flatMap { from in to.map { renamex_np(from, $0, UInt32(RENAME_SWAP)) } } ?? -1
            }
        }
        return result == 0
    }

    /// Puts a finished package at `destination`. With `overwrite` it trades places with a project already there in one
    /// step, so there is a whole project at that address at every moment. Returns where the old one is now.
    private static func publish(_ staged: URL, at destination: URL, overwrite: Bool) throws -> URL? {
        if overwrite, FileStatIdentity.stat(at: destination) != nil {
            let aside = destination.deletingLastPathComponent().appending(
                path: ".lutty-replaced-\(UUID().uuidString).tmp", directoryHint: .isDirectory)
            if swapItems(staged, destination) {
                do { try FileManager.default.moveItem(at: staged, to: aside) } catch { return staged }
                return aside
            }
        }
        // Some disks can't swap two folders.
        let replaced = overwrite ? try setAside(destination) : nil
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch {
            putBack(replaced, at: destination)
            throw ProjectError.ioFailed(
                "Could not publish project to '\(destination.lastPathComponent)': \(error.localizedDescription)")
        }
        return replaced
    }

    /// Moves the project at `destination` out of the way, if there is one. `putBack` returns it.
    private static func setAside(_ destination: URL) throws -> URL? {
        guard FileStatIdentity.stat(at: destination) != nil else { return nil }
        let aside = destination.deletingLastPathComponent().appending(
            path: ".lutty-replaced-\(UUID().uuidString).tmp", directoryHint: .isDirectory)
        do {
            try FileManager.default.moveItem(at: destination, to: aside)
        } catch {
            throw ProjectError.ioFailed("Could not replace existing project: \(error.localizedDescription)")
        }
        return aside
    }

    /// Puts a replaced project back, trading places atomically with whatever is at `destination` when the volume allows it.
    private static func putBack(_ replaced: URL?, at destination: URL) {
        guard let replaced, FileStatIdentity.stat(at: replaced) != nil else { return }
        if FileStatIdentity.stat(at: destination) != nil {
            if swapItems(replaced, destination) {
                try? FileManager.default.removeItem(at: replaced)
                return
            }
            try? FileManager.default.removeItem(at: destination)
        }
        try? FileManager.default.moveItem(at: replaced, to: destination)
    }

    /// Copies files that were added to `sourceURL` after `saveAs` copied it, such as a take recorded meanwhile, so the
    /// source can be removed. Files the copy already has are left alone.
    public static func copyAddedFiles(from sourceURL: URL, to destinationURL: URL) throws {
        for name in [
            ProjectPackageLayout.mediaDirectoryName, ProjectPackageLayout.takesDirectoryName,
            ProjectPackageLayout.stylesDirectoryName, ProjectPackageLayout.workflowsDirectoryName,
        ] {
            let source = sourceURL.standardizedFileURL.appending(path: name, directoryHint: .isDirectory)
            guard FileStatIdentity.stat(at: source) != nil else { continue }
            try validateNotSymlinkIfPresent(at: source, expectDirectory: true)
            let destination = destinationURL.standardizedFileURL.appending(path: name, directoryHint: .isDirectory)
            try copyMissingEntries(from: source, to: destination)
        }
    }

    private static func copyMissingEntries(from sourceDir: URL, to destDir: URL) throws {
        if FileStatIdentity.stat(at: destDir) == nil { try createPrivateDirectory(at: destDir) }
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: nil)
        } catch {
            throw ProjectError.ioFailed("Could not enumerate '\(sourceDir.lastPathComponent)': \(error.localizedDescription)")
        }
        for entry in entries {
            let target = destDir.appending(path: entry.lastPathComponent)
            guard let info = FileStatIdentity.stat(at: entry) else { continue }
            if (info.mode & S_IFMT) == S_IFDIR {
                try copyMissingEntries(from: entry, to: target)
            } else if (info.mode & S_IFMT) == S_IFREG, FileStatIdentity.stat(at: target) == nil {
                do {
                    try FileManager.default.copyItem(at: entry, to: target)
                } catch {
                    throw ProjectError.ioFailed("Could not copy '\(entry.lastPathComponent)': \(error.localizedDescription)")
                }
            }
        }
    }

    /// Copies external referenced media into `<Project>.luttyproj/media/` with collision-safe names,
    /// optionally copies style files into `styles/`, updates `project.json`, and remaps `edits.sqlite`
    /// unless `dryRun` is `true`.
    public static func consolidateMedia(
        in packageURL: URL,
        libraryStore: LibraryStore,
        stylePaths: [URL] = [],
        includeStyles: Bool = false,
        dryRun: Bool = false
    ) async throws -> ProjectConsolidationResult {
        let standardizedPackage = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedPackage, mustExist: true)

        let manifestURL = standardizedPackage.appending(path: ProjectPackageLayout.manifestFileName)
        let rawManifest: ProjectManifest = try readRequiredJSON(
            ProjectManifest.self,
            from: manifestURL,
            fileName: ProjectPackageLayout.manifestFileName,
            missingError: .invalidPackage("Missing \(ProjectPackageLayout.manifestFileName).")
        )
        var manifest = try validateManifest(rawManifest, supportedCapabilities: ProjectCapability.supported)
        let original = manifest

        let mediaDir = standardizedPackage.appending(
            path: ProjectPackageLayout.mediaDirectoryName,
            directoryHint: .isDirectory
        )
        let stylesDir = standardizedPackage.appending(
            path: ProjectPackageLayout.stylesDirectoryName,
            directoryHint: .isDirectory
        )
        try validateNotSymlinkIfPresent(at: mediaDir, expectDirectory: true)
        try validateNotSymlinkIfPresent(at: stylesDir, expectDirectory: true)

        // Left behind by a full disk, the copies made so far would take up its last space, and trying again would make
        // a second set beside them.
        var copies: [URL] = []
        var keepsCopies = false
        defer {
            if !keepsCopies { for copy in copies { try? FileManager.default.removeItem(at: copy) } }
        }

        var usedMediaNames = existingLowercasedEntries(in: mediaDir)
        var copiedMediaCount = 0
        var copiedStyleCount = 0
        var skippedCount = 0
        var bytesCopied: Int64 = 0
        var pathMapping: [String: String] = [:]
        var updatedRefs: [ProjectMediaRef] = []
        updatedRefs.reserveCapacity(manifest.mediaItems.count)

        /// Copies one file in, and returns where it goes.
        func copyIn(_ sourceFileURL: URL) throws -> (url: URL, name: String) {
            try Task.checkCancellation()
            let fileName = uniqueFileName(for: sourceFileURL.lastPathComponent, avoidingLowercased: &usedMediaNames)
            let destURL = mediaDir.appending(path: fileName).standardizedFileURL
            let fileBytes = regularFileSize(at: sourceFileURL)
            if !dryRun {
                try ensureNonSymlinkDirectory(at: mediaDir)
                copies.append(destURL)
                do {
                    // Copied as it is, a link would still depend on the file outside.
                    try FileManager.default.copyItem(at: sourceFileURL.resolvingSymlinksInPath(), to: destURL)
                } catch {
                    throw ProjectError.ioFailed(
                        "Could not copy '\(sourceFileURL.lastPathComponent)' into project media: \(error.localizedDescription)"
                    )
                }
            }
            copiedMediaCount += 1
            bytesCopied += fileBytes
            return (destURL, fileName)
        }

        for ref in manifest.mediaItems {
            let resolved = ProjectPathResolver.resolve(
                mediaRef: ref,
                packageURL: standardizedPackage,
                checkSymlinkEscape: true
            )
            if resolved.tier == .packageRelative {
                skippedCount += 1
                updatedRefs.append(resolved.updatedRef)
                continue
            }
            guard let sourceFileURL = resolved.resolvedURL else {
                skippedCount += 1
                updatedRefs.append(ref)
                continue
            }

            let (destURL, fileName) = try copyIn(sourceFileURL)
            let packageRel = "\(ProjectPackageLayout.mediaDirectoryName)/\(fileName)"

            var updated = ref
            updated.packageRelativePath = packageRel
            updated.siblingRelativePath = nil
            let newNormalizedPath = LibraryPathKey.normalizedFilePath(destURL.path)
            updated.absolutePath = newNormalizedPath
            if !dryRun {
                updated.bookmarkData = try? destURL.bookmarkData(options: .minimalBookmark)
                updated.fingerprint = UnifyFileFingerprint.resolved(destURL) ?? ref.fingerprint
            }
            updatedRefs.append(updated)

            let oldRefPath = LibraryPathKey.normalizedFilePath(ref.absolutePath)
            let oldResolvedPath = LibraryPathKey.normalizedFilePath(sourceFileURL.path)
            if !oldRefPath.isEmpty, oldRefPath != newNormalizedPath {
                pathMapping[oldRefPath] = newNormalizedPath
            }
            if !oldResolvedPath.isEmpty, oldResolvedPath != newNormalizedPath {
                pathMapping[oldResolvedPath] = newNormalizedPath
            }
        }

        // The music under a Reel, a Composite's sources and a scene's pictures needn't be in the list of files.
        for file in try filesNamedBySidecars(in: standardizedPackage) {
            let path = LibraryPathKey.normalizedFilePath(file.path)
            guard pathMapping[path] == nil else { continue }
            pathMapping[path] = LibraryPathKey.normalizedFilePath(try copyIn(file).url.path)
        }

        // Voice replacements live in clip edits rather than the project's media list.
        for file in try await filesNamedByEdits(in: libraryStore, packageURL: standardizedPackage) {
            let path = LibraryPathKey.normalizedFilePath(file.path)
            guard pathMapping[path] == nil else { continue }
            pathMapping[path] = LibraryPathKey.normalizedFilePath(try copyIn(file).url.path)
        }

        if includeStyles && !stylePaths.isEmpty {
            var usedStyleNames = existingLowercasedEntries(in: stylesDir)
            let stylesPrefix = stylesDir.standardizedFileURL.path + "/"
            for rawStyleURL in stylePaths {
                let styleURL = rawStyleURL.standardizedFileURL
                if styleURL.path.hasPrefix(stylesPrefix) {
                    skippedCount += 1
                    continue
                }
                guard let styleSize = regularFileSizeIfPresent(at: styleURL) else {
                    skippedCount += 1
                    continue
                }
                let uniqueName = uniqueFileName(
                    for: styleURL.lastPathComponent,
                    avoidingLowercased: &usedStyleNames
                )
                let destStyleURL = stylesDir.appending(path: uniqueName)
                if !dryRun {
                    try ensureNonSymlinkDirectory(at: stylesDir)
                    copies.append(destStyleURL)
                    do {
                        try FileManager.default.copyItem(at: styleURL, to: destStyleURL)
                    } catch {
                        throw ProjectError.ioFailed(
                            "Could not copy style '\(styleURL.lastPathComponent)' into project: \(error.localizedDescription)"
                        )
                    }
                }
                copiedStyleCount += 1
                bytesCopied += styleSize
            }
        }

        manifest.mediaItems = updatedRefs
        if copiedMediaCount > 0 || (!updatedRefs.isEmpty && updatedRefs.allSatisfy({ $0.packageRelativePath != nil })) {
            manifest.mediaStorageMode = .managed
        }
        manifest.modifiedAt = Date()

        if !dryRun {
            if !pathMapping.isEmpty {
                // Closed after this, the project finishes the move when it is opened again.
                var moving = manifest
                moving.pendingMoves = ProjectPathRemap(files: pathMapping)
                try saveManifest(moving, in: standardizedPackage)
                do {
                    _ = try await ProjectPathRemap(files: pathMapping).apply(to: libraryStore)
                } catch {
                    // Without its old list back, the project on disk still names the copies.
                    do { try saveManifest(original, in: standardizedPackage) } catch { keepsCopies = true }
                    throw ProjectError.ioFailed("Could not remap edits after consolidating media: \(error.localizedDescription)")
                }

            }
            do {
                try remapSidecars(in: standardizedPackage, using: ProjectPathRemap(files: pathMapping))
                try saveManifest(manifest, in: standardizedPackage)
            } catch {
                // The edits moved already. Left there, they would belong to files the project doesn't list.
                do {
                    try await restoreOriginalPaths(
                        ProjectPathRemap(files: pathMapping), in: standardizedPackage, libraryStore: libraryStore,
                        manifest: original)
                } catch {
                    // Some of the project may still name the copies.
                    keepsCopies = true
                }
                throw error
            }
        }
        keepsCopies = true

        return ProjectConsolidationResult(
            copiedMediaCount: copiedMediaCount,
            copiedStyleCount: copiedStyleCount,
            skippedCount: skippedCount,
            bytesCopied: bytesCopied,
            updatedManifest: manifest,
            dryRun: dryRun,
            pathRemap: ProjectPathRemap(files: pathMapping)
        )
    }

    /// Puts a project back to its original files after its media was copied in but nothing could take the copies up.
    /// Edits saved to the originals meanwhile are newer, so they stay. Copies that nothing lists any more are removed.
    ///
    /// - Parameter live: what the project saves now, still naming the original files.
    public static func undoConsolidation(
        _ result: ProjectConsolidationResult,
        in packageURL: URL,
        libraryStore: LibraryStore,
        keeping live: ProjectSidecars
    ) async throws {
        let standardizedPackage = packageURL.standardizedFileURL
        try await restoreOriginalPaths(
            result.pathRemap, in: standardizedPackage, libraryStore: libraryStore, manifest: live.manifest)
        try live.write(to: standardizedPackage)
        let mediaPrefix = LibraryPathKey.normalizedFolderPath(
            standardizedPackage.appending(path: ProjectPackageLayout.mediaDirectoryName).path) + "/"
        let listed = Set(live.manifest.mediaItems.map { LibraryPathKey.normalizedFilePath($0.absolutePath) })
        for copy in Set(result.pathRemap.files.values) where copy.hasPrefix(mediaPrefix) && !listed.contains(copy) {
            try? FileManager.default.removeItem(atPath: copy)
        }
    }

    private static func restoreOriginalPaths(
        _ remap: ProjectPathRemap,
        in packageURL: URL,
        libraryStore: LibraryStore,
        manifest: ProjectManifest
    ) async throws {
        let back = remap.reversed(
            preferring: Set(manifest.mediaItems.map { LibraryPathKey.normalizedFilePath($0.absolutePath) }))
        guard !back.isEmpty else { return }
        _ = try await back.apply(to: libraryStore)
        try remapSidecars(in: packageURL, using: back)
        try saveManifest(manifest, in: packageURL)
    }

    /// Creates a new `.luttyproj` of `kind` seeded from `selectedURLs`, copying their persisted edits,
    /// marks, moments, enhance settings, and post notes from `sourceLibraryStore`, and initializing
    /// `unify.json` or `composite.json` when appropriate. A Reel starts with `reelOptions`. With `overwrite`, a project
    /// already at the destination is put back if anything fails.
    public static func spawn(
        from sourceURL: URL,
        sourceLibraryStore: LibraryStore,
        to destinationURL: URL,
        kind: ProjectKind,
        name: String,
        selectedURLs: [URL],
        reelOptions: UnifyOptions = UnifyOptions(),
        overwrite: Bool = false
    ) async throws -> OpenedProjectPackage {
        let standardizedSource = sourceURL.standardizedFileURL
        let standardizedDestination = destinationURL.standardizedFileURL
        try validatePackageDirectory(at: standardizedSource, mustExist: true)
        if standardizedSource == standardizedDestination {
            throw ProjectError.ioFailed("Destination path must be different from the source project.")
        }

        var seenPaths: Set<String> = []
        let canonicalURLs: [URL] = selectedURLs.compactMap { url in
            let normalized = LibraryPathKey.normalizedFilePath(url.mediaFile.standardizedFileURL.path)
            guard !normalized.isEmpty, seenPaths.insert(normalized).inserted else { return nil }
            return URL(fileURLWithPath: normalized)
        }

        let mediaItems = canonicalURLs.map {
            ProjectPathResolver.makeMediaRef(for: $0, packageURL: standardizedDestination)
        }
        let manifest = ProjectManifest(
            name: name,
            kind: kind,
            mediaStorageMode: .referenced,
            mediaItems: mediaItems
        )

        let unifyState: ProjectUnifyState? = kind == .reel
            ? ProjectUnifyState(commit: UnifyCommit(files: canonicalURLs, options: reelOptions))
            : nil

        let compositeProject: CompositeProject? = kind == .composite
            ? makeSeededCompositeProject(name: name, mediaURLs: canonicalURLs)
            : nil

        let created = try await create(
            at: standardizedDestination,
            manifest: manifest,
            exportConfiguration: ProjectExportConfiguration.newProject(kind),
            unifyState: unifyState,
            compositeProject: compositeProject,
            overwrite: overwrite,
            keepsReplaced: true
        )

        return try await complete(created) { opened in
            guard !canonicalURLs.isEmpty else { return }
            let paths = canonicalURLs.map(\.path)
            let parentFolders = Set(paths.map(LibraryPathKey.parentDirectoryPath(forFilePath:)))
            var slice: LibraryFolderSlice
            let folderDefaults: [String: LibrarySnapshot.FolderSettings]
            let cameraClocks: [String: Double]?
            do {
                slice = try await sourceLibraryStore.loadFiles(paths)
                if kind != .mediaEdit { slice.removeVirtualCopies() }
                let global = try await sourceLibraryStore.loadGlobalState()
                folderDefaults = global.defaults
                    .filter { parentFolders.contains($0.key) }
                cameraClocks = global.cameraClocks
            } catch {
                throw ProjectError.ioFailed("Could not read edits from source project: \(error.localizedDescription)")
            }

            do {
                try await opened.libraryStore.importSlice(
                    slice,
                    folderDefaults: folderDefaults,
                    cameraClocks: cameraClocks
                )
            } catch {
                throw ProjectError.ioFailed("Could not import edits into new project: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Validation & Disk Usage

    /// Performs non-mutating structural, security, SQLite, and media-resolution validation on `packageURL`.
    public static func validate(at packageURL: URL) async -> ProjectValidationReport {
        let standardized = packageURL.standardizedFileURL
        let usage = diskUsageBytes(at: standardized)
        var issues: [String] = []

        do {
            try validatePackageDirectory(at: standardized, mustExist: true)
        } catch {
            issues.append(error.localizedDescription)
            return ProjectValidationReport(
                packagePath: standardized.path,
                isValid: false,
                issues: issues,
                diskUsageBytes: usage
            )
        }

        let manifestURL = standardized.appending(path: ProjectPackageLayout.manifestFileName)
        let rawManifest: ProjectManifest
        do {
            rawManifest = try readRequiredJSON(
                ProjectManifest.self,
                from: manifestURL,
                fileName: ProjectPackageLayout.manifestFileName,
                missingError: .invalidPackage("Missing \(ProjectPackageLayout.manifestFileName).")
            )
        } catch {
            issues.append(error.localizedDescription)
            return ProjectValidationReport(
                packagePath: standardized.path,
                isValid: false,
                issues: issues,
                diskUsageBytes: usage
            )
        }

        let validatedManifest: ProjectManifest
        do {
            validatedManifest = try validateManifest(rawManifest, supportedCapabilities: ProjectCapability.supported)
        } catch {
            issues.append(error.localizedDescription)
            return ProjectValidationReport(
                packagePath: standardized.path,
                isValid: false,
                schemaVersion: rawManifest.schemaVersion,
                kind: rawManifest.kind,
                name: rawManifest.name,
                mediaCount: rawManifest.mediaItems.count,
                issues: issues,
                diskUsageBytes: usage
            )
        }

        // Validate optional JSON sidecars if present.
        do {
            if let exportConfig: ProjectExportConfiguration = try readOptionalJSON(
                ProjectExportConfiguration.self,
                from: standardized.appending(path: ProjectPackageLayout.exportConfigFileName),
                fileName: ProjectPackageLayout.exportConfigFileName
            ) {
                try validateSidecarSchemaVersion(
                    exportConfig.schemaVersion,
                    maxSupported: ProjectExportConfiguration.currentSchemaVersion
                )
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        do {
            if let collections: ProjectCollections = try readOptionalJSON(
                ProjectCollections.self,
                from: standardized.appending(path: ProjectPackageLayout.collectionsFileName),
                fileName: ProjectPackageLayout.collectionsFileName
            ) {
                try validateSidecarSchemaVersion(
                    collections.schemaVersion,
                    maxSupported: ProjectCollections.currentSchemaVersion
                )
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        do {
            if let clips: ProjectClipSequences = try readOptionalJSON(
                ProjectClipSequences.self,
                from: standardized.appending(path: ProjectPackageLayout.clipsFileName),
                fileName: ProjectPackageLayout.clipsFileName
            ) {
                try validateSidecarSchemaVersion(
                    clips.schemaVersion,
                    maxSupported: ProjectClipSequences.currentSchemaVersion
                )
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        do {
            if let unify: ProjectUnifyState = try readOptionalJSON(
                ProjectUnifyState.self,
                from: standardized.appending(path: ProjectPackageLayout.unifyStateFileName),
                fileName: ProjectPackageLayout.unifyStateFileName
            ) {
                try validateSidecarSchemaVersion(
                    unify.schemaVersion,
                    maxSupported: ProjectUnifyState.currentSchemaVersion
                )
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        do {
            _ = try readOptionalCompositeProject(
                from: standardized.appending(path: ProjectPackageLayout.compositeProjectFileName)
            )
        } catch {
            issues.append(error.localizedDescription)
        }

        do {
            if let record: ProjectRecordState = try readOptionalJSON(
                ProjectRecordState.self,
                from: standardized.appending(path: ProjectPackageLayout.recordStateFileName),
                fileName: ProjectPackageLayout.recordStateFileName
            ) {
                try validateSidecarSchemaVersion(
                    record.schemaVersion,
                    maxSupported: ProjectRecordState.currentSchemaVersion
                )
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        do {
            if let batch: ProjectBatchState = try readOptionalJSON(
                ProjectBatchState.self,
                from: standardized.appending(path: ProjectPackageLayout.batchStateFileName),
                fileName: ProjectPackageLayout.batchStateFileName
            ) {
                try validateSidecarSchemaVersion(
                    batch.schemaVersion,
                    maxSupported: ProjectBatchState.currentSchemaVersion
                )
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        // Validate edits.sqlite if present without modifying it.
        let editsURL = standardized.appending(path: ProjectPackageLayout.editsDatabaseFileName)
        do {
            try validateNotSymlinkIfPresent(at: editsURL, expectDirectory: false)
            if FileStatIdentity.stat(at: editsURL) != nil {
                let store = LibraryStore(file: editsURL)
                do {
                    _ = try await store.loadGlobalState()
                    await store.close()
                } catch {
                    await store.close()
                    throw error
                }
            }
        } catch {
            issues.append(error.localizedDescription)
        }

        // Check package-relative symlink escapes and count resolved vs missing media.
        var resolvedCount = 0
        var missingCount = 0
        for item in validatedManifest.mediaItems {
            if let pkgRel = item.packageRelativePath {
                if !ProjectPathResolver.isSafePackageRelativePath(pkgRel) {
                    issues.append("Media item '\(item.id.uuidString)' has an unsafe package-relative path '\(pkgRel)'.")
                } else {
                    let candidate = standardized.appendingPathComponent(pkgRel).standardizedFileURL
                    if FileStatIdentity.stat(at: candidate) != nil,
                       !ProjectPathResolver.isContainedInsidePackage(candidate, packageURL: standardized) {
                        issues.append("Media item '\(pkgRel)' escapes the project package via a symbolic link.")
                    }
                }
            }

            let resolved = ProjectPathResolver.resolve(
                mediaRef: item,
                packageURL: standardized,
                checkSymlinkEscape: true
            )
            if resolved.tier == .missing {
                missingCount += 1
            } else {
                resolvedCount += 1
            }
        }

        return ProjectValidationReport(
            packagePath: standardized.path,
            isValid: issues.isEmpty,
            schemaVersion: validatedManifest.schemaVersion,
            kind: validatedManifest.kind,
            name: validatedManifest.name,
            mediaCount: validatedManifest.mediaItems.count,
            resolvedCount: resolvedCount,
            missingCount: missingCount,
            issues: issues,
            diskUsageBytes: usage
        )
    }

    /// Computes total logical regular-file bytes inside `packageURL`, ignoring symbolic links.
    public static func diskUsageBytes(at packageURL: URL) -> Int64 {
        let standardized = packageURL.standardizedFileURL
        guard let rootStat = FileStatIdentity.stat(at: standardized),
              (rootStat.mode & S_IFMT) == S_IFDIR else {
            return 0
        }
        guard let enumerator = FileManager.default.enumerator(
            at: standardized,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let itemURL as URL in enumerator {
            guard let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                continue
            }
            if values.isRegularFile == true, let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    // MARK: - Internal Helpers (Shared with ScratchProjectManager)

    internal static func readValidatedManifest(in packageURL: URL) throws -> ProjectManifest {
        let standardized = packageURL.standardizedFileURL
        try validatePackageDirectory(at: standardized, mustExist: true)
        let manifestURL = standardized.appending(path: ProjectPackageLayout.manifestFileName)
        let raw: ProjectManifest = try readRequiredJSON(
            ProjectManifest.self,
            from: manifestURL,
            fileName: ProjectPackageLayout.manifestFileName,
            missingError: .invalidPackage("Missing \(ProjectPackageLayout.manifestFileName).")
        )
        return try validateManifest(raw, supportedCapabilities: ProjectCapability.supported)
    }

    package static func ensureNonSymlinkDirectory(at url: URL) throws {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw ProjectError.symlinkRejected(url.path)
            }
            guard fileType == S_IFDIR else {
                throw ProjectError.ioFailed("Expected a directory at '\(url.lastPathComponent)'.")
            }
            return
        }
        let code = errno
        if code != ENOENT {
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not inspect directory '\(url.lastPathComponent)': \(reason).")
        }
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ProjectError.ioFailed("Could not create directory '\(url.lastPathComponent)': \(error.localizedDescription)")
        }
    }

    // MARK: - Private Validation & I/O Helpers

    private static func validateManifest(
        _ manifest: ProjectManifest,
        supportedCapabilities: Set<String>
    ) throws -> ProjectManifest {
        guard manifest.schemaVersion >= 1, manifest.schemaVersion <= ProjectManifest.currentSchemaVersion else {
            throw ProjectError.unsupportedSchemaVersion(
                found: manifest.schemaVersion,
                maxSupported: ProjectManifest.currentSchemaVersion
            )
        }

        let unsupported = manifest.requiredCapabilities.subtracting(supportedCapabilities).sorted()
        guard unsupported.isEmpty else {
            throw ProjectError.unsupportedCapabilities(unsupported)
        }

        for item in manifest.mediaItems {
            if let pkgRel = item.packageRelativePath, !ProjectPathResolver.isSafePackageRelativePath(pkgRel) {
                throw ProjectError.invalidPackage(
                    "Media reference contains an unsafe package-relative path '\(pkgRel)'."
                )
            }
        }

        do {
            return try manifest.validated(supportedCapabilities: supportedCapabilities)
        } catch let error as ProjectError {
            throw error
        } catch {
            throw ProjectError.invalidPackage(error.localizedDescription)
        }
    }

    private static func validateSidecarSchemaVersion(_ found: Int, maxSupported: Int) throws {
        guard found >= 1, found <= maxSupported else {
            throw ProjectError.unsupportedSchemaVersion(found: found, maxSupported: maxSupported)
        }
    }

    private static func validatePackageDirectory(at url: URL, mustExist: Bool) throws {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc != 0 {
            let code = errno
            if code == ENOENT {
                if mustExist {
                    throw ProjectError.invalidPackage("Project package does not exist at '\(url.lastPathComponent)'.")
                }
                return
            }
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not inspect project package '\(url.lastPathComponent)': \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw ProjectError.symlinkRejected(url.path)
        }
        guard fileType == S_IFDIR else {
            throw ProjectError.invalidPackage("Expected a project directory at '\(url.lastPathComponent)'.")
        }
    }

    private static func validateNotSymlinkIfPresent(at url: URL, expectDirectory: Bool) throws {
        var st = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc != 0 {
            let code = errno
            if code == ENOENT { return }
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not inspect '\(url.lastPathComponent)': \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw ProjectError.symlinkRejected(url.path)
        }
        if expectDirectory {
            guard fileType == S_IFDIR else {
                throw ProjectError.ioFailed("Expected a directory at '\(url.lastPathComponent)'.")
            }
        } else {
            guard fileType == S_IFREG else {
                throw ProjectError.corruptFile(name: url.lastPathComponent, detail: "Expected a regular file.")
            }
        }
    }

    private static func validateDestinationForReplace(at destinationURL: URL, overwrite: Bool) throws {
        var st = Darwin.stat()
        let rc = destinationURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.lstat(path, &st)
        }
        if rc != 0 {
            let code = errno
            if code == ENOENT { return }
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not inspect destination '\(destinationURL.lastPathComponent)': \(reason).")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw ProjectError.symlinkRejected(destinationURL.path)
        }
        guard overwrite else {
            throw ProjectError.ioFailed("A project already exists at '\(destinationURL.lastPathComponent)'.")
        }
        if fileType == S_IFDIR, isLockedExclusively(at: destinationURL) {
            throw ProjectError.projectLocked(destinationURL.lastPathComponent)
        }
    }

    private static func createPrivateDirectory(at url: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw ProjectError.ioFailed("Could not create project directory '\(url.lastPathComponent)': \(error.localizedDescription)")
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func writeJSON<T: Encodable>(
        _ value: T,
        to destination: URL,
        in directory: URL,
        fileName: String
    ) throws {
        var data: Data
        do {
            data = try makeEncoder().encode(value)
            data.append(0x0A)
        } catch {
            throw ProjectError.ioFailed("Could not encode '\(fileName)': \(error.localizedDescription)")
        }
        guard data.count <= maximumJSONBytes else {
            throw ProjectError.corruptFile(name: fileName, detail: "Encoded file exceeds the 32 MiB limit.")
        }
        try writePrivateAtomicData(data, to: destination, in: directory)
    }

    private static func readRequiredJSON<T: Decodable>(
        _ type: T.Type,
        from url: URL,
        fileName: String,
        missingError: ProjectError
    ) throws -> T {
        guard let data = try readRegularFileNoFollowIfPresent(at: url, fileName: fileName) else {
            throw missingError
        }
        do {
            return try makeDecoder().decode(T.self, from: data)
        } catch {
            throw ProjectError.corruptFile(name: fileName, detail: error.localizedDescription)
        }
    }

    private static func readOptionalJSON<T: Decodable>(
        _ type: T.Type,
        from url: URL,
        fileName: String
    ) throws -> T? {
        guard let data = try readRegularFileNoFollowIfPresent(at: url, fileName: fileName) else {
            return nil
        }
        do {
            return try makeDecoder().decode(T.self, from: data)
        } catch {
            throw ProjectError.corruptFile(name: fileName, detail: error.localizedDescription)
        }
    }

    private static func readOptionalCompositeProject(from url: URL) throws -> CompositeProject? {
        guard let data = try readRegularFileNoFollowIfPresent(
            at: url,
            fileName: ProjectPackageLayout.compositeProjectFileName
        ) else {
            return nil
        }
        do {
            return try CompositeProject.decodeJSON(data)
        } catch {
            throw ProjectError.corruptFile(
                name: ProjectPackageLayout.compositeProjectFileName,
                detail: error.localizedDescription
            )
        }
    }

    package static func readRegularFileNoFollowIfPresent(
        at url: URL,
        fileName: String,
        maxBytes: Int = maximumJSONBytes
    ) throws -> Data? {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        }
        if fd < 0 {
            let code = errno
            if code == ENOENT { return nil }
            if code == ELOOP {
                throw ProjectError.symlinkRejected(url.path)
            }
            let reason = String(cString: strerror(code))
            throw ProjectError.ioFailed("Could not open '\(fileName)': \(reason).")
        }
        defer { _ = Darwin.close(fd) }

        var info = Darwin.stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not inspect '\(fileName)': \(reason).")
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ProjectError.corruptFile(name: fileName, detail: "Expected a regular file.")
        }
        guard info.st_size <= maxBytes else {
            throw ProjectError.corruptFile(name: fileName, detail: "File exceeds the 32 MiB limit.")
        }

        var data = Data()
        if info.st_size > 0 {
            data.reserveCapacity(Int(info.st_size))
        }
        var buffer = [UInt8](repeating: 0, count: readChunkSize)
        while data.count <= maxBytes {
            let requested = min(maxBytes + 1 - data.count, buffer.count)
            let count = Darwin.read(fd, &buffer, requested)
            if count == 0 {
                return data
            }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                let reason = String(cString: strerror(code))
                throw ProjectError.ioFailed("Could not read '\(fileName)': \(reason).")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw ProjectError.corruptFile(name: fileName, detail: "File exceeds the 32 MiB limit.")
    }

    package static func writePrivateAtomicData(_ data: Data, to destination: URL, in directory: URL) throws {
        try validatePackageDirectory(at: directory, mustExist: true)
        try validateNotSymlinkIfPresent(at: destination, expectDirectory: false)

        let tempURL = directory.appending(path: ".lutty-\(destination.lastPathComponent)-\(UUID().uuidString).tmp")
        let fd = tempURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not create temporary file for '\(destination.lastPathComponent)': \(reason).")
        }

        var closed = false
        var published = false
        defer {
            if !closed { _ = Darwin.close(fd) }
            if !published {
                _ = tempURL.withUnsafeFileSystemRepresentation { path in
                    path.map { Darwin.unlink($0) } ?? 0
                }
            }
        }

        if Darwin.fchmod(fd, mode_t(0o600)) != 0 {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not set permissions on '\(destination.lastPathComponent)': \(reason).")
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    let reason = String(cString: strerror(code))
                    throw ProjectError.ioFailed("Could not write '\(destination.lastPathComponent)': \(reason).")
                }
                written += count
            }
        }

        if Darwin.fsync(fd) != 0 {
            let code = errno
            if code != EINVAL && code != ENOTSUP {
                let reason = String(cString: strerror(code))
                throw ProjectError.ioFailed("Could not flush '\(destination.lastPathComponent)': \(reason).")
            }
        }

        if Darwin.close(fd) != 0 {
            closed = true
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not close '\(destination.lastPathComponent)': \(reason).")
        }
        closed = true

        try validateNotSymlinkIfPresent(at: destination, expectDirectory: false)
        let renamed = tempURL.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst -> Int32 in
                guard let src, let dst else { errno = EINVAL; return -1 }
                return Darwin.rename(src, dst)
            }
        }
        guard renamed == 0 else {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not publish '\(destination.lastPathComponent)': \(reason).")
        }
        published = true
    }

    package static func removeRegularFileNoFollowIfPresent(at url: URL) throws {
        try validateNotSymlinkIfPresent(at: url, expectDirectory: false)
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.unlink(path)
        }
        if rc != 0, errno != ENOENT {
            let reason = String(cString: strerror(errno))
            throw ProjectError.ioFailed("Could not remove '\(url.lastPathComponent)': \(reason).")
        }
    }

    private static func copyPackageContents(from sourceDir: URL, to destDir: URL, isRoot: Bool) throws {
        let excludedRootNames: Set<String> = [
            ProjectPackageLayout.lockFileName,
            ProjectPackageLayout.cliHistoryFileName,
            ProjectPackageLayout.draftFileName,
            // Copied by its own store, so a save can't land halfway through.
            ProjectPackageLayout.editsDatabaseFileName,
            "\(ProjectPackageLayout.editsDatabaseFileName)-wal",
            "\(ProjectPackageLayout.editsDatabaseFileName)-shm",
        ]

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: sourceDir,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            throw ProjectError.ioFailed("Could not enumerate '\(sourceDir.lastPathComponent)': \(error.localizedDescription)")
        }

        for entry in entries {
            try Task.checkCancellation()
            let name = entry.lastPathComponent
            if isRoot {
                if excludedRootNames.contains(name) { continue }
                if name.hasPrefix(".lutty-") && name.hasSuffix(".tmp") { continue }
            }

            var st = Darwin.stat()
            let rc = entry.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { errno = EINVAL; return -1 }
                return Darwin.lstat(path, &st)
            }
            guard rc == 0 else {
                let reason = String(cString: strerror(errno))
                throw ProjectError.ioFailed("Could not inspect '\(name)': \(reason).")
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw ProjectError.symlinkRejected(entry.path)
            }

            let destEntry = destDir.appending(path: name)
            if fileType == S_IFDIR {
                try createPrivateDirectory(at: destEntry)
                try copyPackageContents(from: entry, to: destEntry, isRoot: false)
            } else if fileType == S_IFREG {
                do {
                    try FileManager.default.copyItem(at: entry, to: destEntry)
                } catch {
                    throw ProjectError.ioFailed("Could not copy '\(name)': \(error.localizedDescription)")
                }
            }
        }
    }

    private static func existingLowercasedEntries(in directory: URL) -> Set<String> {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return Set(names.map { $0.lowercased() })
    }

    private static func uniqueFileName(for originalName: String, avoidingLowercased used: inout Set<String>) -> String {
        let trimmed = originalName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = trimmed.isEmpty ? "media" : trimmed
        if used.insert(safeBase.lowercased()).inserted {
            return safeBase
        }
        let nsName = safeBase as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if used.insert(candidate.lowercased()).inserted {
                return candidate
            }
            index += 1
        }
    }

    private static func regularFileSize(at url: URL) -> Int64 {
        regularFileSizeIfPresent(at: url) ?? 0
    }

    private static func regularFileSizeIfPresent(at url: URL) -> Int64? {
        var info = Darwin.stat()
        let rc = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return stat(path, &info)
        }
        guard rc == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    /// Updates paths in the project files written beside the manifest.
    private static func remapSidecars(in packageURL: URL, using remap: ProjectPathRemap) throws {
        #if os(macOS)
        try SpatialStore.relink(remap, in: packageURL)
        #endif
        if let state: ProjectUnifyState = try readOptionalJSON(
            ProjectUnifyState.self,
            from: packageURL.appending(path: ProjectPackageLayout.unifyStateFileName),
            fileName: ProjectPackageLayout.unifyStateFileName
        ), let updated = try remap.updated(state) {
            try saveUnifyState(updated, in: packageURL)
        }
        if let composite = try readOptionalCompositeProject(
            from: packageURL.appending(path: ProjectPackageLayout.compositeProjectFileName)
        ), let updated = try remap.updated(composite, relativeTo: compositeFolder(of: composite, in: packageURL)) {
            try saveCompositeProject(updated, in: packageURL)
        }
        if let state: ProjectRecordState = try readOptionalJSON(
            ProjectRecordState.self,
            from: packageURL.appending(path: ProjectPackageLayout.recordStateFileName),
            fileName: ProjectPackageLayout.recordStateFileName
        ), let updated = try remap.updated(state) {
            try saveRecordState(updated, in: packageURL)
        }
        if let collections: ProjectCollections = try readOptionalJSON(
            ProjectCollections.self,
            from: packageURL.appending(path: ProjectPackageLayout.collectionsFileName),
            fileName: ProjectPackageLayout.collectionsFileName
        ), let updated = try remap.updated(collections) {
            try saveCollections(updated, in: packageURL)
        }
        if let clips: ProjectClipSequences = try readOptionalJSON(
            ProjectClipSequences.self,
            from: packageURL.appending(path: ProjectPackageLayout.clipsFileName),
            fileName: ProjectPackageLayout.clipsFileName
        ), let updated = try remap.updated(clips) {
            try saveClipSequences(updated, in: packageURL)
        }
    }

    /// The folder a Composite's sources are named from when they aren't full paths: the take they came from.
    static func compositeFolder(of composite: CompositeProject?, in packageURL: URL) -> URL {
        guard let folder = composite?.sourceSessionDirectory, folder.hasPrefix("/") else { return packageURL }
        return URL(fileURLWithPath: folder, isDirectory: true)
    }

    /// Files outside the package that its Reel, Composite, Record setup and collections use, other than styles, in a steady order.
    private static func filesNamedBySidecars(in packageURL: URL) throws -> [URL] {
        var named: Set<String> = []
        func collect(_ value: LibraryJSONValue) {
            switch value {
            case .string(let text):
                if text.hasPrefix("/") {
                    named.insert(text)
                } else if text.hasPrefix("file:///"), let url = URL(string: text) {
                    named.insert(url.path)
                } else if text.hasPrefix("{"),
                          let nested = try? JSONDecoder().decode(LibraryJSONValue.self, from: Data(text.utf8)) {
                    collect(nested)
                }
            case .array(let items): items.forEach(collect)
            case .object(let fields): fields.values.forEach(collect)
            case .bool, .int, .double, .null: break
            }
        }
        for name in [ProjectPackageLayout.unifyStateFileName, ProjectPackageLayout.compositeProjectFileName,
                     ProjectPackageLayout.recordStateFileName, ProjectPackageLayout.collectionsFileName,
                     ProjectPackageLayout.clipsFileName] {
            if let json: LibraryJSONValue = try readOptionalJSON(
                LibraryJSONValue.self, from: packageURL.appending(path: name), fileName: name) { collect(json) }
        }
        if let composite = try readOptionalCompositeProject(
            from: packageURL.appending(path: ProjectPackageLayout.compositeProjectFileName)) {
            let folder = compositeFolder(of: composite, in: packageURL)
            for source in composite.sources {
                named.insert(source.resolvedURL(relativeTo: folder).path)
                if let log = source.resolvedPointerLogURL(relativeTo: folder) { named.insert(log.path) }
            }
        }
        let inside = LibraryPathKey.normalizedFolderPath(packageURL.path) + "/"
        let styleExtensions = Cube.supportedExtensions.subtracting(["png"])
        return Set(named.map(LibraryPathKey.normalizedFilePath)).filter { path in
            !path.hasPrefix(inside) && !styleExtensions.contains((path as NSString).pathExtension.lowercased())
        }.sorted().map { URL(fileURLWithPath: $0) }.filter { regularFileSizeIfPresent(at: $0) != nil }
    }

    /// External files named by clip edits (such as voice and screen replacements) outside `packageURL`, in a steady order.
    private static func filesNamedByEdits(in libraryStore: LibraryStore, packageURL: URL) async throws -> [URL] {
        let snapshot = try await libraryStore.loadSnapshot()
        var named: Set<String> = []
        func collect(from edit: LibrarySnapshot.Edit) {
            if let replacements = edit.audio?.voiceReplacements {
                for replacement in replacements where replacement.sourcePath.hasPrefix("/") {
                    named.insert(replacement.sourcePath)
                }
            }
            if let replacements = edit.pictureReplacements {
                for replacement in replacements where replacement.sourcePath.hasPrefix("/") {
                    named.insert(replacement.sourcePath)
                }
            }
        }
        for edit in snapshot.edits.values {
            collect(from: edit)
            if let snapshots = edit.snapshots {
                for snap in snapshots { collect(from: snap.edit) }
            }
        }
        let inside = LibraryPathKey.normalizedFolderPath(packageURL.path) + "/"
        return Set(named.map(LibraryPathKey.normalizedFilePath)).filter { path in
            !path.hasPrefix(inside)
        }.sorted().map { URL(fileURLWithPath: $0) }.filter { regularFileSizeIfPresent(at: $0) != nil }
    }

    private static func makeSeededCompositeProject(name: String, mediaURLs: [URL]) -> CompositeProject {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectName = trimmed.isEmpty ? ProjectKind.composite.untitledName : trimmed
        let audioExtensions: Set<String> = ["wav", "m4a", "mp3", "aac", "aif", "aiff", "flac", "caf"]
        let imageExtensions: Set<String> = [
            "png", "jpg", "jpeg", "heic", "heif", "hif", "tif", "tiff", "webp",
            "arw", "cr2", "cr3", "nef", "dng", "raf", "orf", "rw2",
        ]

        var assignedCamera = false
        let sources: [CompositeSource] = mediaURLs.enumerated().map { index, url in
            let ext = url.pathExtension.lowercased()
            let role: CompositeSourceRole
            let isStill: Bool
            let hasAudio: Bool
            if audioExtensions.contains(ext) {
                role = .voice
                isStill = false
                hasAudio = true
            } else if imageExtensions.contains(ext) {
                role = .content
                isStill = true
                hasAudio = false
            } else {
                if !assignedCamera {
                    role = .camera
                    assignedCamera = true
                } else {
                    role = .screen
                }
                isStill = false
                hasAudio = true
            }
            return CompositeSource(
                id: "source-\(index + 1)",
                path: url.path,
                role: role,
                label: url.deletingPathExtension().lastPathComponent,
                isStillImage: isStill,
                hasAudio: hasAudio
            )
        }

        return CompositeProject(name: projectName, sources: sources)
    }
}
