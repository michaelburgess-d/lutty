import Foundation

/// Which dropped files the menu bar may act on. A drop can fail to load, or bring in a folder instead of files, and
/// acting on whatever is open then would change or export something nobody dropped.
public enum DroppedMedia {
    /// The dropped files that are in the project now, in the order they were dropped.
    public static func loaded(_ dropped: [URL], in media: [URL]) -> [URL] {
        let library = Dictionary(media.map { ($0.standardizedFileURL, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<URL>()
        return dropped.compactMap { url in
            guard let file = library[url.standardizedFileURL], seen.insert(file).inserted else { return nil }
            return file
        }
    }

    /// The dropped files that aren't in the project, in the order they were dropped.
    public static func missing(_ dropped: [URL], in media: [URL]) -> [URL] {
        let library = Set(media.map(\.standardizedFileURL))
        var seen = Set<URL>()
        return dropped.filter { !library.contains($0.standardizedFileURL) && seen.insert($0.standardizedFileURL).inserted }
    }

    /// What to say when only some of the dropped files could be worked on. Nil when all of them were.
    public static func missingMessage(_ missing: [URL], action: String) -> String? {
        guard let first = missing.first?.lastPathComponent else { return nil }
        let others = missing.count - 1
        let names = others == 0 ? first : "\(first) and \(others) other \(others == 1 ? "file" : "files")"
        return "\(action) left out \(names), because Lutty couldn’t open \(others == 0 ? "it" : "them")."
    }

    /// What to say when none of the dropped items became a file to work on.
    public static func nothingLoadedMessage(folder: String?, action: String) -> String {
        guard let folder else { return "Lutty couldn’t open the dropped files, so \(action) didn’t run." }
        return "Lutty opened the folder \(folder). \(action) works on files, so select the ones you want first."
    }
}

/// Follows the exports that one press of Share started. Exports that were already there are never shared, so an
/// older file can't go out in place of the current one.
public struct QuickShareWatch: Equatable, Sendable {
    public struct Job: Equatable, Sendable {
        public enum State: Sendable { case running, finished, stopped }

        public let id: UUID
        public let state: State
        public let outputs: [URL]

        public init(id: UUID, state: State, outputs: [URL] = []) {
            self.id = id
            self.state = state
            self.outputs = outputs
        }
    }

    public enum Answer: Equatable, Sendable {
        /// Nothing has started.
        case notStarted
        case running
        /// Everything finished. These files can be shared.
        case share([URL])
        /// At least one export failed, was cancelled, or left no file.
        case unfinished
    }

    private let earlier: Set<UUID>
    private var own: Set<UUID>?

    /// `earlier` is every job there was before the press.
    public init(earlier: Set<UUID>) {
        self.earlier = earlier
    }

    /// Keeps to the jobs the press has started by now, so an export started later is left alone. Does nothing until
    /// there is one.
    public mutating func settle(on jobs: [Job]) {
        guard own == nil else { return }
        let started = Set(jobs.map(\.id)).subtracting(earlier)
        if !started.isEmpty { own = started }
    }

    public func answer(for jobs: [Job]) -> Answer {
        let mine = jobs.filter { own?.contains($0.id) ?? !earlier.contains($0.id) }
        guard !mine.isEmpty else { return own == nil ? .notStarted : .unfinished }
        if mine.contains(where: { $0.state == .running }) { return .running }
        guard mine.allSatisfy({ $0.state == .finished }) else { return .unfinished }
        var seen = Set<URL>()
        let outputs = mine.flatMap(\.outputs).filter { seen.insert($0).inserted }
        return outputs.isEmpty ? .unfinished : .share(outputs)
    }
}
