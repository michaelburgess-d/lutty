import AppKit
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Second items that show the same file with an edit of their own. A copy sits after its file in `media`, and is saved
/// as an edit under its own path. The project's list of files never names it.
@MainActor
extension Workspace {
    static let createVirtualCopyLabel = "Create Virtual Copy…"
    static let createVirtualCopyDetail = "Add a second version of this file with its own edit. The file itself isn’t copied."

    /// Asks for a name, then makes the copy.
    func askForVirtualCopy(of file: URL) {
        guard virtualCopyProblem(file) == nil else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = freeVirtualCopyName(for: file)
        field.setAccessibilityLabel("Copy name")
        var problem: String?
        repeat {
            let alert = NSAlert()
            alert.messageText = "Create a virtual copy of “\(file.mediaFile.lastPathComponent)”"
            alert.informativeText = problem
                ?? "The copy starts with this edit, and you can then edit each one on its own. The file itself isn’t copied."
            alert.addButton(withTitle: "Create Copy")
            alert.addButton(withTitle: "Cancel")
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            problem = createVirtualCopy(of: file, named: field.stringValue)
        } while problem != nil
    }

    private func virtualCopyNames(of file: URL) -> [String] {
        virtualCopies(of: file.mediaFile).compactMap {
            librarySlice.edits[LibraryPathKey.normalizedFilePath($0.path)]?.virtualCopy?.name
        }
    }

    private func freeVirtualCopyName(for file: URL) -> String {
        VirtualCopy.freeName(taken: virtualCopyNames(of: file))
    }

    /// The copies of `file` that are saved, oldest first.
    func virtualCopies(of file: URL) -> [URL] {
        virtualCopies()[LibraryPathKey.normalizedFilePath(file.path)] ?? []
    }

    private func virtualCopies() -> [String: [URL]] {
        var found: [String: [(url: URL, copy: VirtualCopy)]] = [:]
        for (path, edit) in librarySlice.edits {
            guard let copy = edit.virtualCopy, let parts = VirtualCopyKey.parts(of: path) else { continue }
            VirtualCopyNames.set(copy.name, for: path)
            found[parts.source, default: []].append((URL(fileURLWithPath: path), copy))
        }
        return found.mapValues { list in
            list.sorted { ($0.copy.createdAt, $0.copy.name) < ($1.copy.createdAt, $1.copy.name) }.map(\.url)
        }
    }

    /// Each file followed by its copies.
    func withVirtualCopies(_ files: [URL]) -> [URL] {
        guard activeProject?.kind == .mediaEdit else { return files }
        let copies = virtualCopies()
        guard !copies.isEmpty else { return files }
        return files.flatMap { file in
            let own = copies[LibraryPathKey.normalizedFilePath(file.path)] ?? []
            for copy in own { mediaDates[copy] = mediaDates[file] }
            return [file] + own
        }
    }

    /// Hides copies from the tray when a project stops being Photo & Video, keeping their saved edits untouched.
    func hideVirtualCopies() {
        guard media.contains(where: { VirtualCopyKey.isCopy($0.path) }) else { return }
        let original = selection.map(\.mediaFile)
        if let selection, VirtualCopyKey.isCopy(selection.path) {
            updateSavedDecision()
            select(nil)
        }
        batchSelection = batchSelection.filter { !VirtualCopyKey.isCopy($0.path) }
        media.removeAll { VirtualCopyKey.isCopy($0.path) }
        if selection == nil, let original, media.contains(original) {
            select(original)
        } else if selection == nil {
            select(pictures.first)
        }
    }

    /// Shows saved copies in the tray again when a project becomes Photo & Video.
    func showHiddenVirtualCopies() {
        guard activeProject?.kind == .mediaEdit else { return }
        let originals = media.filter { !VirtualCopyKey.isCopy($0.path) }
        let expanded = withVirtualCopies(originals)
        if expanded != media { media = expanded }
    }

