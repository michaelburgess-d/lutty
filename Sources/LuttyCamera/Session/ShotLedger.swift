import Foundation

/// One press of a shutter, whoever pressed it. The proof and the files on the card arrive separately, in either
/// order, and the ledger joins them.
public struct CapturedShot: Identifiable, Equatable, Sendable {
    public let id: Int
    /// The file name without its extension, such as `DSC00001`.
    public let name: String
    public var hasProof = false
    public var content: CardContent?
}

/// Accounts for every shot once. File names repeat (after 9999, or in a new folder), so a name alone never
/// decides that two arrivals are the same shot.
struct ShotLedger: Equatable {
    private(set) var shots: [CapturedShot] = []
    private var files: [UInt32: Set<UInt16>] = [:]
    private var shotByContent: [UInt32: Int] = [:]

    /// Marks what was on the card before capture began.
    mutating func ignore(_ contents: [CardContent]) {
        for content in contents { files[content.id] = Set(content.files.map(\.id)) }
    }

    mutating func addProof(named file: String) -> CapturedShot {
        let name = (file as NSString).deletingPathExtension
        if let index = shots.firstIndex(where: { $0.name == name && !$0.hasProof }) {
            shots[index].hasProof = true
            return shots[index]
        }
        shots.append(CapturedShot(id: shots.count + 1, name: name, hasProof: true))
        return shots[shots.count - 1]
    }

    /// Adds listed contents. Returns each shot with files not seen before, and only those files.
    mutating func add(_ contents: [CardContent]) -> [(shot: CapturedShot, files: [CardFile])] {
        contents.sorted { ($0.created, $0.id) < ($1.created, $1.id) }.compactMap { content in
            let known = files[content.id]
            let fresh = content.files.filter { !(known?.contains($0.id) ?? false) }
            guard !fresh.isEmpty else { return nil }
            files[content.id, default: []].formUnion(fresh.map(\.id))
            let index: Int
            if let seen = shotByContent[content.id] {
                index = seen
            } else if known != nil {
                // An old picture gained a file. That is not a new shot.
                return nil
            } else if let waiting = shots.firstIndex(where: { $0.name == content.stem && $0.content == nil }) {
                index = waiting
            } else {
                shots.append(CapturedShot(id: shots.count + 1, name: content.stem))
                index = shots.count - 1
            }
            shotByContent[content.id] = index
            shots[index].content = content
            return (shots[index], fresh)
        }
    }

    func isNew(_ content: CardContent) -> Bool { files[content.id] == nil }

    /// Shots with a proof whose files have not appeared on the card yet.
    var awaitingFiles: [CapturedShot] { shots.filter { $0.content == nil } }

    var stills: Int { shots.count { $0.content?.kind ?? .still == .still } }

    func incomplete(expecting count: Int) -> Bool {
        shots.contains { shot in shot.content.map { $0.kind == .still && $0.files.count < count } ?? true }
    }
}
