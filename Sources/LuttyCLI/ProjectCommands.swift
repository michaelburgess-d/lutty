import CoreMedia
import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyUnify
import LuttyComposite
import LuttyProject

/// Implements the `project` CLI command group for `.luttyproj` directory packages (Plan 104 §2.2).
enum ProjectCommands {
    static let directCommandIDs: Set<String> = [
        "project init",
        "project import",
        "project validate",
    ]

    // MARK: - Dispatch

    static func runDirect(_ command: Invocation) async throws -> Any {
        switch command.command.id {
        case "project init":
            return try await initProject(command)
        case "project import":
            return try await importProject(command)
        case "project validate":
            return try await validateProject(command)
        default:
            throw CLIError.usage("Unknown direct project command: \(command.command.id).")
        }
    }

    static func runWithProject(_ command: Invocation, projectPath: String) async throws -> Any {
        switch command.command.id {
        case "project info":
            return try await info(projectPath: projectPath)
        case "project rename":
            return try await rename(command, projectPath: projectPath)
        case "project kind set":
            return try await setKind(command, projectPath: projectPath)
        case "project tabs list":
            return try await tabsList(projectPath: projectPath)
        case "project tabs set":
            return try await tabsSet(command, projectPath: projectPath)
        case "project media add":
            return try await mediaAdd(command, projectPath: projectPath)
        case "project media remove":
            return try await mediaRemove(command, projectPath: projectPath)
        case "project media relink":
            return try await mediaRelink(command, projectPath: projectPath)
        case "project media status":
            return try await mediaStatus(projectPath: projectPath)
        case "project consolidate":
            return try await consolidate(command, projectPath: projectPath)
        case "project save-as":
            return try await saveAs(command, projectPath: projectPath)
        case "project spawn":
            return try await spawn(command, projectPath: projectPath)
        case "project export":
            return try await exportProject(command, projectPath: projectPath)
        default:
            throw CLIError.usage("Unknown project command: \(command.command.id).")
        }
    }

    // MARK: - project init

    private static func initProject(_ command: Invocation) async throws -> [String: Any] {
        guard let rawKind = command["kind"] else {
            throw CLIError.usage("Provide --kind edit|reel|composite|stream.")
        }
        let kind = try parseKind(rawKind)
        let packageURL = ProjectWorkspaceBridge.packageURL(for: command.arguments[0])
        let force = command["force"] != nil
        let includeSubfolders = command["include-subfolders"] != nil

        let mediaMode: MediaStorageMode
        if let rawMode = command["media-mode"] {
            let modeName = try command.choice(rawMode.lowercased(), from: ["referenced", "managed"], label: "media-mode")
            mediaMode = modeName == "managed" ? .managed : .referenced
        } else {
            mediaMode = .referenced
        }

        let name = try resolveProjectName(command["name"], fallbackPackageURL: packageURL, kind: kind)
        let opened = try await createPackage(
            at: packageURL,
            name: name,
            kind: kind,
            folder: command["folder"],
            includeSubfolders: includeSubfolders,
            mediaMode: mediaMode,
            overwrite: force
        )

        let policy = opened.manifest.tabPolicy
        return [
            "path": opened.packageURL.path,
            "id": opened.manifest.id.uuidString,
            "name": opened.manifest.name,
            "kind": opened.manifest.kind.rawValue,
            "cliKind": opened.manifest.kind.cliName,
            "schemaVersion": opened.manifest.schemaVersion,
            "mediaStorageMode": opened.manifest.mediaStorageMode.rawValue,
            "linkedFolder": opened.resolvedLinkedFolder?.path ?? opened.manifest.linkedFolder?.absolutePath ?? NSNull(),
            "mediaCount": opened.manifest.mediaItems.count,
            "visibleTabs": policy.visibleTabs.map(\.rawValue),
            "visibleRailPages": policy.visibleRailPages,
            "deliverable": opened.manifest.kind.deliverableSummary,
        ]
    }

    /// Shared package creator used by `project init` and `draft create`.
    static func createPackage(
        at packageURL: URL,
        name: String,
        kind: ProjectKind,
        folder rawFolder: String?,
        includeSubfolders: Bool,
        extraMedia: [String] = [],
        mediaMode: MediaStorageMode,
        overwrite: Bool = false,
        afterCreate: ((inout OpenedProjectPackage) async throws -> Void)? = nil
    ) async throws -> OpenedProjectPackage {
        var linkedFolder: ProjectFolderRef?
        var collectedURLs: [URL] = []
        var seenPaths: Set<String> = []
        func appendMedia(_ url: URL) {
            let normalized = LibraryPathKey.normalizedFilePath(url.path)
            if seenPaths.insert(normalized).inserted { collectedURLs.append(URL(fileURLWithPath: normalized)) }
        }

        if let rawFolder {
            let folderURL = URL(fileURLWithPath: WorkspaceState.path(rawFolder), isDirectory: true)
            try requireDirectory(folderURL, label: "folder")
            linkedFolder = ProjectPathResolver.makeFolderRef(for: folderURL, packageURL: packageURL, includeSubfolders: includeSubfolders)
            try MediaFiles.scan(folderURL, recursive: includeSubfolders).forEach(appendMedia)
        } else if includeSubfolders {
            throw CLIError.usage("--include-subfolders requires --folder.")
        }

        var explicitPaths: Set<String> = []
        for rawMedia in extraMedia {
            let url = URL(fileURLWithPath: WorkspaceState.path(rawMedia))
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                throw CLIError.failed("E_MEDIA", "Media file does not exist: \(url.path).")
            }
            let items: [URL] = isDir.boolValue ? try MediaFiles.scan(url, recursive: false) : [url]
            for item in items {
                guard MediaFiles.isMedia(item) else {
                    throw CLIError.failed("E_MEDIA", "Unsupported media item \(item.itemName).")
                }
                explicitPaths.insert(LibraryPathKey.normalizedFilePath(item.path))
                appendMedia(item)
            }
        }

        var mediaItems = ProjectPathResolver.makeMediaRefs(for: collectedURLs, packageURL: packageURL)
        for index in mediaItems.indices where explicitPaths.contains(LibraryPathKey.normalizedFilePath(mediaItems[index].absolutePath)) {
            mediaItems[index].addedIndividually = true
        }

        let initialStorageMode: MediaStorageMode = (mediaMode == .managed && !mediaItems.isEmpty) ? .referenced : mediaMode
        var manifest = ProjectManifest(
            name: name, kind: kind, mediaStorageMode: initialStorageMode,
            linkedFolder: linkedFolder, mediaItems: mediaItems
        )
        manifest.viewState.selectedMediaID = mediaItems.first?.id

        var unifyState: ProjectUnifyState?
        if kind == .reel {
            // A reel uses each picture once, not its RAW and its JPEG.
            var scanned = WorkspaceState()
            scanned.files = collectedURLs.map(\.path)
            await scanned.readNewCameraFacts()
            unifyState = await newReelState(scanned.pictures.map { UnifySource(url: WorkspaceState.url($0)) })
        }

        do {
            let created = try await ProjectPackageStore.create(
                at: packageURL,
                manifest: manifest,
                exportConfiguration: ProjectExportConfiguration.newProject(kind),
                unifyState: unifyState,
                compositeProject: kind == .composite ? CompositeProject(name: name) : nil,
                recordState: (kind == .composite || kind == .stream)
                    ? ProjectRecordState(layoutID: kind == .stream ? "screen" : "default") : nil,
                batchState: kind == .mediaEdit ? ProjectBatchState() : nil,
                overwrite: overwrite,
                keepsReplaced: true
            )
            let opened = try await ProjectPackageStore.complete(created) { opened in
                try await ProjectWorkspaceBridge.readNewCameraFacts(of: collectedURLs, in: opened.libraryStore)
                if mediaMode == .managed && !mediaItems.isEmpty {
                    let consolidated = try await ProjectPackageStore.consolidateMedia(
                        in: opened.packageURL, libraryStore: opened.libraryStore,
                        stylePaths: [], includeStyles: false, dryRun: false
                    )
                    opened.manifest = consolidated.updatedManifest
                    opened.resolvedMedia = ProjectPathResolver.resolve(
                        mediaRefs: consolidated.updatedManifest.mediaItems, packageURL: opened.packageURL
                    )
                }
                if let afterCreate { try await afterCreate(&opened) }
            }
            await opened.libraryStore.checkpointAndClose()
            return opened
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
    }

    // MARK: - project info