    /// `files`, and the copies in the tray that show one of them: a copy can't stay without its file.
    func coveringVirtualCopies(_ files: Set<URL>) -> Set<URL> {
        files.union(media.filter { VirtualCopyKey.isCopy($0.path) && files.contains($0.mediaFile) })
    }

    /// Why a copy of `file` can't be made now, or nil.
    func virtualCopyProblem(_ file: URL?) -> String? {
        guard let project = activeProject else { return "Open or start a project first." }
        guard project.kind == .mediaEdit else { return "Copies can only be made in a photo and video project." }
        guard let file, media.contains(file) else { return "Select a file in the project first." }
        guard saveEnabled, !project.isReadOnly else {
            return "Copies can’t be made because this project isn’t being saved."
        }
        return nil
    }

    /// Makes a copy that starts with the edit `file` has now, and selects it. Undo deletes it. Returns what went wrong.
    @discardableResult
    func createVirtualCopy(of file: URL, named name: String? = nil) -> String? {
        if let problem = virtualCopyProblem(file) { return problem }
        LuttyOpenEdits.finish()
        finishPendingRetouchCommits()
        if cropEditing { finishCrop() }
        let source = file.mediaFile
        let taken = virtualCopyNames(of: file)
        let copy: VirtualCopy
        do {
            copy = try VirtualCopy(name: name ?? VirtualCopy.freeName(taken: taken), taken: taken)
        } catch {
            return FailureText.plainReason(for: error)
        }
        let sourceKey = LibraryPathKey.normalizedFilePath(source.path)
        let key = VirtualCopyKey.path(copying: sourceKey, id: UUID())
        let url = URL(fileURLWithPath: key)
        // A copy starts unlinked, or changing its look would change the original's too.
        var edit = libraryEdit(resolvedGrade(for: file), bookmark: librarySlice.edits[sourceKey]?.bookmark,
                               includeLookLink: false)
        edit.virtualCopy = copy
        librarySlice.edits[key] = edit
        pendingLibraryMutations.setEdit(edit, forFilePath: key)
        if let defaults = librarySlice.inheritedDefaults[LibraryPathKey.normalizedFilePath(file.path)] {
            librarySlice.inheritedDefaults[key] = defaults
            pendingLibraryMutations.setInheritedDefaults(defaults, forFilePath: key)
        }
        loadedLibraryFiles.insert(key)
        VirtualCopyNames.set(copy.name, for: key)
        mediaDates[url] = mediaDates[source]
        let position = (media.lastIndex { $0.mediaFile == source } ?? media.count - 1) + 1
        media.insert(url, at: position)
        editHistory.record([EditHistoryMembershipChange(media: url, isAdded: true, position: position)],
                           label: "Create Virtual Copy")
        scheduleLibraryWrite()
        select(url)
        status = "Made “\(url.itemName)”. It has its own edit, and uses the same file."
        luttyAnnounce(status)
        return nil
    }

    /// Deletes the saved edits of copies that left while their files stayed. They stay in memory for Undo.
    func forgetVirtualCopies(_ removed: Set<URL>) {
        let gone = removed.filter { VirtualCopyKey.isCopy($0.path) && !removed.contains($0.mediaFile) }
        guard saveEnabled, !gone.isEmpty else { return }
        for copy in gone {
            // The edit being made on screen has to be in memory before its row goes.
            let grade = resolvedGrade(for: copy)
            let key = LibraryPathKey.normalizedFilePath(copy.path)
            let mark = workflow.mark(for: copy)
            if let before = librarySlice.edits[key] {
                var edit = libraryEdit(grade, bookmark: before.bookmark, unknownFields: before.unknownFields)
                edit.snapshots = before.snapshots
                edit.virtualCopy = before.virtualCopy
                projectSession.deletedVirtualCopies[copy] = DeletedVirtualCopy(
                    edit: edit,
                    mark: mark == .unmarked ? nil : mark,
                    moments: librarySlice.momentsByFile[key],
                    postNotes: librarySlice.postNotes[key],
                    enhance: librarySlice.enhanceByFile[key],
                    inheritedDefaults: librarySlice.inheritedDefaults[key],
                    cameraFacts: librarySlice.cameraFacts[key]
                )
            }
            libraryBookmarkTasks.removeValue(forKey: key)?.task.cancel()
            decisions[copy] = nil
            enhanceReceipts[copy] = nil
            librarySlice.edits[key] = nil
            librarySlice.marks[key] = nil
            librarySlice.momentsByFile[key] = nil
            if librarySlice.postNotes.removeValue(forKey: key) != nil { postNotesRevision += 1 }
            if librarySlice.enhanceByFile.removeValue(forKey: key) != nil { enhancePreferenceRevision += 1 }
            librarySlice.inheritedDefaults[key] = nil
            librarySlice.cameraFacts[key] = nil
            pendingLibraryMutations.removeAllRecords(forFilePath: key)
        }
        workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        scheduleLibraryWrite()
    }

