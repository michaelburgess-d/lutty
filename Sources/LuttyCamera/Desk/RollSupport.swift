import Foundation

extension RollItem {
    /// The same for one picture whether the camera or its card's folder lists it: both know the name and the second.
    public static func id(name: String, taken: CameraClock) -> ID { "\(name)-\(taken.milliseconds / 1000)" }
}

extension CardFile.Kind {
    /// The kind a file on the card has by its name, or nil for files that are not pictures or clips.
    init?(fileExtension: String) {
        switch fileExtension.uppercased() {
        case "JPG", "JPEG": self = .jpeg
        case "HIF", "HEIF", "HEIC": self = .heif
        case "ARW": self = .raw
        case "MP4", "MOV", "MXF": self = .movie
        default: return nil
        }
    }

    /// Kinds that make a picture or clip. The rest, such as a clip's XML, is not offered.
    var isMedia: Bool { self == .jpeg || self == .heif || self == .raw || self == .movie }
}

extension RollFile {
    func choose<File>(from files: [File], kind: (File) -> CardFile.Kind) -> [File] {
        func first(_ kinds: [CardFile.Kind]) -> [File] {
            kinds.compactMap { wanted in files.first { kind($0) == wanted } }.prefix(1).map { $0 }
        }
        return switch self {
        case .quick: first([.jpeg, .heif, .raw, .movie])
        case .best: first([.raw, .jpeg, .heif, .movie])
        case .all: files.filter { kind($0).isMedia }
        }
    }
}

/// Everything a roll found so far, and which files belong to which item.
struct RollIndex<Shot: Sendable>: Sendable {
    private(set) var items: [RollItem] = []
    private var shots: [RollItem.ID: Shot] = [:]

    subscript(_ id: RollItem.ID) -> Shot? { shots[id] }

    /// Adds shots and keeps the list newest first. Two shots with the same name in the same second cannot come from
    /// one camera. If a card holds them anyway, the second gets an ID of its own.
    mutating func add(_ new: [(item: RollItem, shot: Shot)]) {
        for (item, shot) in new {
            var item = item, copy = 1
            while shots[item.id] != nil {
                copy += 1
                item.id = "\(RollItem.id(name: item.name, taken: item.taken))#\(copy)"
            }
            shots[item.id] = shot
            items.append(item)
        }
        items.sort { ($0.taken, $0.name) > ($1.taken, $1.name) }
    }
}

/// Turns the byte counts of several files into one fraction.
struct FileProgress: Sendable {
    var total: UInt64
    var report: @Sendable (Double) -> Void

    func reporter(after done: UInt64) -> @Sendable (PullProgress) -> Void {
        { [self] in report(total == 0 ? 1 : min(1, Double(done + $0.bytes) / Double(total))) }
    }
}

/// Runs work that waits for a disk away from Swift's own threads, which are few. Cancelling does not stop the work,
/// so keep each piece short.
func offThread<T: Sendable>(_ qos: DispatchQoS.QoSClass = .userInitiated, _ work: @escaping @Sendable () throws -> T) async throws -> T {
    try Task.checkCancellation()
    return try await withCheckedThrowingContinuation { result in
        DispatchQueue.global(qos: qos).async { result.resume(with: Result { try work() }) }
    }
}
