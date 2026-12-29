import AppKit
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify
import LuttyComposite
import LuttyProject

/// Per-project lifecycle for this window (Plan 101.2): Project Hub state, creating and opening
/// `.luttyproj` packages (including scratch projects and imports), mounting a package into the
/// live workspace, saving and spawning projects, deterministic close/teardown, and debounced sidecar
/// persistence (`project.json`, `export.json`, `unify.json`, `composite.json`, `record.json`, `batch.json`).
@MainActor
extension Workspace {
    /// Runs one project transition at a time, with `isTransitioning` held for all of it. Another one waits for its
    /// turn; one started inside it is part of it: closing a changed scratch project can save it first, which mounts the
    /// saved package, all inside the outer create/open transition.
    func withProjectTransition(_ operation: @MainActor () async -> Void) async {
        await projectSession.transitions.run {
            let isOutermost = !projectSession.isTransitioning
            projectSession.isTransitioning = true
            defer { if isOutermost { projectSession.isTransitioning = false } }
            await operation()
        }
    }

    /// Refreshes Project Hub lists: drafts, recent projects, shared items and recoverable scratch projects.
    func refreshProjectHubState() async {
        projectSession.hubRefreshToken &+= 1
        let refreshToken = projectSession.hubRefreshToken
        let declinedBeforeScan = DeclinedProjects.ids
        async let recents = RecentProjectsStore.shared.resolvedEntries()
        async let shared = SharedHistoryStore.shared.resolvedEntries()
        async let sharedCopies = SharedHistoryStore.shared.totalCopiesBytes()
        async let scratch = ScratchProjectManager.discoverRecoverableScratchProjects()
        async let drafts = Task.detached(priority: .userInitiated) { await ProjectDraftStore.list() }.value
        let (loadedRecents, scratchProjects, loadedDrafts, loadedShared, copiesBytes) =
            await (recents, scratch, drafts, shared, sharedCopies)
        guard projectSession.hubRefreshToken == refreshToken else { return }
        projectSession.recentProjects = loadedRecents
        projectSession.sharedItems = loadedShared
        projectSession.sharedCopiesBytes = copiesBytes
        projectSession.recoverableScratchProjects = scratchProjects
        luttyWithAnimation(.easeInOut(duration: 0.16)) {
            projectSession.drafts = loadedDrafts
        }
        // The scan runs off the main thread, so a project declined meanwhile may be missing from it. Keep that one.
        DeclinedProjects.keep(only: scratchProjects.map(\.id) + DeclinedProjects.ids.subtracting(declinedBeforeScan))
    }

    // MARK: - Startup routing

    /// Launch routing (Plan 101.2, Decision D-5), called once from `loadStartup()` after global library
    /// assets load: `--project` opens that package, `--capture-hub` stays on the Project Hub, any
    /// capture/CLI/tutorial flag starts a scratch project so existing capture scripts keep working, and any
    /// other launch reopens the last project (`interface.reopenLastProject`, on by default) unless ⌥ is held
    /// or files were opened from Finder. When it can't, the Project Hub says why.
    func routeStartupProject(loadBundledExampleMedia: Bool) async {
        await refreshProjectHubState()
        if !isCaptureSession {
            Task.detached(priority: .background) {
                guard await SharedHistoryStore.shared.hasPendingCopies() else { return }
                await SharedOriginalCopyDrainer.shared.kick(store: .shared) {
                    Task { @MainActor in
                        NotificationCenter.default.post(name: .luttySharedHistoryDidChange, object: nil)
                    }
                }
            }
        }
        let arguments = CommandLine.arguments
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        if let projectPath = value("--project") {
            await openProject(at: URL(fileURLWithPath: projectPath).standardizedFileURL)
            return
        }
        if arguments.contains("--capture-hub") {
            return
        }
        let needsScratchProject = captureReceipt != nil
            || value("--capture-file") != nil
            || value("--capture-page") != nil
            || value("--capture-tutorial") != nil
            || value("--tutorial") != nil
            || arguments.contains("--examples")
            || arguments.contains("--samples")
            || value("--project-kind") != nil
        if needsScratchProject {
            let kind: ProjectKind
            if let kindName = value("--project-kind"), let parsed = ProjectKind(cliName: kindName) {
                kind = parsed
            } else if value("--capture-page") == "unify" {
                kind = .reel
            } else if value("--capture-section") == "composite" {
                kind = .composite
            } else if value("--capture-section") == "stream" {
                kind = .stream
            } else {
                kind = .mediaEdit
            }
            projectSession.selectedHubKind = kind
            await createProject(kind: kind, loadExamples: loadBundledExampleMedia)
            return
        }
        let attemptKey = Self.reopenAttemptKey
        let defaults = UserDefaults.standard
        let lastAttemptFailed = defaults.bool(forKey: attemptKey)
        defaults.removeObject(forKey: attemptKey)
        let destination = ProjectStartupPolicy.destination(
            reopensLastProject: LuttySettings.shared.reopenLastProject,
            skipsReopening: NSEvent.modifierFlags.contains(.option)
                || ExportAppDelegate.hasPendingOpenURLs
                || !Self.explicitLaunchURLs(from: arguments).isEmpty,
            lastAttemptFailed: lastAttemptFailed,
            recents: projectSession.recentProjects,
            unsaved: projectSession.recoverableScratchProjects,
            declined: DeclinedProjects.ids)
        switch destination {
        case .hub:
            break
        case .hubBecause(let reason):
            projectSession.showError(reason)
        case .project(let packageURL):
            defaults.set(true, forKey: attemptKey)
            await openProject(at: packageURL)
            defaults.removeObject(forKey: attemptKey)
        }
    }

    /// Set while the last project is being reopened at launch, so a crash then isn't repeated at every launch.
    /// Quitting on purpose clears it.
    static let reopenAttemptKey = "project.reopenAttemptInProgress"

    // MARK: - Create

    /// Creates a project of `kind` and mounts it, closing any current project first. Without a
    /// `destinationURL` the project starts as a scratch package; with one it is created in place.
    /// `folder` becomes the linked folder,
    /// `mediaURLs` are added explicitly, with the media in any further folders among them, and `loadExamples` brings
    /// in the samples. Returns the new project's ID, or nil when the person cancelled or it couldn't be made.
    @discardableResult
    func createProject(
        kind: ProjectKind,
        name: String? = nil,
        at destinationURL: URL? = nil,
        folder: URL? = nil,
        mediaURLs: [URL] = [],
        loadExamples: Bool = false,
        consolidateMedia: Bool = false
    ) async -> UUID? {
        var made: UUID?
        await withProjectTransition {
            guard await closeCurrentProject(confirmUnsaved: true) else { return }
            do {
                let opened: OpenedProjectPackage
                var isScratch = false
                if let destinationURL {
                    let standardizedDestination = standardizedProjectURL(destinationURL)
                    let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedName = (trimmedName?.isEmpty == false)
                        ? trimmedName!
                        : standardizedDestination.deletingPathExtension().lastPathComponent
                    let manifest = ProjectManifest(
                        name: resolvedName.isEmpty ? kind.untitledName : resolvedName,
                        kind: kind,
                        mediaStorageMode: consolidateMedia ? .managed : .referenced)
                    let overwrite = FileManager.default.fileExists(atPath: standardizedDestination.path)
                    opened = try await ProjectPackageStore.create(
                        at: standardizedDestination,
                        manifest: manifest,
                        exportConfiguration: ProjectExportConfiguration.newProject(kind),
                        overwrite: overwrite)
                } else {
                    opened = try await ScratchProjectManager.createScratch(kind: kind, name: name)
                    isScratch = true
                }
                let lock = try? ProjectPackageStore.acquireLock(for: opened.packageURL, exclusive: true)
                await mountOpenedProject(opened, isScratch: isScratch, lock: lock)
                made = opened.manifest.id
                startNewProjectExportPresets(opened.exportConfiguration, kind: kind)
                configureWorkspaceForKind(kind)
                if kind == .reel {
                    unify.beginNewReel()
                    // A project saved to a chosen place keeps its shape even if it is closed while still empty.
                    if !isScratch, !isCaptureSession { try persistProjectSidecarsNow() }
                } else if kind == .stream {
                    record.beginNewStream()
                    recordSetupWatch.opened(with: record.projectSetup)
                    // A saved stream project keeps its Screen starting layout even if closed right away.
                    if !isScratch, !isCaptureSession { try persistProjectSidecarsNow() }
                }
                await addNewProjectMedia(kind, folder: folder, others: mediaURLs)
                if loadExamples {
                    await loadProjectExamples(for: kind)
                }
                if consolidateMedia, !isScratch, !media.isEmpty {
                    await consolidateCurrentProjectMedia(of: projectSession.mountID)
                }
                if folder != nil || !mediaURLs.isEmpty || loadExamples {
                    scheduleProjectSidecarSave()
                }
                if !isScratch, let current = projectSession.activeProject {
                    _ = try? await RecentProjectsStore.shared.recordOpen(
                        manifest: current.manifest,
                        packageURL: current.packageURL)
                    await refreshProjectHubState()
                }
                if kind == .mediaEdit { tutorials.perform(.newProject) }
            } catch {
                presentProjectError(error, doing: "create the project")
            }
        }
        return made
    }

    /// Links `folder` and adds everything else that was chosen, then puts it all in a new Reel or Talk, so nobody has
    /// to add their files twice.
    private func addNewProjectMedia(_ kind: ProjectKind, folder: URL?, others: [URL]) async {
        guard let folder else {
            if !others.isEmpty { await finishNewProjectMedia(kind, folder: nil, others: others) }
            return
        }
        // A folder scan that another one replaces never reports back, so creating the project doesn't wait for it.
        let mountID = projectSession.mountID
        await openProjectFolder(folder) { [weak self] in
            guard let self, self.projectSession.mountID == mountID else { return }
            projectSession.startingMedia = mountID
            Task { @MainActor in await self.finishNewProjectMedia(kind, folder: folder, others: others) }
        }
    }

    private func finishNewProjectMedia(_ kind: ProjectKind, folder: URL?, others: [URL]) async {
        let mountID = projectSession.mountID
        projectSession.startingMedia = mountID
        defer { if projectSession.startingMedia == mountID { projectSession.startingMedia = nil } }
        let recursive = includeSubfolders
        var fromFolders = folder == nil ? [] : media.filter { !examples.contains($0) }
        let picked = others.map(\.standardizedFileURL).filter { !NewProjectMedia.isFolder($0) }
        let chosen = await Task.detached(priority: .userInitiated) {
            NewProjectMedia.files(in: others, recursive: recursive)
        }.value
        guard projectSession.mountID == mountID else { return }
        if !chosen.isEmpty {
            await addAndWait(chosen, preservingOrder: true)
            guard projectSession.mountID == mountID else { return }
        }
        let known = Set(media)
        let pickedFiles = Set(picked)
        fromFolders += chosen.filter { !pickedFiles.contains($0) }
        let start = NewProjectMedia.starting(kind, fromFolders: fromFolders.filter(known.contains),
                                             picked: picked.filter(known.contains))
        if !start.files.isEmpty {
            switch kind {
            case .reel: unify.add(start.files)
            case .composite: record.composite.addSourceFilesWithSmartRoles(start.files, fitStarterLayout: true)
            case .mediaEdit, .stream: break
            }
        }
        if let notice = start.notice(kind) { status = notice }
        projectSession.markUserMutation()
        scheduleProjectSidecarSave()
    }

    /// Bundled examples inside a fresh project. Reel projects also seed the storyboard so Compose
    /// lights up straight away.
    private func loadProjectExamples(for kind: ProjectKind) async {
        if loadedExamples {
            await loadExamples()
        } else {
            ensureBundledExampleSamplesLoaded()
            let missing = examples.filter { !media.contains($0) }
            if !missing.isEmpty {
                await addAndWait(missing)
            }
            if selection == nil, let first = examples.first(where: { media.contains($0) }) {
                select(first)
            }
        }
        if let current = projectSession.activeProject, !examples.isEmpty {
            var updated = current
            updated.manifest.includesExamples = true
            projectSession.activeProject = updated
        }
        if kind == .reel {
            let exampleMedia = media.filter { examples.contains($0) }
            let seed = Array((exampleMedia.filter(GradeEngine.isVideo) + exampleMedia.filter(GradeEngine.isStill)).prefix(8))
            if !seed.isEmpty {
                unify.add(seed)
            }
        }
    }

    /// Opens `folder` as the active project's linked folder.
    private func openProjectFolder(_ folder: URL, completion: (() -> Void)? = nil) async {
        let standardized = folder.standardizedFileURL
        openFolder(standardized, completion: completion)
        projectSession.markUserMutation()
        scheduleProjectSidecarSave()
    }

    /// `Open Folder as Project…` with a folder picker (defaults to the Hub's selected kind).
    func openFolderAsProject(kind: ProjectKind? = nil) {
        guard let folder = FileDialogService.chooseFolder(
            title: "Open Folder as Project",
            message: "Choose a folder of photos and videos to start a project.",
            prompt: "Open")
        else { return }
        let resolvedKind = kind ?? projectSession.selectedHubKind
        Task { @MainActor [weak self] in
            await self?.openFolderAsProject(folder, kind: resolvedKind)
        }
    }

    /// Starts a scratch project of `kind` backed by `folder`.
    func openFolderAsProject(_ folder: URL, kind: ProjectKind) async {
        let standardized = folder.standardizedFileURL
        let folderName = standardized.lastPathComponent
        await createProject(
            kind: kind,
            name: folderName.isEmpty ? nil : folderName,
            folder: standardized)
    }

    // MARK: - Open

