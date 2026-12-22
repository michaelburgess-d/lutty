import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyComposite
import LuttyProject

/// Saved edits: normalized folder-scoped library state, dirty-row persistence, folder defaults, and relinking.
@MainActor
extension Workspace {
    struct PreparedFolderLibrarySlice: Sendable {
        let folderPath: String
        let recursive: Bool
        let extraPaths: Set<String>
        let foundMediaPaths: Set<String>
        let rawSlice: LibraryFolderSlice
    }

    var effectivePendingLibraryMutations: LibraryMutationBatch {
        libraryWrites.unsaved
    }

    private struct MissingReconciliationPlan: Sendable {
        let orderedPaths: [String]
        let resolutions: [String: MissingMediaResolver.Resolution]
        let unmodifiedPaths: Set<String>
        let targetPresence: [String: LibraryFileRecordPresence]
        let targetBookmarks: [String: Data]
        let missingSlice: LibraryFolderSlice
        let skippedUnmountedCount: Int
    }

    @discardableResult
    func loadLibrary(samplesDirectory: URL? = nil) async -> Bool {
        activeSamplesDirectory = samplesDirectory
        // With a project mounted, its `edits.sqlite` slice state is owned by project mount/teardown
        // (`WorkspaceProject.swift`); the app-global assets below were already loaded at startup.
        if let project = projectSession.activeProject {
            saveEnabled = !project.isReadOnly && !isCaptureSession
            libraryMarksLoaded = true
            return true
        }
        let global: LibraryGlobalState
        do {
            // No project is mounted on the Project Hub, so `activeLibraryStore` is the app-global store.
            global = try await activeLibraryStore.loadGlobalState()
        } catch {
            saveEnabled = false
            libraryMarksLoaded = true
            libraryRecoveryMessage = FailureText(
                doing: "read the Lutty library", unaffected: "Library changes last only for this session.", error: error).text
            return false
        }

        let previousGridOrder = libraryGlobal.profileGridOrder
        libraryGlobal = global
        if previousGridOrder != global.profileGridOrder {
            profileGridOrderRevision += 1
        }
        customStyles = global.customStyles ?? []
        placeNames.load(from: global.placeNames)
        recentFolders = Array(
            global.recentFolders
                .prefix(LuttySettings.shared.recentFoldersLimit)
                .map { URL(fileURLWithPath: $0).standardizedFileURL }
        )

        await migrateLegacyMarksIfNeeded(pendingRelinks: global.pendingMarkRelinks)

        // Legacy Composite projects are surfaced on the Project Hub for one-click import instead of being
        // restored into the live workspace, where they would bleed across projects (Plan 101.2). Startup routing
        // runs next, before the Hub is shown, and finds them (`refreshProjectHubState()`).

        let sampleOutcome = await reconcileSampleMissingFiles(samplesDirectory: samplesDirectory)

        let rawStylePaths = global.styles
        let mountableStyles = await Task.detached(priority: .utility) {
            rawStylePaths
                .map { URL(fileURLWithPath: $0).standardizedFileURL }
                .filter { !VolumeSpace.isUnmountedVolumePath($0) }
        }.value
        await addAndWait(mountableStyles, styleOnly: true)

        saveEnabled = true
        libraryMarksLoaded = true
        if sampleOutcome.changed || !effectivePendingLibraryMutations.isEmpty {
            scheduleLibraryWrite()
        }
        if let collision = sampleOutcome.collision {
            status = collision
        }
        return true
    }

    // MARK: - Folder- & File-Scoped Slice Loading

    /// Fetches per-file library state for the opened folder (plus examples, composite sources, unresolved sample
    /// missing entries, and `editHistory` media URLs) without mutating `librarySlice` or `workflow` until installed.
    func fetchLibrarySlice(
        forFolder folder: URL,
        recursive: Bool,
        foundMedia: [URL] = [],
        keeping looseFiles: [URL] = [],
        revision: Int
    ) async -> PreparedFolderLibrarySlice? {
        guard libraryRecoveryMessage == nil else { return nil }
        let folderPath = LibraryPathKey.normalizedFolderPath(folder.path)
        var extraPathsSet: Set<String> = []
        for url in examples {
            extraPathsSet.insert(LibraryPathKey.normalizedFilePath(url.path))
        }
        for url in activeCompositeSourceURLs() + (unifyLoaded ? unify.selection : []) {
            extraPathsSet.insert(LibraryPathKey.normalizedFilePath(url.path))
        }
        for url in sampleMissingFiles + projectSession.unresolvedMedia.missingURLs + looseFiles {
            extraPathsSet.insert(LibraryPathKey.normalizedFilePath(url.path))
        }
        for entry in editHistory.entries {
            for url in entry.media {
                extraPathsSet.insert(LibraryPathKey.normalizedFilePath(url.path))
            }
        }
        let extraPaths = extraPathsSet.sorted()
        let foundMediaPaths = Set(foundMedia.map { LibraryPathKey.normalizedFilePath($0.path) })

        do {
            let slice = try await activeLibraryStore.loadFolder(folderPath, recursive: recursive, keeping: extraPaths)
            guard folderScanRequest == revision else { return nil }
            return PreparedFolderLibrarySlice(
                folderPath: folderPath,
                recursive: recursive,
                extraPaths: extraPathsSet,
                foundMediaPaths: foundMediaPaths,
                rawSlice: slice
            )
        } catch {
            // Keep the current in-memory slice if SQLite read fails.
            return nil
        }
    }

    /// Installs a previously fetched folder slice atomically at the moment the folder's media switches,
    /// re-applying `effectivePendingLibraryMutations` and resetting non-sample missing files.
    func installPreparedFolderLibrarySlice(_ prepared: PreparedFolderLibrarySlice) {
        let folderPath = prepared.folderPath
        let recursive = prepared.recursive
        var extraPaths = prepared.extraPaths
        for entry in editHistory.entries {
            for url in entry.media {
                extraPaths.insert(LibraryPathKey.normalizedFilePath(url.path))
            }
        }
        let effective = effectivePendingLibraryMutations
        let overlaid = prepared.rawSlice.applying(effective) { path in
            if extraPaths.contains(path) { return true }
            if recursive {
                return LibraryPathKey.isDescendant(filePath: path, ofFolderPath: folderPath)
            }
            return LibraryPathKey.parentDirectoryPath(forFilePath: path) == folderPath
        }
        let previousPostNotes = librarySlice.postNotes
        librarySlice = overlaid
        if previousPostNotes != overlaid.postNotes {
            postNotesRevision += 1
        }
        var loaded = prepared.extraPaths
        loaded.formUnion(prepared.foundMediaPaths)
        loaded.formUnion(overlaid.edits.keys)
        loaded.formUnion(overlaid.momentsByFile.keys)
        loaded.formUnion(overlaid.marks.keys)
        loaded.formUnion(overlaid.enhanceByFile.keys)
        loaded.formUnion(overlaid.inheritedDefaults.keys)
        loaded.formUnion(overlaid.postNotes.keys)
        // Changed while the folder was being read, so only their unsaved changes are here. They are read when needed.
        loaded.subtract(extraPaths.subtracting(prepared.extraPaths).subtracting(prepared.foundMediaPaths))
        loadedLibraryFiles = loaded
        workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        missingFiles = missingIncludingUnresolved(sampleMissingFiles)
    }

    /// The files to show as missing: `found`, plus every file the project lists that still can't be found. Those stay
    /// until they are removed or relinked, whichever folder is open.
    func missingIncludingUnresolved(_ found: [URL]) -> [URL] {
        // A file taken out of the project isn't missed when it goes from the disk as well.
        let removed = Set(removedMedia)
        return Self.mergeMissingFileURLs(found.filter { !removed.contains($0) }, projectSession.unresolvedMedia.missingURLs)
    }

    /// Loads per-file library state for specific URLs not yet present in `loadedLibraryFiles`, overlays pending
    /// dirty mutations, and merges the result into `librarySlice`.
    func loadLibrarySlice(forFiles urls: [URL]) async {
        guard libraryRecoveryMessage == nil, !urls.isEmpty else { return }
        var seen: Set<String> = []
        var pathsToLoad: [String] = []
        for url in urls {
            let key = LibraryPathKey.normalizedFilePath(url.path)
            if !loadedLibraryFiles.contains(key), seen.insert(key).inserted {
                pathsToLoad.append(key)
            }
        }
        guard !pathsToLoad.isEmpty else { return }
        let requestedSet = Set(pathsToLoad)

        do {
            let loaded = try await activeLibraryStore.loadFiles(pathsToLoad)
            mergeSliceWithPendingOverlay(loaded, keys: requestedSet)
            loadedLibraryFiles.formUnion(requestedSet)
            workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        } catch {
            // Leave current in-memory slice untouched on read failure.
        }
    }

