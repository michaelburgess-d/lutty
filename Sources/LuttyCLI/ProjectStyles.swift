import Foundation
import LuttyCore

/// Lists a project's imported styles without reading every table LUT again for each command.
enum ProjectStyles {
    // Bump when `Look`, or the way `importLooks` fills it in, changes.
    private static let revision = 1

    /// Appends the entry `importLooks` would for each path, in order. `cache` holds entries for unchanged table LUTs.
    static func importStyles(_ paths: [String], into state: inout WorkspaceState, cache: AnalysisCache? = .shared) {
        let keys: [AnalysisCacheKey?] = cache == nil ? paths.map { _ in nil } : concurrentMap(paths, width: 4, key(for:))
        let snapshot = try? cache?.get(keys.compactMap { $0 }, touchLRU: false)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var known = Set(state.looks.map(\.path))
        var read: [(key: AnalysisCacheKey, payload: Data)] = []
        for (path, key) in zip(paths, keys) {
            if let key, let data = snapshot?.hits[key], let look = try? decoder.decode(Look.self, from: data), look.path == path {
                if !known.insert(path).inserted { state.looks.removeAll { $0.path == path } }
                state.looks.append(look)
                continue
            }
            known.insert(path)
            guard FileManager.default.fileExists(atPath: path) else {
                state.looks.append(Look(
                    path: path,
                    title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                    status: "unsupported",
                    reason: "Style file is missing on disk."
                ))
                continue
            }
            // A preset can use the styles listed before it, so import one at a time.
            guard let look = try? state.importLooks([path]).first, let key, look.path == path,
                  look.status != "unsupported", self.key(for: path) == key,
                  let payload = try? encoder.encode(look) else { continue }
            read.append((key, payload))
        }
        if let snapshot, !read.isEmpty { try? cache?.put(read, generation: snapshot.generation) }
    }

    @Sendable private static func key(for path: String) -> AnalysisCacheKey? {
        let file = URL(fileURLWithPath: path)
        guard Cube.isTable(file), let source = SourceFingerprint(file) else { return nil }
        // A style without a title takes its name from the path as given, which can be a symlink.
        return try? AnalysisCacheKey(source: source, featureID: "style.summary", modelID: "lut-parser",
                                     modelVersion: "\(Cube.tableParserVersion)-rev\(revision)",
                                     parameters: ["path": path], schemaVersion: 1)
    }
}
