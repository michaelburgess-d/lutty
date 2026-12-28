import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import LuttyFoundation
import LuttyTestSupport
import SQLite3
import Testing
@testable import LuttyComposite
@testable import LuttyCore
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LibraryStoreTests {
    @Test func arrivalPicksOneBracketMemberAndKeepsTheClipInCaptureOrder() {
        let files = ["short.arw", "clip.mov", "middle.arw", "long.arw"].map { URL(fileURLWithPath: "/shoot/" + $0) }
        let a = CullAnalysis(sharpnessScore: 0.9, isBlurry: false, clippedHighlights: 0, crushedShadows: 0,
                             meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false, compositeScore: 0.9)
        let analyses = Dictionary(uniqueKeysWithValues: files.map { ($0, a) })
        let bursts = [files[0]: "hdr", files[2]: "hdr", files[3]: "hdr"]
        let picks = ArrivalFinish.select(files, analyses: analyses, stars: [:], starred: [], bursts: bursts,
                                         references: [files[2]], limit: 2)
        #expect(picks == [files[1], files[2]])
        let override = ArrivalFinish.select(files, analyses: analyses, stars: [:], starred: [files[0].path],
                                            bursts: bursts, references: [files[2]], limit: 2)
        #expect(override == [files[0], files[1]])
    }

    // MARK: - Opening

    @Test func freshDatabaseUsesWALApplicationIDPermissionsAndRejectsSymlinks() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-library-store") { dir in
            let file = dir.appending(path: "nested/library.sqlite")
            let store = LibraryStore(file: file)
            #expect(try await store.loadGlobalState() == LibraryGlobalState())
            #expect(try Self.permissions(of: file) == 0o600)
            try Self.withRawSQLite(at: file, flags: SQLITE_OPEN_READONLY) { database throws in
                #expect(try Self.query(database, "PRAGMA journal_mode").first?.lowercased() == "wal")
                #expect(try Self.query(database, "PRAGMA application_id") == ["\(LibraryDatabase.applicationID)"])
                #expect(try Self.query(database, "PRAGMA user_version") == ["2"])
            }
            await store.checkpointAndClose()

            // An empty file, as a crash can leave, becomes a new library.
            let empty = dir.appending(path: "empty.sqlite")
            try Data().write(to: empty)
            let filled = LibraryStore(file: empty)
            #expect(try await filled.loadGlobalState() == LibraryGlobalState())
            await filled.checkpointAndClose()

            // A link could lead anywhere, and reading a pipe would never end.
            let link = dir.appending(path: "link.sqlite")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            let folder = dir.appending(path: "linked-folder", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: file.deletingLastPathComponent())
            let pipe = dir.appending(path: "library.fifo")
            #expect(mkfifo(pipe.path, 0o600) == 0)
            for refused in [link, folder.appending(path: "other.sqlite"), pipe] {
                let error = await #expect(throws: LibraryStoreError.self) {
                    _ = try await LibraryStore(file: refused).loadGlobalState()
                }
                guard case .unavailable = error else {
                    Issue.record("\(refused.lastPathComponent) gave \(String(describing: error))")
                    continue
                }
                #expect(error?.localizedDescription.contains(dir.path) == false)
            }
        }
    }

    @Test func preflightRefusesCorruptFutureVersionAndUnsupportedCapabilitiesWithoutMutatingDisk() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-library-store") { dir in
            let garbage = dir.appending(path: "garbage.sqlite")
            try Data("definitely not a sqlite database".utf8).write(to: garbage)
            let corrupt = try await Self.expectRefused(garbage)
            guard case .corruptLibrary = corrupt else {
                Issue.record("Expected .corruptLibrary, got \(String(describing: corrupt))")
                return
            }

            let future = dir.appending(path: "future.sqlite")
            try Self.withRawSQLite(at: future) { database throws in
                try Self.run(database, "CREATE TABLE t (id INTEGER PRIMARY KEY); PRAGMA user_version = 3;")
            }
            #expect(try await Self.expectRefused(future) == .unsupportedVersion(3))

            // One from Lutty 1.1. Its edits aren't read, and it is left as it was.
            let old = dir.appending(path: "old.sqlite")
            try Self.withRawSQLite(at: old) { database throws in
                try Self.run(database, "CREATE TABLE workspace (id INTEGER PRIMARY KEY, snapshot BLOB); PRAGMA user_version = 1;")
            }
            #expect(try await Self.expectRefused(old) == .unsupportedVersion(1))

            // The same for a library that Lutty itself made, whose journal is a separate file.
            let ours = dir.appending(path: "ours.sqlite")
            var batch = LibraryMutationBatch()
            batch.extraRequiredCapabilities = ["futureMask.v9"]
            try await Self.saveAndClose(batch, in: ours)
            #expect(try await Self.expectRefused(ours) == .unsupportedCapabilities(["futureMask.v9"]))

            // A list that Lutty has stopped keeping doesn't lock anyone out.
            let retired = dir.appending(path: "retired.sqlite")
            batch.extraRequiredCapabilities = LibraryCapability.retired
            try await Self.saveAndClose(batch, in: retired)
            let reopened = LibraryStore(file: retired)
            #expect(try await reopened.loadGlobalState().requiredCapabilities == LibraryCapability.retired)
            await reopened.close()
            try Self.withRawSQLite(at: ours) { database throws in
                try Self.run(database, "PRAGMA user_version = 3;")
                _ = sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
            }
            Self.removeJournal(of: ours)
            #expect(try await Self.expectRefused(ours) == .unsupportedVersion(3))
        }
    }

    // MARK: - Saving

    @Test func everyFieldSurvivesReopeningAndKeepsOlderVersionsOut() async throws {
        let saved = try Self.fullLibrary()
        let edit = try #require(saved.edits["/Shoot/A.mp4"])
        // A field added to the library needs a value here too.
        #expect(Self.emptyFields(of: edit).isEmpty)
        #expect(Self.emptyFields(of: saved).isEmpty)

        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-library-store") { dir in
            // SQLite opens files by URI, where these characters have a meaning.
            let file = dir.appending(path: "lib%20?query#frag.sqlite")
            try await Self.saveAndClose(Self.batch(saving: saved), in: file)
            let store = LibraryStore(file: file)
            let loaded = try await store.loadSnapshot()
            #expect(loaded.edits == saved.edits)
            #expect(loaded == saved)
            #expect(try await store.loadGlobalState().requiredCapabilities == LibraryCapability.supported)
            await store.checkpointAndClose()
            Self.removeJournal(of: file)

            // A version of Lutty without one of the features would drop its edits, so it may not open the library.
            for capability in LibraryCapability.supported.sorted() {
                let older = LibraryCapability.supported.subtracting([capability])
                #expect(try await Self.expectRefused(file, supportedCapabilities: older) == .unsupportedCapabilities([capability]))
            }
            var plain = LibraryMutationBatch()
            plain.setEdit(LibrarySnapshot.Edit(look: "plain"), forFilePath: "/Shoot/A.mp4")
            try await Self.saveAndClose(plain, in: file)
            let older = LibraryStore(file: file, supportedCapabilities: [])
            #expect(try await older.loadGlobalState().requiredCapabilities.isEmpty)
            await older.checkpointAndClose()
        }

        // Each feature asks for its own capability, and one that is present but does nothing asks for none.
        var depth = PictureAdjustments()
        depth.depth = edit.picture?.depth
        var neutralDepth = PictureAdjustments()
        neutralDepth.depth = DepthAdjustments()
        var named = LibrarySnapshot.Edit()
        named.snapshots = edit.snapshots
        var copied = LibrarySnapshot.Edit()
        copied.virtualCopy = edit.virtualCopy
        let features: [(LibrarySnapshot.Edit, String?)] = [
            (.init(styleLayers: edit.styleLayers), LibraryCapability.smartMasksV1),
            (.init(shotMatch: edit.shotMatch), LibraryCapability.shotMatchV1),
            (.init(shotGrades: edit.shotGrades), LibraryCapability.shotMatchV1),
            (.init(stabilisation: edit.stabilisation), LibraryCapability.stabilisationV1),
            (.init(reelCover: edit.reelCover), LibraryCapability.reelCoverV1),
            (.init(picture: depth), LibraryCapability.depthEffectsV1),
            (.init(retouchOperations: edit.retouchOperations), LibraryCapability.retouchOperationsV1),
            (.init(clipMotion: edit.clipMotion), LibraryCapability.videoFXAndMotionV1),
            (.init(videoFX: edit.videoFX), LibraryCapability.videoFXAndMotionV1),
            (named, LibraryCapability.editSnapshotsV1),
            (copied, LibraryCapability.virtualCopiesV1),
            (.init(audio: edit.audio), LibraryCapability.voiceReplacementsV1),
            (.init(pictureReplacements: edit.pictureReplacements), LibraryCapability.pictureReplacementsV1),
            (.init(audio: AudioEdits()), nil),
            (.init(pictureReplacements: []), nil),
            (.init(picture: neutralDepth), nil),
            (.init(retouchOperations: []), nil),
            (.init(stabilisation: StabilisationSettings()), nil),
        ]
        for (index, (feature, capability)) in features.enumerated() {
            #expect(LibraryCapability.required(for: feature) == Set([capability].compactMap { $0 }), "feature \(index)")
        }
    }

    @Test func dirtyRowUpdatesLeaveUntouchedRowsIntactAndTrackCapabilities() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-library-store") { dir in
            let file = dir.appending(path: "library.sqlite")
            let store = LibraryStore(file: file)
            let pathA = "/Folder/A.jpg", pathB = "/Folder/B.jpg"
            var enhance = EnhanceRecord()
            enhance.setDeclined([.audio], to: true)
            var initial = LibraryMutationBatch()
            initial.setEdit(.init(bookmark: Data([1, 2]), look: "warm"), forFilePath: pathA)
            initial.setEdit(.init(bookmark: Data([3, 4]), look: "cool"), forFilePath: pathB)
            initial.setMoments(.init(moments: try .sample(), bookmark: Data([5, 6])), forFilePath: pathA)
            initial.setMark(.pick, forFilePath: pathA)
            initial.setEnhance(enhance, forFilePath: pathA)
            initial.setPostNotes(PostNotes(caption: "Golden hour"), forFilePath: pathA)
            try await store.saveMutations(initial)
            // An early time shows which rows the next save writes.
            try Self.withRawSQLite(at: file) { try Self.run($0, "UPDATE media_edits SET updated_at = 1") }

            var change = LibraryMutationBatch()
            change.setEdit(.init(bookmark: Data([1, 2]), look: "warm", shotMatch: ShotMatchLayer(),
                                 styleLayers: [StyleLayerDecision(name: "Mask", mask: .smart, smartMask: SmartMaskConfig(kind: .subject))]),
                           forFilePath: pathA)
            change.setMark(.unmarked, forFilePath: pathA)
            change.setEnhance(EnhanceRecord(), forFilePath: pathA)
            change.setPostNotes(PostNotes(), forFilePath: pathA)
            try await store.saveMutations(change)
            try Self.withRawSQLite(at: file, flags: SQLITE_OPEN_READONLY) { database throws in
                #expect(try Self.query(database, "SELECT file_path FROM media_edits WHERE updated_at = 1") == [pathB])
            }
            let presence = try await store.hasRecords(for: pathA)
            #expect(presence.hasEdit && presence.hasMoments)
            #expect(!presence.hasMark && !presence.hasEnhance && !presence.hasPostNotes)
            #expect(try await store.loadGlobalState().requiredCapabilities
                    == [LibraryCapability.smartMasksV1, LibraryCapability.shotMatchV1])

            // A bookmark can be renewed without writing the edit or moments it belongs to.
            var bookmarks = LibraryMutationBatch()
            bookmarks.setEditBookmark(Data([9, 8, 7]), forFilePath: pathA)
            bookmarks.setMomentsBookmark(Data([6, 5, 4]), forFilePath: pathA)
            try await store.saveMutations(bookmarks)
            let renewed = try await store.loadFiles([pathA])
            #expect(renewed.edits[pathA]?.bookmark == Data([9, 8, 7]))
            #expect(renewed.edits[pathA]?.look == "warm")
            #expect(renewed.edits[pathA]?.shotMatch != nil)
            #expect(renewed.momentsByFile[pathA]?.bookmark == Data([6, 5, 4]))

            // A record too large to store is refused, and the one before it stays.
            var huge = LibraryMutationBatch()
            huge.setEdit(.init(bookmark: Data(count: LibraryDatabase.maximumPayloadBytes + 1)), forFilePath: pathA)
            await #expect(throws: LibraryStoreError.payloadTooLarge) { try await store.saveMutations(huge) }
            #expect(try await store.loadFiles([pathA]) == renewed)

            // Taking the features away lets older versions in again, unless something else asks for them.
            var plain = LibraryMutationBatch()
            plain.setEdit(.init(look: "warm"), forFilePath: pathA)
            try await store.saveMutations(plain)
            #expect(try await store.loadGlobalState().requiredCapabilities.isEmpty)
            var extra = LibraryMutationBatch()
            extra.extraRequiredCapabilities = [LibraryCapability.smartMasksV1]
            try await store.saveMutations(extra)
            try await store.saveMutations(plain)
            #expect(try await store.loadGlobalState().requiredCapabilities == [LibraryCapability.smartMasksV1])

            var removal = LibraryMutationBatch()
            removal.removeAllRecords(forFilePath: pathA)
            try await store.saveMutations(removal)
            #expect(try await store.loadFiles([pathA]) == LibraryFolderSlice())
            #expect(try await store.loadFiles([pathB]).edits[pathB]?.look == "cool")
            await store.checkpointAndClose()
        }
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

        // Emptied notes take the saved ones away.
        let notes = PostNotes(caption: "Golden hour")
        var noted = LibraryMutationBatch()
        noted.setPostNotes(notes, forFilePath: path)
        var emptied = LibraryMutationBatch()
        emptied.setPostNotes(PostNotes(), forFilePath: path)
        noted.merge(emptied)
        #expect(noted.upsertPostNotes.isEmpty)
        #expect(noted.deletePostNotes == [path])
        #expect(LibraryFolderSlice(postNotes: [path: notes]).applying(noted).postNotes.isEmpty)
    }

    @Test func concurrentMultiConnectionWALReadsAndWritesSucceedWithoutBusyErrors() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-library-store") { dir in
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
    }

    // MARK: - Relinking

    @Test func remapFilePathsUpdatesAllSixTablesAndPreservesDestinationConflicts() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-remap-") { dir in
            let dbURL = dir.appending(path: "edits.sqlite")
            let store = LibraryStore(file: dbURL)

            let oldDir = dir.appending(path: "OldFolder").path
            let newDir = dir.appending(path: "NewFolder").path

            let oldA = "\(oldDir)/clipA.mov"
            let newA = "\(newDir)/clipA.mov"
            let oldB = "\(oldDir)/clipB.mov"
            let newB = "\(newDir)/clipB.mov"

            let editA = LibrarySnapshot.Edit(
                input: InputProfile.slog3Cine.rawValue,
                look: StockLook.warm.rawValue,
                strength: 0.75
            )
            let editB = LibrarySnapshot.Edit(
                input: InputProfile.display.rawValue,
                look: StockLook.cool.rawValue,
                strength: 0.4
            )
            let existingDestEditB = LibrarySnapshot.Edit(
                input: InputProfile.display.rawValue,
                look: StockLook.warm.rawValue,
                strength: 0.95
            )

            let momentsA = LibrarySnapshot.MomentRecord(moments: try .sample())
            let enhanceA = EnhanceRecord.declining(.audio)
            let inheritedA = LibrarySnapshot.FolderSettings(input: InputProfile.slog3Cine.rawValue, auto: AutoMode.auto.rawValue)
            let postNotesA = PostNotes(caption: "Golden hour", altText: "Sunset clip")

            var seed = LibraryMutationBatch()
            // File A populates all 6 per-file tables.
            seed.setEdit(editA, forFilePath: oldA)
            seed.setMoments(momentsA, forFilePath: oldA)
            seed.setMark(.pick, forFilePath: oldA)
            seed.setEnhance(enhanceA, forFilePath: oldA)
            seed.setInheritedDefaults(inheritedA, forFilePath: oldA)
            seed.setPostNotes(postNotesA, forFilePath: oldA)

            // File B has a conflicting edit already at newB, plus a non-conflicting mark at oldB.
            seed.setEdit(editB, forFilePath: oldB)
            seed.setMark(.reject, forFilePath: oldB)
            seed.setEdit(existingDestEditB, forFilePath: newB)

            // A virtual copy of A has an edit and a mark of its own, and no file.
            let copyID = UUID()
            let oldCopy = VirtualCopyKey.path(copying: oldA, id: copyID), newCopy = VirtualCopyKey.path(copying: newA, id: copyID)
            #expect(VirtualCopyKey.sourcePath(of: oldCopy) == oldA && !VirtualCopyKey.isCopy(oldA))
            #expect(LibraryPathKey.normalizedFilePath(oldCopy) == oldCopy)
            var copyEdit = LibrarySnapshot.Edit(look: StockLook.cool.rawValue)
            copyEdit.virtualCopy = try VirtualCopy(name: "Cool", taken: ["Warm"])
            seed.setEdit(copyEdit, forFilePath: oldCopy)
            seed.setMark(.reject, forFilePath: oldCopy)

            try await store.saveMutations(seed)

            let remappedCount = try await store.remapFilePaths([
                oldA: newA,
                oldB: newB,
                "\(oldDir)/same.jpg": "\(oldDir)/same.jpg", // No-op
                "\(oldDir)/absent.jpg": "\(newDir)/absent.jpg", // No rows exist
            ])
            #expect(remappedCount == 3)

            // Verify all 6 tables for File A moved to newDir with updated parent_dir.
            let newSlice = try await store.loadFolder(newDir, recursive: false)
            #expect(newSlice.edits[newA] == editA)
            #expect(newSlice.momentsByFile[newA] == momentsA)
            #expect(newSlice.marks[newA] == .pick)
            #expect(newSlice.enhanceByFile[newA] == enhanceA)
            #expect(newSlice.inheritedDefaults[newA] == inheritedA)
            #expect(newSlice.postNotes[newA] == postNotesA)
            #expect(newSlice.edits[newCopy] == copyEdit && newSlice.marks[newCopy] == .reject)
            #expect(try await store.loadAllMissingCandidates().allSatisfy { !VirtualCopyKey.isCopy($0.filePath) })

            // Verify File B preserved existing destination edit, kept oldB's conflicting edit non-destructively,
            // and moved the non-conflicting mark to newB.
            #expect(newSlice.edits[newB] == existingDestEditB)
            #expect(newSlice.marks[newB] == .reject)

            let oldSlice = try await store.loadFolder(oldDir, recursive: false)
            #expect(oldSlice.edits[oldA] == nil)
            #expect(oldSlice.momentsByFile[oldA] == nil)
            #expect(oldSlice.marks[oldA] == nil)
            #expect(oldSlice.enhanceByFile[oldA] == nil)
            #expect(oldSlice.inheritedDefaults[oldA] == nil)
            #expect(oldSlice.postNotes[oldA] == nil)

            #expect(oldSlice.edits[oldB] == editB)
            #expect(oldSlice.marks[oldB] == nil)
            #expect(oldSlice.edits[oldCopy] == nil && oldSlice.marks[oldCopy] == nil)

            // Relinking one missing file takes along everything saved for it, and what is still waiting to be saved.
            let facts = CameraFacts(stars: 3)
            var facing = LibraryMutationBatch()
            facing.setCameraFacts(facts, forFilePath: newA)
            try await store.saveMutations(facing)
            let found = dir.appending(path: "Found/clipA.mov")
            let relink = try #require(LibraryRelink(from: URL(fileURLWithPath: newA), to: found))
            var waiting = LibraryMutationBatch()
            let newerNotes = PostNotes(caption: "Blue hour")
            waiting.setPostNotes(newerNotes, forFilePath: newA)
            var slice = try await store.loadFiles([newA]).applying(waiting)
            #expect(!relink.replacementHasOwnWork(in: slice, pending: waiting, saved: try await store.hasRecords(for: relink.to),
                                                  movingDefaults: inheritedA))
            relink.apply(to: &slice, pending: &waiting, bookmark: Data([7]))
            try await store.saveMutations(waiting)
            #expect(try await store.loadFiles([newA]) == LibraryFolderSlice())
            let relinked = try await store.loadFiles([relink.to])
            #expect(relinked == slice)
            var bookmarkedEdit = editA, bookmarkedMoments = momentsA
            bookmarkedEdit.bookmark = Data([7])
            bookmarkedMoments.bookmark = Data([7])
            let foundCopy = VirtualCopyKey.path(copying: relink.to, id: copyID)
            copyEdit.bookmark = Data([7])
            #expect(relinked == LibraryFolderSlice(
                edits: [relink.to: bookmarkedEdit, foundCopy: copyEdit], momentsByFile: [relink.to: bookmarkedMoments],
                marks: [relink.to: .pick, foundCopy: .reject],
                enhanceByFile: [relink.to: enhanceA], inheritedDefaults: [relink.to: inheritedA],
                postNotes: [relink.to: newerNotes], cameraFacts: [relink.to: facts]))
            // A file with work of its own can't stand in for another, or one of the two would be lost.
            let taken = try #require(LibraryRelink(from: URL(fileURLWithPath: oldB), to: found))
            #expect(taken.replacementHasOwnWork(in: LibraryFolderSlice(), pending: LibraryMutationBatch(),
                                                saved: try await store.hasRecords(for: relink.to), movingDefaults: nil))
            #expect(relink.updated(profileGridOrder: ["/Grid": [newA, newCopy, oldB], "/Other": [oldB]])
                    == ["/Grid": [relink.to, foundCopy, oldB], "/Other": [oldB]])

            // A file that only has a virtual copy still counts as having work of its own.
            let copyOnly = dir.appending(path: "Found/copyOnly.jpg")
            let copyOnlyChild = VirtualCopyKey.path(copying: copyOnly.path, id: UUID())
            var copyOnlyEdit = LibrarySnapshot.Edit(look: StockLook.warm.rawValue)
            copyOnlyEdit.virtualCopy = try VirtualCopy(name: "Alt", taken: [])
            var copyOnlyBatch = LibraryMutationBatch()
            copyOnlyBatch.setEdit(copyOnlyEdit, forFilePath: copyOnlyChild)
            try await store.saveMutations(copyOnlyBatch)
            let copyOnlyPresence = try await store.hasRecords(for: copyOnly.path)
            #expect(copyOnlyPresence.hasVirtualCopies && copyOnlyPresence.hasAnyDecision && !copyOnlyPresence.hasEdit)
            let ontoCopyOnly = try #require(LibraryRelink(from: URL(fileURLWithPath: oldB), to: copyOnly))
            #expect(ontoCopyOnly.replacementHasOwnWork(in: LibraryFolderSlice(), pending: LibraryMutationBatch(),
                                                       saved: copyOnlyPresence, movingDefaults: nil))
            let copyOnlySlice = try await store.loadFiles([copyOnly.path])
            #expect(ontoCopyOnly.replacementHasOwnWork(in: copyOnlySlice, pending: LibraryMutationBatch(),
                                                       saved: nil, movingDefaults: nil))

            // Missing-candidate tracking merges copy work onto its real file even when the real file has a default edit.
            let sampleLike = dir.appending(path: "Found/sampleLike.jpg")
            let sampleCopy = VirtualCopyKey.path(copying: sampleLike.path, id: UUID())
            var sampleCopyEdit = LibrarySnapshot.Edit()
            sampleCopyEdit.virtualCopy = try VirtualCopy(name: "SampleCopy", taken: [])
            var sampleBatch = LibraryMutationBatch()
            sampleBatch.setEdit(LibrarySnapshot.Edit(), forFilePath: sampleLike.path)
            sampleBatch.setEdit(sampleCopyEdit, forFilePath: sampleCopy)
            sampleBatch.setMark(.pick, forFilePath: sampleCopy)
            sampleBatch.setPostNotes(PostNotes(caption: "Copy note"), forFilePath: sampleCopy)
            try await store.saveMutations(sampleBatch)
            let missingCandidates = try await store.loadAllMissingCandidates()
            #expect(missingCandidates.allSatisfy { !VirtualCopyKey.isCopy($0.filePath) })
            let mergedCandidate = try #require(missingCandidates.first {
                $0.filePath == LibraryPathKey.normalizedFilePath(sampleLike.path)
            })
            #expect(mergedCandidate.edit?.virtualCopy?.name == "SampleCopy")
            #expect(mergedCandidate.mark == .pick && mergedCandidate.postNotes == PostNotes(caption: "Copy note"))

            // Copy names reject control characters and names over 60 characters, and lookup normalises /private.
            #expect(throws: LuttyError.self) { _ = try VirtualCopy(name: String(repeating: "a", count: 61), taken: []) }
            #expect(throws: LuttyError.self) { _ = try VirtualCopy(name: "Bad\0Name", taken: []) }
            #expect(throws: LuttyError.self) { _ = try VirtualCopy(name: "Bad\u{0007}Name", taken: []) }
            let privateTestCopy = VirtualCopyKey.path(copying: "/var/tmp/photo.jpg", id: copyID)
            VirtualCopyNames.set("Dark", for: privateTestCopy)
            #expect(URL(fileURLWithPath: "/private" + privateTestCopy).itemName == "photo.jpg · Dark")

            // The folder opened last comes first, once, and the list outlives the project that was open.
            for name in ["a", "b", "c", "a"] {
                try await store.recordRecentFolder(URL(fileURLWithPath: "/recent/\(name)", isDirectory: true), limit: 2)
            }
            await store.close()
            let reopened = LibraryStore(file: dbURL)
            #expect(try await reopened.loadGlobalState().recentFolders == ["/recent/a", "/recent/c"])
            await reopened.checkpointAndClose()

            await store.checkpointAndClose()
        }
    }

    // MARK: - Loading

    @Test func folderScopedQueriesSpecialCharsCandidatesAndIndexPlans() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-library-store") { dir in
            let file = dir.appending(path: "library.sqlite")
            let store = LibraryStore(file: file)
            let appSamples = "/Applications/Lutty.app/Contents/Resources/Samples"
            let moments = LibrarySnapshot.MomentRecord(moments: try .sample())
            var enhance = EnhanceRecord()
            enhance.setDeclined([.level], to: true)
            let notes = PostNotes(caption: "Golden hour #sunset", altText: "Warm portrait outdoors")
            let altOnly = PostNotes(caption: "", altText: "Sibling alt only")

            var batch = LibraryMutationBatch()
            for path in [
                "/top.jpg", "/Shoot/a.jpg", "/Shoot/Sub/b.jpg", "/Shoot/Sub/Deep/c.jpg",
                "/Shoot_2/d.jpg", "/Shoot-2/e.jpg", "/Shoot0/f.jpg",
                #"/Photos/100%_test\dir/s1.jpg"#, #"/Photos/100%_test\dir/sub/s2.jpg"#, #"/Photos/100%_test\dir_2/s3.jpg"#,
                "\(appSamples)/Extra/Lavender-Rec709.mp4", "\(appSamples)/TopLevel.jpg",
                "/Users/alice/Photos/Samples/IMG_001.jpg", "/Users/dev/SamplesArchive/Other.jpg",
            ] {
                batch.setEdit(LibrarySnapshot.Edit(look: path), forFilePath: path)
            }
            batch.setMoments(moments, forFilePath: "/Shoot/Sub/b.jpg")
            batch.setMark(.pick, forFilePath: "/Shoot/a.jpg")
            batch.setEnhance(enhance, forFilePath: "/Shoot/a.jpg")
            batch.setPostNotes(notes, forFilePath: "/Shoot/a.jpg")
            // These files have no edit, only something else that is saved.
            batch.setPostNotes(altOnly, forFilePath: "/Shoot_2/notes-only.jpg")
            batch.setPostNotes(notes, forFilePath: "/Users/dev/Samples/Media/NotesOnly.mp4")
            batch.setMoments(moments, forFilePath: "/Users/dev/Samples/Media/OnlyMoments.mp4")
            batch.setMark(.reject, forFilePath: "/Users/dev/Samples/Media/OnlyMoments.mp4")
            batch.setInheritedDefaults(.init(input: InputProfile.slog3Cine.rawValue), forFilePath: "/Shoot/inherited-only.jpg")
            batch.setInheritedDefaults(.init(), forFilePath: "/Shoot/empty-inherited.jpg")
            batch.setFolderDefaults(.init(auto: AutoMode.auto.rawValue), forFolderPath: "/Shoot/")
            try await store.saveMutations(batch)
            #expect(try await store.loadGlobalState().defaults == ["/Shoot": .init(auto: AutoMode.auto.rawValue)])

            // A folder holds its own files, and its subfolders' when asked, but never those of one with a similar name.
            let direct = try await store.loadFolder("/Shoot", recursive: false)
            #expect(Set(direct.edits.keys) == ["/Shoot/a.jpg"])
            #expect(direct.marks == ["/Shoot/a.jpg": .pick])
            #expect(direct.enhanceByFile == ["/Shoot/a.jpg": enhance])
            #expect(direct.postNotes == ["/Shoot/a.jpg": notes])
            #expect(direct.momentsByFile.isEmpty)
            let nested = try await store.loadFolder("/Shoot/", recursive: true)
            #expect(Set(nested.edits.keys) == ["/Shoot/a.jpg", "/Shoot/Sub/b.jpg", "/Shoot/Sub/Deep/c.jpg"])
            #expect(nested.momentsByFile == ["/Shoot/Sub/b.jpg": moments])
            #expect(nested.postNotes == direct.postNotes)
            let special = try await store.loadFolder(#"/Photos/100%_test\dir"#, recursive: true)
            #expect(Set(special.edits.keys) == [#"/Photos/100%_test\dir/s1.jpg"#, #"/Photos/100%_test\dir/sub/s2.jpg"#])
            #expect(Set(try await store.loadFolder("/", recursive: false).edits.keys) == ["/top.jpg"])
            #expect(try await store.loadFolder("/", recursive: true).edits.count == 14)

            let files = try await store.loadFiles(["/Shoot/a.jpg", "/Shoot_2/d.jpg", "/Shoot_2/notes-only.jpg", "/Missing/none.jpg"])
            #expect(Set(files.edits.keys) == ["/Shoot/a.jpg", "/Shoot_2/d.jpg"])
            #expect(files.marks == ["/Shoot/a.jpg": .pick])
            #expect(files.postNotes == ["/Shoot/a.jpg": notes, "/Shoot_2/notes-only.jpg": altOnly])

            // Whether anything was decided about a file. Settings it took from its folder count only when there are any.
            let decided = try await store.hasRecords(for: "/Shoot/a.jpg")
            #expect(decided.hasEdit && decided.hasMark && decided.hasEnhance && decided.hasPostNotes && !decided.hasMoments)
            for (path, isDecided) in [
                ("/Shoot/a.jpg", true), ("/Shoot/inherited-only.jpg", true), ("/Shoot_2/notes-only.jpg", true),
                ("/Shoot/empty-inherited.jpg", false), ("/Shoot/never-seen.jpg", false),
            ] {
                #expect(try await store.hasRecords(for: path).hasAnyDecision == isDecided, "\(path)")
            }

            // Lutty's own samples, but not a person's folder that is also called Samples.
            let samples = try await store.loadSampleCandidates()
            #expect(samples.map(\.filePath) == [
                "\(appSamples)/Extra/Lavender-Rec709.mp4", "\(appSamples)/TopLevel.jpg",
                "/Users/dev/Samples/Media/NotesOnly.mp4", "/Users/dev/Samples/Media/OnlyMoments.mp4",
            ])
            #expect(samples[2].edit == nil && samples[2].postNotes == notes)
            #expect(samples[3].edit == nil && samples[3].moments != nil && samples[3].mark == .reject)

            // Every file with something saved is checked for being missing.
            let missing = try await store.loadMissingCandidates(in: "/Shoot", recursive: true)
            #expect(missing.map(\.filePath) == ["/Shoot/Sub/Deep/c.jpg", "/Shoot/Sub/b.jpg", "/Shoot/a.jpg"])
            #expect(missing[1].moments != nil)
            #expect(missing[2].mark == .pick && missing[2].postNotes == notes)
            #expect(try await store.loadAllMissingCandidates().count == 17)

            // More files than one query takes.
            let bulk = (0..<600).map { "/Bulk/\($0).jpg" }
            var many = LibraryMutationBatch()
            for (index, path) in bulk.enumerated() {
                many.setEdit(LibrarySnapshot.Edit(look: "look-\(index)"), forFilePath: path)
                if index % 2 == 0 { many.setMark(.pick, forFilePath: path) }
            }
            try await store.saveMutations(many)
            let loaded = try await store.loadFiles(bulk)
            #expect(loaded.edits.count == 600 && loaded.marks.count == 300)
            #expect(loaded.edits["/Bulk/599.jpg"]?.look == "look-599")
            await store.checkpointAndClose()

            // Opening a folder must not read the whole library, however large it has grown.
            for recursive in [false, true] {
                let plans = try Self.plansOfQueries(on: file) { _ = try $0.loadFolder("/Shoot", recursive: recursive) }
                #expect(plans.count == 7)
                for (table, index) in [
                    ("media_edits", "idx_media_edits_parent"), ("media_moments", "idx_media_moments_parent"),
                    ("media_marks", "idx_media_marks_parent"), ("media_enhance_prefs", "idx_media_enhance_parent"),
                    ("media_inherited_defaults", "idx_media_inherited_parent"), ("media_post_notes", "idx_media_post_notes_parent"),
                    ("media_stars", "idx_media_stars_parent"),
                ] {
                    let plan = try #require(plans.first { $0.sql.contains("FROM \(table) ") }?.plan, "\(table)")
                    #expect(plan.contains("USING INDEX \(index)") && !plan.contains("SCAN"), "\(plan)")
                }
            }
        }
    }

    // MARK: - Helpers

    /// A library with a value in every field.
    private static func fullLibrary() throws -> LibrarySnapshot {
        var shotGrades = ShotGrades()
        shotGrades.setShotMatch(ShotMatchLayer(), for: UUID())
        var geometry = PictureGeometry()
        geometry.straighten = 1.5
        var picture = PictureAdjustments()
        picture.exposure = 0.35
        picture.depth = DepthAdjustments(
            blur: LensBlurSettings(amount: 0.65, focus: 0.3, focusRange: 0.2, highlightBoost: 0.4, aperture: .nineBlade,
                                   edgeProtect: 0.85, focusMode: .point, focusPoint: CGPoint(x: 0.42, y: 0.36),
                                   keyframes: [DepthFocusKeyframe(sourceTime: 1.25, focusDepth: 0.45, focusPoint: CGPoint(x: 0.5, y: 0.5))]),
            haze: AtmosphericHazeSettings(amount: 0.35, startDistance: 0.4, falloff: 0.6, tint: 0.25))
        let stroke = try RetouchStroke(tool: .heal, points: [RetouchPoint(x: 0.40, y: 0.45), RetouchPoint(x: 0.44, y: 0.48)],
                                       radius: 0.03, hardness: 0.65, spacing: 0.15, opacity: 0.9, flow: 0.85, aligned: true,
                                       sourceOrigin: CGPoint(x: 0.25, y: 0.30))
        var timeline = TimelineEdits()
        #expect(timeline.split(at: 1, sourceDuration: 4) != nil)
        var audio = AudioEdits()
        audio.muted = true
        audio.voiceReplacements = [
            VoiceReplacement(start: 0.5, end: 2.0, sourcePath: "/Shoot/voice-take.wav", sourceStart: 0.25, gainDB: -1.5),
        ]
        // Older audio JSON without voiceReplacements must still decode cleanly.
        let legacyAudio = try JSONDecoder().decode(AudioEdits.self, from: Data(#"{"muted":false,"gainDB":1.5}"#.utf8))
        #expect(legacyAudio.gainDB == 1.5 && legacyAudio.voiceReplacements.isEmpty)
        var edit = LibrarySnapshot.Edit(
            bookmark: Data([0xDE, 0xAD]),
            input: InputProfile.slog3Cine.rawValue,
            look: StockLook.warm.rawValue,
            lookLink: UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"),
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
            retouch: [try RetouchSpot(center: CGPoint(x: 0.4, y: 0.5), radius: 0.03, sourceOffset: CGPoint(x: 0.05, y: 0))],
            retouchOperations: [.stroke(stroke)],
            styleLayers: [StyleLayerDecision(name: "Subject Pop", styleKey: StockLook.warm.rawValue, strength: 0.75,
                                             mask: .smart, smartMask: SmartMaskConfig(kind: .subject))],
            textOverlays: [TextOverlay(kind: .title)],
            timeline: timeline,
            shotGrades: shotGrades,
            audio: audio,
            rendering: LogRendering.punchy.rawValue,
            stabilisation: StabilisationSettings(enabled: true),
            clipMotion: ClipMotion(preset: .punchIn),
            videoFX: [VideoFXSpan(kind: .zoomPulse)],
            pictureReplacements: [PictureReplacement(start: 1.0, end: 2.0, sourcePath: "/Shoot/screen-take.mov", sourceStart: 0.2)],
            reelCover: ReelCover(timeSeconds: 2.5, sourceTimeSeconds: 3.25, gridOffset: -0.4),
            unknownFields: [
                "futureBool": .bool(true), "futureInt": .int(42), "futureDouble": .double(3.25),
                "futureNested": .object(["flag": .bool(false), "items": .array([.int(1), .string("two"), .null])]),
            ])
        edit.snapshots = [EditSnapshot(name: "Before", edit: .init(look: StockLook.warm.rawValue))]
        edit.virtualCopy = try VirtualCopy(name: "Warm", taken: [])
        return LibrarySnapshot(
            edits: ["/Shoot/A.mp4": edit],
            momentsByFile: ["/Shoot/B.mp4": .init(moments: try .sample(), bookmark: Data([0xCA, 0xFE]))],
            recentFolders: ["/Shoot", "/Other"],
            defaults: ["/Shoot": .init(input: InputProfile.slog3Cine.rawValue, auto: AutoMode.auto.rawValue, enhance: true,
                                       analyzeOnOpen: true, unknownFields: ["futureOption": .string("enabled")])],
            styles: ["/Styles/Warm.cube"],
            page: "picture",
            inheritedDefaults: ["/Shoot/A.mp4": .init(input: InputProfile.display.rawValue, auto: AutoMode.off.rawValue,
                                                      unknownFields: ["futureFlag": .bool(true)])],
            enhanceByFile: ["/Shoot/A.mp4": .declining(.audio)],
            placeNames: ["37.775,-122.419": "San Francisco"],
            marks: ["/Shoot/A.mp4": .pick, "/Shoot/B.mp4": .reject],
            profileGridOrder: ["/Shoot": ["/Shoot/B.mp4", "/Shoot/A.mp4"]],
            cameraClocks: ["sony|ilce-7cm2": 3_600],
            postNotes: ["/Shoot/A.mp4": PostNotes(caption: "Golden hour", altText: "Portrait")],
            cameraFacts: ["/Shoot/A.jpg": CameraFacts(stars: 3, captured: 64_000.25, showsBoth: true)])
    }

    /// The changes that save `library` file by file, as the app does.
    private static func batch(saving library: LibrarySnapshot) -> LibraryMutationBatch {
        LibraryMutationBatch(
            upsertEdits: library.edits, upsertMoments: library.momentsByFile ?? [:], upsertMarks: library.marks ?? [:],
            upsertEnhance: library.enhanceByFile ?? [:], upsertInheritedDefaults: library.inheritedDefaults ?? [:],
            upsertPostNotes: library.postNotes ?? [:], upsertCameraFacts: library.cameraFacts ?? [:],
            upsertFolderDefaults: library.defaults,
            replacePlaceNames: library.placeNames, recentFolders: library.recentFolders, styles: library.styles,
            page: library.page, profileGridOrder: library.profileGridOrder, cameraClocks: library.cameraClocks)
    }

    /// The fields of `value` that are nil or hold nothing.
    private static func emptyFields(of value: Any) -> [String] {
        Mirror(reflecting: value).children.compactMap { field in
            let mirror = Mirror(reflecting: field.value)
            switch mirror.displayStyle {
            case .optional, .collection, .dictionary, .set: return mirror.children.isEmpty ? field.label : nil
            default: return nil
            }
        }
    }

    private static func saveAndClose(_ batch: LibraryMutationBatch, in file: URL) async throws {
        let store = LibraryStore(file: file)
        try await store.saveMutations(batch)
        await store.checkpointAndClose()
        removeJournal(of: file)
    }

    /// SQLite can leave empty journal files behind when it closes.
    private static func removeJournal(of file: URL) {
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
    }

    /// The error opening `file` gives. Being refused must leave its bytes, its permissions and the files beside it alone.
    private static func expectRefused(_ file: URL, supportedCapabilities: Set<String> = LibraryCapability.supported,
                                      sourceLocation: SourceLocation = #_sourceLocation) async throws -> LibraryStoreError? {
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        let folder = file.deletingLastPathComponent().path
        let digest = SHA256.hash(data: try Data(contentsOf: file))
        let neighbours = try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
        let error = await #expect(throws: LibraryStoreError.self, sourceLocation: sourceLocation) {
            _ = try await LibraryStore(file: file, supportedCapabilities: supportedCapabilities).loadGlobalState()
        }
        #expect(SHA256.hash(data: try Data(contentsOf: file)) == digest, sourceLocation: sourceLocation)
        #expect(try permissions(of: file) == 0o644, sourceLocation: sourceLocation)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder).sorted() == neighbours, sourceLocation: sourceLocation)
        return error
    }

    private static func permissions(of file: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
    }

    private static func withRawSQLite<T>(at file: URL, flags: Int32 = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
                                         _ body: (OpaquePointer) throws -> T) throws -> T {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open_v2(file.path, &database, flags, nil) == SQLITE_OK)
        return try body(try #require(database))
    }

    private static func run(_ database: OpaquePointer, _ sql: String) throws {
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }

    private static func query(_ database: OpaquePointer, _ sql: String, column: Int32 = 0) throws -> [String] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK)
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, column) { rows.append(String(cString: text)) }
        }
        return rows
    }

    /// How SQLite answers each query that `work` makes. The queries are recorded as they run, so these are the app's own.
    private static func plansOfQueries(on file: URL, _ work: (LibraryDatabase) throws -> Void) throws -> [(sql: String, plan: String)] {
        let database = try LibraryDatabase(file: file)
        defer { database.close() }
        let connection = try #require(
            Mirror(reflecting: database).children.first { $0.label == "connection" }?.value as? OpaquePointer)
        let recorded = RecordedSQL()
        sqlite3_trace_v2(connection, UInt32(SQLITE_TRACE_STMT), { _, context, statement, _ in
            if let context, let statement, let sql = sqlite3_sql(OpaquePointer(statement)) {
                Unmanaged<RecordedSQL>.fromOpaque(context).takeUnretainedValue().statements.append(String(cString: sql))
            }
            return 0
        }, Unmanaged.passUnretained(recorded).toOpaque())
        try work(database)
        sqlite3_trace_v2(connection, 0, nil, nil)
        return try recorded.statements.filter { $0.hasPrefix("SELECT") }.map { sql in
            (sql, try query(connection, "EXPLAIN QUERY PLAN " + sql, column: 3).joined(separator: "; "))
        }
    }
}

private final class RecordedSQL {
    var statements: [String] = []
}
