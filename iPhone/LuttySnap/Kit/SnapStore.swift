import Foundation

/// Something that was shared or saved, so it can be made again from its original in Photos.
struct SentItem: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// How Photos names the original.
    var photo: String
    var isVideo: Bool
    var date: Date
    var edit: SnapEdit
    var origin: PhotoOrigin?
}

/// What lets a Mac find the same original, because `photo` means something on this phone only.
struct PhotoOrigin: Codable, Equatable, Sendable {
    var originalFilename: String?
    var creationDate: Date?
    /// Only when iCloud Photos is on.
    var cloudIdentifier: String?
}

/// What Snap remembers between launches. It holds names and choices, never pictures, and stays on the phone.
actor SnapStore {
    struct Contents: Codable, Equatable, Sendable {
        var habits = SnapHabits()
        /// Newest first.
        var sent: [SentItem] = []
        var draft: SentItem?
        /// Snap's own copies in Photos, which Recent leaves out.
        var saved: [String] = []
        var hasSeenWelcome = false
    }

    static let limit = 200

    private let file: URL
    private var contents: Contents?

    init(folder: URL) { file = folder.appending(path: "snap.json") }

    func load() -> Contents {
        if let contents { return contents }
        var loaded = Contents()
        if let data = try? Data(contentsOf: file) {
            if let read = try? JSONDecoder().decode(Contents.self, from: data) {
                loaded = read
            } else {
                // Keep a file that can't be read, rather than write over it.
                let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(UUID().uuidString.prefix(8)).json")
                try? FileManager.default.moveItem(at: file, to: aside)
            }
        }
        contents = loaded
        return loaded
    }

    func learn(_ edit: SnapEdit, isVideo: Bool) throws {
        try change { $0.habits.learn(edit, isVideo: isVideo) }
    }

    /// Sending the same thing again moves it to the top.
    func record(_ item: SentItem) throws {
        try change {
            $0.sent.removeAll { $0.photo == item.photo && $0.edit == item.edit }
            $0.sent.insert(item, at: 0)
            $0.sent = Array($0.sent.prefix(Self.limit))
        }
    }

    func forget(_ id: UUID) throws { try change { $0.sent.removeAll { $0.id == id } } }
    func keepDraft(_ draft: SentItem?) throws { try change { $0.draft = draft } }
    func finishWelcome() throws { try change { $0.hasSeenWelcome = true } }

    func recordSaved(_ photo: String) throws {
        try change { $0.saved = Array(($0.saved + [photo]).suffix(1_000)) }
    }

    private func change(_ edit: (inout Contents) -> Void) throws {
        var next = load()
        edit(&next)
        guard next != contents else { return }
        // The file has to hold it before Snap acts as if it did.
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        contents = next
    }
}
