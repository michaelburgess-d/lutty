import Foundation
import LuttyComposite
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttyProject
import UniformTypeIdentifiers

/// What a relinked file was before, so Undo can put both files back as they were.
struct RelinkedFile {
    /// The missing file's own entry in the project, with the bookmark and fingerprint that find it again.
    var missingRef: ProjectMediaRef?
    /// The entry the replacement is listed under now.
    var ref: ProjectMediaRef
    /// The replacement's entry, when it was in the project already.
    var replacementRef: ProjectMediaRef?
    /// Where the replacement was in the Media Tray, or nil when it wasn't there.
    var wasInTray = false
    var wasRemoved = false
    /// Added by the person, not by reading a folder.
    var missingWasIndividual = false
    var replacementWasIndividual = false
    var isSample = false
}

/// Giving a missing file's place, edits and use in the Reel, Composite and collections to another file, and taking it back.
@MainActor
extension Workspace {
    struct RelinkResult {
        /// The files that took the place of missing ones.
        var relinked: [URL] = []
        /// Why each of the others was left, as a sentence.
        var refusals: [String] = []
    }

    // MARK: Relinking

    /// Relinks every file that can be, as one step to undo. Everything slow comes first, so from the check to the last
    /// change nothing else can happen to the files, and a file that can't be used leaves the others alone. A failure to
    /// read or write has been reported when the result is empty.
    func relinkFiles(_ requested: [ProjectRelink.Move]) async -> RelinkResult {
        let doing = "relink the \(requested.count == 1 ? "file" : "files")"
        let unaffected = "The saved edits are unchanged."
        var result = RelinkResult()
        guard saveEnabled else { return result }
        guard !projectSession.isTransitioning else {
            result.refusals = ["Wait until the project has finished opening or closing."]
            return result
        }
        guard !holdsProjectSidecarSaves else {
            result.refusals = ["Wait until the media has been copied into the project."]
            return result
        }
        var moves: [ProjectRelink.Move] = []
        for move in requested where isMissing(move.missing) {
            if let problem = ProjectRelink.problem(with: moves + [move]) {
                result.refusals.append(problem)
            } else {
                moves.append(move)
            }
        }
        guard !moves.isEmpty else { return result }

        let mountID = projectSession.mountID
        let store = activeLibraryStore
        let replacements = moves.map(\.replacement)
        let packageURL = activeProject?.packageURL ?? FileManager.default.temporaryDirectory
        let (stamps, refs) = await Task.detached(priority: .userInitiated) {
            (replacements.map(UnifyFileFingerprint.resolved),
             ProjectPathResolver.makeMediaRefs(for: replacements, packageURL: packageURL))
        }.value
        await projectSession.prepareMediaRefs(for: media)
        func isStillOpen() -> Bool {
            saveEnabled && projectSession.mountID == mountID && store === activeLibraryStore
                && !holdsProjectSidecarSaves && !projectSession.isTransitioning
        }
        let paths = (moves.map(\.missing) + replacements).map { LibraryPathKey.normalizedFilePath($0.path) }
        var saved = LibraryFolderSlice()
        var savedRevision: Int
        repeat {
            // Reading would open a project's edits again after it was closed.
            guard isStillOpen() else { return result }
            // A write that ends while these are read would be in neither them nor what is still to be written.
            savedRevision = savedLibraryRevision
            do {
                saved = try await store.loadFiles(paths)
            } catch {
                if isStillOpen() { report(error, doing: doing, unaffected: unaffected) }
                return result
            }
        } while savedRevision != savedLibraryRevision
        guard isStillOpen() else { return result }

        var accepted: [(relink: LibraryRelink, move: ProjectRelink.Move, ref: ProjectMediaRef)] = []
        let unsaved = effectivePendingLibraryMutations
        for (index, move) in moves.enumerated() where isMissing(move.missing) {
            guard let relink = LibraryRelink(from: move.missing, to: move.replacement) else { continue }
            guard UnifyFileFingerprint.resolved(move.replacement) == stamps[index] else {
                result.refusals.append("\(move.replacement.lastPathComponent) has just changed. Try again.")
                continue
            }
            let own = saved.applying(unsaved) {
                let source = VirtualCopyKey.sourcePath(of: $0)
                return source == relink.from || source == relink.to
            }
            if let problem = relinkProblem(relink, replacement: move.replacement, own: own) {
                result.refusals.append(problem)
            } else {
                accepted.append((relink, move, refs[index]))
            }
        }
        guard !accepted.isEmpty else { return result }

        var files: [String: RelinkedFile] = [:]
        for (relink, move, ref) in accepted {
            files[relink.from] = relinkedFile(move, ref: ref)
        }
        let map = ProjectPathRemap(files: Dictionary(accepted.map { ($0.relink.from, $0.relink.to) }) { $1 })
        guard saveRelinkedList(map, doing: doing, { manifest in
            for (relink, _, ref) in accepted { manifest.relink(relink.from, to: ref) }
        }) else { return result }

        let shown = selection
        projectSession.relinkedFiles.merge(files) { $1 }
        mergeSliceWithPendingOverlay(saved, keys: Set(accepted.map(\.relink.from)))
        for (relink, move, ref) in accepted {
            loadedLibraryFiles.insert(relink.from)
            replaceMissingFile(move, ref: ref)
        }
        editHistory.record(accepted.map { EditHistoryRelinkChange(from: $0.move.missing, to: $0.move.replacement) },
                           label: accepted.count == 1 ? "Relink File" : "Relink \(accepted.count) Files")
        showAgain(shown, after: accepted.map(\.move))
        finishSavingRelinkedFiles()
        succeeded(doing: doing)
        result.relinked = accepted.map(\.move.replacement)
        return result
    }

