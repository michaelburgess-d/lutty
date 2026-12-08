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

    private static func touchRegularFile(at url: URL, contents: Data = Data("lutty-test".utf8)) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, options: .atomic)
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

    // MARK: - 4. LegacyLibraryImporter — Folder Discovery & Non-Destructive Import

    @Test func legacyFolderDiscoveryAndImportIsNonDestructive() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-legacy-folder-") { dir in
            let absentDB = dir.appending(path: "absent-library.sqlite")
            let absentStore = LibraryStore(file: absentDB)
            let targetFolder = dir.appending(path: "Trip", directoryHint: .isDirectory)
            let subFolder = targetFolder.appending(path: "Day2", directoryHint: .isDirectory)
            let otherFolder = dir.appending(path: "Other", directoryHint: .isDirectory)

            // Absent legacy DB returns nil / empty and never creates the legacy file.
            #expect(await LegacyLibraryImporter.discoverLegacyEdits(forFolder: targetFolder, recursive: true, in: absentStore) == nil)
            #expect(await LegacyLibraryImporter.discoverLegacyCompositeProjects(in: absentStore).isEmpty)
            let absentResult = try await LegacyLibraryImporter.importFolderEdits(
                forFolder: targetFolder,
                recursive: true,
                from: absentStore,
                into: LibraryStore(file: dir.appending(path: "unused-target.sqlite"))
            )
            #expect(absentResult == LegacyImportResult(importedFileCount: 0, importedFolderDefaultsCount: 0))
            #expect(!FileManager.default.fileExists(atPath: absentDB.path))

            // Populate a real legacy library database.
            let legacyDB = dir.appending(path: "legacy-library.sqlite")
            let legacyStore = LibraryStore(file: legacyDB)

            let file1 = targetFolder.appending(path: "IMG_001.JPG").path
            let file2 = targetFolder.appending(path: "CLIP_002.MOV").path
            let subFile = subFolder.appending(path: "IMG_003.JPG").path
            let otherFile = otherFolder.appending(path: "UNRELATED.JPG").path

            let edit1 = LibrarySnapshot.Edit(input: InputProfile.display.rawValue, look: StockLook.warm.rawValue, strength: 0.7)
            let moments2 = LibrarySnapshot.MomentRecord(moments: try Self.makeSampleMoments(label: "Wave"))
            let notes1 = PostNotes(caption: "Beach", altText: "Ocean view")
            let subEdit = LibrarySnapshot.Edit(input: InputProfile.slog3Cine.rawValue, look: StockLook.cool.rawValue, strength: 0.5)
            let otherEdit = LibrarySnapshot.Edit(input: InputProfile.display.rawValue, look: StockLook.warm.rawValue, strength: 0.2)
            let rootDefaults = LibrarySnapshot.FolderSettings(input: InputProfile.display.rawValue, auto: AutoMode.auto.rawValue)
            let subDefaults = LibrarySnapshot.FolderSettings(input: InputProfile.slog3Cine.rawValue)

            var batch = LibraryMutationBatch()
            batch.setEdit(edit1, forFilePath: file1)
            batch.setMark(.pick, forFilePath: file1)
            batch.setPostNotes(notes1, forFilePath: file1)
            batch.setMoments(moments2, forFilePath: file2)
            batch.setEdit(subEdit, forFilePath: subFile)
            batch.setEdit(otherEdit, forFilePath: otherFile)
            batch.setFolderDefaults(rootDefaults, forFolderPath: targetFolder.path)
            batch.setFolderDefaults(subDefaults, forFolderPath: subFolder.path)
            try await legacyStore.saveMutations(batch)

            let legacySnapshotBefore = try await legacyStore.loadSnapshot()

            // Non-recursive discovery sees file1 + file2 (distinct = 2) and root folder defaults.
            let shallow = try #require(
                await LegacyLibraryImporter.discoverLegacyEdits(forFolder: targetFolder, recursive: false, in: legacyStore)
            )
            #expect(shallow.editedFileCount == 1)
            #expect(shallow.markedFileCount == 1)
            #expect(shallow.momentFileCount == 1)
            #expect(shallow.postNoteFileCount == 1)
            #expect(shallow.hasFolderDefaults == true)
            #expect(shallow.totalAffectedFiles == 2)

            // Recursive discovery includes subFile too (distinct = 3).
            let deep = try #require(
                await LegacyLibraryImporter.discoverLegacyEdits(forFolder: targetFolder, recursive: true, in: legacyStore)
            )
            #expect(deep.editedFileCount == 2)
            #expect(deep.totalAffectedFiles == 3)

            // Import recursively into a project-scoped target store.
            let projectStore = LibraryStore(file: dir.appending(path: "project-edits.sqlite"))
            let result = try await LegacyLibraryImporter.importFolderEdits(
                forFolder: targetFolder,
                recursive: true,
                from: legacyStore,
                into: projectStore
            )
            #expect(result == LegacyImportResult(importedFileCount: 3, importedFolderDefaultsCount: 2))

            let importedSlice = try await projectStore.loadFolder(targetFolder.path, recursive: true)
            #expect(importedSlice.edits[LibraryPathKey.normalizedFilePath(file1)] == edit1)
            #expect(importedSlice.marks[LibraryPathKey.normalizedFilePath(file1)] == .pick)
            #expect(importedSlice.postNotes[LibraryPathKey.normalizedFilePath(file1)] == notes1)
            #expect(importedSlice.momentsByFile[LibraryPathKey.normalizedFilePath(file2)] == moments2)
            #expect(importedSlice.edits[LibraryPathKey.normalizedFilePath(subFile)] == subEdit)
            #expect(importedSlice.edits[LibraryPathKey.normalizedFilePath(otherFile)] == nil)

            let importedGlobal = try await projectStore.loadGlobalState()
            #expect(importedGlobal.defaults[LibraryPathKey.normalizedFolderPath(targetFolder.path)] == rootDefaults)
            #expect(importedGlobal.defaults[LibraryPathKey.normalizedFolderPath(subFolder.path)] == subDefaults)

            // Source legacy DB must remain completely untouched.
            let legacySnapshotAfter = try await legacyStore.loadSnapshot()
            #expect(legacySnapshotAfter == legacySnapshotBefore)

            await projectStore.checkpointAndClose()
            await legacyStore.checkpointAndClose()
        }
    }

    // MARK: - 5. LegacyLibraryImporter — CompositeProject & .composite.json

    @Test func legacyCompositeProjectAndJSONImportCreatesPackageWithPerSourceEdits() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-legacy-composite-") { dir in
            let mediaDir = dir.appending(path: "Media", directoryHint: .isDirectory)
            let cameraURL = mediaDir.appending(path: "camera.mov")
            let screenURL = mediaDir.appending(path: "screen.mov")
            try Self.touchRegularFile(at: cameraURL)
            try Self.touchRegularFile(at: screenURL)

            let legacyStore = LibraryStore(file: dir.appending(path: "legacy.sqlite"))
            let cameraEdit = LibrarySnapshot.Edit(
                input: InputProfile.slog3Cine.rawValue,
                look: StockLook.warm.rawValue,
                strength: 0.8
            )

            let legacyComposite = CompositeProject(
                name: "Keynote Talk",
                sources: [
                    CompositeSource(id: "cam-1", path: cameraURL.path, role: .camera, hasAudio: true),
                    CompositeSource(id: "scr-1", path: screenURL.path, role: .screen),
                ],
                scenes: [
                    CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr-1", cameraSourceID: "cam-1"),
                ]
            )

            var seed = LibraryMutationBatch()
            seed.setEdit(cameraEdit, forFilePath: cameraURL.path)
            seed.setMark(.pick, forFilePath: screenURL.path)
            seed.compositeProjects = [legacyComposite]
            try await legacyStore.saveMutations(seed)
            let legacyBefore = try await legacyStore.loadSnapshot()

            // Discover and import from legacy library.sqlite.
            let discovered = await LegacyLibraryImporter.discoverLegacyCompositeProjects(in: legacyStore)
            #expect(discovered.count == 1)
            #expect(discovered[0].name == "Keynote Talk")

            let packageURL = dir.appending(path: "Keynote Talk.luttyproj", directoryHint: .isDirectory)
            let opened = try await LegacyLibraryImporter.importLegacyCompositeProject(
                discovered[0],
                to: packageURL,
                legacyStore: legacyStore
            )
            #expect(opened.manifest.kind == .composite)
            #expect(opened.manifest.name == "Keynote Talk")
            #expect(opened.manifest.mediaItems.count == 2)
            #expect(opened.compositeProject?.sources.count == 2)

            let projectSlice = try await opened.libraryStore.loadFiles([cameraURL.path, screenURL.path])
            #expect(projectSlice.edits[LibraryPathKey.normalizedFilePath(cameraURL.path)] == cameraEdit)
            #expect(projectSlice.marks[LibraryPathKey.normalizedFilePath(screenURL.path)] == .pick)
            await opened.libraryStore.checkpointAndClose()

            // Import from standalone .composite.json with relative source path.
            let jsonURL = dir.appending(path: "Standalone.composite.json")
            let relativeComposite = CompositeProject(
                name: "Standalone Demo",
                sources: [
                    CompositeSource(id: "cam-1", path: "Media/camera.mov", role: .camera, hasAudio: true),
                ],
                scenes: [
                    CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "camera", cameraSourceID: "cam-1"),
                ]
            )
            try relativeComposite.save(to: jsonURL)

            let jsonPackageURL = dir.appending(path: "Standalone Demo.luttyproj", directoryHint: .isDirectory)
            let openedFromJSON = try await LegacyLibraryImporter.importLegacyCompositeJSON(
                from: jsonURL,
                to: jsonPackageURL,
                legacyStore: legacyStore
            )
            #expect(openedFromJSON.manifest.kind == .composite)
            #expect(openedFromJSON.manifest.name == "Standalone Demo")
            #expect(openedFromJSON.manifest.mediaItems.count == 1)
            #expect(openedFromJSON.compositeProject?.sources.first?.path == LibraryPathKey.normalizedFilePath(cameraURL.path))

            let jsonProjectSlice = try await openedFromJSON.libraryStore.loadFiles([cameraURL.path])
            #expect(jsonProjectSlice.edits[LibraryPathKey.normalizedFilePath(cameraURL.path)] == cameraEdit)
            await openedFromJSON.libraryStore.checkpointAndClose()

            // Legacy DB untouched.
            #expect(try await legacyStore.loadSnapshot() == legacyBefore)
            await legacyStore.checkpointAndClose()
        }
    }

    // MARK: - 6. LegacyLibraryImporter — Unify Recipe Folder

    @Test func legacyUnifyRecipeFolderImportCreatesReelPackageWithLegacyEdits() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-legacy-unify-") { dir in
            let clipsDir = dir.appending(path: "Clips", directoryHint: .isDirectory)
            let clip1 = clipsDir.appending(path: "shot1.mov")
            let clip2 = clipsDir.appending(path: "shot2.jpg")
            try Self.touchRegularFile(at: clip1)
            try Self.touchRegularFile(at: clip2)

            let recipeDir = dir.appending(path: "SummerReelRecipe", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: recipeDir, withIntermediateDirectories: true)

            var options = UnifyOptions(style: .cinematic)
            options.title = UnifyCard(title: "Summer Highlights")
            let commit = UnifyCommit(files: [clip1, clip2], options: options)
            try commit.write(to: recipeDir)

            let legacyStore = LibraryStore(file: dir.appending(path: "legacy.sqlite"))
            let edit1 = LibrarySnapshot.Edit(
                input: InputProfile.display.rawValue,
                look: StockLook.warm.rawValue,
                strength: 0.65
            )
            let notes2 = PostNotes(caption: "Closing frame", altText: "Sunset silhouette")
            var seed = LibraryMutationBatch()
            seed.setEdit(edit1, forFilePath: clip1.path)
            seed.setPostNotes(notes2, forFilePath: clip2.path)
            try await legacyStore.saveMutations(seed)
            let legacyBefore = try await legacyStore.loadSnapshot()

            let packageURL = dir.appending(path: "Summer Highlights.luttyproj", directoryHint: .isDirectory)
            let opened = try await LegacyLibraryImporter.importLegacyUnifyRecipeFolder(
                from: recipeDir,
                to: packageURL,
                legacyStore: legacyStore
            )
            #expect(opened.manifest.kind == .reel)
            #expect(opened.manifest.name == "Summer Highlights")
            #expect(opened.manifest.mediaItems.count == 2)
            #expect(opened.unifyState?.commit == commit)

            let importedSlice = try await opened.libraryStore.loadFiles([clip1.path, clip2.path])
            #expect(importedSlice.edits[LibraryPathKey.normalizedFilePath(clip1.path)] == edit1)
            #expect(importedSlice.postNotes[LibraryPathKey.normalizedFilePath(clip2.path)] == notes2)

            await opened.libraryStore.checkpointAndClose()
            #expect(try await legacyStore.loadSnapshot() == legacyBefore)
            await legacyStore.checkpointAndClose()
        }
    }
}
