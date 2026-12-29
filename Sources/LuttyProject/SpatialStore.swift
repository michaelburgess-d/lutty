#if os(macOS)
import Darwin
import Foundation
import LuttyFoundation

/// Keep bookmarks private to the package, outside the session returned to clients.
public enum SpatialStore {
    private struct Record: Codable {
        var session: SpatialSession
        var sources: [ProjectMediaRef]

        init(_ session: SpatialSession, in project: URL, previous: Record?) {
            self.session = session
            sources = session.views.map { view in
                var ref = ProjectPathResolver.makeMediaRef(
                    for: view.url, packageURL: project, id: view.id, createBookmark: false
                )
                // A full bookmark can follow a same-volume rename of an external shoot folder.
                ref.bookmarkData = try? view.url.bookmarkData(options: [])
                // Editing picks while a disk is offline must not discard its bookmarks.
                if ref.fingerprint == nil, let old = previous?.sources.first(where: {
                    $0.id == view.id && $0.absolutePath == ref.absolutePath
                }) { return old }
                return ref
            }
        }

        func resolved(in project: URL) throws -> SpatialSession {
            var result = session
            guard sources.count == result.views.count else { throw CocoaError(.fileReadCorruptFile) }
            for (index, ref) in sources.enumerated() {
                guard ref.id == result.views[index].id else { throw CocoaError(.fileReadCorruptFile) }
                guard let url = ProjectPathResolver.resolve(mediaRef: ref, packageURL: project).resolvedURL,
                      let current = UnifyFileFingerprint.resolved(url) else { continue }
                if let original = ref.fingerprint, !original.isLikelySameFile(as: current) {
                    // Never pass an unrelated file at the old path to reconstruction.
                    if url.standardizedFileURL == result.views[index].url.standardizedFileURL {
                        result.views[index].included = false
                        result.views[index].reason = "Source changed. Verify and relink the original."
                    }
                    continue
                }
                result.views[index].url = url
            }
            return result
        }
    }

    public static func load(in project: URL) throws -> [SpatialSession] {
        let directory = project.appendingPathComponent("Spatial", isDirectory: true)
        guard try kind(directory) != nil else { return [] }
        return try locked(project) { folder in
            let file = folder.appendingPathComponent("sessions.json")
            return try read(file).map { try $0.resolved(in: project) }
        }
    }

    public static func save(_ session: SpatialSession, in project: URL) throws {
        try update(project) { records in
            if let index = records.firstIndex(where: { $0.session.id == session.id }) {
                records[index] = Record(session, in: project, previous: records[index])
            } else {
                records.append(Record(session, in: project, previous: nil))
            }
        }
    }

    /// Undo can restore a removed session, including its previously built model.
    public static func remove(_ id: UUID, in project: URL) throws {
        try update(project) { $0.removeAll { $0.session.id == id } }
    }

    /// Apply explicit project moves to all frames, including excluded bracket members.
    public static func relink(_ moves: ProjectPathRemap, in project: URL) throws {
        guard !moves.isEmpty, try kind(project.appendingPathComponent("Spatial")) != nil else { return }
        try update(project) { records in
            for index in records.indices {
                var session = records[index].session
                if let url = session.movie?.url { session.movie?.url = moves.newURL(for: url) }
                for i in session.views.indices {
                    session.views[i].url = moves.newURL(for: session.views[i].url)
                }
                if session != records[index].session {
                    records[index] = Record(session, in: project, previous: records[index])
                }
            }
        }
    }

    static func newFrameDirectory(in project: URL) throws -> URL {
        try locked(project) { folder in
            let frames = try privateDirectory("Frames", in: folder)
            return try privateDirectory(UUID().uuidString, in: frames)
        }
    }

    public static func artifact(_ id: UUID, in project: URL) throws -> URL {
        try locked(project) { folder in
            let models = try privateDirectory("Models", in: folder)
            let file = models.appendingPathComponent(id.uuidString + ".usdz")
            try requireRegularOrMissing(file)
            return file
        }
    }

    public static func loadLevel(in project: URL) throws -> LevelHistory {
        try locked(project) { folder in
            let url = folder.appendingPathComponent("LevelHistory.json")
            guard try kind(url) != nil else { return LevelHistory() }
            try requireRegularOrMissing(url)
            let value = try JSONDecoder().decode(LevelHistory.self, from: Data(contentsOf: url))
            try value.scene.validate()
            return value
        }
    }

    public static func saveLevel(_ level: LevelHistory, replacing old: LevelHistory, in project: URL) throws {
        try level.scene.validate()
        try locked(project) { folder in
            let url = folder.appendingPathComponent("LevelHistory.json")
            try requireRegularOrMissing(url)
            let saved = try kind(url) == nil ? LevelHistory()
                : JSONDecoder().decode(LevelHistory.self, from: Data(contentsOf: url))
            guard saved == old else { throw LuttyError.message("Scene edited elsewhere. Reopen the scene first.") }
            try JSONEncoder().encode(level).write(to: url, options: .atomic)
        }
    }

    private static func update(_ project: URL, edit: (inout [Record]) -> Void) throws {
        try locked(project) { folder in
            let file = folder.appendingPathComponent("sessions.json")
            var records = try read(file)
            edit(&records)
            try JSONEncoder().encode(records).write(to: file, options: .atomic)
        }
    }

    private static func read(_ file: URL) throws -> [Record] {
        guard try kind(file) != nil else { return [] }
        try requireRegularOrMissing(file)
        return try JSONDecoder().decode([Record].self, from: Data(contentsOf: file))
    }

    private static func locked<T>(_ project: URL, _ body: (URL) throws -> T) throws -> T {
        guard project.isFileURL, try kind(project) == mode_t(S_IFDIR) else { throw CocoaError(.fileNoSuchFile) }
        let directory = try privateDirectory("Spatial", in: project)
        return try POSIXFileLock.withExclusiveLock(
            at: directory.appendingPathComponent(".lock"), createParentDirectory: false
        ) { try body(directory) }
    }

    private static func privateDirectory(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw failure() }
        let fd = open(url.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw failure() }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else { throw failure() }
        return url
    }

    private static func requireRegularOrMissing(_ url: URL) throws {
        if let type = try kind(url), type != S_IFREG { throw CocoaError(.fileReadInvalidFileName) }
    }

    private static func kind(_ url: URL) throws -> mode_t? {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            if info.st_mode & S_IFMT == S_IFREG && info.st_nlink != 1 { throw CocoaError(.fileReadInvalidFileName) }
            return info.st_mode & S_IFMT
        }
        if errno == ENOENT { return nil }
        throw failure()
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
#endif
