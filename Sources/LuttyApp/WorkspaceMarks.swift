import Foundation
import LuttyCore
import LuttyProject

/// Pick/Reject mark persistence, legacy UserDefaults migration, relinking, and undoable mark transactions (plan 51).
@MainActor
extension Workspace {
    /// Runs a one-time migration from legacy `WorkflowStore` `UserDefaults` marks and any pending
    /// pre-migration relinks directly into `LibraryStore` v2. Clears the legacy store only after
    /// SQLite commits successfully; leaves it intact on error.
    func migrateLegacyMarksIfNeeded(pendingRelinks: [LibrarySnapshot.MarkRelink]?) async {
        let legacyMarks = workflow.legacyMarksForMigration
        let legacyMigrated = workflow.legacyMarksAlreadyMigrated
        let hasLegacyEntries = !(legacyMarks?.isEmpty ?? true)
        let hasPendingRelinks = !(pendingRelinks?.isEmpty ?? true)
        if !hasLegacyEntries && !hasPendingRelinks {
            if !legacyMigrated {
                workflow.completeLegacyMarksMigration()
            }
            return
        }
        guard let result = try? await activeLibraryStore.migrateLegacyMarks(
            legacyMarks,
            legacyAlreadyMigrated: legacyMigrated,
            pendingRelinks: pendingRelinks
        ) else { return }
        libraryGlobal.pendingMarkRelinks = nil
        if result.shouldClearLegacyStore {
            workflow.completeLegacyMarksMigration()
        }
    }

    /// Mirrors per-delta live mark updates from `WorkflowStore` into the active slice and dirty mutation batch.
    func persistMarkChanges(_ changes: [URL: MediaMark]) {
        guard !changes.isEmpty else { return }
        for (url, mark) in changes {
            let key = LibraryPathKey.normalizedFilePath(url.path)
            librarySlice.marks[key] = mark == .unmarked ? nil : mark
            pendingLibraryMutations.setMark(mark, forFilePath: key)
        }
        scheduleLibraryWrite()
    }

    /// Moves a file's mark during relink in `WorkflowStore`, the active slice, and the dirty mutation batch.
    func relinkMark(from missing: URL, to replacement: URL) {
        let sourceKey = LibraryPathKey.normalizedFilePath(missing.path)
        let destKey = LibraryPathKey.normalizedFilePath(replacement.path)
        guard sourceKey != destKey else { return }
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
    @discardableResult
    func applyMarkChanges(_ changes: [URL: MediaMark], label: String, coalescingKey: String? = nil) -> Bool {
        guard libraryMarksLoaded, !changes.isEmpty else { return false }
        var normalized: [URL: MediaMark] = [:]
        for url in changes.keys.sorted(by: { $0.path < $1.path }) {
            if let value = changes[url] {
                normalized[url.standardizedFileURL] = value
            }
        }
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

    /// Invoked after `markCurrent(_:)` completes: Cull mode's auto-advance (WorkspaceCull.swift).
    func afterMarkingCurrent(_ mark: MediaMark, targets: Set<URL>) {
        cullAfterMarking(mark, targets: targets)
    }
}
