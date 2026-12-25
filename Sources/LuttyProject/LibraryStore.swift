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
    /// Every change is refused, whoever asks for it.
    public let isReadOnly: Bool
    /// Another copy of Lutty is writing this database, so it is opened without the right to change or tidy it.
    private let isInUse: Bool
    /// What a database in use held when it was first read. Every later read gives the same.
    private var savedSnapshot: LibrarySnapshot?
    private let supportedCapabilities: Set<String>
    private let busyTimeoutMilliseconds: Int32
    private var database: LibraryDatabase?
    private var isRetired = false
    /// Where files have gone since a read-only project was last written.
    private var moves = ProjectPathRemap()

    public init(
        file: URL = URL.applicationSupportDirectory.appending(path: "Lutty/library.sqlite"),
        supportedCapabilities: Set<String> = LibraryCapability.supported,
        busyTimeoutMilliseconds: Int32 = 5_000,
        isReadOnly: Bool = false,
        isInUse: Bool = false
    ) {
        self.file = file
        self.isReadOnly = isReadOnly || isInUse
        self.isInUse = isInUse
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
        guard !isReadOnly else {
            close()
            return
        }
        database?.checkpointAndClose()
        database = nil
    }

    /// Copies the database, with every edit saved so far, to `destination`. It runs on the actor, so a save made at the
    /// same moment is either wholly in the copy or wholly after it. Does nothing when there is no database yet.
    public func copyDatabase(to destination: URL) throws {
        guard !isRetired else {
            throw LibraryStoreError.unavailable("this project was closed and moved")
        }
        checkpointAndClose()
        let files = FileManager.default
        guard files.fileExists(atPath: file.path) else { return }
        try files.copyItem(at: file, to: destination)
        // Another connection can keep the checkpoint from finishing. The rest of the edits are then in the log.
        let log = URL(fileURLWithPath: file.path + "-wal")
        if let size = try? log.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            try files.copyItem(at: log, to: URL(fileURLWithPath: destination.path + "-wal"))
        }
    }

    /// Closes the database for good. Used before its project is moved or deleted: the store normally reopens on
    /// the next call and creates its folder, so a late save would bring an empty copy of the project back.
    public func retire() {
        checkpointAndClose()
        isRetired = true
    }

    /// Reads every edit under the path its file has now. A project that can be written to has its rows moved when it is
    /// opened. One that can't still names the old paths, and would look as if it had no edits.
    func readFollowing(_ moves: ProjectPathRemap) { self.moves = moves }

    public func loadGlobalState() throws -> LibraryGlobalState {
        try moves.updated(withDatabase { try $0.loadGlobalState() })
    }

    public func loadFolder(_ folderPath: String, recursive: Bool = false) throws -> LibraryFolderSlice {
        guard moves.isEmpty else {
            let folder = LibraryPathKey.normalizedFolderPath(folderPath)
            return try movedSlice {
                recursive ? LibraryPathKey.isDescendant(filePath: $0, ofFolderPath: folder)
                    : LibraryPathKey.parentDirectoryPath(forFilePath: $0) == folder
            }
        }
        return try withDatabase { try $0.loadFolder(folderPath, recursive: recursive) }
    }

    /// Everything saved for these files and for their virtual copies.
    public func loadFiles(_ filePaths: [String]) throws -> LibraryFolderSlice {
        guard moves.isEmpty else {
            let wanted = Set(filePaths.map(LibraryPathKey.normalizedFilePath))
            return try movedSlice { wanted.contains($0) || wanted.contains(VirtualCopyKey.sourcePath(of: $0)) }
        }
        return try withDatabase { try $0.loadFiles(filePaths) }
    }

    /// A folder's edits, and those of `files`, which can be anywhere. The folder alone says nothing about a file the
    /// person added from somewhere else.
    public func loadFolder(
        _ folderPath: String, recursive: Bool, keeping files: [String]
    ) throws -> LibraryFolderSlice {
        var slice = try loadFolder(folderPath, recursive: recursive)
        if !files.isEmpty { slice.merge(try loadFiles(files)) }
        return slice
    }

    private func movedSlice(_ isWanted: (String) -> Bool) throws -> LibraryFolderSlice {
        let saved = try loadSnapshot()
        func wanted<Value>(_ rows: [String: Value]?) -> [String: Value] { (rows ?? [:]).filter { isWanted($0.key) } }
        return LibraryFolderSlice(
            edits: wanted(saved.edits), momentsByFile: wanted(saved.momentsByFile), marks: wanted(saved.marks),
            enhanceByFile: wanted(saved.enhanceByFile), inheritedDefaults: wanted(saved.inheritedDefaults),
            postNotes: wanted(saved.postNotes), cameraFacts: wanted(saved.cameraFacts))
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
        try withDatabase(writing: true) { try $0.saveMutations(batch) }
    }

    /// Puts `folder` first in the recent folders, and drops the oldest ones past `limit`.
    public func recordRecentFolder(_ folder: URL, limit: Int) throws {
        let path = LibraryPathKey.normalizedFolderPath(folder.path)
        let saved = try loadGlobalState().recentFolders
        let recent = Array(([path] + saved.filter { $0 != path }).prefix(max(0, limit)))
        if recent != saved { try saveMutations(LibraryMutationBatch(recentFolders: recent)) }
    }

    public func loadSnapshot() throws -> LibrarySnapshot {
        if let savedSnapshot { return try moves.updated(savedSnapshot) }
        let loaded = try withDatabase { try $0.loadSnapshot() }
        if isInUse { savedSnapshot = loaded }
        return try moves.updated(loaded)
    }

    public func remapFilePaths(_ mapping: [String: String]) throws -> Int {
        try withDatabase(writing: true) { try $0.remapFilePaths(mapping) }
    }

    public func importSlice(
        _ slice: LibraryFolderSlice,
        folderDefaults: [String: LibrarySnapshot.FolderSettings] = [:],
        cameraClocks: [String: Double]? = nil
    ) throws {
        try withDatabase(writing: true) {
            try $0.importSlice(slice, folderDefaults: folderDefaults, cameraClocks: cameraClocks)
        }
    }

    private func withDatabase<T>(writing: Bool = false, _ operation: (LibraryDatabase) throws -> T) throws -> T {
        guard !isRetired else {
            throw LibraryStoreError.unavailable("this project was closed and moved")
        }
        // Opening a database that isn't there would create one.
        guard !isReadOnly || (!writing && FileManager.default.fileExists(atPath: file.path)) else {
            throw LibraryStoreError.unavailable("this project is open read-only")
        }
        let db: LibraryDatabase
        if let existing = database {
            db = existing
        } else {
            let opened = try LibraryDatabase(
                file: file,
                supportedCapabilities: supportedCapabilities,
                busyTimeoutMilliseconds: busyTimeoutMilliseconds,
                isReadOnly: isReadOnly,
                isInUse: isInUse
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