    /// Opens a `.luttyproj` package, a `.composite.json` file, a folder of Reel settings
    /// (`files.json` + `options.json`), or a plain media folder (as a new scratch project), closing any
    /// current project first. The last three become new scratch projects and are never changed.
    func openProject(at url: URL) async {
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        let existsAsDirectory = FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        let isPackage = standardized.pathExtension.caseInsensitiveCompare(
            ProjectPackageLayout.fileExtension) == .orderedSame
        let isRecipeFolder = existsAsDirectory && !isPackage
            && FileManager.default.fileExists(atPath: standardized.appending(path: "files.json").path)
            && FileManager.default.fileExists(atPath: standardized.appending(path: "options.json").path)
        if existsAsDirectory && !isPackage && !isRecipeFolder {
            await openFolderAsProject(standardized, kind: projectSession.selectedHubKind)
            return
        }
        await withProjectTransition {
            if projectSession.activeProject?.packageURL == standardized { return }
            guard await closeCurrentProject(confirmUnsaved: true) else { return }
            do {
                if standardized.lastPathComponent.lowercased().hasSuffix(".composite.json")
                    || (!existsAsDirectory && standardized.pathExtension.lowercased() == "json") {
                    let opened = try await ProjectImporter.importCompositeFile(
                        from: standardized,
                        to: makeScratchPackageURL())
                    let lock = try? ProjectPackageStore.acquireLock(for: opened.packageURL, exclusive: true)
                    await mountOpenedProject(opened, isScratch: true, lock: lock, hasUserMutations: true)
                    status = "Imported ‘\(opened.manifest.name)’ as an unsaved Talk & Composite project. "
                        + "Choose Save Project… to keep it."
                    return
                }
                if isRecipeFolder {
                    let opened = try await ProjectImporter.importReelFolder(
                        from: standardized,
                        to: makeScratchPackageURL())
                    let lock = try? ProjectPackageStore.acquireLock(for: opened.packageURL, exclusive: true)
                    await mountOpenedProject(opened, isScratch: true, lock: lock, hasUserMutations: true)
                    status = "Imported ‘\(opened.manifest.name)’ as an unsaved Reel project. "
                        + "Choose Save Project… to keep it."
                    return
                }
                var readOnly = false
                var lock: ProjectPackageLockHandle?
                do {
                    lock = try ProjectPackageStore.acquireLock(for: standardized, exclusive: true)
                } catch ProjectError.projectLocked(_) {
                    guard presentLockedProjectAlert(packageURL: standardized) else { return }
                    readOnly = true
                    lock = try? ProjectPackageStore.acquireLock(for: standardized, exclusive: false)
                }
                let opened: OpenedProjectPackage
                do {
                    opened = try await ProjectPackageStore.open(at: standardized, readOnly: readOnly, isInUse: readOnly)
                } catch {
                    lock?.release()
                    throw error
                }
                let scratch = isScratchPackage(standardized)
                await mountOpenedProject(
                    opened, isScratch: scratch, lock: lock, hasUserMutations: scratch)
                if opened.remappedEditCount > 0 {
                    let editWord = opened.remappedEditCount == 1 ? "edit" : "edits"
                    status = "Relinked \(opened.remappedEditCount) saved \(editWord) to media in its new location."
                }
                let isDraft = ProjectDraftStore.isInDraftsDirectory(standardized)
                if !scratch && !readOnly && !isDraft, let current = projectSession.activeProject {
                    _ = try? await RecentProjectsStore.shared.recordOpen(
                        manifest: current.manifest,
                        packageURL: current.packageURL)
                    await refreshProjectHubState()
                }
                if !scratch { tutorials.perform(.openProject) }
            } catch {
                presentProjectError(error, doing: "open the project")
            }
        }
    }

    /// `Open Project…` panel: `.luttyproj` packages, Composite files, and folders of Reel settings.
    func openProjectPanel() {
        let projectType = UTType(filenameExtension: "luttyproj") ?? .package
        guard let urls = FileDialogService.chooseFiles(
            allowedContentTypes: [projectType, .json],
            allowsMultipleSelection: false,
            canChooseDirectories: true,
            title: "Open Project",
            message: "Choose a Lutty project, a Composite file, or a folder of Reel settings.",
            prompt: "Open"),
              let url = urls.first
        else { return }
        Task { @MainActor [weak self] in
            await self?.openProject(at: url)
        }
    }

    private func presentLockedProjectAlert(packageURL: URL) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "‘\(packageURL.deletingPathExtension().lastPathComponent)’ is already open."
        alert.informativeText = "This project is open in another Lutty window or process. "
            + "You can open it read-only here; changes will not be saved."
        alert.addButton(withTitle: "Open Read-Only")
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Mount

    /// Mounts an opened package into the live workspace: swaps the active library store and lock,
    /// resets slice state, applies `export.json`, loads linked-folder/explicit media, then applies the
    /// `unify.json`, `composite.json`, `record.json`, and `batch.json` sidecars and the saved view state.
    private func mountOpenedProject(
        _ opened: OpenedProjectPackage,
        isScratch: Bool,
        lock: ProjectPackageLockHandle?,
        hasUserMutations: Bool = false,
        carrying edits: LibraryMutationBatch = LibraryMutationBatch()
    ) async {
        // On the Project Hub, changes to styles and recent folders may still be waiting for the shared library.
        if projectSession.activeProject == nil { _ = await flushLibrary() }
        // Load the project's global state before mutating session, writes, or workspace state so the switch itself
        // never suspends. Skip when there is no edits.sqlite yet so opening never creates a database.
        var projectGlobal = LibraryGlobalState()
        var globalLoadError: Error?
        if await FileManager.default.fileExists(atPath: opened.libraryStore.file.path) {
            do {
                projectGlobal = try await opened.libraryStore.loadGlobalState()
            } catch {
                globalLoadError = error
            }
        }
        pictureReplacementPreloadTask?.cancel()
        pictureReplacementPreloadTask = nil
        previewPictureReplacements.close()
        projectSidecarSaveTask?.cancel()
        projectSidecarSaveTask = nil
        ProjectSidecarWriter.shared.waitForPendingWrites()
        ProjectSidecarWriter.shared.open(opened)
        writeLibraryTask?.cancel()
        writeLibraryTask = nil
        if projectSession.lockHandle !== lock {
            projectSession.lockHandle?.release()
        }
        if isScratch { DeclinedProjects.remove(opened.manifest.id) }
        let mountID = UUID()
        projectSession.mountID = mountID
        projectSession.relinks = ProjectPathRemap()
        projectSession.relinkedFiles = [:]
        projectSession.activeLibraryStore = opened.libraryStore
        projectSession.lockHandle = lock
        projectSession.activeProject = ActiveProject(
            packageURL: opened.packageURL,
            manifest: opened.manifest,
            exportConfiguration: opened.exportConfiguration,
            isScratch: isScratch,
            hasUserMutations: hasUserMutations,
            isReadOnly: opened.isReadOnly)
        projectSession.unresolvedMedia = UnresolvedProjectMedia(
            resolved: opened.resolvedMedia, folder: opened.resolvedLinkedFolder)
        projectSession.selectedHubKind = opened.manifest.kind
        projectSession.clearError()
        succeeded(doing: "create the project")
        succeeded(doing: "open the project")

        librarySlice = LibraryFolderSlice()
        libraryWrites.reset(pending: edits)
        if case .some(let order) = edits.profileGridOrder {
            libraryGlobal.profileGridOrder = order
        } else {
            libraryGlobal.profileGridOrder = projectGlobal.profileGridOrder
        }
        if case .some(let clocks) = edits.cameraClocks {
            libraryGlobal.cameraClocks = clocks
        } else {
            libraryGlobal.cameraClocks = projectGlobal.cameraClocks
        }
        profileGridOrderRevision += 1
        cameraClocksRevision += 1
        mediaCatalog.setCameraClocks(cameraClocks)
        loadedLibraryFiles = []
        flushingLibrary = false
        libraryRevision = edits.isEmpty ? 0 : 1
        savedLibraryRevision = 0
        succeeded(doing: Self.savingChanges)
        succeeded(doing: Self.savingProjectChanges)
        if let globalLoadError {
            saveEnabled = false
            libraryRecoveryMessage = FailureText(
                doing: "read the project library",
                unaffected: "Library changes last only for this session.",
                error: globalLoadError
            ).text
        } else {
            libraryRecoveryMessage = nil
            saveEnabled = !opened.isReadOnly && !isCaptureSession
        }
        libraryMarksLoaded = true
        workflow.replaceMarks(nil)

        applyProjectExportConfigurationToWorkspace(opened.exportConfiguration)

        let manifest = opened.manifest
        let viewState = manifest.viewState
        let resolved = opened.resolvedMedia
        includeSubfolders = manifest.linkedFolder?.includeSubfolders ?? includeSubfolders
        let explicitURLs = resolved.compactMap(\.resolvedURL)
        // Save As can mount a copy over the project it came from. That one's files may be somewhere else now, so none
        // of them may be taken for this project's own.
        media = []
        folderFiles = []
        individuallyAddedFiles = Set(resolved.filter { $0.updatedRef.addedIndividually == true }.map {
            ($0.resolvedURL ?? URL(fileURLWithPath: $0.updatedRef.absolutePath)).standardizedFileURL
        })
        removedMedia = manifest.removedMedia.map { URL(fileURLWithPath: $0.path).standardizedFileURL }
        individuallyAddedFiles.formUnion(zip(manifest.removedMedia, removedMedia).filter {
            $0.0.addedIndividually == true
        }.map(\.1))
        currentFolder = nil
        missingFiles = missingIncludingUnresolved(sampleMissingFiles)
        let mediaLoaded: () -> Void = { [weak self] in
            guard let self, projectSession.mountID == mountID else { return }
            projectSession.unresolvedMedia.finishLoading(present: media)
            missingFiles = missingIncludingUnresolved(missingFiles)
            restoreProjectSelection(viewState: viewState, manifest: manifest, resolved: resolved)
            if let batchState = opened.batchState {
                restoreProjectBatchSelection(batchState, manifest: manifest, resolved: resolved)
            }
            projectSession.finishInitialMediaLoad()
        }
        var sliceURLs = explicitURLs + projectSession.unresolvedMedia.missingURLs
        if let unifyState = opened.unifyState {
            sliceURLs += unifyState.commit.files
        }
        if let composite = opened.compositeProject {
            sliceURLs += compositeSourceURLs(from: [composite])
        }
        if let savedCollections = opened.collections {
            sliceURLs += savedCollections.files
        }
        if let savedClips = opened.clips {
            sliceURLs += savedClips.files
        }
        // The folder is read while the rest of the project opens, and its edits replace the ones here. Files used only in a
        // Reel, Composite, Collection or Clip Sequence would lose theirs until the project is opened again.
        projectSession.filesUsedOnOpening = sliceURLs
        if let linkedFolder = opened.resolvedLinkedFolder {
            projectSession.isLoadingInitialMedia = true
            openFolder(linkedFolder, opensProject: true) { [weak self] in
                guard let self, projectSession.mountID == mountID else { return }
                // One removed while the folder was being read stays out.
                let extras = explicitURLs.filter { !self.media.contains($0) && !self.removedMedia.contains($0) }
                if extras.isEmpty {
                    mediaLoaded()
                } else {
                    add(extras, preservingOrder: true, individually: false, completion: mediaLoaded)
                }
            }
        } else if !explicitURLs.isEmpty {
            currentFolder = nil
            // Adding them selects the first one. Its saved edits have to be here by then, or it opens without any and
            // the next save writes that over them.
            await loadLibrarySlice(forFiles: explicitURLs)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                add(explicitURLs, replaceMedia: true, preservingOrder: true, individually: false, completion: {
                    continuation.resume()
                })
            }
            mediaLoaded()
        } else {
            currentFolder = nil
        }

        if !sliceURLs.isEmpty {
            await loadLibrarySlice(forFiles: sliceURLs)
        }

