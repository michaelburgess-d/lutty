import Foundation
import LuttyCore
import SQLite3

struct LibrarySnapshot: Codable {
    struct FolderSettings: Codable {
        var input: String?
        var auto: String?
    }

    struct Edit: Codable {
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
        var picture: PictureAdjustments? = nil
        var styleLayers: [StyleLayerDecision]? = nil
        var textOverlays: [TextOverlay]? = nil
        var timeline: TimelineEdits? = nil
        var audio: AudioEdits? = nil
        var rendering: String? = nil
    }

    var edits: [String: Edit] = [:]
    var recentFolders: [String] = []
    var defaults: [String: FolderSettings] = [:]
    var styles: [String] = []
    var page: String?
    var inheritedDefaults: [String: FolderSettings]?
}

actor LibraryStore {
    static let shared = LibraryStore()

    private static func database<T>(_ operation: (OpaquePointer?) throws -> T) throws -> T {
        let folder = URL.applicationSupportDirectory.appending(path: "Lutty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(folder.appending(path: "library.sqlite").path, &connection,
                                     SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        defer { sqlite3_close(connection) }
        guard status == SQLITE_OK else { throw LuttyError.message("Could not open the Lutty library.") }
        sqlite3_busy_timeout(connection, 1000)
        let version = try scalar(connection, "PRAGMA user_version")
        guard version <= 1 else { throw LuttyError.message("The Lutty library needs a newer version of the app.") }
        if version == 0 {
            try exec(connection, "CREATE TABLE IF NOT EXISTS workspace (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL); PRAGMA user_version = 1;")
        }
        return try operation(connection)
    }

    static func load() throws -> LibrarySnapshot {
        try Self.database { connection in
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
        try Self.database { connection in
            var row: OpaquePointer?
            defer { sqlite3_finalize(row) }
            guard sqlite3_prepare_v2(connection, "INSERT INTO workspace VALUES(1, ?) ON CONFLICT(id) DO UPDATE SET snapshot=excluded.snapshot",
                                     -1, &row, nil) == SQLITE_OK else {
                throw LuttyError.message("Could not update the Lutty library.")
            }
            let result = data.withUnsafeBytes { bytes in
                guard sqlite3_bind_blob(row, 1, bytes.baseAddress, Int32(data.count), nil) == SQLITE_OK else { return SQLITE_ERROR }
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
