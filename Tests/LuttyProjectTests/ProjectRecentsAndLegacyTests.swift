import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyTestSupport
import Testing
import LuttyUnify
import LuttyComposite
import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectRecentsAndLegacyTests {
    // MARK: - Helpers

    private static func makeSampleMoments(label: String = "Highlight") throws -> ClipMoments {
        var clipMoments = ClipMoments()
        try clipMoments.upsert(try Moment(
            sourceTime: CMTime(seconds: 2.0, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 1.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 3.0, preferredTimescale: 600),
            origin: .user,
            score: 0.9,
            reasons: [.manual],
            state: .kept,
            label: label
        ))
        return clipMoments
    }

    private static func makeEnhanceRecord() -> EnhanceRecord {
        var record = EnhanceRecord()
        record.setDeclined([.audio], to: true)
        return record
    }

    // MARK: - 1. LibraryStore.remapFilePaths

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

            let momentsA = LibrarySnapshot.MomentRecord(moments: try Self.makeSampleMoments(label: "Peak A"))
            let enhanceA = Self.makeEnhanceRecord()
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

            try await store.saveMutations(seed)

            let remappedCount = try await store.remapFilePaths([
                oldA: newA,
                oldB: newB,
                "\(oldDir)/same.jpg": "\(oldDir)/same.jpg", // No-op
                "\(oldDir)/absent.jpg": "\(newDir)/absent.jpg", // No rows exist
            ])
            #expect(remappedCount == 2)

            // Verify all 6 tables for File A moved to newDir with updated parent_dir.
            let newSlice = try await store.loadFolder(newDir, recursive: false)
            #expect(newSlice.edits[newA] == editA)
            #expect(newSlice.momentsByFile[newA] == momentsA)
            #expect(newSlice.marks[newA] == .pick)
            #expect(newSlice.enhanceByFile[newA] == enhanceA)
            #expect(newSlice.inheritedDefaults[newA] == inheritedA)
            #expect(newSlice.postNotes[newA] == postNotesA)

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

            await store.checkpointAndClose()
        }
    }

    // MARK: - 2. LibraryStore.importSlice

    @Test func importSlicePersistsAllPerFileTablesFolderDefaultsAndCapabilities() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-import-slice-") { dir in
            let dbURL = dir.appending(path: "project-edits.sqlite")
            let store = LibraryStore(file: dbURL)

            let folder = dir.appending(path: "Shoot").path
            let filePath = "\(folder)/hero.mov"

            let edit = LibrarySnapshot.Edit(
                input: InputProfile.slog3Cine.rawValue,
                look: StockLook.warm.rawValue,
                strength: 0.85,
                stabilisation: StabilisationSettings(enabled: true)
            )
            let moments = LibrarySnapshot.MomentRecord(moments: try Self.makeSampleMoments(label: "Intro"))
            let enhance = Self.makeEnhanceRecord()
            let inherited = LibrarySnapshot.FolderSettings(input: InputProfile.slog3Cine.rawValue)
            let postNotes = PostNotes(caption: "Launch day", altText: "Studio shot")
            let folderDefault = LibrarySnapshot.FolderSettings(
                input: InputProfile.slog3Cine.rawValue,
                auto: AutoMode.auto.rawValue,
                enhance: true
            )

            let slice = LibraryFolderSlice(
                edits: [filePath: edit],
                momentsByFile: [filePath: moments],
                marks: [filePath: .pick],
                enhanceByFile: [filePath: enhance],
                inheritedDefaults: [filePath: inherited],
                postNotes: [filePath: postNotes]
            )

            try await store.importSlice(slice, folderDefaults: [folder: folderDefault])

            let loadedSlice = try await store.loadFolder(folder, recursive: false)
            #expect(loadedSlice.edits[filePath] == edit)
            #expect(loadedSlice.momentsByFile[filePath] == moments)
            #expect(loadedSlice.marks[filePath] == .pick)
            #expect(loadedSlice.enhanceByFile[filePath] == enhance)
            #expect(loadedSlice.inheritedDefaults[filePath] == inherited)
            #expect(loadedSlice.postNotes[filePath] == postNotes)

            let global = try await store.loadGlobalState()
            #expect(global.defaults[LibraryPathKey.normalizedFolderPath(folder)] == folderDefault)
            #expect(global.requiredCapabilities.contains(LibraryCapability.stabilisationV1))

            await store.checkpointAndClose()
        }
    }

    // MARK: - 3. RecentProjectsStore

    @Test func recentProjectsStoreAddDedupCapRemoveClearAndAvailability() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-recents-") { dir in
            let storeFile = dir.appending(path: "recent-projects.json")
            let store = RecentProjectsStore(file: storeFile)

            #expect(await store.load().isEmpty)

            let pkgA = dir.appending(path: "Alpha.luttyproj", directoryHint: .isDirectory)
            let pkgB = dir.appending(path: "Beta.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: pkgA, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: pkgB, withIntermediateDirectories: true)
            let thumbA = pkgA.appending(path: ProjectPackageLayout.thumbnailFileName)
            try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: thumbA, options: .atomic)

            let manifestA = ProjectManifest(name: "Alpha Shoot", kind: .mediaEdit)
            let manifestB = ProjectManifest(name: "Beta Reel", kind: .reel)

            let afterA = try await store.recordOpen(manifest: manifestA, packageURL: pkgA)
            #expect(afterA.count == 1)
            #expect(afterA[0].id == manifestA.id)
            #expect(afterA[0].deliverableSummary == ProjectKind.mediaEdit.deliverableSummary)

            let afterB = try await store.recordOpen(manifest: manifestB, packageURL: pkgB, deliverableSummary: "Custom Summary")
            #expect(afterB.map(\.id) == [manifestB.id, manifestA.id])
            #expect(afterB[0].deliverableSummary == "Custom Summary")

            // Deduplicate by manifest ID (even if package moved to a new path) and move to front.
            let movedA = dir.appending(path: "AlphaMoved.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: pkgA, to: movedA)
            let afterMoveA = try await store.recordOpen(manifest: manifestA, packageURL: movedA)
            #expect(afterMoveA.count == 2)
            #expect(afterMoveA[0].id == manifestA.id)
            #expect(afterMoveA[0].packagePath == LibraryPathKey.normalizedFolderPath(movedA.path))

            // Deduplicate by canonical packagePath (different manifest ID at the same path).
            let replacedB = ProjectManifest(name: "Beta Replaced", kind: .composite)
            let afterReplaceB = try await store.recordOpen(manifest: replacedB, packageURL: pkgB)
            #expect(afterReplaceB.count == 2)
            #expect(afterReplaceB[0].id == replacedB.id)
            #expect(afterReplaceB[0].name == "Beta Replaced")
            #expect(afterReplaceB[1].id == manifestA.id)

            // Verify availability resolution: existing package with thumbnail, deleted package, unmounted volume.
            try FileManager.default.removeItem(at: pkgB)
            let unmountedURL = URL(fileURLWithPath: "/Volumes/LuttyMissingDrive-\(UUID().uuidString)/Archive.luttyproj")
            let manifestOffline = ProjectManifest(name: "Offline Archive", kind: .mediaEdit)
            _ = try await store.recordOpen(manifest: manifestOffline, packageURL: unmountedURL)

            let resolved = await store.resolvedEntries()
            #expect(resolved.count == 3)

            let resolvedOffline = try #require(resolved.first(where: { $0.id == manifestOffline.id }))
            #expect(resolvedOffline.isAvailable == false)
            #expect(resolvedOffline.isUnmountedVolume == true)
            #expect(resolvedOffline.resolvedURL == nil)

            let resolvedMissingB = try #require(resolved.first(where: { $0.id == replacedB.id }))
            #expect(resolvedMissingB.isAvailable == false)
            #expect(resolvedMissingB.isUnmountedVolume == false)
            #expect(resolvedMissingB.resolvedURL == nil)

            let resolvedMovedA = try #require(resolved.first(where: { $0.id == manifestA.id }))
            #expect(resolvedMovedA.isAvailable == true)
            #expect(resolvedMovedA.isUnmountedVolume == false)
            #expect(resolvedMovedA.thumbnailURL != nil)

            // Remove by ID and by path.
            let afterRemoveID = try await store.remove(id: manifestOffline.id)
            #expect(afterRemoveID.count == 2)
            let afterRemovePath = try await store.remove(packagePath: pkgB.path)
            #expect(afterRemovePath.count == 1)
            #expect(afterRemovePath[0].id == manifestA.id)

            // Cap at RecentProjectsStore.maxEntries (24).
            for index in 0..<30 {
                let m = ProjectManifest(name: "Project \(index)", kind: .mediaEdit)
                let url = dir.appending(path: "Project-\(index).luttyproj", directoryHint: .isDirectory)
                _ = try await store.recordOpen(manifest: m, packageURL: url)
            }
            let capped = await store.load()
            #expect(capped.count == RecentProjectsStore.maxEntries)
            #expect(capped.first?.name == "Project 29")
            #expect(capped.last?.name == "Project 6")

            // Clear.
            try await store.clear()
            #expect(await store.load().isEmpty)

            // Corrupt JSON resilience: load returns [] and recordOpen recovers cleanly.
            try Data("{ not valid json".utf8).write(to: storeFile, options: .atomic)
            #expect(await store.load().isEmpty)
            let recovered = try await store.recordOpen(manifest: manifestA, packageURL: movedA)
            #expect(recovered.count == 1)

            // Newer schema version protection: load returns [], writes throw and do not clobber disk bytes.
            let futurePayload = Data("{\"schemaVersion\":99,\"entries\":[{\"future\":true}]}\n".utf8)
            try futurePayload.write(to: storeFile, options: .atomic)
            #expect(await store.load().isEmpty)
            await #expect(throws: LuttyError.self) {
                _ = try await store.recordOpen(manifest: manifestA, packageURL: movedA)
            }
            await #expect(throws: LuttyError.self) {
                try await store.clear()
            }
            let onDiskAfterRefusal = try Data(contentsOf: storeFile)
            #expect(onDiskAfterRefusal == futurePayload)
        }
    }
}
