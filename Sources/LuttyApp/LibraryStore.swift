import Foundation
import LuttyCore
import SQLite3

struct LibrarySnapshot: Codable, Sendable {
    struct FolderSettings: Codable, Sendable, Equatable {
        var input: String?
        var auto: String?
        /// Enhance on Open for the folder itself. Nil (off) in older snapshots. Never copied into `inheritedDefaults`,
        /// so a file keeps no Enhance setting of its own when it is moved or the folder setting changes.
        var enhance: Bool? = nil
        /// Analyse on Open for the folder itself. Nil (off) in older snapshots. Never copied into `inheritedDefaults`,
        /// so a file keeps no Analyse setting of its own when it is moved or the folder setting changes.
        var analyzeOnOpen: Bool? = nil
    }

    struct Edit: Codable, Sendable {
        var bookmark: Data?
        var input: String
        var look: String?
        var technical: String?
        var strength: Double
        var crop: String
        var rectangle: CGRect?
        var customCropRatio: Double? = nil
        var cropVariants: [String: CGRect]? = nil
        var geometry: PictureGeometry? = nil
        var auto: String
        var autoBias: AutoBias? = nil
        var shotMatch: ShotMatchLayer? = nil
        var picture: PictureAdjustments? = nil
        var retouch: [RetouchSpot]? = nil
        var styleLayers: [StyleLayerDecision]? = nil
        var textOverlays: [TextOverlay]? = nil
        var timeline: TimelineEdits? = nil
        var shotGrades: ShotGrades? = nil
        var moments: ClipMoments? = nil
        var audio: AudioEdits? = nil
        var rendering: String? = nil
        var stabilisation: StabilisationSettings? = nil
        var reelCover: ReelCover? = nil
    }

    struct MomentRecord: Codable, Sendable {
        let moments: ClipMoments
        var bookmark: Data?
    }

    struct MarkRelink: Codable, Equatable, Sendable {
        let source: String
        let destination: String
        let mark: MediaMark
    }

    var edits: [String: Edit] = [:]
    var momentsByFile: [String: MomentRecord]?
    var recentFolders: [String] = []
    var defaults: [String: FolderSettings] = [:]
    var styles: [String] = []
    var page: String?
    var inheritedDefaults: [String: FolderSettings]?
    var pendingMarkRelinks: [MarkRelink]?
    /// Per-file Enhance preferences by standardized path, such as a Frame or Audio opt-out. Separate from `edits`,
    /// so Undo and rendering never read them. Nil when empty, so older snapshots keep their shape.
    var enhanceByFile: [String: EnhanceRecord]?
    /// Saved place names keyed by canonical rounded coordinate (`MediaPlaces.RoundedCoordinate.storageKey`).
    /// Nil when empty so older libraries decode unchanged.
    var placeNames: [String: String]? = nil
    /// Pick/Reject marks keyed by standardized file path (plan 51). Nil when empty or in older snapshots.
    var marks: [String: MediaMark]? = nil
    /// Saved custom adjustment styles (Plan 33). Nil when empty or in older snapshots.
    var customStyles: [CustomAdjustmentStyle]? = nil
    /// Saved Record › Composite projects (plan 80). Nil when empty so older libraries decode unchanged.
    var compositeProjects: [CompositeProject]? = nil
    /// Optional custom Profile Grid tile order keyed by folder path (plan 86).
    var profileGridOrder: [String: [String]]? = nil
    /// Per-item Instagram caption and alt text notes keyed by standardized path (plan 88), separate from visual edits.
    var postNotes: [String: PostNotes]? = nil
}

actor LibraryStore {
    static let shared = LibraryStore()

    private let file: URL
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Lutty/library.sqlite")) {
        self.file = file
    }

    private func database<T>(_ operation: (OpaquePointer?) throws -> T) throws -> T {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &connection,
                                     SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        defer { sqlite3_close(connection) }
        guard status == SQLITE_OK else { throw LuttyError.message("Could not open the Lutty library.") }
        sqlite3_busy_timeout(connection, 1000)
        let version = try Self.scalar(connection, "PRAGMA user_version")
        guard version <= 1 else { throw LuttyError.message("The Lutty library needs a newer version of the app.") }
        if version == 0 {
            try Self.exec(connection, "CREATE TABLE IF NOT EXISTS workspace (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL); PRAGMA user_version = 1;")
        }
        return try operation(connection)
    }

    func load() throws -> LibrarySnapshot {
        try database { connection in
            var row: OpaquePointer?
            defer { sqlite3_finalize(row) }
            guard sqlite3_prepare_v2(connection, "SELECT snapshot FROM workspace WHERE id = 1", -1, &row, nil) == SQLITE_OK else {
                throw LuttyError.message("Could not read the Lutty library.")
            }
            let status = sqlite3_step(row)
            if status == SQLITE_DONE { return LibrarySnapshot() }
            guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(row, 0) else {
                throw LuttyError.message("Could not read the Lutty library.")
            }
            return try JSONDecoder().decode(LibrarySnapshot.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0))))
        }
    }

    func save(_ snapshot: LibrarySnapshot) throws {
        try Task.checkCancellation()
        let data = try JSONEncoder().encode(snapshot)
        guard let length = Int32(exactly: data.count) else {
            throw LuttyError.message("The Lutty library is too large to save.")
        }
        try database { connection in
            var row: OpaquePointer?
            defer { sqlite3_finalize(row) }
            guard sqlite3_prepare_v2(connection, "INSERT INTO workspace VALUES(1, ?) ON CONFLICT(id) DO UPDATE SET snapshot=excluded.snapshot",
                                     -1, &row, nil) == SQLITE_OK else {
                throw LuttyError.message("Could not update the Lutty library.")
            }
            let result = data.withUnsafeBytes { bytes in
                guard sqlite3_bind_blob(row, 1, bytes.baseAddress, length, Self.transient) == SQLITE_OK else { return SQLITE_ERROR }
                return sqlite3_step(row)
            }
            guard result == SQLITE_DONE else { throw LuttyError.message("Could not write the Lutty library.") }
        }
    }

    private static func exec(_ connection: OpaquePointer?, _ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            throw LuttyError.message("Could not initialize the Lutty library.")
        }
    }

    private static func scalar(_ connection: OpaquePointer?, _ sql: String) throws -> Int32 {
        var row: OpaquePointer?
        defer { sqlite3_finalize(row) }
        guard sqlite3_prepare_v2(connection, sql, -1, &row, nil) == SQLITE_OK, sqlite3_step(row) == SQLITE_ROW else {
            throw LuttyError.message("Could not read the Lutty library version.")
        }
        return sqlite3_column_int(row, 0)
    }
}
