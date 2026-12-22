import CoreGraphics
import CoreMedia
import CryptoKit
import Darwin
import Foundation
import SQLite3
import Testing
@testable import LuttyCore
@testable import LuttyComposite
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibraryStoreTests {
    // MARK: - Helpers

    private static func makeTempDirectory(prefix: String = "lutty-library-store-") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: prefix + UUID().uuidString, directoryHint: .isDirectory)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func posixMode(of url: URL) throws -> mode_t {
        var info = stat()
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lstat(path, &info)
        }
        guard status == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return info.st_mode & 0o777
    }

    private static func withRawSQLite<T>(
        at url: URL,
        flags: Int32 = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
        _ body: (OpaquePointer) throws -> T
    ) throws -> T {
        var conn: OpaquePointer?
        let status = url.withUnsafeFileSystemRepresentation { path in
            sqlite3_open_v2(path, &conn, flags, nil)
        }
        guard status == SQLITE_OK, let conn else {
            if let conn { sqlite3_close(conn) }
            throw LibraryStoreError.sqlite(code: status, operation: "testOpen")
        }
        defer { sqlite3_close(conn) }
        return try body(conn)
    }

    private static func queryText(_ conn: OpaquePointer, _ sql: String) throws -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibraryStoreError.sqlite(code: sqlite3_errcode(conn), operation: "testPrepare")
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [String] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw LibraryStoreError.sqlite(code: step, operation: "testStep")
            }
            if let cStr = sqlite3_column_text(stmt, 0) {
                rows.append(String(cString: cStr))
            }
        }
        return rows
    }

    private static func queryInt64(_ conn: OpaquePointer, _ sql: String) throws -> Int64 {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibraryStoreError.sqlite(code: sqlite3_errcode(conn), operation: "testPrepare")
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw LibraryStoreError.sqlite(code: sqlite3_errcode(conn), operation: "testStep")
        }
        return sqlite3_column_int64(stmt, 0)
    }

    private static func makeSampleMoments(label: String = "Peak") throws -> ClipMoments {
        var clipMoments = ClipMoments()
        try clipMoments.upsert(try Moment(
            sourceTime: CMTime(seconds: 1.5, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 1.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 2.0, preferredTimescale: 600),
            origin: .user,
            score: 0.95,
            reasons: [.manual],
            state: .kept,
            label: label
        ))
        return clipMoments
    }

    private static func writeV1Database(at url: URL, payload: Data) throws {
        try Self.withRawSQLite(at: url) { conn in
            #expect(sqlite3_exec(conn, """
                CREATE TABLE workspace (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL);
                PRAGMA user_version = 1;
                """, nil, nil, nil) == SQLITE_OK)
            var stmt: OpaquePointer?
            #expect(sqlite3_prepare_v2(conn, "INSERT INTO workspace (id, snapshot) VALUES (1, ?)", -1, &stmt, nil) == SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            payload.withUnsafeBytes { bytes in
                #expect(sqlite3_bind_blob(stmt, 1, bytes.baseAddress, Int32(bytes.count), transient) == SQLITE_OK)
                #expect(sqlite3_step(stmt) == SQLITE_DONE)
            }
        }
    }

    // MARK: - 1. Fresh v2 DB Hygiene & Symlink Rejection

    @Test func freshDatabaseUsesWALApplicationIDPermissionsAndRejectsSymlinks() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "nested/library.sqlite")
        let store = LibraryStore(file: dbURL)

        let global = try await store.loadGlobalState()
        #expect(global == LibraryGlobalState())
        #expect(try Self.posixMode(of: dbURL) == 0o600)

        try Self.withRawSQLite(at: dbURL, flags: SQLITE_OPEN_READONLY) { conn in
            let journalMode = try Self.queryText(conn, "PRAGMA journal_mode").first?.lowercased()
            #expect(journalMode == "wal")
            #expect(try Self.queryInt64(conn, "PRAGMA application_id") == Int64(LibraryDatabase.applicationID))
            #expect(try Self.queryInt64(conn, "PRAGMA user_version") == 2)
        }
        await store.checkpointAndClose()

        // Symlinked database file is rejected.
        let symlinkFile = dir.appending(path: "linked-library.sqlite")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: dbURL)
        let symlinkStore = LibraryStore(file: symlinkFile)
        do {
            _ = try await symlinkStore.loadGlobalState()
            Issue.record("Expected symlinked library file to be rejected.")
        } catch let error as LibraryStoreError {
            guard case .unavailable = error else {
                Issue.record("Expected .unavailable for symlink file, got \(error)")
                return
            }
            #expect(!(error.localizedDescription.contains(dir.path)))
        }

        // Symlinked parent directory is rejected.
        let realParent = dir.appending(path: "real-parent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realParent, withIntermediateDirectories: true)
        let linkedParent = dir.appending(path: "linked-parent", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkedParent, withDestinationURL: realParent)
        let linkedParentStore = LibraryStore(file: linkedParent.appending(path: "library.sqlite"))
        do {
            _ = try await linkedParentStore.loadGlobalState()
            Issue.record("Expected symlinked parent directory to be rejected.")
        } catch let error as LibraryStoreError {
            guard case .unavailable = error else {
                Issue.record("Expected .unavailable for symlink parent, got \(error)")
                return
            }
        }
    }

    // MARK: - 2. Comprehensive v1 -> v2 Migration & Unknown Field Preservation

    @Test func v1MigrationPreservesEveryFieldUnknownKeysCreatesBackupAndMatchesSnapshot() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let bookmarkA = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01])
        let bookmarkB = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x02])
        let legacyClipMoments = try Self.makeSampleMoments(label: "LegacyEditMoment")
        let explicitClipMoments = try Self.makeSampleMoments(label: "SidecarMoment")

        let sectionID = UUID()
        var shotGrades = ShotGrades()
        shotGrades.setShotMatch(ShotMatchLayer(), for: sectionID)

        let smartLayer = StyleLayerDecision(
            name: "Subject Pop",
            styleKey: StockLook.warm.rawValue,
            strength: 0.75,
            mask: .smart,
            smartMask: SmartMaskConfig(kind: .subject)
        )

        var geometry = PictureGeometry()
        geometry.straighten = 1.5
        var picture = PictureAdjustments()
        picture.exposure = 0.35
        var audio = AudioEdits()
        audio.muted = true

        var editA = LibrarySnapshot.Edit(
            bookmark: bookmarkA,
            input: InputProfile.slog3Cine.rawValue,
            look: StockLook.warm.rawValue,
            technical: "/Styles/Tech.cube",
            strength: 0.85,
            crop: FrameCrop.square.rawValue,
            rectangle: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            customCropRatio: 1.25,
            cropVariants: ["square": CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)],
            geometry: geometry,
            auto: AutoMode.auto.rawValue,
            autoBias: try AutoBias(offsets: [.exposure: 0.2]),
            shotMatch: ShotMatchLayer(),
            picture: picture,
            retouch: [try RetouchSpot(center: CGPoint(x: 0.4, y: 0.5), radius: 0.03, sourceOffset: CGPoint(x: 0.05, y: 0.0))],
            styleLayers: [smartLayer],
            textOverlays: [TextOverlay(kind: .title)],
            timeline: TimelineEdits(),
            shotGrades: shotGrades,
            moments: legacyClipMoments,
            audio: audio,
            rendering: LogRendering.punchy.rawValue,
            stabilisation: StabilisationSettings(enabled: true),
            unknownFields: [
                "futureBool": .bool(true),
                "futureInt": .int(42),
                "futureDouble": .double(3.25),
                "futureNested": .object([
                    "flag": .bool(false),
                    "items": .array([.int(1), .string("two"), .null]),
                ]),
            ]
        )
        _ = editA.timeline?.split(at: 1.0, sourceDuration: 4.0)

        let staleAliasEdit = LibrarySnapshot.Edit(
            input: InputProfile.display.rawValue,
            look: StockLook.cool.rawValue
        )

        var enhanceA = EnhanceRecord()
        enhanceA.setDeclined([.audio], to: true)

        var styleAdjustments = PictureAdjustments()
        styleAdjustments.contrast = 0.2
        let customStyle = CustomAdjustmentStyle(
            name: "Crisp Studio",
            adjustments: styleAdjustments
        )
        let composite = CompositeProject(name: "Podcast Setup")

        let folderSettings = LibrarySnapshot.FolderSettings(
            input: InputProfile.slog3Cine.rawValue,
            auto: AutoMode.auto.rawValue,
            enhance: true,
            analyzeOnOpen: true,
            unknownFields: ["futureFolderOption": .string("enabled")]
        )
        let inheritedSettings = LibrarySnapshot.FolderSettings(
            input: InputProfile.display.rawValue,
            auto: AutoMode.off.rawValue,
            unknownFields: ["futureInheritedFlag": .bool(true)]
        )

        let relink = LibrarySnapshot.MarkRelink(
            source: "/Old/clip.mp4",
            destination: "/New/clip.mp4",
            mark: .pick
        )

        let v1Snapshot = LibrarySnapshot(
            edits: [
                "/Shoot/A.mp4": editA,
                "/Shoot/sub/../A.mp4": staleAliasEdit, // Unstandardized duplicate; canonical "/Shoot/A.mp4" must win!
            ],
            momentsByFile: [
                "/Shoot/B.mp4": LibrarySnapshot.MomentRecord(moments: explicitClipMoments, bookmark: bookmarkB),
            ],
            recentFolders: ["/Shoot", "/Other"],
            defaults: [
                "/Shoot": folderSettings,
                "/Shoot/": LibrarySnapshot.FolderSettings(input: InputProfile.display.rawValue), // Canonical "/Shoot" must win!
            ],
            styles: ["/Styles/Warm.cube"],
            page: "picture",
            inheritedDefaults: [
                "/Shoot/A.mp4": inheritedSettings,
            ],
            pendingMarkRelinks: [relink],
            enhanceByFile: [
                "/Shoot/A.mp4": enhanceA,
                "/Shoot/Empty.mp4": EnhanceRecord(),
            ],
            placeNames: ["37.775,-122.419": "San Francisco"],
            marks: [
                "/Shoot/A.mp4": .pick,
                "/Shoot/B.mp4": .reject,
                "/Shoot/C.mp4": .unmarked,
            ],
            customStyles: [customStyle],
            compositeProjects: [composite],
            unknownFields: [
                "futureRootFlag": .bool(true),
                "futureRootPayload": .object(["schema": .int(99)]),
            ]
        )

        let v1Bytes = try JSONEncoder().encode(v1Snapshot)
        try Self.writeV1Database(at: dbURL, payload: v1Bytes)
        let originalV1SHA = try Self.sha256Hex(of: dbURL)

        let store = LibraryStore(file: dbURL)
        let migrated = try await store.loadSnapshot()
        let global = try await store.loadGlobalState()

        // Verify .v1.bak exists, is 0o600, and matches original v1 file byte-for-byte.
        let backupURL = URL(fileURLWithPath: dbURL.path + ".v1.bak")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(try Self.posixMode(of: backupURL) == 0o600)
        #expect(try Self.sha256Hex(of: backupURL) == originalV1SHA)

        // Verify v2 schema & workspace table dropped, and bookmark is NOT duplicated inside edit_json.
        try Self.withRawSQLite(at: dbURL, flags: SQLITE_OPEN_READONLY) { conn in
            #expect(try Self.queryInt64(conn, "PRAGMA user_version") == 2)
            #expect(try Self.queryInt64(conn, "PRAGMA application_id") == Int64(LibraryDatabase.applicationID))
            let workspaceCount = try Self.queryInt64(
                conn,
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'workspace'"
            )
            #expect(workspaceCount == 0)
            let rawEditJSON = try Self.queryText(conn, "SELECT edit_json FROM media_edits WHERE file_path = '/Shoot/A.mp4'").first
            #expect(rawEditJSON != nil)
            #expect(rawEditJSON?.contains("\"bookmark\"") == false)
            #expect(rawEditJSON?.contains("\"moments\"") == false)
        }

        // Verify full snapshot parity (including canonical key precedence, bookmarks, legacy moments, unknownFields).
        // Legacy `edit.moments` is migrated solely to `media_moments` and cleared from `media_edits.edit_json`.
        var expectedEditA = editA
        expectedEditA.moments = nil
        #expect(migrated.edits.count == 1)
        #expect(migrated.edits["/Shoot/A.mp4"]?.moments == nil)
        #expect(migrated.edits["/Shoot/A.mp4"] == expectedEditA)
        #expect(migrated.edits["/Shoot/A.mp4"]?.bookmark == bookmarkA)
        #expect(migrated.edits["/Shoot/A.mp4"]?.unknownFields == editA.unknownFields)

        #expect(migrated.momentsByFile?["/Shoot/B.mp4"] == LibrarySnapshot.MomentRecord(moments: explicitClipMoments, bookmark: bookmarkB))
        #expect(migrated.momentsByFile?["/Shoot/A.mp4"] == LibrarySnapshot.MomentRecord(moments: legacyClipMoments, bookmark: bookmarkA))

        #expect(migrated.recentFolders == ["/Shoot", "/Other"])
        #expect(migrated.defaults == ["/Shoot": folderSettings])
        #expect(migrated.styles == ["/Styles/Warm.cube"])
        #expect(migrated.page == "picture")
        #expect(migrated.inheritedDefaults == ["/Shoot/A.mp4": inheritedSettings])
        #expect(migrated.pendingMarkRelinks == [relink])
        #expect(migrated.enhanceByFile == ["/Shoot/A.mp4": enhanceA])
        #expect(migrated.placeNames == ["37.775,-122.419": "San Francisco"])
        #expect(migrated.marks == ["/Shoot/A.mp4": .pick, "/Shoot/B.mp4": .reject])
        #expect(migrated.customStyles == [customStyle])
        #expect(migrated.compositeProjects == [composite])
        #expect(migrated.unknownFields == v1Snapshot.unknownFields)

        #expect(global.requiredCapabilities == [
            LibraryCapability.smartMasksV1,
            LibraryCapability.shotMatchV1,
            LibraryCapability.stabilisationV1,
            LibraryCapability.customStylesV1,
            LibraryCapability.compositeProjectsV1,
        ])
        #expect(global.extraUnknownFields == v1Snapshot.unknownFields)

        // Unknown fields and non-default stabilisation mark a sample edit as modified so unmodified-prune never drops data.
        let samplePath = "/Samples/Extra/Lavender-Rec709.mp4"
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(hasUnknownFields: false)) == true)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(hasUnknownFields: true)) == false)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(stabilisation: StabilisationSettings(enabled: true))) == false)

        await store.checkpointAndClose()
    }

    // MARK: - 3. Non-Mutating Preflight Refusals

    @Test func preflightRefusesCorruptFutureVersionAndUnsupportedCapabilitiesWithoutMutatingDisk() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        func assertNoSidecars(for url: URL) {
            #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"))
            #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"))
            #expect(!FileManager.default.fileExists(atPath: url.path + ".v1.bak"))
        }

        // Case A: Corrupt v1 JSON inside workspace table.
        let corruptV1URL = dir.appending(path: "corrupt-v1.sqlite")
        try Self.writeV1Database(at: corruptV1URL, payload: Data("{not valid json".utf8))
        let corruptV1SHA = try Self.sha256Hex(of: corruptV1URL)
        do {
            _ = try await LibraryStore(file: corruptV1URL).loadGlobalState()
            Issue.record("Expected corrupt v1 library to throw.")
        } catch let error as LibraryStoreError {
            guard case .corruptLibrary = error else {
                Issue.record("Expected .corruptLibrary, got \(error)")
                return
            }
        }
        #expect(try Self.sha256Hex(of: corruptV1URL) == corruptV1SHA)
        assertNoSidecars(for: corruptV1URL)

        // Case B: Non-SQLite garbage file.
        let garbageURL = dir.appending(path: "garbage.sqlite")
        try Data("definitely not a sqlite database".utf8).write(to: garbageURL)
        let garbageSHA = try Self.sha256Hex(of: garbageURL)
        do {
            _ = try await LibraryStore(file: garbageURL).loadGlobalState()
            Issue.record("Expected non-SQLite file to throw.")
        } catch let error as LibraryStoreError {
            guard case .corruptLibrary = error else {
                Issue.record("Expected .corruptLibrary, got \(error)")
                return
            }
        }
        #expect(try Self.sha256Hex(of: garbageURL) == garbageSHA)
        assertNoSidecars(for: garbageURL)

        // Case C1: Future user_version = 3 (rollback-mode fixture).
        let futureRollbackURL = dir.appending(path: "future-v3-rollback.sqlite")
        try Self.withRawSQLite(at: futureRollbackURL) { conn in
            #expect(sqlite3_exec(conn, "CREATE TABLE t (id INTEGER PRIMARY KEY); PRAGMA user_version = 3;", nil, nil, nil) == SQLITE_OK)
        }
        assertNoSidecars(for: futureRollbackURL)
        let futureRollbackSHA = try Self.sha256Hex(of: futureRollbackURL)
        do {
            _ = try await LibraryStore(file: futureRollbackURL).loadGlobalState()
            Issue.record("Expected rollback user_version = 3 to throw .unsupportedVersion(3).")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedVersion(3))
        }
        #expect(try Self.sha256Hex(of: futureRollbackURL) == futureRollbackSHA)
        assertNoSidecars(for: futureRollbackURL)

        // Case C2: Future user_version = 3 (WAL-header DB with no sidecars on disk).
        let futureVersionURL = dir.appending(path: "future-v3-wal.sqlite")
        let setupStore = LibraryStore(file: futureVersionURL)
        _ = try await setupStore.loadGlobalState()
        await setupStore.checkpointAndClose()
        try Self.withRawSQLite(at: futureVersionURL) { conn in
            #expect(sqlite3_exec(conn, "PRAGMA user_version = 3;", nil, nil, nil) == SQLITE_OK)
            _ = sqlite3_wal_checkpoint_v2(conn, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        }
        // Apple's libsqlite3 persists empty -wal/-shm on close; remove them to verify preflight creates none.
        try? FileManager.default.removeItem(atPath: futureVersionURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: futureVersionURL.path + "-shm")
        assertNoSidecars(for: futureVersionURL)
        let futureVersionSHA = try Self.sha256Hex(of: futureVersionURL)

        do {
            _ = try await LibraryStore(file: futureVersionURL).loadGlobalState()
            Issue.record("Expected WAL user_version = 3 to throw .unsupportedVersion(3).")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedVersion(3))
        }
        #expect(try Self.sha256Hex(of: futureVersionURL) == futureVersionSHA)
        assertNoSidecars(for: futureVersionURL)

        // Case D: Unsupported capability in v2 WAL-header DB with no sidecars on disk.
        let futureCapURL = dir.appending(path: "future-cap.sqlite")
        let capSetupStore = LibraryStore(file: futureCapURL)
        var capBatch = LibraryMutationBatch()
        capBatch.extraRequiredCapabilities = ["futureMask.v9"]
        try await capSetupStore.saveMutations(capBatch)
        await capSetupStore.checkpointAndClose()
        try? FileManager.default.removeItem(atPath: futureCapURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: futureCapURL.path + "-shm")
        assertNoSidecars(for: futureCapURL)
        let futureCapSHA = try Self.sha256Hex(of: futureCapURL)

        do {
            _ = try await LibraryStore(file: futureCapURL).loadGlobalState()
            Issue.record("Expected unsupported capability to throw.")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedCapabilities(["futureMask.v9"]))
        }
        #expect(try Self.sha256Hex(of: futureCapURL) == futureCapSHA)
        assertNoSidecars(for: futureCapURL)
    }

    // MARK: - 4. Folder Queries, Sibling Isolation, Special Chars, Candidates & EXPLAIN QUERY PLAN

    @Test func folderScopedQueriesSpecialCharsCandidatesAndIndexPlans() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let store = LibraryStore(file: dbURL)

        var batch = LibraryMutationBatch()
        batch.setEdit(LibrarySnapshot.Edit(look: "direct"), forFilePath: "/Shoot/a.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "nested"), forFilePath: "/Shoot/Sub/b.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "deep"), forFilePath: "/Shoot/Sub/Deep/c.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "sibling-underscore"), forFilePath: "/Shoot_2/d.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "sibling-dash"), forFilePath: "/Shoot-2/e.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "sibling-zero"), forFilePath: "/Shoot0/f.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "special-dir"), forFilePath: #"/Photos/100%_test\dir/s1.jpg"#)
        batch.setEdit(LibrarySnapshot.Edit(look: "special-sub"), forFilePath: #"/Photos/100%_test\dir/sub/s2.jpg"#)
        batch.setEdit(LibrarySnapshot.Edit(look: "special-sibling"), forFilePath: #"/Photos/100%_test\dir_2/s3.jpg"#)
        batch.setEdit(LibrarySnapshot.Edit(look: "sample-extra"), forFilePath: "/Applications/Lutty.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4")
        batch.setEdit(LibrarySnapshot.Edit(look: "sample-bundle-top"), forFilePath: "/Applications/Lutty.app/Contents/Resources/Samples/TopLevel.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "user-samples-folder"), forFilePath: "/Users/alice/Photos/Samples/IMG_001.jpg")
        batch.setEdit(LibrarySnapshot.Edit(look: "not-sample"), forFilePath: "/Users/dev/SamplesArchive/Other.jpg")

        let moments = try Self.makeSampleMoments()
        batch.setMoments(LibrarySnapshot.MomentRecord(moments: moments), forFilePath: "/Shoot/Sub/b.jpg")
        batch.setMoments(LibrarySnapshot.MomentRecord(moments: moments), forFilePath: "/Users/dev/Samples/Media/OnlyMoments.mp4")
        batch.setMark(.pick, forFilePath: "/Shoot/a.jpg")
        batch.setMark(.reject, forFilePath: "/Users/dev/Samples/Media/OnlyMoments.mp4")
        var enhance = EnhanceRecord()
        enhance.setDeclined([.level], to: true)
        batch.setEnhance(enhance, forFilePath: "/Shoot/a.jpg")
        batch.setInheritedDefaults(LibrarySnapshot.FolderSettings(input: InputProfile.slog3Cine.rawValue), forFilePath: "/Shoot/inherited-only.jpg")
        batch.setInheritedDefaults(LibrarySnapshot.FolderSettings(), forFilePath: "/Shoot/empty-inherited.jpg")
        batch.setFolderDefaults(LibrarySnapshot.FolderSettings(auto: AutoMode.auto.rawValue), forFolderPath: "/Shoot/")
        batch.recentFolders = ["/Shoot"]
        try await store.saveMutations(batch)

        // Global state contains folder defaults & meta only.
        let global = try await store.loadGlobalState()
        #expect(global.recentFolders == ["/Shoot"])
        #expect(global.defaults["/Shoot"]?.auto == AutoMode.auto.rawValue)

        // Non-recursive /Shoot excludes /Shoot/Sub and all siblings.
        let directSlice = try await store.loadFolder("/Shoot", recursive: false)
        #expect(Set(directSlice.edits.keys) == ["/Shoot/a.jpg"])
        #expect(directSlice.marks == ["/Shoot/a.jpg": .pick])
        #expect(directSlice.enhanceByFile == ["/Shoot/a.jpg": enhance])
        #expect(directSlice.momentsByFile.isEmpty)

        // Recursive /Shoot includes /Shoot, /Shoot/Sub, /Shoot/Sub/Deep and excludes /Shoot_2, /Shoot-2, /Shoot0.
        let recursiveSlice = try await store.loadFolder("/Shoot/", recursive: true)
        #expect(Set(recursiveSlice.edits.keys) == ["/Shoot/a.jpg", "/Shoot/Sub/b.jpg", "/Shoot/Sub/Deep/c.jpg"])
        #expect(Set(recursiveSlice.momentsByFile.keys) == ["/Shoot/Sub/b.jpg"])

        // Special SQL LIKE chars %, _, \ stay isolated to their exact folder tree.
        let specialRecursive = try await store.loadFolder(#"/Photos/100%_test\dir"#, recursive: true)
        #expect(Set(specialRecursive.edits.keys) == [#"/Photos/100%_test\dir/s1.jpg"#, #"/Photos/100%_test\dir/sub/s2.jpg"#])

        // loadFiles across folders.
        let pickedFiles = try await store.loadFiles(["/Shoot/a.jpg", "/Shoot_2/d.jpg", "/Missing/none.jpg"])
        #expect(Set(pickedFiles.edits.keys) == ["/Shoot/a.jpg", "/Shoot_2/d.jpg"])
        #expect(pickedFiles.marks == ["/Shoot/a.jpg": .pick])

        // hasRecords checks PK presence accurately.
        let presenceA = try await store.hasRecords(for: "/Shoot/a.jpg")
        #expect(presenceA.hasEdit == true)
        #expect(presenceA.hasMoments == false)
        #expect(presenceA.hasMark == true)
        #expect(presenceA.hasEnhance == true)
        #expect(presenceA.hasAnyDecision == true)

        let presenceInherited = try await store.hasRecords(for: "/Shoot/inherited-only.jpg")
        #expect(presenceInherited.hasEdit == false)
        #expect(presenceInherited.hasAnyDecision == true)

        let presenceEmptyInherited = try await store.hasRecords(for: "/Shoot/empty-inherited.jpg")
        #expect(presenceEmptyInherited.inheritedDefaults == LibrarySnapshot.FolderSettings())
        #expect(presenceEmptyInherited.hasAnyDecision == false)

        let presenceAbsent = try await store.hasRecords(for: "/Shoot/never-seen.jpg")
        #expect(presenceAbsent.hasAnyDecision == false)

        // loadSampleCandidates returns ONLY Lutty sample paths (excluding user folders like /Users/alice/Photos/Samples/IMG_001.jpg).
        let samples = try await store.loadSampleCandidates()
        #expect(samples.map(\.filePath) == [
            "/Applications/Lutty.app/Contents/Resources/Samples/Extra/Lavender-Rec709.mp4",
            "/Applications/Lutty.app/Contents/Resources/Samples/TopLevel.jpg",
            "/Users/dev/Samples/Media/OnlyMoments.mp4",
        ])
        #expect(samples[2].edit == nil)
        #expect(samples[2].moments != nil)
        #expect(samples[2].mark == .reject)

        // loadMissingCandidates (folder-scoped) & loadAllMissingCandidates.
        let folderMissing = try await store.loadMissingCandidates(in: "/Shoot", recursive: true)
        #expect(folderMissing.map(\.filePath) == ["/Shoot/Sub/Deep/c.jpg", "/Shoot/Sub/b.jpg", "/Shoot/a.jpg"])
        #expect(folderMissing.first(where: { $0.filePath == "/Shoot/a.jpg" })?.mark == .pick)
        #expect(folderMissing.first(where: { $0.filePath == "/Shoot/Sub/b.jpg" })?.moments != nil)

        let allMissing = try await store.loadAllMissingCandidates()
        #expect(allMissing.count == 14)

        // Direct SQLite EXPLAIN QUERY PLAN check asserting index usage on idx_media_edits_parent.
        try Self.withRawSQLite(at: dbURL, flags: SQLITE_OPEN_READONLY) { conn in
            func explain(_ sql: String) throws -> [String] {
                var stmt: OpaquePointer?
                #expect(sqlite3_prepare_v2(conn, "EXPLAIN QUERY PLAN " + sql, -1, &stmt, nil) == SQLITE_OK)
                defer { sqlite3_finalize(stmt) }
                var details: [String] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let cStr = sqlite3_column_text(stmt, 3) {
                        details.append(String(cString: cStr))
                    }
                }
                return details
            }

            let directPlan = try explain("SELECT file_path, edit_json, bookmark FROM media_edits WHERE parent_dir = '/Shoot'")
            #expect(directPlan.contains { $0.contains("USING INDEX idx_media_edits_parent") })

            let recursivePlan = try explain("""
                SELECT file_path, edit_json, bookmark FROM media_edits
                WHERE parent_dir = '/Shoot' OR (parent_dir >= '/Shoot/' AND parent_dir < '/Shoot0')
                """)
            #expect(recursivePlan.contains { $0.contains("USING INDEX idx_media_edits_parent") })
        }

        await store.checkpointAndClose()
    }

    // MARK: - 5. Dirty-Row Updates, Bookmark-Only Updates, Capabilities & Batch Merge

    @Test func dirtyRowUpdatesLeaveUntouchedRowsIntactAndTrackCapabilities() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let store = LibraryStore(file: dbURL)

        let pathA = "/Folder/A.jpg"
        let pathB = "/Folder/B.jpg"
        let moments = try Self.makeSampleMoments()

        var initial = LibraryMutationBatch()
        initial.setEdit(LibrarySnapshot.Edit(bookmark: Data([1, 2]), look: StockLook.warm.rawValue), forFilePath: pathA)
        initial.setEdit(LibrarySnapshot.Edit(bookmark: Data([3, 4]), look: StockLook.cool.rawValue), forFilePath: pathB)
        initial.setMoments(LibrarySnapshot.MomentRecord(moments: moments, bookmark: Data([5, 6])), forFilePath: pathA)
        initial.setMark(.pick, forFilePath: pathA)
        var enhance = EnhanceRecord()
        enhance.setDeclined([.audio], to: true)
        initial.setEnhance(enhance, forFilePath: pathA)
        try await store.saveMutations(initial)

        func updatedAt(table: String, path: String) throws -> Int64 {
            try Self.withRawSQLite(at: dbURL, flags: SQLITE_OPEN_READONLY) { conn in
                try Self.queryInt64(conn, "SELECT updated_at FROM \(table) WHERE file_path = '\(path)'")
            }
        }

        let initialTimeA = try updatedAt(table: "media_edits", path: pathA)
        let initialTimeB = try updatedAt(table: "media_edits", path: pathB)

        try await Task.sleep(for: .milliseconds(5))

        // Mutate ONLY A (adding smart mask + shotMatch) and verify B's updated_at is strictly untouched.
        var mutateA = LibraryMutationBatch()
        mutateA.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([1, 2]),
                look: StockLook.warm.rawValue,
                shotMatch: ShotMatchLayer(),
                styleLayers: [StyleLayerDecision(name: "Mask", mask: .smart, smartMask: SmartMaskConfig(kind: .subject))]
            ),
            forFilePath: pathA
        )
        mutateA.setMark(.unmarked, forFilePath: pathA)
        mutateA.setEnhance(EnhanceRecord(), forFilePath: pathA)
        try await store.saveMutations(mutateA)

        #expect(try updatedAt(table: "media_edits", path: pathA) > initialTimeA)
        #expect(try updatedAt(table: "media_edits", path: pathB) == initialTimeB)
        #expect(try await store.hasRecords(for: pathA).hasMark == false)
        #expect(try await store.hasRecords(for: pathA).hasEnhance == false)

        let capsAfterAdd = try await store.loadGlobalState().requiredCapabilities
        #expect(capsAfterAdd == [LibraryCapability.smartMasksV1, LibraryCapability.shotMatchV1])

        // Bookmark-only updates update bookmark BLOB cleanly without changing edit/moments content.
        var bookmarkUpdate = LibraryMutationBatch()
        bookmarkUpdate.setEditBookmark(Data([9, 8, 7]), forFilePath: pathA)
        bookmarkUpdate.setMomentsBookmark(Data([6, 5, 4]), forFilePath: pathA)
        try await store.saveMutations(bookmarkUpdate)

        let afterBookmark = try await store.loadFiles([pathA])
        #expect(afterBookmark.edits[pathA]?.bookmark == Data([9, 8, 7]))
        #expect(afterBookmark.edits[pathA]?.look == StockLook.warm.rawValue)
        #expect(afterBookmark.momentsByFile[pathA]?.bookmark == Data([6, 5, 4]))

        // Removing smart mask & shotMatch removes those capabilities from library_meta.
        var stripCaps = LibraryMutationBatch()
        stripCaps.setEdit(LibrarySnapshot.Edit(look: StockLook.warm.rawValue), forFilePath: pathA)
        try await store.saveMutations(stripCaps)
        #expect(try await store.loadGlobalState().requiredCapabilities.isEmpty)

        await store.checkpointAndClose()
    }

    @Test func mutationBatchMergeAndSliceApplyingPreserveOrderingInvariants() throws {
        let path = "/Folder/Item.jpg"
        let edit1 = LibrarySnapshot.Edit(bookmark: Data([1]), look: "first")
        let edit2 = LibrarySnapshot.Edit(bookmark: Data([2]), look: "second")

        // Delete then upsert.
        var b1 = LibraryMutationBatch()
        b1.removeEdit(forFilePath: path)
        var b2 = LibraryMutationBatch()
        b2.setEdit(edit1, forFilePath: path)
        b1.merge(b2)
        #expect(b1.deleteEdits.isEmpty)
        #expect(b1.upsertEdits[path] == edit1)

        // Upsert then bookmark-only update merges bookmark into pending upsert.
        var b3 = LibraryMutationBatch()
        b3.setEditBookmark(Data([9]), forFilePath: path)
        b1.merge(b3)
        #expect(b1.updateEditBookmarks.isEmpty)
        #expect(b1.upsertEdits[path]?.bookmark == Data([9]))
        #expect(b1.upsertEdits[path]?.look == "first")

        // Upsert then delete removes upsert & bookmark update and records delete.
        var b4 = LibraryMutationBatch()
        b4.removeEdit(forFilePath: path)
        b1.merge(b4)
        #expect(b1.upsertEdits.isEmpty)
        #expect(b1.updateEditBookmarks.isEmpty)
        #expect(b1.deleteEdits == [path])

        // Bookmark-only update followed by upsert clears stale bookmark-only update.
        var c1 = LibraryMutationBatch()
        c1.setEditBookmark(Data([7]), forFilePath: path)
        var c2 = LibraryMutationBatch()
        c2.setEdit(edit2, forFilePath: path)
        c1.merge(c2)
        #expect(c1.updateEditBookmarks.isEmpty)
        #expect(c1.upsertEdits[path] == edit2)

        // LibraryFolderSlice.applying(_:matching:)
        let baseSlice = LibraryFolderSlice(edits: [path: edit1, "/Other/keep.jpg": edit1])
        var delta = LibraryMutationBatch()
        delta.setEditBookmark(Data([0xAA]), forFilePath: path)
        delta.setMark(.pick, forFilePath: path)
        delta.setMark(.reject, forFilePath: "/Other/keep.jpg")

        let filtered = baseSlice.applying(delta) { $0.hasPrefix("/Folder/") }
        #expect(filtered.edits[path]?.bookmark == Data([0xAA]))
        #expect(filtered.marks == [path: .pick])
        #expect(filtered.edits["/Other/keep.jpg"] == edit1)
    }

    // MARK: - 6. Multi-Connection WAL Concurrency Stress

    @Test func concurrentMultiConnectionWALReadsAndWritesSucceedWithoutBusyErrors() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let storeA = LibraryStore(file: dbURL, busyTimeoutMilliseconds: 5_000)
        let storeB = LibraryStore(file: dbURL, busyTimeoutMilliseconds: 5_000)

        // Ensure DB exists and WAL is initialized before spawning concurrent tasks.
        _ = try await storeA.loadGlobalState()
        _ = try await storeB.loadGlobalState()

        let iterations = 25
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for idx in 0..<iterations {
                    var batch = LibraryMutationBatch()
                    batch.setEdit(LibrarySnapshot.Edit(look: "A-\(idx)"), forFilePath: "/FolderA/item-\(idx).jpg")
                    batch.setMark(.pick, forFilePath: "/FolderA/item-\(idx).jpg")
                    try await storeA.saveMutations(batch)
                    _ = try await storeA.loadFolder("/FolderB", recursive: false)
                }
            }
            group.addTask {
                for idx in 0..<iterations {
                    var batch = LibraryMutationBatch()
                    batch.setEdit(LibrarySnapshot.Edit(look: "B-\(idx)"), forFilePath: "/FolderB/item-\(idx).jpg")
                    batch.setMark(.reject, forFilePath: "/FolderB/item-\(idx).jpg")
                    try await storeB.saveMutations(batch)
                    _ = try await storeB.loadFolder("/FolderA", recursive: false)
                }
            }
            try await group.waitForAll()
        }

        let sliceAFromB = try await storeB.loadFolder("/FolderA", recursive: false)
        let sliceBFromA = try await storeA.loadFolder("/FolderB", recursive: false)
        #expect(sliceAFromB.edits.count == iterations)
        #expect(sliceAFromB.marks.count == iterations)
        #expect(sliceBFromA.edits.count == iterations)
        #expect(sliceBFromA.marks.count == iterations)

        await storeA.checkpointAndClose()
        await storeB.checkpointAndClose()
    }

    @Test func requiredCapabilitiesFollowStylesSavedByThisAndOtherConnections() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appending(path: "library.sqlite")
        let first = LibraryStore(file: dbURL)
        let second = LibraryStore(file: dbURL)

        func save(_ look: String, in store: LibraryStore) async throws -> Set<String> {
            var batch = LibraryMutationBatch()
            batch.setEdit(LibrarySnapshot.Edit(look: look), forFilePath: "/Folder/A.jpg")
            try await store.saveMutations(batch)
            return try await store.loadGlobalState().requiredCapabilities
        }
        #expect(try await save("1", in: first).isEmpty)

        var styles = LibraryMutationBatch()
        styles.customStyles = .some([CustomAdjustmentStyle(name: "Golden", adjustments: PictureAdjustments())])
        try await second.saveMutations(styles)
        // The first connection has to notice a style that it did not write, then keep it on its next save.
        #expect(try await save("2", in: first) == [LibraryCapability.customStylesV1])
        #expect(try await save("3", in: first) == [LibraryCapability.customStylesV1])

        styles.customStyles = .some(nil)
        try await first.saveMutations(styles)
        #expect(try await save("4", in: first).isEmpty)
        #expect(try await save("5", in: second).isEmpty)

        await first.checkpointAndClose()
        await second.checkpointAndClose()
    }

    // MARK: - 7. Legacy Mark Migration & Pending Mark Relinks

    @Test func migrateLegacyMarksAppliesConflictRulesAndClearsPendingRelinks() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let store = LibraryStore(file: dbURL)

        var seed = LibraryMutationBatch()
        seed.setMark(.pick, forFilePath: "/Media/conflict.jpg")
        seed.setMark(.reject, forFilePath: "/Media/existing.jpg")
        seed.pendingMarkRelinks = .some([
            LibrarySnapshot.MarkRelink(
                source: "/Media/old.jpg",
                destination: "/Media/moved.jpg",
                mark: .pick
            ),
        ])
        try await store.saveMutations(seed)

        let legacyMarks: [String: MediaMark] = [
            "/Media/conflict.jpg": .reject,   // Library's .pick must win!
            "/Media/legacy-only.jpg": .pick,  // Merged in
            "/Media/old.jpg": .pick,          // Merged in, then relinked to /Media/moved.jpg
        ]

        let result = try await store.migrateLegacyMarks(legacyMarks)
        #expect(result.libraryChanged == true)
        #expect(result.shouldClearLegacyStore == true)

        let slice = try await store.loadFolder("/Media", recursive: false)
        #expect(slice.marks == [
            "/Media/conflict.jpg": .pick,
            "/Media/existing.jpg": .reject,
            "/Media/legacy-only.jpg": .pick,
            "/Media/moved.jpg": .pick,
        ])

        // pendingMarkRelinks must be cleared from library_meta.
        let global = try await store.loadGlobalState()
        #expect(global.pendingMarkRelinks == nil)

        await store.checkpointAndClose()
    }

    // MARK: - 8. Chunking, Hygiene, Uncheckpointed WAL Preflight, Edge Cases & Extra Capabilities

    @Test func loadFilesChunksBeyond500Paths() async throws {
        let dir = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = LibraryStore(file: dir.appending(path: "library.sqlite"))
        var batch = LibraryMutationBatch()
        var paths: [String] = []
        paths.reserveCapacity(600)
        for index in 0..<600 {
            let path = "/Bulk/clip-\(index).jpg"
            paths.append(path)
            batch.setEdit(LibrarySnapshot.Edit(look: "look-\(index)"), forFilePath: path)
            if index % 2 == 0 {
                batch.setMark(.pick, forFilePath: path)
            }
        }
        try await store.saveMutations(batch)

        let slice = try await store.loadFiles(paths)
        #expect(slice.edits.count == 600)
        #expect(slice.marks.count == 300)
        #expect(slice.edits["/Bulk/clip-0.jpg"]?.look == "look-0")
        #expect(slice.edits["/Bulk/clip-599.jpg"]?.look == "look-599")
        #expect(slice.marks["/Bulk/clip-598.jpg"] == .pick)
        #expect(slice.marks["/Bulk/clip-599.jpg"] == nil)

        await store.checkpointAndClose()
    }

    @Test func filesystemHygieneVarTempPathPermissionsAndFIFORejection() async throws {
        // 1. Unresolved /var temp path (without resolvingSymlinksInPath) opens cleanly via realpath parent resolution.
        let rawVarDir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-var-temp-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rawVarDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rawVarDir) }

        let varDB = rawVarDir.appending(path: "library.sqlite")
        let varStore = LibraryStore(file: varDB)
        var varBatch = LibraryMutationBatch()
        varBatch.setEdit(LibrarySnapshot.Edit(look: "var-ok"), forFilePath: "/Var/a.jpg")
        try await varStore.saveMutations(varBatch)
        #expect(try await varStore.loadFiles(["/Var/a.jpg"]).edits["/Var/a.jpg"]?.look == "var-ok")
        await varStore.checkpointAndClose()

        // 2. Pre-existing 0o644 v1 file inside 0o755 directory upgrades and tightens DB file to 0o600.
        let upgradeDir = try Self.makeTempDirectory(prefix: "lutty-v1-perms-")
        defer { try? FileManager.default.removeItem(at: upgradeDir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: upgradeDir.path)

        let v1URL = upgradeDir.appending(path: "library.sqlite")
        let v1Snapshot = LibrarySnapshot(edits: ["/Perms/item.jpg": LibrarySnapshot.Edit(look: "migrated")])
        try Self.writeV1Database(at: v1URL, payload: try JSONEncoder().encode(v1Snapshot))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: v1URL.path)
        #expect(try Self.posixMode(of: v1URL) == 0o644)

        let upgradeStore = LibraryStore(file: v1URL)
        #expect(try await upgradeStore.loadFiles(["/Perms/item.jpg"]).edits["/Perms/item.jpg"]?.look == "migrated")
        #expect(try Self.posixMode(of: v1URL) == 0o600)
        await upgradeStore.checkpointAndClose()

        // 3. Refused preflight preserves original 0o644 permissions without calling fchmod.
        let refusedURL = upgradeDir.appending(path: "refused-v3.sqlite")
        try Self.withRawSQLite(at: refusedURL) { conn in
            #expect(sqlite3_exec(conn, "CREATE TABLE t (id INTEGER PRIMARY KEY); PRAGMA user_version = 3;", nil, nil, nil) == SQLITE_OK)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: refusedURL.path)
        do {
            _ = try await LibraryStore(file: refusedURL).loadGlobalState()
            Issue.record("Expected user_version = 3 to throw .unsupportedVersion(3).")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedVersion(3))
        }
        #expect(try Self.posixMode(of: refusedURL) == 0o644)

        // 4. FIFO special file is rejected immediately with .unavailable (never blocks).
        let fifoURL = upgradeDir.appending(path: "library.fifo")
        let mkfifoResult = fifoURL.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return mkfifo(path, 0o600)
        }
        #expect(mkfifoResult == 0)
        do {
            _ = try await LibraryStore(file: fifoURL).loadGlobalState()
            Issue.record("Expected FIFO path to be rejected.")
        } catch let error as LibraryStoreError {
            guard case .unavailable = error else {
                Issue.record("Expected .unavailable for FIFO, got \(error)")
                return
            }
        }
    }

    @Test func preflightRefusesUncheckpointedWALFutureVersionAndCapabilityWithoutCreatingSHM() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-wal-preflight-")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Helper: creates a WAL-mode v2 DB, commits `walMutationSQL` ONLY into `-wal` (autocheckpoint off),
        // then snapshots `db` + `db-wal` (with NO `-shm`) into a clean target directory before closing.
        func buildUncheckpointedWALFixture(name: String, walMutationSQL: String) async throws -> URL {
            let buildDir = dir.appending(path: name + "-build", directoryHint: .isDirectory)
            let fixtureDir = dir.appending(path: name + "-fixture", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)

            let seedDB = buildDir.appending(path: "library.sqlite")
            let seedStore = LibraryStore(file: seedDB)
            _ = try await seedStore.loadGlobalState()
            await seedStore.checkpointAndClose()

            let targetDB = fixtureDir.appending(path: "library.sqlite")
            let targetWAL = URL(fileURLWithPath: targetDB.path + "-wal")
            try Self.withRawSQLite(at: seedDB) { conn in
                #expect(sqlite3_exec(conn, "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;", nil, nil, nil) == SQLITE_OK)
                #expect(sqlite3_exec(conn, walMutationSQL, nil, nil, nil) == SQLITE_OK)
                let seedWAL = URL(fileURLWithPath: seedDB.path + "-wal")
                let walAttrs = try FileManager.default.attributesOfItem(atPath: seedWAL.path)
                let walSize = (walAttrs[.size] as? NSNumber)?.intValue ?? 0
                #expect(walSize > 0)
                try FileManager.default.copyItem(at: seedDB, to: targetDB)
                try FileManager.default.copyItem(at: seedWAL, to: targetWAL)
            }
            return targetDB
        }

        // Case A: user_version = 3 exists ONLY in non-empty -wal (main DB still has user_version = 2, no -shm).
        let walV3DB = try await buildUncheckpointedWALFixture(
            name: "wal-v3",
            walMutationSQL: "PRAGMA user_version = 3;"
        )
        let walV3WAL = URL(fileURLWithPath: walV3DB.path + "-wal")
        let walV3SHM = URL(fileURLWithPath: walV3DB.path + "-shm")
        #expect(!FileManager.default.fileExists(atPath: walV3SHM.path))
        let walV3DBSHA = try Self.sha256Hex(of: walV3DB)
        let walV3WALSHA = try Self.sha256Hex(of: walV3WAL)

        do {
            _ = try await LibraryStore(file: walV3DB).loadGlobalState()
            Issue.record("Expected uncheckpointed WAL user_version = 3 to throw .unsupportedVersion(3).")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedVersion(3))
        }
        #expect(!FileManager.default.fileExists(atPath: walV3SHM.path))
        #expect(try Self.sha256Hex(of: walV3DB) == walV3DBSHA)
        #expect(try Self.sha256Hex(of: walV3WAL) == walV3WALSHA)

        // Case B: unsupported capability exists ONLY in non-empty -wal (main DB has [], no -shm).
        let walCapDB = try await buildUncheckpointedWALFixture(
            name: "wal-cap",
            walMutationSQL: """
                UPDATE library_meta
                SET value_json = '["futureWalFeature.v9"]'
                WHERE key = 'requiredCapabilities';
                """
        )
        let walCapWAL = URL(fileURLWithPath: walCapDB.path + "-wal")
        let walCapSHM = URL(fileURLWithPath: walCapDB.path + "-shm")
        #expect(!FileManager.default.fileExists(atPath: walCapSHM.path))
        let walCapDBSHA = try Self.sha256Hex(of: walCapDB)
        let walCapWALSHA = try Self.sha256Hex(of: walCapWAL)

        do {
            _ = try await LibraryStore(file: walCapDB).loadGlobalState()
            Issue.record("Expected uncheckpointed WAL capability to throw .unsupportedCapabilities.")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedCapabilities(["futureWalFeature.v9"]))
        }
        #expect(!FileManager.default.fileExists(atPath: walCapSHM.path))
        #expect(try Self.sha256Hex(of: walCapDB) == walCapDBSHA)
        #expect(try Self.sha256Hex(of: walCapWAL) == walCapWALSHA)

        // Case C: Symlinked -wal sidecar is rejected with .unavailable.
        let symlinkWalDB = dir.appending(path: "symlink-wal.sqlite")
        let seedStore = LibraryStore(file: symlinkWalDB)
        _ = try await seedStore.loadGlobalState()
        await seedStore.checkpointAndClose()
        try? FileManager.default.removeItem(atPath: symlinkWalDB.path + "-wal")
        try? FileManager.default.removeItem(atPath: symlinkWalDB.path + "-shm")
        let dummyTarget = dir.appending(path: "dummy-wal")
        try Data("x".utf8).write(to: dummyTarget)
        try FileManager.default.createSymbolicLink(
            at: URL(fileURLWithPath: symlinkWalDB.path + "-wal"),
            withDestinationURL: dummyTarget
        )
        do {
            _ = try await LibraryStore(file: symlinkWalDB).loadGlobalState()
            Issue.record("Expected symlinked -wal sidecar to be rejected.")
        } catch let error as LibraryStoreError {
            guard case .unavailable = error else {
                Issue.record("Expected .unavailable for symlinked -wal, got \(error)")
                return
            }
        }
    }

    @Test func rootQueriesEmptyV1ZeroBytePayloadLimitSpecialDBPathAndExtraCapabilities() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-edge-cases-")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Root "/" folder queries (recursive: false vs true) & LibraryPathKey.isDescendant.
        #expect(LibraryPathKey.isDescendant(filePath: "/root.jpg", ofFolderPath: "/") == true)
        #expect(LibraryPathKey.isDescendant(filePath: "/Sub/nested.jpg", ofFolderPath: "/") == true)
        #expect(LibraryPathKey.isDescendant(filePath: "/Shoot/a.jpg", ofFolderPath: "/Shoot") == true)
        #expect(LibraryPathKey.isDescendant(filePath: "/Shoot/Sub/b.jpg", ofFolderPath: "/Shoot") == true)
        #expect(LibraryPathKey.isDescendant(filePath: "/Shoot_2/c.jpg", ofFolderPath: "/Shoot") == false)
        #expect(LibraryPathKey.isDescendant(filePath: "/Shoot0/d.jpg", ofFolderPath: "/Shoot") == false)

        let rootStore = LibraryStore(file: dir.appending(path: "root-test.sqlite"))
        var rootBatch = LibraryMutationBatch()
        rootBatch.setEdit(LibrarySnapshot.Edit(look: "top"), forFilePath: "/root.jpg")
        rootBatch.setEdit(LibrarySnapshot.Edit(look: "nested"), forFilePath: "/Sub/nested.jpg")
        try await rootStore.saveMutations(rootBatch)

        let directRoot = try await rootStore.loadFolder("/", recursive: false)
        #expect(Set(directRoot.edits.keys) == ["/root.jpg"])
        let recursiveRoot = try await rootStore.loadFolder("/", recursive: true)
        #expect(Set(recursiveRoot.edits.keys) == ["/root.jpg", "/Sub/nested.jpg"])

        // 2. extraRequiredCapabilities persists across subsequent edit saves.
        var capBatch = LibraryMutationBatch()
        capBatch.extraRequiredCapabilities = [LibraryCapability.smartMasksV1]
        try await rootStore.saveMutations(capBatch)
        #expect(try await rootStore.loadGlobalState().requiredCapabilities == [LibraryCapability.smartMasksV1])

        var plainEditBatch = LibraryMutationBatch()
        plainEditBatch.setEdit(LibrarySnapshot.Edit(look: "plain"), forFilePath: "/root.jpg")
        try await rootStore.saveMutations(plainEditBatch)
        #expect(try await rootStore.loadGlobalState().requiredCapabilities.contains(LibraryCapability.smartMasksV1))

        // 3. .payloadTooLarge rejects >16 MiB bookmark payloads.
        var hugeBatch = LibraryMutationBatch()
        hugeBatch.setEdit(
            LibrarySnapshot.Edit(bookmark: Data(repeating: 0xAA, count: LibraryDatabase.maximumPayloadBytes + 1)),
            forFilePath: "/Huge/file.jpg"
        )
        do {
            try await rootStore.saveMutations(hugeBatch)
            Issue.record("Expected .payloadTooLarge for oversized bookmark.")
        } catch let error as LibraryStoreError {
            #expect(error == .payloadTooLarge)
        }
        await rootStore.checkpointAndClose()

        // 4. Empty v1 DB (workspace table exists, 0 rows): migrates to v2 without creating .v1.bak.
        let emptyV1URL = dir.appending(path: "empty-v1.sqlite")
        try Self.withRawSQLite(at: emptyV1URL) { conn in
            #expect(sqlite3_exec(conn, """
                CREATE TABLE workspace (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL);
                PRAGMA user_version = 1;
                """, nil, nil, nil) == SQLITE_OK)
        }
        let emptyV1Store = LibraryStore(file: emptyV1URL)
        #expect(try await emptyV1Store.loadGlobalState() == LibraryGlobalState())
        #expect(!FileManager.default.fileExists(atPath: emptyV1URL.path + ".v1.bak"))
        await emptyV1Store.checkpointAndClose()

        // 5. Existing 0-byte file initializes cleanly to v2.
        let zeroByteURL = dir.appending(path: "zero-byte.sqlite")
        try Data().write(to: zeroByteURL)
        let zeroByteStore = LibraryStore(file: zeroByteURL)
        #expect(try await zeroByteStore.loadGlobalState() == LibraryGlobalState())
        await zeroByteStore.checkpointAndClose()

        // 6. DB filename containing %, ?, # works through URI encoding on reopen.
        let specialDBURL = dir.appending(path: "lib%20?query#frag.sqlite")
        let specialStore = LibraryStore(file: specialDBURL)
        var specialBatch = LibraryMutationBatch()
        specialBatch.setEdit(LibrarySnapshot.Edit(look: "special-ok"), forFilePath: "/Special/a.jpg")
        try await specialStore.saveMutations(specialBatch)
        await specialStore.checkpointAndClose()
        try? FileManager.default.removeItem(atPath: specialDBURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: specialDBURL.path + "-shm")

        let reopenedSpecial = LibraryStore(file: specialDBURL)
        #expect(try await reopenedSpecial.loadFiles(["/Special/a.jpg"]).edits["/Special/a.jpg"]?.look == "special-ok")
        await reopenedSpecial.checkpointAndClose()
    }

    // MARK: - 9. Reel Cover, Profile Grid Order & Normalized Post Notes

    @Test func reelCoverPersistenceCapabilityEnforcementAndUnmodifiedCheck() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-reel-cover-")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let store = LibraryStore(file: dbURL)
        let clipPath = "/Reels/clip.mp4"
        let cover = ReelCover(timeSeconds: 2.5, sourceTimeSeconds: 3.25, gridOffset: -0.4)

        var addBatch = LibraryMutationBatch()
        addBatch.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([0x01, 0x02]),
                look: StockLook.warm.rawValue,
                reelCover: cover
            ),
            forFilePath: clipPath
        )
        try await store.saveMutations(addBatch)

        let globalWithCover = try await store.loadGlobalState()
        #expect(globalWithCover.requiredCapabilities == [LibraryCapability.reelCoverV1])

        let loadedWithCover = try await store.loadFiles([clipPath])
        #expect(loadedWithCover.edits[clipPath]?.reelCover == cover)
        #expect(loadedWithCover.edits[clipPath]?.bookmark == Data([0x01, 0x02]))
        #expect(loadedWithCover.edits[clipPath]?.unknownFields.isEmpty == true)

        await store.checkpointAndClose()
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

        // An older reader without reelCover.v1 support refuses to open the DB without mutating disk.
        let olderCaps = LibraryCapability.supported.subtracting([LibraryCapability.reelCoverV1])
        let beforeSHA = try Self.sha256Hex(of: dbURL)
        do {
            _ = try await LibraryStore(file: dbURL, supportedCapabilities: olderCaps).loadGlobalState()
            Issue.record("Expected missing reelCover.v1 capability to throw .unsupportedCapabilities.")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedCapabilities([LibraryCapability.reelCoverV1]))
        }
        #expect(try Self.sha256Hex(of: dbURL) == beforeSHA)
        #expect(!FileManager.default.fileExists(atPath: dbURL.path + "-shm"))

        // Clearing reelCover removes reelCover.v1 from requiredCapabilities so older readers can open again.
        let storeAfter = LibraryStore(file: dbURL)
        var clearBatch = LibraryMutationBatch()
        clearBatch.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([0x01, 0x02]),
                look: StockLook.warm.rawValue,
                reelCover: nil
            ),
            forFilePath: clipPath
        )
        try await storeAfter.saveMutations(clearBatch)

        let globalCleared = try await storeAfter.loadGlobalState()
        #expect(globalCleared.requiredCapabilities.isEmpty)
        let loadedCleared = try await storeAfter.loadFiles([clipPath])
        #expect(loadedCleared.edits[clipPath]?.reelCover == nil)
        #expect(loadedCleared.edits[clipPath]?.unknownFields.isEmpty == true)
        await storeAfter.checkpointAndClose()

        let olderReader = LibraryStore(file: dbURL, supportedCapabilities: olderCaps)
        #expect(try await olderReader.loadGlobalState().requiredCapabilities.isEmpty)
        await olderReader.checkpointAndClose()

        // MissingMediaResolver treats reelCover != nil as modified and nil as unmodified.
        let samplePath = "/Samples/Extra/Lavender-Rec709.mp4"
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(reelCover: nil)) == true)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(reelCover: cover)) == false)
    }

    @Test func profileGridOrderV1MigrationMutationsAndSnapshotRoundTrip() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-profile-grid-")
        defer { try? FileManager.default.removeItem(at: dir) }

        let initialOrders: [String: [String]] = [
            "/Shoot": ["/Shoot/b.jpg", "/Shoot/a.jpg"],
            "__session__": ["/Other/c.jpg", "/Other/d.jpg"],
        ]
        let v1Snapshot = LibrarySnapshot(
            edits: ["/Shoot/a.jpg": LibrarySnapshot.Edit(reelCover: ReelCover(timeSeconds: 1.0))],
            profileGridOrder: initialOrders
        )
        let dbURL = dir.appending(path: "library.sqlite")
        try Self.writeV1Database(at: dbURL, payload: try JSONEncoder().encode(v1Snapshot))

        let store = LibraryStore(file: dbURL)
        let migratedGlobal = try await store.loadGlobalState()
        #expect(migratedGlobal.profileGridOrder == initialOrders)
        #expect(migratedGlobal.requiredCapabilities == [LibraryCapability.reelCoverV1])

        let migratedSnapshot = try await store.loadSnapshot()
        #expect(migratedSnapshot.profileGridOrder == initialOrders)
        #expect(migratedSnapshot.edits["/Shoot/a.jpg"]?.reelCover == ReelCover(timeSeconds: 1.0))

        // Update via LibraryMutationBatch.
        let updatedOrders: [String: [String]] = [
            "/Shoot": ["/Shoot/a.jpg", "/Shoot/b.jpg"],
        ]
        var updateBatch = LibraryMutationBatch()
        updateBatch.profileGridOrder = .some(updatedOrders)
        #expect(!updateBatch.isEmpty)
        try await store.saveMutations(updateBatch)
        #expect(try await store.loadGlobalState().profileGridOrder == updatedOrders)

        // Clear via LibraryMutationBatch.
        var clearBatch = LibraryMutationBatch()
        clearBatch.profileGridOrder = .some(nil)
        #expect(!clearBatch.isEmpty)
        try await store.saveMutations(clearBatch)
        #expect(try await store.loadGlobalState().profileGridOrder == nil)

        // Lossless saveSnapshot -> loadSnapshot round-trip.
        let roundTripSnapshot = LibrarySnapshot(profileGridOrder: initialOrders)
        try await store.saveSnapshot(roundTripSnapshot)
        #expect(try await store.loadSnapshot().profileGridOrder == initialOrders)

        await store.checkpointAndClose()
    }

    @Test func normalizedPostNotesMigrationQueriesMissingCandidatesMutationsAndSnapshot() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-post-notes-")
        defer { try? FileManager.default.removeItem(at: dir) }

        let noteA = PostNotes(caption: "Golden hour #sunset", altText: "Warm portrait outdoors")
        let noteSub = PostNotes(caption: "Subfolder clip", altText: "")
        let noteSibling = PostNotes(caption: "", altText: "Sibling alt only")
        let noteSample = PostNotes(caption: "Sample caption", altText: "")

        let v1Snapshot = LibrarySnapshot(
            postNotes: [
                "/Shoot/a.jpg": noteA,
                "/Shoot/sub/../a.jpg": PostNotes(caption: "stale alias"), // Canonical "/Shoot/a.jpg" wins
                "/Shoot/Sub/b.jpg": noteSub,
                "/Shoot_2/c.jpg": noteSibling,
                "/Shoot/empty.jpg": PostNotes(caption: "", altText: ""), // Skipped on migration
                "/Users/dev/Samples/Media/NoteOnlySample.mp4": noteSample,
            ]
        )
        let dbURL = dir.appending(path: "library.sqlite")
        try Self.writeV1Database(at: dbURL, payload: try JSONEncoder().encode(v1Snapshot))

        let store = LibraryStore(file: dbURL)

        // Folder-scoped queries: non-recursive vs recursive, with sibling isolation.
        let directSlice = try await store.loadFolder("/Shoot", recursive: false)
        #expect(directSlice.postNotes == ["/Shoot/a.jpg": noteA])

        let recursiveSlice = try await store.loadFolder("/Shoot", recursive: true)
        #expect(recursiveSlice.postNotes == [
            "/Shoot/a.jpg": noteA,
            "/Shoot/Sub/b.jpg": noteSub,
        ])

        // loadFiles & hasRecords.
        let filesSlice = try await store.loadFiles(["/Shoot/a.jpg", "/Shoot/empty.jpg", "/Shoot_2/c.jpg"])
        #expect(filesSlice.postNotes == [
            "/Shoot/a.jpg": noteA,
            "/Shoot_2/c.jpg": noteSibling,
        ])
        let presenceA = try await store.hasRecords(for: "/Shoot/a.jpg")
        #expect(presenceA.hasPostNotes == true)
        #expect(presenceA.hasEdit == false)
        #expect(presenceA.hasAnyDecision == true)

        let presenceEmpty = try await store.hasRecords(for: "/Shoot/empty.jpg")
        #expect(presenceEmpty.hasPostNotes == false)
        #expect(presenceEmpty.hasAnyDecision == false)

        // Missing & sample candidates include files that ONLY have media_post_notes.
        let folderMissing = try await store.loadMissingCandidates(in: "/Shoot", recursive: true)
        #expect(folderMissing.map(\.filePath) == ["/Shoot/Sub/b.jpg", "/Shoot/a.jpg"])
        #expect(folderMissing.first(where: { $0.filePath == "/Shoot/a.jpg" })?.postNotes == noteA)

        let allMissing = try await store.loadAllMissingCandidates()
        #expect(Set(allMissing.map(\.filePath)) == [
            "/Shoot/a.jpg",
            "/Shoot/Sub/b.jpg",
            "/Shoot_2/c.jpg",
            "/Users/dev/Samples/Media/NoteOnlySample.mp4",
        ])

        let sampleMissing = try await store.loadSampleCandidates()
        #expect(sampleMissing.map(\.filePath) == ["/Users/dev/Samples/Media/NoteOnlySample.mp4"])
        #expect(sampleMissing.first?.postNotes == noteSample)

        // MissingMediaResolver treats non-empty postNotes as modified and empty as unmodified.
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: "/Samples/Media/NoteOnlySample.mp4", edit: nil, postNotes: nil) == true)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: "/Samples/Media/NoteOnlySample.mp4", edit: nil, postNotes: PostNotes()) == true)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: "/Samples/Media/NoteOnlySample.mp4", edit: nil, postNotes: noteSample) == false)

        // Index plan uses idx_media_post_notes_parent.
        try Self.withRawSQLite(at: dbURL, flags: SQLITE_OPEN_READONLY) { conn in
            var stmt: OpaquePointer?
            #expect(sqlite3_prepare_v2(
                conn,
                "EXPLAIN QUERY PLAN SELECT file_path, caption, alt_text FROM media_post_notes WHERE parent_dir = '/Shoot'",
                -1,
                &stmt,
                nil
            ) == SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            var details: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 3) {
                    details.append(String(cString: cStr))
                }
            }
            #expect(details.contains { $0.contains("USING INDEX idx_media_post_notes_parent") })
        }

        // Lossless snapshot round-trip.
        let snapshot = try await store.loadSnapshot()
        #expect(snapshot.postNotes == [
            "/Shoot/a.jpg": noteA,
            "/Shoot/Sub/b.jpg": noteSub,
            "/Shoot_2/c.jpg": noteSibling,
            "/Users/dev/Samples/Media/NoteOnlySample.mp4": noteSample,
        ])

        // setPostNotes empty deletes row; removeAllRecords deletes row.
        var deleteBatch = LibraryMutationBatch()
        deleteBatch.setPostNotes(PostNotes(), forFilePath: "/Shoot/a.jpg")
        deleteBatch.removeAllRecords(forFilePath: "/Shoot/Sub/b.jpg")
        try await store.saveMutations(deleteBatch)

        #expect(try await store.hasRecords(for: "/Shoot/a.jpg").hasPostNotes == false)
        #expect(try await store.hasRecords(for: "/Shoot/Sub/b.jpg").hasPostNotes == false)
        #expect(try await store.loadFolder("/Shoot", recursive: true).postNotes.isEmpty)

        // Batch merge & LibraryFolderSlice.applying invariants for postNotes.
        var b1 = LibraryMutationBatch()
        b1.setPostNotes(noteA, forFilePath: "/Shoot/x.jpg")
        var b2 = LibraryMutationBatch()
        b2.setPostNotes(PostNotes(), forFilePath: "/Shoot/x.jpg")
        b1.merge(b2)
        #expect(b1.upsertPostNotes.isEmpty)
        #expect(b1.deletePostNotes == ["/Shoot/x.jpg"])

        let baseSlice = LibraryFolderSlice(postNotes: ["/Shoot/x.jpg": noteA, "/Other/y.jpg": noteSibling])
        let applied = baseSlice.applying(b1) { $0.hasPrefix("/Shoot/") }
        #expect(applied.postNotes == ["/Other/y.jpg": noteSibling])

        // saveSnapshot clears previous media_post_notes rows cleanly.
        try await store.saveSnapshot(LibrarySnapshot(postNotes: ["/Fresh/only.jpg": noteA]))
        let refreshed = try await store.loadSnapshot()
        #expect(refreshed.postNotes == ["/Fresh/only.jpg": noteA])

        await store.checkpointAndClose()
    }

    @Test func existingV2DatabaseMissingPostNotesTablePreflightsReadOnlyAndUpgradesIdempotently() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-legacy-v2-")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a v2 DB and drop media_post_notes to simulate a pre-Plan-88 v2 file.
        func makeLegacyV2DB(name: String, extraCapabilities: [String] = []) async throws -> URL {
            let url = dir.appending(path: name)
            let seed = LibraryStore(file: url)
            var batch = LibraryMutationBatch()
            batch.setEdit(LibrarySnapshot.Edit(look: "legacy-v2"), forFilePath: "/Legacy/a.jpg")
            batch.extraRequiredCapabilities = Set(extraCapabilities)
            try await seed.saveMutations(batch)
            await seed.checkpointAndClose()

            try Self.withRawSQLite(at: url) { conn in
                #expect(sqlite3_exec(conn, "DROP TABLE media_post_notes;", nil, nil, nil) == SQLITE_OK)
                _ = sqlite3_wal_checkpoint_v2(conn, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
            }
            try? FileManager.default.removeItem(atPath: url.path + "-wal")
            try? FileManager.default.removeItem(atPath: url.path + "-shm")
            return url
        }

        // Case A: Unsupported capability on legacy v2 DB (no media_post_notes) refuses strictly read-only with no -shm.
        let refusedURL = try await makeLegacyV2DB(name: "refused-legacy-v2.sqlite", extraCapabilities: ["futureFeature.v9"])
        let refusedSHA = try Self.sha256Hex(of: refusedURL)
        do {
            _ = try await LibraryStore(file: refusedURL).loadGlobalState()
            Issue.record("Expected unsupported capability refusal on legacy v2 DB.")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedCapabilities(["futureFeature.v9"]))
        }
        #expect(try Self.sha256Hex(of: refusedURL) == refusedSHA)
        #expect(!FileManager.default.fileExists(atPath: refusedURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: refusedURL.path + "-shm"))

        // Case B: Supported legacy v2 DB (no media_post_notes) opens cleanly, creates table/index, and keeps existing data.
        let upgradeURL = try await makeLegacyV2DB(name: "upgrade-legacy-v2.sqlite")
        let upgradedStore = LibraryStore(file: upgradeURL)
        let loaded = try await upgradedStore.loadFiles(["/Legacy/a.jpg"])
        #expect(loaded.edits["/Legacy/a.jpg"]?.look == "legacy-v2")
        #expect(loaded.postNotes.isEmpty)

        var noteBatch = LibraryMutationBatch()
        noteBatch.setPostNotes(PostNotes(caption: "Added after upgrade", altText: "Alt"), forFilePath: "/Legacy/a.jpg")
        try await upgradedStore.saveMutations(noteBatch)
        let afterNote = try await upgradedStore.loadFiles(["/Legacy/a.jpg"])
        #expect(afterNote.postNotes["/Legacy/a.jpg"] == PostNotes(caption: "Added after upgrade", altText: "Alt"))

        await upgradedStore.checkpointAndClose()
    }

    // MARK: - 10. Depth Effects Capability & WAL Persistence

    @Test func depthEffectsPersistenceCapabilityEnforcementAndUnmodifiedCheck() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-depth-effects-")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let store = LibraryStore(file: dbURL)
        let photoPath = "/Depth/portrait.jpg"
        let depth = DepthAdjustments(
            blur: LensBlurSettings(
                amount: 0.65,
                focus: 0.3,
                focusRange: 0.2,
                highlightBoost: 0.4,
                aperture: .nineBlade,
                edgeProtect: 0.85,
                focusMode: .point,
                focusPoint: CGPoint(x: 0.42, y: 0.36),
                keyframes: [DepthFocusKeyframe(sourceTime: 1.25, focusDepth: 0.45, focusPoint: CGPoint(x: 0.5, y: 0.5))]
            ),
            haze: AtmosphericHazeSettings(amount: 0.35, startDistance: 0.4, falloff: 0.6, tint: 0.25)
        )
        var pictureWithDepth = PictureAdjustments()
        pictureWithDepth.depth = depth

        var addBatch = LibraryMutationBatch()
        addBatch.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([0x0A, 0x0B]),
                look: StockLook.warm.rawValue,
                picture: pictureWithDepth
            ),
            forFilePath: photoPath
        )
        try await store.saveMutations(addBatch)

        let globalWithDepth = try await store.loadGlobalState()
        #expect(globalWithDepth.requiredCapabilities == [LibraryCapability.depthEffectsV1])

        let loadedWithDepth = try await store.loadFiles([photoPath])
        #expect(loadedWithDepth.edits[photoPath]?.picture?.depth == depth)
        #expect(loadedWithDepth.edits[photoPath]?.bookmark == Data([0x0A, 0x0B]))
        #expect(loadedWithDepth.edits[photoPath]?.unknownFields.isEmpty == true)

        await store.checkpointAndClose()
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

        // An older reader without depthEffects.v1 refuses to open the DB without mutating disk.
        let olderCaps = LibraryCapability.supported.subtracting([LibraryCapability.depthEffectsV1])
        let beforeSHA = try Self.sha256Hex(of: dbURL)
        do {
            _ = try await LibraryStore(file: dbURL, supportedCapabilities: olderCaps).loadGlobalState()
            Issue.record("Expected missing depthEffects.v1 capability to throw .unsupportedCapabilities.")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedCapabilities([LibraryCapability.depthEffectsV1]))
        }
        #expect(try Self.sha256Hex(of: dbURL) == beforeSHA)
        #expect(!FileManager.default.fileExists(atPath: dbURL.path + "-shm"))

        // Replacing with an identity DepthAdjustments clears depthEffects.v1 so older readers can open again.
        let storeAfter = LibraryStore(file: dbURL)
        var identityPicture = PictureAdjustments()
        identityPicture.depth = DepthAdjustments()
        var clearBatch = LibraryMutationBatch()
        clearBatch.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([0x0A, 0x0B]),
                look: StockLook.warm.rawValue,
                picture: identityPicture
            ),
            forFilePath: photoPath
        )
        try await storeAfter.saveMutations(clearBatch)

        let globalCleared = try await storeAfter.loadGlobalState()
        #expect(globalCleared.requiredCapabilities.isEmpty)
        let loadedCleared = try await storeAfter.loadFiles([photoPath])
        #expect(loadedCleared.edits[photoPath]?.picture?.depth == nil)
        await storeAfter.checkpointAndClose()

        let olderReader = LibraryStore(file: dbURL, supportedCapabilities: olderCaps)
        #expect(try await olderReader.loadGlobalState().requiredCapabilities.isEmpty)
        await olderReader.checkpointAndClose()

        // V1-to-V2 migration records depthEffects.v1 when an edit carries non-identity picture.depth.
        let v1DB = dir.appending(path: "v1-depth.sqlite")
        let v1Snapshot = LibrarySnapshot(
            edits: [photoPath: LibrarySnapshot.Edit(picture: pictureWithDepth)]
        )
        try Self.writeV1Database(at: v1DB, payload: try JSONEncoder().encode(v1Snapshot))
        let migratedStore = LibraryStore(file: v1DB)
        #expect(try await migratedStore.loadGlobalState().requiredCapabilities == [LibraryCapability.depthEffectsV1])
        #expect(try await migratedStore.loadFiles([photoPath]).edits[photoPath]?.picture?.depth == depth)
        await migratedStore.checkpointAndClose()

        // MissingMediaResolver treats non-identity picture.depth as modified and default picture as unmodified.
        let samplePath = "/Samples/Media/Sony-a7IV.ARW"
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(picture: PictureAdjustments())) == true)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(picture: pictureWithDepth)) == false)
    }

    // MARK: - 11. Retouch Operations Capability & WAL Persistence

    @Test func retouchOperationsPersistenceCapabilityEnforcementAndUnmodifiedCheck() async throws {
        let dir = try Self.makeTempDirectory(prefix: "lutty-retouch-ops-")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appending(path: "library.sqlite")
        let store = LibraryStore(file: dbURL)
        let photoPath = "/Retouch/portrait.jpg"
        let stroke = try RetouchStroke(
            tool: .heal,
            points: [
                RetouchPoint(x: 0.40, y: 0.45),
                RetouchPoint(x: 0.44, y: 0.48),
            ],
            radius: 0.03,
            hardness: 0.65,
            spacing: 0.15,
            opacity: 0.9,
            flow: 0.85,
            aligned: true,
            sourceOrigin: CGPoint(x: 0.25, y: 0.30)
        )
        let ops: [RetouchOperation] = [.stroke(stroke)]

        var addBatch = LibraryMutationBatch()
        addBatch.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([0x0C, 0x0D]),
                look: StockLook.warm.rawValue,
                retouchOperations: ops
            ),
            forFilePath: photoPath
        )
        try await store.saveMutations(addBatch)

        let globalWithRetouch = try await store.loadGlobalState()
        #expect(globalWithRetouch.requiredCapabilities == [LibraryCapability.retouchOperationsV1])

        let loadedWithRetouch = try await store.loadFiles([photoPath])
        #expect(loadedWithRetouch.edits[photoPath]?.retouchOperations == ops)
        #expect(loadedWithRetouch.edits[photoPath]?.bookmark == Data([0x0C, 0x0D]))
        #expect(loadedWithRetouch.edits[photoPath]?.unknownFields.isEmpty == true)

        await store.checkpointAndClose()
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")

        // An older reader without retouchOperations.v1 refuses to open the DB without mutating disk.
        let olderCaps = LibraryCapability.supported.subtracting([LibraryCapability.retouchOperationsV1])
        let beforeSHA = try Self.sha256Hex(of: dbURL)
        do {
            _ = try await LibraryStore(file: dbURL, supportedCapabilities: olderCaps).loadGlobalState()
            Issue.record("Expected missing retouchOperations.v1 capability to throw .unsupportedCapabilities.")
        } catch let error as LibraryStoreError {
            #expect(error == .unsupportedCapabilities([LibraryCapability.retouchOperationsV1]))
        }
        #expect(try Self.sha256Hex(of: dbURL) == beforeSHA)
        #expect(!FileManager.default.fileExists(atPath: dbURL.path + "-shm"))

        // Clearing retouchOperations clears retouchOperations.v1 so older readers can open again.
        let storeAfter = LibraryStore(file: dbURL)
        var clearBatch = LibraryMutationBatch()
        clearBatch.setEdit(
            LibrarySnapshot.Edit(
                bookmark: Data([0x0C, 0x0D]),
                look: StockLook.warm.rawValue,
                retouchOperations: []
            ),
            forFilePath: photoPath
        )
        try await storeAfter.saveMutations(clearBatch)

        let globalCleared = try await storeAfter.loadGlobalState()
        #expect(globalCleared.requiredCapabilities.isEmpty)
        let loadedCleared = try await storeAfter.loadFiles([photoPath])
        #expect(loadedCleared.edits[photoPath]?.retouchOperations == [])
        await storeAfter.checkpointAndClose()

        let olderReader = LibraryStore(file: dbURL, supportedCapabilities: olderCaps)
        #expect(try await olderReader.loadGlobalState().requiredCapabilities.isEmpty)
        await olderReader.checkpointAndClose()

        // V1-to-V2 migration records retouchOperations.v1 when an edit carries non-empty retouchOperations.
        let v1DB = dir.appending(path: "v1-retouch-ops.sqlite")
        let v1Snapshot = LibrarySnapshot(
            edits: [photoPath: LibrarySnapshot.Edit(retouchOperations: ops)]
        )
        try Self.writeV1Database(at: v1DB, payload: try JSONEncoder().encode(v1Snapshot))
        let migratedStore = LibraryStore(file: v1DB)
        #expect(try await migratedStore.loadGlobalState().requiredCapabilities == [LibraryCapability.retouchOperationsV1])
        #expect(try await migratedStore.loadFiles([photoPath]).edits[photoPath]?.retouchOperations == ops)
        await migratedStore.checkpointAndClose()

        // MissingMediaResolver treats non-empty retouchOperations as modified and empty/nil as unmodified.
        let samplePath = "/Samples/Media/Sony-a7IV.ARW"
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(retouchOperations: [])) == true)
        #expect(MissingMediaResolver.isUnmodifiedSampleEdit(path: samplePath, edit: .init(retouchOperations: ops)) == false)
    }
}
