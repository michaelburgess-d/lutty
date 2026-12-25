import Foundation
import LuttyFoundation

/// One file's edit as it was, kept under a name until the person deletes it.
public struct EditSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let createdAt: Date
    public let edit: LibrarySnapshot.Edit

    public init(name: String, edit: LibrarySnapshot.Edit, createdAt: Date = .now) {
        var edit = edit.withoutBookmark()
        edit.snapshots = nil
        edit.virtualCopy = nil
        id = UUID()
        self.name = name
        self.createdAt = Date(timeIntervalSinceReferenceDate: createdAt.timeIntervalSinceReferenceDate.rounded())
        self.edit = edit
    }

    private init(id: UUID, name: String, createdAt: Date, edit: LibrarySnapshot.Edit) {
        self.id = id; self.name = name; self.createdAt = createdAt; self.edit = edit
    }

    public func withEdit(_ edit: LibrarySnapshot.Edit) -> EditSnapshot { EditSnapshot(id: id, name: name, createdAt: createdAt, edit: edit) }
}

public extension [EditSnapshot] {
    /// The snapshots with one more, newest first.
    func adding(_ name: String, edit: LibrarySnapshot.Edit) throws -> [EditSnapshot] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else {
            throw LuttyError.message("Give the snapshot a name of up to 100 characters.")
        }
        guard named(name) == nil else {
            throw LuttyError.message("This file already has a snapshot called “\(name)”.")
        }
        let all = [EditSnapshot(name: name, edit: edit)] + self
        // They are saved in one row with the file's edit. A row that is too large would stop the whole project saving.
        guard try JSONEncoder().encode(all).count <= LibraryDatabase.maximumPayloadBytes / 2 else {
            throw LuttyError.message("This file’s snapshots take up too much room. Delete one you don’t need, then try again.")
        }
        return all
    }

    func named(_ name: String) -> EditSnapshot? {
        first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }
}
