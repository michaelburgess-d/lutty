import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyProject

/// Named copies of one file's edit, saved with it in the project.
extension Workspace {
    func snapshots(for file: URL) -> [EditSnapshot] {
        _ = snapshotsRevision
        return librarySlice.edits[LibraryPathKey.normalizedFilePath(file.path)]?.snapshots ?? []
    }

    /// What went wrong, or nil once the snapshot is taken.
    func takeSnapshot(named name: String, of file: URL) -> String? {
        LuttyOpenEdits.finish()
        finishPendingRetouchCommits()
        if cropEditing { finishCrop() }
        let before = snapshots(for: file)
        do {
            let after = try before.adding(name, edit: libraryEdit(resolvedGrade(for: file), bookmark: nil))
            return changeSnapshots(from: before, to: after, for: file, label: "Take Snapshot “\(after[0].name)”",
                                   done: "Took snapshot “\(after[0].name)”.")
        } catch {
            return FailureText.plainReason(for: error)
        }
    }

    func deleteSnapshot(_ snapshot: EditSnapshot, of file: URL) -> String? {
        let before = snapshots(for: file)
        return changeSnapshots(from: before, to: before.filter { $0.id != snapshot.id }, for: file,
                               label: "Delete Snapshot “\(snapshot.name)”", done: "Deleted snapshot “\(snapshot.name)”.")
    }

    /// Makes the snapshot the file's edit, as one step that Undo takes back.
    func restoreSnapshot(_ snapshot: EditSnapshot, to file: URL) {
        let outcome = applySavedEdit(
            snapshot.edit,
            to: file,
            recordUndo: true,
            undoLabel: "Restore Snapshot “\(snapshot.name)”",
            scope: .media
        )
        status = !outcome.changed
            ? "This file already matches “\(snapshot.name)”."
            : missingStyleWarning(for: outcome.grade) ?? "Restored “\(snapshot.name)”. Undo brings back the edit you had."
        luttyAnnounce(status)
    }

    /// Restores a saved `LibrarySnapshot.Edit` onto `file`, keeping imported style layers,
    /// linked-look isolation, ripple-delete preference and video timeline playback in sync.
    @discardableResult
    func applySavedEdit(
        _ edit: LibrarySnapshot.Edit,
        to file: URL,
        recordUndo: Bool,
        undoLabel: String,
        scope: EditScope? = nil
    ) -> (changed: Bool, grade: Grade) {
        LuttyOpenEdits.finish()
        finishPendingRetouchCommits()
        endBrushing()
        cancelStylePreview()
        endMatchReferenceComparison()
        let resumeCrop = cropEditing
        if resumeCrop { cancelCrop() }
        defer { if resumeCrop, page == .picture { beginCrop() } }

        let before = resolvedGrade(for: file)
        var next = savedGrade(edit, for: file)
        next.layerStyles = importedLayerStyles
        next.timeline.rippleDelete = before.timeline.rippleDelete
        next.lookLink = recordUndo ? LinkedLooks.linkAfterRestoring(next, over: before) : nil
        let sourceTime = before.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration)

        let changed: Bool
        if recordUndo {
            let last = editHistory.availability(.undo).entry?.id
            let change = EditHistoryChange(media: file, before: before, after: next)
            if let resolvedScope = scope ?? change.inferredScope {
                applyGradeChanges(
                    [change],
                    grades: [file: next],
                    label: undoLabel,
                    scope: resolvedScope
                )
            }
            changed = editHistory.availability(.undo).entry?.id != last
        } else {
            var installed = next.refreshingStyles(currentStyles)
            installed.layerStyles = importedLayerStyles
            applyingEditHistory = true
            decisions[file] = installed
            if file == selection {
                let previousCover = grade.reelCover
                grade = installed
                if previousCover != installed.reelCover {
                    exportReelCover = installed.reelCover != nil
                }
                repairEditSelection()
            } else {
                saveDecision(installed, for: file)
            }
            applyingEditHistory = false
            scheduleLibraryWrite()
            changed = true
        }
        // Remember My Tweaks would measure from sliders this edit replaced, so it starts again from these.
        if before.autoMode != next.autoMode { personalAutoBaselines[file] = nil }

        if file == selection, isVideo, before.timeline != grade.timeline {
            let time = sourceTime.flatMap { grade.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration) }
            reloadTimeline(file, at: time ?? 0)
        }
        return (changed, next)
    }

    func applyHistorySnapshots(_ changes: [URL: Data]) {
        for (file, data) in changes {
            guard let list = try? JSONDecoder().decode([EditSnapshot].self, from: data),
                  !updateDeletedVirtualCopy(file, { $0.edit.snapshots = list.isEmpty ? nil : list }) else { continue }
            saveSnapshots(list, for: file)
        }
    }

    static func encoded(_ snapshots: [EditSnapshot]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(snapshots)
    }

    private func changeSnapshots(from before: [EditSnapshot], to after: [EditSnapshot], for file: URL,
                                 label: String, done: String) -> String? {
        guard saveEnabled, let old = Self.encoded(before), let new = Self.encoded(after) else {
            return "Snapshots can’t be changed because this project isn’t being saved."
        }
        guard editHistory.record([EditHistorySnapshotsChange(media: file, before: old, after: new)], label: label) else {
            return nil
        }
        saveSnapshots(after, for: file)
        scheduleLibraryWrite()
        status = done
        luttyAnnounce(done)
        return nil
    }

    private func saveSnapshots(_ list: [EditSnapshot], for file: URL) {
        guard saveEnabled else { return }
        let key = LibraryPathKey.normalizedFilePath(file.path)
        // They are saved with the file's edit, so it has to be there first.
        saveDecision(resolvedGrade(for: file), for: file)
        guard var edit = librarySlice.edits[key] else { return }
        edit.snapshots = list.isEmpty ? nil : list
        librarySlice.edits[key] = edit
        pendingLibraryMutations.setEdit(edit, forFilePath: key)
        snapshotsRevision += 1
    }
}
