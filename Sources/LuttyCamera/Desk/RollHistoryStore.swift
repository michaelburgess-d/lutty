import Foundation
import LuttyFoundation

/// Remembers handled pictures in one small file on this Mac. A missing or damaged file means nothing was handled yet.
public actor RollHistoryStore: RollHistory {
    private struct Contents: Codable {
        var version = 1
        /// Oldest first.
        var handled: [RollItem.ID] = []
    }

    private nonisolated let file: URL
    private let limit: Int

    public init(file: URL, limit: Int = 20_000) {
        self.file = file
        self.limit = limit
    }

    /// `LUTTY_STATE_DIR` moves it, which tests and the command-line suite use.
    public static let standard: RollHistoryStore = {
        RollHistoryStore(file: CameraFolders.base("LUTTY_STATE_DIR", or: .applicationSupportDirectory).appending(path: "camera-history.json"))
    }()

    public func isNew(_ items: [RollItem]) -> Set<RollItem.ID> {
        // The app and the command line share the file, so it is read each time.
        Set(items.map(\.id)).subtracting(load().handled)
    }

    public func markHandled(_ ids: [RollItem.ID]) {
        guard !ids.isEmpty else { return }
        change { contents in
            let new = Set(ids)
            contents.handled.removeAll { new.contains($0) }
            var added: Set<RollItem.ID> = []
            contents.handled += ids.filter { added.insert($0).inserted }
            contents.handled.removeFirst(max(0, contents.handled.count - limit))
        }
    }

    private func change(_ body: (inout Contents) -> Void) {
        do {
            try POSIXFileLock.withExclusiveLock(at: file.appendingPathExtension("lock"), timeout: .seconds(2)) {
                var contents = load()
                body(&contents)
                try JSONEncoder().encode(contents).write(to: file, options: .atomic)
            }
        } catch {
            LuttyLog.library.error("Camera history was not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func forget(_ ids: [RollItem.ID]) {
        change { contents in
            let again = Set(ids)
            contents.handled.removeAll { again.contains($0) }
        }
    }

    private func load() -> Contents {
        // Works in a cancelled task too. Reading nothing there would make the next save forget everything.
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 8 << 20,
              let data = try? Data(contentsOf: file),
              let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.version == 1 else { return Contents() }
        return contents
    }
}
