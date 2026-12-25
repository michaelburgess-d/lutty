import Foundation
import LuttyFoundation

/// A second item that shows the same file with an edit of its own. It is saved with that edit, under the path
/// `VirtualCopyKey` makes for it, so it goes wherever the edit goes.
public struct VirtualCopy: Codable, Equatable, Sendable {
    public var name: String
    public let createdAt: Date

    /// - Parameter taken: the names the file's other copies have.
    public init(name: String, taken: [String], createdAt: Date = .now) throws {
        self.name = try Self.validated(name, taken: taken)
        self.createdAt = Date(timeIntervalSinceReferenceDate: createdAt.timeIntervalSinceReferenceDate.rounded())
    }

    public mutating func rename(_ name: String, taken: [String]) throws {
        self.name = try Self.validated(name, taken: taken)
    }

    /// The first of “Copy 1”, “Copy 2” and so on that no other copy has.
    public static func freeName(taken: [String]) -> String {
        let taken = Set(taken.map { $0.lowercased() })
        return (1...).lazy.map { "Copy \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    private static func validated(_ name: String, taken: [String]) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60 else {
            throw LuttyError.message("Give the copy a name of up to 60 characters.")
        }
        guard !name.unicodeScalars.contains(where: {
            $0.value <= 0x1F || $0.value == 0x7F || CharacterSet.controlCharacters.contains($0)
        }) else {
            throw LuttyError.message("A copy’s name can’t contain control characters.")
        }
        // The name is part of an exported file's name.
        guard !name.contains(where: { $0 == "/" || $0 == ":" || $0.isNewline }) else {
            throw LuttyError.message("A copy’s name can’t have / or : in it.")
        }
        guard !taken.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw LuttyError.message("This file already has a copy called “\(name)”.")
        }
        return name
    }
}
