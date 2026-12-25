import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Taking files out of the project and putting them back. Only the project's list of files changes: originals on disk
/// and saved edits, marks and moments are left alone, so a file that is added again has them all.
@MainActor
extension Workspace {
    static let removeFromProjectLabel = "Remove from Project"

    static func removeFromProjectLabel(_ file: URL?) -> String {
        file.map { VirtualCopyKey.isCopy($0.path) } == true ? "Delete Virtual Copy" : removeFromProjectLabel
    }

    /// What removing `files` keeps and deletes, for the command's help.
    static func removeFromProjectDetail(_ files: Set<URL>) -> String {
        let copies = files.count { VirtualCopyKey.isCopy($0.path) }
        if copies == 0 { return "Originals and edits are kept, so adding a file again brings its edits back." }
        return copies == files.count
            ? "Deletes the edits made to \(copies == 1 ? "this copy" : "these copies"). The original file is kept."
            : "Originals and their edits are kept. The virtual copies and their edits are deleted."
    }

    /// Why `files` can't be removed now, or nil.
    func removeFromProjectProblem(_ files: Set<URL>) -> String? {
        guard let project = activeProject else { return "Open or create a project first." }
        guard !files.isEmpty else { return "Select a file first." }
        guard files.contains(where: media.contains) else { return "This isn’t in the project." }
        if project.isReadOnly { return "This project is open read-only." }
        return projectUseProblem(files)
    }

    /// Set when the Reel or Composite plays one of `files`.
    private func projectUseProblem(_ files: Set<URL>) -> String? {
        RemovedProjectMedia.problem(
            removing: files.sorted { $0.path < $1.path },
            reel: activeProject?.kind == .reel && unifyLoaded ? unify.selection : [],
            composite: activeProject?.kind == .composite
                ? (loadedRecord?.composite.project).map { compositeSourceURLs(from: [$0]) } ?? [] : [],
            collections: collectionsLoaded && supportsCollections ? collections.usedFiles : [],
            clips: clipsLoaded && supportsClips ? clips.usedFiles : [])
    }

    func removeFromProject(_ files: Set<URL>) {
        guard removeFromProjectProblem(files) == nil else { return }
        if cropDraftNeedsConfirmation, let selection, files.contains(selection) {
            leaveCropOrConfirm { [weak self] in self?.removeFromProject(files) }
            return
        }
        LuttyOpenEdits.finish()
        let shown = pictures.filter(files.contains)
        let files = coveringVirtualCopies(picturePairs.covering(files))
        let changes = media.enumerated().filter { files.contains($0.element) }.map {
            EditHistoryMembershipChange(media: $0.element, isAdded: false, position: $0.offset)
        }
        takeOutOfProject(Set(changes.map(\.media)))
        editHistory.record(changes, label: Self.removeFromProjectLabel(shown.count == 1 ? shown[0] : nil))
        scheduleProjectSidecarSave()
        if shown.count == 1, VirtualCopyKey.isCopy(shown[0].path) {
            status = "Deleted the copy “\(shown[0].itemName)”. Its original is still here, and Undo brings the copy back."
            luttyAnnounce(status)
            return
        }
        let name = shown.count == 1 ? shown[0].lastPathComponent : "\(shown.count) files"
        status = "Removed \(name) from the project. The \(changes.count == 1 ? "original and its" : "originals and their") "
            + "edits are kept."
        luttyAnnounce(status)
    }

    /// Adds every removed file again. One that isn't on disk any more stays on the list, and the status bar says so.
    func putBackRemovedFiles() {
        guard !removedMedia.isEmpty else { return }
        add(removedMedia, preservingOrder: true, individually: false)
    }

    /// Files just added that had been removed are in the project again. Undo takes them out.
    func recordReturnOfRemovedFiles(_ added: [URL]) {
        guard !removedMedia.isEmpty else { return }
        let returned = Set(added).intersection(removedMedia)
        guard !returned.isEmpty else { return }
        removedMedia.removeAll(where: returned.contains)
        let restored = coveringVirtualCopies(returned)
        editHistory.record(media.enumerated().filter { restored.contains($0.element) }.map {
            EditHistoryMembershipChange(media: $0.element, isAdded: true, position: $0.offset)
        }, label: "Add to Project")
        scheduleProjectSidecarSave()
    }