    /// Taking a file off the screen while its edits move leaves nothing selected. This selects it again, where it is now.
    func showAgain(_ shown: URL?, after moves: [ProjectRelink.Move]) {
        guard selection == nil, let shown else { return }
        let place = moves.lazy.compactMap {
            VirtualCopyKey.relinkedURL(for: shown.standardizedFileURL, from: $0.missing, to: $0.replacement)
        }.first ?? shown
        if media.contains(place) { select(place) }
    }

    /// Relinks tray files that were moved or renamed while the project was open, when the project can still find them.
    /// `gone` is what is still missing afterwards. A file on a disk that isn't connected is left alone.
    func followMovedFiles(_ files: [URL]) async -> (result: RelinkResult, gone: [URL]) {
        guard let project = activeProject else { return (RelinkResult(), []) }
        let manifest = project.manifest
        let packageURL = project.packageURL
        let (gone, moves) = await Task.detached(priority: .userInitiated) {
            let gone = files.filter {
                !VolumeSpace.isUnmountedVolumePath($0) && !FileManager.default.fileExists(atPath: $0.path)
            }
            return (gone, ProjectRelink.movedFiles(gone, in: manifest, packageURL: packageURL))
        }.value
        guard !moves.isEmpty else { return (RelinkResult(), gone) }
        let result = await relinkFiles(moves)
        let followed = moves.filter { result.relinked.contains($0.replacement) }
        return (result, gone.filter { file in !followed.contains { $0.missing == file.standardizedFileURL } })
    }

    /// Opening `url` failed. When its file was moved, this follows it, or offers to find it. `false` for any other failure.
    func openFailedForMovedFile(_ url: URL, job: UUID? = nil) -> Bool {
        let file = url.mediaFile
        guard media.contains(file), !FileManager.default.fileExists(atPath: file.path) else { return false }
        Task { [weak self] in
            guard let self else { return }
            let result = await followMovedFiles([file]).result
            if let found = result.relinked.first {
                if let job { jobs.finish(job, state: .cancelled) }
                succeeded(doing: "open this file")
                status = "\(file.lastPathComponent) was moved. Its edits are now with \(found.path)."
                luttyAnnounce(status)
                return
            }
            // Something else may have found it, or put it back, while this looked.
            guard media.contains(file), !FileManager.default.fileExists(atPath: file.path) else {
                if let job { jobs.finish(job, state: .cancelled) }
                return
            }
            let reason = result.refusals.first ?? (VolumeSpace.isUnmountedVolumePath(file)
                ? "Its disk isn’t connected."
                : "\(file.lastPathComponent) was moved, renamed or deleted.")
            let find = LuttyRemedy("Find File…", detail: "Choose where this file is now.") { [weak self] in
                self?.relink(file)
            }
            report(FailureText(doing: "open this file", unaffected: "Its edits are kept.", reason: reason),
                   next: find, job: job, blocksViewing: selection?.mediaFile == file)
        }
        return true
    }

