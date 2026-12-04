import Foundation

// In-place reload of imported style files (creative looks, technical LUTs and style-layer styles) that change on
// disk at the same path. The app keeps one `Cube` per imported file; a reload swaps its content but keeps its
// identity, so undo history, history labels and the saved path tokens are untouched while every grade that links
// the look renders the new file.

extension Cube {
    /// Parses `file` again under this look's identity. Parsing runs off the caller's actor and table LUTs go through
    /// the shared parse cache, which is keyed by the file's bytes, so changed contents can never return stale tables.
    public func reloaded(from file: URL, library: [URL] = []) async throws -> Cube {
        let id = self.id
        return try await Task.detached(priority: .userInitiated) {
            var fresh = try Cube(file: file, library: library)
            fresh.id = id
            return fresh
        }.value
    }

    func reloaded(from file: URL, library: [URL] = [], cache: LUTParseCache?) throws -> Cube {
        var fresh = try Cube(file: file, library: library, cache: cache)
        fresh.id = id
        return fresh
    }
}

extension Grade {
    /// This grade with each linked look (creative, technical and layer styles) replaced by the current revision that
    /// has the same identity. Looks not in `current`, such as stock styles, are kept. When the technical LUT is one
    /// of `reloaded`, the cached Auto adjustment is dropped, because Auto measures the picture through that LUT.
    public func refreshingStyles(_ current: [UUID: Cube], reloaded: Set<UUID> = []) -> Grade {
        var grade = self
        if let look, let fresh = current[look.id] { grade.look = fresh }
        if let technical = technicalLook, let fresh = current[technical.id] {
            grade.technicalLook = fresh
            if reloaded.contains(technical.id) { grade.autoAdjustment = nil }
        }
        grade.layerStyles = layerStyles.mapValues { current[$0.id] ?? $0 }
        return grade
    }
}

/// The on-disk revision of each imported style file at the time it was parsed, and which of them have gone missing.
/// Checking costs one `stat` per file and never reads or hashes a file.
public struct StyleFileRevisions: Sendable {
    public enum Change: Equatable, Sendable {
        /// The file at the same path has a different identity, size or timestamps from the parsed revision.
        case modified(UnifyFileFingerprint)
        /// The revision tracker reports a missing file once until it returns. Selecting a grade that uses it can repeat the notice.
        case missing
    }

    /// A recorded nil revision is tracked too: any file that later appears at that path counts as modified.
    private var loaded: [URL: UnifyFileFingerprint?] = [:]
    public private(set) var missing: Set<URL> = []

    public init() {}

    /// Records the revision that was parsed, or was found unreadable, for `url`.
    public mutating func record(_ url: URL, revision: UnifyFileFingerprint?) {
        loaded[url] = .some(revision)
        if revision != nil { missing.remove(url) }
    }

    public mutating func forget(_ url: URL) {
        loaded.removeValue(forKey: url)
        missing.remove(url)
    }

    public func revision(of url: URL) -> UnifyFileFingerprint? { loaded[url] ?? nil }

    /// Files among `urls` whose current revision differs from the recorded one. Files never recorded are skipped.
    /// A modified file stays reported until its new revision is recorded, so callers record after each reload.
    public mutating func changes(
        in urls: [URL], probe: (URL) -> UnifyFileFingerprint? = { UnifyFileFingerprint.resolved($0) }
    ) -> [(url: URL, change: Change)] {
        var result: [(url: URL, change: Change)] = []
        for url in urls {
            guard let recorded = loaded[url] else { continue }
            guard let current = probe(url) else {
                if missing.insert(url).inserted { result.append((url, .missing)) }
                continue
            }
            missing.remove(url)
            if current != recorded { result.append((url, .modified(current))) }
        }
        return result
    }

    /// A stable cache-key component for the revision that is loaded in memory, rather than whatever is on disk now.
    /// Keys built from it change exactly when the rendered content changes.
    public func stamp(_ url: URL) -> Data? {
        guard let revision = loaded[url] ?? nil else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(revision)
    }
}