        let relinks = projectSession.relinks
        if let unifyState = opened.unifyState {
            unify.loadFromProject((try? relinks.updated(unifyState)) ?? unifyState)
        }
        if unifyLoaded {
            unify.cameraClocksChanged()
        }
        let needsRecord = manifest.kind == .composite || manifest.kind == .stream
            || opened.compositeProject != nil || opened.recordState != nil
        let activeDisplayName = projectSession.activeProject?.displayName ?? manifest.name
        if needsRecord {
            let recordWorkspace = record
            recordWorkspace.setProjectTakesDirectory(projectTakesDirectory)
            if var composite = opened.compositeProject {
                composite.name = activeDisplayName
                recordWorkspace.composite.loadSavedProject(
                    (try? relinks.updated(composite, relativeTo: opened.compositeFolder)) ?? composite)
            } else if manifest.kind == .composite,
                      recordWorkspace.composite.project.name != activeDisplayName {
                var synced = recordWorkspace.composite.project
                synced.name = activeDisplayName
                recordWorkspace.composite.loadSavedProject(synced)
            }
            if let recordState = opened.recordState {
                recordWorkspace.applyProjectRecordState((try? relinks.updated(recordState)) ?? recordState)
            }
        } else if let recordWorkspace = loadedRecord,
                  recordWorkspace.composite.project.name != activeDisplayName {
            var synced = recordWorkspace.composite.project
            synced.name = activeDisplayName
            recordWorkspace.composite.loadSavedProject(synced)
        }
        if let batchState = opened.batchState {
            applyProjectBatchState(batchState, manifest: manifest, resolved: resolved)
        }
        let savedCollectionsOpen: Bool = if case .bool(let flag) = viewState.unknownFields["collectionsOpen"] { flag } else { false }
        if opened.collections != nil || collectionsLoaded || savedCollectionsOpen {
            let remappedCollections = opened.collections.map { (try? relinks.updated($0)) ?? $0 }
            collections.loadFromProject(remappedCollections, viewState: viewState, projectKind: manifest.kind)
        }
        let savedClipsOpen: Bool = if case .bool(let flag) = viewState.unknownFields["clipsOpen"] { flag } else { false }
        if opened.clips != nil || clipsLoaded || savedClipsOpen {
            let remappedClips = opened.clips.map { (try? relinks.updated($0)) ?? $0 }
            clips.loadFromProject(
                remappedClips,
                viewState: viewState,
                projectKind: manifest.kind,
                relinks: opened.pathRemap.followed(by: relinks)
            )
        }
        applyProjectViewState(viewState, kind: manifest.kind)
        automation.clampRunScope(for: activeTabPolicy)
        if let loadedRecord { recordSetupWatch.opened(with: loadedRecord.projectSetup) }
    }

    /// Where the open project keeps its takes, or nil for the shared folder: a project that was never saved could be
    /// deleted, and one that is read-only can't be written to.
    private var projectTakesDirectory: URL? {
        guard let project = projectSession.activeProject, !project.isScratch, !project.isReadOnly else { return nil }
        return project.packageURL.appending(path: ProjectPackageLayout.takesDirectoryName, directoryHint: .isDirectory)
    }

    /// Starting page and subtabs for a freshly created project of `kind`.
    private func configureWorkspaceForKind(_ kind: ProjectKind) {
        switch kind {
        case .mediaEdit:
            page = .media
        case .reel:
            openUnifyTab()
        case .composite:
            openCompositeTab()
        case .stream:
            record.section = .stream
            page = .record
        }
    }

    private func restoreProjectSelection(
        viewState: ProjectViewState,
        manifest: ProjectManifest,
        resolved: [ResolvedMediaRef]
    ) {
        guard let selectedID = viewState.selectedMediaID else { return }
        let url = resolved.first(where: { $0.ref.id == selectedID })?.resolvedURL
            ?? manifest.mediaItems.first(where: { $0.id == selectedID })
                .map { URL(fileURLWithPath: $0.absolutePath).standardizedFileURL }
            ?? media.first { VirtualCopyKey.parts(of: $0.path)?.id == selectedID }
        guard let url, media.contains(url) else { return }
        select(url)
    }

    /// Restores sort/group/kind/search, the Compose and Record subtabs, and the last page, clamped to
    /// the tabs this project's kind actually shows.
    private func applyProjectViewState(_ viewState: ProjectViewState, kind: ProjectKind) {
        if let raw = viewState.mediaSort, let parsed = MediaSort(rawValue: raw) {
            mediaSort = parsed
        }
        if let raw = viewState.mediaGroup, let parsed = MediaGroup(rawValue: raw) {
            mediaGroup = parsed
        }
        if let raw = viewState.mediaKind, let parsed = MediaKind(rawValue: raw) {
            mediaKind = parsed
        }
        if let search = viewState.mediaSearch {
            mediaSearch = search
        }
        if let section = viewState.composeSection {
            composeSection = section == "composite" ? .composite : .unify
        }
        switch kind {
        case .reel:
            if composeSection != .unify { composeSection = .unify }
        case .composite:
            if composeSection != .composite { composeSection = .composite }
        case .mediaEdit, .stream:
            break
        }
        let requestedPageName = viewState.lastPage ?? kind.startingPageName
        let clampedName = activeTabPolicy.fallbackPage(for: requestedPageName)
        if let target = Page.allCases.first(where: {
            $0.automationName == clampedName || $0.rawValue.lowercased() == clampedName
        }), target != page {
            page = target
        }
        if let recordWorkspace = loadedRecord {
            if kind == .stream {
                recordWorkspace.section = .stream
            } else if let raw = viewState.recordSection, let section = RecordSection(rawValue: raw) {
                recordWorkspace.section = kind == .composite && section == .stream ? .capture : section
            } else if let fallback = kind.defaultRecordSection {
                recordWorkspace.section = fallback
            }
        }
    }

    private func restoreProjectBatchSelection(
        _ state: ProjectBatchState,
        manifest: ProjectManifest,
        resolved: [ResolvedMediaRef]
    ) {
        var urlByID: [UUID: URL] = [:]
        for item in resolved {
            urlByID[item.ref.id] = item.resolvedURL
                ?? URL(fileURLWithPath: item.ref.absolutePath).standardizedFileURL
        }
        for ref in manifest.mediaItems where urlByID[ref.id] == nil {
            urlByID[ref.id] = URL(fileURLWithPath: ref.absolutePath).standardizedFileURL
        }
        for copy in media {
            if let id = VirtualCopyKey.parts(of: copy.path)?.id { urlByID[id] = copy }
        }
        batchSelection = Set(state.selectedMediaIDs.compactMap { urlByID[$0] })
    }

    private func applyProjectBatchState(
        _ state: ProjectBatchState,
        manifest: ProjectManifest,
        resolved: [ResolvedMediaRef]
    ) {
        restoreProjectBatchSelection(state, manifest: manifest, resolved: resolved)
        batchApplyKind = batchApplyKind(fromProjectValue: state.applyKind)
        workflow.selectedBatchRecipeID = state.selectedRecipeID
        automation.batchWorkflowID = state.selectedWorkflowID
        workflow.batchAutoFocusDepth = state.autoFocusDepth
    }

    private func batchApplyKind(fromProjectValue value: String) -> BatchApplyKind {
        if let parsed = BatchApplyKind(rawValue: value) { return parsed }
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "enhance": return .enhance
        case "copiededits", "copied edits", "copied-edits": return .copiedEdits
        case "recipe": return .recipe
        case "match": return .match
        case "workflow": return .enhance
        default: return .enhance
        }
    }

    private func projectValue(for kind: BatchApplyKind) -> String {
        switch kind {
        case .enhance: "enhance"
        case .copiedEdits: "copiedEdits"
        case .recipe: "recipe"
        case .match: "match"
        }
    }

    // MARK: - Save, Save As, Duplicate, Consolidate

    /// `Save Project`: named projects flush and checkpoint in place; scratch projects are promoted
    /// through a save panel (Decision D-2).
    func saveProject() async {
        guard let project = projectSession.activeProject else { return }
        if project.isScratch {
            _ = await saveUnsavedProject()
            return
        }
        guard !refusesReadOnly(doing: "save the project") else { return }
        await withProjectTransition {
            if projectSession.activeProject != nil, await flushProject() {
                projectSession.showSaved()
                succeeded(doing: "save the project")
                succeeded(doing: Self.savingProjectChanges)
                if let current = projectSession.activeProject {
                    status = "Saved ‘\(current.displayName)’."
                }
                tutorials.perform(.saveProject)
            }
        }
    }

    /// Asks where to save a project that was never saved, then saves it. Returns `true` once it is saved.
    func saveUnsavedProject() async -> Bool {
        let mountID = projectSession.mountID
        guard let project = projectSession.activeProject,
              canCopyProject(doing: "save the project", unaffected: "Your changes are still open in Lutty."),
              let destination = chooseProjectSaveDestination(
                title: "Save Project",
                suggestedName: project.displayName,
                directory: defaultProjectSaveDirectory())
        else { return false }
        return await saveProjectAs(to: destination, consolidateMedia: false, of: mountID)
    }

    /// Flushes the library, writes `project.json`, `export.json`, the active kind sidecar and
    /// `thumbnail.jpg`, then checkpoints the WAL. Returns `false` when a write fails.
    func flushProject() async -> Bool {
        guard let project = projectSession.activeProject, !project.isReadOnly else { return true }
        guard !isCaptureSession else { return true }
        projectSidecarSaveTask?.cancel()
        projectSidecarSaveTask = nil
        updateSavedDecision()
        guard await flushLibrary() else { return false }
        syncManifestFromWorkspace()
        syncProjectExportConfigurationFromWorkspace()
        do {
            try persistProjectSidecarsNow()
        } catch {
            let tryAgain = LuttyRemedy("Try Again", detail: "Saves the project again.") { [weak self] in
                guard let self else { return }
                Task { await self.saveProject() }
            }
            presentProjectError(error, doing: "save the project", unaffected: "Your changes are still open in Lutty.",
                                next: tryAgain)
            return false
        }
        saveProjectThumbnail()
        if saveEnabled {
            await activeLibraryStore.checkpointAndClose()
        }
        return true
    }

    // MARK: Copying the open project

    /// Says why a project that is open read-only can't be changed. Returns `false` when it can.
    private func refusesReadOnly(doing: String) -> Bool {
        guard projectSession.activeProject?.isReadOnly == true else { return false }
        presentProjectProblem(FailureText(
            doing: doing, unaffected: "The project’s files are unchanged.",
            reason: "It’s open read-only here, because another copy of Lutty is using it."))
        return true
    }

    /// What is using the open project's files, or nil.
    private func projectRunningWork(copiesMedia: Bool) -> ProjectRunningWork? {
        let record = loadedRecord
        return ProjectRunningWork(
            isFinishingRecording: record?.phase == .finalising,
            isRecording: record?.blocksQuit == true || record?.isRecording == true || isRecordingVoiceTake,
            isOnAir: record?.stream.isOnAir == true,
            isExporting: hasPendingExports,
            isLoadingMedia: isAddingFiles || projectSession.startingMedia == projectSession.mountID,
            copiesMedia: copiesMedia)
    }

    /// Whether the open project can be copied, moved or filled with its media now. Says why when it can't: a recording
    /// or an export would go on writing to, or reading from, the place the project just left.
    private func canCopyProject(doing: String, unaffected: String, copiesMedia: Bool = false) -> Bool {
        guard !refusesReadOnly(doing: doing) else { return false }
        guard let work = projectRunningWork(copiesMedia: copiesMedia) else { return true }
        presentProjectProblem(FailureText(doing: doing, unaffected: unaffected, reason: work.reasonToWait))
        return false
    }

    /// Whether the project the person was asked about is still the open one. Another can open while a panel is on screen
    /// or while this waits its turn. Says so when it isn't.
    private func isStillOpen(_ mountID: UUID, doing: String) -> Bool {
        if projectSession.activeProject != nil, projectSession.mountID == mountID { return true }
        presentProjectProblem(FailureText(doing: doing, unaffected: "Nothing was changed.",
                                          reason: ProjectWasReplaced().errorDescription ?? ""))
        return false
    }

    /// Writes everything to the open project, so a copy of its files is complete. Returns `false`, having said why, when
    /// something couldn't be written: a copy would then be missing it.
    private func prepareProjectForCopy(doing: String, unaffected: String) async -> Bool {
        updateSavedDecision()
        guard await flushLibrary() else {
            presentProjectProblem(FailureText(doing: doing, unaffected: unaffected,
                                              reason: "Your last edits couldn’t be written to this project first."))
            return false
        }
        syncManifestFromWorkspace()
        syncProjectExportConfigurationFromWorkspace()
        do {
            try persistProjectSidecarsNow()
        } catch {
            presentProjectError(error, doing: doing, unaffected: unaffected)
            return false
        }
        saveProjectThumbnail()
        return true
    }

    /// Work started while the project was being copied, so the copy is already out of date.
    private struct ProjectBecameBusy: LocalizedError {
        let work: ProjectRunningWork
        var errorDescription: String? { work.reasonToWait }
    }

    /// The open project isn't the one that was copied.
    private struct ProjectWasReplaced: LocalizedError {
        var errorDescription: String? { "A different project was opened in the meantime." }
    }

    /// Makes `copy`, a finished copy of the open project, the project being edited, with everything changed while it was
    /// being made. Throws with the original still open and untouched. Nothing waits between reading the changes and the
    /// copy taking over, so no edit can fall between the two.
    ///
    /// When the project's files are where they were, only the place it saves to changes: the undo history, playback and
    /// selection stay. Otherwise its media loads again from the copy, and `reason` covers the workspace meanwhile.
    private func continueEditing(in copy: OpenedProjectPackage, from source: URL, reason: String) async throws {
        if let work = projectRunningWork(copiesMedia: false) { throw ProjectBecameBusy(work: work) }
        guard projectSession.activeProject?.packageURL == source.standardizedFileURL else { throw ProjectWasReplaced() }
        func latestChanges() -> ProjectSidecars? {
            updateSavedDecision()
            syncManifestFromWorkspace()
            syncProjectExportConfigurationFromWorkspace()
            return currentProjectSidecars()
        }
        guard var changes = latestChanges() else { throw ProjectWasReplaced() }
        // The steps to undo name relinked files by path too.
        let movesFiles = try copy.movesFiles(of: changes) || projectSession.relinkedFiles.contains { path, file in
            [path, file.ref.absolutePath].contains { copy.pathRemap.newPath(for: $0) != nil }
        }
        if movesFiles {
            // A number still being typed belongs to the file on screen, which is about to be loaded again.
            LuttyOpenEdits.finish()
            nleTimelineState.drag.cancel()
            changes = latestChanges() ?? changes
        }
        var opened = copy
        let isSamePackage = source.standardizedFileURL == opened.packageURL.standardizedFileURL
        if !isSamePackage {
            // An autosave of the original may still be queued. Nothing may write there once the copy takes over.
            ProjectSidecarWriter.shared.waitForPendingWrites()
            try ProjectPackageStore.copyAddedFiles(from: source, to: opened.packageURL)
        }
        let edits = try opened.carry(changes, edits: libraryWrites.journaled)
        // In place the project is complete already, and what changed is saved like any other change.
        if !isSamePackage { try opened.sidecars.write(to: opened.packageURL) }
        let lock = isSamePackage
            ? projectSession.lockHandle
            : try? ProjectPackageStore.acquireLock(for: opened.packageURL, exclusive: true)
        guard movesFiles else {
            adoptProjectCopy(opened, lock: lock, edits: edits)
            return
        }
        projectSession.editingPauseReason = reason
        defer { projectSession.editingPauseReason = nil }
        // Nothing may be saved or undone under the old paths from here.
        saveEnabled = false
        select(nil)
        decisions = [:]
        editHistory = EditHistory(
            limit: LuttySettings.shared.historyMaxEntries,
            coalesceWindow: .milliseconds(LuttySettings.shared.historyCoalesceMs))
        await mountOpenedProject(opened, isScratch: false, lock: lock, carrying: edits)
    }

    /// Goes on editing in the copy without loading anything again.
    private func adoptProjectCopy(
        _ opened: OpenedProjectPackage, lock: ProjectPackageLockHandle?, edits: LibraryMutationBatch
    ) {
        projectSidecarSaveTask?.cancel()
        projectSidecarSaveTask = nil
        ProjectSidecarWriter.shared.waitForPendingWrites()
        ProjectSidecarWriter.shared.open(opened)
        writeLibraryTask?.cancel()
        writeLibraryTask = nil
        if projectSession.lockHandle !== lock { projectSession.lockHandle?.release() }
        projectSession.lockHandle = lock
        projectSession.activeLibraryStore = opened.libraryStore
        projectSession.activeProject = ActiveProject(
            packageURL: opened.packageURL,
            manifest: opened.manifest,
            exportConfiguration: opened.exportConfiguration,
            isScratch: false)
        libraryWrites.reset(pending: edits)
        libraryRevision += 1
        guard let recordWorkspace = loadedRecord else { return }
        let kind = opened.manifest.kind
        if kind == .composite || kind == .stream || recordWorkspace.keepsTakesInProject {
            recordWorkspace.setProjectTakesDirectory(projectTakesDirectory)
        }
        if kind == .composite, let name = projectSession.activeProject?.displayName {
            recordWorkspace.composite.setProjectName(name)
        }
    }

    /// Save panel for promoting a scratch project or saving a named project to a new package.
    func saveProjectAsPanel(promotingScratch: Bool = false) {
        let mountID = projectSession.mountID
        guard let project = projectSession.activeProject,
              canCopyProject(doing: "save the project", unaffected: "Your changes are still open in Lutty.")
        else { return }
        guard let destination = chooseProjectSaveDestination(
            title: promotingScratch ? "Save Project" : "Save Project As",
            suggestedName: project.displayName,
            directory: defaultProjectSaveDirectory())
        else { return }
        Task { @MainActor [weak self] in
            _ = await self?.saveProjectAs(to: destination, consolidateMedia: false, of: mountID)
        }
    }

    /// Clones the active project to a new package without switching to it.
    func duplicateProjectPanel() {
        let mountID = projectSession.mountID
        guard let project = projectSession.activeProject,
              canCopyProject(doing: "duplicate the project", unaffected: "This project is unchanged.") else { return }
        let directory = project.isScratch
            ? defaultProjectSaveDirectory()
            : project.packageURL.deletingLastPathComponent()
        guard let destination = chooseProjectSaveDestination(
            title: "Duplicate Project",
            suggestedName: "\(project.displayName) Copy",
            directory: directory)
        else { return }
        Task { @MainActor [weak self] in
            await self?.duplicateProject(to: destination, of: mountID)
        }
    }

    private func duplicateProject(to destinationURL: URL, of mountID: UUID) async {
        let destination = standardizedProjectURL(destinationURL)
        await withProjectTransition {
            guard isStillOpen(mountID, doing: "duplicate the project"),
                  let project = projectSession.activeProject else { return }
            guard destination != project.packageURL else {
                presentProjectProblem(FailureText(doing: "duplicate the project",
                                                  reason: "Choose a different place for the copy."))
                return
            }
            guard canCopyProject(doing: "duplicate the project", unaffected: "This project is unchanged."),
                  await prepareProjectForCopy(doing: "duplicate the project", unaffected: "This project is unchanged.")
            else { return }
            do {
                let newName = destination.deletingPathExtension().lastPathComponent
                let opened = try await ProjectPackageStore.saveAs(
                    from: project.packageURL,
                    sourceLibraryStore: activeLibraryStore,
                    to: destination,
                    newName: newName.isEmpty ? nil : newName,
                    overwrite: FileManager.default.fileExists(atPath: destination.path))
                await opened.libraryStore.checkpointAndClose()
                succeeded(doing: "duplicate the project")
                status = "Duplicated project to ‘\(opened.manifest.name)’."
            } catch {
                presentProjectError(error, doing: "duplicate the project", unaffected: "This project is unchanged.")
            }
        }
    }

    /// True when the active project references any media file outside its `.luttyproj` package (`HCI-A11`).
    var hasExternalMediaOutsideProjectPackage: Bool {
        guard let project = activeProject else { return false }
        let packageURL = project.packageURL.standardizedFileURL
        let packagePrefix = packageURL.path.hasSuffix("/") ? packageURL.path : packageURL.path + "/"
        if media.contains(where: { !$0.standardizedFileURL.path.hasPrefix(packagePrefix) }) {
            return true
        }
        return project.manifest.mediaItems.contains { ref in
            guard let rel = ref.packageRelativePath, ProjectPathResolver.isSafePackageRelativePath(rel) else {
                return true
            }
            return false
        }
    }

    /// Single shared availability reason for `Consolidate Media into Project…` across the File menu,
    /// Command Palette, Project Top Strip menu, and Project Settings (`HCI-A11`).
    var consolidateProjectMediaDisabledReason: String? {
        guard let project = activeProject else {
            return "Open or create a project first."
        }
        if project.isReadOnly {
            return "This project is open read-only."
        }
        if project.isScratch {
            return "Save this project first."
        }
        if project.manifest.mediaStorageMode == .managed && !hasExternalMediaOutsideProjectPackage {
            return "All media is already inside this project."
        }
        return nil
    }

    /// Whether `Consolidate Media into Project…` can currently run on the active project (`HCI-A11`).
    var canConsolidateProjectMedia: Bool {
        consolidateProjectMediaDisabledReason == nil
    }

    /// Copies referenced media (and imported styles) into the package. Scratch projects are saved
    /// managed through a save panel; named projects consolidate in place after confirmation.
    func consolidateProjectMediaPanel() {
        let mountID = projectSession.mountID
        guard let project = projectSession.activeProject,
              canCopyProject(doing: "copy the media into the project", unaffected: "The original files are unchanged.",
                             copiesMedia: true)
        else { return }
        if project.isScratch {
            guard let destination = chooseProjectSaveDestination(
                title: "Save Project with Media Copied In",
                suggestedName: project.displayName,
                directory: defaultProjectSaveDirectory())
            else { return }
            Task { @MainActor [weak self] in
                _ = await self?.saveProjectAs(to: destination, consolidateMedia: true, of: mountID)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Copy media into ‘\(project.displayName)’?"
        alert.informativeText = "Lutty will copy every referenced photo, clip, and imported style into "
            + "the project file so it can be moved on its own. Original files are left untouched."
        alert.addButton(withTitle: "Copy Media In")
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor [weak self] in
            await self?.consolidateCurrentProjectMedia(of: mountID)
        }
    }

    private func consolidateCurrentProjectMedia(of mountID: UUID) async {
        let doing = "copy the media into the project"
        let unaffected = "The original files are unchanged."
        await withProjectTransition {
            guard isStillOpen(mountID, doing: doing),
                  let project = projectSession.activeProject, !project.isScratch,
                  canCopyProject(doing: doing, unaffected: unaffected, copiesMedia: true) else { return }
            libraryWrites.beginJournal()
            defer { libraryWrites.endJournal() }
            guard await prepareProjectForCopy(doing: doing, unaffected: unaffected) else { return }
            // The copy rewrites the project files that autosave writes too. What changes meanwhile is saved after it.
            holdsProjectSidecarSaves = true
            defer {
                holdsProjectSidecarSaves = false
                scheduleProjectSidecarSave(marksChange: false)
            }
            // An autosave already queued would write over what the copy changes.
            ProjectSidecarWriter.shared.waitForPendingWrites()
            let store = activeLibraryStore
            do {
                let result = try await ProjectPackageStore.consolidateMedia(
                    in: project.packageURL,
                    libraryStore: store,
                    stylePaths: Array(styleFiles.values),
                    includeStyles: true)
                do {
                    var reopened = try await ProjectPackageStore.open(at: project.packageURL)
                    reopened.pathRemap = result.pathRemap.followed(by: reopened.pathRemap)
                    reopened.remappedEditCount += result.pathRemap.files.count
                    try await continueEditing(in: reopened, from: project.packageURL,
                                              reason: "Loading the copied media. You can edit again in a moment.")
                } catch {
                    // The project is still being edited with its original files, so its saved files go back to them.
                    updateSavedDecision()
                    syncManifestFromWorkspace()
                    syncProjectExportConfigurationFromWorkspace()
                    if let live = currentProjectSidecars() {
                        try await ProjectPackageStore.undoConsolidation(
                            result, in: project.packageURL, libraryStore: store, keeping: live)
                    }
                    throw error
                }
                await store.checkpointAndClose()
                guard await flushProject() else { return }
                succeeded(doing: "copy the media into the project")
                let fileWord = result.copiedMediaCount == 1 ? "file" : "files"
                status = "Copied \(result.copiedMediaCount) media \(fileWord) into the project."
            } catch {
                presentProjectError(error, doing: doing, unaffected: unaffected)
            }
        }
    }

    /// Shared Save-As/promote worker. Returns `true` once the new package is being edited and holds everything. The
    /// person can go on working while it is copied: what they change follows it. The original is removed, when it was
    /// never saved, only after that.
    @discardableResult
    private func saveProjectAs(
        to destinationURL: URL, consolidateMedia: Bool, of mountID: UUID, doing: String = "save the project"
    ) async -> Bool {
        let destination = standardizedProjectURL(destinationURL)
        let unaffected = "Your changes are still open in Lutty."
        var saved = false
        await withProjectTransition {
            guard isStillOpen(mountID, doing: doing), let current = projectSession.activeProject else { return }
            guard destination != current.packageURL else {
                presentProjectProblem(FailureText(doing: doing, unaffected: unaffected,
                                                  reason: "Choose a different place for it."))
                return
            }
            guard canCopyProject(doing: doing, unaffected: unaffected, copiesMedia: consolidateMedia) else { return }
            let sourceURL = current.packageURL
            let wasScratch = current.isScratch
            let newName = destination.deletingPathExtension().lastPathComponent
            libraryWrites.beginJournal()
            defer { libraryWrites.endJournal() }
            guard await prepareProjectForCopy(doing: doing, unaffected: unaffected) else { return }
            let store = activeLibraryStore
            do {
                let overwrite = FileManager.default.fileExists(atPath: destination.path)
                var opened: OpenedProjectPackage
                if wasScratch {
                    opened = try await ScratchProjectManager.promoteScratch(
                        at: sourceURL,
                        libraryStore: store,
                        to: destination,
                        newName: newName.isEmpty ? nil : newName,
                        consolidateMedia: consolidateMedia,
                        overwrite: overwrite,
                        keepsReplaced: true,
                        removesScratch: false)
                } else {
                    opened = try await ProjectPackageStore.saveAs(
                        from: sourceURL,
                        sourceLibraryStore: store,
                        to: destination,
                        newName: newName.isEmpty ? nil : newName,
                        consolidateMedia: consolidateMedia,
                        overwrite: overwrite,
                        keepsReplaced: true)
                }
                do {
                    try await continueEditing(in: opened, from: sourceURL,
                                              reason: "Opening the saved copy. You can edit again in a moment.")
                } catch {
                    await ProjectPackageStore.discardCopy(opened)
                    throw error
                }
                ProjectPackageStore.finishReplacing(&opened)
                // Until everything is in the copy, the original is the only place it is.
                let isComplete = await flushLibrary()
                if isComplete, wasScratch {
                    // Nothing may write to the original again, or it comes back as unsaved work.
                    ProjectSidecarWriter.shared.close(sourceURL)
                    await ScratchProjectManager.removePromotedScratch(at: sourceURL, libraryStore: store)
                } else {
                    await store.checkpointAndClose()
                }
                if let project = projectSession.activeProject {
                    _ = try? await RecentProjectsStore.shared.recordOpen(
                        manifest: project.manifest,
                        packageURL: project.packageURL)
                }
                await refreshProjectHubState()
                // A promoted tutorial scratch project is the person's saved project now, never discarded on exit.
                if wasScratch, tutorials.isUsingTutorialScratchProject {
                    tutorials.markTutorialScratchProjectActive(false)
                }
                guard isComplete else { return }
                saved = true
                projectSession.showSaved()
                status = "Saved ‘\(opened.manifest.name)’."
                succeeded(doing: "save the project")
                succeeded(doing: Self.savingProjectChanges)
                tutorials.perform(.saveProject)
            } catch {
                presentProjectError(error, doing: doing, unaffected: unaffected)
            }
        }
        return saved
    }

    private func chooseProjectSaveDestination(
        title: String,
        suggestedName: String,
        directory: URL
    ) -> URL? {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let projectType = UTType(filenameExtension: "luttyproj") ?? .package
        guard let chosen = FileDialogService.chooseSaveURL(
            title: title,
            message: "The project keeps your edits. Your photos and videos stay where they are.",
            prompt: "Save",
            defaultFileName: "\(sanitizedProjectFileName(suggestedName)).luttyproj",
            allowedContentTypes: [projectType],
            directoryURL: directory)
        else { return nil }
        return standardizedProjectURL(chosen)
    }

    private func standardizedProjectURL(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if standardized.pathExtension.caseInsensitiveCompare(ProjectPackageLayout.fileExtension) == .orderedSame {
            return standardized
        }
        return standardized.appendingPathExtension(ProjectPackageLayout.fileExtension)
    }

    private func sanitizedProjectFileName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled Project" : cleaned
    }

    /// Decision D-2: beside the linked media folder when folder-backed, otherwise
    /// `~/Documents/Lutty Projects/`.
    private func defaultProjectSaveDirectory() -> URL {
        if let folder = currentFolder {
            return folder.deletingLastPathComponent()
        }
        if let linked = projectSession.activeProject?.manifest.linkedFolder {
            return URL(fileURLWithPath: linked.absolutePath, isDirectory: true)
                .deletingLastPathComponent()
        }
        // The installed sample pack is read-only and never suggests a project folder.
        let samplesPath = samplePackDirectory?.standardizedFileURL.path
        if let firstMedia = media.first(where: { url in
            samplesPath.map { !url.standardizedFileURL.path.hasPrefix($0 + "/") } ?? true
        }) {
            return firstMedia.deletingLastPathComponent().deletingLastPathComponent()
        }
        return ProjectDraftStore.defaultProjectsDirectory()
    }

    private func makeScratchPackageURL() -> URL {
        ScratchProjectManager.defaultScratchRoot.appending(
            path: "\(UUID().uuidString).\(ProjectPackageLayout.fileExtension)",
            directoryHint: .isDirectory).standardizedFileURL
    }

    private func isScratchPackage(_ packageURL: URL) -> Bool {
        packageURL.standardizedFileURL.deletingLastPathComponent()
            == ScratchProjectManager.defaultScratchRoot.standardizedFileURL
    }

    // MARK: - Project settings: kind, tabs, rename

    /// Converts the active project to `newKind` in place, keeping every existing sidecar file on disk.
    func changeProjectKind(to newKind: ProjectKind) async {
        await withProjectTransition {
            guard let project = projectSession.activeProject, project.kind != newKind,
                  !refusesReadOnly(doing: "change the project type") else { return }
            syncManifestFromWorkspace()
            syncProjectExportConfigurationFromWorkspace()
            guard var updated = projectSession.activeProject, var sidecars = currentProjectSidecars() else { return }
            // From here on only the new type's file is saved, so what the old one holds is written first. If that fails
            // the type stays as it is.
            sidecars.changeKind(to: newKind)
            do {
                try ProjectSidecarWriter.shared.write(sidecars, to: updated.packageURL)
            } catch {
                presentProjectError(error, doing: "change the project type",
                                    unaffected: "Your changes are still open in Lutty.")
                return
            }
            updated.manifest = sidecars.manifest
            projectSession.activeProject = updated
            projectSession.markUserMutation()
            if newKind == .mediaEdit {
                showHiddenVirtualCopies()
            } else {
                hideVirtualCopies()
            }
            if newKind != .stream {
                loadedRecord?.stream.goOffAirSynchronously()
            }
            if newKind == .mediaEdit || newKind == .reel {
                loadedRecord?.composite.pause()
            }
            if newKind != .reel, unifyLoaded {
                unify.pausePlayback()
            }
            if collectionsLoaded, ![.mediaEdit, .reel].contains(newKind) {
                collections.close()
            }
            if clipsLoaded, ![.mediaEdit, .reel].contains(newKind) {
                clips.close()
            }
            configureWorkspaceForKind(newKind)
            if newKind == .reel, unify.options == UnifyOptions() { unify.beginNewReel() }
            automation.clampRunScope(for: activeTabPolicy)
            if newKind == .composite || newKind == .stream {
                record.setProjectTakesDirectory(projectTakesDirectory)
                recordSetupWatch.opened(with: record.projectSetup)
                if newKind == .composite, record.composite.project.name != updated.displayName {
                    if record.composite.project.sources.isEmpty && !record.composite.canUndo {
                        var synced = record.composite.project
                        synced.name = updated.displayName
                        record.composite.loadSavedProject(synced)
                    } else {
                        record.composite.setProjectName(updated.displayName)
                    }
                }
            }
            succeeded(doing: "change the project type")
            scheduleProjectSidecarSave()
            status = "Project type changed to \(newKind.displayName). Nothing you’ve edited is deleted."
        }
    }

    /// Saves optional-tab show/hide choices, keeping only tabs the project's kind allows to toggle.
    func updateProjectTabOverrides(_ overrides: ProjectTabOverrides) async {
        guard var project = projectSession.activeProject else { return }
        let allowed = Set(ProjectTabPolicy.toggleableOptionalTabs(for: project.kind))
        let sanitized = ProjectTabOverrides(
            enabled: overrides.enabled.intersection(allowed),
            disabled: overrides.disabled.intersection(allowed))
        guard sanitized != project.manifest.tabOverrides,
              !refusesReadOnly(doing: "save which tabs are shown") else { return }
        project.manifest.tabOverrides = sanitized
        project.manifest.modifiedAt = Date()
        projectSession.activeProject = project
        projectSession.markUserMutation()
        if !project.tabPolicy.isPageAllowed(page.automationName) {
            let fallback = project.tabPolicy.fallbackPage(for: page.automationName)
            if let target = Page.allCases.first(where: {
                $0.automationName == fallback || $0.rawValue.lowercased() == fallback
            }) {
                page = target
            }
        }
        automation.clampRunScope(for: activeTabPolicy)
        do {
            try ProjectSidecarWriter.shared.writeManifest(project.manifest, to: project.packageURL)
        } catch {
            presentProjectError(error, doing: "save which tabs are shown")
            return
        }
        succeeded(doing: "save which tabs are shown")
        scheduleProjectSidecarSave()
    }

    /// Renames the active project. With `renameOnDisk`, a saved package is cloned to the new name
    /// beside the original, which then goes to the Trash; scratch projects only change their display name.
    func renameProject(to newName: String, renameOnDisk: Bool = false) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let project = projectSession.activeProject,
              !refusesReadOnly(doing: "rename the project") else { return }
        if renameOnDisk && !project.isScratch {
            let originalURL = project.packageURL.standardizedFileURL
            let destination = originalURL
                .deletingLastPathComponent()
                .appending(
                    path: "\(sanitizedProjectFileName(trimmed)).\(ProjectPackageLayout.fileExtension)",
                    directoryHint: .isDirectory)
                .standardizedFileURL
            guard destination != originalURL else {
                await applyProjectRename(trimmed)
                return
            }
            if FileManager.default.fileExists(atPath: destination.path) {
                presentProjectProblem(FailureText(doing: "rename the project",
                                                  reason: "A project named ‘\(trimmed)’ already exists in this folder."))
                return
            }
            let originalID = project.id
            let mountID = projectSession.mountID
            let originalStore = projectSession.activeLibraryStore
            if await saveProjectAs(to: destination, consolidateMedia: false, of: mountID, doing: "rename the project") {
                succeeded(doing: "rename the project")
                ProjectSidecarWriter.shared.close(originalURL)
                do {
                    _ = try await ScratchProjectManager.trashProject(at: originalURL, libraryStore: originalStore)
                    status = "Renamed to ‘\(trimmed)’. The file with the old name is in the Trash."
                } catch {
                    status = "Renamed to ‘\(trimmed)’. The file with the old name is still beside it."
                }
                _ = try? await RecentProjectsStore.shared.remove(id: originalID)
                await refreshProjectHubState()
            }
            return
        }
        await applyProjectRename(trimmed)
    }

    private func applyProjectRename(_ trimmedName: String) async {
        guard var project = projectSession.activeProject else { return }
        guard project.manifest.name != trimmedName else {
            succeeded(doing: "rename the project")
            return
        }
        project.manifest.name = trimmedName
        project.manifest.modifiedAt = Date()
        // Written first: a name that couldn't be saved isn't shown as if it were, and trying again writes it.
        do {
            try ProjectSidecarWriter.shared.writeManifest(project.manifest, to: project.packageURL)
        } catch {
            presentProjectError(error, doing: "rename the project")
            return
        }
        projectSession.activeProject = project
        projectSession.markUserMutation()
        if let recordWorkspace = loadedRecord {
            recordWorkspace.composite.setProjectName(project.displayName)
        } else if project.kind == .composite {
            record.composite.setProjectName(project.displayName)
        }
        succeeded(doing: "rename the project")
        if !project.isScratch {
            _ = try? await RecentProjectsStore.shared.recordOpen(
                manifest: project.manifest,
                packageURL: project.packageURL)
            await refreshProjectHubState()
        }
        scheduleProjectSidecarSave()
    }

    // MARK: - Spawn

    /// Creates an unsaved scratch project of `kind` from `urls` (defaulting to the current Batch selection
    /// or current file), copying their saved clip `Grade`s and opening the new project immediately with zero
    /// upfront Save panel modal (Plan 109 zero-friction handoff).
    func spawnScratchProjectFromSelection(kind: ProjectKind, urls: [URL]? = nil) async {
        guard !projectSession.isTransitioning, let project = projectSession.activeProject else { return }
        let selectedURLs: [URL]
        if let urls {
            selectedURLs = VirtualCopyKey.mediaFiles(of: urls)
        } else if !batchSelection.isEmpty {
            selectedURLs = filesForNewProject(batchSelection, kind: kind)
        } else if let selection {
            selectedURLs = filesForNewProject([selection], kind: kind)
        } else {
            selectedURLs = []
        }
        guard !selectedURLs.isEmpty else {
            status = "Select files first, then create a \(kind.displayName) project."
            return
        }
        guard await savedEditsForNewProject() else { return }
        do {
            let destination = makeScratchPackageURL()
            let baseName = project.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let newName = baseName.isEmpty ? kind.untitledName : "\(baseName) \(kind.displayName)"
            let opened = try await ProjectPackageStore.spawn(
                from: project.packageURL,
                sourceLibraryStore: activeLibraryStore,
                to: destination,
                kind: kind,
                name: newName,
                selectedURLs: selectedURLs,
                reelOptions: await spawnedReelOptions(kind, files: selectedURLs),
                overwrite: true
            )
            await opened.libraryStore.checkpointAndClose()
            if await openNewScratchProject(opened.packageURL) {
                let fileWord = selectedURLs.count == 1 ? "file" : "files"
                status = "Opened \(selectedURLs.count) \(fileWord) in a new unsaved \(kind.displayName) project. Save Project to keep it."
            }
        } catch {
            presentProjectError(error, doing: "create the project", unaffected: "This project is unchanged.")
        }
    }

    /// Writes this project's edits, so a project made from its files gets the latest ones. Returns `false`, having said
    /// why, when they couldn't be written.
    private func savedEditsForNewProject() async -> Bool {
        updateSavedDecision()
        if await flushLibrary() { return true }
        presentProjectProblem(FailureText(doing: "create the project", unaffected: "This project is unchanged.",
                                          reason: "Its last edits couldn’t be written first."))
        return false
    }

    /// Opens an unsaved project that was just made. When the person cancels a question about the project they have open,
    /// the new one is removed again, so it doesn't turn up as unsaved work nobody remembers.
    private func openNewScratchProject(_ packageURL: URL) async -> Bool {
        await openProject(at: packageURL)
        return await ScratchProjectManager.settleNewScratch(
            at: packageURL, openProject: projectSession.activeProject?.packageURL)
    }

    /// A Reel made from files takes its shape from them, as a new Reel project does from its first media.
    private func spawnedReelOptions(_ kind: ProjectKind, files: [URL]) async -> UnifyOptions {
        guard kind == .reel else { return UnifyOptions() }
        return await UnifyOptions.newReel(of: files.map { UnifySource(url: $0, grade: resolvedGrade(for: $0)) })
    }

    /// An Edit project takes both files of a picture, and the others one file for each picture.
    private func filesForNewProject(_ chosen: Set<URL>, kind: ProjectKind) -> [URL] {
        let real = Set(chosen.map(\.mediaFile))
        let files = kind == .mediaEdit ? picturePairs.covering(real) : real
        return media.filter { !VirtualCopyKey.isCopy($0.path) && files.contains($0) }
    }

    /// Creates a new project of `kind` from the current Batch selection (or current file), copying
    /// their saved edits, then opens it.
    func spawnProjectFromSelection(kind: ProjectKind) async {
        guard !projectSession.isTransitioning, let project = projectSession.activeProject else { return }
        let selectedURLs = filesForNewProject(batchSelection.isEmpty ? Set([selection].compactMap { $0 }) : batchSelection, kind: kind)
        guard !selectedURLs.isEmpty else {
            status = "Select files first, then create a project from the selection."
            return
        }
        let directory = project.isScratch
            ? defaultProjectSaveDirectory()
            : project.packageURL.deletingLastPathComponent()
        guard let destination = chooseProjectSaveDestination(
            title: "Create \(kind.displayName) Project from Selection",
            suggestedName: "\(project.displayName) \(kind.displayName)",
            directory: directory)
        else { return }
        guard await savedEditsForNewProject() else { return }
        do {
            let newName = destination.deletingPathExtension().lastPathComponent
            let opened = try await ProjectPackageStore.spawn(
                from: project.packageURL,
                sourceLibraryStore: activeLibraryStore,
                to: destination,
                kind: kind,
                name: newName.isEmpty ? kind.untitledName : newName,
                selectedURLs: selectedURLs,
                reelOptions: await spawnedReelOptions(kind, files: selectedURLs),
                overwrite: FileManager.default.fileExists(atPath: destination.path))
            await opened.libraryStore.checkpointAndClose()
            await openProject(at: opened.packageURL)
            if projectSession.activeProject?.packageURL != opened.packageURL {
                status = "Created ‘\(opened.manifest.name)’. It isn’t open."
            }
        } catch {
            presentProjectError(error, doing: "create the project", unaffected: "This project is unchanged.")
        }
    }

    /// Creates a new unsaved Talk & Composite scratch project seeded with a finished Capture take.
    /// Returns whether that project is now open.
    @discardableResult
    func spawnCompositeProjectFromTake(_ take: RecordTakeSummary) async -> Bool {
        guard !projectSession.isTransitioning else { return false }
        guard let takeDirectory = take.takeDirectory else {
            status = "This take has no saved folder to open in Composite."
            return false
        }
        do {
            let composite = try await CompositeProject.fromSession(at: takeDirectory)
            let opened = try await ProjectImporter.importComposite(
                composite,
                to: makeScratchPackageURL(),
                editsFrom: activeLibraryStore)
            await opened.libraryStore.checkpointAndClose()
            if await openNewScratchProject(opened.packageURL) {
                succeeded(doing: "open the take in Composite")
                status = "Created an unsaved Talk & Composite project from \(take.title)."
                return true
            }
        } catch {
            presentProjectError(error, doing: "open the take in Composite", unaffected: "The take is unchanged.")
        }
        return false
    }

    // MARK: - Close & quit

    /// What the person answered when they were asked about closing the project or quitting.
    @MainActor
    final class ProjectCloseAgreement {
        var choice: UnsavedProjectChoice?
        /// Where to save a project that was never saved.
        var destination: URL?
        /// They know that changes which can't be written will be lost.
        var abandonsChanges = false
    }

    /// Closes the active project and returns to the Project Hub. Active recording, an On Air stream, running exports and
    /// a changed scratch project all ask first; nothing is stopped until the person has agreed to everything. Returns
    /// `false` when they cancel, leaving the project fully mounted.
    func closeCurrentProject(confirmUnsaved: Bool = true) async -> Bool {
        // Only a close the person asked for counts as a tutorial step, not the close inside New or Open.
        let standaloneClose = !projectSession.transitions.isInside
        var closed = true
        await withProjectTransition {
            guard projectSession.activeProject != nil else {
                closed = await hubChangesAreSettled()
                return
            }
            closed = await closeOpenProject(confirmUnsaved: confirmUnsaved)
            if closed, standaloneClose { tutorials.perform(.closeProject) }
        }
        return closed
    }

    /// Styles and recent folders changed on the Project Hub belong to the shared library, which the project about to open
    /// replaces. Asks first when they couldn't be written.
    private func hubChangesAreSettled() async -> Bool {
        if await flushLibrary() { return true }
        return confirmLosingUnsavedChanges(to: nil)
    }

    private func closeOpenProject(confirmUnsaved: Bool) async -> Bool {
        guard let agreement = await agreeToClose(quitting: false, confirmUnsaved: confirmUnsaved) else { return false }
        guard let project = projectSession.activeProject else { return true }
        let disposal = projectDisposal(after: agreement.choice)
        let saved = await (disposal == .removeUntouched ? true : flushProject())
        // A project on its way to the Trash closes even when a last write failed.
        if !saved, disposal.keepsFiles, !agreement.abandonsChanges,
           !confirmLosingUnsavedChanges(to: project.displayName) { return false }
        await teardownProjectWorkspace(disposal: disposal)
        if !saved { forgetFailedProjectSaves() }
        return true
    }

    /// Asks everything there is to ask before the project closes or Lutty quits, then stops what is live, cancels
    /// exports and saves the project if that was the answer. Returns nil when the person chose to stay, with nothing
    /// stopped, or when the project couldn't be saved.
    func agreeToClose(
        quitting: Bool,
        confirmUnsaved: Bool = true,
        cancelExports: (@MainActor () async -> Void)? = nil
    ) async -> ProjectCloseAgreement? {
        // A heal still finding its donor is an edit the questions below must know about.
        finishPendingRetouchCommits()
        let agreement = ProjectCloseAgreement()
        let stopExports: @MainActor () async -> Void = cancelExports ?? { await self.cancelExportsAndWait() }
        let agreed = await ProjectCloseSequence.run(asking: [
            { self.confirmStoppingLiveWork(quitting: quitting) },
            { self.confirmCancellingExports(quitting: quitting) },
            { !quitting || CameraDesk.loaded?.isCopyingOriginals != true || LiveWorkQuestion.copyingFromCamera.confirm() },
            { !confirmUnsaved || self.askToSaveProject(quitting: quitting, agreement: agreement) },
            { await self.confirmChangesAreSaved(quitting: quitting, agreement: agreement) },
        ], then: [
            { await self.stopLiveWork(goesOffAir: !quitting || agreement.destination != nil) },
            stopExports,
            { if quitting { CameraDesk.loaded?.stopCopyingOriginals() } },
        ])
        guard agreed else { return nil }
        if let destination = agreement.destination {
            guard await saveProjectAs(to: destination, consolidateMedia: false, of: projectSession.mountID)
            else { return nil }
        }
        return agreement
    }

    private func confirmStoppingLiveWork(quitting: Bool) -> Bool {
        if isRecordingVoiceTake,
           let question = LiveWorkQuestion(action: quitting ? .quit : .closeProject, recording: .running, isOnAir: false),
           !question.confirm() { return false }
        let live = loadedRecord ?? RecordWorkspace.loaded
        guard let question = live?.liveWorkQuestion(before: quitting ? .quit : .closeProject) else { return true }
        return question.confirm()
    }

    private func confirmCancellingExports(quitting: Bool) -> Bool {
        let collectionsExporting = collectionsLoaded && collections.exporting
        let clipsExporting = clipsLoaded && clips.exporting
        guard hasPendingExports || RecordWorkspace.loaded?.composite.isExporting == true else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let keepTitle: String
        let stopTitle: String
        // Ask the Unify tab only if it exists; reading `unify` would create it.
        let loadedUnify = UnifyWorkspace.loaded
        let draft = loadedUnify?.hasActiveDraftWork == true
        let exporting = exportJobs.contains { [.waiting, .rendering].contains($0.status) }
            || loadedUnify?.hasActiveExportWork == true
            || collectionsExporting
            || clipsExporting
            || FinishScreen.loaded?.hasPendingReel == true
            || RecordWorkspace.loaded?.composite.isExporting == true
        if draft && !exporting {
            alert.messageText = "Stop rendering the reel preview and \(quitting ? "quit" : "close this project")?"
            alert.informativeText = "Lutty stops it before \(quitting ? "quitting" : "closing"). Your reel isn’t affected."
            keepTitle = "Keep Rendering"
            stopTitle = quitting ? "Stop and Quit" : "Stop and Close"
        } else if quitting {
            alert.messageText = "Cancel exports and quit?"
            alert.informativeText = (draft ? "Lutty also stops rendering the reel preview. " : "")
                + "Lutty removes its own temporary files. A video already being copied may finish first. "
                + "If anything is left at a destination, Lutty shows where before quitting."
            keepTitle = "Keep Exporting"
            stopTitle = "Cancel Exports and Quit"
        } else {
            alert.messageText = "Cancel exports and close this project?"
            alert.informativeText = "Exports that are still running will be cancelled. "
                + "Finished files are kept."
            keepTitle = "Keep Project Open"
            stopTitle = "Cancel Exports and Close"
        }
        // The safe choice is first, so Return never stops something running.
        let keep = alert.addButton(withTitle: keepTitle)
        alert.addButton(withTitle: stopTitle)
        return alert.runModal(escapeChooses: keep) == .alertSecondButtonReturn
    }

    /// Asks about a project that was never saved, and where to save it, without saving it yet.
    private func askToSaveProject(quitting: Bool, agreement: ProjectCloseAgreement) -> Bool {
        guard let project = projectSession.activeProject, !isCaptureSession,
              projectSession.hasUnsavedScratchProject, !isPracticeProject else { return true }
        let choice = presentUnsavedProjectAlert(displayName: project.displayName, quitting: quitting)
        agreement.choice = choice
        switch choice {
        case .cancel:
            return false
        case .dontSave:
            return true
        case .save:
            agreement.destination = chooseProjectSaveDestination(
                title: "Save Project",
                suggestedName: project.displayName,
                directory: defaultProjectSaveDirectory())
            return agreement.destination != nil
        }
    }

    /// Saves now, while nothing has been stopped, so a full or missing disk is found out before anything is given up.
    private func confirmChangesAreSaved(quitting: Bool, agreement: ProjectCloseAgreement) async -> Bool {
        // A project that is about to be saved somewhere else, or thrown away, says so itself.
        guard agreement.destination == nil, projectDisposal(after: agreement.choice).keepsFiles else { return true }
        let project = projectSession.activeProject
        let isSaved = await (project == nil ? flushLibrary() : flushProject())
        if isSaved { return true }
        agreement.abandonsChanges = confirmLosingUnsavedChanges(to: project?.displayName, quitting: quitting)
        return agreement.abandonsChanges
    }

    private func stopLiveWork(goesOffAir: Bool) async {
        if isRecordingVoiceTake {
            await stopVoiceTakeForClose?()
        }
        guard let live = loadedRecord ?? RecordWorkspace.loaded else { return }
        if goesOffAir, live.stream.isOnAir { live.stream.goOffAir() }
        if live.blocksQuit { await live.finishForQuit() }
    }

    /// Cancels every export and waits until none is writing.
    func cancelExportsAndWait() async {
        await cancelAllExports()
        if collectionsLoaded { await collections.cancelExportAndWait() }
        if clipsLoaded { await clips.cancelExportAndWait() }
        guard let composite = RecordWorkspace.loaded?.composite, composite.isExporting else { return }
        composite.cancelExport()
        // It clears itself once the writer has stopped.
        for _ in 0..<200 where composite.isExporting {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The person chose to lose changes that couldn't be saved, so the failures about them are over.
    private func forgetFailedProjectSaves() {
        succeeded(doing: "save the project")
        succeeded(doing: Self.savingProjectChanges)
        succeeded(doing: Self.savingChanges)
    }

    /// Asks before closing or quitting loses changes that couldn't be saved. Returns `true` to go ahead without them.
    /// Return and Escape both keep them. Without a name the changes are to the library, not to a project.
    func confirmLosingUnsavedChanges(to projectName: String?, quitting: Bool = false) -> Bool {
        let question = LostChangesQuestion(projectName: projectName, quitting: quitting)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = question.title
        alert.informativeText = question.message
        let keep = alert.addButton(withTitle: question.keepTitle)
        keep.keyEquivalent = "\r"
        let lose = alert.addButton(withTitle: question.loseTitle)
        lose.hasDestructiveAction = true
        return alert.runModal(escapeChooses: keep) == .alertSecondButtonReturn
    }

    /// What closing the open project does to its files, given the person's answer to the save question.
    func projectDisposal(after choice: UnsavedProjectChoice?) -> ProjectDisposal {
        guard let project = projectSession.activeProject else { return .keep }
        return ProjectClosePolicy.disposal(
            neverSaved: project.isScratch,
            hasUserChanges: project.hasUserMutations,
            isReadOnly: project.isReadOnly,
            isCaptureSession: isCaptureSession,
            isPractice: isPracticeProject,
            choice: choice,
            dontSave: LuttySettings.shared.choice(DontSaveChoice.self))
    }

    /// Quit-time close used by `ExportAppDelegate` after its own questions: flushes and checkpoints, releases
    /// the lock, and clears the session without Hub presentation work, then does what the person chose with a
    /// project they never saved.
    func closeProjectForQuit(disposal: ProjectDisposal) async {
        guard let closing = projectSession.activeProject else { return }
        if disposal != .removeUntouched {
            _ = await flushProject()
        }
        await settlePendingProjectSaves()
        let store = projectSession.activeLibraryStore
        if saveEnabled {
            await activeLibraryStore.checkpointAndClose()
        }
        projectSession.clearActiveProject()
        // Without a project, saves go to the shared library. Nothing left over from this one may, whatever became of it.
        libraryWrites.reset()
        libraryRevision = 0
        savedLibraryRevision = 0
        await disposeOfUnsavedProject(closing, disposal: disposal, store: store)
    }

    /// Applies `disposal` to a project that was never saved. Its lock must already be released.
    private func disposeOfUnsavedProject(
        _ project: ActiveProject,
        disposal: ProjectDisposal,
        store: LibraryStore?
    ) async {
        guard project.isScratch else { return }
        switch disposal {
        case .keep:
            break
        case .keepToRecover:
            DeclinedProjects.insert(project.manifest.id)
            projectSession.recoveryBannerDismissed = false
            status = "Kept a copy of ‘\(project.displayName)’. Restore it from the Project Hub."
        case .removeUntouched:
            // The files are the last word on whether anything was made.
            if !isCaptureSession, ScratchProjectManager.hasWork(at: project.packageURL) {
                _ = await moveUnsavedProjectToTrash(
                    at: project.packageURL, name: project.displayName, store: store, closedID: project.manifest.id)
            } else {
                ProjectSidecarWriter.shared.close(project.packageURL)
                await ScratchProjectManager.discardScratch(at: project.packageURL, libraryStore: store)
            }
        case .moveToTrash:
            _ = await moveUnsavedProjectToTrash(
                at: project.packageURL, name: project.displayName, store: store, closedID: project.manifest.id)
        }
    }

    /// Cancels saves that haven't started and waits for one that has, so nothing is writing to the open project.
    private func settlePendingProjectSaves() async {
        let sidecarSave = projectSidecarSaveTask
        let libraryWrite = writeLibraryTask
        projectSidecarSaveTask = nil
        writeLibraryTask = nil
        sidecarSave?.cancel()
        libraryWrite?.cancel()
        await sidecarSave?.value
        await libraryWrite?.value
        ProjectSidecarWriter.shared.waitForPendingWrites()
        await libraryWrites.waitForRunningWrite()
    }

    /// The one way an unsaved project goes to the Trash (Move to Trash on the Hub, and Don't Save when closing
    /// or quitting). The project must be closed first. Settles pending saves, closes its library for good and its
    /// file writer until it is opened again, then moves it, so no late save can bring it back. Offers Undo. When the
    /// Trash isn't available, asks before deleting anything. Returns `false` when the project is still where it was.
    /// `closedID` is the project's when it was just closed without saving, so keeping it after all doesn't reopen it at
    /// the next launch.
    @discardableResult
    private func moveUnsavedProjectToTrash(
        at packageURL: URL, name: String, store: LibraryStore?, closedID: UUID? = nil
    ) async -> Bool {
        // Pending saves always belong to the open project, so another project's saves are left alone.
        if projectSession.activeProject == nil { await settlePendingProjectSaves() }
        // Opening the project again, here or after Undo, accepts saves for it again.
        ProjectSidecarWriter.shared.close(packageURL)
        do {
            let trashed = try await ScratchProjectManager.trashScratch(at: packageURL, libraryStore: store)
            succeeded(doing: "move the project to the Trash")
            status = "Moved ‘\(trashed.name)’ to the Trash."
            ProjectUndoNotices.shared.show("Moved ‘\(trashed.name)’ to the Trash", systemImage: "trash") { [weak self] in
                self?.putBackTrashedProject(trashed)
            }
            return true
        } catch ProjectTrashError.trashUnavailable(_) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Delete ‘\(name)’?"
            alert.informativeText = "The Trash isn’t available, so its edits can’t be recovered. "
                + "Your original photos and videos aren’t affected."
            let keepButton = alert.addButton(withTitle: "Keep Project")
            let deleteButton = alert.addButton(withTitle: "Delete")
            deleteButton.hasDestructiveAction = true
            guard alert.runModal(escapeChooses: keepButton) == .alertSecondButtonReturn else {
                if let closedID { DeclinedProjects.insert(closedID) }
                projectSession.recoveryBannerDismissed = false
                return false
            }
            guard await ScratchProjectManager.discardScratch(at: packageURL, libraryStore: store) else {
                if let closedID { DeclinedProjects.insert(closedID) }
                projectSession.recoveryBannerDismissed = false
                presentProjectProblem(FailureText(
                    doing: "delete the project", unaffected: "It is still in the Project Hub.",
                    reason: "Its files couldn’t be removed."))
                return false
            }
            succeeded(doing: "delete the project")
            succeeded(doing: "move the project to the Trash")
            status = "Deleted ‘\(name)’."
            return true
        } catch {
            presentProjectError(error, doing: "move the project to the Trash")
            return false
        }
    }

    private func putBackTrashedProject(_ project: TrashedProject) {
        do {
            try ScratchProjectManager.putBack(project)
            projectSession.recoveryBannerDismissed = false
            succeeded(doing: "put the project back")
            status = "Put ‘\(project.name)’ back."
        } catch {
            presentProjectError(error, doing: "put the project back", unaffected: "It is still in the Trash.")
        }
        Task { @MainActor [weak self] in await self?.refreshProjectHubState() }
    }

    /// Asks whether to keep a project that was never saved, before closing it or quitting.
    func presentUnsavedProjectAlert(displayName: String, quitting: Bool = false) -> UnsavedProjectChoice {
        let question = UnsavedProjectQuestion(
            projectName: displayName, quitting: quitting,
            dontSave: LuttySettings.shared.choice(DontSaveChoice.self))
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question.title
        alert.informativeText = question.message
        alert.addButton(withTitle: "Save…")
        let dontSaveButton = alert.addButton(withTitle: "Don’t Save")
        dontSaveButton.hasDestructiveAction = question.dontSaveIsDestructive
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .dontSave
        default: return .cancel
        }
    }

    /// Deterministic teardown after the final flush: cancels folder, missing-media, Enhance/Analyse,
    /// library-write, and sidecar tasks; pauses every player and stops the folder watcher, Capture
    /// previews, and the Stream virtual display (via Record reset); checkpoints the package or applies `disposal`;
    /// releases the lock; then clears all in-memory project state and refreshes the Hub.
    private func teardownProjectWorkspace(disposal: ProjectDisposal) async {
        guard let closing = projectSession.activeProject else { return }
        let store = projectSession.activeLibraryStore
        await settlePendingProjectSaves()
        folderScan?.cancel()
        folderScan = nil
        folderScanRequest += 1
        requestedFolder = nil
        folderOpening = nil
        missingReconcileTask?.cancel()
        missingReconcileTask = nil
        cancelFolderEnhance()
        cancelFolderAnalyze(stopWatcher: true)
        spatial.stopPreview()
        spatial.cancel()
        spatial.close()
        resetPersonalAutoForProjectSwitch()
        writeLibraryTask?.cancel()
        writeLibraryTask = nil
        stopTransport()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if unifyLoaded {
            unify.resetForProjectSwitch()
        }
        if let recordWorkspace = loadedRecord {
            recordWorkspace.composite.pause()
            recordSetupWatch.closed()
            recordWorkspace.resetForProjectSwitch()
        }
        if frameFinderLoaded {
            frameFinder.cancelAllTasksForTeardown()
            closeFrameFinder()
        }
        if collectionsLoaded {
            collections.resetForProjectSwitch()
        }
        if clipsLoaded {
            clips.resetForProjectSwitch()
        }
        goToTimePresented = false
        shotVolumePopoverPresented = false
        ProjectSidecarWriter.shared.waitForPendingWrites()
        projectSession.lockHandle?.release()
        projectSession.lockHandle = nil
        if saveEnabled, let store {
            await store.checkpointAndClose()
        } else if let store {
            await store.close()
        }
        projectSession.clearActiveProject()
        projectSession.clearError()
        // They were about this project's files, so the next one shouldn't open under them.
        for doing in projectSession.failedActions { succeeded(doing: doing) }
        projectSession.failedActions = []
        select(nil)
        media = []
        clearSelection()
        decisions = [:]
        grade = Grade()
        editHistory = EditHistory(
            limit: LuttySettings.shared.historyMaxEntries,
            coalesceWindow: .milliseconds(LuttySettings.shared.historyCoalesceMs))
        automation.resetGraphUndoStack()
        workflow.lastExport = nil
        lastCommandNotice = nil
        currentFolder = nil
        folderFiles = []
        individuallyAddedFiles = []
        removedMedia = []
        mediaDates = [:]
        missingFiles = sampleMissingFiles
        librarySlice = LibraryFolderSlice()
        libraryWrites.reset()
        libraryGlobal.profileGridOrder = nil
        libraryGlobal.cameraClocks = nil
        profileGridOrderRevision += 1
        cameraClocksDidChange(notifyReel: false)
        loadedLibraryFiles = []
        libraryRevision = 0
        savedLibraryRevision = 0
        workflow.replaceMarks(nil)
        posterCache.clearEntries()
        posters.reset()
        provisionalPosters.removeAll()
        pendingPosters.removeAll()
        resetTextTokenMetadata()
        exportJobs = []
        lastCompletedExportOutputs = []
        lastExportRun = nil
        cancelMissingFolderSearch()
        status = "Open a folder or drop files to start."
        page = .media
        // Last, once nothing in the workspace refers to the project any more.
        await disposeOfUnsavedProject(closing, disposal: disposal, store: store)
        await refreshProjectHubState()
    }

    // MARK: - Sidecar persistence

    /// Names the automatic save of the project's files. It differs from "save the project", which is what the person
    /// asked for, so an autosave that works never puts away a Save that didn't.
    static let savingProjectChanges = "save your changes to the project"

    /// Debounced (400 ms) save of `project.json`, `export.json`, and the active kind sidecar. The values are taken
    /// here and written by `ProjectSidecarWriter` in the background.
    /// Also marks the project as user-mutated, so Unify, Composite, Record, and Batch edits all count
    /// towards the scratch save prompt. Pass `marksChange: false` for details read from the files, which nobody edited.
    func scheduleProjectSidecarSave(marksChange: Bool = true) {
        guard let project = projectSession.activeProject, !project.isReadOnly, !isCaptureSession else { return }
        if marksChange { projectSession.markUserMutation() }
        projectSidecarSaveTask?.cancel()
        projectSidecarSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.canAutosaveProject else { return }
            await self.projectSession.prepareMediaRefs(for: self.media)
            // The project may have closed, or its media may have started being copied in, in the meantime.
            guard !Task.isCancelled, self.canAutosaveProject else { return }
            if self.projectSession.activeProject?.manifest.pendingMoves != nil {
                // With the edits written first, this save leaves nothing to finish. If they can't be, that is said, and
                // the rest is saved all the same.
                _ = await self.flushLibrary()
                guard !Task.isCancelled, self.canAutosaveProject else { return }
                self.updateRelinkedProject()
                return
            }
            self.syncManifestFromWorkspace()
            self.syncProjectExportConfigurationFromWorkspace()
            if let packageURL = self.projectSession.activeProject?.packageURL,
               let sidecars = self.currentProjectSidecars() {
                ProjectSidecarWriter.shared.enqueue(sidecars, to: packageURL) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.projectSession.activeProject?.packageURL == packageURL else { return }
                        self.succeeded(doing: Self.savingProjectChanges)
                    }
                } onFailure: { [weak self] error in
                    Task { @MainActor [weak self] in
                        guard let self, self.projectSession.activeProject?.packageURL == packageURL else { return }
                        self.autosaveFailed(error)
                    }
                }
            }
            if self.projectSidecarSaveTask != nil, !Task.isCancelled {
                self.projectSidecarSaveTask = nil
            }
        }
    }

    private func autosaveFailed(_ error: any Error) {
        // `saveProject` would ask where to keep a project that was never saved, so this repeats the autosave.
        let tryAgain = LuttyRemedy("Try Again", detail: "Saves the project again.") { [weak self] in
            self?.scheduleProjectSidecarSave(marksChange: false)
        }
        presentProjectError(error, doing: Self.savingProjectChanges,
                            unaffected: "Your changes are still open in Lutty.", next: tryAgain)
    }

    /// The autosave after a relink.
    private func updateRelinkedProject() {
        projectSidecarSaveTask = nil
        syncManifestFromWorkspace()
        syncProjectExportConfigurationFromWorkspace()
        do {
            try persistProjectSidecarsNow()
            succeeded(doing: Self.savingProjectChanges)
        } catch {
            autosaveFailed(error)
        }
    }

    /// Save the new scratch project's source identities before it can be recovered or exported again.
    func saveSharedSourceLinks(_ version: SharedVersion) throws {
        projectSession.markUserMutation()
        syncManifestFromWorkspace(sharedVersion: version)
        syncProjectExportConfigurationFromWorkspace()
        try persistProjectSidecarsNow()
    }

    /// Writes the manifest, export configuration, and the active kind's sidecar immediately.
    /// Callers sync the manifest and export configuration from workspace state first.
    private func persistProjectSidecarsNow() throws {
        guard let project = projectSession.activeProject, !project.isReadOnly,
              let sidecars = currentProjectSidecars() else { return }
        try ProjectSidecarWriter.shared.write(sidecars, to: project.packageURL)
        // With the edits written too, nothing names a relinked file by its old path any more.
        guard sidecars.manifest.pendingMoves != nil, !hasDirtyLibrary else { return }
        var manifest = sidecars.manifest
        manifest.pendingMoves = nil
        try ProjectSidecarWriter.shared.writeManifest(manifest, to: project.packageURL)
        projectSession.activeProject?.manifest.pendingMoves = nil
    }

    // MARK: Relinked files

    /// Lists relinked files in the project and writes that, before anything else is changed. If Lutty stops before the
    /// edits, Reel and Composite are saved, opening the project finishes the move. Returns `false`, having said why and
    /// with nothing changed, when it can't be written.
    func saveRelinkedList(_ moves: ProjectPathRemap, doing: String, _ change: (inout ProjectManifest) -> Void) -> Bool {
        guard let project = projectSession.activeProject else { return true }
        syncManifestFromWorkspace()
        guard var manifest = projectSession.activeProject?.manifest else { return true }
        change(&manifest)
        let pending = (manifest.pendingMoves ?? ProjectPathRemap()).followed(by: moves)
        guard pending.isSafeToRepeat else {
            report(FailureText(doing: doing, unaffected: "The project and its saved edits are unchanged.",
                               reason: "The last relink is still being saved. Try again in a moment."))
            return false
        }
        manifest.pendingMoves = pending
        do {
            try ProjectSidecarWriter.shared.writeManifest(manifest, to: project.packageURL)
        } catch {
            report(error, doing: doing, unaffected: "The project and its saved edits are unchanged.")
            return false
        }
        projectSession.activeProject?.manifest = manifest
        return true
    }

    /// Saves everything that names a relinked file, so the project has nothing left to finish.
    func finishSavingRelinkedFiles() {
        scheduleLibraryWrite()
        scheduleProjectSidecarSave()
    }

    /// Whether an autosave may write now. While the project's media is copied in, its files are being rewritten; it
    /// saves again right after.
    private var canAutosaveProject: Bool {
        projectSession.activeProject?.isReadOnly == false && !holdsProjectSidecarSaves
    }

    /// Everything a save writes, as values. Only the open kind's own file is included, and a Reel or Composite kept from
    /// when the project was of that type once its files have been relinked.
    private func currentProjectSidecars() -> ProjectSidecars? {
        guard let project = projectSession.activeProject else { return nil }
        var sidecars = ProjectSidecars(manifest: project.manifest, exportConfiguration: project.exportConfiguration)
        switch project.kind {
        case .reel:
            if unifyLoaded { sidecars.unify = ProjectUnifyState(commit: unify.commit, canvasFollowsMedia: unify.canvasFollowsMedia) }
        case .composite:
            if let recordWorkspace = loadedRecord {
                sidecars.composite = recordWorkspace.composite.project
                sidecars.record = recordWorkspace.snapshotProjectRecordState()
            }
        case .stream:
            if let recordWorkspace = loadedRecord {
                sidecars.record = recordWorkspace.snapshotProjectRecordState()
            }
        case .mediaEdit:
            sidecars.batch = currentProjectBatchState()
        }
        if collectionsLoaded, let saved = collections.sidecarForSave {
            sidecars.collections = saved
        }
        if clipsLoaded, let saved = clips.sidecarForSave {
            sidecars.clips = saved
        }
        if !projectSession.relinks.isEmpty {
            if sidecars.unify == nil, unifyLoaded, !unify.selection.isEmpty {
                sidecars.unify = ProjectUnifyState(commit: unify.commit, canvasFollowsMedia: unify.canvasFollowsMedia)
            }
            if sidecars.composite == nil, let composite = loadedRecord?.composite.project, !composite.sources.isEmpty {
                sidecars.composite = composite
            }
            if sidecars.record == nil, let recordWorkspace = loadedRecord, recordWorkspace.recordStateForRelinkCheck != nil {
                sidecars.record = recordWorkspace.snapshotProjectRecordState()
            }
        }
        return sidecars
    }

    private func currentProjectBatchState() -> ProjectBatchState {
        guard let project = projectSession.activeProject else { return ProjectBatchState() }
        var idByPath: [String: UUID] = [:]
        for ref in project.manifest.mediaItems where !batchSelection.isEmpty {
            idByPath[LibraryPathKey.normalizedFilePath(ref.absolutePath)] = ref.id
        }
        let selectedIDs = batchSelection.compactMap {
            VirtualCopyKey.parts(of: $0.path)?.id ?? idByPath[LibraryPathKey.normalizedFilePath($0.standardizedFileURL.path)]
        }
        return ProjectBatchState(
            selectedMediaIDs: selectedIDs,
            applyKind: projectValue(for: batchApplyKind),
            selectedRecipeID: workflow.selectedBatchRecipeID,
            selectedWorkflowID: automation.batchWorkflowID,
            autoFocusDepth: workflow.batchAutoFocusDepth)
    }

    /// Folds live workspace state (linked folder, media list, view state) back into the manifest,
    /// preserving stable media IDs by normalised path.
    private func syncManifestFromWorkspace(sharedVersion: SharedVersion? = nil) {
        guard var project = projectSession.activeProject else { return }
        var manifest = project.manifest
        manifest.modifiedAt = Date()
        if let folder = currentFolder {
            manifest.linkedFolder = ProjectPathResolver.makeFolderRef(
                for: folder,
                packageURL: project.packageURL,
                includeSubfolders: includeSubfolders)
        }
        let preparedRefs = projectSession.takePreparedMediaRefs()
        // A file that isn't in the tray keeps its entry while it is being added, and while it is missing until the
        // person removes or relinks it: its bookmark and fingerprint are how it is found again.
        let unresolved = projectSession.unresolvedMedia
        let missing = Set(missingFiles.map { LibraryPathKey.normalizedFilePath($0.path) })
        let individual = Set(individuallyAddedFiles.map { LibraryPathKey.normalizedFilePath($0.path) })
        var items = UnresolvedProjectMedia.list(
            existing: manifest.mediaItems,
            present: media.filter { !VirtualCopyKey.isCopy($0.path) },
            isKept: { unresolved.keeps($0) || missing.contains($0) },
            makeRef: {
                preparedRefs[LibraryPathKey.normalizedFilePath($0.path)]
                    ?? ProjectPathResolver.makeMediaRef(for: $0, packageURL: project.packageURL)
            }
        ).map { ref in
            guard ref.addedIndividually != true,
                  individual.contains(LibraryPathKey.normalizedFilePath(ref.absolutePath)) else { return ref }
            var ref = ref
            ref.addedIndividually = true
            return ref
        }
        sharedVersion?.restoreSourceLinks(in: &items)
        manifest.mediaItems = items
        manifest.removedMedia = RemovedProjectMedia.list(removedMedia.map {
            RemovedProjectMedia(path: $0.path, addedIndividually: individuallyAddedFiles.contains($0))
        }, without: items.map(\.absolutePath))
        if !examples.isEmpty {
            manifest.includesExamples = media.contains(where: { examples.contains($0) })
        }
        var viewState = manifest.viewState
        viewState.lastPage = page.automationName
        // The saved selection is restored once the files are in.
        if !unresolved.isLoading {
            viewState.selectedMediaID = selection.flatMap { selected in
                if let id = VirtualCopyKey.parts(of: selected.path)?.id { return id }
                let key = LibraryPathKey.normalizedFilePath(selected.standardizedFileURL.path)
                return items.first(where: { LibraryPathKey.normalizedFilePath($0.absolutePath) == key })?.id
            }
        }
        viewState.mediaSort = mediaSort.rawValue
        viewState.mediaGroup = mediaGroup.rawValue
        viewState.mediaKind = mediaKind.rawValue
        viewState.mediaSearch = mediaSearch.isEmpty ? nil : mediaSearch
        viewState.composeSection = composeSection == .composite ? "composite" : "unify"
        viewState.recordSection = loadedRecord?.section.rawValue
        if collectionsLoaded {
            collections.persistViewState(into: &viewState)
        }
        if clipsLoaded {
            clips.persistViewState(into: &viewState)
        }
        manifest.viewState = viewState
        project.manifest = manifest
        projectSession.keepFolded(project)
    }

    /// True when raw frames of `url` must stay hidden in thumbnails because Hide Participants is on in Composite.
    func hidesRawThumbnail(for url: URL) -> Bool {
        guard let comp = loadedRecord?.composite,
              CompositeRegions.coversRawFile(url, in: comp.project, baseDirectory: comp.baseDirectory) else {
            return false
        }
        if MediaFormats.isStill(url) { return true }
        if activeProject?.kind == .composite {
            return true
        }
        let target = url.standardizedFileURL.path
        let base = comp.baseDirectory
        return comp.project.sources.contains { src in
            !src.isStillImage && CompositeRegions.canonicalFilePath(src.path, relativeTo: base) == target
        } || comp.project.regionStretches.contains { st in
            CompositeRegions.canonicalFilePath(st.sourcePath, relativeTo: base) == target
        }
    }

    /// Why a picture or movie can't be made straight from `url`: Hide Participants covers only what Composite draws.
    func rawPictureUnavailableReason(for url: URL?) -> String? {
        guard let url, hidesRawThumbnail(for: url) else { return nil }
        return "Hide Participants is on, and this uses the recording itself, with nobody covered. Export the Composite instead."
    }

    /// Says why, and returns true, when `url` can't be used on its own.
    func refusesRawPicture(of url: URL?) -> Bool {
        guard let reason = rawPictureUnavailableReason(for: url) else { return false }
        reportWorkflowStatus(reason)
        return true
    }

    /// Writes a ≤480 px poster of the current file (or first media item with one) as `thumbnail.jpg`.
    /// When a Composite project has Hide Participants on, never writes a raw recording poster (and removes any stale one).
    private func saveProjectThumbnail() {
        guard let project = projectSession.activeProject, !project.isReadOnly else { return }
        if project.kind == .composite && loadedRecord?.composite.project.hideIgnoredRegions == true {
            let thumbURL = project.packageURL.appending(path: ProjectPackageLayout.thumbnailFileName)
            try? FileManager.default.removeItem(at: thumbURL)
            return
        }
        let candidates = ([selection].compactMap { $0 } + media).filter { !hidesRawThumbnail(for: $0) }
        let posterImages = posters.images
        guard let image = candidates.lazy.compactMap({ posterImages[$0] }).first else { return }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        let encoding: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        CGImageDestinationAddImage(destination, image, encoding as CFDictionary)
        guard CGImageDestinationFinalize(destination), !data.isEmpty else { return }
        try? ProjectPackageStore.saveThumbnail(data as Data, in: project.packageURL)
    }

    // MARK: - Export configuration sync

    /// Applies a project's `export.json` to the live Export/Batch controls (basic Wave 2 wiring;
    /// Wave 3 expands the unified Export UI around the same model).
    func applyProjectExportConfigurationToWorkspace(_ configuration: ProjectExportConfiguration) {
        let settings = configuration.mediaEdit
        newProjectExportPresetIDs = [:]
        isApplyingSavedExportPreset = true
        defer { isApplyingSavedExportPreset = false }
        exportFramingIsAutomatic = false
        exportScope = switch settings.scope {
        case .current: .current
        case .selected: .selected
        case .shown: .filtered
        case .picked: .picked
        }
        batchExportMode = switch settings.mode {
        case .presets: .files
        case .carousel: .carousel
        case .exportSet: .exportSet
        }
        // A saved preset falls back to the built-in one it was made from, not to the last project's.
        func target(for presetID: String) -> ExportTarget? {
            ExportTarget(rawValue: UserExportPresetStore.shared.preset(id: presetID)?.basePreset ?? presetID)
        }
        lastPhotoExportTarget = target(for: settings.photoPresetID) ?? .original
        lastVideoExportTarget = target(for: settings.videoPresetID) ?? .original
        batchPhotoPresetID = settings.photoPresetID
        batchVideoPresetID = settings.videoPresetID
        if settings.activePresetID.hasPrefix(UserExportPreset.idPrefix) {
            selectedUserExportPresetID = settings.activePresetID
            if let saved = selectedUserExportPreset {
                exportMediaMode = saved.mediaKind
                if let base = ExportTarget(rawValue: saved.basePreset) {
                    exportTarget = base
                }
            }
        } else if let active = ExportTarget(rawValue: settings.activePresetID) {
            selectedUserExportPresetID = nil
            exportTarget = active
            if active.supports(.photo) && !active.supports(.video) {
                exportMediaMode = .photo
            } else if active.supports(.video) && !active.supports(.photo) {
                exportMediaMode = .video
            }
        }
        selectedExportSetID = settings.selectedExportSetID
        exportSetChosenDespiteMediaKind = false
        batchExportSetID = settings.selectedExportSetID
        exportAspect = ExportAspect(rawValue: settings.aspect) ?? .keep
        exportFill = ProductionExport.FillMode(rawValue: settings.fillMode) ?? .color
        exportIncludeMetadata = settings.includeMetadata
        batchPhotoIncludeMetadata = settings.includeMetadata
        exportLocation = !settings.stripGPS
        batchCarouselOptions.includeLocation = !settings.stripGPS
        exportDPI = settings.dpi
        batchPhotoDPI = settings.dpi
        if let frame = CarouselFrame(rawValue: settings.carouselFrame) {
            batchCarouselOptions.frame = frame
        } else if settings.carouselFrame == "Feed 4:5" {
            batchCarouselOptions.frame = .feed4x5
        }
        batchCarouselUseGridOrder = settings.carouselUseGridOrder
        exportWriteCaptionSidecar = settings.writeCaptionSidecar
        exportReelCover = settings.exportReelCover
        switch configuration.destination {
        case .projectExportsFolder, .besideSource:
            exportDirectory = nil
        case .customFolder(let folderRef):
            if let packageURL = projectSession.activeProject?.packageURL,
               let resolved = ProjectPathResolver.resolve(folderRef: folderRef, packageURL: packageURL).url {
                exportDirectory = resolved
            } else {
                exportDirectory = URL(fileURLWithPath: folderRef.absolutePath, isDirectory: true)
            }
        }
    }

    /// Folds the live Export/Batch controls back into the active project's `export.json` model.
    func syncProjectExportConfigurationFromWorkspace() {
        guard var project = projectSession.activeProject else { return }
        var configuration = project.exportConfiguration
        configuration.mediaEdit.scope = switch ownExportScope {
        case .current: .current
        case .selected: .selected
        case .filtered: .shown
        case .picked: .picked
        }
        configuration.mediaEdit.mode = switch batchExportMode {
        case .files: .presets
        case .exportSet: .exportSet
        case .carousel: .carousel
        }
        configuration.mediaEdit.photoPresetID = batchPhotoPresetID
        configuration.mediaEdit.videoPresetID = batchVideoPresetID
        configuration.mediaEdit.activePresetID = activeExportPresetID
        configuration.mediaEdit.selectedExportSetID = selectedExportSetID ?? batchExportSetID
        configuration.mediaEdit.aspect = exportAspect.rawValue
        configuration.mediaEdit.fillMode = exportFill.rawValue
        configuration.mediaEdit.includeMetadata = exportIncludeMetadata
        configuration.mediaEdit.stripGPS = !exportLocation
        configuration.mediaEdit.dpi = exportDPI ?? batchPhotoDPI
        configuration.mediaEdit.carouselFrame = batchCarouselOptions.frame.rawValue
        configuration.mediaEdit.carouselUseGridOrder = batchCarouselUseGridOrder
        configuration.mediaEdit.writeCaptionSidecar = exportWriteCaptionSidecar
        configuration.mediaEdit.exportReelCover = exportReelCover
        if let directory = exportDirectory {
            configuration.destination = .customFolder(ProjectPathResolver.makeFolderRef(
                for: directory, packageURL: project.packageURL))
        } else if case .customFolder = configuration.destination {
            configuration.destination = .projectExportsFolder
        }
        project.exportConfiguration = configuration
        projectSession.keepFolded(project)
    }

    /// Primary Export action for the active project's kind, delegating to the unified project export pipeline.
    func exportProject() {
        guard let project = projectSession.activeProject else {
            status = "Open or create a project before exporting."
            return
        }
        if project.kind == .stream {
            page = .record
            record.section = .stream
            if !record.stream.isOnAir {
                record.stream.goOnAir()
            }
            return
        }
        exportCurrentProject()
    }

    // MARK: - Hub actions

    /// Reopens a recoverable scratch project from the Project Hub.
    func restoreScratchProject(_ summary: ScratchProjectSummary) async {
        await openProject(at: summary.packageURL)
    }

    /// Moves an unsaved project from the Project Hub to the Trash, with Undo.
    func trashScratchProject(_ summary: ScratchProjectSummary) async {
        guard !projectSession.isTransitioning else { return }
        if projectSession.activeProject?.packageURL == summary.packageURL {
            presentProjectProblem(FailureText(doing: "move the project to the Trash", reason: "Close it first."))
            return
        }
        let store = LibraryStore(
            file: summary.packageURL.appending(path: ProjectPackageLayout.editsDatabaseFileName))
        await moveUnsavedProjectToTrash(at: summary.packageURL, name: summary.name, store: store)
        await refreshProjectHubState()
    }

    /// Shows Project Settings for the active project (Wave 3 provides the sheet UI).
    func presentProjectSettings() {
        guard projectSession.hasActiveProject else { return }
        projectSession.showingProjectSettings = true
    }

    /// `New Project…`: closes the current project (asking about unsaved scratch work) back to the Hub.
    func presentNewProjectHub() {
        Task { @MainActor [weak self] in
            _ = await self?.closeCurrentProject(confirmUnsaved: true)
        }
    }

    /// Clears the recent projects list.
    func clearRecentProjects() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await RecentProjectsStore.shared.clear()
                succeeded(doing: "clear the recent projects")
                await refreshProjectHubState()
            } catch {
                presentProjectError(error, doing: "clear the recent projects")
            }
        }
    }

    // MARK: - Drafts

    /// Moves a draft into the projects folder, removes `draft.json`, adds it to recent projects, and offers Undo.
    func keepDraft(_ draft: ProjectDraftSummary) async {
        await runDraftAction(doing: "keep the draft", expectedURL: draft.packageURL, unaffected: "The draft is still in Drafts.") {
            let kept = try await Task.detached(priority: .userInitiated) { try await ProjectDraftStore.keep(at: draft.packageURL) }.value
            succeeded(doing: "keep the draft")
            let keptFile = kept.destinationURL.deletingPathExtension().lastPathComponent
            status = kept.renamedForCollision ? "Kept ‘\(kept.name)’ as ‘\(keptFile)’." : "Kept ‘\(kept.name)’."
            ProjectUndoNotices.shared.show("Kept ‘\(kept.name)’", systemImage: "checkmark.circle") { [weak self] in
                self?.putDraftBack(name: kept.name, at: kept.destinationURL, unaffected: "It is still in your projects folder.") {
                    _ = try await ProjectDraftStore.undoKeep(kept)
                }
            }
        }
    }

    /// Moves a draft to the Trash (never deletes permanently), confirming first if it holds media inside the package.
    func discardDraft(_ draft: ProjectDraftSummary) async {
        let packageURL = draft.packageURL
        let (contained, isLocked) = await Task.detached(priority: .userInitiated) {
            (ProjectDraftStore.containedMediaPaths(in: packageURL), ProjectPackageStore.isLockedExclusively(at: packageURL))
        }.value
        var confirmed = false
        if !contained.isEmpty && !isLocked {
            let count = contained.count
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Discard ‘\(draft.name)’?"
            alert.informativeText = "This draft holds \(count) media \(count == 1 ? "file" : "files") inside the package, "
                + "which may be the only copy. Moving it to the Trash moves \(count == 1 ? "that copy" : "those copies") too. "
                + "Original photos and videos outside the package aren’t affected. You can undo this or put the draft back from the Trash."
            let cancelButton = alert.addButton(withTitle: "Cancel")
            let discardButton = alert.addButton(withTitle: "Move to Trash")
            discardButton.hasDestructiveAction = true
            guard alert.runModal(escapeChooses: cancelButton) == .alertSecondButtonReturn else { return }
            confirmed = true
        }
        let allowMedia = confirmed
        await runDraftAction(doing: "discard the draft", expectedURL: packageURL, unaffected: "The draft is still in Drafts.") {
            let discarded = try await Task.detached(priority: .userInitiated) {
                try await ProjectDraftStore.discard(at: packageURL, allowContainedMedia: allowMedia)
            }.value
            succeeded(doing: "discard the draft")
            status = "Moved ‘\(discarded.name)’ to the Trash."
            ProjectUndoNotices.shared.show("Moved ‘\(discarded.name)’ to the Trash", systemImage: "trash") { [weak self] in
                self?.putDraftBack(name: discarded.name, at: discarded.trashURL, unaffected: "It is still in the Trash.") {
                    _ = try await ProjectDraftStore.undoDiscard(discarded)
                }
            }
        }
    }

    private func putDraftBack(name: String, at expectedURL: URL, unaffected: String,
                              restore: @escaping @Sendable () async throws -> Void) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await runDraftAction(doing: "put the draft back", expectedURL: expectedURL, unaffected: unaffected) {
                try await Task.detached(priority: .userInitiated) { try await restore() }.value
                succeeded(doing: "put the draft back")
                status = "Put ‘\(name)’ back in Drafts."
            }
        }
    }

    private func runDraftAction(doing: String, expectedURL: URL, unaffected: String,
                                _ action: @MainActor () async throws -> Void) async {
        await withProjectTransition {
            do {
                try await action()
            } catch {
                let stillThere = await Task.detached(priority: .userInitiated) { FileStatIdentity.stat(at: expectedURL) != nil }.value
                presentProjectError(error, doing: doing, unaffected: stillThere ? unaffected : nil)
            }
            await refreshProjectHubState()
        }
    }

    private func presentProjectError(_ error: any Error, doing: String, unaffected: String? = nil,
                                     next: LuttyRemedy? = nil) {
        guard !FailureText.isCancellation(error) else { return }
        presentProjectProblem(FailureText(doing: doing, unaffected: unaffected, error: error), next: next)
    }

    /// Shows a project failure where the person is: in the status bar while a project is open, and on the Project Hub
    /// or in Project Settings, which hide that bar.
    private func presentProjectProblem(_ failure: FailureText, next: LuttyRemedy? = nil) {
        let isOpen = projectSession.activeProject != nil
        if isOpen {
            projectSession.failedActions.insert(failure.doing)
            report(failure, next: next)
        } else {
            jobs.recordProblem(failure)
        }
        if !isOpen || projectSession.showingProjectSettings { projectSession.showError(failure.text, doing: failure.doing) }
    }
}