    /// Asks where a Composite source's file is now. A file the project lists is relinked everywhere it is used; one that
    /// only Composite knows changes there.
    func findFile(of source: CompositeSource, in composite: CompositeWorkspace) {
        let missing = composite.resolvedURL(for: source)
        guard !isMissing(missing) else { return relink(missing) }
        guard saveEnabled else { return }
        let types: [UTType] = source.isStillImage ? [.image] : source.role.isAudioOnly ? [.audio, .movie] : [.movie]
        let title = "Find \(missing.lastPathComponent)"
        guard let file = FileDialogService.chooseFile(
            allowedContentTypes: types, title: title, message: title, prompt: "Relink") else { return }
        composite.replaceMissingFile(of: source, with: file)
        status = "Relinked \(missing.lastPathComponent)."
        luttyAnnounce(status)
    }

    /// Whether the project lists `file` and it is gone, which may have happened since the project was opened.
    private func isMissing(_ file: URL) -> Bool {
        missingFiles.contains { $0 == file || $0.standardizedFileURL == file }
            || (media.contains(file) && !FileManager.default.fileExists(atPath: file.mediaFile.path))
    }

    /// The file is in neither the tray nor the missing list any more.
    func takeOut(_ file: URL) {
        batchSelection = batchSelection.filter { $0.mediaFile != file }
        media.removeAll { $0.mediaFile == file }
        projectSession.unresolvedMedia.forget(file)
        missingFiles.removeAll { $0.standardizedFileURL == file }
        sampleMissingFiles.removeAll { $0.standardizedFileURL == file }
    }

    private func relinkedFile(_ move: ProjectRelink.Move, ref: ProjectMediaRef) -> RelinkedFile {
        func listed(_ url: URL) -> ProjectMediaRef? {
            let key = LibraryPathKey.normalizedFilePath(url.path)
            return activeProject?.manifest.mediaItems.first {
                LibraryPathKey.normalizedFilePath($0.absolutePath) == key
            }
        }
        return RelinkedFile(
            missingRef: listed(move.missing), ref: ref, replacementRef: listed(move.replacement),
            wasInTray: media.contains(move.replacement), wasRemoved: removedMedia.contains(move.replacement),
            missingWasIndividual: individuallyAddedFiles.contains(move.missing),
            replacementWasIndividual: individuallyAddedFiles.contains(move.replacement),
            isSample: sampleMissingFiles.contains { $0.standardizedFileURL == move.missing })
    }

    /// Everything in memory that follows a relink: the edits, the Reel and Composite, the tray and the missing list.
    private func replaceMissingFile(_ move: ProjectRelink.Move, ref: ProjectMediaRef) {
        applyRelink(move.missing, to: move.replacement, bookmark: ref.bookmarkData)
        takeOut(move.missing)
        removedMedia.removeAll { $0 == move.replacement }
        if individuallyAddedFiles.remove(move.missing) != nil { individuallyAddedFiles.insert(move.replacement) }
        if let index = media.firstIndex(of: move.replacement) {
            let copies = activeProject?.kind == .mediaEdit
                ? virtualCopies(of: move.replacement).filter { !media.contains($0) }
                : []
            if !copies.isEmpty {
                for copy in copies { mediaDates[copy] = mediaDates[move.replacement] }
                media.insert(contentsOf: copies, at: index + 1)
            }
            return
        }
        show(move.replacement, at: trayPosition(of: move.replacement))
        inspectCameraTags([move.replacement], refresh: true)
    }

    private func show(_ file: URL, at position: Int) {
        mediaDates[file] = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        media.insert(contentsOf: withVirtualCopies([file]), at: min(position, media.count))
    }

    /// Where a file that isn't in the tray belongs, from its place in the project.
    private func trayPosition(of file: URL) -> Int {
        let key = LibraryPathKey.normalizedFilePath(file.path)
        let items = (activeProject?.manifest.mediaItems ?? []).map { LibraryPathKey.normalizedFilePath($0.absolutePath) }
        guard let place = items.firstIndex(of: key) else { return media.count }
        let before = Set(items[..<place])
        return media.lastIndex { before.contains(LibraryPathKey.normalizedFilePath($0.path)) }.map { $0 + 1 } ?? 0
    }

