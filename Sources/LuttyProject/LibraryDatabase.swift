import Darwin
import Foundation
import OSLog
import SQLite3
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Persistent SQLite v2 WAL database handle owned exclusively by `LibraryStore`.
internal final class LibraryDatabase {
    internal static let schemaVersion: Int32 = 2
    internal static let applicationID: Int32 = 0x4C544C42 // "LTLB"
    internal static let maximumPayloadBytes: Int = 16 * 1024 * 1024
    private static let extraMetaKeyPrefix = "extra."
    private static let inClauseChunkSize = 500

    private static let requiredV2Tables: Set<String> = [
        "library_meta",
        "folder_defaults",
        "place_names",
        "media_edits",
        "media_moments",
        "media_marks",
        "media_enhance_prefs",
        "media_inherited_defaults",
    ]

    private static let allV2Tables: Set<String> = requiredV2Tables.union([
        "media_post_notes",
    ])

    private static let mediaPostNotesSchemaSQL = """
        CREATE TABLE IF NOT EXISTS media_post_notes (
            file_path TEXT PRIMARY KEY NOT NULL,
            parent_dir TEXT NOT NULL,
            caption TEXT NOT NULL,
            alt_text TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_post_notes_parent ON media_post_notes (parent_dir);
        """

    private static let v2SchemaSQL = """
        CREATE TABLE IF NOT EXISTS library_meta (
            key TEXT PRIMARY KEY NOT NULL,
            value_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS folder_defaults (
            folder_path TEXT PRIMARY KEY NOT NULL,
            settings_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS place_names (
            coord_key TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS media_edits (
            file_path TEXT PRIMARY KEY NOT NULL,
            parent_dir TEXT NOT NULL,
            edit_json TEXT NOT NULL,
            bookmark BLOB,
            capabilities_json TEXT NOT NULL DEFAULT '[]',
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_edits_parent ON media_edits (parent_dir);
        CREATE INDEX IF NOT EXISTS idx_media_edits_capabilities ON media_edits (file_path) WHERE capabilities_json != '[]';
        CREATE TABLE IF NOT EXISTS media_moments (
            file_path TEXT PRIMARY KEY NOT NULL,
            parent_dir TEXT NOT NULL,
            moments_json TEXT NOT NULL,
            bookmark BLOB,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_moments_parent ON media_moments (parent_dir);
        CREATE TABLE IF NOT EXISTS media_marks (
            file_path TEXT PRIMARY KEY NOT NULL,
            parent_dir TEXT NOT NULL,
            mark TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_marks_parent ON media_marks (parent_dir);
        CREATE TABLE IF NOT EXISTS media_enhance_prefs (
            file_path TEXT PRIMARY KEY NOT NULL,
            parent_dir TEXT NOT NULL,
            enhance_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_enhance_parent ON media_enhance_prefs (parent_dir);
        CREATE TABLE IF NOT EXISTS media_inherited_defaults (
            file_path TEXT PRIMARY KEY NOT NULL,
            parent_dir TEXT NOT NULL,
            settings_json TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_media_inherited_parent ON media_inherited_defaults (parent_dir);
        \(mediaPostNotesSchemaSQL)
        """

    private enum PreflightOutcome {
        case readyV2
        case migrateV1(hasRow: Bool)
        case initializeEmpty
    }

    private var connection: OpaquePointer?
    private let canonicalFile: URL
    private let busyTimeoutMilliseconds: Int32
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let decoder = JSONDecoder()
    /// Which capabilities the global styles and composites need, for as long as `dataVersion` shows that no other
    /// connection has written. Any write to those keys, and any rollback, clears it.
    private var globalCapabilities: (dataVersion: Int64, names: Set<String>)?

    // MARK: - Open & Lifecycle

