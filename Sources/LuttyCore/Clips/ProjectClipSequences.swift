import Foundation
import LuttyFoundation

/// Every film's sequence in a project, saved as `clips.json` with its own undo, like `ProjectCollections`.
public struct ProjectClipSequences: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    /// One undoable change. A nil side means the film's sequence was created or removed.
    struct Step: Codable, Equatable, Sendable {
        var label: String
        var path: String
        var other: ClipSequence?
        var index: Int
    }

    public var schemaVersion = Self.currentSchemaVersion
    private var items: [ClipSequence] = []
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []

    public init() {}

    /// Start an independent project at the exported cuts, without the source project's undo history.
    public init(restoring sequence: ClipSequence, for film: URL) {
        var restored = sequence
        restored.path = CanonicalPath.standardized(film.path)
        items = [restored]
    }

    public var files: [URL] {
        var seen = Set<String>()
        return items.compactMap { item in
            guard !item.clips.isEmpty else { return nil }
            return seen.insert(item.path).inserted ? URL(fileURLWithPath: item.path) : nil
        }
    }

    public subscript(path: String) -> ClipSequence? {
        let key = CanonicalPath.standardized(path)
        return items.first { $0.path == key }
    }

    public var undoLabel: String? { undoSteps.last?.label }
    public var redoLabel: String? { redoSteps.last?.label }
    public var undoPath: String? { undoSteps.last?.path }
    public var redoPath: String? { redoSteps.last?.path }

    public mutating func set(_ sequence: ClipSequence, _ label: String) {
        var normalised = sequence
        normalised.path = CanonicalPath.standardized(sequence.path)
        guard self[normalised.path] != normalised else { return }
        commit(label, path: normalised.path, to: normalised)
    }

    @discardableResult
    public mutating func edit<R>(_ path: String, _ label: String,
                                 _ change: (inout ClipSequence) throws -> R) throws -> R {
        let key = CanonicalPath.standardized(path)
        guard let before = items.first(where: { $0.path == key }) else {
            throw LuttyError.message("There is no clip sequence for \(URL(fileURLWithPath: key).lastPathComponent).")
        }
        var after = before
        let result = try change(&after)
        after.path = key
        if after != before { commit(label, path: key, to: after) }
        return result
    }

    public mutating func remove(_ path: String) {
        let key = CanonicalPath.standardized(path)
        guard items.contains(where: { $0.path == key }) else { return }
        commit("Remove Clip Sequence", path: key, to: nil)
    }

    /// Drops empty sequences and all undo/redo history for films removed from the project, without recording a new step.
    @discardableResult
    public mutating func purge(paths: Set<String>) -> Bool {
        guard !paths.isEmpty else { return false }
        let keys = Set(paths.map { CanonicalPath.standardized($0) })
        let beforeItems = items.count, beforeUndo = undoSteps.count, beforeRedo = redoSteps.count
        items.removeAll { keys.contains($0.path) && $0.clips.isEmpty }
        undoSteps.removeAll { keys.contains($0.path) }
        redoSteps.removeAll { keys.contains($0.path) }
        return items.count != beforeItems || undoSteps.count != beforeUndo || redoSteps.count != beforeRedo
    }

    public mutating func undoStep() -> (label: String, path: String)? {
        guard let step = undoSteps.popLast() else { return nil }
        redoSteps.append(swap(step))
        return (step.label, step.path)
    }

    public mutating func redoStep() -> (label: String, path: String)? {
        guard let step = redoSteps.popLast() else { return nil }
        undoSteps.append(swap(step))
        return (step.label, step.path)
    }

    public mutating func undo() -> String? {
        undoStep()?.label
    }

    public mutating func redo() -> String? {
        redoStep()?.label
    }

    private mutating func commit(_ label: String, path: String, to sequence: ClipSequence?) {
        let index = items.firstIndex { $0.path == path } ?? items.count
        undoSteps.append(swap(Step(label: label, path: path, other: sequence, index: index)))
        redoSteps = []
        // Bounded by size as well as count, because each step holds a whole sequence.
        var size = 0
        let kept = undoSteps.reversed().prefix(100).prefix { step in
            size += 1 + (step.other?.clips.count ?? 0)
            return size <= 5_000
        }.count
        undoSteps.removeFirst(undoSteps.count - max(1, kept))
    }

    /// Puts the step's side in place and returns the step that goes back.
    private mutating func swap(_ step: Step) -> Step {
        var back = step
        if let index = items.firstIndex(where: { $0.path == step.path }) {
            back.other = items[index]
            back.index = index
            if let other = step.other { items[index] = other } else { items.remove(at: index) }
        } else {
            back.other = nil
            if let other = step.other { items.insert(other, at: min(step.index, items.count)) }
        }
        return back
    }
}
