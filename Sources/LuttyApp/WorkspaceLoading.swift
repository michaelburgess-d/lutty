import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import LuttyFoundation
import SwiftUI
import UniformTypeIdentifiers
import LuttyGeneration
import LuttyProject

/// Opening media: restoring the library and examples, folders, drops, imports,
/// selection and decoding stills and video for the viewer.
@MainActor
extension Workspace {
    /// Directory containing installed examples and styles, with an explicit `--samples` override.
    var samplePackDirectory: URL? {
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--samples"), arguments.indices.contains(index + 1) {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        return SamplePack.directory(for: Bundle.main.bundleURL)
    }

    /// True when sample media folders exist on disk and can be loaded on demand (`IDEAS #3`).
    var hasBundledExamples: Bool {
        guard let samples = samplePackDirectory else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: samples.appending(path: "Media").path)
            || fm.fileExists(atPath: samples.appending(path: "Extra").path)
    }

    /// Initial app launch bootstrap: restores library state and sample looks, then routes to a project
    /// (`routeStartupProject` in `WorkspaceProject.swift`: `--project`, `--capture-hub`, an automatic
    /// scratch project for capture/CLI/tutorial launches, the opt-in reopen-last-project, or the clean
    /// Project Hub) without auto-populating sample media on normal interactive launch (`IDEAS #3`).
    /// Explicit capture, CLI, tutorial, `--examples`, and `--samples` launch paths still load examples.
    func loadStartup() async {
        let arguments = CommandLine.arguments
        let autoLoadExamples = arguments.contains("--capture-receipt")
            || arguments.contains("--capture-tutorial")
            || arguments.contains("--tutorial")
            || arguments.contains("--examples")
            || arguments.contains("--samples")
        await performStartup(loadBundledExampleMedia: autoLoadExamples)
    }

    /// Loads sample photos and videos on demand (or runs full startup including examples
    /// when invoked directly before startup completes, e.g. from tests or scripts) (`IDEAS #3`).
    func loadExamples() async {
        if !loadedExamples {
            await performStartup(loadBundledExampleMedia: true)
            return
        }
        if let loadExamplesTask {
            await loadExamplesTask.value
            return
        }
        let task = Task {
            await loadBundledExamplesIfNeeded()
        }
        loadExamplesTask = task
        await task.value
        loadExamplesTask = nil
    }

    private func performStartup(loadBundledExampleMedia: Bool) async {
        guard !loadedExamples else { return }
        if let loadExamplesTask {
            await loadExamplesTask.value
            if loadBundledExampleMedia {
                await loadBundledExamplesIfNeeded()
            }
            return
        }
        let task = Task {
            await restoreLibraryAndExamples(loadBundledExampleMedia: loadBundledExampleMedia)
            installKeyboardControls()
            observeStyleFiles()
            loadedExamples = true
        }
        loadExamplesTask = task
        await task.value
        loadExamplesTask = nil
    }

    /// Scans the bundled `Media` and `Extra` sample folders recursively off or on the main actor.
    nonisolated static func scanBundledSamplesDirectory(_ samplesDirectory: URL) -> [URL] {
        let exampleFolders = [
            samplesDirectory.appending(path: "Media"),
            samplesDirectory.appending(path: "Extra"),
        ]
        return exampleFolders.flatMap { (try? MediaFiles.scan($0, recursive: true)) ?? [] }
    }

    /// Ensures sample media are discovered in `examples` and sample looks are loaded.
    func ensureBundledExampleSamplesLoaded() {
        guard examples.isEmpty,
              let samplesDir = samplePackDirectory,
              FileManager.default.fileExists(atPath: samplesDir.path) else {
            return
        }
        examples = Self.scanBundledSamplesDirectory(samplesDir)
        let looksDir = samplesDir.appending(path: "Looks")
        if FileManager.default.fileExists(atPath: looksDir.path) {
            add([looksDir], styleOnly: true)
        }
    }

    /// Prepares samples, layout regions, and batch export mode required by `guide`.
    func prepareTutorialLayoutAndSamples(
        for guide: TutorialGuide,
        clearSelectionOnSelectStep: Bool
    ) -> [URL] {
        ensureBundledExampleSamplesLoaded()
        if collectionsLoaded { collections.close() }
        if clipsLoaded { clips.close() }
        setCullMode(false)
        let names = Set(guide.steps.filter { $0.action.kind != .example }.flatMap(\.samples))
        let samples = examples.filter { names.contains($0.deletingPathExtension().lastPathComponent) }
        let kinds = Set(guide.steps.map(\.action.kind))
        // Copy for WhatsApp takes the whole selection, so one left from an earlier guide would be copied instead.
        if clearSelectionOnSelectStep, kinds.contains(.select) || kinds.contains(.copyForWhatsApp) { clearSelection() }
        // Select, Add and Copy for WhatsApp steps mark the media selector, so a hidden one shows.
        // Steps whose control is in the inspector need it on screen, so a hidden inspector shows. Split at Playhead and
        // the ruler are in the lanes, so collapsed lanes expand. One layout change.
        let inspectorSteps = guide.steps.contains(where: { $0.target?.area == .inspector })
        changeLayout { layout in
            if kinds.contains(.select) || kinds.contains(.reelAdd) || kinds.contains(.reelSwap) || kinds.contains(.copyForWhatsApp) {
                layout.setShown(true, .selector)
            }
            if inspectorSteps { layout.setShown(true, .inspector) }
            if kinds.contains(.split) || kinds.contains(.speed) || kinds.contains(.freeze)
                || kinds.contains(.trimStart) || kinds.contains(.trimEnd) || kinds.contains(.reelCover)
                || kinds.contains(.reelReorder) { layout.setShown(true, .lanes) }
        }
        if !kinds.contains(.exportScope) && !kinds.contains(.select) && !kinds.contains(.batchExport) {
            exportScope = .current
        }
        if kinds.contains(.batchPreset) || kinds.contains(.batchExport) || kinds.contains(.preset) {
            batchExportMode = .files
        }
        if kinds.contains(.exportCarousel) {
            exportScope = .selected
            batchExportMode = .files
            carouselDeliveryModeOverride = nil
            batchTargetScope = .selected
            batchMatchSubMode = .colour
            if isPracticeProject {
                if stashedTutorialCarouselExport == nil {
                    stashedTutorialCarouselExport = (batchCarouselOptions, exportLocation)
                }
                batchCarouselOptions = CarouselBatchOptions()
                exportLocation = false
            }
        }
        if kinds.contains(.reelReorder), unifyLoaded, isPracticeProject || unify.selection.isEmpty {
            unify.options.order = .given
        }
        return samples
    }

    private func loadBundledExamplesIfNeeded() async {
        guard let samples = samplePackDirectory,
              FileManager.default.fileExists(atPath: samples.path) else { return }
        let looksDirectory = samples.appending(path: "Looks")
        let hasLooks = FileManager.default.fileExists(atPath: looksDirectory.path)
        if examples.isEmpty {
            examples = await Task.detached(priority: .utility) {
                Self.scanBundledSamplesDirectory(samples)
            }.value
        }
        let missingExamples = examples.filter { !media.contains($0) }
        var toAdd: [URL] = []
        if hasLooks { toAdd.append(looksDirectory) }
        toAdd.append(contentsOf: missingExamples)
        if !toAdd.isEmpty {
            await addAndWait(toAdd)
        }
        if selection == nil, let first = examples.first(where: { media.contains($0) }) {
            select(first)
        }
    }

    private func restoreLibraryAndExamples(loadBundledExampleMedia: Bool) async {
        let arguments = CommandLine.arguments
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        captureReceipt = value("--capture-receipt").map { URL(fileURLWithPath: $0) }
        captureContent = value("--capture-content").map { URL(fileURLWithPath: $0) }
        captureTargetTime = value("--capture-time").flatMap(Double.init)
        let samples = samplePackDirectory
        if captureReceipt == nil {
            let start = LaunchProfile.begin()
            await loadLibrary(samplesDirectory: samples)
            LaunchProfile.end("launch.library", since: start)
        } else {
            libraryMarksLoaded = true
        }
        if let pageName = value("--capture-page"),
           let requestedPage = Page.allCases.first(where: { $0.automationName == pageName || $0.rawValue.lowercased() == pageName }) {
            page = requestedPage
        }
        if page == .record,
           let sectionName = value("--capture-section"),
           let section = RecordSection(rawValue: sectionName.lowercased()) {
            record.section = section
        }
        let routeStart = LaunchProfile.begin()
        await routeStartupProject(loadBundledExampleMedia: loadBundledExampleMedia)
        LaunchProfile.end("launch.project", since: routeStart)
        let samplesStart = LaunchProfile.begin()
        if let samples, FileManager.default.fileExists(atPath: samples.path) {
            let looksDirectory = samples.appending(path: "Looks")
            let hasLooks = FileManager.default.fileExists(atPath: looksDirectory.path)
            if loadBundledExampleMedia {
                examples = await Task.detached(priority: .utility) {
                    Self.scanBundledSamplesDirectory(samples)
                }.value
                await addAndWait((hasLooks ? [looksDirectory] : []) + examples)
            } else if hasLooks {
                await addAndWait([looksDirectory], styleOnly: true)
                if media.isEmpty {
                    status = "Open a folder or drop files to start."
                }
            }
        }
        LaunchProfile.end("launch.samples", since: samplesStart)
        if let filePath = value("--capture-file") {
            let file = URL(fileURLWithPath: filePath).standardizedFileURL
            if !media.contains(file) { await addAndWait([file]) }
            if media.contains(file) { select(file) }
        }
        if let lookPath = value("--capture-look") {
            let file = URL(fileURLWithPath: lookPath).standardizedFileURL
            if let look = try? await Cube.load(file: file) {
                if !importedLooks.contains(file) {
                    looks.append(look)
                    importedLooks.insert(file)
                }
                grade.look = looks.first { $0.title == look.title } ?? look
            }
        }
        if isCaptureSession && selection != nil {
            if arguments.contains("--capture-preview-fullscreen") { previewMode = .fullscreen }
            if arguments.contains("--capture-cleanup") { openCleanup(at: captureTargetTime ?? 0) }
            if let preset = value("--capture-text-preset").flatMap(TextPreset.init(rawValue:)) {
                addTextOverlay(preset)
            }
        }
        if isCaptureSession, let mode = value("--capture-generation-mode").flatMap(GenerationKind.init(rawValue:)) {
            // Capture shows the mode without changing the saved preference.
            generation.selectMode(mode, persist: false)
            if value("--capture-file") != nil { generation.clearJobPreview() }
        }
        let explicitURLs = Self.explicitLaunchURLs(from: arguments)
        if !explicitURLs.isEmpty {
            _ = dropFiles(explicitURLs)
        }

        if let name = value("--capture-tutorial") ?? value("--tutorial"), let guide = TutorialGuide(rawValue: name) {
            await beginIsolatedTutorial(guide)
            if tutorials.run != nil {
                page = .help
            }
        }
    }

    /// Saves the active tab into `libraryGlobal.page`. Ignored during captures or before startup finishes.
    func recordLastUsedPage(_ next: Page) {
        guard !isCaptureSession, saveEnabled, loadedExamples else { return }
        let pageName = next.automationName
        guard libraryGlobal.page != pageName else { return }
        libraryGlobal.page = pageName
        pendingLibraryMutations.page = .some(pageName)
        scheduleLibraryWrite()
    }

    /// Extracts explicit file or folder paths passed on the command line (Finder/CLI launch), ignoring flags and
    /// macOS launch arguments (`-psn_*`, `-NS*`, `-Apple*`).
    static func explicitLaunchURLs(from arguments: [String]) -> [URL] {
        let valueFlags: Set<String> = [
            "--samples", "--capture-receipt", "--capture-content", "--capture-time", "--capture-page",
            "--capture-section", "--capture-file", "--capture-look", "--capture-text-preset",
            "--capture-generation-mode", "--capture-tutorial", "--tutorial", "--capture-side",
            "--profile", "--profile-out", "--project", "--project-kind",
        ]
        var urls: [URL] = []
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            if valueFlags.contains(arg) {
                index += 2
                continue
            }
            if arg.hasPrefix("-") {
                // macOS defaults flags like -NSDocumentRevisionsDebugMode YES take a trailing value.
                if (arg.hasPrefix("-NS") || arg.hasPrefix("-Apple")),
                   index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            let url = URL(fileURLWithPath: arg).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                urls.append(url)
            }
            index += 1
        }
        return urls
    }

    /// Starts a guided tutorial. Batch, Workflows and Unify work on several samples, which have to be in the library
    /// for the tray's media selector and the selection to reach them. The samples their selection steps name are added
    /// first, and a library filter that would hide one is cleared. Single-file steps still open their example from
    /// Media, so a sample named only by an `example` step is not added.
    func beginTutorial(_ guide: TutorialGuide) {
        // The steps say "Apply to 2" and "Export 2": an earlier selection must not be edited or exported with the
        // samples.
        let samples = prepareTutorialLayoutAndSamples(for: guide, clearSelectionOnSelectStep: true)
        if guide.steps.contains(where: { $0.action.kind == .record }) {
            // Pause any active recording before `onRunBegan` → `beginTutorialWorkflowDraft()` stashes the user's open workflow intact.
            pauseWorkflowRecording()
        }
        tutorials.begin(guide)
        guard !samples.isEmpty else { return }
        let missing = samples.filter { !media.contains($0) }
        // The first command-click selects the file on screen too, so a tutorial that starts by selecting its samples
        // starts with one of them on screen.
        let kinds = Set(guide.steps.map(\.action.kind))
        let first = kinds.contains(.select) && !kinds.contains(.example) ? samples.first : nil
        if !missing.isEmpty {
            add(missing, preservingOrder: true, completion: { [weak self] in if let first { self?.select(first) } })
        } else if let first {
            select(first)
        }
        if libraryFiltersActive { clearLibraryFilters() }
    }

    /// Cancels the running tutorial and returns to Help. A recording the tutorial started on its sample is paused,
    /// so later edits are not recorded unnoticed.
    func cancelTutorial() {
        let source = tutorials.run?.source
        let records = tutorials.run?.guide.steps.contains { $0.action.kind == .record } == true
        tutorials.cancel()
        cancelCrop()
        if records, let source, automation.recordingAsset == source { pauseWorkflowRecording() }
        page = .help
    }

    func openExample(_ url: URL) {
        if !media.contains(url) {
            add([url], completion: { [weak self] in
                self?.select(url)
            })
        } else {
            select(url)
        }
    }

    func openFolder() {
        if !hasActiveProject {
            openFolderAsProject(kind: projectSession.selectedHubKind)
            return
        }
        if let url = FileDialogService.chooseFolder() { openFolder(url) }
    }

    /// Opening a folder. It takes the place of one still being read, which starts again if this one can't be read.
    final class FolderOpening {
        let folder: URL
        let opensProject: Bool
        let completion: (() -> Void)?
        let interrupted: FolderOpening?

        init(folder: URL, opensProject: Bool, completion: (() -> Void)?, interrupted: FolderOpening?) {
            self.folder = folder
            self.opensProject = opensProject
            self.completion = completion
            self.interrupted = interrupted
        }
    }

    /// - Parameter opensProject: this is a project's own folder, read while the project opens. Its other files are then
    ///   added by `completion`, in their own order.
    func openFolder(_ url: URL, opensProject: Bool = false, completion: (() -> Void)? = nil) {
        openFolder(url, opensProject: opensProject, completion: completion, interrupted: nil)
    }

    private func openFolder(_ url: URL, opensProject: Bool, completion: (() -> Void)?, interrupted: FolderOpening?) {
        if !hasActiveProject {
            let kind = projectSession.selectedHubKind
            Task { @MainActor [weak self] in
                await self?.openFolderAsProject(url, kind: kind)
                completion?()
            }
            return
        }
        if cropDraftNeedsConfirmation {
            leaveCropOrConfirm { [weak self] in
                self?.openFolder(url, opensProject: opensProject, completion: completion, interrupted: interrupted)
            }
            return
        }
        folderScan?.cancel()
        missingReconcileTask?.cancel()
        missingReconcileTask = nil
        // A run for the previous scan never commits; the new scan's completion checks the folder again.
        cancelFolderEnhance()
        cancelFolderAnalyze(stopWatcher: true)
        folderScanRequest += 1
        let revision = folderScanRequest
        let folder = url.standardizedFileURL
        let recursive = includeSubfolders
        requestedFolder = folder
        // Reading the same folder again takes the first try's place, so only what that one interrupted is left to go
        // back to.
        let current = folderOpening
        let opening = FolderOpening(
            folder: folder, opensProject: opensProject, completion: completion,
            interrupted: interrupted ?? (current?.folder == folder ? current?.interrupted : current))
        folderOpening = opening
        // The project's own folder isn't being read any more, so nothing should go on waiting for it.
        if !opensProject { projectSession.finishInitialMediaLoad() }
        let scan = Task.detached(priority: .utility) {
            let files = try MediaFiles.scan(folder, recursive: recursive)
            try Task.checkCancellation()
            let extensions = Cube.supportedExtensions.subtracting(["png"])
            let styles = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)
                .filter { extensions.contains($0.pathExtension.lowercased()) }
            var dates: [URL: Date] = [:]
            for file in files {
                try Task.checkCancellation()
                dates[file] = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            try Task.checkCancellation()
            let ordered = (files + styles).sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            return (urls: ordered, dates: dates)
        }
        folderScan = scan
        Task { [weak self] in
            do {
                let found = try await scan.value
                guard let self, self.folderScanRequest == revision else { return }
                let foundMedia = found.urls.filter { GradeEngine.isStill($0) || GradeEngine.isVideo($0) }
                var preparedSlice: PreparedFolderLibrarySlice?
                var loose: [URL] = []
                // Files added while the edits are read have to stay as well, with their edits.
                repeat {
                    while let adding = self.styleImportTask {
                        await adding.value
                        guard self.folderScanRequest == revision else { return }
                    }
                    loose = self.looseFiles(opening: folder, recursive: recursive, includingWaiting: !opensProject)
                    if self.saveEnabled {
                        preparedSlice = await self.fetchLibrarySlice(
                            forFolder: folder,
                            recursive: recursive,
                            foundMedia: foundMedia,
                            keeping: loose,
                            revision: revision
                        )
                        guard self.folderScanRequest == revision else { return }
                        // Shown without their edits, files would look unedited, and the next save would keep them so.
                        if preparedSlice == nil, self.libraryRecoveryMessage == nil {
                            throw LuttyError.message("The saved edits for its files couldn’t be read.")
                        }
                    }
                } while self.styleImportTask != nil
                    || self.looseFiles(opening: folder, recursive: recursive, includingWaiting: !opensProject) != loose
                var dates = found.dates
                for file in loose { dates[file] = self.mediaDates[file] }
                let slice = preparedSlice
                self.addFiles(found.urls + loose, replaceMedia: true, preservingOrder: true, mediaDates: dates,
                              isCurrent: { [weak self] in self?.folderScanRequest == revision },
                              prepareMedia: { [self] in
                    if let slice {
                        installPreparedFolderLibrarySlice(slice)
                    } else {
                        missingFiles = missingIncludingUnresolved(sampleMissingFiles)
                    }
                    currentFolder = folder
                    projectSession.unresolvedMedia.folderOpened(folder)
                    folderFiles = Set(foundMedia.map(\.standardizedFileURL))
                    // UX-034: opening a user folder hides bundled examples unless the user explicitly toggled them.
                    setShowExamplesDefault(false)
                    recentFolders.removeAll { $0 == folder }
                    recentFolders.insert(folder, at: 0)
                    recentFolders = Array(recentFolders.prefix(LuttySettings.shared.recentFoldersLimit))
                    saveRecentFolder(folder)
                    mediaDates = [:]
                    posterCache.clearEntries()
                    posters.reset()
                    provisionalPosters.removeAll()
                    resetTextTokenMetadata()
                }, completion: { [self] in
                    succeeded(doing: "open the folder")
                    if !opensProject, projectSession.unresolvedMedia.isLoading {
                        projectSession.unresolvedMedia.finishLoading(present: media)
                        missingFiles = missingIncludingUnresolved(missingFiles)
                    }
                    folderScan = nil
                    requestedFolder = nil
                    folderOpening = nil
                    // UX-095 / O-16: apply capture-date folder defaults (Captured / Day vs Name / None)
                    // once metadata loads, preserving any explicit per-folder choice.
                    let folderKey = folder.standardizedFileURL
                    if mediaCatalog.folderOrderMemory[folderKey] != nil {
                        pendingFolderDefaultOrderFor = nil
                        applyFolderDefaultOrderIfNeeded()
                    } else if !mediaCatalog.hasAppliedFolderDefault(folderKey), !media.isEmpty {
                        pendingFolderDefaultOrderFor = folderKey
                        if mediaCatalog.phase == .finished {
                            pendingFolderDefaultOrderFor = nil
                            applyFolderDefaultOrderIfNeeded()
                        } else if mediaCatalog.phase == .idle {
                            var seen = Set<URL>()
                            let files = (media + examples).filter { seen.insert($0).inserted }
                            mediaCatalog.refresh(files, needed: true, retryFailed: false, folder: folder)
                        }
                    } else {
                        pendingFolderDefaultOrderFor = nil
                    }
                    scheduleFolderEnhance()
                    scheduleFolderAnalyze()
                    updateFolderWatcher()
                    if saveEnabled {
                        scheduleFolderMissingReconciliation(
                            in: folder,
                            recursive: recursive,
                            presentFiles: Set(media),
                            revision: revision
                        )
                    }
                    completion?()
                })
            } catch {
                guard let self, self.folderScanRequest == revision else { return }
                self.folderScan = nil
                self.requestedFolder = nil
                self.folderOpening = nil
                self.report(error, doing: "open the folder", unaffected: "The library still shows what it did before.")
                self.updateFolderWatcher()
                completion?()
                if let before = opening.interrupted {
                    self.openFolder(before.folder, opensProject: before.opensProject, completion: before.completion,
                                    interrupted: before.interrupted)
                }
            }
        }
    }

    /// The files in the tray that opening `folder` must leave there: those it didn't bring, or the folder it replaces.
    /// `includingWaiting` adds the project's files that were still on their way when an earlier scan was replaced by
    /// this one.
    private func looseFiles(opening folder: URL, recursive: Bool, includingWaiting: Bool) -> [URL] {
        let tray = media.filter { !VirtualCopyKey.isCopy($0.path) }
            + (includingWaiting ? projectSession.unresolvedMedia.loadingURLs : [])
        let previous = currentFolder ?? projectSession.unresolvedMedia.folderURL
        // Scanning the same folder again only brings its own files up to date.
        if let previous, LibraryPathKey.normalizedFolderPath(previous.path) == LibraryPathKey.normalizedFolderPath(folder.path) {
            return LinkedFolderMedia.looseFiles(
                in: tray, foundBefore: folderFiles.subtracting(individuallyAddedFiles), folder: folder,
                recursive: recursive)
        }
        return LinkedFolderMedia.filesToKeep(
            in: tray, addedIndividually: individuallyAddedFiles, foundBefore: folderFiles, previous: previous,
            recursive: recursive, examples: Set(examples))
    }

    func rescanFolder() {
        if let folder = requestedFolder ?? currentFolder { openFolder(folder) }
    }

    func dropFiles(_ urls: [URL]) -> Bool {
        originalLocationNotices.clearActiveDrag()
        guard !urls.isEmpty else { return false }
        if frameFinderOpen, let subtitleURL = urls.first(where: {
            let ext = $0.pathExtension.lowercased()
            return ext == "srt" || ext == "vtt"
        }) {
            frameFinder.loadExternalSubtitleFile(subtitleURL)
            return true
        }
        if let projectURL = urls.first(where: {
            $0.pathExtension.caseInsensitiveCompare("luttyproj") == .orderedSame
        }) {
            let standardized = projectURL.standardizedFileURL
            Task { @MainActor [weak self] in
                await self?.openProject(at: standardized)
            }
            return true
        }
        if !hasActiveProject {
            let kind = projectSession.selectedHubKind
            let droppedFolder = urls.first {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            let droppedFiles = urls.filter { $0 != droppedFolder }
            Task { @MainActor [weak self] in
                await self?.createProject(kind: kind, folder: droppedFolder, mediaURLs: droppedFiles)
            }
            return true
        }
        let dropSelection = selection
        let folder = urls.first { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let importDroppedFiles = { [self] in
            let individual = urls.filter { $0 != folder }
            guard !individual.isEmpty else { return }
            add(individual, completion: { [self] in
                let canonical = individual.map(\.standardizedFileURL)
                let file = canonical.first { media.contains($0) }
                if let file { select(file) }
                if let style = canonical.last(where: {
                    Cube.supportedExtensions.subtracting(["png"]).contains($0.pathExtension.lowercased())
                }), let imported = looks.last(where: { styleFiles[$0.id] == style }) {
                    let target = file ?? (folder == nil ? dropSelection : selection)
                    if target == selection {
                        grade.look = imported
                    } else if let target {
                        let original = resolvedGrade(for: target)
                        var updated = original
                        updated.look = imported
                        applyGradeChanges([EditHistoryChange(media: target, before: original, after: updated)],
                                          grades: [target: updated], label: "Edit Styles", scope: .styles)
                    }
                }
            })
        }
        if let folder { openFolder(folder, completion: importDroppedFiles) }
        else { importDroppedFiles() }
        return true
    }

    /// A click on a media tile in the tray's media selector or Media's catalogue, or a keyboard move. A plain click shows
    /// the file in the preview and never changes the selection. Command toggles the file's place in the selection,
    /// taking the file on screen along when it starts one, and leaves the preview alone. Shift adds every shown file from the last toggled one (or the current file)
    /// and shows the clicked file, so Shift-arrow keys extend as they move.
    func chooseMedia(_ url: URL, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift) {
            toggleSelection(url, extends: true)
            select(url)
        } else if modifiers.contains(.command) {
            commandClickSelection(url)
        } else {
            select(url)
        }
    }

    func isEdited(_ url: URL) -> Bool {
        guard let settings = url == selection ? ignoringSliderTicks({ grade }) : decisions[url] else { return false }
        // The file's input default is looked up only when nothing else marks it as edited.
        return EditState.hasContentEdits(settings) || EditState.hasSourceEdits(settings, default: sourceDefault(for: url))
    }

    // Each tile runs this in a SwiftUI task, which cancels when the tile disappears.
    func loadMediaThumbnail(_ url: URL, allowsUnregistered: Bool = false) async {
        guard !Task.isCancelled, !hidesRawThumbnail(for: url) else { return }
        posterCache.pin(url)
        defer {
            for evicted in posterCache.unpin(url) {
                posters.images[evicted] = nil
                provisionalPosters.remove(evicted)
            }
        }
        await fetchMediaThumbnail(url, allowsUnregistered: allowsUnregistered)
        let (lifetime, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        var iterator = lifetime.makeAsyncIterator()
        _ = await iterator.next()
    }

    private static let posterTurns = TurnQueue()
    private static let posterLookupTurns = TurnQueue()
    private static var posterLookups = 0

    private func fetchMediaThumbnail(_ url: URL, allowsUnregistered: Bool) async {
        let revision = posters.revision
        if posters.images[url] != nil, !provisionalPosters.contains(url) { return }
        // Check Lutty's authoritative PreviewCache first (instant hit, no Quick Look needed). Lookups take their own
        // turns, so a saved poster does not wait behind files being decoded.
        guard await Self.posterLookupTurns.wait(for: {
            guard Self.posterLookups < 4 else { return false }
            Self.posterLookups += 1
            return true
        }) else { return }
        let cachedTask = Task.detached(priority: .utility) { () -> (key: PreviewCache.Key?, image: CGImage?) in
            let cache = PreviewCache.configured()
            let key = try? PreviewCache.Key(source: url, variant: "media-poster-v2", longEdge: 160)
            if let key, let data = try? cache.get(key),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return (key, picture)
            }
            return (key, nil)
        }
        let cached = await withTaskCancellationHandler(operation: { await cachedTask.value },
                                                       onCancel: { cachedTask.cancel() })
        Self.posterLookups -= 1
        Self.posterLookupTurns.advance()
        if let hit = cached.image {
            if !Task.isCancelled, revision == posters.revision,
               allowsUnregistered || listsMedia(url) {
                for evicted in posterCache.insert(url) {
                    posters.images[evicted] = nil
                    provisionalPosters.remove(evicted)
                }
                provisionalPosters.remove(url)
                posters.images[url] = hit
            }
            return
        }
        // Three files load at a time, each once. Another tile for the same file waits and then finds its poster.
        guard await Self.posterTurns.wait(for: { [self] in
            pendingPosters.count < 3 && pendingPosters.insert(url).inserted
        }) else { return }
        defer {
            pendingPosters.remove(url)
            Self.posterTurns.advance()
        }
        guard !Task.isCancelled, revision == posters.revision,
              posters.images[url] == nil || provisionalPosters.contains(url) else { return }
        let engine = previewEngine
        let scale = max(1, NSScreen.main?.backingScaleFactor ?? 2)

        // On PreviewCache miss, race Quick Look provisional thumbnail alongside Lutty's authoritative poster.
        // Quick Look images are displayed immediately if they win, never written to PreviewCache, and replaced
        // once Lutty's authoritative poster completes.
        let quickLookTask = Task { [weak self] in
            guard let provisional = await QuickLookThumbnails.thumbnail(for: url, longEdge: 160, scale: scale) else {
                return
            }
            guard !Task.isCancelled, let self, revision == self.posters.revision,
                  self.posters.images[url] == nil,
                  allowsUnregistered || self.listsMedia(url) else { return }
            for evicted in self.posterCache.insert(url) {
                self.posters.images[evicted] = nil
                self.provisionalPosters.remove(evicted)
            }
            self.provisionalPosters.insert(url)
            self.posters.images[url] = provisional
        }
        defer { quickLookTask.cancel() }

        let key = cached.key
        let posterTask = Task.detached(priority: .utility) { () -> CGImage? in
            guard let poster = try? await PreviewMedia.poster(from: url, longEdge: 160) else { return nil }
            guard !Task.isCancelled else { return nil }
            let thumbnail = engine.context.createCGImage(poster.image, from: poster.image.extent.integral,
                                                         format: .RGBA8, colorSpace: GradeEngine.sRGB)
            if let key, let thumbnail {
                let cache = PreviewCache.configured()
                let bytes = NSMutableData()
                if let encoder = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(encoder, thumbnail, nil)
                    if CGImageDestinationFinalize(encoder) { _ = try? cache.put(bytes as Data, for: key) }
                }
            }
            return thumbnail
        }
        let thumbnail = await withTaskCancellationHandler(operation: { await posterTask.value }, onCancel: {
            quickLookTask.cancel()
            posterTask.cancel()
        })
        quickLookTask.cancel()
        if let thumbnail, !Task.isCancelled, revision == posters.revision,
           allowsUnregistered || listsMedia(url) {
            for evicted in posterCache.insert(url) {
                posters.images[evicted] = nil
                provisionalPosters.remove(evicted)
            }
            provisionalPosters.remove(url)
            posters.images[url] = thumbnail
        }
    }

    func importLooks() {
        let types = Cube.supportedExtensions.map { UTType(filenameExtension: $0) ?? .data }
        if let urls = FileDialogService.chooseFiles(allowedContentTypes: types, allowsMultipleSelection: true) {
            add(urls, styleOnly: true)
        }
    }

    func importMedia() {
        let types = MediaFormats.stillExtensions.union(MediaFormats.videoExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        guard let urls = FileDialogService.chooseFiles(allowedContentTypes: types, allowsMultipleSelection: true) else {
            return
        }
        let files = urls.filter(MediaFiles.isMedia)
        guard !files.isEmpty else { return }
        if !hasActiveProject {
            let kind = projectSession.selectedHubKind
            Task { @MainActor [weak self] in
                await self?.createProject(kind: kind, mediaURLs: files)
            }
            return
        }
        page = .media
        let firstFile = files[0].standardizedFileURL
        add(files, completion: { [weak self] in
            self?.select(firstFile)
        })
    }

    /// Files, or a folder's files, are still on their way into the project.
    var isAddingFiles: Bool { styleImportTask != nil || folderScan != nil }

    func addAndWait(_ urls: [URL], styleOnly: Bool = false, preservingOrder: Bool = false) async {
        await withCheckedContinuation { continuation in
            add(urls, styleOnly: styleOnly, preservingOrder: preservingOrder, completion: { continuation.resume() })
        }
    }

    /// - Parameter individually: the person added these files themselves, so opening another folder keeps them.
    func add(_ urls: [URL], replaceMedia: Bool = false, styleOnly: Bool = false, preservingOrder: Bool = false,
             individually: Bool = true, prepareMedia: (() -> Void)? = nil, completion: (() -> Void)? = nil) {
        var additions: [URL] = []
        var messages: [FailureText] = []
        for url in urls {
            do {
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    additions += try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                             options: .skipsHiddenFiles)
                    succeeded(doing: "add \(url.lastPathComponent)")
                } else {
                    additions.append(url)
                }
            } catch {
                if styleOnly, Cube.supportedExtensions.contains(url.pathExtension.lowercased()) {
                    additions.append(url)
                } else {
                    messages.append(FailureText(doing: "add \(url.lastPathComponent)", error: error))
                }
            }
        }
        addFiles(additions, replaceMedia: replaceMedia, styleOnly: styleOnly, preservingOrder: preservingOrder,
                 individually: individually, messages: messages, prepareMedia: prepareMedia, completion: completion)
    }

    private func addFiles(_ additions: [URL], replaceMedia: Bool = false, styleOnly: Bool = false,
                          preservingOrder: Bool = false, individually: Bool = false, messages: [FailureText] = [],
                          mediaDates: [URL: Date]? = nil,
                          isCurrent: (() -> Bool)? = nil, prepareMedia: (() -> Void)? = nil,
                          completion: (() -> Void)? = nil) {
        let canonical = additions.map(\.standardizedFileURL)
        let ordered = preservingOrder ? canonical : canonical.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let styles = ordered.filter {
            Cube.supportedExtensions.contains($0.pathExtension.lowercased()) &&
                ($0.pathExtension.lowercased() != "png" || styleOnly)
        }
        let unloadedMedia: [URL] = (!styleOnly && !replaceMedia && saveEnabled)
            ? ordered.filter {
                (GradeEngine.isStill($0) || GradeEngine.isVideo($0))
                    && !loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath($0.path))
            }
            : []
        func finish(on workspace: Workspace, _ parsed: [StyleFileLoader.Outcome]) {
            guard isCurrent?() != false else { return }
            prepareMedia?()
            workspace.finishAdd(ordered, styles: styles, parsed: parsed, messages: messages, replaceMedia: replaceMedia,
                                styleOnly: styleOnly, individually: individually, dates: mediaDates)
            completion?()
        }

        let previousImport = styleImportTask
        let followsStyleImport = previousImport != nil && (!styles.isEmpty || !unloadedMedia.isEmpty || completion != nil)
        guard followsStyleImport || !unloadedMedia.isEmpty || styles.contains(where: { !importedLooks.contains($0) }) else {
            finish(on: self, [])
            return
        }
        // Preserve request order while file parsing and library slice loads run away from the main actor.
        pendingStyleImports += 1
        styleImportTask = Task { [weak self] in
            var decremented = false
            defer {
                if !decremented, let self {
                    self.pendingStyleImports = max(0, self.pendingStyleImports - 1)
                    if self.pendingStyleImports == 0 { self.styleImportTask = nil }
                }
            }
            await previousImport?.value
            guard !Task.isCancelled else { return }
            if !unloadedMedia.isEmpty, isCurrent?() != false {
                await self?.loadLibrarySlice(forFiles: unloadedMedia)
            }
            guard !Task.isCancelled, let initialKnown = self?.importedLooks else { return }
            let parsed = await StyleFileLoader.load(
                styles, known: initialKnown, library: Array(initialKnown) + ordered
            ) { !Task.isCancelled && isCurrent?() != false }
            guard let self else { return }
            decremented = true
            self.pendingStyleImports = max(0, self.pendingStyleImports - 1)
            if self.pendingStyleImports == 0 { self.styleImportTask = nil }
            guard !Task.isCancelled else { return }
            finish(on: self, parsed)
        }
    }

    private func finishAdd(_ ordered: [URL], styles: [URL], parsed: [StyleFileLoader.Outcome], messages: [FailureText],
                           replaceMedia: Bool, styleOnly: Bool, individually: Bool, dates: [URL: Date]?) {
        var messages = messages
        // Published once each, however many styles arrive.
        var newLooks: [Cube] = []
        var unsupported = unsupportedStyles
        for outcome in parsed {
            let url = outcome.file
            switch outcome.result {
            case .success(let cube):
                styleRevisions.record(url, revision: outcome.revision)
                unsupported.removeValue(forKey: url)
                newLooks.append(cube)
                styleFiles[cube.id] = url
                // The neutral-ramp analysis suggests Conversion for log-to-display LUTs and flags ramp problems.
                if let notice = cube.importNotice { styleNotice = notice }
                importedLooks.insert(url)
                succeeded(doing: "add \(url.lastPathComponent)")
            case .failure(let error):
                unsupported[url] = FailureText.plainReason(for: error)
                messages.append(FailureText(doing: "add \(url.lastPathComponent)", error: error))
            }
        }
        if !newLooks.isEmpty { looks += newLooks }
        if unsupported != unsupportedStyles { unsupportedStyles = unsupported }
        grade.layerStyles = importedLayerStyles
        if !styleOnly, !replaceMedia, let selection, ordered.contains(selection) {
            mediaDates[selection] = try? selection.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            mediaInfoRevision &+= 1
        }
        // Reading a folder doesn't bring back what the person took out of the project. Adding a file does.
        var known = Set(replaceMedia ? removedMedia : media)
        let imported = ordered.filter {
            !styleOnly && (GradeEngine.isStill($0) || GradeEngine.isVideo($0)) && known.insert($0).inserted
        }
        var changed = false
        for file in imported {
            if let dates {
                mediaDates[file] = dates[file]
            } else {
                mediaDates[file] = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            let fileKey = LibraryPathKey.normalizedFilePath(file.path)
            if saveEnabled, librarySlice.inheritedDefaults[fileKey] == nil {
                var inherited = currentFolder.flatMap {
                    libraryGlobal.defaults[LibraryPathKey.normalizedFolderPath($0.path)]
                } ?? LibrarySnapshot.FolderSettings()
                inherited.enhance = nil // A folder setting, not a per-file default.
                inherited.analyzeOnOpen = nil // A folder setting, not a per-file default.
                librarySlice.inheritedDefaults[fileKey] = inherited
                pendingLibraryMutations.setInheritedDefaults(inherited, forFilePath: fileKey)
                changed = true
            }
        }
        if !replaceMedia {
            for url in ordered where !styles.contains(url) { succeeded(doing: "add \(url.lastPathComponent)") }
        }
        media = (replaceMedia ? [] : media) + withVirtualCopies(imported)
        if individually { individuallyAddedFiles.formUnion(imported) }
        if !replaceMedia {
            unlinkStaleReturningLooks(for: imported)
            recordReturnOfRemovedFiles(imported)
        }
        forgetMissing(imported)
        inspectCameraTags(imported, refresh: true)
        batchSelection.formIntersection(media)
        if replaceMedia || selection == nil {
            select(pictures.first)
        }
        var knownPaths = Set(libraryGlobal.styles.map { LibraryPathKey.normalizedFilePath($0) })
        var stylesChanged = false
        let examplesPrefix = samplePackDirectory.map { $0.standardizedFileURL.path + "/" }
        for style in styles {
            if let examplesPrefix, style.standardizedFileURL.path.hasPrefix(examplesPrefix) { continue }
            let styleKey = LibraryPathKey.normalizedFilePath(style.path)
            if knownPaths.insert(styleKey).inserted {
                libraryGlobal.styles.append(styleKey)
                stylesChanged = true
                changed = true
            }
        }
        if stylesChanged {
            libraryGlobal.styles.sort()
            pendingLibraryMutations.styles = libraryGlobal.styles
        }
        if changed {
            scheduleLibraryWrite()
        }
        // Files added to the open folder outside a scan. A scan checks the folder from its own completion.
        if !replaceMedia, !imported.isEmpty, folderScan == nil {
            scheduleFolderEnhance()
            scheduleFolderAnalyze(urls: imported)
        }
        if messages.isEmpty { succeeded(doing: "add some files") }
        if let message = messages.first {
            let others = messages.count - 1
            report(others == 0 ? message
                : FailureText(doing: "add some files",
                              reason: "\(message.text) \(others) other \(others == 1 ? "file" : "files") "
                                  + "couldn’t be added either.",
                              details: message.details))
        } else if let warning = missingStyleWarning(for: grade) {
            status = warning
        } else {
            let count = pictures.count
            let fileLabel = count == 1 ? "file" : "files"
            let styleLabel = looks.count == 1 ? "style" : "styles"
            status = "\(count) media \(fileLabel) · \(looks.count) imported \(styleLabel)"
        }
    }

    // MARK: Imported style files changed on disk

    typealias StyleReloadOutcome = (url: URL, previous: Cube, revision: UnifyFileFingerprint,
                                    result: Result<Cube, any Error>)

    /// Checks again whenever Lutty becomes the active app, for example after saving a LUT in another application.
    func observeStyleFiles() {
        guard styleFileObservation == nil else { return }
        styleFileObservation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.reloadChangedStyleFiles()
                self?.checkStabilisationSourceStaleness()
            }
        }
    }

    /// Reloads imported creative, technical and layer style files that changed on disk at the same path. Checking costs
    /// one `stat` per file; parsing runs off the main actor and table LUTs reuse the parse cache, keyed by their bytes.
    ///
    /// A reloaded style keeps its identity and path token, so saved edits, undo history and Automation recordings are
    /// unchanged while the editor, exports and Unify all render the new file. A file that is missing, or that no longer
    /// parses, keeps the version already loaded: the picture never changes silently, nothing is removed from any grade,
    /// and the file is loaded again when a readable revision appears at that path.
    /// Starts reloading style files that changed on disk. Returns the warning for files newly found missing, which is
    /// also shown in the status, so a caller that sets the status afterwards can keep it.
    @discardableResult
    func reloadChangedStyleFiles() -> String? {
        guard styleReloadTask == nil else {
            styleReloadRequested = true
            return nil
        }
        var linked: [URL: Cube] = [:]
        for look in looks {
            if let file = styleFiles[look.id], linked[file] == nil { linked[file] = look }
        }
        var pending: [(url: URL, look: Cube, revision: UnifyFileFingerprint)] = []
        var missing: [URL] = []
        for (url, change) in styleRevisions.changes(in: linked.keys.sorted { $0.path < $1.path }) {
            switch change {
            case .modified(let revision): if let look = linked[url] { pending.append((url, look, revision)) }
            case .missing: missing.append(url)
            }
        }
        let warning = Self.missingStyleWarning(missing)
        if let warning { status = warning }
        guard !pending.isEmpty else { return warning }
        let library = Array(importedLooks)
        styleReloadTask = Task { [weak self] in
            var results: [StyleReloadOutcome] = []
            for item in pending {
                do {
                    let fresh = try await item.look.reloaded(from: item.url, library: library)
                    results.append((url: item.url, previous: item.look, revision: item.revision,
                                    result: Result<Cube, any Error>.success(fresh)))
                } catch {
                    results.append((url: item.url, previous: item.look, revision: item.revision,
                                    result: Result<Cube, any Error>.failure(error)))
                }
            }
            guard let self else { return }
            self.styleReloadTask = nil
            self.finishStyleReload(results)
            if self.styleReloadRequested {
                self.styleReloadRequested = false
                self.reloadChangedStyleFiles()
            }
        }
        return warning
    }

    private static func missingStyleWarning(_ files: [URL]) -> String? {
        guard let file = files.first else { return nil }
        let subject = files.count == 1 ? file.lastPathComponent : "\(files.count) style files"
        return "\(subject) cannot be found. Lutty keeps using the version it loaded until the file returns."
    }

    /// The warning for style files that `grade` uses and that are still missing. Revision tracking reports a missing
    /// file once; this repeats it only while media whose grade depends on that file is being opened, and it stops
    /// as soon as the file returns, because the check in `select` runs first.
    func missingStyleWarning(for grade: Grade) -> String? {
        let unavailable = [grade.unresolvedCreativeStyle, isVideo ? grade.unresolvedTechnicalStyle : nil]
        if let token = unavailable.compactMap({ $0 }).first {
            let name = URL(fileURLWithPath: token).lastPathComponent
            return "Saved style \(name) is unavailable. Its reference is kept in the library."
        }
        guard !styleRevisions.missing.isEmpty else { return nil }
        let used = [grade.look, grade.technicalLook].compactMap { $0 } + Array(grade.layerStyles.values)
        let files = Set(used.compactMap { styleFiles[$0.id] }).intersection(styleRevisions.missing)
        return Self.missingStyleWarning(files.sorted { $0.path < $1.path })
    }

    private func finishStyleReload(_ results: [StyleReloadOutcome]) {
        var reloaded: [String] = []
        var failures: [FailureText] = []
        var replaced = Set<UUID>()
        for item in results {
            // Recording a failed revision too keeps a broken file from being parsed again until it changes.
            styleRevisions.record(item.url, revision: item.revision)
            // The style may have been removed or imported again while the file was parsing.
            guard styleFiles[item.previous.id] == item.url,
                  let index = looks.firstIndex(where: { $0.id == item.previous.id }) else { continue }
            switch item.result {
            case .success(let fresh):
                looks[index] = fresh
                replaced.insert(fresh.id)
                reloaded.append(item.url.lastPathComponent)
                succeeded(doing: "reload \(item.url.lastPathComponent)")
                if let notice = fresh.importNotice { styleNotice = notice }
            case .failure(let error):
                failures.append(FailureText(doing: "reload \(item.url.lastPathComponent)",
                                            unaffected: "Lutty keeps using the version it loaded.", error: error))
            }
        }
        if !replaced.isEmpty {
            let current = Dictionary(looks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (url, decision) in decisions {
                decisions[url] = decision.refreshingStyles(current, reloaded: replaced)
            }
            // Identities are unchanged, so this neither records history nor marks the grade as edited.
            var refreshed = grade.refreshingStyles(current, reloaded: replaced)
            refreshed.layerStyles = importedLayerStyles
            grade = refreshed
            forgetAutoResults(technical: replaced)
            invalidateStyleThumbnails()
            // The viewer keys renders by look identity, so a new frame revision makes it draw the new tables.
            frameRevision += 1
            if unifyLoaded, page == .unify { unify.gradesChanged() }
            refreshActiveShotMatchStale()
        }
        if !failures.isEmpty {
            failures.forEach { report($0) }
        } else if let name = reloaded.first {
            status = reloaded.count == 1 ? "Reloaded \(name) from disk." : "Reloaded \(reloaded.count) style files from disk."
        }
    }

    /// Shows `url` in the preview: it becomes the current file. The selection does not change.
    func select(_ url: URL?) {
        // The JPEG of a RAW is the same picture, and the RAW is the one shown and edited.
        let url = url.map(picturePairs.shown)
        if page == .generation, generationLoaded, url != nil { generation.clearJobPreview() }
        guard selection != url else { return }
        // A number still being typed, a held key or a drag on the timeline belongs to the file on screen.
        LuttyOpenEdits.finish()
        nleTimelineState.drag.cancel()
        if url != nil, cropDraftNeedsConfirmation {
            leaveCropOrConfirm { [weak self] in
                self?.select(url)
            }
            return
        }
        finishPendingRetouchCommits()
        let styleWarning = reloadChangedStyleFiles()
        if let profile = LuttyProfiler.active {
            let kind = url.map { GradeEngine.isVideo($0) ? "video" : "still" } ?? "none"
            profilePreviewRequest = profile.begin("media.select", page: page.automationName, outcome: kind)
            profileSeekWaitingForFrame = nil
            profileScrub = nil
        }
        switchingMedia = true
        defer { switchingMedia = false }
        cancelCrop()
        cancelStylePreview()
        selectedStyleLayer = nil
        keepOnlyTimelineSelection(nil)
        videoEditDrillTarget = .clip
        isEditingTextOnCanvas = false
        transitionMailbox.clear()
        endBrushing()
        frameRevision += 1
        loadedAutoKey = nil
        if let selection { decisions[selection] = gradeWithoutSmartMattes() }
        smartMaskSelectionChanged()
        stabilisationSelectionChanged()
        depthSelectionChanged()
        loadTask?.cancel()
        loadTask = nil
        resetAudioPreview()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queuedSeek = nil
        invalidateNavigation()
        timelineLoad.reset()
        steppedPlayback?.cancel()
        steppedPlayback = nil
        transportWatch?.cancel()
        transportWatch = nil
        bufferedPlaybackActive = false
        activeSeek = nil
        scrubbing = false
        sourceSize = .zero
        if let endObservation {
            NotificationCenter.default.removeObserver(endObservation)
            self.endObservation = nil
        }
        itemStatusObservation = nil
        videoOutput = nil
        lastPixels = nil
        lastFrameTime = nil
        endShotPictureGesture()
        stillImage = nil
        provisionalStill = nil
        stillSourceScale = 1
        fullResolutionStillTask?.cancel()
        fullResolutionStillTask = nil
        fullResolutionStill = nil
        RetouchBakeCache.shared.invalidate()
        detectedFocalLength35 = nil
        orientation = .identity
        videoGeometry = nil
        videoPixelSettings = nil
        sourceIsHighDynamicRange = false
        preparedVideo = nil
        playing = false
        duration = 0
        sourceDurationTime = .zero
        sourceDuration = 0
        nativeSourceFPS = 30.0
        sourceFrameDuration = nil
        hasAudioTrack = false
        showingSegmentSpeedPopover = false
        gapFrame = false
        playhead = 0
        fit()
        if let url { notePreviewStep(from: selection, to: url) }
        selection = url
        grade = Grade()
        matroskaOpenFailed = false
        previewLoadFailed = false
        guard let url else {
            exportReelCover = false
            leavePreviewFullscreen()
            return
        }
        grade = resolvedGrade(for: url, includingSelection: false)
        exportReelCover = grade.reelCover != nil
        ensureTextTokenMetadata(for: url)
        originalLocationNotices.clearActiveDrag()
        mediaCatalog.prefetchMetadata(for: [url])
        // A missing style file keeps its loaded tables; say so rather than replacing the warning with the file name.
        status = styleWarning ?? missingStyleWarning(for: grade) ?? url.itemName
        if isVideo { loadVideo(url) } else { loadStill(url) }
    }

    /// Opens a still. `lensCorrection` overrides the saved RAW lens setting, so the Picture draft can show it.
    ///
    /// A picture prepared ahead shows at once. Otherwise the camera's own picture, with this file's edits, shows until the
    /// exact preview is ready. Only the exact one becomes `stillImage`, which everything that measures or saves pixels reads.
    func loadStill(_ url: URL, lensCorrection requested: Bool? = nil) {
        let profile = LuttyProfiler.active
        let trace = profile?.begin("media.decode.start", page: page.automationName, outcome: "still")
        let lensCorrection = requested ?? grade.geometry.rawLensCorrection
        stillLensCorrection = lensCorrection
        let request = RawPreviewStore.Request(url, lensCorrection: lensCorrection, input: grade.input.supported(for: url))
        loadTask?.cancel()
        if let ready = rawPreviewCache.ready(request) {
            loadTask = nil
            showStill(ready, of: request)
            profile?.record("media.decode.end", trace: trace, since: trace, outcome: "ready")
            return
        }
        // A reload with other settings keeps showing the picture it already has.
        let showsCameraPicture = stillImage == nil && showCameraPicture(of: request)
        // Someone moving quickly gets the next pictures first, or every one of them would come too late. Otherwise
        // everything goes to the picture in view until it is ready.
        let stepsOn = previewStepsQuickly && showsCameraPicture
        let waits = stepsOn && !rawPreviewCache.isOpening(request)
        if stepsOn { prepareStillsAhead() } else { rawPreviewCache.stopPreparing() }
        loadTask = Task {
            var outcome = "cancelled"
            do {
                if waits { try await Task.sleep(for: Self.previewSettleTime) }
                let engine = previewEngine
                let cache = rawPreviewCache
                let exact = Task.detached { try cache.openStill(request, using: engine) }
                let preview = try await withTaskCancellationHandler(
                    operation: { try await exact.value }, onCancel: { exact.cancel() }
                )
                try Task.checkCancellation()
                showStill(preview, of: request)
                outcome = "ready"
            } catch where !Task.isCancelled {
                previewLoadFailed = true
                if provisionalStill != nil {
                    // The file can't be opened, so the camera's picture must not pass for it.
                    provisionalStill = nil
                    frameRevision += 1
                    requestViewerRedraw()
                }
                if !openFailedForMovedFile(url) {
                    report(error, doing: "open this file", unaffected: "Its edits are kept.", blocksViewing: true)
                }
                outcome = "failed"
            } catch {}
            profile?.record("media.decode.end", trace: trace, since: trace, outcome: outcome)
        }
    }

    /// Shows the exact preview of the selected still.
    private func showStill(_ preview: StillPreview, of request: RawPreviewStore.Request) {
        stillImage = preview.image
        provisionalStill = nil
        placeStill(preview, of: request)
        succeeded(doing: "open this file")
        prepareStillsAhead()
    }

    /// Shows the camera's own picture of the selected still, if the file has a suitable one.
    ///
    /// Reading it takes about 10 ms, and this waits for that: after a change of selection the main thread is busy for much
    /// longer, so a picture handed over afterwards would come late. A slow disk is not waited for. False when there is none.
    private func showCameraPicture(of request: RawPreviewStore.Request) -> Bool {
        let found = rawPreviewCache.provisional(request, within: .milliseconds(40)) { [weak self] late in
            guard let self, self.selection == request.url, self.stillImage == nil, !self.previewLoadFailed,
                  self.stillLensCorrection == request.lensCorrection else { return }
            self.showProvisionalStill(late, of: request)
        }
        if case .ready(let picture) = found { showProvisionalStill(picture, of: request) }
        if case .missing = found { return false }
        return true
    }

    private func showProvisionalStill(_ preview: StillPreview, of request: RawPreviewStore.Request) {
        provisionalStill = preview.image
        placeStill(preview, of: request)
    }

    private func placeStill(_ preview: StillPreview, of request: RawPreviewStore.Request) {
        if detectedFocalLength35 != preview.focalLength35 { detectedFocalLength35 = preview.focalLength35 }
        stillSourceScale = preview.sourceScale
        stillInput = request.input
        frameRevision += 1
        // The provisional picture already has the size of the exact one.
        if sourceSize != preview.fullSize {
            sourceSize = preview.fullSize
            syncViewerZoomIfNeeded()
        }
        requestViewerRedraw()
    }

    /// Opens the next few stills in the direction the person is moving, and the one behind, so stepping to them shows at
    /// once. Follows Cull's order when Cull is open. Replaces what the previous picture asked for.
    func prepareStillsAhead() {
        guard let current = selection, !playing, !isExportBusy else {
            rawPreviewCache.stopPreparing()
            return
        }
        // One place for the picture in view and one for the picture behind it.
        let ahead = min(5, max(1, rawPreviewCache.capacity - 2))
        let step = previewStep
        var urls: [URL] = []
        for distance in 1...ahead { stepTarget(from: current, by: step * distance).map { urls.append($0) } }
        // Behind comes after the next two, because people turn back to compare.
        stepTarget(from: current, by: -step).map { urls.insert($0, at: min(2, urls.count)) }
        func request(_ url: URL) -> RawPreviewStore.Request {
            let grade = resolvedGrade(for: url)
            return RawPreviewStore.Request(url, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input.supported(for: url))
        }
        rawPreviewCache.prepare(urls.filter { GradeEngine.isStill($0) }.map(request), keeping: request(current), using: previewEngine)
    }

    /// How long someone who moves quickly must stay on a picture before slow work starts for it.
    private static let previewSettleTime = Duration.milliseconds(400)

    /// Works out Auto for the picture in view. For a RAW that develops the file once more, as an export does, and cannot be
    /// stopped once it has begun. So it waits until someone who moves quickly stays, or it would take the processor from
    /// the pictures ahead for a result nobody sees.
    func refreshAutoWhenSettled() async {
        if previewStepsQuickly, isRawStill, autoTaskKey.needsAdjustment, currentAutoAdjustment == nil, let previewStepTime {
            try? await Task.sleep(until: previewStepTime + Self.previewSettleTime, clock: .continuous)
            guard !Task.isCancelled else { return }
        }
        await refreshAuto()
    }

    /// Notes which way the person is moving through the pictures.
    private func notePreviewStep(from previous: URL?, to url: URL) {
        let now = ContinuousClock.now
        previewStepsQuickly = previewStepTime.map { now - $0 < .milliseconds(700) } ?? false
        previewStepTime = now
        guard let previous else { return }
        if stepTarget(from: previous, by: 1) == url {
            previewStep = 1
        } else if stepTarget(from: previous, by: -1) == url {
            previewStep = -1
        }
    }

    /// The file `step` places after this one, as Next and Previous go.
    private func stepTarget(from url: URL, by step: Int) -> URL? {
        if cullActive { return cull.previewTarget(from: url, by: step) }
        let files = visibleMedia
        if versionStacksActive {
            return MediaVersions.advanceTarget(from: url, tiles: versionStackedTiles(for: files),
                                               stacks: versions.stacks, step: step)
        }
        guard let index = files.firstIndex(of: url), files.indices.contains(index + step) else { return nil }
        return files[index + step]
    }

    private nonisolated static func hasAudioTrack(_ asset: AVURLAsset) async -> Bool {
        let tracks = try? await asset.loadTracks(withMediaType: .audio)
        return tracks?.isEmpty == false
    }

    func loadVideo(_ url: URL, startingAt: CMTime? = nil) {
        resetAudioPreview()
        preloadPictureReplacements() // The reset closed them, and the edits are already in place.
        previewLoadFailed = false
        let timeline = grade.timeline
        let profile = LuttyProfiler.active
        let trace = profile?.begin("media.decode.start", page: page.automationName, outcome: "video")
        let preparingMatroska = MediaFormats.isMatroska(url)
        matroskaOpenFailed = false
        if preparingMatroska { status = "Preparing \(url.itemName)…" }
        let background = preparingMatroska ? jobs.start(url.itemName, kind: .media, detail: "Preparing MKV") : nil
        let task = Task { [self] in
            var outcome = "cancelled"
            defer {
                profile?.record("media.decode.end", trace: trace, since: trace, outcome: outcome)
                if !Task.isCancelled, self.selection == url {
                    self.loadTask = nil
                }
            }
            do {
                let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
                try Task.checkCancellation()
                let readsFrameTimes = timeline.withoutShotVolumes.hasEdits && !timeline.hasRetimeEdits
                // The exact cuts need a second read of the file, so start it beside the first.
                if readsFrameTimes, selection == url, knownExactSegments(for: url, timeline: timeline) == nil {
                    startFrameTimeline(for: url)
                }
                let asset = prepared.makeAsset(preciseTiming: timeline.hasRetimeEdits)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw LuttyError.message("This file has no video track.")
                }
                async let hasAudio = Self.hasAudioTrack(asset)
                async let lengthLoad = asset.load(.duration)
                // One unreadable property fails the whole request. Then read them singly, which reports the same
                // error as before and still allows a missing minimum frame duration.
                let properties = try? await track.load(.preferredTransform, .naturalSize, .nominalFrameRate,
                                                       .minFrameDuration, .formatDescriptions)
                let transform = if let properties { properties.0 } else { try await track.load(.preferredTransform) }
                let size = if let properties { properties.1 } else { try await track.load(.naturalSize) }
                let sourceLength = try await lengthLoad
                let length = sourceLength.seconds
                let nominalRate = if let properties { properties.2 } else { try await track.load(.nominalFrameRate) }
                let rate = Double(nominalRate)
                let minFrameDuration: CMTime? = if let properties {
                    properties.3
                } else {
                    try? await track.load(.minFrameDuration)
                }
                let carrier = if timeline.hasRetimeEdits {
                    try await RetimedPlaybackCarrier(original: asset, timeline: timeline)
                } else { Optional<RetimedPlaybackCarrier>.none }
                let snappedSegments: [TimelineSegment]
                if let carrier {
                    snappedSegments = carrier.snappedSegments
                } else if timeline.withoutShotVolumes.hasEdits {
                    try Task.checkCancellation()
                    guard selection == url else { return }
                    snappedSegments = try await exactSegments(for: url, timeline: timeline)
                } else {
                    snappedSegments = timeline.segments(sourceDuration: sourceLength)
                }
                let item: AVPlayerItem
                let playbackEnd: CMTime
                var session: AudioEditing.PlaybackSession?
                if let carrier {
                    var startupAudio = grade.audio
                    startupAudio.normalizeLoudness = false
                    let initialTime = queuedSeek?.time ?? startingAt
                        ?? TimelineEdits.roundedTime(captureTargetTime ?? 0)
                    let playback = try await carrier.makePlayerItem(
                        edits: startupAudio, startingAt: min(max(.zero, initialTime), carrier.duration)
                    )
                    item = playback.item
                    session = playback.audioSession
                    playbackEnd = carrier.duration
                } else if timeline.hasTransitions,
                          let dualTrack = try await TransitionVideoCompositor.buildDualTrackPreviewComposition(
                              from: asset,
                              edits: timeline,
                              duration: length,
                              mailbox: transitionMailbox
                          ) {
                    let (composition, videoComposition) = dualTrack
                    let playerItem = AVPlayerItem(asset: composition)
                    playerItem.videoComposition = videoComposition
                    playerItem.audioTimePitchAlgorithm = .spectral
                    item = playerItem
                    playbackEnd = try await composition.load(.duration)
                } else {
                    transitionMailbox.clear()
                    let editedAsset = try await timeline.asset(from: asset)
                    item = AVPlayerItem(asset: editedAsset)
                    item.audioTimePitchAlgorithm = .spectral
                    playbackEnd = if startingAt != nil, timeline.changesPlayback {
                        try await editedAsset.load(.duration)
                    } else { sourceLength }
                }
                let descriptions = if let properties {
                    properties.4
                } else {
                    try await track.load(.formatDescriptions)
                }
                let pixelSettings = GradeEngine.videoPixelSettings(for: descriptions)
                let clipHasAudio = await hasAudio
                let logTag = await PreviewMedia.CameraLogTags.shared.tag(of: url, descriptions: descriptions)
                try Task.checkCancellation()
                guard selection == url else { return }
                preparedVideo = prepared
                let geometry = VideoFrameGeometry(naturalSize: size, orientation: transform)
                orientation = geometry.orientation
                videoGeometry = geometry
                videoPixelSettings = pixelSettings
                sourceIsHighDynamicRange = ViewerSurface.isHighDynamicRange(descriptions)
                adoptTaggedLogInput(logTag, for: url)
                let nativeFPS = rate.isFinite && rate > 0 ? rate : 30
                nativeSourceFPS = nativeFPS
                sourceFrameDuration = (minFrameDuration?.isNumeric == true && minFrameDuration! > .zero) ? minFrameDuration : nil
                hasAudioTrack = clipHasAudio
                videoFrameRate = timeline.conformedFrameRate?.value ?? nativeFPS
                sourceSize = geometry.bounds.size
                syncViewerZoomIfNeeded()
                sourceDurationTime = sourceLength
                retimedCarrier = carrier
                sourceDuration = length.isFinite ? max(0, length) : 0
                duration = carrier?.duration.seconds ?? timeline.duration(sourceDuration: sourceDuration)
                if Self.snappedSegmentsTimelineKey(grade.timeline) == Self.snappedSegmentsTimelineKey(timeline) {
                    cacheSnappedShotSegments(snappedSegments, for: url, timeline: timeline)
                } else {
                    refreshSnappedShotSegments(for: url, timeline: grade.timeline)
                }
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelSettings)
                item.add(output)
                let pullDelegate = VideoOutputPullDelegate { [weak self] in
                    Task { @MainActor in self?.requestViewerRedraw() }
                }
                videoOutputDelegate = pullDelegate
                output.setDelegate(pullDelegate, queue: .main)
                output.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                videoOutput = output
                itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                    guard observed.status == .readyToPlay else { return }
                    Task { @MainActor in
                        guard let self, self.player.currentItem === observed else { return }
                        self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                        self.requestViewerRedraw()
                    }
                }
                if let session {
                    audioPlaybackSession = session
                    audioPlaybackItem = item
                    reportAudioPreviewIssue(of: session, item: item)
                }
                updatePlayerMute()
                player.replaceCurrentItem(with: item)
                requestViewerRedraw()
                outcome = "ready"
                succeeded(doing: "open this file")
                prepareStillsAhead()
                // Stepping and splitting need the frame times next, when known cuts did not already read them.
                if readsFrameTimes { startFrameTimeline(for: url) }
                if preparingMatroska {
                    status = prepared.warnings.isEmpty
                        ? missingStyleWarning(for: grade) ?? url.itemName
                        : prepared.warnings.joined(separator: " ")
                }
                if let background { jobs.finish(background, detail: prepared.warnings.first) }
                refreshAudioMix()
                loadAudioWaveform(for: item)
                if queuedSeek != nil {
                    processSeek()
                } else if let startingAt, startingAt.isNumeric {
                    let time = playbackEnd.isNumeric && startingAt >= playbackEnd
                        ? playbackEnd - CMTime(value: 1, timescale: 200) : startingAt
                    queueSeek(to: max(.zero, time), precise: true)
                } else if let captureTargetTime {
                    seek(to: captureTargetTime)
                }
                endObservation = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.player.currentItem === item else { return }
                        self.playing = false
                        self.transportWatch?.cancel()
                        self.transportWatch = nil
                        // Native reverse play ends at the start of the timeline.
                        self.playhead = self.speed < 0 ? 0 : self.duration
                        self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                        self.requestViewerRedraw()
                    }
                }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                if cancelled {
                    if let background { jobs.finish(background, state: .cancelled) }
                } else {
                    outcome = "failed"
                    matroskaOpenFailed = preparingMatroska
                    previewLoadFailed = true
                    invalidateSnappedShotSegments()
                    if !openFailedForMovedFile(url, job: background) {
                        report(error, doing: "open this file", unaffected: "Its edits are kept.", job: background,
                               blocksViewing: true)
                    }
                }
            }
        }
        loadTask = task
        if let background {
            jobs.setCancellation(background) { [weak self] in
                task.cancel()
                if self?.selection == url {
                    self?.matroskaOpenFailed = true
                    self?.previewLoadFailed = true
                    self?.invalidateSnappedShotSegments()
                    self?.status = "MKV preparation cancelled."
                }
            }
        }
    }

    /// Loads exact sample-snapped rational segments for non-retimed edited timelines so shot Picture
    /// ownership never falls back to unsnapped segments or caches across mismatched source/timeline.
    func refreshSnappedShotSegments(for source: URL, timeline: TimelineEdits) {
        guard isVideo, selection == source, !previewLoadFailed, !timeline.hasRetimeEdits else {
            cancelSnappedShotSegmentsLoad()
            return
        }
        if !timeline.withoutShotVolumes.hasEdits {
            cancelSnappedShotSegmentsLoad()
            if Self.isShotTimelineTime(sourceDurationTime), sourceDurationTime > .zero {
                cacheSnappedShotSegments(timeline.segments(sourceDuration: sourceDurationTime),
                                         for: source, timeline: timeline)
            } else {
                invalidateSnappedShotSegments()
            }
            return
        }
        if hasSnappedShotSegments(for: source, timeline: timeline) { return }
        startSnappedShotSegmentsLoad(for: source, timeline: timeline) { [weak self] in
            guard let self, self.selection == source else { return nil }
            return try await self.exactSegments(for: source, timeline: timeline)
        }
    }

    /// Starts reading the exact frame times of the selected clip, and notes which revision of the file they belong to.
    private func startFrameTimeline(for source: URL) {
        guard !timelineLoad.isLoaded else { return }
        snappedShotSegmentsState.frameTimelineFile = UnifyFileFingerprint.resolved(source)
        timelineLoad.prepare { try await VideoFrameTimeline.load(from: source) }
    }

    /// Segments already read for this revision of the file with these cuts.
    func knownExactSegments(for source: URL, timeline: TimelineEdits) -> [TimelineSegment]? {
        guard let file = UnifyFileFingerprint.resolved(source) else { return nil }
        return snappedShotSegmentsState.recent.segments(of: file, for: Self.snappedSegmentsTimelineKey(timeline))
    }

    /// The selected clip's segments, snapped to its samples.
    private func exactSegments(for source: URL, timeline: TimelineEdits) async throws -> [TimelineSegment] {
        if let known = knownExactSegments(for: source, timeline: timeline) { return known }
        startFrameTimeline(for: source)
        let file = snappedShotSegmentsState.frameTimelineFile
        let frames = try await timelineLoad.value { try await VideoFrameTimeline.load(from: source) }
        let segments = try await frames.snappedSegments(for: timeline)
        // Keep them only when the file is still the one that was read.
        if let file, UnifyFileFingerprint.resolved(source) == file {
            snappedShotSegmentsState.recent.insert(segments, of: file, for: Self.snappedSegmentsTimelineKey(timeline))
        }
        return segments
    }

    func retryMatroska() {
        guard let selection, matroskaOpenFailed, MediaFormats.isMatroska(selection) else { return }
        loadVideo(selection, startingAt: TimelineEdits.roundedTime(playhead))
    }

    /// Records the clip's camera log tag (Apple Log or Sony S-Log3) so `resolvedGrade` defaults to it, and switches the
    /// opening grade to that input when the clip has no saved grade and no explicit inherited input.
    /// The opening grade is not an edit, so this adds no undo step, automation record or saved decision;
    /// once the user changes the input, their choice is saved and wins over the tag.
    private func adoptTaggedLogInput(_ tag: PreviewMedia.CameraLogTags.Record, for url: URL) {
        let previous = resolvedGrade(for: url, includingSelection: false).input
        PreviewMedia.CameraLogTags.shared.record(tag, for: url)
        let detectedInput = resolvedGrade(for: url, includingSelection: false).input
        // The clip may have been selected before or after library ingest read its tag, so its opening grade is
        // either default. Leave a grade the user has already changed while the clip was loading.
        let untagged = PreviewMedia.defaultInput(for: url, inherited: inheritedInput(for: url), detected: .some(nil))
        if selection == url, decisions[url] == nil,
           librarySlice.edits[LibraryPathKey.normalizedFilePath(url.path)] == nil,
           grade.input == previous || grade.input == untagged,
           detectedInput != grade.input {
            switchingMedia = true
            defer { switchingMedia = false }
            grade.input = detectedInput
        }
        if detectedInput != previous, momentsLoaded {
            moments.cameraLogTagsChanged(for: [url])
        }
    }
}