    init(
        file rawFile: URL,
        supportedCapabilities: Set<String> = LibraryCapability.supported,
        busyTimeoutMilliseconds: Int32 = 5_000
    ) throws {
        guard rawFile.isFileURL else {
            throw LibraryStoreError.unavailable("library path is not a file URL")
        }
        let fileName = rawFile.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != ".." else {
            throw LibraryStoreError.unavailable("library filename is invalid")
        }

        let timeout = max(0, busyTimeoutMilliseconds)
        self.busyTimeoutMilliseconds = timeout

        let canonicalDirectory = try Self.prepareParentDirectory(for: rawFile)
        let canonicalFile = canonicalDirectory.appending(path: fileName)
        self.canonicalFile = canonicalFile

        // Inspect target path via lstat before any open/create.
        let fileExists: Bool = try canonicalFile.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw LibraryStoreError.unavailable("invalid library path") }
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { return false }
                throw LibraryStoreError.unavailable("cannot inspect library file")
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                LuttyLog.library.error("Refusing non-regular library path \(LuttyLog.redactedPath(canonicalFile), privacy: .public)")
                throw LibraryStoreError.unavailable("library file must be a regular file")
            }
            guard info.st_uid == geteuid() else {
                LuttyLog.library.error("Refusing library owned by another user at \(LuttyLog.redactedPath(canonicalFile), privacy: .public)")
                throw LibraryStoreError.unavailable("library file owner mismatch")
            }
            return true
        }

        if !fileExists {
            try Self.createFreshDatabase(
                at: canonicalFile,
                in: canonicalDirectory,
                busyTimeoutMilliseconds: timeout
            )
        }

        // Re-verify regular file + ownership after creation (or race winner).
        try canonicalFile.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw LibraryStoreError.unavailable("invalid library path") }
            var info = stat()
            guard lstat(path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_uid == geteuid() else {
                throw LibraryStoreError.unavailable("library file validation failed")
            }
        }

        // Non-mutating read-only preflight MUST succeed before READWRITE open, chmod, or WAL.
        let preflight = try Self.preflightReadOnly(
            file: canonicalFile,
            supportedCapabilities: supportedCapabilities,
            busyTimeoutMilliseconds: timeout
        )

        // Preflight passed: safe to tighten permissions without following symlinks (best effort) and open READWRITE.
        canonicalFile.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            _ = fchmod(fd, 0o600)
        }

        var opened: OpaquePointer?
        let openResult = canonicalFile.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(
                path,
                &opened,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
                nil
            )
        }
        guard openResult == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw LibraryStoreError.sqlite(code: openResult, operation: "open")
        }
        self.connection = opened
        sqlite3_busy_timeout(opened, timeout)

        do {
            switch preflight {
            case .readyV2:
                try verifyReadyV2OnRWHandle(supportedCapabilities: supportedCapabilities)
            case .initializeEmpty:
                try initializeEmptyFileIfNeeded(supportedCapabilities: supportedCapabilities)
            case .migrateV1(let hasRow):
                if hasRow {
                    try Self.createV1BackupIfNeeded(for: canonicalFile, in: canonicalDirectory)
                }
                try migrateV1ToV2(supportedCapabilities: supportedCapabilities)
            }
            try enableWAL(busyTimeoutMilliseconds: timeout)
        } catch {
            close()
            throw error
        }
    }

    deinit {
        close()
    }

    func close() {
        guard let conn = connection else { return }
        connection = nil
        sqlite3_close(conn)
    }

    func checkpointAndClose() {
        guard let conn = connection else { return }
        sqlite3_busy_timeout(conn, 0)
        _ = sqlite3_wal_checkpoint_v2(conn, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        connection = nil
        sqlite3_close(conn)
    }

    // MARK: - Queries

    func loadGlobalState() throws -> LibraryGlobalState {
        try readTransaction {
            try readGlobalStateInTransaction()
        }
    }

    func loadFolder(_ folderPath: String, recursive: Bool) throws -> LibraryFolderSlice {
        let dir = LibraryPathKey.normalizedFolderPath(folderPath)
        let filter = Self.folderFilter(forNormalizedDir: dir, recursive: recursive)
        return try readTransaction {
            var slice = LibraryFolderSlice()

            try withStatement("SELECT file_path, edit_json, bookmark FROM media_edits\(filter.clause)") { stmt in
                try bindFolderFilter(filter, to: stmt)
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "loadFolder.edits")
                    guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                        throw LibraryStoreError.corruptLibrary("null column in media_edits")
                    }
                    var edit = try decodeJSON(LibrarySnapshot.Edit.self, from: json, context: "media_edits")
                    edit.bookmark = blob(stmt, at: 2)
                    slice.edits[path] = edit
                }
            }

            try withStatement("SELECT file_path, moments_json, bookmark FROM media_moments\(filter.clause)") { stmt in
                try bindFolderFilter(filter, to: stmt)
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "loadFolder.moments")
                    guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                        throw LibraryStoreError.corruptLibrary("null column in media_moments")
                    }
                    let moments = try decodeJSON(ClipMoments.self, from: json, context: "media_moments")
                    slice.momentsByFile[path] = LibrarySnapshot.MomentRecord(moments: moments, bookmark: blob(stmt, at: 2))
                }
            }

            try withStatement("SELECT file_path, mark FROM media_marks\(filter.clause)") { stmt in
                try bindFolderFilter(filter, to: stmt)
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "loadFolder.marks")
                    guard let path = text(stmt, at: 0), let raw = text(stmt, at: 1) else { continue }
                    if let mark = MediaMark(rawValue: raw), mark != .unmarked {
                        slice.marks[path] = mark
                    }
                }
            }

            try withStatement("SELECT file_path, enhance_json FROM media_enhance_prefs\(filter.clause)") { stmt in
                try bindFolderFilter(filter, to: stmt)
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "loadFolder.enhance")
                    guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                        throw LibraryStoreError.corruptLibrary("null column in media_enhance_prefs")
                    }
                    let record = try decodeJSON(EnhanceRecord.self, from: json, context: "media_enhance_prefs")
                    if !record.isEmpty {
                        slice.enhanceByFile[path] = record
                    }
                }
            }

            try withStatement("SELECT file_path, settings_json FROM media_inherited_defaults\(filter.clause)") { stmt in
                try bindFolderFilter(filter, to: stmt)
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "loadFolder.inherited")
                    guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                        throw LibraryStoreError.corruptLibrary("null column in media_inherited_defaults")
                    }
                    slice.inheritedDefaults[path] = try decodeJSON(
                        LibrarySnapshot.FolderSettings.self,
                        from: json,
                        context: "media_inherited_defaults"
                    )
                }
            }

            try withStatement("SELECT file_path, caption, alt_text FROM media_post_notes\(filter.clause)") { stmt in
                try bindFolderFilter(filter, to: stmt)
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "loadFolder.postNotes")
                    guard let path = text(stmt, at: 0), let caption = text(stmt, at: 1), let altText = text(stmt, at: 2) else {
                        throw LibraryStoreError.corruptLibrary("null column in media_post_notes")
                    }
                    if !(caption.isEmpty && altText.isEmpty) {
                        slice.postNotes[path] = PostNotes(caption: caption, altText: altText)
                    }
                }
            }

            return slice
        }
    }

    func loadFiles(_ filePaths: [String]) throws -> LibraryFolderSlice {
        let normalized = Array(Set(filePaths.map(LibraryPathKey.normalizedFilePath))).sorted()
        guard !normalized.isEmpty else { return LibraryFolderSlice() }

        return try readTransaction {
            var slice = LibraryFolderSlice()
            var start = 0
            while start < normalized.count {
                try Task.checkCancellation()
                let end = min(start + Self.inClauseChunkSize, normalized.count)
                let chunk = Array(normalized[start..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")

                try withStatement("SELECT file_path, edit_json, bookmark FROM media_edits WHERE file_path IN (\(placeholders))") { stmt in
                    for (idx, path) in chunk.enumerated() {
                        try bind(path, to: stmt, at: Int32(idx + 1))
                    }
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { break }
                        try check(status, expecting: SQLITE_ROW, operation: "loadFiles.edits")
                        guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                            throw LibraryStoreError.corruptLibrary("null column in media_edits")
                        }
                        var edit = try decodeJSON(LibrarySnapshot.Edit.self, from: json, context: "media_edits")
                        edit.bookmark = blob(stmt, at: 2)
                        slice.edits[path] = edit
                    }
                }

                try withStatement("SELECT file_path, moments_json, bookmark FROM media_moments WHERE file_path IN (\(placeholders))") { stmt in
                    for (idx, path) in chunk.enumerated() {
                        try bind(path, to: stmt, at: Int32(idx + 1))
                    }
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { break }
                        try check(status, expecting: SQLITE_ROW, operation: "loadFiles.moments")
                        guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                            throw LibraryStoreError.corruptLibrary("null column in media_moments")
                        }
                        let moments = try decodeJSON(ClipMoments.self, from: json, context: "media_moments")
                        slice.momentsByFile[path] = LibrarySnapshot.MomentRecord(moments: moments, bookmark: blob(stmt, at: 2))
                    }
                }

                try withStatement("SELECT file_path, mark FROM media_marks WHERE file_path IN (\(placeholders))") { stmt in
                    for (idx, path) in chunk.enumerated() {
                        try bind(path, to: stmt, at: Int32(idx + 1))
                    }
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { break }
                        try check(status, expecting: SQLITE_ROW, operation: "loadFiles.marks")
                        guard let path = text(stmt, at: 0), let raw = text(stmt, at: 1) else { continue }
                        if let mark = MediaMark(rawValue: raw), mark != .unmarked {
                            slice.marks[path] = mark
                        }
                    }
                }

                try withStatement("SELECT file_path, enhance_json FROM media_enhance_prefs WHERE file_path IN (\(placeholders))") { stmt in
                    for (idx, path) in chunk.enumerated() {
                        try bind(path, to: stmt, at: Int32(idx + 1))
                    }
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { break }
                        try check(status, expecting: SQLITE_ROW, operation: "loadFiles.enhance")
                        guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                            throw LibraryStoreError.corruptLibrary("null column in media_enhance_prefs")
                        }
                        let record = try decodeJSON(EnhanceRecord.self, from: json, context: "media_enhance_prefs")
                        if !record.isEmpty {
                            slice.enhanceByFile[path] = record
                        }
                    }
                }

                try withStatement("SELECT file_path, settings_json FROM media_inherited_defaults WHERE file_path IN (\(placeholders))") { stmt in
                    for (idx, path) in chunk.enumerated() {
                        try bind(path, to: stmt, at: Int32(idx + 1))
                    }
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { break }
                        try check(status, expecting: SQLITE_ROW, operation: "loadFiles.inherited")
                        guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                            throw LibraryStoreError.corruptLibrary("null column in media_inherited_defaults")
                        }
                        slice.inheritedDefaults[path] = try decodeJSON(
                            LibrarySnapshot.FolderSettings.self,
                            from: json,
                            context: "media_inherited_defaults"
                        )
                    }
                }

                try withStatement("SELECT file_path, caption, alt_text FROM media_post_notes WHERE file_path IN (\(placeholders))") { stmt in
                    for (idx, path) in chunk.enumerated() {
                        try bind(path, to: stmt, at: Int32(idx + 1))
                    }
                    while true {
                        let status = sqlite3_step(stmt)
                        if status == SQLITE_DONE { break }
                        try check(status, expecting: SQLITE_ROW, operation: "loadFiles.postNotes")
                        guard let path = text(stmt, at: 0), let caption = text(stmt, at: 1), let altText = text(stmt, at: 2) else {
                            throw LibraryStoreError.corruptLibrary("null column in media_post_notes")
                        }
                        if !(caption.isEmpty && altText.isEmpty) {
                            slice.postNotes[path] = PostNotes(caption: caption, altText: altText)
                        }
                    }
                }

                start = end
            }
            return slice
        }
    }

    func hasRecords(for filePath: String) throws -> LibraryFileRecordPresence {
        let key = LibraryPathKey.normalizedFilePath(filePath)
        return try readTransaction {
            let hasEdit = try exists(table: "media_edits", filePath: key)
            let hasMoments = try exists(table: "media_moments", filePath: key)
            let hasMark = try exists(table: "media_marks", filePath: key)
            let hasEnhance = try exists(table: "media_enhance_prefs", filePath: key)
            let hasPostNotes = try exists(table: "media_post_notes", filePath: key)
            let inherited: LibrarySnapshot.FolderSettings? = try withStatement(
                "SELECT settings_json FROM media_inherited_defaults WHERE file_path = ?1"
            ) { stmt in
                try bind(key, to: stmt, at: 1)
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return nil }
                try check(status, expecting: SQLITE_ROW, operation: "hasRecords.inherited")
                guard let json = text(stmt, at: 0) else { return nil }
                return try decodeJSON(LibrarySnapshot.FolderSettings.self, from: json, context: "media_inherited_defaults")
            }
            return LibraryFileRecordPresence(
                hasEdit: hasEdit,
                hasMoments: hasMoments,
                hasMark: hasMark,
                hasEnhance: hasEnhance,
                inheritedDefaults: inherited,
                hasPostNotes: hasPostNotes
            )
        }
    }

    func loadSampleCandidates() throws -> [LibraryTrackedFile] {
        let samplePredicate = """
             WHERE t.parent_dir LIKE '%/Contents/Resources/Samples/%' ESCAPE '\\'
                OR t.parent_dir LIKE '%/Contents/Resources/Samples' ESCAPE '\\'
                OR t.parent_dir LIKE '%/Samples/Media/%' ESCAPE '\\'
                OR t.parent_dir LIKE '%/Samples/Media' ESCAPE '\\'
                OR t.parent_dir LIKE '%/Samples/Extra/%' ESCAPE '\\'
                OR t.parent_dir LIKE '%/Samples/Extra' ESCAPE '\\'
            """
        let candidates = try readTransaction {
            try loadTrackedFilesInTransaction(whereClause: samplePredicate) { _ in }
        }
        return candidates.filter { MissingMediaResolver.sampleSubpath(from: $0.filePath) != nil }
    }

    func loadMissingCandidates(in folderPath: String, recursive: Bool) throws -> [LibraryTrackedFile] {
        let dir = LibraryPathKey.normalizedFolderPath(folderPath)
        let filter = Self.folderFilter(forNormalizedDir: dir, recursive: recursive, alias: "t")
        return try readTransaction {
            try loadTrackedFilesInTransaction(whereClause: filter.clause) { stmt in
                try bindFolderFilter(filter, to: stmt)
            }
        }
    }

    func loadAllMissingCandidates() throws -> [LibraryTrackedFile] {
        try readTransaction {
            try loadTrackedFilesInTransaction(whereClause: "") { _ in }
        }
    }

    func loadSnapshot() throws -> LibrarySnapshot {
        try readTransaction {
            let global = try readGlobalStateInTransaction()
            let slice = try loadAllPerFileTablesInTransaction()
            return LibrarySnapshot(
                edits: slice.edits,
                momentsByFile: slice.momentsByFile.isEmpty ? nil : slice.momentsByFile,
                recentFolders: global.recentFolders,
                defaults: global.defaults,
                styles: global.styles,
                page: global.page,
                inheritedDefaults: slice.inheritedDefaults.isEmpty ? nil : slice.inheritedDefaults,
                pendingMarkRelinks: global.pendingMarkRelinks,
                enhanceByFile: slice.enhanceByFile.isEmpty ? nil : slice.enhanceByFile,
                placeNames: global.placeNames,
                marks: slice.marks.isEmpty ? nil : slice.marks,
                customStyles: global.customStyles,
                compositeProjects: global.compositeProjects,
                profileGridOrder: global.profileGridOrder,
                postNotes: slice.postNotes.isEmpty ? nil : slice.postNotes,
                unknownFields: global.extraUnknownFields
            )
        }
    }

    // MARK: - Mutations

    func saveMutations(_ batch: LibraryMutationBatch) throws {
        guard !batch.isEmpty else { return }
        try Task.checkCancellation()

        // Pre-encode and validate payload limits outside the SQLite write lock.
        struct PreparedEdit {
            let filePath: String
            let parentDir: String
            let json: String
            let bookmark: Data?
            let capabilitiesJSON: String
        }
        struct PreparedMoments {
            let filePath: String
            let parentDir: String
            let json: String
            let bookmark: Data?
        }
        struct PreparedEnhance {
            let filePath: String
            let parentDir: String
            let json: String
        }
        struct PreparedFolderSettings {
            let key: String
            let parentDir: String
            let json: String
        }
        struct PreparedPostNotes {
            let filePath: String
            let parentDir: String
            let caption: String
            let altText: String
        }

        var normalizedBatch = LibraryMutationBatch()
        normalizedBatch.merge(batch)

        var preparedEdits: [PreparedEdit] = []
        preparedEdits.reserveCapacity(normalizedBatch.upsertEdits.count)
        for path in normalizedBatch.upsertEdits.keys.sorted() {
            guard let edit = normalizedBatch.upsertEdits[path] else { continue }
            if let bookmark = edit.bookmark, bookmark.count > Self.maximumPayloadBytes {
                throw LibraryStoreError.payloadTooLarge
            }
            let json = try encodeJSON(edit.withoutBookmark())
            let capsJSON = try encodeJSON(LibraryCapability.required(for: edit).sorted())
            preparedEdits.append(PreparedEdit(
                filePath: path,
                parentDir: LibraryPathKey.parentDirectoryPath(forFilePath: path),
                json: json,
                bookmark: edit.bookmark,
                capabilitiesJSON: capsJSON
            ))
        }

        for (_, bookmark) in normalizedBatch.updateEditBookmarks {
            if let bookmark, bookmark.count > Self.maximumPayloadBytes {
                throw LibraryStoreError.payloadTooLarge
            }
        }

        var preparedMoments: [PreparedMoments] = []
        preparedMoments.reserveCapacity(normalizedBatch.upsertMoments.count)
        for path in normalizedBatch.upsertMoments.keys.sorted() {
            guard let record = normalizedBatch.upsertMoments[path] else { continue }
            if let bookmark = record.bookmark, bookmark.count > Self.maximumPayloadBytes {
                throw LibraryStoreError.payloadTooLarge
            }
            let json = try encodeJSON(record.moments)
            preparedMoments.append(PreparedMoments(
                filePath: path,
                parentDir: LibraryPathKey.parentDirectoryPath(forFilePath: path),
                json: json,
                bookmark: record.bookmark
            ))
        }

        for (_, bookmark) in normalizedBatch.updateMomentsBookmarks {
            if let bookmark, bookmark.count > Self.maximumPayloadBytes {
                throw LibraryStoreError.payloadTooLarge
            }
        }

        var preparedEnhance: [PreparedEnhance] = []
        preparedEnhance.reserveCapacity(normalizedBatch.upsertEnhance.count)
        for path in normalizedBatch.upsertEnhance.keys.sorted() {
            guard let record = normalizedBatch.upsertEnhance[path], !record.isEmpty else { continue }
            preparedEnhance.append(PreparedEnhance(
                filePath: path,
                parentDir: LibraryPathKey.parentDirectoryPath(forFilePath: path),
                json: try encodeJSON(record)
            ))
        }

        var preparedInherited: [PreparedFolderSettings] = []
        preparedInherited.reserveCapacity(normalizedBatch.upsertInheritedDefaults.count)
        for path in normalizedBatch.upsertInheritedDefaults.keys.sorted() {
            guard let settings = normalizedBatch.upsertInheritedDefaults[path] else { continue }
            preparedInherited.append(PreparedFolderSettings(
                key: path,
                parentDir: LibraryPathKey.parentDirectoryPath(forFilePath: path),
                json: try encodeJSON(settings)
            ))
        }

        var preparedPostNotes: [PreparedPostNotes] = []
        preparedPostNotes.reserveCapacity(normalizedBatch.upsertPostNotes.count)
        for path in normalizedBatch.upsertPostNotes.keys.sorted() {
            guard let notes = normalizedBatch.upsertPostNotes[path],
                  !(notes.caption.isEmpty && notes.altText.isEmpty) else { continue }
            if notes.caption.utf8.count > Self.maximumPayloadBytes ||
                notes.altText.utf8.count > Self.maximumPayloadBytes {
                throw LibraryStoreError.payloadTooLarge
            }
            preparedPostNotes.append(PreparedPostNotes(
                filePath: path,
                parentDir: LibraryPathKey.parentDirectoryPath(forFilePath: path),
                caption: notes.caption,
                altText: notes.altText
            ))
        }

        var preparedFolderDefaults: [PreparedFolderSettings] = []
        preparedFolderDefaults.reserveCapacity(normalizedBatch.upsertFolderDefaults.count)
        for folder in normalizedBatch.upsertFolderDefaults.keys.sorted() {
            guard let settings = normalizedBatch.upsertFolderDefaults[folder] else { continue }
            preparedFolderDefaults.append(PreparedFolderSettings(
                key: folder,
                parentDir: "",
                json: try encodeJSON(settings)
            ))
        }

        let recentFoldersJSON = try normalizedBatch.recentFolders.map(encodeJSON)
        let stylesJSON = try normalizedBatch.styles.map(encodeJSON)
        let pageJSON: String?? = try normalizedBatch.page.map { maybe in
            try maybe.map(encodeJSON)
        }
        let pendingRelinksJSON: String?? = try normalizedBatch.pendingMarkRelinks.map { maybe in
            guard let list = maybe, !list.isEmpty else { return nil }
            return try encodeJSON(list)
        }
        let customStylesJSON: String?? = try normalizedBatch.customStyles.map { maybe in
            guard let list = maybe, !list.isEmpty else { return nil }
            return try encodeJSON(list)
        }
        let compositeProjectsJSON: String?? = try normalizedBatch.compositeProjects.map { maybe in
            guard let list = maybe, !list.isEmpty else { return nil }
            return try encodeJSON(list)
        }
        let profileGridOrderJSON: String?? = try normalizedBatch.profileGridOrder.map { maybe in
            guard let orders = maybe, !orders.isEmpty else { return nil }
            return try encodeJSON(orders)
        }

        let shouldRecomputeCapabilities =
            !normalizedBatch.upsertEdits.isEmpty ||
            !normalizedBatch.deleteEdits.isEmpty ||
            normalizedBatch.customStyles != nil ||
            normalizedBatch.compositeProjects != nil ||
            !normalizedBatch.extraRequiredCapabilities.isEmpty

        let now = Self.currentTimestamp()

        try writeTransaction {
            // 1. Edits
            if !normalizedBatch.deleteEdits.isEmpty {
                try withStatement("DELETE FROM media_edits WHERE file_path = ?1") { stmt in
                    for path in normalizedBatch.deleteEdits.sorted() {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "deleteEdits")
                        try reset(stmt)
                    }
                }
            }
            if !preparedEdits.isEmpty {
                try withStatement("""
                    INSERT INTO media_edits (file_path, parent_dir, edit_json, bookmark, capabilities_json, updated_at)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        edit_json = excluded.edit_json,
                        bookmark = excluded.bookmark,
                        capabilities_json = excluded.capabilities_json,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for item in preparedEdits {
                        try bind(item.filePath, to: stmt, at: 1)
                        try bind(item.parentDir, to: stmt, at: 2)
                        try bind(item.json, to: stmt, at: 3)
                        try bindOptionalBlob(item.bookmark, to: stmt, at: 4)
                        try bind(item.capabilitiesJSON, to: stmt, at: 5)
                        try check(sqlite3_bind_int64(stmt, 6, now), operation: "upsertEdits.bindTime")
                        try done(stmt, operation: "upsertEdits")
                        try reset(stmt)
                    }
                }
            }
            if !normalizedBatch.updateEditBookmarks.isEmpty {
                try withStatement("UPDATE media_edits SET bookmark = ?1, updated_at = ?2 WHERE file_path = ?3") { stmt in
                    for path in normalizedBatch.updateEditBookmarks.keys.sorted() {
                        let bookmark = normalizedBatch.updateEditBookmarks[path] ?? nil
                        try bindOptionalBlob(bookmark, to: stmt, at: 1)
                        try check(sqlite3_bind_int64(stmt, 2, now), operation: "updateEditBookmarks.bindTime")
                        try bind(path, to: stmt, at: 3)
                        try done(stmt, operation: "updateEditBookmarks")
                        try reset(stmt)
                    }
                }
            }

            // 2. Moments
            if !normalizedBatch.deleteMoments.isEmpty {
                try withStatement("DELETE FROM media_moments WHERE file_path = ?1") { stmt in
                    for path in normalizedBatch.deleteMoments.sorted() {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "deleteMoments")
                        try reset(stmt)
                    }
                }
            }
            if !preparedMoments.isEmpty {
                try withStatement("""
                    INSERT INTO media_moments (file_path, parent_dir, moments_json, bookmark, updated_at)
                    VALUES (?1, ?2, ?3, ?4, ?5)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        moments_json = excluded.moments_json,
                        bookmark = excluded.bookmark,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for item in preparedMoments {
                        try bind(item.filePath, to: stmt, at: 1)
                        try bind(item.parentDir, to: stmt, at: 2)
                        try bind(item.json, to: stmt, at: 3)
                        try bindOptionalBlob(item.bookmark, to: stmt, at: 4)
                        try check(sqlite3_bind_int64(stmt, 5, now), operation: "upsertMoments.bindTime")
                        try done(stmt, operation: "upsertMoments")
                        try reset(stmt)
                    }
                }
            }
            if !normalizedBatch.updateMomentsBookmarks.isEmpty {
                try withStatement("UPDATE media_moments SET bookmark = ?1, updated_at = ?2 WHERE file_path = ?3") { stmt in
                    for path in normalizedBatch.updateMomentsBookmarks.keys.sorted() {
                        let bookmark = normalizedBatch.updateMomentsBookmarks[path] ?? nil
                        try bindOptionalBlob(bookmark, to: stmt, at: 1)
                        try check(sqlite3_bind_int64(stmt, 2, now), operation: "updateMomentsBookmarks.bindTime")
                        try bind(path, to: stmt, at: 3)
                        try done(stmt, operation: "updateMomentsBookmarks")
                        try reset(stmt)
                    }
                }
            }

            // 3. Marks
            if !normalizedBatch.deleteMarks.isEmpty {
                try withStatement("DELETE FROM media_marks WHERE file_path = ?1") { stmt in
                    for path in normalizedBatch.deleteMarks.sorted() {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "deleteMarks")
                        try reset(stmt)
                    }
                }
            }
            if !normalizedBatch.upsertMarks.isEmpty {
                try withStatement("""
                    INSERT INTO media_marks (file_path, parent_dir, mark, updated_at)
                    VALUES (?1, ?2, ?3, ?4)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        mark = excluded.mark,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for path in normalizedBatch.upsertMarks.keys.sorted() {
                        guard let mark = normalizedBatch.upsertMarks[path], mark != .unmarked else { continue }
                        try bind(path, to: stmt, at: 1)
                        try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                        try bind(mark.rawValue, to: stmt, at: 3)
                        try check(sqlite3_bind_int64(stmt, 4, now), operation: "upsertMarks.bindTime")
                        try done(stmt, operation: "upsertMarks")
                        try reset(stmt)
                    }
                }
            }

            // 4. Enhance
            if !normalizedBatch.deleteEnhance.isEmpty {
                try withStatement("DELETE FROM media_enhance_prefs WHERE file_path = ?1") { stmt in
                    for path in normalizedBatch.deleteEnhance.sorted() {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "deleteEnhance")
                        try reset(stmt)
                    }
                }
            }
            if !preparedEnhance.isEmpty {
                try withStatement("""
                    INSERT INTO media_enhance_prefs (file_path, parent_dir, enhance_json, updated_at)
                    VALUES (?1, ?2, ?3, ?4)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        enhance_json = excluded.enhance_json,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for item in preparedEnhance {
                        try bind(item.filePath, to: stmt, at: 1)
                        try bind(item.parentDir, to: stmt, at: 2)
                        try bind(item.json, to: stmt, at: 3)
                        try check(sqlite3_bind_int64(stmt, 4, now), operation: "upsertEnhance.bindTime")
                        try done(stmt, operation: "upsertEnhance")
                        try reset(stmt)
                    }
                }
            }

            // 5. Inherited defaults
            if !normalizedBatch.deleteInheritedDefaults.isEmpty {
                try withStatement("DELETE FROM media_inherited_defaults WHERE file_path = ?1") { stmt in
                    for path in normalizedBatch.deleteInheritedDefaults.sorted() {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "deleteInheritedDefaults")
                        try reset(stmt)
                    }
                }
            }
            if !preparedInherited.isEmpty {
                try withStatement("""
                    INSERT INTO media_inherited_defaults (file_path, parent_dir, settings_json, updated_at)
                    VALUES (?1, ?2, ?3, ?4)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        settings_json = excluded.settings_json,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for item in preparedInherited {
                        try bind(item.key, to: stmt, at: 1)
                        try bind(item.parentDir, to: stmt, at: 2)
                        try bind(item.json, to: stmt, at: 3)
                        try check(sqlite3_bind_int64(stmt, 4, now), operation: "upsertInheritedDefaults.bindTime")
                        try done(stmt, operation: "upsertInheritedDefaults")
                        try reset(stmt)
                    }
                }
            }

            // 5b. Post notes
            if !normalizedBatch.deletePostNotes.isEmpty {
                try withStatement("DELETE FROM media_post_notes WHERE file_path = ?1") { stmt in
                    for path in normalizedBatch.deletePostNotes.sorted() {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "deletePostNotes")
                        try reset(stmt)
                    }
                }
            }
            if !preparedPostNotes.isEmpty {
                try withStatement("""
                    INSERT INTO media_post_notes (file_path, parent_dir, caption, alt_text)
                    VALUES (?1, ?2, ?3, ?4)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        caption = excluded.caption,
                        alt_text = excluded.alt_text
                    """) { stmt in
                    for item in preparedPostNotes {
                        try bind(item.filePath, to: stmt, at: 1)
                        try bind(item.parentDir, to: stmt, at: 2)
                        try bind(item.caption, to: stmt, at: 3)
                        try bind(item.altText, to: stmt, at: 4)
                        try done(stmt, operation: "upsertPostNotes")
                        try reset(stmt)
                    }
                }
            }

            // 6. Folder defaults
            if !normalizedBatch.deleteFolderDefaults.isEmpty {
                try withStatement("DELETE FROM folder_defaults WHERE folder_path = ?1") { stmt in
                    for folder in normalizedBatch.deleteFolderDefaults.sorted() {
                        try bind(folder, to: stmt, at: 1)
                        try done(stmt, operation: "deleteFolderDefaults")
                        try reset(stmt)
                    }
                }
            }
            if !preparedFolderDefaults.isEmpty {
                try withStatement("""
                    INSERT INTO folder_defaults (folder_path, settings_json, updated_at)
                    VALUES (?1, ?2, ?3)
                    ON CONFLICT(folder_path) DO UPDATE SET
                        settings_json = excluded.settings_json,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for item in preparedFolderDefaults {
                        try bind(item.key, to: stmt, at: 1)
                        try bind(item.json, to: stmt, at: 2)
                        try check(sqlite3_bind_int64(stmt, 3, now), operation: "upsertFolderDefaults.bindTime")
                        try done(stmt, operation: "upsertFolderDefaults")
                        try reset(stmt)
                    }
                }
            }

            // 7. Place names
            if let maybePlaces = normalizedBatch.replacePlaceNames {
                try execute("DELETE FROM place_names", operation: "replacePlaceNames.clear")
                if let places = maybePlaces, !places.isEmpty {
                    try withStatement("INSERT INTO place_names (coord_key, name, updated_at) VALUES (?1, ?2, ?3)") { stmt in
                        for coordKey in places.keys.sorted() {
                            guard let name = places[coordKey] else { continue }
                            try bind(coordKey, to: stmt, at: 1)
                            try bind(name, to: stmt, at: 2)
                            try check(sqlite3_bind_int64(stmt, 3, now), operation: "replacePlaceNames.bindTime")
                            try done(stmt, operation: "replacePlaceNames.insert")
                            try reset(stmt)
                        }
                    }
                }
            }

            // 8. Global library_meta
            if let json = recentFoldersJSON {
                try upsertMeta(key: "recentFolders", json: json, timestamp: now)
            }
            if let json = stylesJSON {
                try upsertMeta(key: "styles", json: json, timestamp: now)
            }
            if let maybeJSON = pageJSON {
                try setOptionalMeta(key: "page", json: maybeJSON, timestamp: now)
            }
            if let maybeJSON = pendingRelinksJSON {
                try setOptionalMeta(key: "pendingMarkRelinks", json: maybeJSON, timestamp: now)
            }
            if let maybeJSON = customStylesJSON {
                try setOptionalMeta(key: "customStyles", json: maybeJSON, timestamp: now)
            }
            if let maybeJSON = compositeProjectsJSON {
                try setOptionalMeta(key: "compositeProjects", json: maybeJSON, timestamp: now)
            }
            if let maybeJSON = profileGridOrderJSON {
                try setOptionalMeta(key: "profileGridOrder", json: maybeJSON, timestamp: now)
            }

            if shouldRecomputeCapabilities {
                try recomputeRequiredCapabilitiesInTransaction(
                    extra: normalizedBatch.extraRequiredCapabilities,
                    timestamp: now
                )
            }
        }
    }

    func migrateLegacyMarks(
        _ legacyMarks: [String: MediaMark]?,
        legacyAlreadyMigrated: Bool = false,
        pendingRelinks: [LibrarySnapshot.MarkRelink]? = nil
    ) throws -> MediaMarkTable.MigrationResult {
        let now = Self.currentTimestamp()
        return try writeTransaction {
            var currentMarks: [String: MediaMark] = [:]
            try withStatement("SELECT file_path, mark FROM media_marks") { stmt in
                while true {
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    try check(status, expecting: SQLITE_ROW, operation: "migrateLegacyMarks.read")
                    guard let path = text(stmt, at: 0), let raw = text(stmt, at: 1) else { continue }
                    if let mark = MediaMark(rawValue: raw), mark != .unmarked {
                        currentMarks[path] = mark
                    }
                }
            }

            let storedPendingRelinks: [LibrarySnapshot.MarkRelink]? = try readMetaJSON(key: "pendingMarkRelinks").map {
                try decodeJSON([LibrarySnapshot.MarkRelink].self, from: $0, context: "library_meta.pendingMarkRelinks")
            }
            let effectiveRelinks = (pendingRelinks ?? storedPendingRelinks ?? []).map {
                MediaMarkTable.PendingRelink(source: $0.source, destination: $0.destination, mark: $0.mark)
            }

            let result = MediaMarkTable.loadAndMigrate(
                libraryMarks: currentMarks.isEmpty ? nil : currentMarks,
                legacyMarks: legacyMarks,
                legacyAlreadyMigrated: legacyAlreadyMigrated,
                pendingRelinks: effectiveRelinks
            )

            let targetMarks = result.table.dictionary
            let toDelete = currentMarks.keys.filter { targetMarks[$0] == nil }.sorted()
            let toUpsert = targetMarks.keys.filter { targetMarks[$0] != currentMarks[$0] }.sorted()

            if !toDelete.isEmpty {
                try withStatement("DELETE FROM media_marks WHERE file_path = ?1") { stmt in
                    for path in toDelete {
                        try bind(path, to: stmt, at: 1)
                        try done(stmt, operation: "migrateLegacyMarks.delete")
                        try reset(stmt)
                    }
                }
            }
            if !toUpsert.isEmpty {
                try withStatement("""
                    INSERT INTO media_marks (file_path, parent_dir, mark, updated_at)
                    VALUES (?1, ?2, ?3, ?4)
                    ON CONFLICT(file_path) DO UPDATE SET
                        parent_dir = excluded.parent_dir,
                        mark = excluded.mark,
                        updated_at = excluded.updated_at
                    """) { stmt in
                    for path in toUpsert {
                        guard let mark = targetMarks[path], mark != .unmarked else { continue }
                        try bind(path, to: stmt, at: 1)
                        try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                        try bind(mark.rawValue, to: stmt, at: 3)
                        try check(sqlite3_bind_int64(stmt, 4, now), operation: "migrateLegacyMarks.bindTime")
                        try done(stmt, operation: "migrateLegacyMarks.upsert")
                        try reset(stmt)
                    }
                }
            }

            if storedPendingRelinks != nil || !effectiveRelinks.isEmpty {
                try deleteMeta(key: "pendingMarkRelinks")
            }

            return result
        }
    }

    func saveSnapshot(_ snapshot: LibrarySnapshot) throws {
        try Task.checkCancellation()
        let now = Self.currentTimestamp()
        try writeTransaction {
            for table in Self.allV2Tables.sorted() {
                try execute("DELETE FROM \(table)", operation: "saveSnapshot.clear.\(table)")
            }
            _ = try writeNormalizedSnapshotInTransaction(snapshot, timestamp: now)
        }
    }

    func remapFilePaths(_ mapping: [String: String]) throws -> Int {
        guard !mapping.isEmpty else { return 0 }
        try Task.checkCancellation()

        let normalizedRaw = Self.normalizeKeyed(mapping, normalize: LibraryPathKey.normalizedFilePath)
        var pairs: [String: String] = [:]
        pairs.reserveCapacity(normalizedRaw.count)
        for (oldPath, newRaw) in normalizedRaw {
            guard !oldPath.isEmpty else { continue }
            let newPath = LibraryPathKey.normalizedFilePath(newRaw)
            guard !newPath.isEmpty, oldPath != newPath else { continue }
            pairs[oldPath] = newPath
        }
        guard !pairs.isEmpty else { return 0 }

        var ordered: [(oldPath: String, newPath: String)] = []
        ordered.reserveCapacity(pairs.count)
        var remaining = pairs
        while !remaining.isEmpty {
            let ready = remaining.keys.filter { key in
                guard let destination = remaining[key] else { return false }
                return remaining[destination] == nil
            }.sorted()
            if ready.isEmpty {
                for key in remaining.keys.sorted() {
                    if let target = remaining.removeValue(forKey: key) {
                        ordered.append((oldPath: key, newPath: target))
                    }
                }
            } else {
                for key in ready {
                    if let target = remaining.removeValue(forKey: key) {
                        ordered.append((oldPath: key, newPath: target))
                    }
                }
            }
        }

        let now = Self.currentTimestamp()
        return try writeTransaction {
            let conn = try requireConnection()
            var remappedPaths: Set<String> = []

            func remapTable(
                name: String,
                insertSQL: String,
                hasUpdatedAt: Bool
            ) throws {
                let deleteSQL = "DELETE FROM \(name) WHERE file_path = ?1"
                try withStatement(insertSQL) { insertStmt in
                    try withStatement(deleteSQL) { deleteStmt in
                        for entry in ordered {
                            let newParent = LibraryPathKey.parentDirectoryPath(forFilePath: entry.newPath)
                            try bind(entry.newPath, to: insertStmt, at: 1)
                            try bind(newParent, to: insertStmt, at: 2)
                            if hasUpdatedAt {
                                try check(sqlite3_bind_int64(insertStmt, 3, now), operation: "remapFilePaths.\(name).time")
                                try bind(entry.oldPath, to: insertStmt, at: 4)
                            } else {
                                try bind(entry.oldPath, to: insertStmt, at: 3)
                            }
                            try done(insertStmt, operation: "remapFilePaths.\(name).insert")
                            let inserted = sqlite3_changes(conn)
                            try reset(insertStmt)
                            if inserted > 0 {
                                try bind(entry.oldPath, to: deleteStmt, at: 1)
                                try done(deleteStmt, operation: "remapFilePaths.\(name).delete")
                                try reset(deleteStmt)
                                remappedPaths.insert(entry.oldPath)
                            }
                        }
                    }
                }
            }

            try remapTable(
                name: "media_edits",
                insertSQL: """
                    INSERT OR IGNORE INTO media_edits (file_path, parent_dir, edit_json, bookmark, capabilities_json, updated_at)
                    SELECT ?1, ?2, edit_json, bookmark, capabilities_json, ?3
                    FROM media_edits
                    WHERE file_path = ?4
                    """,
                hasUpdatedAt: true
            )
            try remapTable(
                name: "media_moments",
                insertSQL: """
                    INSERT OR IGNORE INTO media_moments (file_path, parent_dir, moments_json, bookmark, updated_at)
                    SELECT ?1, ?2, moments_json, bookmark, ?3
                    FROM media_moments
                    WHERE file_path = ?4
                    """,
                hasUpdatedAt: true
            )
            try remapTable(
                name: "media_marks",
                insertSQL: """
                    INSERT OR IGNORE INTO media_marks (file_path, parent_dir, mark, updated_at)
                    SELECT ?1, ?2, mark, ?3
                    FROM media_marks
                    WHERE file_path = ?4
                    """,
                hasUpdatedAt: true
            )
            try remapTable(
                name: "media_enhance_prefs",
                insertSQL: """
                    INSERT OR IGNORE INTO media_enhance_prefs (file_path, parent_dir, enhance_json, updated_at)
                    SELECT ?1, ?2, enhance_json, ?3
                    FROM media_enhance_prefs
                    WHERE file_path = ?4
                    """,
                hasUpdatedAt: true
            )
            try remapTable(
                name: "media_inherited_defaults",
                insertSQL: """
                    INSERT OR IGNORE INTO media_inherited_defaults (file_path, parent_dir, settings_json, updated_at)
                    SELECT ?1, ?2, settings_json, ?3
                    FROM media_inherited_defaults
                    WHERE file_path = ?4
                    """,
                hasUpdatedAt: true
            )
            try remapTable(
                name: "media_post_notes",
                insertSQL: """
                    INSERT OR IGNORE INTO media_post_notes (file_path, parent_dir, caption, alt_text)
                    SELECT ?1, ?2, caption, alt_text
                    FROM media_post_notes
                    WHERE file_path = ?3
                    """,
                hasUpdatedAt: false
            )

            return remappedPaths.count
        }
    }

    func importSlice(
        _ slice: LibraryFolderSlice,
        folderDefaults: [String: LibrarySnapshot.FolderSettings] = [:]
    ) throws {
        var batch = LibraryMutationBatch()

        let normalizedEdits = Self.normalizeKeyed(slice.edits, normalize: LibraryPathKey.normalizedFilePath)
        for path in normalizedEdits.keys.sorted() {
            if let edit = normalizedEdits[path] {
                batch.setEdit(edit, forFilePath: path)
            }
        }

        let normalizedMoments = Self.normalizeKeyed(slice.momentsByFile, normalize: LibraryPathKey.normalizedFilePath)
        for path in normalizedMoments.keys.sorted() {
            if let record = normalizedMoments[path] {
                batch.setMoments(record, forFilePath: path)
            }
        }

        let normalizedMarks = Self.normalizeKeyed(slice.marks, normalize: LibraryPathKey.normalizedFilePath)
        for path in normalizedMarks.keys.sorted() {
            if let mark = normalizedMarks[path], mark != .unmarked {
                batch.setMark(mark, forFilePath: path)
            }
        }

        let normalizedEnhance = Self.normalizeKeyed(slice.enhanceByFile, normalize: LibraryPathKey.normalizedFilePath)
        for path in normalizedEnhance.keys.sorted() {
            if let record = normalizedEnhance[path], !record.isEmpty {
                batch.setEnhance(record, forFilePath: path)
            }
        }

        let normalizedInherited = Self.normalizeKeyed(slice.inheritedDefaults, normalize: LibraryPathKey.normalizedFilePath)
        for path in normalizedInherited.keys.sorted() {
            if let settings = normalizedInherited[path] {
                batch.setInheritedDefaults(settings, forFilePath: path)
            }
        }

        let normalizedPostNotes = Self.normalizeKeyed(slice.postNotes, normalize: LibraryPathKey.normalizedFilePath)
        for path in normalizedPostNotes.keys.sorted() {
            if let notes = normalizedPostNotes[path], !(notes.caption.isEmpty && notes.altText.isEmpty) {
                batch.setPostNotes(notes, forFilePath: path)
            }
        }

        let normalizedDefaults = Self.normalizeKeyed(folderDefaults, normalize: LibraryPathKey.normalizedFolderPath)
        for folder in normalizedDefaults.keys.sorted() {
            if let settings = normalizedDefaults[folder] {
                batch.setFolderDefaults(settings, forFolderPath: folder)
            }
        }

        guard !batch.isEmpty else { return }
        try saveMutations(batch)
    }

    // MARK: - Initialization & v1 -> v2 Migration

    private func verifyReadyV2OnRWHandle(supportedCapabilities: Set<String>) throws {
        let needsPostNotesSchema = try readTransaction { () throws -> Bool in
            let currentVersion = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
            if currentVersion > Self.schemaVersion {
                throw LibraryStoreError.unsupportedVersion(currentVersion)
            }
            guard currentVersion == Self.schemaVersion else {
                throw LibraryStoreError.corruptLibrary("unexpected library schema version")
            }
            let currentAppID = Int32(truncatingIfNeeded: try scalar("PRAGMA application_id"))
            guard currentAppID == Self.applicationID else {
                throw LibraryStoreError.corruptLibrary("unexpected library application identifier")
            }
            try validateCapabilitiesInTransaction(supportedCapabilities: supportedCapabilities)
            let hasTable = try scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'media_post_notes'") > 0
            let hasIndex = try scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name = 'idx_media_post_notes_parent'") > 0
            return !hasTable || !hasIndex
        }
        if needsPostNotesSchema {
            try writeTransaction {
                let currentVersion = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
                if currentVersion > Self.schemaVersion {
                    throw LibraryStoreError.unsupportedVersion(currentVersion)
                }
                guard currentVersion == Self.schemaVersion else {
                    throw LibraryStoreError.corruptLibrary("unexpected library schema version")
                }
                try validateCapabilitiesInTransaction(supportedCapabilities: supportedCapabilities)
                try execute(Self.mediaPostNotesSchemaSQL, operation: "verifyReadyV2.createPostNotes")
            }
        }
    }

    private func initializeEmptyFileIfNeeded(supportedCapabilities: Set<String>) throws {
        let now = Self.currentTimestamp()
        try writeTransaction {
            let currentVersion = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
            if currentVersion == Self.schemaVersion {
                try validateCapabilitiesInTransaction(supportedCapabilities: supportedCapabilities)
                try execute(Self.mediaPostNotesSchemaSQL, operation: "initializeEmpty.ensurePostNotes")
                return
            }
            guard currentVersion == 0 else {
                throw LibraryStoreError.unsupportedVersion(currentVersion)
            }
            let tableCount = try scalar("SELECT COUNT(*) FROM sqlite_master")
            guard tableCount == 0 else {
                throw LibraryStoreError.corruptLibrary("unversioned non-empty database")
            }
            try execute(Self.v2SchemaSQL, operation: "initializeEmpty.schema")
            try upsertMeta(key: "requiredCapabilities", json: "[]", timestamp: now)
            try execute("PRAGMA application_id = \(Self.applicationID); PRAGMA user_version = \(Self.schemaVersion);",
                        operation: "initializeEmpty.pragmas")
        }
    }

    private func migrateV1ToV2(supportedCapabilities: Set<String>) throws {
        let now = Self.currentTimestamp()
        try writeTransaction {
            let currentVersion = Int32(truncatingIfNeeded: try scalar("PRAGMA user_version"))
            if currentVersion == Self.schemaVersion {
                try validateCapabilitiesInTransaction(supportedCapabilities: supportedCapabilities)
                try execute(Self.mediaPostNotesSchemaSQL, operation: "migrateV1.ensurePostNotes")
                return
            }
            guard currentVersion == 1 else {
                throw LibraryStoreError.unsupportedVersion(currentVersion)
            }

            let v1Snapshot: LibrarySnapshot? = try withStatement("SELECT snapshot FROM workspace WHERE id = 1") { stmt in
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return nil }
                try check(status, expecting: SQLITE_ROW, operation: "migrateV1.readWorkspace")
                guard let data = blobOrUTF8Text(stmt, at: 0), !data.isEmpty else {
                    throw LibraryStoreError.corruptLibrary("empty v1 workspace payload")
                }
                do {
                    return try JSONDecoder().decode(LibrarySnapshot.self, from: data)
                } catch {
                    throw LibraryStoreError.corruptLibrary("invalid v1 snapshot JSON")
                }
            }

            try execute(Self.v2SchemaSQL, operation: "migrateV1.createV2Tables")

            if let snapshot = v1Snapshot {
                let expected = try writeNormalizedSnapshotInTransaction(snapshot, timestamp: now)
                try verifyRowCount(table: "media_edits", expected: expected.edits)
                try verifyRowCount(table: "media_moments", expected: expected.moments)
                try verifyRowCount(table: "media_marks", expected: expected.marks)
                try verifyRowCount(table: "media_enhance_prefs", expected: expected.enhance)
                try verifyRowCount(table: "media_inherited_defaults", expected: expected.inheritedDefaults)
                try verifyRowCount(table: "media_post_notes", expected: expected.postNotes)
                try verifyRowCount(table: "folder_defaults", expected: expected.folderDefaults)
                try verifyRowCount(table: "place_names", expected: expected.placeNames)
                try verifyRowCount(table: "library_meta", expected: expected.meta)
            } else {
                try upsertMeta(key: "requiredCapabilities", json: "[]", timestamp: now)
            }

            try execute("DROP TABLE workspace;", operation: "migrateV1.dropWorkspace")
            try execute("PRAGMA application_id = \(Self.applicationID); PRAGMA user_version = \(Self.schemaVersion);",
                        operation: "migrateV1.pragmas")
        }
        LuttyLog.library.info("Migrated Lutty library v1 -> v2 at \(LuttyLog.redactedPath(self.canonicalFile), privacy: .public)")
    }

    private struct ExpectedCounts {
        let edits: Int
        let moments: Int
        let marks: Int
        let enhance: Int
        let inheritedDefaults: Int
        let postNotes: Int
        let folderDefaults: Int
        let placeNames: Int
        let meta: Int
    }

    private func writeNormalizedSnapshotInTransaction(_ snapshot: LibrarySnapshot, timestamp now: Int64) throws -> ExpectedCounts {
        var requiredCapabilities: Set<String> = []

        // 1. Edits (with canonical-key precedence, bookmark extracted to BLOB, legacy edit.moments collected).
        let normalizedEdits = Self.normalizeKeyed(snapshot.edits, normalize: LibraryPathKey.normalizedFilePath)
        var legacyMoments: [String: LibrarySnapshot.MomentRecord] = [:]

        if !normalizedEdits.isEmpty {
            try withStatement("""
                INSERT INTO media_edits (file_path, parent_dir, edit_json, bookmark, capabilities_json, updated_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                """) { stmt in
                for path in normalizedEdits.keys.sorted() {
                    guard let edit = normalizedEdits[path] else { continue }
                    if let bookmark = edit.bookmark, bookmark.count > Self.maximumPayloadBytes {
                        throw LibraryStoreError.payloadTooLarge
                    }
                    let editCaps = LibraryCapability.required(for: edit)
                    requiredCapabilities.formUnion(editCaps)
                    if let moments = edit.moments, !moments.moments.isEmpty {
                        legacyMoments[path] = LibrarySnapshot.MomentRecord(moments: moments, bookmark: edit.bookmark)
                    }
                    var storedEdit = edit.withoutBookmark()
                    storedEdit.moments = nil
                    let json = try encodeJSON(storedEdit)
                    let capsJSON = try encodeJSON(editCaps.sorted())
                    try bind(path, to: stmt, at: 1)
                    try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                    try bind(json, to: stmt, at: 3)
                    try bindOptionalBlob(edit.bookmark, to: stmt, at: 4)
                    try bind(capsJSON, to: stmt, at: 5)
                    try check(sqlite3_bind_int64(stmt, 6, now), operation: "writeSnapshot.edits.time")
                    try done(stmt, operation: "writeSnapshot.edits")
                    try reset(stmt)
                }
            }
        }

        // 2. Moments (momentsByFile takes precedence; non-empty legacy edit.moments fills gaps).
        var normalizedMoments = Self.normalizeKeyed(snapshot.momentsByFile ?? [:], normalize: LibraryPathKey.normalizedFilePath)
        for (path, legacyRecord) in legacyMoments where normalizedMoments[path] == nil {
            normalizedMoments[path] = legacyRecord
        }
        if !normalizedMoments.isEmpty {
            try withStatement("""
                INSERT INTO media_moments (file_path, parent_dir, moments_json, bookmark, updated_at)
                VALUES (?1, ?2, ?3, ?4, ?5)
                """) { stmt in
                for path in normalizedMoments.keys.sorted() {
                    guard let record = normalizedMoments[path] else { continue }
                    if let bookmark = record.bookmark, bookmark.count > Self.maximumPayloadBytes {
                        throw LibraryStoreError.payloadTooLarge
                    }
                    let json = try encodeJSON(record.moments)
                    try bind(path, to: stmt, at: 1)
                    try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                    try bind(json, to: stmt, at: 3)
                    try bindOptionalBlob(record.bookmark, to: stmt, at: 4)
                    try check(sqlite3_bind_int64(stmt, 5, now), operation: "writeSnapshot.moments.time")
                    try done(stmt, operation: "writeSnapshot.moments")
                    try reset(stmt)
                }
            }
        }

        // 3. Marks (skip .unmarked, canonical key precedence).
        let rawMarks = (snapshot.marks ?? [:]).filter { $0.value != .unmarked }
        let normalizedMarks = Self.normalizeKeyed(rawMarks, normalize: LibraryPathKey.normalizedFilePath)
        if !normalizedMarks.isEmpty {
            try withStatement("""
                INSERT INTO media_marks (file_path, parent_dir, mark, updated_at)
                VALUES (?1, ?2, ?3, ?4)
                """) { stmt in
                for path in normalizedMarks.keys.sorted() {
                    guard let mark = normalizedMarks[path], mark != .unmarked else { continue }
                    try bind(path, to: stmt, at: 1)
                    try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                    try bind(mark.rawValue, to: stmt, at: 3)
                    try check(sqlite3_bind_int64(stmt, 4, now), operation: "writeSnapshot.marks.time")
                    try done(stmt, operation: "writeSnapshot.marks")
                    try reset(stmt)
                }
            }
        }

        // 4. Enhance prefs (skip empty records, canonical key precedence).
        let rawEnhance = (snapshot.enhanceByFile ?? [:]).filter { !$0.value.isEmpty }
        let normalizedEnhance = Self.normalizeKeyed(rawEnhance, normalize: LibraryPathKey.normalizedFilePath)
        if !normalizedEnhance.isEmpty {
            try withStatement("""
                INSERT INTO media_enhance_prefs (file_path, parent_dir, enhance_json, updated_at)
                VALUES (?1, ?2, ?3, ?4)
                """) { stmt in
                for path in normalizedEnhance.keys.sorted() {
                    guard let record = normalizedEnhance[path] else { continue }
                    let json = try encodeJSON(record)
                    try bind(path, to: stmt, at: 1)
                    try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                    try bind(json, to: stmt, at: 3)
                    try check(sqlite3_bind_int64(stmt, 4, now), operation: "writeSnapshot.enhance.time")
                    try done(stmt, operation: "writeSnapshot.enhance")
                    try reset(stmt)
                }
            }
        }

        // 5. Inherited defaults (canonical file path precedence).
        let normalizedInherited = Self.normalizeKeyed(snapshot.inheritedDefaults ?? [:], normalize: LibraryPathKey.normalizedFilePath)
        if !normalizedInherited.isEmpty {
            try withStatement("""
                INSERT INTO media_inherited_defaults (file_path, parent_dir, settings_json, updated_at)
                VALUES (?1, ?2, ?3, ?4)
                """) { stmt in
                for path in normalizedInherited.keys.sorted() {
                    guard let settings = normalizedInherited[path] else { continue }
                    let json = try encodeJSON(settings)
                    try bind(path, to: stmt, at: 1)
                    try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                    try bind(json, to: stmt, at: 3)
                    try check(sqlite3_bind_int64(stmt, 4, now), operation: "writeSnapshot.inherited.time")
                    try done(stmt, operation: "writeSnapshot.inherited")
                    try reset(stmt)
                }
            }
        }

        // 5b. Post notes (skip empty entries, canonical file path precedence).
        let rawPostNotes = (snapshot.postNotes ?? [:]).filter { !($0.value.caption.isEmpty && $0.value.altText.isEmpty) }
        let normalizedPostNotes = Self.normalizeKeyed(rawPostNotes, normalize: LibraryPathKey.normalizedFilePath)
        if !normalizedPostNotes.isEmpty {
            try withStatement("""
                INSERT INTO media_post_notes (file_path, parent_dir, caption, alt_text)
                VALUES (?1, ?2, ?3, ?4)
                """) { stmt in
                for path in normalizedPostNotes.keys.sorted() {
                    guard let notes = normalizedPostNotes[path] else { continue }
                    try bind(path, to: stmt, at: 1)
                    try bind(LibraryPathKey.parentDirectoryPath(forFilePath: path), to: stmt, at: 2)
                    try bind(notes.caption, to: stmt, at: 3)
                    try bind(notes.altText, to: stmt, at: 4)
                    try done(stmt, operation: "writeSnapshot.postNotes")
                    try reset(stmt)
                }
            }
        }

        // 6. Folder defaults (canonical folder path precedence).
        let normalizedFolderDefaults = Self.normalizeKeyed(snapshot.defaults, normalize: LibraryPathKey.normalizedFolderPath)
        if !normalizedFolderDefaults.isEmpty {
            try withStatement("""
                INSERT INTO folder_defaults (folder_path, settings_json, updated_at)
                VALUES (?1, ?2, ?3)
                """) { stmt in
                for folder in normalizedFolderDefaults.keys.sorted() {
                    guard let settings = normalizedFolderDefaults[folder] else { continue }
                    let json = try encodeJSON(settings)
                    try bind(folder, to: stmt, at: 1)
                    try bind(json, to: stmt, at: 2)
                    try check(sqlite3_bind_int64(stmt, 3, now), operation: "writeSnapshot.folderDefaults.time")
                    try done(stmt, operation: "writeSnapshot.folderDefaults")
                    try reset(stmt)
                }
            }
        }

        // 7. Place names.
        let places = snapshot.placeNames ?? [:]
        if !places.isEmpty {
            try withStatement("INSERT INTO place_names (coord_key, name, updated_at) VALUES (?1, ?2, ?3)") { stmt in
                for coordKey in places.keys.sorted() {
                    guard let name = places[coordKey] else { continue }
                    try bind(coordKey, to: stmt, at: 1)
                    try bind(name, to: stmt, at: 2)
                    try check(sqlite3_bind_int64(stmt, 3, now), operation: "writeSnapshot.placeNames.time")
                    try done(stmt, operation: "writeSnapshot.placeNames")
                    try reset(stmt)
                }
            }
        }

        // 8. Global library_meta.
        var metaCount = 0
        try upsertMeta(key: "recentFolders", json: try encodeJSON(snapshot.recentFolders), timestamp: now)
        metaCount += 1
        try upsertMeta(key: "styles", json: try encodeJSON(snapshot.styles), timestamp: now)
        metaCount += 1
        if let page = snapshot.page {
            try upsertMeta(key: "page", json: try encodeJSON(page), timestamp: now)
            metaCount += 1
        }
        if let relinks = snapshot.pendingMarkRelinks, !relinks.isEmpty {
            try upsertMeta(key: "pendingMarkRelinks", json: try encodeJSON(relinks), timestamp: now)
            metaCount += 1
        }
        if let customStyles = snapshot.customStyles, !customStyles.isEmpty {
            try upsertMeta(key: "customStyles", json: try encodeJSON(customStyles), timestamp: now)
            metaCount += 1
            requiredCapabilities.insert(LibraryCapability.customStylesV1)
        }
        if let compositeProjects = snapshot.compositeProjects, !compositeProjects.isEmpty {
            try upsertMeta(key: "compositeProjects", json: try encodeJSON(compositeProjects), timestamp: now)
            metaCount += 1
            requiredCapabilities.insert(LibraryCapability.compositeProjectsV1)
        }
        if let profileGridOrder = snapshot.profileGridOrder, !profileGridOrder.isEmpty {
            try upsertMeta(key: "profileGridOrder", json: try encodeJSON(profileGridOrder), timestamp: now)
            metaCount += 1
        }
        for key in snapshot.unknownFields.keys.sorted() {
            guard let value = snapshot.unknownFields[key] else { continue }
            try upsertMeta(key: Self.extraMetaKeyPrefix + key, json: try encodeJSON(value), timestamp: now)
            metaCount += 1
        }
        try upsertMeta(key: "requiredCapabilities", json: try encodeJSON(requiredCapabilities.sorted()), timestamp: now)
        metaCount += 1

        return ExpectedCounts(
            edits: normalizedEdits.count,
            moments: normalizedMoments.count,
            marks: normalizedMarks.count,
            enhance: normalizedEnhance.count,
            inheritedDefaults: normalizedInherited.count,
            postNotes: normalizedPostNotes.count,
            folderDefaults: normalizedFolderDefaults.count,
            placeNames: places.count,
            meta: metaCount
        )
    }

    private func verifyRowCount(table: String, expected: Int) throws {
        let actual = Int(try scalar("SELECT COUNT(*) FROM \(table)"))
        guard actual == expected else {
            throw LibraryStoreError.corruptLibrary("v1 migration row count mismatch in \(table)")
        }
    }

    // MARK: - Internal Read Helpers

    private func readGlobalStateInTransaction() throws -> LibraryGlobalState {
        var state = LibraryGlobalState()

        try withStatement("SELECT key, value_json FROM library_meta") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "readGlobalState.meta")
                guard let key = text(stmt, at: 0), let json = text(stmt, at: 1) else { continue }
                switch key {
                case "recentFolders":
                    state.recentFolders = try decodeJSON([String].self, from: json, context: "library_meta.recentFolders")
                case "styles":
                    state.styles = try decodeJSON([String].self, from: json, context: "library_meta.styles")
                case "page":
                    state.page = try decodeJSON(String.self, from: json, context: "library_meta.page")
                case "pendingMarkRelinks":
                    let decoded = try decodeJSON([LibrarySnapshot.MarkRelink].self, from: json, context: "library_meta.pendingMarkRelinks")
                    state.pendingMarkRelinks = decoded.isEmpty ? nil : decoded
                case "customStyles":
                    let decoded = try decodeJSON([CustomAdjustmentStyle].self, from: json, context: "library_meta.customStyles")
                    state.customStyles = decoded.isEmpty ? nil : decoded
                case "compositeProjects":
                    let decoded = try decodeJSON([CompositeProject].self, from: json, context: "library_meta.compositeProjects")
                    state.compositeProjects = decoded.isEmpty ? nil : decoded
                case "profileGridOrder":
                    let decoded = try decodeJSON([String: [String]].self, from: json, context: "library_meta.profileGridOrder")
                    state.profileGridOrder = decoded.isEmpty ? nil : decoded
                case "requiredCapabilities":
                    let decoded = try decodeJSON([String].self, from: json, context: "library_meta.requiredCapabilities")
                    state.requiredCapabilities = Set(decoded)
                case "extraRequiredCapabilities":
                    break
                default:
                    if key.hasPrefix(Self.extraMetaKeyPrefix) {
                        let extraKey = String(key.dropFirst(Self.extraMetaKeyPrefix.count))
                        state.extraUnknownFields[extraKey] = try decodeJSON(LibraryJSONValue.self, from: json, context: "library_meta.extra")
                    }
                }
            }
        }

        try withStatement("SELECT folder_path, settings_json FROM folder_defaults") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "readGlobalState.folderDefaults")
                guard let folder = text(stmt, at: 0), let json = text(stmt, at: 1) else { continue }
                state.defaults[folder] = try decodeJSON(LibrarySnapshot.FolderSettings.self, from: json, context: "folder_defaults")
            }
        }

        var placeNames: [String: String] = [:]
        try withStatement("SELECT coord_key, name FROM place_names") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "readGlobalState.placeNames")
                guard let key = text(stmt, at: 0), let name = text(stmt, at: 1) else { continue }
                placeNames[key] = name
            }
        }
        state.placeNames = placeNames.isEmpty ? nil : placeNames

        return state
    }

    private func loadAllPerFileTablesInTransaction() throws -> LibraryFolderSlice {
        var slice = LibraryFolderSlice()

        try withStatement("SELECT file_path, edit_json, bookmark FROM media_edits") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadAll.edits")
                guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_edits")
                }
                var edit = try decodeJSON(LibrarySnapshot.Edit.self, from: json, context: "media_edits")
                edit.bookmark = blob(stmt, at: 2)
                slice.edits[path] = edit
            }
        }

        try withStatement("SELECT file_path, moments_json, bookmark FROM media_moments") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadAll.moments")
                guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_moments")
                }
                let moments = try decodeJSON(ClipMoments.self, from: json, context: "media_moments")
                slice.momentsByFile[path] = LibrarySnapshot.MomentRecord(moments: moments, bookmark: blob(stmt, at: 2))
            }
        }

        try withStatement("SELECT file_path, mark FROM media_marks") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadAll.marks")
                guard let path = text(stmt, at: 0), let raw = text(stmt, at: 1) else { continue }
                if let mark = MediaMark(rawValue: raw), mark != .unmarked {
                    slice.marks[path] = mark
                }
            }
        }

        try withStatement("SELECT file_path, enhance_json FROM media_enhance_prefs") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadAll.enhance")
                guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_enhance_prefs")
                }
                let record = try decodeJSON(EnhanceRecord.self, from: json, context: "media_enhance_prefs")
                if !record.isEmpty {
                    slice.enhanceByFile[path] = record
                }
            }
        }

        try withStatement("SELECT file_path, settings_json FROM media_inherited_defaults") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadAll.inherited")
                guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_inherited_defaults")
                }
                slice.inheritedDefaults[path] = try decodeJSON(
                    LibrarySnapshot.FolderSettings.self,
                    from: json,
                    context: "media_inherited_defaults"
                )
            }
        }

        try withStatement("SELECT file_path, caption, alt_text FROM media_post_notes") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadAll.postNotes")
                guard let path = text(stmt, at: 0), let caption = text(stmt, at: 1), let altText = text(stmt, at: 2) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_post_notes")
                }
                if !(caption.isEmpty && altText.isEmpty) {
                    slice.postNotes[path] = PostNotes(caption: caption, altText: altText)
                }
            }
        }

        return slice
    }

    private func loadTrackedFilesInTransaction(
        whereClause: String,
        bindParams: (OpaquePointer) throws -> Void
    ) throws -> [LibraryTrackedFile] {
        var byPath: [String: LibraryTrackedFile] = [:]

        let editsSQL = """
            SELECT t.file_path, t.edit_json, t.bookmark, m.mark, en.enhance_json
            FROM media_edits t
            LEFT JOIN media_marks m ON m.file_path = t.file_path
            LEFT JOIN media_enhance_prefs en ON en.file_path = t.file_path\(whereClause)
            """
        try withStatement(editsSQL) { stmt in
            try bindParams(stmt)
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadTrackedFiles.edits")
                guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_edits")
                }
                var edit = try decodeJSON(LibrarySnapshot.Edit.self, from: json, context: "media_edits")
                edit.bookmark = blob(stmt, at: 2)
                let mark = text(stmt, at: 3).flatMap(MediaMark.init(rawValue:)).flatMap { $0 == .unmarked ? nil : $0 }
                let enhance = try text(stmt, at: 4).map {
                    try decodeJSON(EnhanceRecord.self, from: $0, context: "media_enhance_prefs")
                }.flatMap { $0.isEmpty ? nil : $0 }
                byPath[path] = LibraryTrackedFile(filePath: path, edit: edit, moments: nil, mark: mark, enhance: enhance)
            }
        }

        let momentsSQL = """
            SELECT t.file_path, t.moments_json, t.bookmark, m.mark, en.enhance_json
            FROM media_moments t
            LEFT JOIN media_marks m ON m.file_path = t.file_path
            LEFT JOIN media_enhance_prefs en ON en.file_path = t.file_path\(whereClause)
            """
        try withStatement(momentsSQL) { stmt in
            try bindParams(stmt)
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadTrackedFiles.moments")
                guard let path = text(stmt, at: 0), let json = text(stmt, at: 1) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_moments")
                }
                let moments = try decodeJSON(ClipMoments.self, from: json, context: "media_moments")
                let record = LibrarySnapshot.MomentRecord(moments: moments, bookmark: blob(stmt, at: 2))
                if var existing = byPath[path] {
                    existing.moments = record
                    byPath[path] = existing
                } else {
                    let mark = text(stmt, at: 3).flatMap(MediaMark.init(rawValue:)).flatMap { $0 == .unmarked ? nil : $0 }
                    let enhance = try text(stmt, at: 4).map {
                        try decodeJSON(EnhanceRecord.self, from: $0, context: "media_enhance_prefs")
                    }.flatMap { $0.isEmpty ? nil : $0 }
                    byPath[path] = LibraryTrackedFile(filePath: path, edit: nil, moments: record, mark: mark, enhance: enhance)
                }
            }
        }

        let postNotesSQL = """
            SELECT t.file_path, t.caption, t.alt_text, m.mark, en.enhance_json
            FROM media_post_notes t
            LEFT JOIN media_marks m ON m.file_path = t.file_path
            LEFT JOIN media_enhance_prefs en ON en.file_path = t.file_path\(whereClause)
            """
        try withStatement(postNotesSQL) { stmt in
            try bindParams(stmt)
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "loadTrackedFiles.postNotes")
                guard let path = text(stmt, at: 0), let caption = text(stmt, at: 1), let altText = text(stmt, at: 2) else {
                    throw LibraryStoreError.corruptLibrary("null column in media_post_notes")
                }
                guard !(caption.isEmpty && altText.isEmpty) else { continue }
                let notes = PostNotes(caption: caption, altText: altText)
                if var existing = byPath[path] {
                    existing.postNotes = notes
                    byPath[path] = existing
                } else {
                    let mark = text(stmt, at: 3).flatMap(MediaMark.init(rawValue:)).flatMap { $0 == .unmarked ? nil : $0 }
                    let enhance = try text(stmt, at: 4).map {
                        try decodeJSON(EnhanceRecord.self, from: $0, context: "media_enhance_prefs")
                    }.flatMap { $0.isEmpty ? nil : $0 }
                    byPath[path] = LibraryTrackedFile(
                        filePath: path,
                        edit: nil,
                        moments: nil,
                        mark: mark,
                        enhance: enhance,
                        postNotes: notes
                    )
                }
            }
        }

        return byPath.values.sorted { $0.filePath < $1.filePath }
    }

    private func exists(table: String, filePath: String) throws -> Bool {
        try withStatement("SELECT EXISTS(SELECT 1 FROM \(table) WHERE file_path = ?1)") { stmt in
            try bind(filePath, to: stmt, at: 1)
            try check(sqlite3_step(stmt), expecting: SQLITE_ROW, operation: "exists.\(table)")
            return sqlite3_column_int64(stmt, 0) != 0
        }
    }

    // MARK: - Capability & Meta Helpers

    private func recomputeRequiredCapabilitiesInTransaction(extra: Set<String>, timestamp now: Int64) throws {
        var persistedExtra: Set<String> = []
        if let storedExtraJSON = try readMetaJSON(key: "extraRequiredCapabilities") {
            let decoded = try decodeJSON([String].self, from: storedExtraJSON, context: "library_meta.extraRequiredCapabilities")
            persistedExtra = Set(decoded)
        }
        if !extra.isEmpty {
            let updatedExtra = persistedExtra.union(extra)
            if updatedExtra != persistedExtra || persistedExtra.isEmpty {
                persistedExtra = updatedExtra
                try upsertMeta(
                    key: "extraRequiredCapabilities",
                    json: try encodeJSON(persistedExtra.sorted()),
                    timestamp: now
                )
            }
        }
        var capabilities: Set<String> = persistedExtra

        try withStatement("SELECT DISTINCT capabilities_json FROM media_edits WHERE capabilities_json != '[]'") { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW, operation: "recomputeCapabilities.edits")
                guard let json = text(stmt, at: 0) else { continue }
                let decoded = try decodeJSON([String].self, from: json, context: "media_edits.capabilities_json")
                capabilities.formUnion(decoded)
            }
        }

        capabilities.formUnion(try globalCapabilitiesInTransaction())

        try upsertMeta(key: "requiredCapabilities", json: try encodeJSON(capabilities.sorted()), timestamp: now)
    }

    private func globalCapabilitiesInTransaction() throws -> Set<String> {
        let dataVersion = try scalar("PRAGMA data_version")
        if let known = globalCapabilities, known.dataVersion == dataVersion { return known.names }
        var capabilities: Set<String> = []

        if let customStylesJSON = try readMetaJSON(key: "customStyles") {
            let styles = try decodeJSON([CustomAdjustmentStyle].self, from: customStylesJSON, context: "library_meta.customStyles")
            if !styles.isEmpty {
                capabilities.insert(LibraryCapability.customStylesV1)
            }
        }

        if let compositeJSON = try readMetaJSON(key: "compositeProjects") {
            let projects = try decodeJSON([CompositeProject].self, from: compositeJSON, context: "library_meta.compositeProjects")
            if !projects.isEmpty {
                capabilities.insert(LibraryCapability.compositeProjectsV1)
            }
        }

        globalCapabilities = (dataVersion, capabilities)
        return capabilities
    }

    private func validateCapabilitiesInTransaction(supportedCapabilities: Set<String>) throws {
        guard let json = try readMetaJSON(key: "requiredCapabilities") else { return }
        let required = try decodeJSON([String].self, from: json, context: "library_meta.requiredCapabilities")
        let missing = Array(Set(required.filter { !supportedCapabilities.contains($0) })).sorted()
        if !missing.isEmpty {
            throw LibraryStoreError.unsupportedCapabilities(missing)
        }
    }

    private func readMetaJSON(key: String) throws -> String? {
        try withStatement("SELECT value_json FROM library_meta WHERE key = ?1") { stmt in
            try bind(key, to: stmt, at: 1)
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return nil }
            try check(status, expecting: SQLITE_ROW, operation: "readMeta.\(key)")
            return text(stmt, at: 0)
        }
    }

    private func upsertMeta(key: String, json: String, timestamp now: Int64) throws {
        if key == "customStyles" || key == "compositeProjects" { globalCapabilities = nil }
        try withStatement("""
            INSERT INTO library_meta (key, value_json, updated_at)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(key) DO UPDATE SET
                value_json = excluded.value_json,
                updated_at = excluded.updated_at
            """) { stmt in
            try bind(key, to: stmt, at: 1)
            try bind(json, to: stmt, at: 2)
            try check(sqlite3_bind_int64(stmt, 3, now), operation: "upsertMeta.bindTime")
            try done(stmt, operation: "upsertMeta")
        }
    }

    private func deleteMeta(key: String) throws {
        if key == "customStyles" || key == "compositeProjects" { globalCapabilities = nil }
        try withStatement("DELETE FROM library_meta WHERE key = ?1") { stmt in
            try bind(key, to: stmt, at: 1)
            try done(stmt, operation: "deleteMeta")
        }
    }

    private func setOptionalMeta(key: String, json: String?, timestamp now: Int64) throws {
        if let json {
            try upsertMeta(key: key, json: json, timestamp: now)
        } else {
            try deleteMeta(key: key)
        }
    }

    // MARK: - Folder Filter Helper

    private struct FolderFilter {
        let clause: String
        let exactDir: String?
        let lowerBound: String?
        let upperBound: String?
    }

    private static func folderFilter(
        forNormalizedDir dir: String,
        recursive: Bool,
        alias: String? = nil
    ) -> FolderFilter {
        let col = alias.map { "\($0).parent_dir" } ?? "parent_dir"
        if !recursive {
            return FolderFilter(
                clause: " WHERE \(col) = ?1",
                exactDir: dir,
                lowerBound: nil,
                upperBound: nil
            )
        }
        guard let range = LibraryPathKey.recursivePrefixRange(forFolderPath: dir) else {
            // Recursive query at "/" matches every absolute path.
            return FolderFilter(clause: "", exactDir: nil, lowerBound: nil, upperBound: nil)
        }
        return FolderFilter(
            clause: " WHERE \(col) = ?1 OR (\(col) >= ?2 AND \(col) < ?3)",
            exactDir: dir,
            lowerBound: range.lowerBound,
            upperBound: range.upperBound
        )
    }

    private func bindFolderFilter(_ filter: FolderFilter, to stmt: OpaquePointer) throws {
        if let dir = filter.exactDir {
            try bind(dir, to: stmt, at: 1)
        }
        if let lower = filter.lowerBound, let upper = filter.upperBound {
            try bind(lower, to: stmt, at: 2)
            try bind(upper, to: stmt, at: 3)
        }
    }

    // MARK: - WAL & Transactions

    private func enableWAL(busyTimeoutMilliseconds: Int32) throws {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int64(busyTimeoutMilliseconds)))
        while true {
            do {
                try withStatement("PRAGMA journal_mode = WAL") { row in
                    try check(sqlite3_step(row), expecting: SQLITE_ROW, operation: "enableWAL")
                    guard let mode = text(row, at: 0), mode.lowercased() == "wal" else {
                        throw LibraryStoreError.unavailable("failed to enable WAL journal mode")
                    }
                    try done(row, operation: "enableWAL.done")
                }
                break
            } catch LibraryStoreError.sqlite(let code, _)
                where (code & 0xFF) == SQLITE_BUSY && ContinuousClock.now < deadline {
                sqlite3_sleep(5)
            }
        }
        try execute("PRAGMA synchronous = NORMAL; PRAGMA secure_delete = ON; PRAGMA temp_store = MEMORY;",
                    operation: "configurePragmas")
    }

    private func readTransaction<T>(_ operation: () throws -> T) throws -> T {
        try Task.checkCancellation()
        try execute("BEGIN DEFERRED", operation: "beginRead")
        do {
            try Task.checkCancellation()
            let result = try operation()
            try execute("COMMIT", operation: "commitRead")
            return result
        } catch {
            try? execute("ROLLBACK", operation: "rollbackRead")
            throw error
        }
    }

    private func writeTransaction<T>(_ operation: () throws -> T) throws -> T {
        try Task.checkCancellation()
        try execute("BEGIN IMMEDIATE", operation: "beginWrite")
        do {
            try Task.checkCancellation()
            let result = try operation()
            try execute("COMMIT", operation: "commitWrite")
            return result
        } catch {
            globalCapabilities = nil
            try? execute("ROLLBACK", operation: "rollbackWrite")
            throw error
        }
    }

    // MARK: - SQLite Primitives

    private func requireConnection() throws -> OpaquePointer {
        guard let connection else {
            throw LibraryStoreError.unavailable("database connection closed")
        }
        return connection
    }

    private func check(_ result: Int32, expecting expected: Int32 = SQLITE_OK, operation: String) throws {
        guard result == expected else {
            throw LibraryStoreError.sqlite(code: result, operation: operation)
        }
    }

    private func withStatement<T>(_ sql: String, _ operation: (OpaquePointer) throws -> T) throws -> T {
        let conn = try requireConnection()
        var prepared: OpaquePointer?
        try check(sqlite3_prepare_v2(conn, sql, -1, &prepared, nil), operation: "prepare")
        guard let prepared else { throw LibraryStoreError.unavailable("failed to prepare statement") }
        defer { sqlite3_finalize(prepared) }
        return try operation(prepared)
    }

    private func execute(_ sql: String, operation: String) throws {
        let conn = try requireConnection()
        try check(sqlite3_exec(conn, sql, nil, nil, nil), operation: operation)
    }

    private func scalar(_ sql: String) throws -> Int64 {
        try withStatement(sql) { row in
            try check(sqlite3_step(row), expecting: SQLITE_ROW, operation: "scalar")
            return sqlite3_column_int64(row, 0)
        }
    }

    private func bind(_ value: String, to stmt: OpaquePointer, at index: Int32) throws {
        let utf8 = value.utf8CString
        let byteCount = utf8.count - 1
        guard byteCount <= Self.maximumPayloadBytes, let length = Int32(exactly: byteCount) else {
            throw LibraryStoreError.payloadTooLarge
        }
        try utf8.withUnsafeBufferPointer { buffer in
            try check(sqlite3_bind_text(stmt, index, buffer.baseAddress, length, transient), operation: "bindText")
        }
    }

    private func bindOptionalBlob(_ value: Data?, to stmt: OpaquePointer, at index: Int32) throws {
        guard let value else {
            try check(sqlite3_bind_null(stmt, index), operation: "bindNull")
            return
        }
        guard value.count <= Self.maximumPayloadBytes, let length = Int32(exactly: value.count) else {
            throw LibraryStoreError.payloadTooLarge
        }
        if value.isEmpty {
            try check(sqlite3_bind_zeroblob(stmt, index, 0), operation: "bindEmptyBlob")
        } else {
            try value.withUnsafeBytes { bytes in
                try check(sqlite3_bind_blob(stmt, index, bytes.baseAddress, length, transient), operation: "bindBlob")
            }
        }
    }

    private func done(_ stmt: OpaquePointer, operation: String) throws {
        try check(sqlite3_step(stmt), expecting: SQLITE_DONE, operation: operation)
    }

    private func reset(_ stmt: OpaquePointer) throws {
        try check(sqlite3_reset(stmt), operation: "reset")
    }

    private func blob(_ stmt: OpaquePointer, at index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) == SQLITE_BLOB else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        if count == 0 { return Data() }
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private func blobOrUTF8Text(_ stmt: OpaquePointer, at index: Int32) -> Data? {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_BLOB:
            return blob(stmt, at: index)
        case SQLITE_TEXT:
            return text(stmt, at: index).map { Data($0.utf8) }
        default:
            return nil
        }
    }

    private func text(_ stmt: OpaquePointer, at index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(stmt, index) else {
            return nil
        }
        let byteCount = Int(sqlite3_column_bytes(stmt, index))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: byteCount), as: UTF8.self)
    }

    // MARK: - JSON & Key Normalization Helpers

    private func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder.encode(value)
        guard data.count <= Self.maximumPayloadBytes else {
            throw LibraryStoreError.payloadTooLarge
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from json: String, context: String) throws -> T {
        do {
            return try decoder.decode(type, from: Data(json.utf8))
        } catch {
            throw LibraryStoreError.corruptLibrary("invalid JSON in \(context)")
        }
    }

    private static func normalizeKeyed<V>(_ raw: [String: V], normalize: (String) -> String) -> [String: V] {
        var result: [String: V] = [:]
        result.reserveCapacity(raw.count)
        var canonicalKeys: Set<String> = []
        for key in raw.keys.sorted() {
            guard let value = raw[key] else { continue }
            let canonical = normalize(key)
            if key == canonical {
                result[canonical] = value
                canonicalKeys.insert(canonical)
            } else if !canonicalKeys.contains(canonical) {
                result[canonical] = value
            }
        }
        return result
    }

    private static func currentTimestamp() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000_000).rounded())
    }

    // MARK: - Filesystem Hygiene, Atomic Staging & Non-Mutating Preflight

    private static func prepareParentDirectory(for rawFile: URL) throws -> URL {
        let rawParent = rawFile.deletingLastPathComponent()

        let parentExists: Bool = try rawParent.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw LibraryStoreError.unavailable("invalid parent directory path") }
            var info = stat()
            if lstat(path, &info) == 0 {
                guard (info.st_mode & S_IFMT) == S_IFDIR else {
                    LuttyLog.library.error("Refusing non-directory library parent \(LuttyLog.redactedPath(rawParent), privacy: .public)")
                    throw LibraryStoreError.unavailable("library parent directory is not a directory")
                }
                guard info.st_uid == geteuid() else {
                    throw LibraryStoreError.unavailable("library parent directory owner mismatch")
                }
                return true
            }
            if errno == ENOENT {
                return false
            }
            throw LibraryStoreError.unavailable("cannot inspect library parent directory")
        }

        if !parentExists {
            do {
                try FileManager.default.createDirectory(
                    at: rawParent,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw LibraryStoreError.unavailable("cannot create library directory")
            }
            try rawParent.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw LibraryStoreError.unavailable("invalid parent directory path") }
                var info = stat()
                guard lstat(path, &info) == 0,
                      (info.st_mode & S_IFMT) == S_IFDIR,
                      info.st_uid == geteuid() else {
                    throw LibraryStoreError.unavailable("library parent directory validation failed")
                }
            }
        }

        return try rawParent.withUnsafeFileSystemRepresentation { path in
            // Resolve macOS /var -> /private/var alias so SQLITE_OPEN_NOFOLLOW succeeds cleanly.
            guard let path, let resolved = realpath(path, nil) else {
                throw LibraryStoreError.unavailable("cannot canonicalize library directory")
            }
            defer { free(resolved) }
            return URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: true, relativeTo: nil)
        }
    }

    private static func createFreshDatabase(
        at destination: URL,
        in directory: URL,
        busyTimeoutMilliseconds: Int32
    ) throws {
        let candidate = directory.appending(path: ".library-\(UUID().uuidString)")
        let fd = candidate.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard fd >= 0 else {
            throw LibraryStoreError.unavailable("cannot stage new library file")
        }
        Darwin.close(fd)
        defer { try? FileManager.default.removeItem(at: candidate) }

        do {
            var stagingConn: OpaquePointer?
            let openStatus = candidate.withUnsafeFileSystemRepresentation { path in
                sqlite3_open_v2(
                    path,
                    &stagingConn,
                    SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
                    nil
                )
            }
            guard openStatus == SQLITE_OK, let stagingConn else {
                if let stagingConn { sqlite3_close(stagingConn) }
                throw LibraryStoreError.sqlite(code: openStatus, operation: "stageOpen")
            }
            defer { sqlite3_close(stagingConn) }
            sqlite3_busy_timeout(stagingConn, busyTimeoutMilliseconds)

            let now = currentTimestamp()
            let initSQL = """
                BEGIN IMMEDIATE;
                \(v2SchemaSQL)
                INSERT INTO library_meta (key, value_json, updated_at) VALUES ('requiredCapabilities', '[]', \(now));
                PRAGMA application_id = \(applicationID);
                PRAGMA user_version = \(schemaVersion);
                COMMIT;
                """
            let execStatus = sqlite3_exec(stagingConn, initSQL, nil, nil, nil)
            guard execStatus == SQLITE_OK else {
                _ = sqlite3_exec(stagingConn, "ROLLBACK;", nil, nil, nil)
                throw LibraryStoreError.sqlite(code: execStatus, operation: "stageInit")
            }
        }

        try fullSync(file: candidate)

        try candidate.withUnsafeFileSystemRepresentation { source in
            try destination.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else {
                    throw LibraryStoreError.unavailable("invalid staging path")
                }
                guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else {
                    throw LibraryStoreError.unavailable("cannot publish new library file")
                }
            }
        }
        syncDirectory(directory)
    }

    private static func createV1BackupIfNeeded(for sourceFile: URL, in directory: URL) throws {
        let backupURL = URL(fileURLWithPath: sourceFile.path + ".v1.bak")
        let alreadyExists: Bool = backupURL.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            var info = stat()
            return lstat(path, &info) == 0
        }
        if alreadyExists { return }

        let stagingURL = directory.appending(path: ".library-v1bak-\(UUID().uuidString)")
        let srcFD = sourceFile.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else {
            throw LibraryStoreError.unavailable("cannot open v1 library for backup")
        }
        defer { Darwin.close(srcFD) }

        let dstFD = stagingURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard dstFD >= 0 else {
            throw LibraryStoreError.unavailable("cannot create v1 backup staging file")
        }
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        do {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    while true {
                        let n = read(srcFD, base, raw.count)
                        if n < 0 && errno == EINTR { continue }
                        return n
                    }
                }
                if bytesRead == 0 { break }
                guard bytesRead > 0 else {
                    throw LibraryStoreError.unavailable("failed reading v1 library during backup")
                }
                var writtenTotal = 0
                while writtenTotal < bytesRead {
                    let written = buffer.withUnsafeBytes { raw -> Int in
                        guard let base = raw.baseAddress else { return -1 }
                        while true {
                            let n = write(dstFD, base.advanced(by: writtenTotal), bytesRead - writtenTotal)
                            if n < 0 && errno == EINTR { continue }
                            return n
                        }
                    }
                    guard written > 0 else {
                        throw LibraryStoreError.unavailable("failed writing v1 backup file")
                    }
                    writtenTotal += written
                }
            }
            if fcntl(dstFD, F_FULLFSYNC) != 0 {
                _ = fsync(dstFD)
            }
            Darwin.close(dstFD)
        } catch {
            Darwin.close(dstFD)
            throw error
        }

        try stagingURL.withUnsafeFileSystemRepresentation { source in
            try backupURL.withUnsafeFileSystemRepresentation { target in
                guard let source, let target else {
                    throw LibraryStoreError.unavailable("invalid v1 backup path")
                }
                guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 || errno == EEXIST else {
                    throw LibraryStoreError.unavailable("cannot publish v1 backup file")
                }
            }
        }
        syncDirectory(directory)
    }

    private static func inspectSidecar(atPath path: String) throws -> (exists: Bool, size: off_t) {
        try path.withCString { cPath in
            var info = stat()
            if lstat(cPath, &info) != 0 {
                if errno == ENOENT { return (false, 0) }
                throw LibraryStoreError.unavailable("cannot inspect library sidecar")
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw LibraryStoreError.unavailable("library sidecar must be a regular file")
            }
            guard info.st_uid == geteuid() else {
                throw LibraryStoreError.unavailable("library sidecar owner mismatch")
            }
            return (true, info.st_size)
        }
    }

    private static func copyRegularFileNoFollow(from source: URL, to destination: URL) throws {
        let srcFD = source.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard srcFD >= 0 else {
            throw LibraryStoreError.unavailable("cannot open library file for preflight copy")
        }
        defer { Darwin.close(srcFD) }

        var srcInfo = stat()
        guard fstat(srcFD, &srcInfo) == 0,
              (srcInfo.st_mode & S_IFMT) == S_IFREG,
              srcInfo.st_uid == geteuid() else {
            throw LibraryStoreError.unavailable("library file validation failed during preflight copy")
        }

        // A clone holds the same bytes without copying them, where both paths are on one APFS volume.
        let isCloned = destination.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path, fclonefileat(srcFD, AT_FDCWD, path, 0) == 0 else { return false }
            if chmod(path, 0o600) == 0 { return true }
            unlink(path)
            return false
        }
        if isCloned { return }

        let dstFD = destination.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        }
        guard dstFD >= 0 else {
            throw LibraryStoreError.unavailable("cannot stage library preflight copy")
        }
        defer { Darwin.close(dstFD) }

        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                while true {
                    let n = read(srcFD, base, raw.count)
                    if n < 0 && errno == EINTR { continue }
                    return n
                }
            }
            if bytesRead == 0 { break }
            guard bytesRead > 0 else {
                throw LibraryStoreError.unavailable("failed reading library file during preflight copy")
            }
            var writtenTotal = 0
            while writtenTotal < bytesRead {
                let written = buffer.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    while true {
                        let n = write(dstFD, base.advanced(by: writtenTotal), bytesRead - writtenTotal)
                        if n < 0 && errno == EINTR { continue }
                        return n
                    }
                }
                guard written > 0 else {
                    throw LibraryStoreError.unavailable("failed writing library preflight copy")
                }
                writtenTotal += written
            }
        }
    }

    /// Inspects an existing library file strictly read-only without modifying bytes or creating `-wal`/`-shm` sidecars.
    private static func preflightReadOnly(
        file: URL,
        supportedCapabilities: Set<String>,
        busyTimeoutMilliseconds: Int32
    ) throws -> PreflightOutcome {
        let walPath = file.path + "-wal"
        let shmPath = file.path + "-shm"
        let walInfo = try inspectSidecar(atPath: walPath)
        _ = try inspectSidecar(atPath: shmPath)
        let hasNonEmptyWAL = walInfo.exists && walInfo.size > 0

        var tempPreflightDir: URL?
        defer {
            if let tempPreflightDir {
                try? FileManager.default.removeItem(at: tempPreflightDir)
            }
        }

        var ro: OpaquePointer?
        let openStatus: Int32
        if hasNonEmptyWAL {
            // Isolate WAL inspection in a private 0o700 temp directory so refusing an unsupported or corrupt DB
            // never creates `-shm` or modifies anything in the real library directory.
            let rawTempDir = FileManager.default.temporaryDirectory
                .appending(path: ".lutty-preflight-\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(
                    at: rawTempDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw LibraryStoreError.unavailable("cannot create preflight temporary directory")
            }
            let canonicalTempDir: URL = try rawTempDir.withUnsafeFileSystemRepresentation { path in
                guard let path, let resolved = realpath(path, nil) else {
                    try? FileManager.default.removeItem(at: rawTempDir)
                    throw LibraryStoreError.unavailable("cannot resolve preflight temporary directory")
                }
                defer { free(resolved) }
                return URL(fileURLWithFileSystemRepresentation: resolved, isDirectory: true, relativeTo: nil)
            }
            tempPreflightDir = canonicalTempDir

            let tempDB = canonicalTempDir.appending(path: "library.sqlite")
            let tempWAL = canonicalTempDir.appending(path: "library.sqlite-wal")
            try copyRegularFileNoFollow(from: file, to: tempDB)
            try copyRegularFileNoFollow(from: URL(fileURLWithPath: walPath), to: tempWAL)

            // Open the isolated temp copy READWRITE so SQLite can recover uncheckpointed `-wal` frames even
            // when `-shm` was absent, then immediately enforce `PRAGMA query_only = ON`.
            openStatus = tempDB.withUnsafeFileSystemRepresentation { path in
                sqlite3_open_v2(
                    path,
                    &ro,
                    SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
                    nil
                )
            }
        } else {
            // When no non-empty -wal exists on disk (absent or 0-byte), `immutable=1` prevents SQLite from creating
            // `-wal`/`-shm` sidecars even if the file header specifies WAL journal mode.
            let uri = sqliteImmutableURI(for: file.path)
            openStatus = sqlite3_open_v2(
                uri,
                &ro,
                SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,
                nil
            )
        }
        defer { if let ro { sqlite3_close(ro) } }

        func classifySQLiteError(
            _ code: Int32,
            operation: String,
            corruptReason: String,
            treatSyntaxErrorAsMissingSchema: Bool = false
        ) -> LibraryStoreError {
            let primary = code & 0xFF
            if primary == SQLITE_NOTADB || primary == SQLITE_CORRUPT ||
                (treatSyntaxErrorAsMissingSchema && primary == SQLITE_ERROR) {
                return .corruptLibrary(corruptReason)
            }
            return .sqlite(code: code, operation: operation)
        }

        guard openStatus == SQLITE_OK, let conn = ro else {
            throw classifySQLiteError(openStatus, operation: "preflightOpen", corruptReason: "unreadable SQLite database")
        }
        sqlite3_busy_timeout(conn, busyTimeoutMilliseconds)
        if hasNonEmptyWAL {
            let queryOnlyStatus = sqlite3_exec(conn, "PRAGMA query_only = ON;", nil, nil, nil)
            if queryOnlyStatus != SQLITE_OK {
                throw classifySQLiteError(
                    queryOnlyStatus,
                    operation: "preflightQueryOnly",
                    corruptReason: "unreadable SQLite database"
                )
            }
        }

        func readScalar(_ sql: String) throws -> Int64 {
            var stmt: OpaquePointer?
            let prep = sqlite3_prepare_v2(conn, sql, -1, &stmt, nil)
            defer { sqlite3_finalize(stmt) }
            if prep != SQLITE_OK {
                throw classifySQLiteError(prep, operation: "preflightPrepare", corruptReason: "unreadable SQLite database")
            }
            let step = sqlite3_step(stmt)
            if step != SQLITE_ROW {
                throw classifySQLiteError(step, operation: "preflightStep", corruptReason: "unreadable SQLite database")
            }
            return sqlite3_column_int64(stmt, 0)
        }

        let version = Int32(truncatingIfNeeded: try readScalar("PRAGMA user_version"))
        let appID = Int32(truncatingIfNeeded: try readScalar("PRAGMA application_id"))

        if version > Self.schemaVersion {
            LuttyLog.library.warning("Refusing newer library schema v\(version) at \(LuttyLog.redactedPath(file), privacy: .public)")
            throw LibraryStoreError.unsupportedVersion(version)
        }
        if version < 0 {
            throw LibraryStoreError.corruptLibrary("negative schema version")
        }

        if version == 0 {
            let objectCount = try readScalar("SELECT COUNT(*) FROM sqlite_master")
            guard objectCount == 0 else {
                throw LibraryStoreError.corruptLibrary("unversioned non-empty database")
            }
            return .initializeEmpty
        }

        if version == 2 {
            guard appID == Self.applicationID else {
                throw LibraryStoreError.corruptLibrary("unexpected library application identifier")
            }

            // Verify all required v2 tables exist.
            var tables: Set<String> = []
            do {
                var stmt: OpaquePointer?
                let prep = sqlite3_prepare_v2(conn, "SELECT name FROM sqlite_master WHERE type = 'table'", -1, &stmt, nil)
                defer { sqlite3_finalize(stmt) }
                guard prep == SQLITE_OK, let stmt else {
                    throw classifySQLiteError(prep, operation: "preflightTables.prepare", corruptReason: "cannot inspect schema tables")
                }
                while true {
                    let step = sqlite3_step(stmt)
                    if step == SQLITE_DONE { break }
                    guard step == SQLITE_ROW else {
                        throw classifySQLiteError(step, operation: "preflightTables.step", corruptReason: "cannot enumerate schema tables")
                    }
                    if let cStr = sqlite3_column_text(stmt, 0) {
                        tables.insert(String(cString: cStr))
                    }
                }
            }
            guard Self.requiredV2Tables.isSubset(of: tables) else {
                throw LibraryStoreError.corruptLibrary("missing required v2 tables")
            }

            // Validate requiredCapabilities BEFORE any write or WAL sidecar creation.
            var capStmt: OpaquePointer?
            let capPrep = sqlite3_prepare_v2(conn, "SELECT value_json FROM library_meta WHERE key = 'requiredCapabilities'", -1, &capStmt, nil)
            defer { sqlite3_finalize(capStmt) }
            guard capPrep == SQLITE_OK, let capStmt else {
                throw classifySQLiteError(
                    capPrep,
                    operation: "preflightCapabilities.prepare",
                    corruptReason: "cannot read requiredCapabilities metadata",
                    treatSyntaxErrorAsMissingSchema: true
                )
            }
            let capStep = sqlite3_step(capStmt)
            if capStep == SQLITE_ROW {
                guard sqlite3_column_type(capStmt, 0) == SQLITE_TEXT,
                      let ptr = sqlite3_column_text(capStmt, 0) else {
                    throw LibraryStoreError.corruptLibrary("invalid requiredCapabilities metadata")
                }
                let byteCount = Int(sqlite3_column_bytes(capStmt, 0))
                let data = Data(bytes: ptr, count: byteCount)
                let required: [String]
                do {
                    required = try JSONDecoder().decode([String].self, from: data)
                } catch {
                    throw LibraryStoreError.corruptLibrary("corrupt requiredCapabilities JSON")
                }
                let missing = Array(Set(required.filter { !supportedCapabilities.contains($0) })).sorted()
                if !missing.isEmpty {
                    LuttyLog.library.warning("Refusing library requiring unsupported capabilities \(missing.joined(separator: ","), privacy: .public)")
                    throw LibraryStoreError.unsupportedCapabilities(missing)
                }
            } else if capStep != SQLITE_DONE {
                throw classifySQLiteError(
                    capStep,
                    operation: "preflightCapabilities.step",
                    corruptReason: "failed reading requiredCapabilities metadata"
                )
            }

            return .readyV2
        }

        // version == 1
        guard appID == 0 || appID == Self.applicationID else {
            throw LibraryStoreError.corruptLibrary("unexpected v1 application identifier")
        }

        let hasWorkspace = try readScalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'workspace'") > 0
        guard hasWorkspace else {
            throw LibraryStoreError.corruptLibrary("missing v1 workspace table")
        }

        var rowStmt: OpaquePointer?
        let rowPrep = sqlite3_prepare_v2(conn, "SELECT snapshot FROM workspace WHERE id = 1", -1, &rowStmt, nil)
        defer { sqlite3_finalize(rowStmt) }
        guard rowPrep == SQLITE_OK, let rowStmt else {
            throw classifySQLiteError(
                rowPrep,
                operation: "preflightV1.prepare",
                corruptReason: "cannot read v1 workspace table",
                treatSyntaxErrorAsMissingSchema: true
            )
        }
        let step = sqlite3_step(rowStmt)
        if step == SQLITE_DONE {
            return .migrateV1(hasRow: false)
        }
        guard step == SQLITE_ROW else {
            throw classifySQLiteError(
                step,
                operation: "preflightV1.step",
                corruptReason: "cannot step v1 workspace row"
            )
        }
        let payloadData: Data?
        switch sqlite3_column_type(rowStmt, 0) {
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(rowStmt, 0))
            if count > 0, let bytes = sqlite3_column_blob(rowStmt, 0) {
                payloadData = Data(bytes: bytes, count: count)
            } else {
                payloadData = nil
            }
        case SQLITE_TEXT:
            let count = Int(sqlite3_column_bytes(rowStmt, 0))
            if count > 0, let bytes = sqlite3_column_text(rowStmt, 0) {
                payloadData = Data(bytes: bytes, count: count)
            } else {
                payloadData = nil
            }
        default:
            payloadData = nil
        }
        guard let payloadData else {
            throw LibraryStoreError.corruptLibrary("empty v1 workspace payload")
        }
        do {
            _ = try JSONDecoder().decode(LibrarySnapshot.self, from: payloadData)
        } catch {
            throw LibraryStoreError.corruptLibrary("corrupt v1 snapshot JSON")
        }

        return .migrateV1(hasRow: true)
    }

    private static func sqliteImmutableURI(for path: String) -> String {
        var encoded = ""
        encoded.reserveCapacity(path.count + 24)
        encoded.append("file:")
        for scalar in path.unicodeScalars {
            switch scalar {
            case "%": encoded.append("%25")
            case "?": encoded.append("%3F")
            case "#": encoded.append("%23")
            default: encoded.unicodeScalars.append(scalar)
            }
        }
        encoded.append("?immutable=1")
        return encoded
    }

    private static func fullSync(file: URL) throws {
        let fd = file.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
            throw LibraryStoreError.unavailable("cannot sync staged library file")
        }
        defer { Darwin.close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 {
            _ = fsync(fd)
        }
    }

    private static func syncDirectory(_ directory: URL) {
        let fd = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        _ = fsync(fd)
    }
}