    /// Asynchronously loads any unloaded file records into `librarySlice` and invokes `onLoaded` on `@MainActor`.
    func prefetchLibraryFiles(_ urls: [URL], onLoaded: (@MainActor () -> Void)? = nil) {
        guard saveEnabled else { return }
        let unloaded = urls.filter { !loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath($0.path)) }
        guard !unloaded.isEmpty else {
            onLoaded?()
            return
        }
        let targetKeys = unloaded.map { LibraryPathKey.normalizedFilePath($0.path) }
        Task { @MainActor [weak self] in
            guard let self, self.saveEnabled else { return }
            await self.loadLibrarySlice(forFiles: unloaded)
            if targetKeys.contains(where: { self.loadedLibraryFiles.contains($0) }) {
                onLoaded?()
            }
        }
    }

    func compositeSourceURLs(from projects: [CompositeProject]) -> [URL] {
        let baseDir = RecordWorkspace.loaded?.composite.baseDirectory
        var seen: Set<URL> = []
        var urls: [URL] = []
        for project in projects {
            for source in project.sources {
                let url = source.resolvedURL(relativeTo: baseDir)
                if seen.insert(url).inserted {
                    urls.append(url)
                }
            }
        }
        return urls
    }

    private func activeCompositeSourceURLs() -> [URL] {
        var projects = libraryGlobal.compositeProjects ?? []
        if let active = RecordWorkspace.loaded?.composite.project, !active.sources.isEmpty {
            projects.append(active)
        }
        return compositeSourceURLs(from: projects)
    }

    private func mergeSliceWithPendingOverlay(_ loaded: LibraryFolderSlice, keys: Set<String>) {
        let previousPostNotes = librarySlice.postNotes
        let effective = effectivePendingLibraryMutations
        let overlaid = loaded.applying(effective) { keys.contains($0) }
        librarySlice.merge(overlaid)
        for path in effective.deleteEdits where keys.contains(path) {
            librarySlice.edits.removeValue(forKey: path)
        }
        for path in effective.deleteMoments where keys.contains(path) {
            librarySlice.momentsByFile.removeValue(forKey: path)
        }
        for path in effective.deleteMarks where keys.contains(path) {
            librarySlice.marks.removeValue(forKey: path)
        }
        for path in effective.deleteEnhance where keys.contains(path) {
            librarySlice.enhanceByFile.removeValue(forKey: path)
        }
        for path in effective.deleteInheritedDefaults where keys.contains(path) {
            librarySlice.inheritedDefaults.removeValue(forKey: path)
        }
        for path in effective.deletePostNotes where keys.contains(path) {
            librarySlice.postNotes.removeValue(forKey: path)
        }
        if librarySlice.postNotes != previousPostNotes {
            postNotesRevision += 1
        }
    }

    // MARK: - Async Lazy Missing-Media Reconciliation

    private func reconcileSampleMissingFiles(samplesDirectory: URL?) async -> (changed: Bool, collision: String?) {
        let candidates: [LibraryTrackedFile]
        let plan: MissingReconciliationPlan
        do {
            candidates = try await activeLibraryStore.loadSampleCandidates()
            guard !candidates.isEmpty else {
                sampleMissingFiles = []
                missingFiles = []
                return (false, nil)
            }
            plan = try await Self.buildMissingReconciliationPlan(
                candidates: candidates,
                presentPaths: [],
                samplesDirectory: samplesDirectory,
                store: activeLibraryStore
            )
        } catch {
            // Abort without mutating missingFiles, sampleMissingFiles, librarySlice, or pendingLibraryMutations.
            return (false, nil)
        }
        let outcome = applyMissingReconciliation(plan)
        sampleMissingFiles = outcome.unresolved.filter {
            MissingMediaResolver.sampleSubpath(from: $0.path) != nil
        }
        missingFiles = outcome.unresolved
        return (outcome.changed, outcome.collision)
    }

    func scheduleFolderMissingReconciliation(
        in folder: URL,
        recursive: Bool,
        presentFiles: Set<URL>,
        revision: Int
    ) {
        missingReconcileTask?.cancel()
        guard saveEnabled else {
            missingReconcileTask = nil
            return
        }
        let folderPath = LibraryPathKey.normalizedFolderPath(folder.path)
        let presentPaths = Set(presentFiles.map { LibraryPathKey.normalizedFilePath($0.path) })
        let samplesDirectory = activeSamplesDirectory

        missingReconcileTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.folderScanRequest == revision {
                    self.missingReconcileTask = nil
                }
            }
            let candidates: [LibraryTrackedFile]
            let plan: MissingReconciliationPlan
            do {
                candidates = try await activeLibraryStore.loadMissingCandidates(
                    in: folderPath,
                    recursive: recursive
                )
                guard !Task.isCancelled, self.folderScanRequest == revision else { return }
                plan = try await Self.buildMissingReconciliationPlan(
                    candidates: candidates,
                    presentPaths: presentPaths,
                    samplesDirectory: samplesDirectory,
                    store: self.activeLibraryStore
                )
            } catch {
                // Abort without mutating missingFiles, sampleMissingFiles, librarySlice, or pendingLibraryMutations.
                return
            }
            guard !Task.isCancelled, self.folderScanRequest == revision else { return }

            let outcome = self.applyMissingReconciliation(plan)
            self.missingFiles = self.missingIncludingUnresolved(self.sampleMissingFiles + outcome.unresolved)
            if outcome.changed {
                self.scheduleLibraryWrite()
            }
            if let collision = outcome.collision {
                self.status = collision
            }
        }
    }

    func checkAllMissingFiles() {
        guard saveEnabled, !checkingMissingFiles else { return }
        missingReconcileTask?.cancel()
        missingReconcileTask = nil
        checkingMissingFiles = true
        let samplesDirectory = activeSamplesDirectory

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.checkingMissingFiles = false }
            _ = await self.flushLibrary()
            let candidates: [LibraryTrackedFile]
            let plan: MissingReconciliationPlan
            do {
                candidates = try await activeLibraryStore.loadAllMissingCandidates()
                plan = try await Self.buildMissingReconciliationPlan(
                    candidates: candidates,
                    presentPaths: [],
                    samplesDirectory: samplesDirectory,
                    store: self.activeLibraryStore
                )
            } catch {
                self.report(error, doing: "check for missing media", unaffected: "The library is unchanged.")
                return
            }
            self.succeeded(doing: "check for missing media")
            let outcome = self.applyMissingReconciliation(plan)
            self.sampleMissingFiles = outcome.unresolved.filter {
                MissingMediaResolver.sampleSubpath(from: $0.path) != nil
            }
            self.addReturnedProjectFiles()
            self.missingFiles = self.missingIncludingUnresolved(outcome.unresolved)
            if outcome.changed {
                self.scheduleLibraryWrite()
            }
            if !self.missingFiles.isEmpty {
                LuttySectionRegistry.open("media.missing")
            }
            if let collision = outcome.collision {
                self.status = collision
            } else {
                self.status = Self.missingCheckStatusMessage(
                    missingCount: self.missingFiles.count,
                    skippedUnmountedCount: plan.skippedUnmountedCount
                )
            }
        }
    }

    /// Adds project files that are back where they were, for example because their disk was connected again.
    private func addReturnedProjectFiles() {
        let returned = projectSession.unresolvedMedia.missingURLs.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard !returned.isEmpty else { return }
        add(returned, preservingOrder: true, individually: false, completion: { [weak self] in
            guard let self else { return }
            for url in returned where media.contains(url) { projectSession.unresolvedMedia.forget(url) }
            missingFiles.removeAll { returned.contains($0) && self.media.contains($0) }
        })
    }

    /// The person removed this missing file, or its edits now belong to `replacement`.
    /// Files just added to the tray that were listed as missing have come back. Left on that list, Remove would delete
    /// the edits of a file that is there.
    func forgetMissing(_ added: [URL]) {
        let listed = Set((missingFiles + projectSession.unresolvedMedia.missingURLs).map(\.standardizedFileURL))
        guard !listed.isEmpty else { return }
        let back = Set(added.map(\.standardizedFileURL).filter {
            listed.contains($0) && FileManager.default.fileExists(atPath: $0.path)
        })
        guard !back.isEmpty else { return }
        projectSession.unresolvedMedia.found(Array(back))
        missingFiles.removeAll { back.contains($0.standardizedFileURL) }
        sampleMissingFiles.removeAll { back.contains($0.standardizedFileURL) }
    }

    private func forgetUnresolved(_ missing: URL, relinkedTo replacement: URL? = nil) {
        guard projectSession.unresolvedMedia.keeps(missing.path) else { return }
        projectSession.unresolvedMedia.forget(missing)
        if let replacement, !media.contains(replacement) { add([replacement]) }
        scheduleProjectSidecarSave()
    }

    private nonisolated static func missingCheckStatusMessage(
        missingCount: Int,
        skippedUnmountedCount: Int
    ) -> String {
        let skippedSuffix: String
        if skippedUnmountedCount > 0 {
            let fileWord = skippedUnmountedCount == 1 ? "file" : "files"
            skippedSuffix = " (skipped \(skippedUnmountedCount) \(fileWord) on unmounted volumes)"
        } else {
            skippedSuffix = ""
        }
        if missingCount == 0 {
            return "No missing media found\(skippedSuffix)."
        }
        let itemWord = missingCount == 1 ? "item" : "items"
        return "Found \(missingCount) missing media \(itemWord)\(skippedSuffix)."
    }

    private nonisolated static func buildMissingReconciliationPlan(
        candidates: [LibraryTrackedFile],
        presentPaths: Set<String>,
        samplesDirectory: URL?,
        store: LibraryStore
    ) async throws -> MissingReconciliationPlan {
        let scan = await Task.detached(priority: .utility) { () -> (
            orderedPaths: [String],
            resolutions: [String: MissingMediaResolver.Resolution],
            unmodifiedPaths: Set<String>,
            skippedUnmountedCount: Int
        ) in
            let sampleIndex = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDirectory)
            var entries: [MissingMediaResolver.MissingEntry] = []
            var unmodified: Set<String> = []
            var existingRecordPaths: Set<String> = []
            var skippedUnmounted = 0

            for candidate in candidates {
                if Task.isCancelled { break }
                let key = LibraryPathKey.normalizedFilePath(candidate.filePath)
                if presentPaths.contains(key) {
                    existingRecordPaths.insert(key)
                    continue
                }
                let fileURL = URL(fileURLWithPath: key)
                if VolumeSpace.isUnmountedVolumePath(fileURL) {
                    skippedUnmounted += 1
                    continue
                }
                if FileManager.default.fileExists(atPath: key) {
                    existingRecordPaths.insert(key)
                    continue
                }
                var stale = false
                var bookmarkURL: URL?
                if let bookmark = candidate.bookmark,
                   let url = try? URL(
                       resolvingBookmarkData: bookmark,
                       options: [.withoutUI, .withoutMounting],
                       relativeTo: nil,
                       bookmarkDataIsStale: &stale
                   ) {
                    let standardized = url.standardizedFileURL
                    if !VolumeSpace.isUnmountedVolumePath(standardized),
                       FileManager.default.fileExists(atPath: standardized.path) {
                        bookmarkURL = standardized
                    }
                }
                let editState = candidate.edit.map(Self.savedEditState(from:))
                let isUnmodified = MissingMediaResolver.isUnmodifiedSampleEdit(
                    path: key,
                    edit: editState,
                    moments: candidate.moments?.moments,
                    mark: candidate.mark,
                    enhance: candidate.enhance,
                    postNotes: candidate.postNotes
                )
                if isUnmodified { unmodified.insert(key) }
                entries.append(.init(path: key, bookmarkResolvedURL: bookmarkURL, isUnmodified: isUnmodified))
            }

            if Task.isCancelled {
                return ([], [:], [], skippedUnmounted)
            }
            let resolved = MissingMediaResolver.resolveMissingPaths(
                entries,
                index: sampleIndex,
                existingRecordPaths: existingRecordPaths
            )
            return (entries.map(\.path), resolved, unmodified, skippedUnmounted)
        }.value

        guard !Task.isCancelled, !scan.orderedPaths.isEmpty else {
            return MissingReconciliationPlan(
                orderedPaths: [],
                resolutions: [:],
                unmodifiedPaths: [],
                targetPresence: [:],
                targetBookmarks: [:],
                missingSlice: LibraryFolderSlice(),
                skippedUnmountedCount: scan.skippedUnmountedCount
            )
        }

        let pathsNeedingRecords = scan.orderedPaths.filter { path in
            if case .prune = scan.resolutions[path] { return false }
            return true
        }
        let missingSlice: LibraryFolderSlice
        if pathsNeedingRecords.isEmpty {
            missingSlice = LibraryFolderSlice()
        } else {
            missingSlice = try await store.loadFiles(pathsNeedingRecords)
        }

        var relinkTargets: [URL] = []
        var seenTargets: Set<String> = []
        for path in scan.orderedPaths {
            if case .relink(let target) = scan.resolutions[path] {
                let standardized = target.standardizedFileURL
                let key = LibraryPathKey.normalizedFilePath(standardized.path)
                if seenTargets.insert(key).inserted {
                    relinkTargets.append(standardized)
                }
            }
        }

        var targetPresence: [String: LibraryFileRecordPresence] = [:]
        for target in relinkTargets {
            try Task.checkCancellation()
            let key = LibraryPathKey.normalizedFilePath(target.path)
            targetPresence[key] = try await store.hasRecords(for: key)
        }

        let targetBookmarks: [String: Data] = relinkTargets.isEmpty ? [:] : await Task.detached(priority: .utility) {
            var bookmarks: [String: Data] = [:]
            for target in relinkTargets {
                if Task.isCancelled { break }
                if let data = try? target.bookmarkData(options: .minimalBookmark) {
                    bookmarks[LibraryPathKey.normalizedFilePath(target.path)] = data
                }
            }
            return bookmarks
        }.value

        return MissingReconciliationPlan(
            orderedPaths: scan.orderedPaths,
            resolutions: scan.resolutions,
            unmodifiedPaths: scan.unmodifiedPaths,
            targetPresence: targetPresence,
            targetBookmarks: targetBookmarks,
            missingSlice: missingSlice,
            skippedUnmountedCount: scan.skippedUnmountedCount
        )
    }

    private func applyMissingReconciliation(
        _ plan: MissingReconciliationPlan
    ) -> (unresolved: [URL], changed: Bool, collision: String?) {
        guard !plan.orderedPaths.isEmpty else { return ([], false, nil) }

        let effective = effectivePendingLibraryMutations
        func isDismissedOrDeletedInMemory(_ path: String) -> Bool {
            let editDeleted = effective.deleteEdits.contains(path) && effective.upsertEdits[path] == nil
            let momentsDeleted = effective.deleteMoments.contains(path) && effective.upsertMoments[path] == nil
            let postNotesDeleted = effective.deletePostNotes.contains(path) && effective.upsertPostNotes[path] == nil
            guard editDeleted || momentsDeleted || postNotesDeleted else { return false }
            let hasEdit = !editDeleted && (effective.upsertEdits[path] != nil || plan.missingSlice.edits[path] != nil)
            let hasMoments = !momentsDeleted && (effective.upsertMoments[path] != nil || plan.missingSlice.momentsByFile[path] != nil)
            let hasPostNotes = !postNotesDeleted && (effective.upsertPostNotes[path] != nil || plan.missingSlice.postNotes[path] != nil)
            return !hasEdit && !hasMoments && !hasPostNotes
        }

        let activePaths = plan.orderedPaths.filter { !isDismissedOrDeletedInMemory($0) }
        guard !activePaths.isEmpty else { return ([], false, nil) }

        let keptKeys = Set(activePaths.filter { path in
            if case .prune = plan.resolutions[path] { return false }
            return true
        })
        if !keptKeys.isEmpty {
            mergeSliceWithPendingOverlay(plan.missingSlice, keys: keptKeys)
            loadedLibraryFiles.formUnion(keptKeys)
        }

        var changed = false
        var collision: String?
        var unresolved: [URL] = []

        for path in activePaths {
            let missing = URL(fileURLWithPath: path).standardizedFileURL
            switch plan.resolutions[path] ?? .missing {
            case .relink(let replacement):
                let canonicalReplacement = replacement.standardizedFileURL
                let targetKey = LibraryPathKey.normalizedFilePath(canonicalReplacement.path)
                if let problem = relinkProblemLocal(
                    missing,
                    to: canonicalReplacement,
                    targetPresence: plan.targetPresence[targetKey]
                ) {
                    if plan.unmodifiedPaths.contains(path), MissingMediaResolver.sampleSubpath(from: path) != nil {
                        removeLibraryRecords(for: missing)
                        changed = true
                    } else {
                        collision = collision ?? problem
                        unresolved.append(missing)
                    }
                } else {
                    applyRelink(missing, to: canonicalReplacement, bookmark: plan.targetBookmarks[targetKey])
                    forgetUnresolved(missing, relinkedTo: canonicalReplacement)
                    changed = true
                }
            case .prune:
                removeLibraryRecords(for: missing)
                changed = true
            case .missing:
                unresolved.append(missing)
            }
        }

        workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        return (Self.mergeMissingFileURLs(unresolved, []), changed, collision)
    }

    private nonisolated static func mergeMissingFileURLs(_ lhs: [URL], _ rhs: [URL]) -> [URL] {
        var seen: Set<String> = []
        var combined: [URL] = []
        for url in lhs + rhs {
            let standardized = url.standardizedFileURL
            let key = LibraryPathKey.normalizedFilePath(standardized.path)
            if seen.insert(key).inserted {
                combined.append(standardized)
            }
        }
        return combined.sorted { $0.path < $1.path }
    }

    private nonisolated static func savedEditState(from edit: LibrarySnapshot.Edit) -> MissingMediaResolver.SavedEditState {
        MissingMediaResolver.SavedEditState(
            input: edit.input,
            look: edit.look,
            technical: edit.technical,
            strength: edit.strength,
            crop: edit.crop,
            rectangle: edit.rectangle,
            customCropRatio: edit.customCropRatio,
            cropVariants: edit.cropVariants,
            geometry: edit.geometry,
            auto: edit.auto,
            autoBias: edit.autoBias,
            shotMatch: edit.shotMatch,
            picture: edit.picture,
            retouch: edit.retouch,
            retouchOperations: edit.retouchOperations,
            styleLayers: edit.styleLayers,
            textOverlays: edit.textOverlays,
            timeline: edit.timeline,
            shotGrades: edit.shotGrades,
            moments: edit.moments,
            audio: edit.audio,
            rendering: edit.rendering,
            stabilisation: edit.stabilisation,
            clipMotion: edit.clipMotion,
            videoFX: edit.videoFX,
            reelCover: edit.reelCover,
            hasUnknownFields: !edit.unknownFields.isEmpty
        )
    }

    // MARK: - Per-File Grade, Moments, Enhance & Place Names

    /// Every imported style at its loaded revision, by identity. Grades captured before a reload, such as undo history,
    /// pass through `Grade.refreshingStyles` with this so they render the current file.
    var currentStyles: [UUID: Cube] {
        Dictionary(looks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func resolvedGrade(for file: URL, includingSelection: Bool = true) -> Grade {
        if includingSelection && file == selection { return grade }
        if let decision = decisions[file] {
            var existing = decision.refreshingStyles(currentStyles)
            existing.layerStyles = importedLayerStyles
            return existing
        }
        if var existing = savedGrade(for: file) {
            existing.layerStyles = importedLayerStyles
            return existing
        }
        return folderDefaultGrade(for: file)
    }

    /// The grade a file starts with before any edit: its folder's input and Auto defaults. Enhance on Open compares
    /// against this to tell an untouched file from one that was edited during the session.
    func folderDefaultGrade(for file: URL) -> Grade {
        let fileKey = LibraryPathKey.normalizedFilePath(file.path)
        let defaults = librarySlice.inheritedDefaults[fileKey]
            ?? currentFolder.flatMap { libraryGlobal.defaults[LibraryPathKey.normalizedFolderPath($0.path)] }
        var result = Grade()
        result.layerStyles = importedLayerStyles
        result.input = PreviewMedia.defaultInput(
            for: file,
            inherited: defaults?.input.flatMap(InputProfile.init(rawValue:))
        )
        result.autoMode = defaults?.auto.flatMap(AutoMode.init(rawValue:)) ?? .folderDefault
        return result
    }

    private func savedGrade(for file: URL) -> Grade? {
        let key = LibraryPathKey.normalizedFilePath(file.path)
        guard let edit = librarySlice.edits[key] else { return nil }
        var restored = Grade()
        // Log profiles return for video and RAW scene development for a Sony RAW still.
        restored.input = (InputProfile(rawValue: edit.input) ?? .display).supported(for: file)
        if GradeEngine.isVideo(file) {
            restored.technicalLook = libraryStyle(edit.technical)
        }
        if restored.technicalLook == nil { restored.unresolvedTechnicalStyle = edit.technical }
        restored.rendering = edit.rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
        restored.look = libraryStyle(edit.look)
        if restored.look == nil { restored.unresolvedCreativeStyle = edit.look }
        restored.strength = edit.strength
        restored.crop = FrameCrop(rawValue: edit.crop) ?? .original
        restored.cropRectangle = edit.rectangle
        // A saved ratio outside the accepted range restores as unset, the crop controls' own default.
        restored.customCropRatio = FrameCrop.validCustomRatio(edit.customCropRatio)
        restored.cropVariants = edit.cropVariants ?? [:]
        restored.geometry = edit.geometry ?? PictureGeometry()
        restored.autoMode = AutoMode(rawValue: edit.auto) ?? .folderDefault
        restored.autoBias = edit.autoBias
        restored.shotMatch = edit.shotMatch
        restored.picture = edit.picture ?? PictureAdjustments()
        restored.retouch = edit.retouch ?? []
        restored.retouchOperations = edit.retouchOperations ?? []
        restored.styleLayers = edit.styleLayers ?? []
        restored.textOverlays = edit.textOverlays ?? []
        restored.timeline = edit.timeline ?? TimelineEdits()
        restored.shotGrades = edit.shotGrades ?? ShotGrades()
        restored.audio = edit.audio ?? AudioEdits()
        if GradeEngine.isVideo(file), let stabilisation = edit.stabilisation {
            restored.stabilisation = stabilisation.clamped
        }
        if GradeEngine.isVideo(file), let clipMotion = edit.clipMotion {
            restored.clipMotion = clipMotion
        }
        if GradeEngine.isVideo(file), let videoFX = edit.videoFX {
            restored.videoFX = videoFX
        }
        restored.reelCover = edit.reelCover
        return restored
    }

    private func libraryStyle(_ token: String?) -> Cube? {
        guard let token else { return nil }
        if let stock = StockLook(rawValue: token) { return Cube(stock: stock) }
        let url = URL(fileURLWithPath: token).standardizedFileURL
        return looks.first { styleFiles[$0.id] == url }
    }

    func styleToken(_ look: Cube?) -> String? {
        guard let look else { return nil }
        if look.kind == .stock { return look.stockLook?.rawValue }
        return styleFiles[look.id]?.path
    }

    func saveDecision(_ decision: Grade, for file: URL) {
        guard saveEnabled else { return }
        let key = LibraryPathKey.normalizedFilePath(file.path)
        let previous = librarySlice.edits[key]
        let bookmark = previous?.bookmark ?? librarySlice.momentsByFile[key]?.bookmark
        var edit = libraryEdit(decision, bookmark: bookmark, unknownFields: previous?.unknownFields ?? [:])
        edit.moments = nil
        librarySlice.edits[key] = edit
        pendingLibraryMutations.setEdit(edit, forFilePath: key)
        if bookmark == nil {
            scheduleBookmarkCapture(for: file, updateEdit: true, updateMoments: false)
        }
    }

    func clipMoments(for file: URL) -> ClipMoments {
        let key = LibraryPathKey.normalizedFilePath(file.path)
        return librarySlice.momentsByFile[key]?.moments ?? librarySlice.edits[key]?.moments ?? ClipMoments()
    }

    func saveMoments(_ moments: ClipMoments, for file: URL) {
        let key = LibraryPathKey.normalizedFilePath(file.path)
        if moments.moments.isEmpty {
            librarySlice.momentsByFile.removeValue(forKey: key)
            pendingLibraryMutations.removeMoments(forFilePath: key)
        } else {
            let bookmark = librarySlice.momentsByFile[key]?.bookmark ?? librarySlice.edits[key]?.bookmark
            let record = LibrarySnapshot.MomentRecord(moments: moments, bookmark: bookmark)
            librarySlice.momentsByFile[key] = record
            pendingLibraryMutations.setMoments(record, forFilePath: key)
            if bookmark == nil, saveEnabled {
                scheduleBookmarkCapture(for: file, updateEdit: false, updateMoments: true)
            }
        }
        if var edit = librarySlice.edits[key], edit.moments != nil {
            edit.moments = nil
            librarySlice.edits[key] = edit
            pendingLibraryMutations.setEdit(edit, forFilePath: key)
        }
        if selection == file, let id = selectedMomentID,
           !moments.moments.contains(where: { $0.id == id && $0.state != .dismissed }) {
            selectedMomentID = nil
        }
    }

    private func scheduleBookmarkCapture(for file: URL, updateEdit: Bool, updateMoments: Bool) {
        guard saveEnabled, updateEdit || updateMoments else { return }
        let standardized = file.standardizedFileURL
        let key = LibraryPathKey.normalizedFilePath(standardized.path)
        if var existing = libraryBookmarkTasks[key] {
            existing.updateEdit = existing.updateEdit || updateEdit
            existing.updateMoments = existing.updateMoments || updateMoments
            libraryBookmarkTasks[key] = existing
            return
        }
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            let bookmark = await Task.detached(priority: .utility) {
                try? standardized.bookmarkData(options: .minimalBookmark)
            }.value
            guard let self else { return }
            guard let current = self.libraryBookmarkTasks[key], current.id == token else { return }
            self.libraryBookmarkTasks.removeValue(forKey: key)
            guard !Task.isCancelled, self.saveEnabled, let bookmark else { return }

            let effective = self.effectivePendingLibraryMutations
            var updated = false
            if var edit = self.librarySlice.edits[key], edit.bookmark == nil {
                edit.bookmark = bookmark
                self.librarySlice.edits[key] = edit
                self.pendingLibraryMutations.setEditBookmark(bookmark, forFilePath: key)
                updated = true
            } else if current.updateEdit, !self.loadedLibraryFiles.contains(key),
                      !effective.deleteEdits.contains(key) {
                self.pendingLibraryMutations.setEditBookmark(bookmark, forFilePath: key)
                updated = true
            }

            if var record = self.librarySlice.momentsByFile[key], record.bookmark == nil {
                record.bookmark = bookmark
                self.librarySlice.momentsByFile[key] = record
                self.pendingLibraryMutations.setMomentsBookmark(bookmark, forFilePath: key)
                updated = true
            } else if current.updateMoments, !self.loadedLibraryFiles.contains(key),
                      !effective.deleteMoments.contains(key) {
                self.pendingLibraryMutations.setMomentsBookmark(bookmark, forFilePath: key)
                updated = true
            }

            if updated {
                self.scheduleLibraryWrite()
            }
        }
        libraryBookmarkTasks[key] = PendingBookmarkCapture(
            id: token,
            task: task,
            updateEdit: updateEdit,
            updateMoments: updateMoments
        )
    }

    /// A file's saved Enhance preferences. A dictionary read with no disk access, so views may call it per render.
    func enhanceRecord(for file: URL) -> EnhanceRecord? {
        librarySlice.enhanceByFile[LibraryPathKey.normalizedFilePath(file.path)]
    }

    /// Declines or allows Enhance steps for a file. This is a preference, never an edit: Undo leaves it alone.
    /// It is kept in memory when the library cannot be saved, and written with the normal library schedule.
    func saveEnhanceDeclined(_ steps: Set<EnhanceStep>, to disabled: Bool, for file: URL) {
        let key = LibraryPathKey.normalizedFilePath(file.path)
        var record = librarySlice.enhanceByFile[key] ?? EnhanceRecord()
        let previous = record
        record.setDeclined(steps, to: disabled)
        guard record != previous else { return }
        librarySlice.enhanceByFile[key] = record.isEmpty ? nil : record
        pendingLibraryMutations.setEnhance(record, forFilePath: key)
        enhancePreferenceRevision += 1
        scheduleLibraryWrite()
    }

    /// Saves resolved place names to the library. Separate from edits so Undo and rendering never read them.
    func persistPlaceNames(_ dictionary: [String: String]?) {
        let normalized = dictionary.flatMap { $0.isEmpty ? nil : $0 }
        guard libraryGlobal.placeNames != normalized else { return }
        libraryGlobal.placeNames = normalized
        pendingLibraryMutations.replacePlaceNames = .some(normalized)
        scheduleLibraryWrite()
    }

    /// Each file's grade as the editor would use it now, with a fingerprint that changes when its edits change, when
    /// an imported style it links to is imported again, or when that style's file is reloaded after changing on disk
    /// at the same path. Styles are stamped with the revision loaded in memory, not the file on disk now, so a plan
    /// keyed before a reload is never reused for the new content. A changed file starts a reload, which plans again
    /// when it finishes. The media file itself is stamped by the Unify tab.
    func unifyGrades(for files: [URL], checkStyleFiles: Bool = true) -> [(grade: Grade, fingerprint: Data)] {
        if checkStyleFiles { reloadChangedStyleFiles() }
        // Unread camera tags are read in the background; a changed default input re-plans through `gradesChanged`.
        inspectCameraTags(files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var stamps: [URL: Data] = [:]
        let layerStyles = importedLayerStyles
        func stamp(_ look: Cube?) -> Data {
            guard let look, look.kind != .stock else { return Data() }
            var result = Data(look.id.uuidString.utf8)
            if let file = styleFiles[look.id] {
                if stamps[file] == nil { stamps[file] = styleRevisions.stamp(file) ?? UnifyWorkspace.fileStamp(file) }
                result += stamps[file] ?? Data()
            }
            return result
        }
        return files.map { file in
            let grade = resolvedGrade(for: file)
            var fingerprint = (try? encoder.encode(libraryEdit(grade, bookmark: nil))) ?? Data()
            fingerprint += Data(grade.styleLayers.compactMap(\.styleKey).compactMap { layerStyles[$0]?.id.uuidString }
                .joined(separator: "|").utf8)
            var linked: [Cube?] = [grade.look, grade.technicalLook]
            linked += grade.styleLayers.map { layer in layer.styleKey.flatMap { layerStyles[$0] } }
            for look in linked { fingerprint += stamp(look) }
            return (grade, fingerprint)
        }
    }

    /// Stable fingerprint of a clip's visual grade excluding `reelCover`, for caching Reel Cover thumbnail decodes.
    func nonReelCoverGradeFingerprint(for source: URL, grade: Grade) -> Data {
        var stripped = grade
        stripped.reelCover = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = (try? encoder.encode(libraryEdit(stripped, bookmark: nil))) ?? Data()
        if let auto = grade.autoAdjustment, let autoData = try? encoder.encode(auto) {
            data += autoData
        }
        if let tokenContext = grade.textTokenContext, let tokenData = try? encoder.encode(tokenContext) {
            data += tokenData
        }
        return data
    }

    private func libraryEdit(
        _ decision: Grade,
        bookmark: Data?,
        unknownFields: [String: LibraryJSONValue] = [:]
    ) -> LibrarySnapshot.Edit {
        .init(
            bookmark: bookmark,
            input: decision.input.rawValue,
            look: styleToken(decision.look) ?? decision.unresolvedCreativeStyle,
            technical: styleToken(decision.technicalLook) ?? decision.unresolvedTechnicalStyle,
            strength: decision.strength,
            crop: decision.crop.rawValue,
            rectangle: decision.cropRectangle,
            customCropRatio: decision.customCropRatio,
            cropVariants: decision.cropVariants.isEmpty ? nil : decision.cropVariants,
            geometry: decision.geometry.isIdentity ? nil : decision.geometry.normalized,
            auto: decision.autoMode.rawValue,
            autoBias: decision.autoBias,
            shotMatch: decision.shotMatch,
            picture: decision.picture,
            retouch: decision.retouch.isEmpty ? nil : decision.retouch,
            retouchOperations: decision.retouchOperations.isEmpty ? nil : decision.retouchOperations,
            styleLayers: decision.styleLayers,
            textOverlays: decision.textOverlays,
            timeline: decision.timeline,
            shotGrades: decision.shotGrades.isEmpty ? nil : decision.shotGrades,
            audio: decision.audio.isNeutral ? nil : decision.audio,
            rendering: decision.rendering == .standard ? nil : decision.rendering.rawValue,
            stabilisation: decision.stabilisation.isDefault ? nil : decision.stabilisation.clamped,
            clipMotion: decision.clipMotion.isNeutral ? nil : decision.clipMotion,
            videoFX: decision.videoFX.isEmpty ? nil : decision.videoFX,
            reelCover: decision.reelCover,
            unknownFields: unknownFields
        )
    }

    func updateSavedDecision() {
        guard saveEnabled, !switchingMedia, let selection else { return }
        saveDecision(grade, for: selection)
        scheduleLibraryWrite()
    }

    // MARK: - Dirty-Row Write Scheduling & Flush

    func scheduleLibraryWrite() {
        // Every committed grade change, including undo and redo applied to an editor that is not on screen, comes
        // through here. A visible Unify tab plans again; unchanged fingerprints leave its storyboard alone.
        if unifyLoaded, page == .unify { unify.gradesChanged() }
        if hasActiveProject && !isCaptureSession {
            projectSession.markUserMutation()
            scheduleProjectSidecarSave()
        }
        guard saveEnabled else { return }
        libraryRevision += 1
        guard !flushingLibrary else { return }
        // Cancelling only drops the wait. A write that has started finishes, and `libraryWrites` runs the next after it.
        writeLibraryTask?.cancel()
        writeLibraryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            _ = await self.writeLibraryRevision()
        }
    }

    var hasDirtyLibrary: Bool {
        saveEnabled && (
            savedLibraryRevision < libraryRevision
                || !libraryWrites.isIdle
                || !libraryBookmarkTasks.isEmpty
        )
    }

    func flushLibrary() async -> Bool {
        finishPendingRetouchCommits()
        guard hasDirtyLibrary else { return true }
        flushingLibrary = true
        defer { flushingLibrary = false }
        if let existingWrite = writeLibraryTask {
            existingWrite.cancel()
            writeLibraryTask = nil
            await existingWrite.value
        }
        while !libraryBookmarkTasks.isEmpty {
            let activeTasks = libraryBookmarkTasks.values.map(\.task)
            for task in activeTasks {
                await task.value
            }
        }
        while saveEnabled && (
            savedLibraryRevision < libraryRevision || !libraryWrites.isIdle
        ) {
            guard await writeLibraryRevision() else { return false }
        }
        return true
    }

    /// Names the automatic save of edits in its failure, and clears that failure when it works again.
    static let savingChanges = "save your changes"

    /// Writes everything pending, after any write already running. `true` means every edit made before the call is on
    /// disk.
    private func writeLibraryRevision() async -> Bool {
        let revision = libraryRevision
        let store = activeLibraryStore
        do {
            try await libraryWrites.write { try await store.saveMutations($0) }
        } catch {
            // Another project may be open by now. Its own saves say how they went.
            guard store === activeLibraryStore else { return false }
            if !Task.isCancelled, flushingLibrary || revision == libraryRevision {
                let tryAgain = LuttyRemedy("Try Again", detail: "Saves your changes again.") { [weak self] in
                    self?.scheduleLibraryWrite()
                }
                report(error, doing: Self.savingChanges, unaffected: "They are still open in Lutty.", next: tryAgain)
            }
            return false
        }
        guard store === activeLibraryStore else { return true }
        if revision > savedLibraryRevision {
            savedLibraryRevision = revision
            succeeded(doing: Self.savingChanges)
        }
        return true
    }

    // MARK: - Folder Defaults & Relinking

    func saveFolderDefaults() {
        guard let currentFolder else { return }
        let folderKey = LibraryPathKey.normalizedFolderPath(currentFolder.path)
        // Update in place so the folder's Enhance on Open and Analyse on Open settings survive.
        var settings = libraryGlobal.defaults[folderKey] ?? .init()
        settings.input = grade.input.rawValue
        settings.auto = grade.autoMode.rawValue
        libraryGlobal.defaults[folderKey] = settings
        pendingLibraryMutations.setFolderDefaults(settings, forFolderPath: folderKey)
        scheduleLibraryWrite()
        status = saveEnabled ? "Saved input and Auto defaults for new media." : "Set defaults for this session."
    }

    func relink(_ missing: URL) {
        guard saveEnabled else { return }
        let panel = NSOpenPanel()
        // A Mac open panel has no visible title bar, so the message carries it.
        panel.title = "Find \(missing.lastPathComponent)"
        panel.message = "Find \(missing.lastPathComponent)"
        panel.prompt = "Relink"
        let extensions = GradeEngine.isVideo(missing) ? MediaFormats.videoExtensions : MediaFormats.stillExtensions
        panel.allowedContentTypes = extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let replacement = panel.url?.standardizedFileURL else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await completeRelink(missing, to: replacement) {
            case .relinked:
                scheduleLibraryWrite()
                add([replacement], completion: { [weak self] in
                    self?.select(replacement)
                })
            case .refused(let reason):
                report(FailureText(doing: "relink the file", unaffected: "Its saved edits are unchanged.", reason: reason))
            case .reported, .notMissing:
                break
            }
        }
    }

    /// Looks for every missing file in one folder, then shows what it found. Nothing is relinked yet.
    func locateMissingFolder() {
        guard saveEnabled, !missingFiles.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.title = "Locate Folder"
        panel.message = "Choose the folder your missing files are in now. Its subfolders are searched too."
        panel.prompt = "Search"
        guard panel.runModal() == .OK, let folder = panel.url?.standardizedFileURL else { return }
        cancelMissingFolderSearch()
        let missing = missingFiles
        let projectFiles = Set(media.map { LibraryPathKey.normalizedFilePath($0.path) })
        let fingerprints = recordedFingerprints()
        missingFolderSearch = MissingFolderSearch(folder: folder, plan: nil)
        missingFolderSearchTask = Task { @MainActor [weak self] in
            let search = Task.detached(priority: .userInitiated) {
                try MissingMediaResolver.folderRelinkPlan(missing: missing, in: folder, projectFiles: projectFiles,
                                                          fingerprints: fingerprints)
            }
            let found = await withTaskCancellationHandler { await search.result } onCancel: { search.cancel() }
            // Cancelled, or another folder was chosen meanwhile.
            guard let self, !Task.isCancelled else { return }
            missingFolderSearchTask = nil
            switch found {
            case .success(let plan):
                let search = MissingFolderSearch(folder: folder, plan: plan)
                missingFolderSearch = search
                succeeded(doing: "search that folder")
                luttyAnnounce(search.summary(missing: missingFiles))
            case .failure(let error):
                missingFolderSearch = nil
                report(error, doing: "search that folder", unaffected: "No file was relinked.")
            }
        }
    }

    /// Stops the search, or puts away what it found. The missing files stay as they are.
    func cancelMissingFolderSearch() {
        missingFolderSearchTask?.cancel()
        missingFolderSearchTask = nil
        if missingFolderSearch != nil { missingFolderSearch = nil }
    }

    /// What the project recorded about its files, by path, to recognise one that has moved.
    private func recordedFingerprints() -> [String: UnifyFileFingerprint] {
        let recorded = (projectSession.activeProject?.manifest.mediaItems ?? []).compactMap { item in
            item.fingerprint.map { (LibraryPathKey.normalizedFilePath(item.absolutePath), $0) }
        }
        return Dictionary(recorded, uniquingKeysWith: { first, _ in first })
    }

    /// Relinks every match that is ticked in the summary.
    func relinkFolderMatches() {
        guard saveEnabled, let search = missingFolderSearch else { return }
        let matches = search.tickedMatches(missing: missingFiles)
        cancelMissingFolderSearch()
        guard !matches.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var relinked: [URL] = []
            var refusals: [String] = []
            for match in matches {
                switch await completeRelink(match.missing, to: match.replacement) {
                case .relinked: relinked.append(match.replacement)
                case .refused(let reason): refusals.append(reason)
                case .reported, .notMissing: break
                }
            }
            let left = MissingFolderSearch.refusalNote(refusals)
            guard !relinked.isEmpty else {
                if !refusals.isEmpty {
                    report(FailureText(doing: "relink the files", unaffected: "Their saved edits are unchanged.", reason: left))
                }
                return
            }
            succeeded(doing: "relink the files")
            let message = "Relinked \(relinked.count) \(relinked.count == 1 ? "file" : "files")."
                + (left.isEmpty ? "" : " " + left)
            scheduleLibraryWrite()
            add(relinked, completion: { [weak self] in
                self?.status = message
                luttyAnnounce(message)
            })
        }
    }

    private enum RelinkOutcome {
        case relinked
        /// Why the replacement can't be used, as a sentence.
        case refused(String)
        /// It failed, and the person has been told.
        case reported
        /// The file was found or removed meanwhile, or the project can't be saved.
        case notMissing
    }

    /// Moves a missing file's edits, moments and marks to `replacement`. The caller saves the library, adds the file
    /// and says why a replacement was refused.
    private func completeRelink(_ missing: URL, to replacement: URL) async -> RelinkOutcome {
        guard saveEnabled else { return .notMissing }
        let canonicalMissing = missing.standardizedFileURL
        let canonicalReplacement = replacement.standardizedFileURL
        guard MediaFiles.isMedia(canonicalReplacement),
              GradeEngine.isVideo(canonicalMissing) == GradeEngine.isVideo(canonicalReplacement),
              canonicalMissing != canonicalReplacement else {
            return .refused(Self.relinkKindProblem)
        }

        let missingKey = LibraryPathKey.normalizedFilePath(canonicalMissing.path)
        let targetKey = LibraryPathKey.normalizedFilePath(canonicalReplacement.path)
        func stillMissing() -> Bool {
            missingFiles.contains { $0 == missing || $0.standardizedFileURL == canonicalMissing }
        }
        guard stillMissing() else { return .notMissing }

        let initialSourceSlice: LibraryFolderSlice
        let initialTargetPresence: LibraryFileRecordPresence
        do {
            initialSourceSlice = try await activeLibraryStore.loadFiles([missingKey])
            initialTargetPresence = try await activeLibraryStore.hasRecords(for: targetKey)
        } catch {
            report(error, doing: "relink the file", unaffected: "Its saved edits are unchanged.")
            return .reported
        }
        guard saveEnabled, stillMissing() else { return .notMissing }

        let initialSourceOverlaid = initialSourceSlice.applying(effectivePendingLibraryMutations) { $0 == missingKey }
        if let problem = relinkProblemLocal(
            canonicalMissing,
            to: canonicalReplacement,
            targetPresence: initialTargetPresence,
            sourceDefaultsOverride: .some(initialSourceOverlaid.inheritedDefaults[missingKey])
        ) {
            return .refused(problem)
        }

        let bookmark = await Task.detached(priority: .utility) {
            try? canonicalReplacement.bookmarkData(options: .minimalBookmark)
        }.value
        guard saveEnabled, stillMissing() else { return .notMissing }

        let freshSourceSlice: LibraryFolderSlice
        let freshTargetPresence: LibraryFileRecordPresence
        do {
            freshSourceSlice = try await activeLibraryStore.loadFiles([missingKey])
            freshTargetPresence = try await activeLibraryStore.hasRecords(for: targetKey)
        } catch {
            report(error, doing: "relink the file", unaffected: "Its saved edits are unchanged.")
            return .reported
        }
        guard saveEnabled, stillMissing() else { return .notMissing }

        let freshSourceOverlaid = freshSourceSlice.applying(effectivePendingLibraryMutations) { $0 == missingKey }
        if let problem = relinkProblemLocal(
            canonicalMissing,
            to: canonicalReplacement,
            targetPresence: freshTargetPresence,
            sourceDefaultsOverride: .some(freshSourceOverlaid.inheritedDefaults[missingKey])
        ) {
            return .refused(problem)
        }

        mergeSliceWithPendingOverlay(freshSourceSlice, keys: [missingKey])
        loadedLibraryFiles.insert(missingKey)

        applyRelink(canonicalMissing, to: canonicalReplacement, bookmark: bookmark)
        forgetUnresolved(canonicalMissing)
        missingFiles.removeAll { $0 == missing || $0.standardizedFileURL == canonicalMissing }
        sampleMissingFiles.removeAll { $0 == missing || $0.standardizedFileURL == canonicalMissing }
        succeeded(doing: "relink the file")
        return .relinked
    }

    /// Whether a missing media entry has user-modified edits, moments, marks, enhance preferences, or post notes.
    func hasSavedEdits(forMissing url: URL) -> Bool {
        let key = LibraryPathKey.normalizedFilePath(url.path)
        let effective = effectivePendingLibraryMutations
        let edit = effective.upsertEdits[key] ?? (effective.deleteEdits.contains(key) ? nil : librarySlice.edits[key])
        let moments = effective.upsertMoments[key]?.moments ?? (effective.deleteMoments.contains(key) ? nil : librarySlice.momentsByFile[key]?.moments)
        let mark = effective.upsertMarks[key] ?? (effective.deleteMarks.contains(key) ? nil : (librarySlice.marks[key] ?? workflow.mark(for: url)))
        let enhance = effective.upsertEnhance[key] ?? (effective.deleteEnhance.contains(key) ? nil : librarySlice.enhanceByFile[key])
        let postNotes = effective.upsertPostNotes[key] ?? (effective.deletePostNotes.contains(key) ? nil : librarySlice.postNotes[key])
        return !MissingMediaResolver.isUnmodifiedSampleEdit(
            path: key,
            edit: edit.map(Self.savedEditState(from:)),
            moments: moments,
            mark: mark,
            enhance: enhance,
            postNotes: postNotes
        )
    }

    /// Removes one missing file entry and its orphaned library records (plan 58).
    func dismissMissingFile(_ missing: URL) {
        let target = missing.standardizedFileURL
        guard missingFiles.contains(where: { $0 == missing || $0.standardizedFileURL == target }) else { return }
        missingFiles.removeAll { $0 == missing || $0.standardizedFileURL == target }
        sampleMissingFiles.removeAll { $0 == missing || $0.standardizedFileURL == target }
        forgetUnresolved(missing)
        removeLibraryRecords(for: missing)
        status = "Removed \(missing.lastPathComponent) from missing media."
        scheduleLibraryWrite()
    }

    /// Removes every missing file entry and its orphaned library records (plan 58).
    func clearMissingFiles() {
        guard !missingFiles.isEmpty else { return }
        let removed = missingFiles
        missingFiles.removeAll()
        sampleMissingFiles.removeAll()
        for url in removed {
            forgetUnresolved(url)
            removeLibraryRecords(for: url)
        }
        status = removed.count == 1
            ? "Removed \(removed[0].lastPathComponent) from missing media."
            : "Cleared \(removed.count) missing media items."
        scheduleLibraryWrite()
    }

    private func removeLibraryRecords(for missing: URL) {
        let standardized = missing.standardizedFileURL
        let key = LibraryPathKey.normalizedFilePath(standardized.path)
        libraryBookmarkTasks.removeValue(forKey: key)?.task.cancel()
        librarySlice.edits.removeValue(forKey: key)
        librarySlice.momentsByFile.removeValue(forKey: key)
        librarySlice.inheritedDefaults.removeValue(forKey: key)
        if librarySlice.enhanceByFile.removeValue(forKey: key) != nil {
            enhancePreferenceRevision += 1
        }
        if librarySlice.postNotes.removeValue(forKey: key) != nil {
            postNotesRevision += 1
        }
        librarySlice.marks.removeValue(forKey: key)
        pendingLibraryMutations.removeAllRecords(forFilePath: key)
        if var pending = libraryGlobal.pendingMarkRelinks {
            pending.removeAll {
                LibraryPathKey.normalizedFilePath($0.source) == key
                    || LibraryPathKey.normalizedFilePath($0.destination) == key
            }
            let normalized: [LibrarySnapshot.MarkRelink]? = pending.isEmpty ? nil : pending
            if libraryGlobal.pendingMarkRelinks != normalized {
                libraryGlobal.pendingMarkRelinks = normalized
                pendingLibraryMutations.pendingMarkRelinks = .some(normalized)
            }
        }
        workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        decisions[missing] = nil
        decisions[standardized] = nil
        enhanceReceipts[missing] = nil
        enhanceReceipts[standardized] = nil
        resetTextTokenMetadata(for: missing)
    }

    private static let relinkKindProblem = "Choose a different file of the same kind."

    func relinkProblemLocal(
        _ missing: URL,
        to replacement: URL,
        targetPresence: LibraryFileRecordPresence? = nil,
        sourceDefaultsOverride: LibrarySnapshot.FolderSettings?? = nil
    ) -> String? {
        let canonicalMissing = missing.standardizedFileURL
        let canonicalReplacement = replacement.standardizedFileURL
        guard MediaFiles.isMedia(canonicalReplacement),
              GradeEngine.isVideo(canonicalMissing) == GradeEngine.isVideo(canonicalReplacement),
              canonicalMissing != canonicalReplacement else {
            return Self.relinkKindProblem
        }
        let sourceKey = LibraryPathKey.normalizedFilePath(canonicalMissing.path)
        let targetKey = LibraryPathKey.normalizedFilePath(canonicalReplacement.path)
        let effective = effectivePendingLibraryMutations

        let sourceDefaults: LibrarySnapshot.FolderSettings? = if let sourceDefaultsOverride {
            sourceDefaultsOverride
        } else {
            librarySlice.inheritedDefaults[sourceKey]
        }
        let targetDefaults: LibrarySnapshot.FolderSettings?
        if effective.deleteInheritedDefaults.contains(targetKey) {
            targetDefaults = nil
        } else {
            targetDefaults = effective.upsertInheritedDefaults[targetKey]
                ?? librarySlice.inheritedDefaults[targetKey]
                ?? targetPresence?.inheritedDefaults
        }
        let hasDifferentDefaults = targetDefaults != nil
            && targetDefaults != LibrarySnapshot.FolderSettings()
            && sourceDefaults != targetDefaults

        let targetHasEdit = effective.upsertEdits[targetKey] != nil
            || librarySlice.edits[targetKey] != nil
            || ((targetPresence?.hasEdit ?? false) && !effective.deleteEdits.contains(targetKey))
        let targetHasMoments = effective.upsertMoments[targetKey] != nil
            || librarySlice.momentsByFile[targetKey] != nil
            || ((targetPresence?.hasMoments ?? false) && !effective.deleteMoments.contains(targetKey))
        let targetHasEnhance = effective.upsertEnhance[targetKey] != nil
            || librarySlice.enhanceByFile[targetKey] != nil
            || ((targetPresence?.hasEnhance ?? false) && !effective.deleteEnhance.contains(targetKey))
        let targetHasMark = workflow.mark(for: canonicalReplacement) != .unmarked
            || (effective.upsertMarks[targetKey] != nil
                && effective.upsertMarks[targetKey] != .unmarked)
            || librarySlice.marks[targetKey] != nil
            || ((targetPresence?.hasMark ?? false) && !effective.deleteMarks.contains(targetKey))
        let targetHasPostNotes = effective.upsertPostNotes[targetKey] != nil
            || librarySlice.postNotes[targetKey] != nil
            || ((targetPresence?.hasPostNotes ?? false) && !effective.deletePostNotes.contains(targetKey))

        guard !targetHasEdit,
              !targetHasMoments,
              !targetHasEnhance,
              !decisions.keys.contains(where: { $0.standardizedFileURL == canonicalReplacement }),
              !editHistory.entries.contains(where: { $0.media.contains(canonicalReplacement) }),
              !targetHasMark,
              !targetHasPostNotes,
              !hasDifferentDefaults,
              !(libraryGlobal.pendingMarkRelinks ?? []).contains(where: {
                  LibraryPathKey.normalizedFilePath($0.source) == targetKey
                      || LibraryPathKey.normalizedFilePath($0.destination) == targetKey
              }) else {
            return "\(canonicalReplacement.lastPathComponent) already has edits or marks of its own, so it can’t replace a missing file."
        }
        return nil
    }

    private func applyRelink(_ missing: URL, to replacement: URL, bookmark: Data?) {
        let canonicalMissing = missing.standardizedFileURL
        let canonicalReplacement = replacement.standardizedFileURL
        let sourceKey = LibraryPathKey.normalizedFilePath(canonicalMissing.path)
        let destKey = LibraryPathKey.normalizedFilePath(canonicalReplacement.path)
        libraryBookmarkTasks.removeValue(forKey: sourceKey)?.task.cancel()
        libraryBookmarkTasks.removeValue(forKey: destKey)?.task.cancel()
        if selection == canonicalReplacement {
            select(nil)
            decisions[canonicalReplacement] = nil
        } else if selection == canonicalMissing {
            select(nil)
        }
        editHistory.relink(from: canonicalMissing, to: canonicalReplacement)
        if var edit = librarySlice.edits.removeValue(forKey: sourceKey) {
            edit.bookmark = bookmark ?? edit.bookmark
            librarySlice.edits[destKey] = edit
            pendingLibraryMutations.removeEdit(forFilePath: sourceKey)
            pendingLibraryMutations.setEdit(edit, forFilePath: destKey)
        } else {
            pendingLibraryMutations.removeEdit(forFilePath: sourceKey)
        }
        if var record = librarySlice.momentsByFile.removeValue(forKey: sourceKey) {
            record.bookmark = bookmark ?? record.bookmark
            librarySlice.momentsByFile[destKey] = record
            pendingLibraryMutations.removeMoments(forFilePath: sourceKey)
            pendingLibraryMutations.setMoments(record, forFilePath: destKey)
        } else {
            pendingLibraryMutations.removeMoments(forFilePath: sourceKey)
        }
        if let decision = decisions.removeValue(forKey: canonicalMissing) {
            decisions[canonicalReplacement] = decision
        }
        if let inherited = librarySlice.inheritedDefaults.removeValue(forKey: sourceKey) {
            librarySlice.inheritedDefaults[destKey] = inherited
            pendingLibraryMutations.removeInheritedDefaults(forFilePath: sourceKey)
            pendingLibraryMutations.setInheritedDefaults(inherited, forFilePath: destKey)
        } else {
            pendingLibraryMutations.removeInheritedDefaults(forFilePath: sourceKey)
        }
        // Enhance preferences follow the file. `relinkProblemLocal` rejects a destination that already has its own.
        if let record = librarySlice.enhanceByFile.removeValue(forKey: sourceKey) {
            librarySlice.enhanceByFile[destKey] = record
            pendingLibraryMutations.setEnhance(EnhanceRecord(), forFilePath: sourceKey)
            pendingLibraryMutations.setEnhance(record, forFilePath: destKey)
            enhancePreferenceRevision += 1
        } else {
            pendingLibraryMutations.setEnhance(EnhanceRecord(), forFilePath: sourceKey)
        }
        loadedLibraryFiles.insert(destKey)
        enhanceReceipts[canonicalMissing] = nil
        resetTextTokenMetadata(for: canonicalMissing)
        resetTextTokenMetadata(for: canonicalReplacement)
        relinkMark(from: canonicalMissing, to: canonicalReplacement)
        relinkPostNotes(from: canonicalMissing, to: canonicalReplacement)
        relinkProfileGridOrder(from: canonicalMissing, to: canonicalReplacement)
    }
}

