import Foundation

/// Generic bounded undo/redo stack for immutable value-type editor snapshots.
package struct BoundedSnapshotHistory<Snapshot> {
    package struct Entry {
        package let title: String
        package let snapshot: Snapshot
    }

    package let maxDepth: Int
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []

    package init(maxDepth: Int = 100) {
        self.maxDepth = max(1, maxDepth)
    }

    package var canUndo: Bool { !undoStack.isEmpty }
    package var canRedo: Bool { !redoStack.isEmpty }
    package var undoCount: Int { undoStack.count }
    package var redoCount: Int { redoStack.count }

    /// Raw title of the next undo entry, or `nil` when empty.
    package var undoTitle: String? { undoStack.last?.title }
    /// Raw title of the next redo entry, or `nil` when empty.
    package var redoTitle: String? { redoStack.last?.title }

    /// Menu-formatted undo title (e.g. `"Undo Add Scene"`).
    package var undoMenuTitle: String? { undoTitle.map { "Undo \($0)" } }
    /// Menu-formatted redo title (e.g. `"Redo Add Scene"`).
    package var redoMenuTitle: String? { redoTitle.map { "Redo \($0)" } }

    /// Records a pre-mutation snapshot under `title`, trimming to `maxDepth` and clearing redo history.
    package mutating func record(_ snapshot: Snapshot, title: String) {
        undoStack.append(Entry(title: title, snapshot: snapshot))
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
        redoStack.removeAll()
    }

    /// Pops the latest undo entry, pushing `current` onto the redo stack under the same title.
    package mutating func undo(current: Snapshot) -> Entry? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(Entry(title: entry.title, snapshot: current))
        if redoStack.count > maxDepth {
            redoStack.removeFirst(redoStack.count - maxDepth)
        }
        return entry
    }

    /// Pops the latest redo entry, pushing `current` onto the undo stack under the same title.
    package mutating func redo(current: Snapshot) -> Entry? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(Entry(title: entry.title, snapshot: current))
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
        return entry
    }

    /// Changes every snapshot in place, for something that is no step of its own, such as a file that moved.
    package mutating func updateSnapshots(_ update: (Snapshot) -> Snapshot) {
        undoStack = undoStack.map { Entry(title: $0.title, snapshot: update($0.snapshot)) }
        redoStack = redoStack.map { Entry(title: $0.title, snapshot: update($0.snapshot)) }
    }

    /// Clears both undo and redo stacks.
    package mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

extension BoundedSnapshotHistory.Entry: Equatable where Snapshot: Equatable {}
extension BoundedSnapshotHistory.Entry: Sendable where Snapshot: Sendable {}
extension BoundedSnapshotHistory: Equatable where Snapshot: Equatable {}
extension BoundedSnapshotHistory: Sendable where Snapshot: Sendable {}
