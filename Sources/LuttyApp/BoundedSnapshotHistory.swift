import Foundation

/// Generic bounded undo/redo stack for immutable value-type editor snapshots.
struct BoundedSnapshotHistory<Snapshot> {
    struct Entry {
        let title: String
        let snapshot: Snapshot
    }

    let maxDepth: Int
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []

    init(maxDepth: Int = 100) {
        self.maxDepth = max(1, maxDepth)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoCount: Int { undoStack.count }
    var redoCount: Int { redoStack.count }

    /// Raw title of the next undo entry, or `nil` when empty.
    var undoTitle: String? { undoStack.last?.title }
    /// Raw title of the next redo entry, or `nil` when empty.
    var redoTitle: String? { redoStack.last?.title }

    /// Menu-formatted undo title (e.g. `"Undo Add Scene"`).
    var undoMenuTitle: String? { undoTitle.map { "Undo \($0)" } }
    /// Menu-formatted redo title (e.g. `"Redo Add Scene"`).
    var redoMenuTitle: String? { redoTitle.map { "Redo \($0)" } }

    /// Records a pre-mutation snapshot under `title`, trimming to `maxDepth` and clearing redo history.
    mutating func record(_ snapshot: Snapshot, title: String) {
        undoStack.append(Entry(title: title, snapshot: snapshot))
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
        redoStack.removeAll()
    }

    /// Pops the latest undo entry, pushing `current` onto the redo stack under the same title.
    mutating func undo(current: Snapshot) -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(Entry(title: entry.title, snapshot: current))
        if redoStack.count > maxDepth {
            redoStack.removeFirst(redoStack.count - maxDepth)
        }
        return entry
    }

    /// Pops the latest redo entry, pushing `current` onto the undo stack under the same title.
    mutating func redo(current: Snapshot) -> Entry? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(Entry(title: entry.title, snapshot: current))
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
        return entry
    }

    /// Clears both undo and redo stacks.
    mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

extension BoundedSnapshotHistory.Entry: Equatable where Snapshot: Equatable {}
extension BoundedSnapshotHistory.Entry: Sendable where Snapshot: Sendable {}
extension BoundedSnapshotHistory: Equatable where Snapshot: Equatable {}
extension BoundedSnapshotHistory: Sendable where Snapshot: Sendable {}
