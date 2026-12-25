import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyTestSupport
import Testing
import LuttyUnify
import LuttyComposite
import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectPackageStoreTests {
    // MARK: - Helpers

    private static func writeTinyPNG(at url: URL, rgba: (UInt8, UInt8, UInt8, UInt8) = (120, 160, 200, 255)) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try ImageTestFixture.writeSolidPNG(to: url, width: 16, height: 12, rgba: rgba)
    }

    // MARK: - Round-trip & Validation

    @Test func createOpenAndRoundTripManifestExportAndSidecars() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-roundtrip") { root in
            let footageDir = root.appending(path: "Footage", directoryHint: .isDirectory)
            let photoURL = footageDir.appending(path: "shot01.png")
            try Self.writeTinyPNG(at: photoURL)

            let packageURL = root.appending(path: "SummerShoot.luttyproj", directoryHint: .isDirectory)
            let createdAt = Date(timeIntervalSince1970: 1_765_000_000)
            let modifiedAt = Date(timeIntervalSince1970: 1_765_000_120)

            let mediaRef = ProjectPathResolver.makeMediaRef(for: photoURL, packageURL: packageURL, roleHint: "hero")
            let folderRef = ProjectPathResolver.makeFolderRef(for: footageDir, packageURL: packageURL, includeSubfolders: true)
            let manifest = ProjectManifest(
                name: "Summer Shoot",
                kind: .mediaEdit,
                createdAt: createdAt,
                modifiedAt: modifiedAt,
                mediaStorageMode: .referenced,
                linkedFolder: folderRef,
                mediaItems: [mediaRef],
                includesExamples: false,
                unknownFields: ["futureFlag": .bool(true), "futureCount": .int(7)]
            )

            var exportConfig = ProjectExportConfiguration.defaultConfiguration(for: .mediaEdit)
            exportConfig.mediaEdit.photoPresetID = "print-300dpi"
            exportConfig.mediaEdit.dpi = 300

            let unifyState = ProjectUnifyState(
                commit: UnifyCommit(files: [photoURL], options: UnifyOptions()),
                canvasFollowsMedia: true
            )
            let compositeProject = CompositeProject(
                name: "Summer Talk",
                sources: [
                    CompositeSource(
                        id: "cam-1",
                        path: photoURL.path,
                        role: .content,
                        label: "Shot 01",
                        isStillImage: true,
                        hasAudio: false
                    ),
                ]
            )
            let recordState = ProjectRecordState(
                layoutID: "presenter",
                streamDisplayPreset: "1080p",
                streamRecordToo: true
            )
            let batchState = ProjectBatchState(
                selectedMediaIDs: [mediaRef.id],
                applyKind: "recipe",
                autoFocusDepth: true
            )

            let created = try await ProjectPackageStore.create(
                at: packageURL,
                manifest: manifest,
                exportConfiguration: exportConfig,
                unifyState: unifyState,
                compositeProject: compositeProject,
                recordState: recordState,
                batchState: batchState
            )
            try ProjectPackageStore.saveThumbnail(Data([0xFF, 0xD8, 0xFF, 0xD9]), in: packageURL)
            await created.libraryStore.checkpointAndClose()

            let opened = try await ProjectPackageStore.open(at: packageURL)

            #expect(opened.manifest.id == manifest.id)
            #expect(opened.manifest.name == "Summer Shoot")
            #expect(opened.manifest.kind == .mediaEdit)
            #expect(opened.manifest.createdAt == createdAt)
            #expect(opened.manifest.modifiedAt == modifiedAt)
            #expect(opened.manifest.unknownFields == ["futureFlag": .bool(true), "futureCount": .int(7)])
            #expect(opened.exportConfiguration == exportConfig)
            #expect(opened.unifyState == unifyState)
            #expect(opened.compositeProject == compositeProject)
            #expect(opened.recordState == recordState)
            #expect(opened.batchState == batchState)
            #expect(opened.resolvedMedia.count == 1)
            #expect(opened.resolvedMedia[0].tier == .siblingRelative)
            #expect(opened.resolvedMedia[0].didRelocate == false)
            #expect(opened.resolvedLinkedFolder?.standardizedFileURL.path == footageDir.standardizedFileURL.path)
            #expect(opened.remappedEditCount == 0)

            let report = await ProjectPackageStore.validate(at: packageURL)
            #expect(report.isValid == true)
            #expect(report.schemaVersion == ProjectManifest.currentSchemaVersion)
            #expect(report.kind == .mediaEdit)
            #expect(report.name == "Summer Shoot")
            #expect(report.mediaCount == 1)
            #expect(report.resolvedCount == 1)
            #expect(report.missingCount == 0)
            #expect(report.issues.isEmpty)
            #expect(report.diskUsageBytes > 0)

            await opened.libraryStore.close()
        }
    }

    // MARK: - Per-Project Isolation

    @Test func projectIsolationKeepsEditsSeparatePerProject() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-isolation") { root in
            let sharedPhoto = root.appending(path: "shared.png")
            try Self.writeTinyPNG(at: sharedPhoto)

            let projectAURL = root.appending(path: "ProjectA.luttyproj", directoryHint: .isDirectory)
            let projectBURL = root.appending(path: "ProjectB.luttyproj", directoryHint: .isDirectory)

            let refA = ProjectPathResolver.makeMediaRef(for: sharedPhoto, packageURL: projectAURL)
            let refB = ProjectPathResolver.makeMediaRef(for: sharedPhoto, packageURL: projectBURL)

            let openedA = try await ProjectPackageStore.create(
                at: projectAURL,
                manifest: ProjectManifest(name: "Project A", kind: .mediaEdit, mediaItems: [refA])
            )
            let openedB = try await ProjectPackageStore.create(
                at: projectBURL,
                manifest: ProjectManifest(name: "Project B", kind: .mediaEdit, mediaItems: [refB])
            )

            var batchA = LibraryMutationBatch()
            batchA.setEdit(LibrarySnapshot.Edit(look: "warm-sunset", strength: 0.8), forFilePath: sharedPhoto.path)
            batchA.setMark(.pick, forFilePath: sharedPhoto.path)
            batchA.setPostNotes(PostNotes(caption: "Warm version", altText: "Sunset"), forFilePath: sharedPhoto.path)
            try await openedA.libraryStore.saveMutations(batchA)
            await openedA.libraryStore.checkpointAndClose()

            var batchB = LibraryMutationBatch()
            batchB.setEdit(LibrarySnapshot.Edit(look: "cool-mono", strength: 0.35), forFilePath: sharedPhoto.path)
            batchB.setMark(.reject, forFilePath: sharedPhoto.path)
            batchB.setPostNotes(PostNotes(caption: "Mono version", altText: "Black and white"), forFilePath: sharedPhoto.path)
            try await openedB.libraryStore.saveMutations(batchB)
            await openedB.libraryStore.checkpointAndClose()

            let reopenedA = try await ProjectPackageStore.open(at: projectAURL)
            let reopenedB = try await ProjectPackageStore.open(at: projectBURL)

            let key = LibraryPathKey.normalizedFilePath(sharedPhoto.path)
            let sliceA = try await reopenedA.libraryStore.loadFiles([key])
            let sliceB = try await reopenedB.libraryStore.loadFiles([key])

            #expect(sliceA.edits[key]?.look == "warm-sunset")
            #expect(sliceA.edits[key]?.strength == 0.8)
            #expect(sliceA.marks[key] == .pick)
            #expect(sliceA.postNotes[key]?.caption == "Warm version")

            #expect(sliceB.edits[key]?.look == "cool-mono")
            #expect(sliceB.edits[key]?.strength == 0.35)
            #expect(sliceB.marks[key] == .reject)
            #expect(sliceB.postNotes[key]?.caption == "Mono version")

            await reopenedA.libraryStore.close()
            await reopenedB.libraryStore.close()
        }
    }

    // MARK: - Moved-Folder Resilience

    @Test func movedFolderResilienceResolvesSiblingRelativeAndRemapsSQLite() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-moved") { root in
            let parentDir = root.appending(path: "Parent", directoryHint: .isDirectory)
            let footageDir = parentDir.appending(path: "Footage", directoryHint: .isDirectory)
            let photoURL = footageDir.appending(path: "a.png")
            try Self.writeTinyPNG(at: photoURL)

            let packageURL = parentDir.appending(path: "Edit.luttyproj", directoryHint: .isDirectory)
            let mediaRef = ProjectPathResolver.makeMediaRef(
                for: photoURL,
                packageURL: packageURL,
                createBookmark: false
            )
            #expect(mediaRef.siblingRelativePath == "Footage/a.png")

            let folderRef = ProjectPathResolver.makeFolderRef(
                for: footageDir,
                packageURL: packageURL,
                createBookmark: false
            )
            let manifest = ProjectManifest(
                name: "Moved Folder Test",
                kind: .mediaEdit,
                linkedFolder: folderRef,
                mediaItems: [mediaRef]
            )

            let created = try await ProjectPackageStore.create(at: packageURL, manifest: manifest)
            var batch = LibraryMutationBatch()
            batch.setEdit(LibrarySnapshot.Edit(look: "kodak-portra", strength: 0.65), forFilePath: photoURL.path)
            batch.setMark(.pick, forFilePath: photoURL.path)
            batch.setPostNotes(PostNotes(caption: "Golden hour"), forFilePath: photoURL.path)
            try await created.libraryStore.saveMutations(batch)
            await created.libraryStore.checkpointAndClose()

            // Move Parent/ -> MovedParent/
            let movedParent = root.appending(path: "MovedParent", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: parentDir, to: movedParent)

            let movedPackageURL = movedParent.appending(path: "Edit.luttyproj", directoryHint: .isDirectory)
            let movedPhotoURL = movedParent.appending(path: "Footage/a.png")

            let opened = try await ProjectPackageStore.open(at: movedPackageURL)
            #expect(opened.resolvedMedia.count == 1)
            #expect(opened.resolvedMedia[0].tier == .siblingRelative)
            #expect(opened.resolvedMedia[0].didRelocate == true)
            #expect(opened.resolvedMedia[0].resolvedURL?.standardizedFileURL.path == movedPhotoURL.standardizedFileURL.path)
            #expect(opened.resolvedLinkedFolder?.standardizedFileURL.path == movedParent.appending(path: "Footage").standardizedFileURL.path)
            #expect(opened.remappedEditCount == 1)

            let newKey = LibraryPathKey.normalizedFilePath(movedPhotoURL.path)
            let oldKey = LibraryPathKey.normalizedFilePath(photoURL.path)
            let slice = try await opened.libraryStore.loadFiles([newKey, oldKey])
            #expect(slice.edits[oldKey] == nil)
            #expect(slice.edits[newKey]?.look == "kodak-portra")
            #expect(slice.edits[newKey]?.strength == 0.65)
            #expect(slice.marks[newKey] == .pick)
            #expect(slice.postNotes[newKey]?.caption == "Golden hour")

            await opened.libraryStore.close()
        }
    }

    // MARK: - Consolidate Media

    @Test func consolidateMediaCopiesIntoPackageAndSurvivesOriginalDeletion() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-consolidate") { root in
            let externalDir = root.appending(path: "External", directoryHint: .isDirectory)
            let photo1 = externalDir.appending(path: "clip.png")
            let subDir = externalDir.appending(path: "Second", directoryHint: .isDirectory)
            let photo2 = subDir.appending(path: "clip.png") // Deliberate basename collision!
            let styleURL = externalDir.appending(path: "MyLook.cube")
            // Used by the Reel and the Composite, but not in the list of files.
            let song = externalDir.appending(path: "song.m4a")
            let screen = externalDir.appending(path: "Take/screen.mov")
            for file in [song, screen] {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("sound".utf8).write(to: file)
            }
            // A link is copied as the file it leads to.
            let linkedTo = externalDir.appending(path: "linked.m4a")
            try FileManager.default.moveItem(at: song, to: linkedTo)
            try FileManager.default.createSymbolicLink(at: song, withDestinationURL: linkedTo)

            try Self.writeTinyPNG(at: photo1, rgba: (200, 80, 60, 255))
            try Self.writeTinyPNG(at: photo2, rgba: (60, 120, 220, 255))
            try "TITLE \"Test\"\nLUT_3D_SIZE 2\n".write(to: styleURL, atomically: true, encoding: .utf8)

            let packageURL = root.appending(path: "Archive.luttyproj", directoryHint: .isDirectory)
            let refs = [
                ProjectPathResolver.makeMediaRef(for: photo1, packageURL: packageURL),
                ProjectPathResolver.makeMediaRef(for: photo2, packageURL: packageURL),
            ]
            let manifest = ProjectManifest(name: "Archive", kind: .mediaEdit, mediaItems: refs)
            let opened = try await ProjectPackageStore.create(at: packageURL, manifest: manifest)

            var batch = LibraryMutationBatch()
            batch.setEdit(LibrarySnapshot.Edit(look: "editorial-film", strength: 0.9), forFilePath: photo1.path)
            try await opened.libraryStore.saveMutations(batch)
            var options = UnifyOptions()
            options.audio.soundtrack = song
            try ProjectPackageStore.saveUnifyState(
                ProjectUnifyState(commit: UnifyCommit(files: [photo1], options: options)), in: packageURL)
            try ProjectPackageStore.saveCompositeProject(CompositeProject(
                name: "Archive", sources: [CompositeSource(id: "screen", path: "screen.mov", role: .screen)],
                sourceSessionDirectory: screen.deletingLastPathComponent().path), in: packageURL)
            try ProjectPackageStore.saveRecordState(ProjectRecordState(attachments: ["background": refs[0]]), in: packageURL)

            // Dry run must not create media/ or styles/ or mutate disk.
            let dryRun = try await ProjectPackageStore.consolidateMedia(
                in: packageURL,
                libraryStore: opened.libraryStore,
                stylePaths: [styleURL],
                includeStyles: true,
                dryRun: true
            )
            #expect(dryRun.dryRun == true)
            #expect(dryRun.copiedMediaCount == 4)
            #expect(dryRun.copiedStyleCount == 1)
            #expect(dryRun.bytesCopied > 0)
            #expect(!FileManager.default.fileExists(atPath: packageURL.appending(path: "media").path))

            // Real consolidation copies both colliding filenames safely and remaps edits.sqlite.
            let result = try await ProjectPackageStore.consolidateMedia(
                in: packageURL,
                libraryStore: opened.libraryStore,
                stylePaths: [styleURL],
                includeStyles: true,
                dryRun: false
            )
            #expect(result.dryRun == false)
            #expect(result.copiedMediaCount == 4)
            #expect(result.copiedStyleCount == 1)
            #expect(result.updatedManifest.mediaStorageMode == .managed)
            #expect(result.updatedManifest.mediaItems[0].packageRelativePath == "media/clip.png")
            #expect(result.updatedManifest.mediaItems[1].packageRelativePath == "media/clip-2.png")
            #expect(FileManager.default.fileExists(atPath: packageURL.appending(path: "styles/MyLook.cube").path))

            await opened.libraryStore.checkpointAndClose()

            // Remove the original external directory completely.
            try FileManager.default.removeItem(at: externalDir)

            let reopened = try await ProjectPackageStore.open(at: packageURL)
            #expect(reopened.resolvedMedia.count == 2)
            #expect(reopened.resolvedMedia.allSatisfy { $0.tier == .packageRelative })
            #expect(reopened.unifyState?.commit.files.map(\.lastPathComponent) == ["clip.png"])
            for path in [reopened.unifyState?.commit.options.audio.soundtrack?.path,
                         reopened.compositeProject?.sources.first?.path] {
                let copied = try #require(path)
                #expect(try Data(contentsOf: URL(fileURLWithPath: copied)) == Data("sound".utf8))
            }

            let consolidatedKey = LibraryPathKey.normalizedFilePath(
                packageURL.appending(path: "media/clip.png").standardizedFileURL.path
            )
            let slice = try await reopened.libraryStore.loadFiles([consolidatedKey])
            #expect(slice.edits[consolidatedKey]?.look == "editorial-film")
            #expect(slice.edits[consolidatedKey]?.strength == 0.9)
            // Nothing leads back to the original, which would be used instead while it is still there.
            let background = try #require(reopened.recordState?.attachments["background"])
            #expect(background.absolutePath == consolidatedKey)
            #expect(background.siblingRelativePath == nil && background.bookmarkData == nil)

            await reopened.libraryStore.close()
        }
    }

    // MARK: - Spawn & Save As

    @Test func spawnReelProjectCopiesEverythingKeptForTheSelectedFiles() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-spawn") { root in
            let mediaDir = root.appending(path: "Shoot", directoryHint: .isDirectory)
            let fileA = mediaDir.appending(path: "a.png")
            let fileB = mediaDir.appending(path: "b.png")
            let fileC = mediaDir.appending(path: "c.png")
            try Self.writeTinyPNG(at: fileA)
            try Self.writeTinyPNG(at: fileB)
            try Self.writeTinyPNG(at: fileC)

            let sourceURL = root.appending(path: "Source.luttyproj", directoryHint: .isDirectory)
            let sourceManifest = ProjectManifest(
                name: "Full Shoot",
                kind: .mediaEdit,
                mediaItems: [fileA, fileB, fileC].map {
                    ProjectPathResolver.makeMediaRef(for: $0, packageURL: sourceURL)
                }
            )
            let source = try await ProjectPackageStore.create(at: sourceURL, manifest: sourceManifest)

            // Everything that is kept for a file, and for the folder it is in.
            let edit = LibrarySnapshot.Edit(look: "look-a", strength: 0.7, stabilisation: StabilisationSettings(enabled: true))
            let moments = LibrarySnapshot.MomentRecord(moments: try .sample())
            let enhance = EnhanceRecord.declining(.audio)
            let inherited = LibrarySnapshot.FolderSettings(input: InputProfile.slog3Cine.rawValue)
            let notes = PostNotes(caption: "Launch day", altText: "Studio shot")
            let folderDefault = LibrarySnapshot.FolderSettings(
                input: InputProfile.slog3Cine.rawValue, auto: AutoMode.auto.rawValue, enhance: true)
            var batch = LibraryMutationBatch()
            batch.setEdit(edit, forFilePath: fileA.path)
            batch.setMoments(moments, forFilePath: fileA.path)
            batch.setMark(.pick, forFilePath: fileA.path)
            batch.setEnhance(enhance, forFilePath: fileA.path)
            batch.setInheritedDefaults(inherited, forFilePath: fileA.path)
            batch.setPostNotes(notes, forFilePath: fileA.path)
            batch.setFolderDefaults(folderDefault, forFolderPath: mediaDir.path)
            batch.merge(.edit("look-b", for: fileB))
            batch.merge(.edit("look-c", for: fileC))
            try await source.libraryStore.saveMutations(batch)

            let reelURL = root.appending(path: "Highlights.luttyproj", directoryHint: .isDirectory)
            let spawned = try await ProjectPackageStore.spawn(
                from: sourceURL,
                sourceLibraryStore: source.libraryStore,
                to: reelURL,
                kind: .reel,
                name: "Highlights Reel",
                selectedURLs: [fileA, fileB]
            )

            #expect(spawned.manifest.kind == .reel)
            #expect(spawned.manifest.name == "Highlights Reel")
            #expect(spawned.manifest.mediaItems.count == 2)
            #expect(spawned.unifyState?.commit.files.map(\.path) == [fileA.libraryKey, fileB.libraryKey])

            let keyA = fileA.libraryKey
            let spawnedSlice = try await spawned.libraryStore.loadFiles([keyA, fileB.libraryKey, fileC.libraryKey])
            #expect(spawnedSlice.edits[keyA] == edit)
            #expect(spawnedSlice.momentsByFile[keyA] == moments)
            #expect(spawnedSlice.marks[keyA] == .pick)
            #expect(spawnedSlice.enhanceByFile[keyA] == enhance)
            #expect(spawnedSlice.inheritedDefaults[keyA] == inherited)
            #expect(spawnedSlice.postNotes[keyA] == notes)
            #expect(spawnedSlice.edits[fileB.libraryKey]?.look == "look-b")
            // Not in the selection.
            #expect(spawnedSlice.edits[fileC.libraryKey] == nil)
            let global = try await spawned.libraryStore.loadGlobalState()
            #expect(global.defaults[LibraryPathKey.normalizedFolderPath(mediaDir.path)] == folderDefault)
            // A version of Lutty without stabilisation must not open it and drop that part of the edit.
            #expect(global.requiredCapabilities.contains(LibraryCapability.stabilisationV1))

            // Also verify Save As clones cleanly with a new ID and excludes lock/WAL files.
            let lock = try ProjectPackageStore.acquireLock(for: reelURL, exclusive: false)
            let copyURL = root.appending(path: "HighlightsCopy.luttyproj", directoryHint: .isDirectory)
            let copied = try await ProjectPackageStore.saveAs(
                from: reelURL,
                sourceLibraryStore: spawned.libraryStore,
                to: copyURL,
                newName: "Highlights Copy"
            )
            lock.release()

            #expect(copied.manifest.id != spawned.manifest.id)
            #expect(copied.manifest.name == "Highlights Copy")
            #expect(!FileManager.default.fileExists(atPath: copyURL.appending(path: ProjectPackageLayout.lockFileName).path))
            let copiedLook = try await copied.libraryStore.look(of: fileA)
            #expect(copiedLook == "look-a")

            await source.libraryStore.close()
            await copied.libraryStore.close()
        }
    }

    // MARK: - Security, Validation & Locking

    @Test func securityAndErrorPaths() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-security") { root in
            // Only paths that stay inside the package are accepted.
            func manifest(naming path: String?, sibling: String? = nil) -> ProjectManifest {
                ProjectManifest(name: "Paths", kind: .mediaEdit, mediaItems: [ProjectMediaRef(
                    packageRelativePath: path, siblingRelativePath: sibling, absolutePath: "/Shoot/Beach.mov")])
            }
            for path in ["../outside.png", "media/../../outside.png", "media/sub/../escape.mov", "/etc/passwd"] {
                #expect(!ProjectPathResolver.isSafePackageRelativePath(path), "\(path)")
                #expect(throws: ProjectError.self, "\(path)") { try manifest(naming: path).validated() }
            }
            for path in ["media/bad\0name.png", "", "."] {
                #expect(!ProjectPathResolver.isSafePackageRelativePath(path), "\(path)")
            }
            #expect(ProjectPathResolver.isSafePackageRelativePath("media/IMG_001.ARW"))
            #expect(throws: Never.self) { try manifest(naming: "media/IMG_001.ARW").validated() }
            // Footage beside the project is outside the package, and allowed to be.
            #expect(throws: Never.self) { try manifest(naming: nil, sibling: "../Shoot/Beach.mov").validated() }

            func refusal(of package: URL) async -> ProjectError? {
                do {
                    let opened = try await ProjectPackageStore.open(at: package)
                    await opened.libraryStore.close()
                    return nil
                } catch { return error as? ProjectError }
            }

            let realPackageURL = root.appending(path: "Valid.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(
                at: realPackageURL,
                manifest: ProjectManifest(name: "Valid", kind: .mediaEdit)
            )
            await opened.libraryStore.checkpointAndClose()

            // Symlink package directory rejected
            let symlinkPackageURL = root.appending(path: "Link.luttyproj")
            try FileManager.default.createSymbolicLink(at: symlinkPackageURL, withDestinationURL: realPackageURL)
            let linkedPackage = await refusal(of: symlinkPackageURL)
            #expect(linkedPackage == .symlinkRejected(symlinkPackageURL.standardizedFileURL.path))

            // Symlink project.json inside package rejected via O_NOFOLLOW
            let symlinkManifestPackageURL = root.appending(path: "LinkManifest.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: symlinkManifestPackageURL, withIntermediateDirectories: true)
            let linkedManifest = symlinkManifestPackageURL.appending(path: ProjectPackageLayout.manifestFileName)
            try FileManager.default.createSymbolicLink(
                at: linkedManifest,
                withDestinationURL: realPackageURL.appending(path: ProjectPackageLayout.manifestFileName)
            )
            let linkedFile = await refusal(of: symlinkManifestPackageURL)
            #expect(linkedFile == .symlinkRejected(linkedManifest.standardizedFileURL.path))

            // Symlink escape inside media/ rejected by resolver and validator
            let outsideSecret = root.appending(path: "outside.png")
            try Self.writeTinyPNG(at: outsideSecret)
            let mediaDir = realPackageURL.appending(path: ProjectPackageLayout.mediaDirectoryName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
            let escapingLink = mediaDir.appending(path: "escape.png")
            try FileManager.default.createSymbolicLink(at: escapingLink, withDestinationURL: outsideSecret)

            let escapingRef = ProjectMediaRef(
                packageRelativePath: "media/escape.png",
                absolutePath: escapingLink.standardizedFileURL.path
            )
            let resolvedEscape = ProjectPathResolver.resolve(
                mediaRef: escapingRef,
                packageURL: realPackageURL,
                checkSymlinkEscape: true
            )
            #expect(resolvedEscape.tier == .missing)
            #expect(resolvedEscape.resolvedURL == nil)

            var manifestWithEscape = opened.manifest
            manifestWithEscape.mediaItems = [escapingRef]
            try ProjectPackageStore.saveManifest(manifestWithEscape, in: realPackageURL)
            let escapeReport = await ProjectPackageStore.validate(at: realPackageURL)
            #expect(escapeReport.isValid == false)
            #expect(escapeReport.issues.contains(where: { $0.localizedCaseInsensitiveContains("symbolic link") }))

            // Restore clean manifest before lock test
            try ProjectPackageStore.saveManifest(opened.manifest, in: realPackageURL)

            // Only one copy of Lutty can have a project open for editing.
            let lockHandle = try ProjectPackageStore.acquireLock(for: realPackageURL, exclusive: true, timeout: .milliseconds(50))
            #expect(ProjectPackageStore.isLockedExclusively(at: realPackageURL) == true)
            #expect(throws: ProjectError.projectLocked(realPackageURL.lastPathComponent)) {
                _ = try ProjectPackageStore.acquireLock(for: realPackageURL, exclusive: true, timeout: .milliseconds(30))
            }
            lockHandle.release()
            #expect(ProjectPackageStore.isLockedExclusively(at: realPackageURL) == false)

            // The same project with one thing changed in its file.
            func refusal(changing key: String, to value: Any) async throws -> ProjectError? {
                let package = root.appending(path: "Changed-\(UUID().uuidString).luttyproj", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
                let saved = try Data(contentsOf: realPackageURL.appending(path: ProjectPackageLayout.manifestFileName))
                var object = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
                object[key] = value
                try JSONSerialization.data(withJSONObject: object)
                    .write(to: package.appending(path: ProjectPackageLayout.manifestFileName))
                return await refusal(of: package)
            }
            let unchanged = try await refusal(changing: "name", to: "Renamed")
            #expect(unchanged == nil)
            let newer = try await refusal(changing: "schemaVersion", to: 99)
            #expect(newer == .unsupportedSchemaVersion(found: 99, maxSupported: ProjectManifest.currentSchemaVersion))
            let capable = try await refusal(changing: "requiredCapabilities", to: ["project.v1", "future.feature.v9"])
            #expect(capable == .unsupportedCapabilities(["future.feature.v9"]))
            let escaping = try await refusal(changing: "mediaItems", to: [[
                "id": UUID().uuidString, "packageRelativePath": "../outside.png",
                "absolutePath": outsideSecret.path, "addedAt": "2026-12-07T09:00:00Z",
            ]])
            guard case .invalidPackage = escaping else {
                Issue.record("Expected the path to be refused, got \(String(describing: escaping)).")
                return
            }
        }
    }

    // MARK: - Scratch Lifecycle

    @Test func scratchProjectLifecycle() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-scratch") { root in
            let scratchRoot = root.appending(path: "Scratch", directoryHint: .isDirectory)
            let photoURL = root.appending(path: "sample.png")
            try Self.writeTinyPNG(at: photoURL)

            // Untouched scratch project should not show up as recoverable.
            let untouched = try await ScratchProjectManager.createScratch(kind: .mediaEdit, root: scratchRoot)
            await untouched.libraryStore.checkpointAndClose()
            #expect(ScratchProjectManager.discoverRecoverableScratchProjects(in: scratchRoot).isEmpty)
            // It stays while it is the open project, and is cleared once another one took its place.
            let isOpen = await ScratchProjectManager.settleNewScratch(
                at: untouched.packageURL, openProject: untouched.packageURL, root: scratchRoot)
            #expect(isOpen && FileManager.default.fileExists(atPath: untouched.packageURL.path))
            let isStillOpen = await ScratchProjectManager.settleNewScratch(
                at: untouched.packageURL, openProject: root.appending(path: "Other.luttyproj"), root: scratchRoot)
            #expect(!isStillOpen && !FileManager.default.fileExists(atPath: untouched.packageURL.path))

            // Mutated scratch project 1 (older)
            var scratch1 = try await ScratchProjectManager.createScratch(
                kind: .reel,
                name: "Draft Reel",
                root: scratchRoot
            )
            scratch1.manifest.mediaItems = [ProjectPathResolver.makeMediaRef(for: photoURL, packageURL: scratch1.packageURL)]
            scratch1.manifest.modifiedAt = Date(timeIntervalSince1970: 1_765_001_000)
            try ProjectPackageStore.saveManifest(scratch1.manifest, in: scratch1.packageURL)

            try await scratch1.libraryStore.saveMutations(.edit("scratch-grade", for: photoURL))

            // While locked exclusively, discovery must ignore scratch1.
            let activeLock = try ProjectPackageStore.acquireLock(for: scratch1.packageURL, exclusive: true)
            #expect(ScratchProjectManager.discoverRecoverableScratchProjects(in: scratchRoot).isEmpty)
            activeLock.release()

            // Mutated scratch project 2 (newer)
            var scratch2 = try await ScratchProjectManager.createScratch(
                kind: .composite,
                name: "Draft Talk",
                root: scratchRoot
            )
            scratch2.manifest.mediaItems = [ProjectPathResolver.makeMediaRef(for: photoURL, packageURL: scratch2.packageURL)]
            scratch2.manifest.modifiedAt = Date(timeIntervalSince1970: 1_765_002_000)
            try ProjectPackageStore.saveManifest(scratch2.manifest, in: scratch2.packageURL)

            let discovered = ScratchProjectManager.discoverRecoverableScratchProjects(in: scratchRoot)
            #expect(discovered.count == 2)
            #expect(discovered[0].id == scratch2.manifest.id)
            #expect(discovered[0].name == "Draft Talk")
            #expect(discovered[1].id == scratch1.manifest.id)
            #expect(discovered[1].name == "Draft Reel")
            #expect(discovered[1].mediaCount == 1)

            // Promote scratch1 to a named project
            let promotedURL = root.appending(path: "FinalReel.luttyproj", directoryHint: .isDirectory)
            let promoted = try await ScratchProjectManager.promoteScratch(
                at: scratch1.packageURL,
                libraryStore: scratch1.libraryStore,
                to: promotedURL,
                newName: "Final Reel"
            )
            #expect(promoted.manifest.name == "Final Reel")
            #expect(!FileManager.default.fileExists(atPath: scratch1.packageURL.path))
            let promotedLook = try await promoted.libraryStore.look(of: photoURL)
            #expect(promotedLook == "scratch-grade")

            // Discarding says whether the project is gone: not while it is in use, and never outside the unsaved folder.
            let otherLock = try ProjectPackageStore.acquireLock(for: scratch2.packageURL, exclusive: true)
            let whileInUse = await ScratchProjectManager.discardScratch(
                at: scratch2.packageURL, libraryStore: nil, root: scratchRoot)
            #expect(!whileInUse && FileManager.default.fileExists(atPath: scratch2.packageURL.path))
            otherLock.release()
            let afterwards = await ScratchProjectManager.discardScratch(
                at: scratch2.packageURL,
                libraryStore: scratch2.libraryStore,
                root: scratchRoot
            )
            #expect(afterwards && !FileManager.default.fileExists(atPath: scratch2.packageURL.path))

            await ScratchProjectManager.discardScratch(
                at: promotedURL,
                libraryStore: promoted.libraryStore,
                root: scratchRoot
            )
            #expect(FileManager.default.fileExists(atPath: promotedURL.path))
            await promoted.libraryStore.close()
        }
    }
}
