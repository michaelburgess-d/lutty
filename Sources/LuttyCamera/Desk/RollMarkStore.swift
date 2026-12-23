import Foundation
import LuttyFoundation
import os

/// Keeps the marks in one small file on this Mac, beside the camera history. The app and the command line share it.
public final class RollMarkStore: RollMarks {
    private struct Entry: Codable {
        var id: RollItem.ID
        var mark: MediaMark
    }

    private struct Contents: Codable {
        var version = 1
        /// The one chosen longest ago first.
        var marks: [Entry] = []
    }

    private struct State {
        /// Chosen and not yet in the file.
        var pending: [RollItem.ID: MediaMark?] = [:]
        var isRetrying = false
    }

    private let file: URL
    private let limit: Int
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Keeps saves in the order the marks were given.
    private let queue = DispatchQueue(label: "lutty.camera.marks", qos: .userInitiated)

    public init(file: URL, limit: Int = 20_000) {
        self.file = file
        self.limit = limit
    }

    /// `LUTTY_STATE_DIR` moves it, as for the history.
    public static let standard = RollMarkStore(
        file: CameraFolders.base("LUTTY_STATE_DIR", or: .applicationSupportDirectory).appending(path: "camera-marks.json"))

    public func all() async -> [RollItem.ID: MediaMark] {
        await withCheckedContinuation { result in
            queue.async { [self] in
                var marks = Dictionary(((try? load()) ?? Contents()).marks.map { ($0.id, $0.mark) }, uniquingKeysWith: { $1 })
                for (id, mark) in state.withLock({ $0.pending }) { marks[id] = mark }
                result.resume(returning: marks)
            }
        }
    }

    public func save(_ changes: [RollItem.ID: MediaMark?], ended: @escaping @Sendable ((any Error)?) -> Void) {
        guard !changes.isEmpty else { return }
        state.withLock { $0.pending.merge(changes) { $1 } }
        queue.async { [self] in write(ended) }
    }

    public func finish() { queue.sync { write { _ in } } }

    /// Marks given while an earlier save was running go in together.
    private func write(_ ended: @escaping @Sendable ((any Error)?) -> Void) {
        let changes = state.withLock { $0.pending }
        guard !changes.isEmpty else { return }
        do {
            try POSIXFileLock.withExclusiveLock(at: file.appendingPathExtension("lock"), timeout: .seconds(2)) {
                var contents = try load()
                contents.marks.removeAll { changes.keys.contains($0.id) }
                contents.marks += changes.compactMap { id, mark in mark.map { Entry(id: id, mark: $0) } }.sorted { $0.id < $1.id }
                contents.marks.removeFirst(max(0, contents.marks.count - limit))
                try JSONEncoder().encode(contents).write(to: file, options: .atomic)
            }
            state.withLock { state in
                // A mark changed again meanwhile is still to be saved.
                for (id, mark) in changes where state.pending[id] == .some(mark) { state.pending.removeValue(forKey: id) }
            }
            ended(nil)
        } catch {
            LuttyLog.library.error("Camera marks were not saved: \(error.localizedDescription, privacy: .public)")
            ended(error)
            guard state.withLock({ state in
                defer { state.isRetrying = true }
                return !state.isRetrying
            }) else { return }
            queue.asyncAfter(deadline: .now() + 3) { [self] in
                state.withLock { $0.isRetrying = false }
                write(ended)
            }
        }
    }

    /// Throws when there is a file that cannot be read now, so that a save does not replace it with less.
    private func load() throws -> Contents {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return Contents() }
        let data = try Data(contentsOf: file)
        if let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.version == 1 { return contents }
        // The next save must not wipe out marks that somebody could still rescue.
        let aside = file.deletingPathExtension().appendingPathExtension("damaged.json")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: file, to: aside)
        LuttyLog.library.error("The camera marks file could not be read and was put aside.")
        return Contents()
    }
}