    /// Why `replacement` can't take a missing file's place, or nil. `own` holds what is saved for both of them.
    private func relinkProblem(_ relink: LibraryRelink, replacement: URL, own: LibraryFolderSlice) -> String? {
        if relink.replacementHasOwnWork(in: own, pending: effectivePendingLibraryMutations, saved: nil,
                                        movingDefaults: own.inheritedDefaults[relink.from]) || isEditedNow(replacement) {
            return ProjectRelink.ownWorkProblem(replacement)
        }
        return ProjectRelink.useProblem(
            replacement, reel: unifyLoaded ? unify.commit : nil, composite: loadedRecord?.composite.project,
            compositeFolder: loadedRecord?.composite.baseDirectory,
            record: loadedRecord?.recordStateForRelinkCheck,
            collections: collectionsLoaded ? collections.store : nil,
            clips: clipsLoaded ? clips.store : nil)
    }

    /// Whether `file` has marks or steps to undo. Edits are saved as they are made, so `replacementHasOwnWork` finds them;
    /// `decisions` also holds every file that was only looked at.
    private func isEditedNow(_ file: URL) -> Bool {
        editHistory.entries.contains { $0.media.contains { $0.mediaFile == file } }
            || workflow.mark(for: file) != .unmarked
            || virtualCopies(of: file).contains { workflow.mark(for: $0) != .unmarked }
    }

    /// The check for a file Lutty found again by itself.
    func relinkProblemLocal(
        _ missing: URL, to replacement: URL, targetPresence: LibraryFileRecordPresence?
    ) -> String? {
        let replacement = replacement.standardizedFileURL
        guard MediaFiles.isMedia(replacement), GradeEngine.isVideo(missing) == GradeEngine.isVideo(replacement),
              let relink = LibraryRelink(from: missing, to: replacement) else { return ProjectRelink.kindProblem }
        let hasOwnWork = relink.replacementHasOwnWork(
            in: librarySlice, pending: effectivePendingLibraryMutations, saved: targetPresence,
            movingDefaults: librarySlice.inheritedDefaults[relink.from])
        return hasOwnWork || isEditedNow(replacement) ? ProjectRelink.ownWorkProblem(replacement) : nil
    }