    /// Undo or Redo went through changes to a copy that is still deleted afterwards. They are kept with it, for when it
    /// comes back. `false` for a file that isn't a deleted copy.
    func updateDeletedVirtualCopy(_ copy: URL, _ change: (inout DeletedVirtualCopy) -> Void) -> Bool {
        guard var saved = projectSession.deletedVirtualCopies[copy] else { return false }
        change(&saved)
        projectSession.deletedVirtualCopies[copy] = saved
        return true
    }

    /// Why a deleted copy can't come back beside a newer one that has taken its name, or nil.
    func returningCopyNameProblem(_ changes: [EditHistoryMembershipChange]) -> String? {
        let leaving = Set(changes.filter { !$0.isAdded }.map(\.media))
        for copy in changes where copy.isAdded {
            guard let name = projectSession.deletedVirtualCopies[copy.media]?.edit.virtualCopy?.name else { continue }
            let taken = virtualCopies(of: copy.media.mediaFile).contains { other in
                other != copy.media && !leaving.contains(other)
                    && librarySlice.edits[LibraryPathKey.normalizedFilePath(other.path)]?.virtualCopy?.name
                        .localizedCaseInsensitiveCompare(name) == .orderedSame
            }
            if taken { return "This file has another copy called “\(name)” now. Delete that one first, then try again." }
        }
        return nil
    }

    /// Saves a deleted copy again once Undo has put it back.
    func saveReturnedVirtualCopy(_ copy: URL) {
        guard saveEnabled, let saved = projectSession.deletedVirtualCopies.removeValue(forKey: copy) else { return }
        let key = LibraryPathKey.normalizedFilePath(copy.path)
        librarySlice.edits[key] = saved.edit
        pendingLibraryMutations.setEdit(saved.edit, forFilePath: key)
        if let name = saved.edit.virtualCopy?.name { VirtualCopyNames.set(name, for: key) }
        loadedLibraryFiles.insert(key)
        if let mark = saved.mark {
            librarySlice.marks[key] = mark
            pendingLibraryMutations.setMark(mark, forFilePath: key)
            workflow.replaceMarks(librarySlice.marks)
        }
        if let moments = saved.moments {
            librarySlice.momentsByFile[key] = moments
            pendingLibraryMutations.setMoments(moments, forFilePath: key)
        }
        if let notes = saved.postNotes {
            librarySlice.postNotes[key] = notes
            pendingLibraryMutations.setPostNotes(notes, forFilePath: key)
            postNotesRevision += 1
        }
        if let enhance = saved.enhance {
            librarySlice.enhanceByFile[key] = enhance
            pendingLibraryMutations.setEnhance(enhance, forFilePath: key)
            enhancePreferenceRevision += 1
        }
        if let defaults = saved.inheritedDefaults {
            librarySlice.inheritedDefaults[key] = defaults
            pendingLibraryMutations.setInheritedDefaults(defaults, forFilePath: key)
        }
        if let facts = saved.cameraFacts {
            librarySlice.cameraFacts[key] = facts
            pendingLibraryMutations.setCameraFacts(facts, forFilePath: key)
        }
        scheduleLibraryWrite()
    }
}
