import Foundation
import LuttyCore
import LuttyFoundation

/// Every collection in a project, saved as `collections.json`. Undo is saved with them, so the app and the command line
/// share it and it survives reopening.
public struct ProjectCollections: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    /// One undoable change. A nil side means the collection was made or deleted.
    struct Step: Codable, Equatable, Sendable {
        var label: String
        /// The collection as it was on the other side of the change.
        var other: MediaCollection?
        var id: UUID
        var index: Int
        /// Set when only the page set-up changed. `other` is then nil and `pageStyle` holds the other side, so trying
        /// page options doesn't push edits to a large collection out of undo.
        var changesPageStyleOnly: Bool?
        var pageStyle: CollectionPageStyle?
    }

    public var schemaVersion = Self.currentSchemaVersion
    public private(set) var items: [MediaCollection] = []
    private var undoSteps: [Step] = []
    private var redoSteps: [Step] = []

    public init() {}

    public var undoLabel: String? { undoSteps.last?.label }
    public var redoLabel: String? { redoSteps.last?.label }

    public subscript(id: UUID) -> MediaCollection? { items.first { $0.id == id } }

    /// Finds a collection by name, ignoring case, or by ID.
    public func named(_ name: String) -> MediaCollection? {
        items.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString == name.uppercased() }
    }

    /// Every file a collection uses.
    public var files: [URL] {
        var seen = Set<String>()
        return items.flatMap(\.sources).filter { seen.insert($0.path).inserted }.map(\.url)
    }

    // MARK: - Changes

    @discardableResult
    public mutating func create(_ name: String) throws -> UUID {
        let collection = MediaCollection(name: try available(name))
        commit("New Collection", id: collection.id, to: collection)
        return collection.id
    }

    @discardableResult
    public mutating func duplicate(_ id: UUID, as name: String) throws -> UUID {
        let original = try require(id)
        let copy = MediaCollection(name: try available(name), look: original.look, pageStyle: original.pageStyle,
                                   sources: original.sources, placements: original.placements)
        commit("Duplicate Collection", id: copy.id, to: copy)
        return copy.id
    }

    public mutating func rename(_ id: UUID, to name: String) throws {
        let name = try available(name, except: id)
        try edit(id, "Rename Collection") { $0.name = name }
    }

    public mutating func delete(_ id: UUID) throws {
        _ = try require(id)
        commit("Delete Collection", id: id, to: nil)
    }

    /// Makes one undoable change. Nothing is recorded when it throws or changes nothing.
    @discardableResult
    public mutating func edit<Result>(_ id: UUID, _ label: String,
                                      _ change: (inout MediaCollection) throws -> Result) throws -> Result {
        let before = try require(id)
        var after = before
        let result = try change(&after)
        if after != before { commit(label, id: id, to: after) }
        return result
    }

    /// Returns what was undone, or nil when there is nothing to undo.
    public mutating func undo() -> String? {
        guard let step = undoSteps.popLast() else { return nil }
        redoSteps.append(swap(step))
        return step.label
    }

    public mutating func redo() -> String? {
        guard let step = redoSteps.popLast() else { return nil }
        undoSteps.append(swap(step))
        return step.label
    }

    private mutating func commit(_ label: String, id: UUID, to collection: MediaCollection?) {
        let index = items.firstIndex { $0.id == id } ?? items.count
        var step = Step(label: label, other: collection, id: id, index: index)
        if let collection, var before = self[id] {
            before.pageStyle = collection.pageStyle
            if before == collection {
                step.other = nil
                step.changesPageStyleOnly = true
                step.pageStyle = collection.pageStyle
            }
        }
        undoSteps.append(swap(step))
        redoSteps = []
        // Bounded by size, not only by count, because each step holds a whole collection.
        var size = 0
        let kept = undoSteps.reversed().prefix(100).prefix { step in
            size += 1 + (step.other?.placements.count ?? 0)
            return size <= 5_000
        }.count
        undoSteps.removeFirst(undoSteps.count - max(1, kept))
    }

    /// Puts the step's side in place and returns the step that goes back.
    private mutating func swap(_ step: Step) -> Step {
        var back = step
        if step.changesPageStyleOnly == true {
            guard let index = items.firstIndex(where: { $0.id == step.id }) else { return back }
            back.pageStyle = items[index].pageStyle
            items[index].pageStyle = step.pageStyle
        } else if let index = items.firstIndex(where: { $0.id == step.id }) {
            back.other = items[index]
            back.index = index
            if let other = step.other { items[index] = other } else { items.remove(at: index) }
        } else {
            back.other = nil
            if let other = step.other { items.insert(other, at: min(step.index, items.count)) }
        }
        return back
    }

    private func require(_ id: UUID) throws -> MediaCollection {
        guard let collection = self[id] else { throw LuttyError.message("That collection is no longer in this project.") }
        return collection
    }

    private func available(_ name: String, except id: UUID? = nil) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else { throw LuttyError.message("Give the collection a name.") }
        if let other = named(name), other.id != id {
            throw LuttyError.message("This project already has a collection named \(other.name).")
        }
        return name
    }

    /// A name nobody has used yet, such as "Collection 2".
    public func freeName(_ base: String = "Collection") -> String {
        if named(base) == nil { return base }
        var number = 2
        while named("\(base) \(number)") != nil { number += 1 }
        return "\(base) \(number)"
    }
}