    /// Moves everything saved for `missing`, and every use of it, to `replacement`.
    /// - Parameter dropsOldBookmark: the saved bookmark finds the file `missing` names, which is wrong when undoing.
    func applyRelink(_ missing: URL, to replacement: URL, bookmark: Data?, dropsOldBookmark: Bool = false) {
        let missing = missing.standardizedFileURL
        let replacement = replacement.standardizedFileURL
        guard let relink = LibraryRelink(from: missing, to: replacement) else { return }
        libraryBookmarkTasks.removeValue(forKey: relink.from)?.task.cancel()
        libraryBookmarkTasks.removeValue(forKey: relink.to)?.task.cancel()
        if selection == replacement {
            select(nil)
        } else if selection?.mediaFile == missing {
            select(nil)
        }
        // It may have been looked at before, which keeps an edit in memory that would hide the one it gets now.
        decisions[replacement] = nil
        let copies = virtualCopies(of: missing)
        var movedOldByNew: [String: String] = [relink.to: relink.from]
        for copy in copies {
            let oldKey = LibraryPathKey.normalizedFilePath(copy.path)
            let moved = URL(fileURLWithPath: relink.pathRemap.newPath(for: copy.path) ?? copy.path)
            let movedKey = LibraryPathKey.normalizedFilePath(moved.path)
            movedOldByNew[movedKey] = oldKey
            libraryBookmarkTasks.removeValue(forKey: oldKey)?.task.cancel()
            decisions[moved] = decisions.removeValue(forKey: copy)
            let copyMark = workflow.mark(for: copy)
            if copyMark != .unmarked { librarySlice.marks[oldKey] = copyMark }
            if let name = librarySlice.edits[oldKey]?.virtualCopy?.name { VirtualCopyNames.set(name, for: movedKey) }
            loadedLibraryFiles.insert(movedKey)
        }
        for (copy, saved) in projectSession.deletedVirtualCopies where copy.mediaFile == missing {
            guard let moved = VirtualCopyKey.relinkedURL(for: copy, from: missing, to: replacement) else { continue }
            projectSession.deletedVirtualCopies.removeValue(forKey: copy)
            var updated = saved
            updated.edit.bookmark = bookmark ?? (dropsOldBookmark ? nil : updated.edit.bookmark)
            updated.moments?.bookmark = bookmark ?? (dropsOldBookmark ? nil : saved.moments?.bookmark)
            projectSession.deletedVirtualCopies[moved] = updated
            let movedKey = LibraryPathKey.normalizedFilePath(moved.path)
            if let name = updated.edit.virtualCopy?.name { VirtualCopyNames.set(name, for: movedKey) }
            loadedLibraryFiles.insert(movedKey)
        }
        // Any of them can name the file as the reference of its Shot Match.
        for (copy, saved) in projectSession.deletedVirtualCopies {
            guard let edit = try? relink.pathRemap.updated(saved.edit) else { continue }
            projectSession.deletedVirtualCopies[copy]?.edit = edit
        }
        editHistory.relink(from: missing, to: replacement)
        if let decision = decisions.removeValue(forKey: missing) {
            decisions[replacement] = decision
        }
        let movesEnhance = librarySlice.enhanceByFile[relink.from] != nil
        let movesNotes = librarySlice.postNotes[relink.from] != nil
        let movesFacts = librarySlice.cameraFacts[relink.from] != nil
        var movesSnapshots = !(librarySlice.edits[relink.from]?.snapshots ?? []).isEmpty
            || !(librarySlice.edits[relink.to]?.snapshots ?? []).isEmpty
            || copies.contains { copy in
                !(librarySlice.edits[LibraryPathKey.normalizedFilePath(copy.path)]?.snapshots ?? []).isEmpty
            }
        let mark = workflow.mark(for: missing)
        if mark != .unmarked { librarySlice.marks[relink.from] = mark }
        let editsBefore = librarySlice.edits
        relink.apply(to: &librarySlice, pending: &pendingLibraryMutations, bookmark: bookmark,
                     dropsOldBookmark: dropsOldBookmark)
        let rewritten = librarySlice.edits.filter { path, edit in
            if let oldKey = movedOldByNew[path] {
                return editsBefore[oldKey].flatMap { try? relink.pathRemap.updated($0) } != nil
            }
            return editsBefore[path] != edit
        }
        if !rewritten.isEmpty {
            for (url, decision) in decisions { decisions[url] = decision.movingReferences(relink.pathRemap.newPath) }
            if let selection, rewritten[LibraryPathKey.normalizedFilePath(selection.path)] != nil {
                // The relink is the step to undo, not what it does to the edit on screen.
                let wasApplying = applyingEditHistory
                applyingEditHistory = true
                grade = grade.movingReferences(relink.pathRemap.newPath)
                applyingEditHistory = wasApplying
            }
            if rewritten.contains(where: { editsBefore[movedOldByNew[$0.key] ?? $0.key]?.snapshots != $0.value.snapshots }) {
                movesSnapshots = true
            }
        }
        loadedLibraryFiles.insert(relink.to)
        if movesEnhance { enhancePreferenceRevision += 1 }
        if movesNotes { postNotesRevision += 1 }
        if movesSnapshots { snapshotsRevision += 1 }
        if movesFacts { picturesChanged() }
        workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        if let orders = libraryGlobal.profileGridOrder, let moved = relink.updated(profileGridOrder: orders) {
            libraryGlobal.profileGridOrder = moved
            pendingLibraryMutations.profileGridOrder = .some(moved)
            profileGridOrderRevision += 1
        }
        enhanceReceipts[missing] = nil
        resetTextTokenMetadata(for: missing)
        resetTextTokenMetadata(for: replacement)
        relinkCompositions(relink.pathRemap)
    }

    /// Points the project's Reel, Composite, Record attachments and collections at the new files, along with the steps to
    /// undo in them.
    private func relinkCompositions(_ moves: ProjectPathRemap) {
        projectSession.relinks = projectSession.relinks.followed(by: moves)
        if unifyLoaded { unify.relink(moves) }
        loadedRecord?.composite.relink(moves)
        loadedRecord?.relink(moves)
        if collectionsLoaded { collections.relink(moves) }
        if clipsLoaded { clips.relink(moves) }
    }

    // MARK: Undo and Redo

    /// Why Undo or Redo can't move these files now, or nil.
    func historyRelinkProblem(_ relinks: [EditHistoryRelinkChange], _ direction: EditDirection) -> String? {
        guard !relinks.isEmpty else { return nil }
        guard saveEnabled else { return "This project can’t be changed now." }
        guard !holdsProjectSidecarSaves else { return "Wait until the media has been copied into the project." }
        for change in relinks {
            guard let relink = LibraryRelink(from: change.from, to: change.to) else { continue }
            let name = change.to.lastPathComponent
            if direction == .undo {
                if media.contains(change.to) || removedMedia.contains(change.to) {
                    return "\(name) is back, so relinking it can’t be undone."
                }
            } else if !FileManager.default.isReadableFile(atPath: change.to.path) {
                return "\(name) isn’t where it was, so the file can’t be relinked again."
            }
            if let problem = relinkProblem(relink, replacement: change.to, own: librarySlice) { return problem }
        }
        return nil
    }

