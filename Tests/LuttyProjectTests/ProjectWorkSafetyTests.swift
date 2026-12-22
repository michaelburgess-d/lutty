import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyTestSupport
import LuttyUnify
import Testing

/// Saving, copying, moving and closing a project never loses something a person made.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectWorkSafetyTests {
    private struct DiskFull: Error {}

    private static func key(_ url: URL) -> String { LibraryPathKey.normalizedFilePath(url.path) }

    /// Nothing here decodes, so a few bytes stand in for media.
    private static func writeFile(_ url: URL, _ text: String = "media") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func edit(_ look: String, for url: URL) -> LibraryMutationBatch {
        var batch = LibraryMutationBatch()
        batch.setEdit(LibrarySnapshot.Edit(look: look, strength: 0.5), forFilePath: url.path)
        return batch
    }

    private static func look(of url: URL, in store: LibraryStore) async throws -> String? {
        try await store.loadFiles([key(url)]).edits[key(url)]?.look
    }

    // MARK: - Missing and loading files

    @Test func missingAndLoadingFilesStayInTheProject() {
        let refs = ["a", "gone", "b", "late"].map {
            ProjectMediaRef(absolutePath: "/shoot/\($0).png", bookmarkData: Data($0.utf8))
        }
        let resolved = refs.map { ref in
            let isMissing = ref.absolutePath == "/shoot/gone.png"
            return ResolvedMediaRef(
                ref: ref, resolvedURL: isMissing ? nil : URL(fileURLWithPath: ref.absolutePath),
                tier: isMissing ? .missing : .absolute, didRelocate: false, updatedRef: ref)
        }
        func saved(_ state: UnresolvedProjectMedia, tray: [String]) -> [ProjectMediaRef] {
            UnresolvedProjectMedia.list(
                existing: refs, present: tray.map { URL(fileURLWithPath: "/shoot/\($0).png") },
                isKept: { state.keeps($0) }, makeRef: { ProjectMediaRef(absolutePath: $0.path) })
        }

        var state = UnresolvedProjectMedia(resolved: resolved, folder: URL(fileURLWithPath: "/shoot"))
        #expect(state.isLoading)
        #expect(state.missingURLs == [URL(fileURLWithPath: "/shoot/gone.png")])
        // Saved while the folder is still being scanned: nothing is dropped, and every bookmark survives.
        #expect(saved(state, tray: []) == refs)

        state.finishLoading(present: ["a", "b"].map { URL(fileURLWithPath: "/shoot/\($0).png") })
        #expect(!state.isLoading)
        #expect(saved(state, tray: ["a", "b"]) == refs)
        // The tray decides the order; a missing file follows the one it came after.
        #expect(saved(state, tray: ["b", "a"]) == [refs[2], refs[3], refs[0], refs[1]])

        // Back in the tray, it isn't missing any more: listed as both, Remove would delete the edits of a file that is there.
        var returned = state
        returned.found([URL(fileURLWithPath: "/shoot/gone.png"), URL(fileURLWithPath: "/shoot/a.png")])
        #expect(returned.missingURLs == [URL(fileURLWithPath: "/shoot/late.png")])

        // Removing it, or relinking it, is what takes it out.
        state.forget(URL(fileURLWithPath: "/shoot/gone.png"))
        #expect(saved(state, tray: ["a", "b"]) == [refs[0], refs[2], refs[3]])
    }

    @Test func openingAnotherFolderStopsWaitingForTheFirst() {
        let ref = ProjectMediaRef(absolutePath: "/shoot/a.png")
        let gone = ProjectMediaRef(absolutePath: "/shoot/gone.png")
        var state = UnresolvedProjectMedia(resolved: [
            ResolvedMediaRef(ref: ref, resolvedURL: URL(fileURLWithPath: "/shoot/a.png"), tier: .absolute,
                             didRelocate: false, updatedRef: ref),
            ResolvedMediaRef(ref: gone, resolvedURL: nil, tier: .missing, didRelocate: false, updatedRef: gone),
        ], folder: URL(fileURLWithPath: "/shoot"))
        state.folderOpened(URL(fileURLWithPath: "/shoot"))
        #expect(state.isLoading)
        state.folderOpened(URL(fileURLWithPath: "/other"))
        #expect(!state.isLoading)
        #expect(!state.keeps("/shoot/a.png"))
        #expect(state.keeps("/shoot/gone.png"))
    }

    @Test func scanningTheFolderAgainKeepsFilesFromElsewhere() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let folder = url("/shoot")
        let fromFolder = url("/shoot/a.png")
        let fromSubfolder = url("/shoot/day 2/b.png")
        let picked = url("/shoot/day 3/picked.png")
        let elsewhere = url("/music/cover.png")
        let deleted = url("/shoot/deleted.png")
        func kept(_ tray: [URL], found: Set<URL>, recursive: Bool) -> [URL] {
            LinkedFolderMedia.looseFiles(
                in: tray, foundBefore: found, folder: folder, recursive: recursive, exists: { $0 != deleted })
        }

        // Include Subfolders is turned off: what only that scan found goes, what the person added stays, in order.
        let tray = [fromFolder, fromSubfolder, elsewhere, picked]
        #expect(kept(tray, found: [fromFolder, fromSubfolder], recursive: false) == [elsewhere, picked])
        #expect(kept(tray, found: [fromFolder, fromSubfolder], recursive: true) == [elsewhere, picked])
        // A file deleted from the folder goes, even when it was added after the last scan.
        #expect(kept([elsewhere, deleted], found: [], recursive: false) == [elsewhere])
        #expect(kept([elsewhere, elsewhere], found: [], recursive: false) == [elsewhere])
    }

    @Test func openingAnotherFolderKeepsFilesAddedOneByOne() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let fromFolder = url("/shoot/a.png")
        let picked = url("/shoot/picked.png")
        let arrived = url("/shoot/arrived.png")
        let subfolder = url("/shoot/day 2/b.png")
        let elsewhere = url("/music/cover.png")
        let example = url("/Lutty.app/Samples/lavender.mov")
        let tray = [fromFolder, picked, example, arrived, subfolder, elsewhere, elsewhere]
        func kept(_ added: Set<URL>, found: Set<URL>, previous: URL?, recursive: Bool = false) -> [URL] {
            LinkedFolderMedia.filesToKeep(in: tray, addedIndividually: added, foundBefore: found, previous: previous,
                                          recursive: recursive, examples: [example])
        }

        // The person added `picked` before opening the folder it is in, and an example, which makes way.
        #expect(kept([picked, example], found: [fromFolder, picked], previous: url("/shoot"))
                == [picked, subfolder, elsewhere])
        #expect(kept([picked], found: [fromFolder, picked, subfolder], previous: url("/shoot"), recursive: true)
                == [picked, elsewhere])
        // A second folder chosen before the project's own was read: what is in reach of that one belongs to it.
        #expect(kept([picked], found: [], previous: url("/shoot"), recursive: true) == [picked, elsewhere])
        // Without a folder, every file was added some other way.
        #expect(kept([], found: [], previous: nil) == [fromFolder, picked, arrived, subfolder, elsewhere])
    }

    @Test func removedFilesStayRemovedAndKeepTheirEdits() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-removed-media") { root in
            let shoot = root.appending(path: "Shoot", directoryHint: .isDirectory)
            let kept = shoot.appending(path: "kept.png")
            let removed = shoot.appending(path: "removed.png")
            for file in [kept, removed] { try Self.writeFile(file) }
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            var ref = ProjectPathResolver.makeMediaRef(for: kept, packageURL: package, createBookmark: false)
            ref.addedIndividually = true
            let inside = package.appending(path: "media/inside.png")
            let made = try await ProjectPackageStore.create(at: package, manifest: ProjectManifest(
                name: "Project", kind: .mediaEdit,
                linkedFolder: ProjectPathResolver.makeFolderRef(for: shoot, packageURL: package, includeSubfolders: false),
                mediaItems: [ref],
                // One that is back in the project, and one listed twice, are tidied away.
                removedMedia: [
                    .init(path: removed.path, addedIndividually: true), .init(path: kept.path),
                    .init(path: removed.path), .init(path: inside.path),
                ]))
            try await made.libraryStore.saveMutations(Self.edit("kept", for: removed))
            await made.libraryStore.checkpointAndClose()

            let opened = try await ProjectPackageStore.open(at: package)
            #expect(opened.manifest.removedMedia == [
                .init(path: removed.path, addedIndividually: true), .init(path: inside.path),
            ])
            #expect(opened.manifest.mediaItems.map(\.addedIndividually) == [true])
            #expect(try await Self.look(of: removed, in: opened.libraryStore) == "kept")

            // Removed while Save As was copying the project.
            var copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: opened.libraryStore,
                to: root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory))
            var live = opened.sidecars
            live.manifest.mediaItems = []
            live.manifest.removedMedia.append(.init(path: kept.path))
            _ = try copy.carry(live, edits: LibraryMutationBatch())
            let insideCopy = copy.packageURL.appending(path: "media/inside.png")
            #expect(copy.manifest.removedMedia.map(\.path) == [Self.key(removed), Self.key(insideCopy), Self.key(kept)])
            await copy.libraryStore.close()
            await opened.libraryStore.checkpointAndClose()

            // The project and its folder are moved together: what was removed is still removed.
            let elsewhere = root.appending(path: "Elsewhere", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            for name in ["Shoot", "Project.luttyproj"] {
                try FileManager.default.moveItem(at: root.appending(path: name), to: elsewhere.appending(path: name))
            }
            let moved = try await ProjectPackageStore.open(at: elsewhere.appending(path: "Project.luttyproj"))
            #expect(moved.manifest.removedMedia == [
                .init(path: elsewhere.appending(path: "Shoot/removed.png").path, addedIndividually: true),
                .init(path: elsewhere.appending(path: "Project.luttyproj/media/inside.png").path),
            ])
            await moved.libraryStore.close()
        }
    }

    @Test func aFileInUseIsNotRemoved() {
        let files = ["/shoot/a.mov", "/shoot/b.mov"].map { URL(fileURLWithPath: $0) }
        #expect(RemovedProjectMedia.problem(removing: files) == nil)
        #expect(RemovedProjectMedia.problem(removing: [files[0]], reel: [files[1]], composite: [files[1]]) == nil)
        #expect(RemovedProjectMedia.problem(removing: files, reel: [files[1], files[1]])
                == "b.mov is in the Reel. Take it out there first.")
        #expect(RemovedProjectMedia.problem(removing: files, composite: files)
                == "2 of these files are in the Composite. Take them out there first.")
    }

    /// Reading the folder alone misses the edits of a file that isn't in it, so a scan asks for those by name.
    @Test func scanningAFolderKeepsTheEditsOfLooseFiles() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-loose-edits") { root in
            let folder = root.appending(path: "Shoot", directoryHint: .isDirectory)
            let loose = root.appending(path: "Other/loose.png")
            let store = LibraryStore(file: root.appending(path: "edits.sqlite"))
            try await store.saveMutations(Self.edit("kept", for: loose))
            let alone = try await store.loadFolder(folder.path, recursive: true)
            #expect(alone.edits.isEmpty)
            let slice = try await store.loadFolder(folder.path, recursive: true, keeping: [loose.path])
            #expect(slice.edits[Self.key(loose)]?.look == "kept")
            await store.close()
        }
    }

    // MARK: - Moved projects

    /// A saved project whose clip, soundtrack, take and composite source are all inside the package.
    private static func makePackagedProject(at package: URL) async throws {
        let clip = package.appending(path: "media/clip.mov")
        let song = package.appending(path: "media/song.m4a")
        let take = package.appending(path: "takes/Take 1", directoryHint: .isDirectory)
        let manifest = ProjectManifest(name: "Packed", kind: .reel, mediaItems: [
            ProjectMediaRef(packageRelativePath: "media/clip.mov", absolutePath: key(clip)),
            ProjectMediaRef(packageRelativePath: "media/lost.mov",
                            absolutePath: key(package.appending(path: "media/lost.mov"))),
        ])
        let opened = try await ProjectPackageStore.create(at: package, manifest: manifest)
        try writeFile(clip)
        try writeFile(song)
        try writeFile(take.appending(path: "camera.mov"))
        try await opened.libraryStore.saveMutations(edit("film", for: clip))

        var options = UnifyOptions()
        options.audio.soundtrack = song
        try ProjectPackageStore.saveUnifyState(
            ProjectUnifyState(commit: UnifyCommit(files: [clip], options: options)), in: package)
        try ProjectPackageStore.saveCompositeProject(CompositeProject(
            name: "Packed",
            sources: [CompositeSource(id: "camera", path: take.appending(path: "camera.mov").path, role: .camera)],
            sourceSessionDirectory: take.path), in: package)
        try ProjectPackageStore.saveRecordState(ProjectRecordState(takes: [
            ProjectTakeRef(id: "1", name: "Take 1", absoluteDirectory: take.path),
        ]), in: package)
        try ProjectPackageStore.saveExportConfiguration(ProjectExportConfiguration(
            destination: .customFolder(ProjectFolderRef(absolutePath: package.appending(path: "media").path))), in: package)
        await opened.libraryStore.checkpointAndClose()
    }

    /// Everything in the package that names a file names one inside it.
    private static func expectPathsInside(_ package: URL, _ opened: OpenedProjectPackage) throws {
        let prefix = key(package) + "/"
        func inside(_ path: String?) -> Bool {
            path.map { LibraryPathKey.normalizedFilePath($0).hasPrefix(prefix) } ?? false
        }
        #expect(opened.manifest.mediaItems.allSatisfy { inside($0.absolutePath) })
        let commit = try #require(opened.unifyState?.commit)
        #expect(commit.files.count == 1 && commit.files.allSatisfy { inside($0.path) })
        #expect(inside(commit.options.audio.soundtrack?.path))
        let composite = try #require(opened.compositeProject)
        #expect(composite.sources.count == 1 && composite.sources.allSatisfy { inside($0.path) })
        #expect(inside(composite.sourceSessionDirectory))
        let record = try #require(opened.recordState)
        #expect(record.takes.count == 1 && record.takes.allSatisfy { inside($0.absoluteDirectory) })
        guard case .customFolder(let folder) = opened.exportConfiguration.destination else {
            Issue.record("The export folder was lost.")
            return
        }
        #expect(inside(folder.absolutePath))
    }

    @Test func aProjectMovedInFinderPointsAtItsOwnFiles() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-moved-package") { root in
            let package = root.appending(path: "Old.luttyproj", directoryHint: .isDirectory)
            try await Self.makePackagedProject(at: package)
            let moved = root.appending(path: "Elsewhere/New.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: package, to: moved)

            let opened = try await ProjectPackageStore.open(at: moved)
            try Self.expectPathsInside(moved, opened)
            let look = try await Self.look(of: moved.appending(path: "media/clip.mov"), in: opened.libraryStore)
            #expect(look == "film")
            await opened.libraryStore.checkpointAndClose()

            // It was written, not only worked out, so a second open has nothing to move.
            let again = try await ProjectPackageStore.open(at: moved)
            try Self.expectPathsInside(moved, again)
            #expect(again.pathRemap.isEmpty)
            await again.libraryStore.close()
        }
    }

    @Test func saveAsLeavesNoPathsIntoTheOriginal() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-saveas-paths") { root in
            let package = root.appending(path: "Old.luttyproj", directoryHint: .isDirectory)
            try await Self.makePackagedProject(at: package)
            let copy = root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.saveAs(from: package, sourceLibraryStore: nil, to: copy)
            // The original goes to the Trash after a rename, so nothing may need it.
            try FileManager.default.removeItem(at: package)
            try Self.expectPathsInside(copy, opened)
            let look = try await Self.look(of: copy.appending(path: "media/clip.mov"), in: opened.libraryStore)
            #expect(look == "film")
            await opened.libraryStore.close()
        }
    }

    @Test func aProjectThatIsReplacedStaysUntilTheCopyIsInUse() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-replace") { root in
            let photo = root.appending(path: "a.png")
            try Self.writeFile(photo)
            func make(_ name: String, look: String, media: [ProjectMediaRef] = []) async throws -> URL {
                let package = root.appending(path: "\(name).luttyproj", directoryHint: .isDirectory)
                let made = try await ProjectPackageStore.create(
                    at: package, manifest: ProjectManifest(name: name, kind: .mediaEdit, mediaItems: media))
                try await made.libraryStore.saveMutations(Self.edit(look, for: photo))
                await made.libraryStore.checkpointAndClose()
                return package
            }
            func look(at package: URL) async throws -> String? {
                let opened = try await ProjectPackageStore.open(at: package)
                let look = try await Self.look(of: photo, in: opened.libraryStore)
                await opened.libraryStore.checkpointAndClose()
                return look
            }
            func names() throws -> [String] {
                try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            }
            let old = try await make("Old", look: "old")
            let new = try await make("New", look: "new")
            let before = try names()

            // Something went wrong before the copy took over: the old project is back, and nothing else is left.
            let unused = try await ProjectPackageStore.saveAs(
                from: new, sourceLibraryStore: nil, to: old, overwrite: true, keepsReplaced: true)
            await ProjectPackageStore.discardCopy(unused)
            let kept = try await look(at: old)
            #expect(kept == "old")
            #expect(try names() == before)

            var used = try await ProjectPackageStore.saveAs(
                from: new, sourceLibraryStore: nil, to: old, overwrite: true, keepsReplaced: true)
            await used.libraryStore.checkpointAndClose()
            ProjectPackageStore.finishReplacing(&used)
            let replaced = try await look(at: old)
            #expect(replaced == "new")
            #expect(try names() == before)

            // The same when copying the media in is what fails.
            let unreadable = root.appending(path: "unreadable.mov")
            try Self.writeFile(unreadable)
            let full = try await make("Full", look: "full", media: [photo, unreadable].map {
                ProjectPathResolver.makeMediaRef(for: $0, packageURL: root, createBookmark: false)
            })
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
            let beforeFailure = try names()
            await #expect(throws: (any Error).self) {
                try await ProjectPackageStore.saveAs(
                    from: full, sourceLibraryStore: nil, to: old, consolidateMedia: true, overwrite: true)
            }
            let afterFailure = try await look(at: old)
            #expect(afterFailure == "new")
            #expect(try names() == beforeFailure)

            // And when a new project made from a selection takes its place, but the source's edits can't be read.
            let source = try await make("Source", look: "source")
            let unreadableEdits = LibraryStore(file: root)
            await #expect(throws: (any Error).self) {
                try await ProjectPackageStore.spawn(
                    from: source, sourceLibraryStore: unreadableEdits, to: old, kind: .reel, name: "Reel",
                    selectedURLs: [photo], overwrite: true)
            }
            let afterSpawn = try await look(at: old)
            #expect(afterSpawn == "new")
            #expect(try names() == (beforeFailure + ["Source.luttyproj"]).sorted())
        }
    }

    @Test func aFailedCopyInLeavesNoCopiesBehind() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-partial-copy") { root in
            let files = ["first.mov", "unreadable.mov"].map { root.appending(path: $0) }
            for file in files { try Self.writeFile(file) }
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(at: package, manifest: ProjectManifest(
                name: "Project", kind: .mediaEdit, mediaItems: files.map {
                    ProjectPathResolver.makeMediaRef(for: $0, packageURL: package, createBookmark: false)
                }))
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: files[1].path)
            await #expect(throws: (any Error).self) {
                try await ProjectPackageStore.consolidateMedia(in: package, libraryStore: opened.libraryStore)
            }
            let media = package.appending(path: ProjectPackageLayout.mediaDirectoryName).path
            #expect((try? FileManager.default.contentsOfDirectory(atPath: media)) ?? [] == [])
            // With the file readable again, one set is made.
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: files[1].path)
            _ = try await ProjectPackageStore.consolidateMedia(in: package, libraryStore: opened.libraryStore)
            #expect(try FileManager.default.contentsOfDirectory(atPath: media).sorted() == ["first.mov", "unreadable.mov"])
            await opened.libraryStore.close()
        }
    }

    // MARK: - Working while a project is copied

    @Test func changesMadeDuringSaveAsFollowIntoTheCopy() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-saveas-live") { root in
            let first = root.appending(path: "first.mov")
            let added = root.appending(path: "added.mov")
            try Self.writeFile(first)
            try Self.writeFile(added)
            let package = root.appending(path: "Source.luttyproj", directoryHint: .isDirectory)
            let source = try await ProjectPackageStore.create(at: package, manifest: ProjectManifest(
                name: "Source", kind: .reel,
                mediaItems: [ProjectPathResolver.makeMediaRef(for: first, packageURL: package, createBookmark: false)]))
            try await source.libraryStore.saveMutations(Self.edit("before", for: first))

            let copyURL = root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory)
            var copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: source.libraryStore, to: copyURL, newName: "Copy")

            // The person went on editing the original, which must still take their work.
            try await source.libraryStore.saveMutations(Self.edit("during", for: first))
            var edits = Self.edit("during", for: first)
            edits.merge(Self.edit("new", for: added))
            var live = source.sidecars
            live.manifest.mediaItems.append(
                ProjectPathResolver.makeMediaRef(for: added, packageURL: package, createBookmark: false))
            live.unify = ProjectUnifyState(commit: UnifyCommit(files: [added, first], options: UnifyOptions()))
            try Self.writeFile(package.appending(path: "takes/Take 2/camera.mov"))

            let movesFiles = try copy.movesFiles(of: live)
            #expect(!movesFiles)
            try ProjectPackageStore.copyAddedFiles(from: package, to: copyURL)
            let carried = try copy.carry(live, edits: edits)
            try copy.sidecars.write(to: copyURL)
            try await copy.libraryStore.saveMutations(carried)
            await copy.libraryStore.checkpointAndClose()
            await source.libraryStore.retire()
            try FileManager.default.removeItem(at: package)

            let reopened = try await ProjectPackageStore.open(at: copyURL)
            #expect(reopened.manifest.id != source.manifest.id && reopened.manifest.name == "Copy")
            let media = reopened.resolvedMedia.compactMap { $0.resolvedURL?.path }
            #expect(media == [Self.key(first), Self.key(added)])
            let reel = (reopened.unifyState?.commit.files ?? []).map { Self.key($0) }
            #expect(reel == [Self.key(added), Self.key(first)])
            let looks = [try await Self.look(of: first, in: reopened.libraryStore),
                         try await Self.look(of: added, in: reopened.libraryStore)]
            #expect(looks == ["during", "new"])
            #expect(FileManager.default.fileExists(atPath: copyURL.appending(path: "takes/Take 2/camera.mov").path))
            await reopened.libraryStore.close()
        }
    }

    @Test func editsToFilesInsideThePackageAreAddressedToTheCopy() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-saveas-inside") { root in
            let package = root.appending(path: "Old.luttyproj", directoryHint: .isDirectory)
            try await Self.makePackagedProject(at: package)
            let source = try await ProjectPackageStore.open(at: package)
            let copyURL = root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory)
            var copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: source.libraryStore, to: copyURL)
            let movesFiles = try copy.movesFiles(of: source.sidecars)
            #expect(movesFiles)
            let carried = try copy.carry(
                source.sidecars, edits: Self.edit("later", for: package.appending(path: "media/clip.mov")))
            #expect(Array(carried.upsertEdits.keys) == [Self.key(copyURL.appending(path: "media/clip.mov"))])
            try Self.expectPathsInside(copyURL, copy)
            await copy.libraryStore.close()
            await source.libraryStore.close()
        }
    }

    @Test func undoingACopyInKeepsTheProjectOnItsOriginals() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-undo-copy-in") { root in
            let first = root.appending(path: "first.mov")
            let second = root.appending(path: "second.mov")
            try Self.writeFile(first)
            try Self.writeFile(second)
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(at: package, manifest: ProjectManifest(
                name: "Project", kind: .mediaEdit, mediaItems: [first, second].map {
                    ProjectPathResolver.makeMediaRef(for: $0, packageURL: package, createBookmark: false)
                }))
            let store = opened.libraryStore
            var edits = Self.edit("one", for: first)
            edits.merge(Self.edit("two", for: second))
            try await store.saveMutations(edits)

            let result = try await ProjectPackageStore.consolidateMedia(in: package, libraryStore: store)
            #expect(result.copiedMediaCount == 2)
            // Saved while the copies were being made, so still under the original file.
            try await store.saveMutations(Self.edit("newer", for: first))
            try await ProjectPackageStore.undoConsolidation(
                result, in: package, libraryStore: store, keeping: opened.sidecars)
            await store.checkpointAndClose()

            let reopened = try await ProjectPackageStore.open(at: package)
            let media = reopened.resolvedMedia.compactMap { $0.resolvedURL?.path }
            #expect(media == [Self.key(first), Self.key(second)])
            let looks = [try await Self.look(of: first, in: reopened.libraryStore),
                         try await Self.look(of: second, in: reopened.libraryStore)]
            #expect(looks == ["newer", "two"])
            let copies = try FileManager.default.contentsOfDirectory(atPath: package.appending(path: "media").path)
            #expect(copies.isEmpty)
            await reopened.libraryStore.close()
        }
    }

    // MARK: - Writing edits

    @MainActor
    @Test func aFailedWriteKeepsItsEditsUnderNewerOnes() async throws {
        let first = URL(fileURLWithPath: "/shoot/a.png")
        let second = URL(fileURLWithPath: "/shoot/b.png")
        let queue = LibraryWriteQueue()
        queue.pending = Self.edit("old", for: first)
        queue.pending.merge(Self.edit("only", for: second))

        let gate = WriteGate()
        let write = Task { @MainActor in
            try await queue.write { _ in
                await gate.arriveAndWait()
                throw DiskFull()
            }
        }
        await gate.untilArrived()
        // Made while the write was running, and still there to be seen by anything that reads unsaved edits.
        queue.pending.merge(Self.edit("new", for: first))
        #expect(queue.unsaved.upsertEdits[Self.key(second)]?.look == "only")
        await gate.open()

        var failed = false
        do { try await write.value } catch { failed = true }
        #expect(failed)
        #expect(!queue.isIdle)
        #expect(queue.pending.upsertEdits[Self.key(first)]?.look == "new")
        #expect(queue.pending.upsertEdits[Self.key(second)]?.look == "only")

        let written = BatchLog()
        try await queue.write { await written.add($0) }
        #expect(queue.isIdle)
        let looks = await written.looks(of: Self.key(first))
        #expect(looks == ["new"])
    }

    @MainActor
    @Test func cancellingTheCallerDoesNotLoseTheWrite() async throws {
        let file = URL(fileURLWithPath: "/shoot/a.png")
        let queue = LibraryWriteQueue()
        queue.pending = Self.edit("kept", for: file)
        let gate = WriteGate()
        let written = BatchLog()
        let write = Task { @MainActor in
            try await queue.write { batch in
                await gate.arriveAndWait()
                try Task.checkCancellation()
                await written.add(batch)
            }
        }
        await gate.untilArrived()
        write.cancel()
        await gate.open()
        await queue.waitForRunningWrite()
        #expect(queue.isIdle)
        let looks = await written.looks(of: Self.key(file))
        #expect(looks == ["kept"])
    }

    @MainActor
    @Test func anOldProjectsWriteCannotReachTheNextOne() async throws {
        let queue = LibraryWriteQueue()
        queue.pending = Self.edit("old project", for: URL(fileURLWithPath: "/old/a.png"))
        let gate = WriteGate()
        let write = Task { @MainActor in
            try await queue.write { _ in
                await gate.arriveAndWait()
                throw DiskFull()
            }
        }
        await gate.untilArrived()
        queue.reset()
        await gate.open()
        _ = await write.result
        #expect(queue.isIdle)
        #expect(queue.pending.isEmpty)
    }

    @MainActor
    @Test func theJournalHoldsEveryEditMadeDuringACopy() async throws {
        let saved = URL(fileURLWithPath: "/shoot/saved.png")
        let waiting = URL(fileURLWithPath: "/shoot/waiting.png")
        let queue = LibraryWriteQueue()
        queue.beginJournal()
        queue.pending = Self.edit("saved", for: saved)
        try await queue.write { _ in }
        queue.pending = Self.edit("waiting", for: waiting)
        let journal = queue.journaled
        #expect(journal.upsertEdits[Self.key(saved)]?.look == "saved")
        #expect(journal.upsertEdits[Self.key(waiting)]?.look == "waiting")
        queue.endJournal()
        #expect(queue.journaled.upsertEdits.count == 1)
    }

    @Test func aSaveThatCannotBeWrittenThrows() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-save-fails") { root in
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(
                at: package, manifest: ProjectManifest(name: "Project", kind: .mediaEdit))
            await opened.libraryStore.close()
            let elsewhere = root.appending(path: "Gone.luttyproj", directoryHint: .isDirectory)
            #expect(throws: (any Error).self) { try opened.sidecars.write(to: elsewhere) }
        }
    }

    // MARK: - Read-only projects

    /// Moved in Finder and then read without being opened for editing, as `project export` does. Its edits still name the
    /// old paths, and nothing may be written to correct that.
    @Test func aReadOnlyProjectFindsItsEditsAndIsNeverWrittenTo() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-read-only") { root in
            let package = root.appending(path: "Old.luttyproj", directoryHint: .isDirectory)
            try await Self.makePackagedProject(at: package)
            let moved = root.appending(path: "Moved.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: package, to: moved)
            /// Every file but the ones the database makes to be read.
            func contents() throws -> [String: Data] {
                var found: [String: Data] = [:]
                for name in try FileManager.default.subpathsOfDirectory(atPath: moved.path)
                where !name.hasSuffix("-wal") && !name.hasSuffix("-shm") {
                    found[name] = try? Data(contentsOf: moved.appending(path: name))
                }
                return found
            }
            let before = try contents()

            let opened = try await ProjectPackageStore.open(at: moved, readOnly: true)
            #expect(opened.isReadOnly && !opened.pathRemap.isEmpty)
            try Self.expectPathsInside(moved, opened)
            let store = opened.libraryStore
            let clip = moved.appending(path: "media/clip.mov")
            let look = try await Self.look(of: clip, in: store)
            #expect(look == "film")
            let snapshot = try await store.loadSnapshot()
            #expect(Array(snapshot.edits.keys) == [Self.key(clip)])
            let folder = try await store.loadFolder(clip.deletingLastPathComponent().path)
            #expect(Array(folder.edits.keys) == [Self.key(clip)])

            // A project made from it takes the edits along.
            let spawned = try await ProjectPackageStore.spawn(
                from: moved, sourceLibraryStore: store,
                to: root.appending(path: "Spawned.luttyproj", directoryHint: .isDirectory),
                kind: .mediaEdit, name: "Spawned", selectedURLs: [clip])
            let spawnedLook = try await Self.look(of: clip, in: spawned.libraryStore)
            #expect(spawnedLook == "film")
            await spawned.libraryStore.close()

            var refused = false
            do { try await store.saveMutations(Self.edit("mine", for: clip)) } catch { refused = true }
            #expect(refused)
            await store.checkpointAndClose()
            let after = try contents()
            #expect(after == before)
        }
    }

    @Test func aReadOnlyProjectSaysSoAndIsLeftAlone() {
        let choices: [UnsavedProjectChoice?] = [.save, .dontSave, .cancel, nil]
        for choice in choices {
            #expect(ProjectClosePolicy.disposal(
                neverSaved: true, hasUserChanges: true, isReadOnly: true, choice: choice) == .keep)
        }
        let subtitle = ProjectKind.reel.windowSubtitle(
            projectName: "Holiday", neverSaved: false, hasUserChanges: true, isReadOnly: true)
        #expect(subtitle.contains("Read only"))
    }

    // MARK: - Asking before closing

    @MainActor
    @Test func nothingStopsUntilEveryQuestionIsAnswered() async {
        let log = EventLog()
        let stayed = await ProjectCloseSequence.run(asking: [
            { log.add("live"); return true },
            { log.add("exports"); return true },
            { log.add("save"); return false },
            { log.add("never asked"); return true },
        ], then: [{ log.add("stopped") }])
        #expect(!stayed)
        #expect(log.events == ["live", "exports", "save"])

        log.events = []
        let closed = await ProjectCloseSequence.run(
            asking: [{ log.add("live"); return true }, { log.add("save"); return true }],
            then: [{ log.add("stop recording") }, { log.add("cancel exports") }])
        #expect(closed)
        #expect(log.events == ["live", "save", "stop recording", "cancel exports"])
    }

    @MainActor
    @Test func projectTransitionsTakeTurns() async {
        let gate = ProjectTransitionGate()
        let log = EventLog()
        let hold = WriteGate()
        let first = Task { @MainActor in
            await gate.run {
                log.add("save starts")
                await hold.arriveAndWait()
                // A step of the same transition runs straight through instead of waiting for itself.
                await gate.run { log.add("inner") }
                log.add("save ends")
            }
        }
        await hold.untilArrived()
        #expect(!gate.isInside)
        let second = Task { @MainActor in await gate.run { log.add("close") } }
        await Task.yield()
        #expect(log.events == ["save starts"])
        await hold.open()
        await first.value
        await second.value
        #expect(log.events == ["save starts", "inner", "save ends", "close"])
    }

    /// Double-clicking a project in Finder while "Save before closing?" is on screen starts a task from inside that
    /// question. It isn't part of the transition, so it waits.
    @MainActor
    @Test func aTaskStartedInsideATransitionWaitsForIt() async {
        let gate = ProjectTransitionGate()
        let log = EventLog()
        var other: Task<Void, Never>?
        await gate.run {
            log.add("save starts")
            other = Task { @MainActor in
                #expect(!gate.isInside)
                await gate.run { log.add("open") }
            }
            for _ in 0..<20 { await Task.yield() }
            #expect(gate.isInside)
            log.add("save ends")
        }
        await other?.value
        #expect(log.events == ["save starts", "save ends", "open"])
    }

    @Test func workThatUsesTheProjectSaysWhatToDoFirst() {
        let all: [ProjectRunningWork] = [.recording, .finishingRecording, .onAir, .exporting]
        let reasons = Set(all.map { $0.reasonToWait })
        #expect(reasons.count == all.count)
        #expect(reasons.allSatisfy { $0.hasSuffix("first.") || $0.hasPrefix("Wait") })
    }

    @Test func losingChangesIsAlwaysAskedInWords() {
        let project = LostChangesQuestion(projectName: "Holiday", quitting: false)
        #expect(project.title.contains("‘Holiday’") && project.loseTitle == "Close Without Saving")
        let library = LostChangesQuestion(projectName: nil, quitting: true)
        #expect(library.title.contains("library") && !library.message.contains("project"))
        #expect(library.keepTitle == "Don’t Quit" && library.loseTitle == "Quit Without Saving")
        // Opening a project from the Hub: nothing quits and nothing closes.
        let hub = LostChangesQuestion(projectName: nil, quitting: false)
        #expect(!hub.message.contains("quit") && !hub.message.contains("close"))
        #expect(hub.keepTitle == "Cancel" && hub.loseTitle == "Go On Without Saving")
    }

    @Test func aTutorialClosesOnlyItsOwnProject() {
        let practice = UUID()
        #expect(ProjectClosePolicy.tutorialCloses(openProject: practice, practiceProject: practice))
        #expect(!ProjectClosePolicy.tutorialCloses(openProject: UUID(), practiceProject: practice))
        #expect(!ProjectClosePolicy.tutorialCloses(openProject: nil, practiceProject: nil))
    }

    // MARK: - Unsaved projects

    @Test func aNewProjectNobodyOpenedIsCleared() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-settle") { root in
            let opened = try await ScratchProjectManager.createScratch(kind: .reel, root: root)
            await opened.libraryStore.checkpointAndClose()
            let isOpen = await ScratchProjectManager.settleNewScratch(
                at: opened.packageURL, openProject: opened.packageURL, root: root)
            #expect(isOpen)
            #expect(FileManager.default.fileExists(atPath: opened.packageURL.path))

            let isStillOpen = await ScratchProjectManager.settleNewScratch(
                at: opened.packageURL, openProject: root.appending(path: "Other.luttyproj"), root: root)
            #expect(!isStillOpen)
            #expect(!FileManager.default.fileExists(atPath: opened.packageURL.path))
        }
    }

    @Test func deletingSaysWhetherTheProjectIsGone() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-discard") { root in
            let opened = try await ScratchProjectManager.createScratch(kind: .reel, root: root)
            await opened.libraryStore.checkpointAndClose()
            let lock = try ProjectPackageStore.acquireLock(for: opened.packageURL, exclusive: true)
            let whileInUse = await ScratchProjectManager.discardScratch(
                at: opened.packageURL, libraryStore: nil, root: root)
            #expect(!whileInUse)
            #expect(FileManager.default.fileExists(atPath: opened.packageURL.path))
            lock.release()
            let afterwards = await ScratchProjectManager.discardScratch(
                at: opened.packageURL, libraryStore: nil, root: root)
            #expect(afterwards)
        }
    }

    @Test func promotingKeepsTheUnsavedProjectUntilTheCopyIsComplete() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-promote") { root in
            let photo = root.appending(path: "a.png")
            try Self.writeFile(photo)
            let scratch = try await ScratchProjectManager.createScratch(
                kind: .mediaEdit, root: root.appending(path: "Scratch", directoryHint: .isDirectory))
            let promoted = try await ScratchProjectManager.promoteScratch(
                at: scratch.packageURL, libraryStore: scratch.libraryStore,
                to: root.appending(path: "Saved.luttyproj", directoryHint: .isDirectory), removesScratch: false)
            // If anything fails now, the original still takes edits.
            try await scratch.libraryStore.saveMutations(Self.edit("late", for: photo))
            let look = try await Self.look(of: photo, in: scratch.libraryStore)
            #expect(look == "late")
            await ScratchProjectManager.removePromotedScratch(
                at: scratch.packageURL, libraryStore: scratch.libraryStore)
            #expect(!FileManager.default.fileExists(atPath: scratch.packageURL.path))
            await promoted.libraryStore.close()
        }
    }

    // MARK: - Project type

    @Test func changingTheProjectTypeKeepsTheOldTypesWork() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-kind") { root in
            let clip = root.appending(path: "clip.mov")
            try Self.writeFile(clip)
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(
                at: package, manifest: ProjectManifest(name: "Project", kind: .reel))
            var sidecars = opened.sidecars
            sidecars.unify = ProjectUnifyState(commit: UnifyCommit(files: [clip], options: UnifyOptions()))
            sidecars.changeKind(to: .mediaEdit)
            #expect(sidecars.manifest.viewState.lastPage == ProjectKind.mediaEdit.startingPageName)
            try sidecars.write(to: package)
            await opened.libraryStore.checkpointAndClose()

            let reopened = try await ProjectPackageStore.open(at: package)
            #expect(reopened.manifest.kind == .mediaEdit)
            let reel = (reopened.unifyState?.commit.files ?? []).map { Self.key($0) }
            #expect(reel == [Self.key(clip)])
            await reopened.libraryStore.close()
        }
    }
}

/// Holds a write part way through, so a test can act while it runs.
private actor WriteGate {
    private var arrived = false
    private var isOpen = false
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func arriveAndWait() async {
        arrived = true
        for continuation in arrivals { continuation.resume() }
        arrivals = []
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func untilArrived() async {
        if !arrived { await withCheckedContinuation { arrivals.append($0) } }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

private actor BatchLog {
    private var batches: [LibraryMutationBatch] = []

    func add(_ batch: LibraryMutationBatch) { batches.append(batch) }
    func looks(of key: String) -> [String] { batches.compactMap { $0.upsertEdits[key]?.look } }
}

@MainActor
private final class EventLog {
    var events: [String] = []

    func add(_ event: String) { events.append(event) }
}