    private static func info(projectPath: String) async throws -> [String: Any] {
        try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
            let exportPlan = try await computeExportPlan(for: opened, configOverride: nil)
            let diskUsageBytes = ProjectPackageStore.diskUsageBytes(at: opened.packageURL)
            let resolvedCount = opened.resolvedMedia.count(where: { $0.tier != .missing })
            let missingCount = opened.resolvedMedia.count(where: { $0.tier == .missing })
            let policy = opened.manifest.tabPolicy
            return [
                "path": opened.packageURL.path,
                "id": opened.manifest.id.uuidString,
                "name": opened.manifest.name,
                "kind": opened.manifest.kind.rawValue,
                "cliKind": opened.manifest.kind.cliName,
                "schemaVersion": opened.manifest.schemaVersion,
                "mediaStorageMode": opened.manifest.mediaStorageMode.rawValue,
                "linkedFolder": opened.resolvedLinkedFolder?.path ?? opened.manifest.linkedFolder?.absolutePath ?? NSNull(),
                "mediaCount": opened.manifest.mediaItems.count,
                "resolvedCount": resolvedCount,
                "missingCount": missingCount,
                "visibleTabs": policy.visibleTabs.map(\.rawValue),
                "visibleRailPages": policy.visibleRailPages,
                "deliverable": opened.manifest.kind.deliverableSummary,
                "exportPlan": try jsonISO8601(exportPlan),
                "diskUsageBytes": diskUsageBytes,
            ]
        }
    }

    // MARK: - project rename

    private static func rename(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let newName = command.arguments[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else {
            throw CLIError.usage("Project name must not be empty.")
        }
        let renamePackage = command["rename-package"] != nil
        let sourceURL = ProjectWorkspaceBridge.packageURL(for: projectPath)

        let lock: ProjectPackageLockHandle
        do {
            lock = try ProjectPackageStore.acquireLock(for: sourceURL, exclusive: true)
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
        defer { lock.release() }

        var opened: OpenedProjectPackage
        do {
            opened = try await ProjectPackageStore.open(at: sourceURL, readOnly: false)
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }

        let oldName = opened.manifest.name
        let projectID = opened.manifest.id.uuidString
        var finalURL = opened.packageURL
        var didRenamePackage = false

        do {
            opened.manifest.name = newName
            opened.manifest.modifiedAt = Date()
            try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)
            if var composite = opened.compositeProject, opened.manifest.kind == .composite {
                composite.name = newName
                try ProjectPackageStore.saveCompositeProject(composite, in: opened.packageURL)
            }
            await opened.libraryStore.checkpointAndClose()

            if renamePackage {
                let stem = ProjectExportPlan.sanitisedStem(newName)
                let targetURL = opened.packageURL
                    .deletingLastPathComponent()
                    .appending(path: "\(stem).\(ProjectPackageLayout.fileExtension)")
                    .standardizedFileURL
                if targetURL != opened.packageURL {
                    try Render.requireNewFile(targetURL)
                    _ = try await ProjectPackageStore.movePackage(
                        from: opened.packageURL,
                        to: targetURL,
                        holdLock: false
                    )
                    finalURL = targetURL
                    didRenamePackage = true
                    ProjectWorkspaceBridge.removeProjectHistoryIfPresent(in: targetURL)
                }
            }
        } catch {
            await opened.libraryStore.checkpointAndClose()
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }

        return [
            "id": projectID,
            "oldName": oldName,
            "name": newName,
            "path": finalURL.path,
            "renamedPackage": didRenamePackage,
        ]
    }

    // MARK: - project kind set

    private static func setKind(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let newKind = try parseKind(command.arguments[0])
        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: true) { opened in
            let oldKind = opened.manifest.kind
            opened.manifest.kind = newKind
            let fallbackPage = opened.manifest.tabPolicy.fallbackPage(
                for: opened.manifest.viewState.lastPage ?? newKind.startingPageName
            )
            opened.manifest.viewState.lastPage = fallbackPage
            opened.manifest.modifiedAt = Date()

            // Non-destructively initialize missing kind sidecars so export planning works immediately.
            if newKind == .reel, opened.unifyState == nil {
                let urls = opened.resolvedMedia.compactMap(\.resolvedURL)
                let pictures = try await ProjectWorkspaceBridge.pictureState(of: urls, in: opened.libraryStore).pictures
                let sources = await gradedSources(pictures.map(WorkspaceState.url), in: opened)
                let state = await newReelState(sources)
                try ProjectPackageStore.saveUnifyState(state, in: opened.packageURL)
                opened.unifyState = state
            } else if newKind == .composite, opened.compositeProject == nil {
                let composite = CompositeProject(name: opened.manifest.name)
                try ProjectPackageStore.saveCompositeProject(composite, in: opened.packageURL)
                opened.compositeProject = composite
            }

            try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)
            if newKind != oldKind {
                ProjectWorkspaceBridge.removeProjectHistoryIfPresent(in: opened.packageURL)
            }
            let policy = opened.manifest.tabPolicy
            let exportPlan = try await computeExportPlan(for: opened, configOverride: nil)
            return [
                "oldKind": oldKind.rawValue,
                "oldCliKind": oldKind.cliName,
                "kind": newKind.rawValue,
                "cliKind": newKind.cliName,
                "visibleTabs": policy.visibleTabs.map(\.rawValue),
                "visibleRailPages": policy.visibleRailPages,
                "deliverable": newKind.deliverableSummary,
                "exportPlan": try jsonISO8601(exportPlan),
            ]
        }
    }

    // MARK: - project tabs list / set

    private static func tabsList(projectPath: String) async throws -> [String: Any] {
        try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
            tabsPayload(for: opened.manifest)
        }
    }

    private static func tabsSet(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let enableTabs = try command.values("enable").map(parseTab)
        let disableTabs = try command.values("disable").map(parseTab)
        let reset = command["reset"] != nil

        guard reset || !enableTabs.isEmpty || !disableTabs.isEmpty else {
            throw CLIError.usage("Provide --enable TAB, --disable TAB, or --reset.")
        }

        let conflicts = Set(enableTabs).intersection(disableTabs)
        if let first = conflicts.sorted(by: { $0.rawValue < $1.rawValue }).first {
            throw CLIError.usage("Cannot both enable and disable tab '\(first.rawValue)'.")
        }

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: true) { opened in
            let toggleable = ProjectTabPolicy.toggleableOptionalTabs(for: opened.manifest.kind)
            let toggleableSet = Set(toggleable)
            let toggleableNames = toggleable.map(\.rawValue).joined(separator: ", ")

            for tab in enableTabs + disableTabs {
                let isLegacyAudioToggle = tab == .audio && toggleableSet.contains(.video)
                guard toggleableSet.contains(tab) || isLegacyAudioToggle else {
                    throw CLIError.usage(
                        "Tab '\(tab.rawValue)' cannot be toggled in a \(opened.manifest.kind.displayName) project. "
                            + "Toggleable tabs: \(toggleableNames)."
                    )
                }
            }

            var overrides = reset ? ProjectTabOverrides() : opened.manifest.tabOverrides
            for tab in enableTabs {
                overrides.enabled.insert(tab)
                overrides.disabled.remove(tab)
            }
            for tab in disableTabs {
                overrides.disabled.insert(tab)
                overrides.enabled.remove(tab)
            }
            opened.manifest.tabOverrides = overrides
            opened.manifest.modifiedAt = Date()
            try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)
            return tabsPayload(for: opened.manifest)
        }
    }

    private static func tabsPayload(for manifest: ProjectManifest) -> [String: Any] {
        let policy = manifest.tabPolicy
        let defaults = ProjectTabPolicy.defaultTabs(for: manifest.kind)
        let toggleable = ProjectTabPolicy.toggleableOptionalTabs(for: manifest.kind)
        return [
            "kind": manifest.kind.rawValue,
            "cliKind": manifest.kind.cliName,
            "visibleTabs": policy.visibleTabs.map(\.rawValue),
            "visibleRailPages": policy.visibleRailPages,
            "defaultTabs": ProjectTab.allCases.filter { defaults.contains($0) }.map(\.rawValue),
            "toggleableTabs": toggleable.map(\.rawValue),
            "enabledOverrides": manifest.tabOverrides.enabled.map(\.rawValue).sorted(),
            "disabledOverrides": manifest.tabOverrides.disabled.map(\.rawValue).sorted(),
        ]
    }

    // MARK: - project media add / remove / relink / status

    private static func mediaAdd(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        var expandedURLs: [URL] = []
        for rawPath in command.arguments {
            let url = URL(fileURLWithPath: WorkspaceState.path(rawPath))
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                throw CLIError.failed("E_MEDIA", "Media file does not exist: \(url.path).")
            }
            if isDir.boolValue {
                expandedURLs.append(contentsOf: try MediaFiles.scan(url, recursive: false))
            } else {
                guard MediaFiles.isMedia(url) else {
                    throw CLIError.failed("E_MEDIA", "Unsupported media item \(url.itemName).")
                }
                expandedURLs.append(url)
            }
        }

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: true) { opened in
            var existingPaths: Set<String> = []
            for resolved in opened.resolvedMedia {
                existingPaths.insert(LibraryPathKey.normalizedFilePath(resolved.updatedRef.absolutePath))
                if let resolvedURL = resolved.resolvedURL {
                    existingPaths.insert(LibraryPathKey.normalizedFilePath(resolvedURL.path))
                }
            }

            var addedPaths: [String] = []
            var skippedPaths: [String] = []
            var addedURLs: [URL] = []
            var newURLs: [URL] = []

            for url in expandedURLs {
                let normalized = LibraryPathKey.normalizedFilePath(url.path)
                guard existingPaths.insert(normalized).inserted else {
                    skippedPaths.append(normalized)
                    continue
                }
                newURLs.append(url)
                addedPaths.append(normalized)
                addedURLs.append(URL(fileURLWithPath: normalized))
            }

            if !addedURLs.isEmpty {
                var refs = ProjectPathResolver.makeMediaRefs(for: newURLs, packageURL: opened.packageURL)
                for index in refs.indices { refs[index].addedIndividually = true }
                opened.manifest.mediaItems += refs
                let added = Set(addedPaths)
                opened.manifest.removedMedia.removeAll { added.contains($0.path) }
                if opened.manifest.viewState.selectedMediaID == nil {
                    opened.manifest.viewState.selectedMediaID = refs.first?.id
                }
                opened.manifest.modifiedAt = Date()
                try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)

                let known = opened.resolvedMedia.map { $0.resolvedURL ?? URL(fileURLWithPath: $0.updatedRef.absolutePath) }
                let pictures = Set(try await ProjectWorkspaceBridge.readNewCameraFacts(of: known + addedURLs, in: opened.libraryStore)
                    .map(\.path))
                if opened.manifest.kind == .reel {
                    let addedPictures = addedURLs.filter { pictures.contains($0.path) }
                    var unify = opened.unifyState ?? ProjectUnifyState()
                    let appended = unify.commit.appending(addedPictures)
                    var options = appended.options
                    // The first media sets the shape of a new Reel, as it does in the app, unless someone picked one.
                    if !addedPictures.isEmpty, opened.unifyState == nil || unify.canvasFollowsMedia {
                        options.canvas = await newReelState(appended.files.map { UnifySource(url: $0) }).commit.options.canvas
                        unify.canvasFollowsMedia = false
                    }
                    unify.commit = UnifyCommit(files: appended.files, options: options)
                    try ProjectPackageStore.saveUnifyState(unify, in: opened.packageURL)
                    opened.unifyState = unify
                }

                if opened.manifest.mediaStorageMode == .managed {
                    let consolidated = try await ProjectPackageStore.consolidateMedia(
                        in: opened.packageURL,
                        libraryStore: opened.libraryStore,
                        stylePaths: [],
                        includeStyles: false,
                        dryRun: false
                    )
                    opened.manifest = consolidated.updatedManifest
                }
            }

            return [
                "added": addedPaths,
                "skipped": skippedPaths,
                "mediaCount": opened.manifest.mediaItems.count,
            ]
        }
    }

    private static func mediaRemove(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: true) { opened in
            var removedPaths: [String] = []
            var removed: [RemovedProjectMedia] = []
            var removedIDs: Set<UUID> = []
            var notFound: [String] = []

            for rawTarget in command.arguments {
                let normalizedTarget = LibraryPathKey.normalizedFilePath(WorkspaceState.path(rawTarget))
                let targetUUID = UUID(uuidString: rawTarget)
                let matchingIndices = opened.manifest.mediaItems.indices.filter { idx in
                    let ref = opened.manifest.mediaItems[idx]
                    if let targetUUID, ref.id == targetUUID { return true }
                    if ref.absolutePath == rawTarget || LibraryPathKey.normalizedFilePath(ref.absolutePath) == normalizedTarget {
                        return true
                    }
                    if idx < opened.resolvedMedia.count,
                       let resolvedURL = opened.resolvedMedia[idx].resolvedURL,
                       LibraryPathKey.normalizedFilePath(resolvedURL.path) == normalizedTarget {
                        return true
                    }
                    return false
                }
                guard !matchingIndices.isEmpty else {
                    notFound.append(rawTarget)
                    continue
                }
                for idx in matchingIndices {
                    let ref = opened.manifest.mediaItems[idx]
                    removedIDs.insert(ref.id)
                    let path = (idx < opened.resolvedMedia.count ? opened.resolvedMedia[idx].resolvedURL?.path : nil)
                        ?? ref.absolutePath
                    removedPaths.append(LibraryPathKey.normalizedFilePath(path))
                    removed.append(RemovedProjectMedia(path: path, addedIndividually: ref.addedIndividually))
                }
            }

            if !removedIDs.isEmpty {
                let fromReel = command["from-reel"] != nil
                if let problem = RemovedProjectMedia.problem(removing: removedPaths.map { URL(fileURLWithPath: $0) },
                                                             collections: [.mediaEdit, .reel].contains(opened.manifest.kind)
                                                                ? opened.collections?.files ?? [] : [],
                                                             clips: opened.manifest.kind.supportsClipSequences
                                                                ? opened.clips?.files ?? [] : []) {
                    throw CLIError.failed("E_MEDIA", problem)
                }
                if let problem = RemovedProjectMedia.problem(
                    removing: removedPaths.map { URL(fileURLWithPath: $0) },
                    reel: opened.manifest.kind == .reel && !fromReel ? opened.unifyState?.commit.files ?? [] : [],
                    composite: opened.manifest.kind == .composite
                        ? (opened.compositeProject?.sources ?? []).map { $0.resolvedURL(relativeTo: nil) } : []) {
                    throw CLIError.failed("E_MEDIA", opened.manifest.kind == .reel
                        ? problem + " Add --from-reel to do both." : problem)
                }
                let removedSet = Set(removedPaths)
                opened.manifest.mediaItems.removeAll { removedIDs.contains($0.id) }
                // The linked folder would bring them back. Their edits stay saved, for when they are added again.
                opened.manifest.removedMedia += removed
                if let currentID = opened.manifest.viewState.selectedMediaID, removedIDs.contains(currentID) {
                    opened.manifest.viewState.selectedMediaID = opened.manifest.mediaItems.first?.id
                }
                if case .string(let clipsPath) = opened.manifest.viewState.unknownFields["clipsFilmPath"],
                   removedSet.contains(LibraryPathKey.normalizedFilePath(clipsPath)) {
                    opened.manifest.viewState.unknownFields["clipsFilmPath"] = nil
                    opened.manifest.viewState.unknownFields["clipsOpen"] = nil
                }
                opened.manifest.modifiedAt = Date()
                try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)

                if var batch = opened.batchState {
                    let filtered = batch.selectedMediaIDs.filter { !removedIDs.contains($0) }
                    if filtered != batch.selectedMediaIDs {
                        batch.selectedMediaIDs = filtered
                        try ProjectPackageStore.saveBatchState(batch, in: opened.packageURL)
                        opened.batchState = batch
                    }
                }

                if var unify = opened.unifyState {
                    let updated = unify.commit.filteringShots { _, url in
                        !removedSet.contains(LibraryPathKey.normalizedFilePath(url.path))
                    }
                    if updated != unify.commit {
                        unify.commit = updated
                        try ProjectPackageStore.saveUnifyState(unify, in: opened.packageURL)
                        opened.unifyState = unify
                    }
                }

                if var clips = opened.clips, clips.purge(paths: removedSet) {
                    try ProjectPackageStore.saveClipSequences(clips, in: opened.packageURL)
                    opened.clips = clips
                }
                ProjectWorkspaceBridge.removeProjectHistoryIfPresent(in: opened.packageURL)
            }

            return [
                "removed": removedPaths,
                "notFound": notFound,
                "mediaCount": opened.manifest.mediaItems.count,
            ]
        }
    }

    private static func mediaRelink(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let rawOld = command.arguments[0]
        let oldNormalized = LibraryPathKey.normalizedFilePath(WorkspaceState.path(rawOld))
        if VirtualCopyKey.isCopy(oldNormalized) {
            throw CLIError.failed("E_MEDIA", "A virtual copy can’t be relinked on its own. Relink its file instead.")
        }
        let newNormalized = LibraryPathKey.normalizedFilePath(WorkspaceState.mediaPath(command.arguments[1]))
        let newURL = URL(fileURLWithPath: newNormalized)

        var info = Darwin.stat()
        guard stat(newNormalized, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              FileManager.default.isReadableFile(atPath: newNormalized),
              MediaFiles.isMedia(newURL) else {
            throw CLIError.failed("E_MEDIA", "Replacement must be a readable media file: \(newNormalized).")
        }

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: true) { opened in
            let oldUUID = UUID(uuidString: rawOld)
            let index: Int?
            if let oldUUID {
                index = opened.manifest.mediaItems.indices.first { opened.manifest.mediaItems[$0].id == oldUUID }
            } else {
                let candidatePaths = opened.manifest.mediaItems.enumerated().flatMap { idx, ref -> [String] in
                    var paths = [ref.absolutePath]
                    if idx < opened.resolvedMedia.count, let resolvedURL = opened.resolvedMedia[idx].resolvedURL {
                        paths.append(resolvedURL.path)
                    }
                    return paths
                }
                if let matched = CanonicalPath.match(rawOld, in: candidatePaths) {
                    index = opened.manifest.mediaItems.indices.first { idx in
                        opened.manifest.mediaItems[idx].absolutePath == matched
                            || (idx < opened.resolvedMedia.count && opened.resolvedMedia[idx].resolvedURL?.path == matched)
                    }
                } else {
                    index = nil
                }
            }
            guard let index else {
                throw CLIError.failed("E_MEDIA", "Media item '\(rawOld)' was not found in this project.")
            }

            let oldRef = opened.manifest.mediaItems[index]
            let oldAbs = LibraryPathKey.normalizedFilePath(oldRef.absolutePath)
            var remappedEditCount = 0
            if !CanonicalPath.matches(oldAbs, newNormalized) {
                do {
                    remappedEditCount = try await ProjectRelink.perform(
                        [.init(missing: URL(fileURLWithPath: oldAbs), replacement: newURL)], in: &opened)
                } catch let refusal as ProjectRelinkRefusal {
                    throw CLIError.failed("E_MEDIA", refusal.reason)
                }
                ProjectWorkspaceBridge.removeProjectHistoryIfPresent(in: opened.packageURL)
            }

            return [
                "id": oldRef.id.uuidString,
                "old": oldAbs,
                "new": newNormalized,
                "remappedEditCount": remappedEditCount,
            ]
        }
    }

    private static func mediaStatus(projectPath: String) async throws -> [String: Any] {
        try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
            var countsByTier: [String: Int] = [
                ProjectResolutionTier.packageRelative.rawValue: 0,
                ProjectResolutionTier.siblingRelative.rawValue: 0,
                ProjectResolutionTier.bookmark.rawValue: 0,
                ProjectResolutionTier.absolute.rawValue: 0,
                ProjectResolutionTier.missing.rawValue: 0,
            ]
            var items: [[String: Any]] = []
            items.reserveCapacity(opened.resolvedMedia.count)

            for resolved in opened.resolvedMedia {
                countsByTier[resolved.tier.rawValue, default: 0] += 1
                items.append([
                    "id": resolved.ref.id.uuidString,
                    "absolutePath": resolved.ref.absolutePath,
                    "resolvedPath": resolved.resolvedURL?.path ?? NSNull(),
                    "packageRelativePath": resolved.ref.packageRelativePath ?? NSNull(),
                    "siblingRelativePath": resolved.ref.siblingRelativePath ?? NSNull(),
                    "tier": resolved.tier.rawValue,
                    "missing": resolved.tier == .missing,
                    "didRelocate": resolved.didRelocate,
                    "roleHint": resolved.ref.roleHint ?? NSNull(),
                ])
            }

            let missingCount = countsByTier[ProjectResolutionTier.missing.rawValue] ?? 0
            return [
                "mediaStorageMode": opened.manifest.mediaStorageMode.rawValue,
                "mediaCount": items.count,
                "resolvedCount": items.count - missingCount,
                "missingCount": missingCount,
                "countsByTier": countsByTier,
                "items": items,
                "removed": opened.manifest.removedMedia.map(\.path),
            ]
        }
    }

    // MARK: - project consolidate

    private static func consolidate(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let includeStyles = command["include-styles"] != nil
        let dryRun = command["dry-run"] != nil

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: !dryRun, lastSavedIfOpen: true) { opened in
            var styleURLs: [URL] = []
            if includeStyles {
                let snapshot = try await opened.libraryStore.loadSnapshot()
                var seen: Set<String> = []
                func appendStylePath(_ raw: String?) {
                    guard let raw, !raw.isEmpty, StockLook(rawValue: raw) == nil else { return }
                    let normalized = LibraryPathKey.normalizedFilePath(raw)
                    if seen.insert(normalized).inserted {
                        styleURLs.append(URL(fileURLWithPath: normalized))
                    }
                }
                for path in snapshot.styles {
                    appendStylePath(path)
                }
                for edit in snapshot.edits.values.flatMap({ [$0] + ($0.snapshots ?? []).map(\.edit) }) {
                    appendStylePath(edit.look)
                    appendStylePath(edit.technical)
                    for layer in edit.styleLayers ?? [] {
                        appendStylePath(layer.styleKey)
                    }
                }
            }

            let result = try await ProjectPackageStore.consolidateMedia(
                in: opened.packageURL,
                libraryStore: opened.libraryStore,
                stylePaths: styleURLs,
                includeStyles: includeStyles,
                dryRun: dryRun
            )
            if !dryRun, result.copiedMediaCount > 0 || result.copiedStyleCount > 0 {
                ProjectWorkspaceBridge.removeProjectHistoryIfPresent(in: opened.packageURL)
            }
            return [
                "dryRun": result.dryRun,
                "copiedMediaCount": result.copiedMediaCount,
                "copiedStyleCount": result.copiedStyleCount,
                "skippedCount": result.skippedCount,
                "bytesCopied": result.bytesCopied,
                "mediaStorageMode": result.updatedManifest.mediaStorageMode.rawValue,
                "mediaCount": result.updatedManifest.mediaItems.count,
            ]
        }
    }

    // MARK: - project save-as

    private static func saveAs(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let destURL = ProjectWorkspaceBridge.packageURL(for: command.arguments[0])
        let newName = command["name"]
        let consolidate = command["consolidate"] != nil
        let includeStyles = command["include-styles"] != nil
        let force = command["force"] != nil

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: true) { opened in
            let saved = try await ProjectPackageStore.saveAs(
                from: opened.packageURL,
                sourceLibraryStore: opened.libraryStore,
                to: destURL,
                newName: newName,
                consolidateMedia: consolidate,
                includeStyles: includeStyles,
                overwrite: force
            )
            await saved.libraryStore.checkpointAndClose()
            return [
                "source": opened.packageURL.path,
                "path": saved.packageURL.path,
                "id": saved.manifest.id.uuidString,
                "name": saved.manifest.name,
                "kind": saved.manifest.kind.rawValue,
                "cliKind": saved.manifest.kind.cliName,
                "mediaStorageMode": saved.manifest.mediaStorageMode.rawValue,
                "mediaCount": saved.manifest.mediaItems.count,
            ]
        }
    }

    // MARK: - project spawn

    private static func spawn(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        guard let rawKind = command["kind"] else {
            throw CLIError.usage("Provide --kind edit|reel|composite|stream.")
        }
        let kind = try parseKind(rawKind)
        let scope = try command.choice(command["scope"] ?? "all", from: ["selected", "picked", "all"], label: "scope")
        let destURL = ProjectWorkspaceBridge.packageURL(for: command.arguments[0])
        let force = command["force"] != nil
        let name = try resolveProjectName(command["name"], fallbackPackageURL: destURL, kind: kind)

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
            let selectedURLs = try await resolveSpawnMediaURLs(scope: scope, kind: kind, in: opened)
            var reelOptions = UnifyOptions()
            if kind == .reel {
                let sources = await gradedSources(selectedURLs, in: opened)
                reelOptions = await UnifyOptions.newReel(of: sources)
            }
            let spawned = try await ProjectPackageStore.spawn(
                from: opened.packageURL,
                sourceLibraryStore: opened.libraryStore,
                to: destURL,
                kind: kind,
                name: name,
                selectedURLs: selectedURLs,
                reelOptions: reelOptions,
                overwrite: force
            )
            await spawned.libraryStore.checkpointAndClose()
            return [
                "source": opened.packageURL.path,
                "path": spawned.packageURL.path,
                "id": spawned.manifest.id.uuidString,
                "name": spawned.manifest.name,
                "kind": spawned.manifest.kind.rawValue,
                "cliKind": spawned.manifest.kind.cliName,
                "scope": scope,
                "mediaCount": spawned.manifest.mediaItems.count,
            ]
        }
    }

    /// An Edit project takes both files of a picture, and the others one file for each picture.
    private static func resolveSpawnMediaURLs(
        scope: String,
        kind: ProjectKind,
        in opened: OpenedProjectPackage
    ) async throws -> [URL] {
        let all = opened.resolvedMedia.map { $0.resolvedURL ?? URL(fileURLWithPath: $0.updatedRef.absolutePath) }
            .filter { !$0.path.isEmpty }
        let pairs = try await ProjectWorkspaceBridge.pictureState(of: all, in: opened.libraryStore).picturePairs
        let chosen = try await resolveScopedURLs(scope: scope, in: opened)
        guard !pairs.isEmpty else { return chosen }
        var seen: Set<String> = []
        return chosen.flatMap { url -> [URL] in
            let file = WorkspaceState.url(LibraryPathKey.normalizedFilePath(url.path))
            return kind == .mediaEdit ? [file] + (pairs.mate(of: file).map { [$0] } ?? []) : [pairs.shown(file)]
        }.filter { seen.insert($0.path).inserted }
    }

    static func resolveScopedURLs(
        scope: String,
        in opened: OpenedProjectPackage
    ) async throws -> [URL] {
        let allResolved: [(id: UUID, url: URL)] = opened.resolvedMedia.compactMap { item in
            let url = item.resolvedURL ?? URL(fileURLWithPath: item.updatedRef.absolutePath)
            guard !url.path.isEmpty else { return nil }
            return (item.ref.id, url.standardizedFileURL)
        }

        switch scope {
        case "all":
            return allResolved.map(\.url)
        case "selected":
            let selectedIDs = opened.batchState?.selectedMediaIDs ?? []
            if !selectedIDs.isEmpty {
                let byID = Dictionary(uniqueKeysWithValues: allResolved.map { ($0.id, $0.url) })
                return selectedIDs.compactMap { byID[$0] }
            }
            if let currentID = opened.manifest.viewState.selectedMediaID,
               let match = allResolved.first(where: { $0.id == currentID }) {
                return [match.url]
            }
            return []
        case "picked":
            let snapshot = try await opened.libraryStore.loadSnapshot()
            let marks = snapshot.marks ?? [:]
            let picks = allResolved.compactMap { entry -> URL? in
                let key = LibraryPathKey.normalizedFilePath(entry.url.path)
                return marks[key] == .pick ? entry.url : nil
            }
            guard picks.count > 1 else { return picks }
            let savedOrder = snapshot.profileGridOrder?[CameraClocks.finishOrderKey] ?? []
            let unordered = CameraClocks.unorderedPicks(picks, savedOrder: savedOrder)
            let metadata: [URL: MediaMetadata] = unordered.count > 1
                ? await CameraClocks.readDates(for: unordered)
                : [:]
            return CameraClocks(snapshot.cameraClocks).orderedPicks(picks, savedOrder: savedOrder) { metadata[$0] }
        default:
            throw CLIError.usage("Scope must be selected, picked, or all.")
        }
    }

    // MARK: - project export

    private static func exportProject(_ command: Invocation, projectPath: String) async throws -> [String: Any] {
        let outputArg = command.arguments.first
        let destOption = command["destination"]
        if outputArg != nil && destOption != nil {
            throw CLIError.usage("Use either positional OUTPUT or --destination DIR, not both.")
        }
        let planOnly = command["plan"] != nil
        let overwrite = command["overwrite"] != nil

        return try await ProjectWorkspaceBridge.withLockedProject(at: projectPath, exclusive: false, lastSavedIfOpen: true) { opened in
            var effectiveConfig = opened.exportConfiguration
            var explicitOutputFileURL: URL?

            if let destOption {
                let destURL = URL(fileURLWithPath: WorkspaceState.path(destOption), isDirectory: true)
                effectiveConfig.destination = .customFolder(
                    ProjectPathResolver.makeFolderRef(for: destURL, packageURL: opened.packageURL, createBookmark: false)
                )
            } else if let outputArg {
                let resolved = URL(fileURLWithPath: WorkspaceState.path(outputArg))
                var isDir: ObjCBool = false
                let existsAsDir = FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) && isDir.boolValue
                let hasFileExtension = !resolved.pathExtension.isEmpty
                if !existsAsDir && (opened.manifest.kind == .reel || opened.manifest.kind == .composite || hasFileExtension) {
                    explicitOutputFileURL = resolved
                    let parentDir = resolved.deletingLastPathComponent()
                    effectiveConfig.destination = .customFolder(
                        ProjectPathResolver.makeFolderRef(for: parentDir, packageURL: opened.packageURL, createBookmark: false)
                    )
                    let stem = resolved.deletingPathExtension().lastPathComponent
                    if !stem.isEmpty {
                        if opened.manifest.kind == .reel {
                            effectiveConfig.reel.filenameStem = stem
                        } else if opened.manifest.kind == .composite {
                            effectiveConfig.composite.filenameStem = stem
                        }
                    }
                } else {
                    effectiveConfig.destination = .customFolder(
                        ProjectPathResolver.makeFolderRef(for: resolved, packageURL: opened.packageURL, createBookmark: false)
                    )
                }
            }

            let plan = try await computeExportPlan(for: opened, configOverride: effectiveConfig)
            let firstSourceURL = opened.resolvedMedia.first?.resolvedURL
            let destinationDirURL = ProjectExportPlan.resolveDestinationURL(
                configuration: effectiveConfig,
                projectName: opened.manifest.name,
                packageURL: opened.packageURL,
                isScratch: false,
                firstSourceURL: firstSourceURL,
                isBundledExample: false
            )

            let planJSON = try jsonISO8601(plan)
            if planOnly {
                var payload = (planJSON as? [String: Any]) ?? [:]
                payload["cliKind"] = plan.kind.cliName
                payload["isBlocked"] = plan.isBlocked
                payload["destinationPath"] = opened.manifest.kind == .stream ? NSNull() : destinationDirURL.path
                return payload
            }

            switch opened.manifest.kind {
            case .stream:
                throw CLIError.failed(
                    "E_PROJECT_KIND_MISMATCH",
                    "Project '\(opened.manifest.name)' is a Live Stream project. Live Stream outputs On Air rather than file export."
                )

            case .mediaEdit:
                return try await executeMediaEditExport(
                    opened: opened,
                    config: effectiveConfig,
                    plan: plan,
                    planJSON: planJSON,
                    destinationDirURL: destinationDirURL,
                    explicitOutputFileURL: explicitOutputFileURL,
                    overwrite: overwrite
                )

            case .reel:
                return try await executeReelExport(
                    opened: opened,
                    plan: plan,
                    planJSON: planJSON,
                    destinationDirURL: destinationDirURL,
                    explicitOutputFileURL: explicitOutputFileURL,
                    overwrite: overwrite
                )

            case .composite:
                return try await executeCompositeExport(
                    opened: opened,
                    plan: plan,
                    planJSON: planJSON,
                    destinationDirURL: destinationDirURL,
                    explicitOutputFileURL: explicitOutputFileURL,
                    overwrite: overwrite
                )
            }
        }
    }

    private static func executeMediaEditExport(
        opened: OpenedProjectPackage,
        config: ProjectExportConfiguration,
        plan: ProjectExportPlan,
        planJSON: Any,
        destinationDirURL: URL,
        explicitOutputFileURL: URL?,
        overwrite: Bool
    ) async throws -> [String: Any] {
        if let blocked = plan.blockedReason {
            throw CLIError.failed("E_EXPORT", blocked)
        }
        let (state, _) = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened)
        let scopedPaths = resolveMediaEditScopedPaths(config: config, state: state)
        guard !scopedPaths.isEmpty else {
            throw CLIError.failed("E_EXPORT", "Select at least one photo or clip to export.")
        }

        let settings = config.mediaEdit
        let aspectMode = (settings.aspect.lowercased() == "original" || settings.aspect.lowercased() == "keep") ? "keep" : "set"
        let includeLocation = !settings.stripGPS && settings.includeMetadata

        struct ExportTaskSpec {
            let sourcePath: String
            let presetID: String
            let aspect: String
            let includeLocation: Bool
            let presetSettings: [String: String]
        }

        var specs: [ExportTaskSpec] = []
        let baseStillSettings: [String: String] = {
            var dict: [String: String] = [
                "includeMetadata": settings.includeMetadata ? "true" : "false",
                "stripGPS": settings.stripGPS ? "true" : "false",
            ]
            if let dpi = settings.dpi {
                dict["dpi"] = String(dpi)
            }
            return dict
        }()
        let baseVideoSettings: [String: String] = [
            "stripGPS": settings.stripGPS ? "true" : "false",
        ]

        switch settings.mode {
        case .presets:
            for filePath in scopedPaths {
                let isVideo = GradeEngine.isVideo(URL(fileURLWithPath: filePath))
                let chosenPresetID: String
                if scopedPaths.count == 1 {
                    let active = settings.activePresetID
                    if let def = ExportPresetCatalog.definition(for: active),
                       def.supportedKinds.contains(isVideo ? .video : .photo) {
                        chosenPresetID = active
                    } else {
                        chosenPresetID = isVideo ? settings.videoPresetID : settings.photoPresetID
                    }
                } else {
                    chosenPresetID = isVideo ? settings.videoPresetID : settings.photoPresetID
                }
                specs.append(ExportTaskSpec(
                    sourcePath: filePath,
                    presetID: chosenPresetID,
                    aspect: aspectMode,
                    includeLocation: includeLocation,
                    presetSettings: isVideo ? baseVideoSettings : baseStillSettings
                ))
            }

        case .carousel:
            let frame = parseCarouselFrame(settings.carouselFrame)
            let orderedPaths = settings.carouselUseGridOrder ? orderedForProfileGrid(scopedPaths, state: state) : scopedPaths
            for filePath in orderedPaths {
                let isVideo = GradeEngine.isVideo(URL(fileURLWithPath: filePath))
                specs.append(ExportTaskSpec(
                    sourcePath: filePath,
                    presetID: frame.presetID,
                    aspect: "set",
                    includeLocation: includeLocation,
                    presetSettings: isVideo ? baseVideoSettings : baseStillSettings
                ))
            }

        case .exportSet:
            guard let setID = settings.selectedExportSetID,
                  let exportSet = ExportSetStore.shared.set(id: setID),
                  !exportSet.members.isEmpty else {
                throw CLIError.failed("E_EXPORT", "Choose an export set with at least one output.")
            }
            for filePath in scopedPaths {
                let sourceURL = URL(fileURLWithPath: filePath)
                for member in exportSet.members {
                    let memberLocation = member.resolvedLocation(defaultLocation: includeLocation)
                    specs.append(ExportTaskSpec(
                        sourcePath: filePath,
                        presetID: member.preset,
                        aspect: member.aspect,
                        includeLocation: memberLocation,
                        presetSettings: member.resolvedSettings(for: sourceURL)
                    ))
                }
            }
        }

        if let explicitOutputFileURL {
            guard specs.count == 1 else {
                throw CLIError.usage("Positional OUTPUT file path requires a single export output; use --destination DIR for multiple outputs.")
            }
            try FileManager.default.createDirectory(
                at: explicitOutputFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } else {
            try FileManager.default.createDirectory(at: destinationDirURL, withIntermediateDirectories: true)
        }

        var names = ExportNames()
        var outputs: [[String: Any]] = []
        let libraryURLs = state.styleURLs

        let requestedAt = Date().timeIntervalSinceReferenceDate
        for (index, spec) in specs.enumerated() {
            let sourceURL = URL(fileURLWithPath: spec.sourcePath)
            guard FileManager.default.isReadableFile(atPath: sourceURL.mediaFile.path) else {
                throw CLIError.failed("E_MEDIA", "Media file is missing or unreadable: \(sourceURL.mediaFile.path).")
            }
            let formats = try ProductionExport.outputExtensions(
                source: sourceURL,
                preset: spec.presetID,
                settings: spec.presetSettings
            )
            guard !formats.isEmpty else {
                throw CLIError.failed("E_EXPORT", "Preset '\(spec.presetID)' does not support \(sourceURL.itemName).")
            }
            if explicitOutputFileURL != nil, formats.count > 1 {
                throw CLIError.usage("Preset '\(spec.presetID)' writes multiple files; use --destination DIR instead of a single OUTPUT file.")
            }

            let decision = state.decision(spec.sourcePath)
            var grade = try decision.grade(library: libraryURLs)
            grade.textTokenContext = await TextCommands.tokenContext(
                for: spec.sourcePath,
                in: state,
                overlays: grade.textOverlays
            )

            var specOutputs: [URL] = []
            for ext in formats {
                let targetURL: URL
                if let explicitOutputFileURL {
                    let requestedExt = explicitOutputFileURL.pathExtension.lowercased()
                    guard requestedExt == ext || (ext == "jpg" && requestedExt == "jpeg") else {
                        throw CLIError.usage(
                            "Output extension .\(requestedExt) does not match preset '\(spec.presetID)' (expected .\(ext))."
                        )
                    }
                    targetURL = explicitOutputFileURL
                } else {
                    let baseStem = sourceURL.itemStem
                        + "__" + ProductionExport.presetFilenameSlug(spec.presetID)
                    let rawDest: URL
                    if settings.mode == .carousel {
                        let prefix = ExportNames.numberedPrefix(index: index + 1, total: specs.count)
                        rawDest = destinationDirURL.appending(path: "\(prefix)\(baseStem).\(ext)")
                    } else {
                        rawDest = destinationDirURL.appending(path: "\(baseStem).\(ext)")
                    }
                    targetURL = names.allocate(rawDest, overwritingExisting: overwrite)
                }

                let published = try await runProductionExportWithOverwrite(
                    source: sourceURL,
                    grade: grade,
                    destination: targetURL,
                    preset: spec.presetID,
                    aspect: spec.aspect,
                    includeLocation: spec.includeLocation,
                    settings: spec.presetSettings,
                    overwrite: overwrite
                )
                // Sets and carousels pick their own presets, so only a plain export says what the person used last.
                if settings.mode == .presets {
                    LastExportPresets.record(spec.presetID, kind: GradeEngine.isVideo(sourceURL) ? .video : .photo,
                                             requestedAt: requestedAt)
                }
                specOutputs.append(targetURL)
                outputs.append([
                    "source": spec.sourcePath,
                    "output": targetURL.path,
                    "preset": spec.presetID,
                    "warnings": published.warnings,
                ])
            }
            if !specOutputs.isEmpty {
                await SharedCommands.recordProjectExport(
                    source: sourceURL,
                    outputs: specOutputs,
                    decision: decision,
                    presetID: spec.presetID,
                    projectID: opened.manifest.id,
                    projectPath: opened.packageURL.path, projectMedia: opened.manifest.mediaItems
                )
            }
        }

        var response: [String: Any] = [
            "kind": ProjectKind.mediaEdit.rawValue,
            "cliKind": ProjectKind.mediaEdit.cliName,
            "plan": planJSON,
            "destination": explicitOutputFileURL?.deletingLastPathComponent().path ?? destinationDirURL.path,
            "outputs": outputs,
            "outputCount": outputs.count,
        ]
        if outputs.count == 1, let firstPath = outputs[0]["output"] as? String {
            response["output"] = firstPath
        }
        return response
    }

    private static func executeReelExport(
        opened: OpenedProjectPackage,
        plan: ProjectExportPlan,
        planJSON: Any,
        destinationDirURL: URL,
        explicitOutputFileURL: URL?,
        overwrite: Bool
    ) async throws -> [String: Any] {
        if let blocked = plan.blockedReason {
            throw CLIError.failed("E_EXPORT", blocked)
        }
        let (state, _) = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened)
        let commit = effectiveUnifyCommit(for: opened)
        guard !commit.files.isEmpty else {
            throw CLIError.failed("E_EXPORT", "Add at least one photo or clip before exporting the reel.")
        }

        let filePaths = commit.files.map(\.path)
        for path in filePaths {
            try UnifyCommands.checkSource(path)
        }
        await CameraTagIngest.prepare(filePaths, state: state)
        let libraryURLs = state.styleURLs
        let sources: [UnifySource] = try commit.files.map { fileURL in
            let grade = try state.decision(fileURL.path).grade(library: libraryURLs)
            return UnifySource(url: fileURL, grade: grade, moments: state.moments(for: fileURL.path))
        }

        let outputURL: URL
        if let explicitOutputFileURL {
            guard explicitOutputFileURL.pathExtension.lowercased() == "mp4" else {
                throw CLIError.usage("Reel exports are written as .mp4 files.")
            }
            try FileManager.default.createDirectory(
                at: explicitOutputFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            outputURL = explicitOutputFileURL
        } else {
            try FileManager.default.createDirectory(at: destinationDirURL, withIntermediateDirectories: true)
            let filename = plan.exampleFilename ?? "\(sanitisedStem(opened.manifest.name)).mp4"
            outputURL = destinationDirURL.appending(path: filename)
        }

        let unifyProject: UnifyProject
        do {
            unifyProject = try await Unify.prepare(sources, options: commit.options, cameraClocks: state.resolvedCameraClocks)
        } catch {
            throw CLIError.failed("E_UNIFY", error.localizedDescription)
        }

        let renderResult: UnifyResult = try await writeFileAtomically(
            to: outputURL,
            fileExtension: "mp4",
            overwrite: overwrite
        ) { targetURL in
            do {
                return try await Unify.render(sources: sources, plan: unifyProject.plan, options: commit.options, to: targetURL)
            } catch let failure as UnifyPublicationFailure where failure.errnoCode == EEXIST {
                throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
            } catch {
                throw CLIError.failed("E_UNIFY", error.localizedDescription)
            }
        }

        let inputs = sources.map { source in
            SharedReelInput(source, edit: ProjectWorkspaceBridge.libraryEdit(
                from: state.decision(source.url.path), preserving: nil
            ))
        }
        await SharedCommands.recordReel(inputs, options: commit.options, output: outputURL,
                                        projectID: opened.manifest.id, projectPath: opened.packageURL.path,
                                        projectMedia: opened.manifest.mediaItems)
        return [
            "kind": ProjectKind.reel.rawValue,
            "cliKind": ProjectKind.reel.cliName,
            "plan": planJSON,
            "output": outputURL.path,
            "destination": outputURL.deletingLastPathComponent().path,
            "width": renderResult.width,
            "height": renderResult.height,
            "duration": renderResult.duration,
            "frameCount": renderResult.frameCount,
            "hasAudio": renderResult.hasAudio,
            "fileSize": renderResult.fileSize,
        ]
    }

    private static func executeCompositeExport(
        opened: OpenedProjectPackage,
        plan: ProjectExportPlan,
        planJSON: Any,
        destinationDirURL: URL,
        explicitOutputFileURL: URL?,
        overwrite: Bool
    ) async throws -> [String: Any] {
        guard var composite = opened.compositeProject else {
            throw CLIError.failed("E_COMPOSITE", "Project has no Composite document.")
        }
        let baseDirectory = effectiveCompositeBaseDirectory(for: composite, packageURL: opened.packageURL)
        if let blocker = CompositeRegions.exportPrivacyBlocker(for: composite, baseDirectory: baseDirectory) {
            throw CLIError.failed("E_PRIVACY_CHECK", blocker.message)
        }
        if let blocked = plan.blockedReason {
            throw CLIError.failed("E_EXPORT", blocked)
        }

        let (state, _) = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened)

        let probes: [String: CompositeSourceProbe]
        do {
            probes = try await CompositeRender.probeSourceMetadata(for: composite, baseDirectory: baseDirectory)
        } catch {
            throw CLIError.failed("E_MEDIA", "Could not inspect Composite source media: \(error.localizedDescription)")
        }

        var sourceDurations: [String: CMTime] = [:]
        for idx in composite.sources.indices {
            let id = composite.sources[idx].id
            guard let probe = probes[id] else { continue }
            composite.sources[idx].isStillImage = probe.isStillImage
            composite.sources[idx].hasAudio = probe.hasAudio || composite.sources[idx].role == .voice || composite.sources[idx].role == .music
            if let duration = probe.duration, duration.isNumeric, duration > .zero {
                sourceDurations[id] = duration
                if composite.sources[idx].durationSeconds == nil {
                    composite.sources[idx].durationSeconds = duration.seconds
                }
            }
        }

        var sourceEdits: [String: CompositeSourceEditOverrides] = [:]
        let styleURLs = state.styleURLs
        for source in composite.sources {
            let resolvedURL = source.resolvedURL(relativeTo: baseDirectory)
            let path = LibraryPathKey.normalizedFilePath(resolvedURL.path)
            guard state.decisions[path] != nil || state.files.contains(path) else { continue }
            let grade = try state.decision(path).grade(library: styleURLs)
            let duration = sourceDurations[source.id] ?? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
            let overrides = CompositeSourceEditOverrides.from(grade: grade, sourceDuration: duration)
            if !overrides.isEmpty {
                sourceEdits[source.id] = overrides
            }
        }

        let compositePlan: CompositePlan
        do {
            compositePlan = try CompositePlanner.plan(composite, sourceDurations: sourceDurations, sourceEdits: sourceEdits)
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
        guard compositePlan.duration > .zero else {
            throw CLIError.failed("E_COMPOSITE", "Composite project has zero duration; add media or a timed scene before exporting.")
        }
        if let blocker = CompositeRegions.exportPrivacyBlocker(for: compositePlan, baseDirectory: baseDirectory) {
            throw CLIError.failed("E_PRIVACY_CHECK", blocker.message)
        }

        let containerExt = composite.output.container.rawValue
        let outputURL: URL
        if let explicitOutputFileURL {
            let ext = explicitOutputFileURL.pathExtension.lowercased()
            guard ext == containerExt else {
                throw CLIError.usage("Output extension .\(ext) does not match Composite container .\(containerExt).")
            }
            try FileManager.default.createDirectory(
                at: explicitOutputFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            outputURL = explicitOutputFileURL
        } else {
            try FileManager.default.createDirectory(at: destinationDirURL, withIntermediateDirectories: true)
            let filename = plan.exampleFilename ?? "\(sanitisedStem(opened.manifest.name)).\(containerExt)"
            outputURL = destinationDirURL.appending(path: filename)
        }

        let tokenContext = makeCompositeTokenContext(for: composite, baseDirectory: baseDirectory)
        let includeChapters = opened.exportConfiguration.composite.includeChapterMarkers
        let exportResult: CompositionExportResult = try await writeFileAtomically(
            to: outputURL,
            fileExtension: containerExt,
            overwrite: overwrite
        ) { targetURL in
            do {
                return try await CompositeRender.export(
                    plan: compositePlan,
                    to: targetURL,
                    baseDirectory: baseDirectory,
                    sourceEdits: sourceEdits,
                    tokenContext: tokenContext,
                    includeChapters: includeChapters
                )
            } catch let refused as CompositeExportPrivacyRefusedError {
                throw CLIError.failed("E_PRIVACY_CHECK", refused.blocker.message)
            } catch let failure as UnifyPublicationFailure where failure.errnoCode == EEXIST {
                throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }
        }

        return [
            "kind": ProjectKind.composite.rawValue,
            "cliKind": ProjectKind.composite.cliName,
            "plan": planJSON,
            "output": outputURL.path,
            "destination": outputURL.deletingLastPathComponent().path,
            "width": Int(exportResult.canvasSize.width),
            "height": Int(exportResult.canvasSize.height),
            "durationSeconds": exportResult.duration.seconds,
            "videoFramesWritten": exportResult.videoFramesWritten,
            "audioFramesWritten": exportResult.audioFramesWritten,
            "fileSizeBytes": exportResult.fileSizeBytes,
        ]
    }

    // MARK: - project import

    private static func importProject(_ command: Invocation) async throws -> [String: Any] {
        let destURL = ProjectWorkspaceBridge.packageURL(for: command.arguments[0])
        let force = command["force"] != nil
        do {
            var opened: OpenedProjectPackage
            switch (command["composite-json"], command["unify-folder"]) {
            case (let file?, nil):
                opened = try await ProjectImporter.importCompositeFile(
                    from: URL(fileURLWithPath: WorkspaceState.path(file)), to: destURL, overwrite: force)
            case (nil, let folder?):
                let reelURL = URL(fileURLWithPath: WorkspaceState.path(folder), isDirectory: true)
                try requireDirectory(reelURL, label: "unify-folder")
                opened = try await ProjectImporter.importReelFolder(
                    from: reelURL, to: destURL, name: command["name"], overwrite: force)
            default:
                throw CLIError.usage("Choose exactly one of --composite-json or --unify-folder.")
            }
            do {
                if var composite = opened.compositeProject,
                   let name = command["name"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    opened.manifest.name = name
                    try ProjectPackageStore.saveManifest(opened.manifest, in: opened.packageURL)
                    composite.name = name
                    try ProjectPackageStore.saveCompositeProject(composite, in: opened.packageURL)
                }
            } catch {
                await opened.libraryStore.checkpointAndClose()
                throw error
            }
            await opened.libraryStore.checkpointAndClose()
            var response: [String: Any] = [
                "path": opened.packageURL.path,
                "id": opened.manifest.id.uuidString,
                "name": opened.manifest.name,
                "kind": opened.manifest.kind.rawValue,
                "cliKind": opened.manifest.kind.cliName,
                "sourceKind": opened.compositeProject == nil ? "unify-folder" : "composite-json",
                "mediaCount": opened.manifest.mediaItems.count,
            ]
            if let composite = opened.compositeProject { response["sourceCount"] = composite.sources.count }
            return response
        } catch {
            throw ProjectWorkspaceBridge.mapProjectError(error)
        }
    }

    // MARK: - project validate

    private static func validateProject(_ command: Invocation) async throws -> [String: Any] {
        let packageURL = ProjectWorkspaceBridge.packageURL(for: command.arguments[0])
        let lockedExclusively = ProjectPackageStore.isLockedExclusively(at: packageURL)
        let report = await ProjectPackageStore.validate(at: packageURL)
        return [
            "packagePath": report.packagePath,
            "isValid": report.isValid,
            "schemaVersion": report.schemaVersion ?? NSNull(),
            "kind": report.kind?.rawValue ?? NSNull(),
            "cliKind": report.kind?.cliName ?? NSNull(),
            "name": report.name ?? NSNull(),
            "mediaCount": report.mediaCount,
            "resolvedCount": report.resolvedCount,
            "missingCount": report.missingCount,
            "issues": report.issues,
            "diskUsageBytes": report.diskUsageBytes,
            "lockedExclusively": lockedExclusively,
        ]
    }

    // MARK: - Export Plan Computation

    static func computeExportPlan(
        for opened: OpenedProjectPackage,
        configOverride: ProjectExportConfiguration?
    ) async throws -> ProjectExportPlan {
        let config = configOverride ?? opened.exportConfiguration
        switch opened.manifest.kind {
        case .mediaEdit:
            let (state, _) = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened)
            let scopedPaths = resolveMediaEditScopedPaths(config: config, state: state)
            let scopedFiles = scopedPaths.map { path in
                let url = URL(fileURLWithPath: path)
                return ProjectExportScopedFile(name: url.itemName, isVideo: GradeEngine.isVideo(url))
            }
            let currentName = state.current.map { URL(fileURLWithPath: $0).itemName }
            let selectedSet = config.mediaEdit.selectedExportSetID.flatMap { ExportSetStore.shared.set(id: $0) }
            return ProjectExportPlan.resolveMediaEdit(
                projectName: opened.manifest.name,
                packageURL: opened.packageURL,
                isScratch: false,
                config: config,
                scopedFiles: scopedFiles,
                currentFileName: currentName,
                exportSetName: selectedSet?.name,
                exportSetOutputCount: (selectedSet?.members.count ?? 0) * scopedFiles.count,
                photoPresetTitle: ExportSet.presetTitle(for: config.mediaEdit.photoPresetID),
                videoPresetTitle: ExportSet.presetTitle(for: config.mediaEdit.videoPresetID),
                activePresetTitle: ExportSet.presetTitle(for: config.mediaEdit.activePresetID),
                exportSetIncludesLocation: selectedSet.map { set in
                    let projectDefault = !config.mediaEdit.stripGPS && config.mediaEdit.includeMetadata
                    return set.members.contains { $0.resolvedLocation(defaultLocation: projectDefault) }
                },
                carouselOrderTitle: config.mediaEdit.carouselUseGridOrder
                    && state.profileGridOrder?[state.profileGridOrderKey]?.isEmpty == false
                    ? "Profile Grid order" : "Library order"
            )

        case .reel:
            let commit = effectiveUnifyCommit(for: opened)
            let canvasSize = commit.options.canvas.size
            let resolutionLabel = "\(Int(canvasSize.width))×\(Int(canvasSize.height))"
            let fpsLabel = "\(commit.options.fps) fps"
            let codecLabel = commit.options.codec == .hevc ? "HEVC" : "H.264"
            let dynamicRangeLabel = "SDR"

            let fileCount = commit.files.count
            if fileCount == 0 {
                return ProjectExportPlan.resolveReel(
                    projectName: opened.manifest.name,
                    packageURL: opened.packageURL,
                    isScratch: false,
                    config: config,
                    shotCount: 0,
                    durationSeconds: 0,
                    resolutionLabel: resolutionLabel,
                    fpsLabel: fpsLabel,
                    codecLabel: codecLabel,
                    dynamicRangeLabel: dynamicRangeLabel,
                    hasFailedItems: false
                )
            }

            let missingAny = commit.files.contains { !FileManager.default.isReadableFile(atPath: $0.path) }
            var shotCount = fileCount
            var durationSeconds = Double(fileCount) * (commit.options.photoSeconds ?? commit.options.style.recipe.photoSeconds)
            var hasFailedItems = missingAny

            if !missingAny {
                let sources = await gradedSources(commit.files, in: opened)
                let clocks = CameraClocks((try? await opened.libraryStore.loadGlobalState())?.cameraClocks)
                if let prepared = try? await Unify.prepareCollectingIssues(sources, options: commit.options, cameraClocks: clocks) {
                    shotCount = prepared.plan.segments.count
                    durationSeconds = prepared.plan.duration
                    hasFailedItems = !prepared.plan.itemIssues.isEmpty
                }
            }

            return ProjectExportPlan.resolveReel(
                projectName: opened.manifest.name,
                packageURL: opened.packageURL,
                isScratch: false,
                config: config,
                shotCount: shotCount,
                durationSeconds: durationSeconds,
                resolutionLabel: resolutionLabel,
                fpsLabel: fpsLabel,
                codecLabel: codecLabel,
                dynamicRangeLabel: dynamicRangeLabel,
                hasFailedItems: hasFailedItems
            )

        case .composite:
            let composite = opened.compositeProject ?? CompositeProject(name: opened.manifest.name)
            let baseDirectory = effectiveCompositeBaseDirectory(for: composite, packageURL: opened.packageURL)
            let missingCount = composite.sources.count { source in
                !FileManager.default.fileExists(atPath: source.resolvedURL(relativeTo: baseDirectory).path)
            }
            var estimatedDuration = 0.0
            for scene in composite.scenes {
                if let dur = scene.durationSeconds {
                    estimatedDuration = max(estimatedDuration, scene.startSeconds + dur)
                }
            }
            for source in composite.sources {
                if let dur = source.durationSeconds {
                    estimatedDuration = max(estimatedDuration, max(0, source.offsetSeconds) + dur)
                }
            }
            let fps = composite.output.frameRate
            let fpsLabel = fps.denominator == 1
                ? "\(fps.numerator) fps"
                : String(format: "%.2f fps", fps.value)
            let codecLabel: String = switch composite.output.codec {
            case .h264: "H.264"
            case .hevc: "HEVC"
            case .hevc10: "HEVC 10-bit"
            case .proRes: "ProRes 422"
            case .proResHQ: "ProRes 422 HQ"
            }
            let dynamicRangeLabel = composite.output.dynamicRange == .hlg ? "HLG" : "SDR"
            let probedDurationMap: [String: Double]
            if composite.hideIgnoredRegions && !composite.sources.isEmpty {
                let (probes, _) = await CompositeRender.probeSourceMetadataResilient(
                    for: composite,
                    baseDirectory: baseDirectory
                )
                var cmMap: [String: CMTime] = [:]
                for (id, probe) in probes {
                    if let dur = probe.duration, dur.isNumeric, dur > .zero {
                        cmMap[id] = dur
                    }
                }
                probedDurationMap = CompositeRegions.durationSecondsMap(
                    from: cmMap,
                    project: composite,
                    baseDirectory: baseDirectory
                )
            } else {
                probedDurationMap = [:]
            }
            let privacyBlockedReason = CompositeRegions.exportPrivacyBlocker(
                for: composite,
                sourceDurations: probedDurationMap,
                baseDirectory: baseDirectory
            )?.message
            return ProjectExportPlan.resolveComposite(
                projectName: opened.manifest.name,
                packageURL: opened.packageURL,
                isScratch: false,
                config: config,
                sceneCount: composite.scenes.count,
                sourceCount: composite.sources.count,
                durationSeconds: estimatedDuration,
                resolutionLabel: "\(composite.output.width)×\(composite.output.height)",
                fpsLabel: fpsLabel,
                codecLabel: codecLabel,
                containerExtension: composite.output.container.rawValue,
                dynamicRangeLabel: dynamicRangeLabel,
                missingSourceCount: missingCount,
                privacyBlockedReason: privacyBlockedReason
            )

        case .stream:
            let takesCount = opened.recordState?.takes.count ?? 0
            return ProjectExportPlan.resolveStream(
                projectName: opened.manifest.name,
                recordedTakeCount: takesCount
            )
        }
    }

    // MARK: - Helpers

    private static func resolveMediaEditScopedPaths(
        config: ProjectExportConfiguration,
        state: WorkspaceState
    ) -> [String] {
        switch config.mediaEdit.scope {
        case .current:
            if let current = state.current, state.files.contains(current) {
                return [current]
            }
            return Array(state.pictures.prefix(1))
        case .selected:
            if !state.selected.isEmpty { return state.selected }
            if let current = state.current { return [current] }
            return Array(state.pictures.prefix(1))
        case .shown:
            return state.filtered()
        case .picked:
            return state.pictures.filter { state.mark(for: $0) == .pick }
        }
    }

    private static func orderedForProfileGrid(_ paths: [String], state: WorkspaceState) -> [String] {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        return ProfileGridLayout.ordered(urls, customOrder: state.profileGridOrder?[state.profileGridOrderKey]).map(\.path)
    }

    private static func parseCarouselFrame(_ raw: String) -> CarouselFrame {
        if let direct = CarouselFrame(presetOrFrame: raw) { return direct }
        let lower = raw.lowercased()
        if lower.contains("3:4") || lower.contains("portrait") { return .portrait3x4 }
        if lower.contains("1:1") || lower.contains("square") { return .square1x1 }
        return .feed4x5
    }

    /// A new Reel of `sources`, whose shape follows them as it does in the app. An empty one waits for its first media.
    static func newReelState(_ sources: [UnifySource]) async -> ProjectUnifyState {
        ProjectUnifyState(commit: UnifyCommit(files: sources.map(\.url), options: await UnifyOptions.newReel(of: sources)),
                          canvasFollowsMedia: sources.isEmpty)
    }

    /// `files` with the project's edits, since a crop can turn a wide picture upright.
    private static func gradedSources(_ files: [URL], in opened: OpenedProjectPackage) async -> [UnifySource] {
        guard let (state, _) = try? await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened) else {
            return files.map { UnifySource(url: $0) }
        }
        let styles = state.styleURLs
        return files.map {
            UnifySource(
                url: $0,
                grade: (try? state.decision($0.path).grade(library: styles)) ?? Grade(),
                moments: state.moments(for: $0.path)
            )
        }
    }

    private static func effectiveUnifyCommit(for opened: OpenedProjectPackage) -> UnifyCommit {
        if let unify = opened.unifyState, !unify.commit.files.isEmpty {
            return unify.commit
        }
        let resolvedURLs = opened.resolvedMedia.compactMap(\.resolvedURL)
        return UnifyCommit(files: resolvedURLs, options: opened.unifyState?.commit.options ?? UnifyOptions())
    }

    private static func effectiveCompositeBaseDirectory(
        for project: CompositeProject,
        packageURL: URL
    ) -> URL {
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return packageURL.standardizedFileURL
    }

    private static func makeCompositeTokenContext(for project: CompositeProject, baseDirectory: URL? = nil) -> TextTokenContext {
        project.tokenContext(baseDirectory: baseDirectory)
    }

    private static func runProductionExportWithOverwrite(
        source: URL,
        grade: Grade,
        destination: URL,
        preset: String,
        aspect: String,
        includeLocation: Bool,
        settings: [String: String],
        overwrite: Bool
    ) async throws -> ProductionExport.Published {
        let ext = destination.pathExtension.lowercased()
        return try await writeFileAtomically(to: destination, fileExtension: ext, overwrite: overwrite) { targetURL in
            try await ProductionExport.runVerified(
                source: source,
                grade: grade,
                destination: targetURL,
                preset: preset,
                aspect: aspect,
                includeLocation: includeLocation,
                settings: settings
            )
        }
    }

    private static func writeFileAtomically<T>(
        to destination: URL,
        fileExtension: String,
        overwrite: Bool,
        _ render: (URL) async throws -> T
    ) async throws -> T {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDir), isDir.boolValue {
            throw CLIError.failed("E_IO", "Cannot overwrite directory at '\(destination.path)'.")
        }
        if !overwrite {
            try Render.requireNewFile(destination)
            return try await render(destination)
        }
        let parentDir = destination.deletingLastPathComponent()
        let stem = destination.deletingPathExtension().lastPathComponent
        let staged = parentDir.appending(path: ".\(stem).tmp-\(UUID().uuidString).\(fileExtension)")
        do {
            let value = try await render(staged)
            if Darwin.rename(staged.path, destination.path) != 0 {
                let code = errno
                throw CLIError.failed("E_IO", "Could not publish output to '\(destination.path)': \(String(cString: strerror(code))).")
            }
            return value
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    static func parseKind(_ raw: String) throws -> ProjectKind {
        guard let kind = ProjectKind(cliName: raw) else {
            throw CLIError.usage("Kind must be one of edit, reel, composite, stream.")
        }
        return kind
    }

    private static func parseTab(_ raw: String) throws -> ProjectTab {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = ProjectTab(rawValue: trimmed) {
            return exact
        }
        let lower = trimmed.lowercased()
        switch lower {
        case "looks": return .styles
        case "ai": return .generation
        case "automation": return .workflows
        case "video-effects": return .videoEffects
        case "record-capture", "capture": return .recordCapture
        case "record-stream", "stream": return .recordStream
        default:
            if let match = ProjectTab.allCases.first(where: { $0.rawValue.lowercased() == lower }) {
                return match
            }
            let valid = ProjectTab.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage("Unknown tab '\(raw)'. Valid tabs: \(valid).")
        }
    }

    private static func resolveProjectName(
        _ explicit: String?,
        fallbackPackageURL: URL,
        kind: ProjectKind
    ) throws -> String {
        if let explicit {
            let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIError.usage("--name must not be empty.")
            }
            return trimmed
        }
        let stem = fallbackPackageURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? kind.untitledName : stem
    }

    static func requireDirectory(_ url: URL, label: String) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.failed("E_MEDIA", "The --\(label) directory does not exist: \(url.path).")
        }
    }

    private static func sanitisedStem(_ name: String) -> String {
        ProjectExportPlan.sanitisedStem(name)
    }

    private static func jsonISO8601<T: Encodable>(_ value: T) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: encoder.encode(value), options: .fragmentsAllowed)
    }
}
