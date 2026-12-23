import Foundation
import LuttyCore
import LuttyProject

/// Saving marks, relinking them, and undoable mark transactions (plan 51).
@MainActor
extension Workspace {
    /// Mirrors per-delta live mark updates from `WorkflowStore` into the active slice and dirty mutation batch.
    func persistMarkChanges(_ changes: [URL: MediaMark]) {
        guard !changes.isEmpty else { return }
        noteMarkedByPerson(changes.keys)
        for (url, mark) in changes {
            let key = LibraryPathKey.normalizedFilePath(url.path)
            librarySlice.marks[key] = mark == .unmarked ? nil : mark
            pendingLibraryMutations.setMark(mark, forFilePath: key)
        }
        scheduleLibraryWrite(byPerson: !pictureFacts.isMarkingFromCamera)
    }

    /// Moves a file's mark and camera stars during relink in `WorkflowStore`, the active slice, and the dirty mutation batch.
    func relinkMark(from missing: URL, to replacement: URL) {
        let sourceKey = LibraryPathKey.normalizedFilePath(missing.path)
        let destKey = LibraryPathKey.normalizedFilePath(replacement.path)
        guard sourceKey != destKey else { return }
        // With its stars known, the file is not new, so a mark the person cleared stays cleared.
        if let facts = librarySlice.cameraFacts.removeValue(forKey: sourceKey) {
            librarySlice.cameraFacts[destKey] = facts
            pendingLibraryMutations.removeCameraFacts(forFilePath: sourceKey)
            pendingLibraryMutations.setCameraFacts(facts, forFilePath: destKey)
            picturesChanged()
        }
        if workflow.relinkMark(from: missing, to: replacement) {
            let mark = workflow.mark(for: replacement)
            librarySlice.marks.removeValue(forKey: sourceKey)
            librarySlice.marks[destKey] = mark == .unmarked ? nil : mark
            pendingLibraryMutations.setMark(.unmarked, forFilePath: sourceKey)
            pendingLibraryMutations.setMark(mark, forFilePath: destKey)
        } else if let mark = librarySlice.marks.removeValue(forKey: sourceKey),
                  mark != .unmarked,
                  librarySlice.marks[destKey] == nil {
            librarySlice.marks[destKey] = mark
            pendingLibraryMutations.setMark(.unmarked, forFilePath: sourceKey)
            pendingLibraryMutations.setMark(mark, forFilePath: destKey)
            workflow.replaceMarks(librarySlice.marks.isEmpty ? nil : librarySlice.marks)
        }
    }

    /// Marks one or more items through the undoable history path. Rapid repeated marks on the same single
    /// item within 650 ms coalesce into one undo step; marks on different items or multiple items stay separate.
    @discardableResult
    func markMedia(_ mark: MediaMark, urls: Set<URL>) -> Bool {
        let targets = Set(urls.map(\.standardizedFileURL))
        guard !targets.isEmpty else { return false }
        let changes = Dictionary(uniqueKeysWithValues: targets.map { ($0, mark) })
        let coalescingKey = targets.count == 1 ? targets.first.map(MediaMarkTable.coalescingKey(for:)) : nil
        return applyMarkChanges(changes, label: MediaMarkTable.historyLabel(for: mark), coalescingKey: coalescingKey)
    }

    /// Records a single or bulk mark transaction in `EditHistory` under `.media`, updates `WorkflowStore`,
    /// and persists to `LibraryStore`. Marks are triage state and are never recorded in Automation.
    /// A mark on a RAW covers the JPEG that is the same picture.
    @discardableResult
    func applyMarkChanges(_ changes: [URL: MediaMark], label: String, coalescingKey: String? = nil) -> Bool {
        guard libraryMarksLoaded, !changes.isEmpty else { return false }
        var normalized: [URL: MediaMark] = [:]
        for url in changes.keys.sorted(by: { $0.path < $1.path }) {
            if let value = changes[url] {
                normalized[url.standardizedFileURL] = value
            }
        }
        normalized = picturePairs.covering(normalized)
        let historyChanges = normalized.keys.sorted(by: { $0.path < $1.path }).compactMap { url -> EditHistoryMarkChange? in
            let before = workflow.mark(for: url)
            let after = normalized[url] ?? .unmarked
            guard before != after else { return nil }
            return EditHistoryMarkChange(media: url, before: before, after: after)
        }
        guard !historyChanges.isEmpty else { return false }
        guard editHistory.record(historyChanges, label: label, scope: .media, coalescingKey: coalescingKey) else {
            return false
        }
        let applied = Dictionary(uniqueKeysWithValues: historyChanges.map { ($0.media, $0.after) })
        _ = workflow.applyMarks(applied)
        return true
    }

    /// Applies mark restorations produced by `EditHistory.perform(_:...)` during Undo/Redo.
    func applyHistoryMarks(_ marks: [URL: MediaMark]) {
        guard !marks.isEmpty else { return }
        _ = workflow.applyMarks(marks)
    }
}