    /// Why Undo or Redo can't change which files are in the project, or nil.
    func historyMembershipProblem(
        _ changes: [EditHistoryMembershipChange], renames: [URL: String] = [:]
    ) -> String? {
        if activeProject?.kind != .mediaEdit, changes.contains(where: { VirtualCopyKey.isCopy($0.media.path) }) {
            return "Virtual copies only work in a photo and video project. Change the project type back first."
        }
        return returningCopyNameProblem(changes, renames: renames)
            ?? projectUseProblem(Set(changes.filter { !$0.isAdded }.map(\.media)))
    }

    /// Whether a file going back into the project hasn't had its saved edits read. Shown without them, it would look
    /// unedited, and the next save would write that over them.
    func needsSavedEdits(_ files: [URL]) -> Bool {
        files.contains { !loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath($0.path)) }
    }

    /// Reads the saved edits of `files`, then runs `then`. Nothing changes when they can't be read.
    func loadSavedEdits(_ files: [URL], then: @escaping @MainActor () -> Void) {
        let store = activeLibraryStore
        Task { @MainActor [weak self] in
            await self?.loadLibrarySlice(forFiles: files)
            guard let self, activeLibraryStore === store else { return }
            if needsSavedEdits(files) {
                status = "Their saved edits couldn’t be read, so no files were put back. Try Undo again."
                luttyAnnounce(status)
            } else {
                then()
            }
        }
    }

    /// Applies what Undo or Redo changed. Returns the files that couldn't go back because they aren't on disk any more.
    func applyHistoryMembership(_ changes: [EditHistoryMembershipChange]) -> [URL] {
        guard !changes.isEmpty else { return [] }
        let present = Set(media)
        let leaving = Set(changes.filter { !$0.isAdded }.map(\.media))
        takeOutOfProject(leaving.intersection(present))
        // Undoing past a copy's creation while its file was out of the project. The copy isn't on show, but it is saved.
        let forgotten = Set(changes.filter { !$0.isAdded && !$0.keepsSavedCopy }.map(\.media))
        forgetVirtualCopies(forgotten.subtracting(present))
        var files = media
        var returned: Set<URL> = []
        var lost: [URL] = []
        for change in changes where change.isAdded && !present.contains(change.media) {
            guard let values = try? change.media.mediaFile.resourceValues(forKeys: [.contentModificationDateKey]) else {
                lost.append(change.media)
                continue
            }
            mediaDates[change.media] = values.contentModificationDate
            files.insert(change.media, at: min(change.position, files.count))
            returned.insert(change.media)
            saveReturnedVirtualCopy(change.media)
        }
        if !returned.isEmpty {
            removedMedia.removeAll(where: returned.contains)
            media = files
            unlinkStaleReturningLooks(for: files.filter(returned.contains), excludingFromExisting: returned)
            if selection == nil { select(files.first(where: returned.contains)) }
        }
        scheduleProjectSidecarSave()
        return lost
    }

    private func takeOutOfProject(_ files: Set<URL>) {
        guard !files.isEmpty else { return }
        if let selection, files.contains(selection) {
            let shown = shownMedia
            let after = shown.firstIndex(of: selection).map { shown[$0...] } ?? []
            select(after.first { !files.contains($0) } ?? shown.last { !files.contains($0) }
                ?? pictures.first { !files.contains($0) })
        }
        batchSelection.subtract(files)
        removedMedia += media.filter {
            files.contains($0) && !removedMedia.contains($0) && !VirtualCopyKey.isCopy($0.path)
        }
        forgetVirtualCopies(files)
        media.removeAll(where: files.contains)
        if clipsLoaded { clips.purgeRemovedMedia(files) }
        if unifyLoaded { unify.dropFromEditForMePool(files) }
        for file in files { projectSession.unresolvedMedia.forget(file) }
    }
}
