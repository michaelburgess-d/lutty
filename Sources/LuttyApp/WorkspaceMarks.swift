import Foundation
import LuttyCore

/// Pick/Reject mark persistence, legacy UserDefaults migration, relinking, and undoable mark transactions (plan 51).
@MainActor
extension Workspace {
    /// Loads marks from `snapshot.marks`, running a one-time migration from legacy `WorkflowStore`
    /// `UserDefaults` marks when the library snapshot has not persisted marks yet. Returns true when
    /// `snapshot` changed and must be saved to `library.sqlite`.
    func loadLibraryMarks() -> Bool {
        let pending = (snapshot.pendingMarkRelinks ?? []).map {
            MediaMarkTable.PendingRelink(source: $0.source, destination: $0.destination, mark: $0.mark)
        }
        let result = MediaMarkTable.loadAndMigrate(
            libraryMarks: snapshot.marks,
            legacyMarks: workflow.legacyMarksForMigration,
            legacyAlreadyMigrated: workflow.legacyMarksAlreadyMigrated,
            pendingRelinks: pending
        )
        workflow.replaceMarks(result.table.persistedMarks)
        libraryMarksLoaded = true
        if result.libraryChanged {
            snapshot.marks = result.table.persistedMarks
            snapshot.pendingMarkRelinks = nil
            if result.shouldClearLegacyStore {
                pendingLegacyMarksMigrationCleanup = true
            }
        } else if result.shouldClearLegacyStore {
            workflow.completeLegacyMarksMigration()
        }
        return result.libraryChanged
    }

    /// Clears legacy `UserDefaults` marks after `library.sqlite` commits the migrated snapshot.
    func finishPendingLegacyMarksCleanupIfNeeded() {
        guard pendingLegacyMarksMigrationCleanup else { return }
        pendingLegacyMarksMigrationCleanup = false
        workflow.completeLegacyMarksMigration()
    }

    /// Mirrors live mark updates from `WorkflowStore` into `LibrarySnapshot` and schedules a library write.
    func persistMarks(_ dictionary: [String: MediaMark]?) {
        let normalized = dictionary.flatMap { $0.isEmpty ? nil : $0 }
        guard snapshot.marks != normalized else { return }
        snapshot.marks = normalized
        scheduleLibraryWrite()
    }

    /// Moves a file's mark during relink in both `WorkflowStore` and `LibrarySnapshot`.
    func relinkMark(from missing: URL, to replacement: URL) {
        if workflow.relinkMark(from: missing, to: replacement) {
            snapshot.marks = workflow.persistedMarks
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