    private static func relinkAction(_ direction: EditDirection) -> String {
        direction == .undo ? "undo the relink" : "relink the files again"
    }

    /// Lists the files as they will be, before anything else follows. `false` when that can't be written.
    func saveHistoryRelinks(_ relinks: [EditHistoryRelinkChange], _ direction: EditDirection) -> Bool {
        guard !relinks.isEmpty else { return true }
        let moves = relinks.reduce(ProjectPathRemap()) { moves, change in
            guard let relink = LibraryRelink(from: change.from, to: change.to) else { return moves }
            return moves.followed(by: relink.pathRemap)
        }
        let parent = activeProject?.packageURL.deletingLastPathComponent()
        /// The project may have been saved somewhere else since.
        func placed(_ ref: ProjectMediaRef) -> ProjectMediaRef {
            var ref = ref
            if ref.packageRelativePath == nil {
                ref.siblingRelativePath = parent.flatMap {
                    ProjectPathResolver.relativePath(from: $0, to: URL(fileURLWithPath: ref.absolutePath))
                }
            }
            return ref
        }
        return saveRelinkedList(moves, doing: Self.relinkAction(direction)) { manifest in
            for change in relinks {
                let from = LibraryPathKey.normalizedFilePath(change.from.path)
                let to = LibraryPathKey.normalizedFilePath(change.to.path)
                if direction == .redo {
                    if let file = projectSession.relinkedFiles[from] { manifest.relink(from, to: placed(file.ref)) }
                } else if let file = projectSession.relinkedFiles[to] {
                    if let missing = file.missingRef {
                        manifest.relink(from, to: placed(missing))
                    } else {
                        manifest.mediaItems.removeAll { LibraryPathKey.normalizedFilePath($0.absolutePath) == from }
                    }
                    if file.wasInTray, let own = file.replacementRef { manifest.mediaItems.append(placed(own)) }
                }
            }
        }
    }

    /// Applies what Undo or Redo relinked, after everything else in the same step. Returns the files it changed.
    func applyHistoryRelinks(_ relinks: [EditHistoryRelinkChange], _ direction: EditDirection) -> [URL] {
        guard !relinks.isEmpty else { return [] }
        for change in relinks {
            if direction == .redo {
                let key = LibraryPathKey.normalizedFilePath(change.from.path)
                let move = ProjectRelink.Move(missing: change.from, replacement: change.to)
                if let ref = projectSession.relinkedFiles[key]?.ref { replaceMissingFile(move, ref: ref) }
            } else {
                putBackMissingFile(change.to, from: change.from)
            }
        }
        if selection == nil { select(pictures.first) }
        finishSavingRelinkedFiles()
        succeeded(doing: Self.relinkAction(direction))
        return relinks.map(\.to)
    }

    private func putBackMissingFile(_ missing: URL, from replacement: URL) {
        guard let file = projectSession.relinkedFiles[LibraryPathKey.normalizedFilePath(missing.path)] else { return }
        applyRelink(replacement, to: missing, bookmark: file.missingRef?.bookmarkData, dropsOldBookmark: true)
        let position = media.firstIndex(of: replacement)
        if !file.wasInTray {
            takeOut(replacement)
            if file.wasRemoved { removedMedia.append(replacement) }
        } else {
            batchSelection = batchSelection.filter { !(VirtualCopyKey.isCopy($0.path) && $0.mediaFile == replacement) }
            media.removeAll { VirtualCopyKey.isCopy($0.path) && $0.mediaFile == replacement }
        }
        if !file.replacementWasIndividual { individuallyAddedFiles.remove(replacement) }
        if file.missingWasIndividual { individuallyAddedFiles.insert(missing) }
        if FileManager.default.fileExists(atPath: missing.path) {
            // Its disk is connected again.
            show(missing, at: position ?? media.count)
            return
        }
        if file.missingRef != nil { projectSession.unresolvedMedia.markMissing(missing) }
        if file.isSample { sampleMissingFiles.append(missing) }
        if !missingFiles.contains(missing) { missingFiles = (missingFiles + [missing]).sorted { $0.path < $1.path } }
    }
}
