import Foundation
import SQLite3
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Normalized, persistent SQLite v2 WAL actor backing the Lutty media library.
public actor LibraryStore {
    public static let shared = LibraryStore()

    public let file: URL
    private let supportedCapabilities: Set<String>
    private let busyTimeoutMilliseconds: Int32
    private var database: LibraryDatabase?
    private var isRetired = false

    public init(
        file: URL = URL.applicationSupportDirectory.appending(path: "Lutty/library.sqlite"),
        supportedCapabilities: Set<String> = LibraryCapability.supported,
        busyTimeoutMilliseconds: Int32 = 5_000
    ) {
        self.file = file
        self.supportedCapabilities = supportedCapabilities
        self.busyTimeoutMilliseconds = max(0, busyTimeoutMilliseconds)
    }

    // `LibraryDatabase.deinit` closes the SQLite connection automatically when `LibraryStore` deallocates.

    /// Closes the persistent database connection without deleting or resetting any files on disk.
    public func close() {
        database?.close()
        database = nil
    }

    /// Best-effort WAL truncate checkpoint followed by closing the persistent database connection.
    public func checkpointAndClose() {
        database?.checkpointAndClose()
        database = nil
    }

    /// Closes the database for good. Used before its project is moved or deleted: the store normally reopens on
    /// the next call and creates its folder, so a late save would bring an empty copy of the project back.
    public func retire() {
        checkpointAndClose()
        isRetired = true
    }

    public func loadGlobalState() throws -> LibraryGlobalState {
        try withDatabase { try $0.loadGlobalState() }
    }

    public func loadFolder(_ folderPath: String, recursive: Bool = false) throws -> LibraryFolderSlice {
        try withDatabase { try $0.loadFolder(folderPath, recursive: recursive) }
    }

    public func loadFiles(_ filePaths: [String]) throws -> LibraryFolderSlice {
        try withDatabase { try $0.loadFiles(filePaths) }
    }

    public func hasRecords(for filePath: String) throws -> LibraryFileRecordPresence {
        try withDatabase { try $0.hasRecords(for: filePath) }
    }

    public func loadSampleCandidates() throws -> [LibraryTrackedFile] {
        try withDatabase { try $0.loadSampleCandidates() }
    }

    public func loadMissingCandidates(in folderPath: String, recursive: Bool = false) throws -> [LibraryTrackedFile] {
        try withDatabase { try $0.loadMissingCandidates(in: folderPath, recursive: recursive) }
    }

    public func loadAllMissingCandidates() throws -> [LibraryTrackedFile] {
        try withDatabase { try $0.loadAllMissingCandidates() }
    }

    public func saveMutations(_ batch: LibraryMutationBatch) throws {
        try withDatabase { try $0.saveMutations(batch) }
    }

    public func migrateLegacyMarks(
        _ legacyMarks: [String: MediaMark]?,
        legacyAlreadyMigrated: Bool = false,
        pendingRelinks: [LibrarySnapshot.MarkRelink]? = nil
    ) throws -> MediaMarkTable.MigrationResult {
        try withDatabase {
            try $0.migrateLegacyMarks(
                legacyMarks,
                legacyAlreadyMigrated: legacyAlreadyMigrated,
                pendingRelinks: pendingRelinks
            )
        }
    }

    public func loadSnapshot() throws -> LibrarySnapshot {
        try withDatabase { try $0.loadSnapshot() }
    }

    public func saveSnapshot(_ snapshot: LibrarySnapshot) throws {
        try withDatabase { try $0.saveSnapshot(snapshot) }
    }

    public func remapFilePaths(_ mapping: [String: String]) throws -> Int {
        try withDatabase { try $0.remapFilePaths(mapping) }
    }

    public func importSlice(
        _ slice: LibraryFolderSlice,
        folderDefaults: [String: LibrarySnapshot.FolderSettings] = [:]
    ) throws {
        try withDatabase { try $0.importSlice(slice, folderDefaults: folderDefaults) }
    }

    private func withDatabase<T>(_ operation: (LibraryDatabase) throws -> T) throws -> T {
        guard !isRetired else {
            throw LibraryStoreError.unavailable("this project was closed and moved")
        }
        let db: LibraryDatabase
        if let existing = database {
            db = existing
        } else {
            let opened = try LibraryDatabase(
                file: file,
                supportedCapabilities: supportedCapabilities,
                busyTimeoutMilliseconds: busyTimeoutMilliseconds
            )
            database = opened
            db = opened
        }

        do {
            return try operation(db)
        } catch let error as LibraryStoreError {
            if case .sqlite(let code, _) = error {
                let primary = code & 0xFF
                if primary == SQLITE_IOERR || primary == SQLITE_CANTOPEN ||
                    primary == SQLITE_MISUSE || primary == SQLITE_READONLY ||
                    primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB {
                    database?.close()
                    database = nil
                }
            }
            throw error
        }
    }
}