/// One Locate Folder… search: the folder, what was found once the search ends, and what the person has ticked.
struct MissingFolderSearch: Equatable {
    typealias Selection = MissingMediaResolver.FolderRelinkSelection

    let folder: URL
    let plan: MissingMediaResolver.FolderRelinkPlan?
    var selection: Selection

    init(folder: URL, plan: MissingMediaResolver.FolderRelinkPlan?) {
        self.folder = folder
        self.plan = plan
        selection = Selection(plan ?? .init())
    }

    /// The replacements to choose from, for files that are still missing.
    func choices(missing: [URL]) -> [Selection.Choice] {
        let current = Set(missing.map(\.standardizedFileURL))
        return selection.choices.filter { current.contains($0.match.missing) }
    }

    func tickedMatches(missing: [URL]) -> [MissingMediaResolver.FolderRelinkPlan.Match] {
        choices(missing: missing).filter(selection.isTicked).map(\.match)
    }

    /// False once none of the files it looked for are missing, so an old result doesn't come back with a new folder.
    func isCurrent(missing: [URL]) -> Bool {
        guard let plan else { return true }
        let current = Set(missing.map(\.standardizedFileURL))
        return (plan.matches.map(\.missing) + plan.unclear.map(\.missing) + plan.alreadyInProject.map(\.missing)
            + plan.notFound).contains { current.contains($0) }
    }

    func summary(missing: [URL]) -> String {
        guard let plan else { return "Looking in “\(folder.lastPathComponent)”…" }
        let current = Set(missing.map(\.standardizedFileURL))
        let choices = self.choices(missing: missing)
        let found = choices.count(where: \.isClear)
        let nameOnly = choices.count - found
        let several = plan.unclear.count(where: { $0.candidates.count > 1 && current.contains($0.missing) })
        let used = plan.alreadyInProject.count(where: { current.contains($0.missing) })
        var parts = [found == 0
            ? "No clear match in “\(folder.lastPathComponent)”."
            : "Found \(found) of \(missing.count) missing \(missing.count == 1 ? "file" : "files") in “\(folder.lastPathComponent)”."]
        if nameOnly > 0 {
            parts.append(nameOnly == 1
                ? "1 file has the same name but may be a different one. Check it before you tick it."
                : "\(nameOnly) files have the same name but may be different ones. Check them before you tick them.")
        }
        if several > 0 {
            parts.append(several == 1
                ? "1 has more than one possible match. Relink it by itself."
                : "\(several) have more than one possible match. Relink them one at a time.")
        }
        if used > 0 {
            parts.append(used == 1 ? "1 was found, but it’s in this project already."
                : "\(used) were found, but they’re in this project already.")
        }
        return parts.joined(separator: " ")
    }

    /// Why some files were left, from the reason each one was refused. Empty when none were.
    static func refusalNote(_ reasons: [String]) -> String {
        guard !reasons.isEmpty else { return "" }
        let count = reasons.count == 1 ? "1 file was left." : "\(reasons.count) files were left."
        var shown: [String] = []
        for reason in reasons where !shown.contains(reason) && shown.count < 2 { shown.append(reason) }
        return ([count] + shown).joined(separator: " ")
    }
}
