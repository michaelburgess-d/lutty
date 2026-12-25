import Foundation
import LuttyCollection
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

    /// Nothing here decodes, so a few bytes stand in for media.
    private static func writeFile(_ url: URL, _ text: String = "media") throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// One collection of these films, each added as its own step to undo.
    private static func collections(of films: [URL], contents: URL) throws -> ProjectCollections {
        var collections = ProjectCollections()
        let id = try collections.create("Autumn")
        for film in films {
            let source = CollectionSource(path: film.path, kind: .film, revision: try .of(contents))
            let frame = CollectionPlacement(sourceID: source.id, frame: CollectionFrame(value: 0, timescale: 24))
            try collections.edit(id, "Add") { _ = try $0.add([CollectionAddition(source: source, placement: frame)]) }
        }
        return collections
    }

    // MARK: - Missing and loading files

    @Test func missingAndLoadingFilesStayInTheProject() throws {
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

        // Opening the same folder again is still that scan. Another one stops the wait, and only the missing file is kept.
        var other = state
        other.folderOpened(URL(fileURLWithPath: "/shoot"))
        #expect(other.isLoading)
        other.folderOpened(URL(fileURLWithPath: "/other"))
        #expect(!other.isLoading)
        #expect(!other.keeps("/shoot/a.png") && other.keeps("/shoot/gone.png"))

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

        // A Reel and a Composite follow it, even when the Composite names it by its place in a take.
        let moves = try #require(LibraryRelink(from: URL(fileURLWithPath: "/shoot/gone.png"),
                                               to: URL(fileURLWithPath: "/found/gone.png"))).pathRemap
        let reel = UnifyCommit(files: ["/shoot/a.png", "/shoot/gone.png"].map { URL(fileURLWithPath: $0) }, options: .init())
        #expect(try moves.updated(reel)?.files.map(\.path) == ["/shoot/a.png", "/found/gone.png"])
        let talk = CompositeProject(name: "Talk", sources: [
            CompositeSource(id: "a", path: "a.png", role: .camera), CompositeSource(id: "gone", path: "gone.png", role: .screen),
        ])
        let shoot = URL(fileURLWithPath: "/shoot", isDirectory: true)
        #expect(try moves.updated(talk, relativeTo: shoot)?.sources.map(\.path) == ["a.png", "/found/gone.png"])
        #expect(try moves.updated(talk, relativeTo: URL(fileURLWithPath: "/elsewhere", isDirectory: true)) == nil)
    }

    @Test func openingOrRereadingAFolderKeepsFilesAddedOneByOne() {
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

        // Reading the same folder again.
        let deleted = url("/shoot/deleted.png")
        func loose(_ tray: [URL], found: Set<URL>, recursive: Bool) -> [URL] {
            LinkedFolderMedia.looseFiles(in: tray, foundBefore: found, folder: url("/shoot"), recursive: recursive,
                                         exists: { $0 != deleted })
        }
        // Include Subfolders is turned off: what only that scan found goes, what the person added stays, in order.
        let mixed = [fromFolder, subfolder, elsewhere, url("/shoot/day 3/picked.png")]
        for recursive in [false, true] {
            #expect(loose(mixed, found: [fromFolder, subfolder], recursive: recursive) == Array(mixed[2...]))
        }
        // A file deleted from the folder goes, even when it was added after the last scan.
        #expect(loose([elsewhere, deleted, elsewhere], found: [], recursive: false) == [elsewhere])
    }

    @Test func everyChosenFolderIsRead() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-new-media") { root in
            let first = root.appending(path: "First", directoryHint: .isDirectory)
            let second = root.appending(path: "Second", directoryHint: .isDirectory)
            let photo = second.appending(path: "b.jpg"), style = first.appending(path: "look.cube")
            for file in [first.appending(path: "a.mov"), photo, second.appending(path: "notes.txt"), style] {
                try Self.writeFile(file)
            }
            // A chosen style file stays, a file in a chosen folder is listed once, and other kinds in folders are left out.
            let files = NewProjectMedia.files(in: [first, second, photo, style], recursive: false)
            #expect(files.map(\.lastPathComponent) == ["a.mov", "b.jpg", "look.cube"])
            #expect(NewProjectMedia.isFolder(first) && !NewProjectMedia.isFolder(photo))
        }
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
            try await made.libraryStore.saveMutations(.edit("kept", for: removed))
            await made.libraryStore.checkpointAndClose()

            let opened = try await ProjectPackageStore.open(at: package)
            #expect(opened.manifest.removedMedia == [
                .init(path: removed.path, addedIndividually: true), .init(path: inside.path),
            ])
            #expect(opened.manifest.mediaItems.map(\.addedIndividually) == [true])
            #expect(try await opened.libraryStore.look(of: removed) == "kept")

            // Removed while Save As was copying the project.
            var copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: opened.libraryStore,
                to: root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory))
            var live = opened.sidecars
            live.manifest.mediaItems = []
            live.manifest.removedMedia.append(.init(path: kept.path))
            _ = try copy.carry(live, edits: LibraryMutationBatch())
            let insideCopy = copy.packageURL.appending(path: "media/inside.png")
            #expect(copy.manifest.removedMedia.map(\.path) == [removed.libraryKey, insideCopy.libraryKey, kept.libraryKey])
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
        #expect(RemovedProjectMedia.problem(removing: files, collections: [files[0]])
                == "a.mov is in a collection. Take it out there first.")
    }

    /// Reading the folder alone misses the edits of a file that isn't in it, so a scan asks for those by name.
    @Test func scanningAFolderKeepsTheEditsOfLooseFiles() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-loose-edits") { root in
            let folder = root.appending(path: "Shoot", directoryHint: .isDirectory)
            let loose = root.appending(path: "Other/loose.png")
            let store = LibraryStore(file: root.appending(path: "edits.sqlite"))
            try await store.saveMutations(.edit("kept", for: loose))
            let alone = try await store.loadFolder(folder.path, recursive: true)
            #expect(alone.edits.isEmpty)
            let slice = try await store.loadFolder(folder.path, recursive: true, keeping: [loose.path])
            #expect(slice.edits[loose.libraryKey]?.look == "kept")
            await store.close()
        }
    }

    // MARK: - Relinked files

    /// A project names a file in five places that can't be written at once. Closed halfway, the edits used to end up
    /// under a file the project didn't list, and relinking it again was refused because the new file "had edits".
    @Test func relinkingMovesEverythingOrNothingAndFinishesWhenItWasCutShort() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-relink") { root in
            let old = ["a.mov", "b.mov"].map { root.appending(path: "Old/\($0)") }
            let new = ["a.mov", "b.mov", "c.mov", "collected.mov"].map { root.appending(path: "New/\($0)") }
            for file in new { try Self.writeFile(file) }
            let package = root.appending(path: "Trip.luttyproj", directoryHint: .isDirectory)
            var refs = old.map { ProjectMediaRef(absolutePath: $0.path, roleHint: "camera", addedIndividually: true) }
            // The replacement is in the project already, as when its folder is linked.
            refs.append(ProjectMediaRef(absolutePath: new[0].path))
            let overlayPart = CompositeOverlayPart(
                id: "overlay-1",
                name: "Overlay",
                content: .image(path: old[0].path, fit: .fit),
                frame: CompositeRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
            )
            let customLayout = CompositeLayout.builtIn[0].addingCustomPart(overlayPart)
            let customLayoutJSON = try #require(String(data: try JSONEncoder().encode(customLayout), encoding: .utf8))
            let recordState = ProjectRecordState(
                layoutID: customLayout.id,
                customLayoutJSON: customLayoutJSON,
                attachments: [
                    "background": ProjectMediaRef(
                        packageRelativePath: "media/a.mov",
                        siblingRelativePath: "../Old/a.mov",
                        absolutePath: old[0].path,
                        bookmarkData: Data("old-bg".utf8)
                    ),
                    "content1": ProjectMediaRef(absolutePath: old[1].path),
                ]
            )
            var opened = try await ProjectPackageStore.create(
                at: package, manifest: ProjectManifest(name: "Trip", kind: .reel, mediaItems: refs),
                unifyState: ProjectUnifyState(commit: UnifyCommit(files: old, options: UnifyOptions())),
                compositeProject: CompositeProject(
                    name: "Trip", sources: [CompositeSource(id: "camera", path: "a.mov", role: .camera)],
                    sourceSessionDirectory: root.appending(path: "Old").path),
                recordState: recordState)
            let collected = try Self.collections(of: [old[0], new[3]], contents: new[0])
            try ProjectPackageStore.saveCollections(collected, in: package)
            opened.collections = collected
            try await opened.libraryStore.saveMutations(.edit("film", for: old[0]))
            try await opened.libraryStore.saveMutations(.edit("other", for: new[2]))
            let copyOnlyTarget = root.appending(path: "New/copied.mov")
            try Self.writeFile(copyOnlyTarget)
            var copyOnlyEdit = LibrarySnapshot.Edit(look: "alt")
            copyOnlyEdit.virtualCopy = try VirtualCopy(name: "Alt", taken: [])
            var copyOnlyBatch = LibraryMutationBatch()
            copyOnlyBatch.setEdit(copyOnlyEdit, forFilePath: VirtualCopyKey.path(copying: copyOnlyTarget.libraryKey, id: UUID()))
            try await opened.libraryStore.saveMutations(copyOnlyBatch)
            let recordConflict = ProjectRecordState(attachments: [
                "background": ProjectMediaRef(absolutePath: new[0].path),
            ])
            #expect(ProjectRelink.useProblem(
                new[0], reel: nil, composite: nil, compositeFolder: nil, record: recordConflict) != nil)
            func savedManifest() throws -> ProjectManifest {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return try decoder.decode(ProjectManifest.self, from: Data(contentsOf: package.appending(path: "project.json")))
            }
            let before = try savedManifest()
            func moves(_ targets: Int...) -> [ProjectRelink.Move] {
                zip(old, targets).map { .init(missing: $0, replacement: new[$1]) }
            }
            // The second file can't be used, so the first stays missing too.
            let copySource = URL(fileURLWithPath: VirtualCopyKey.path(copying: old[0].path, id: UUID()))
            #expect(ProjectRelink.problem(with: [.init(missing: copySource, replacement: new[1])]) != nil)
            for refused in [moves(0, 2), moves(0, 0), moves(0, 3), [.init(missing: old[0], replacement: copyOnlyTarget)]] {
                await #expect(throws: ProjectRelinkRefusal.self) { try await ProjectRelink.perform(refused, in: &opened) }
            }
            #expect(try savedManifest() == before)

            func expectRelinked(_ project: OpenedProjectPackage) async throws {
                #expect(project.manifest.mediaItems.map(\.id) == refs.prefix(2).map(\.id))
                #expect(project.manifest.mediaItems.map(\.roleHint) == ["camera", "camera"])
                #expect(project.resolvedMedia.map { $0.resolvedURL?.libraryKey } == new.prefix(2).map(\.libraryKey))
                #expect(project.unifyState?.commit.files.map(\.libraryKey) == new.prefix(2).map(\.libraryKey))
                #expect(project.compositeProject?.sources.map(\.path) == [new[0].libraryKey])
                let bg = try #require(project.recordState?.attachments["background"])
                #expect(bg.absolutePath == new[0].libraryKey)
                #expect(bg.packageRelativePath == nil && bg.siblingRelativePath == nil && bg.bookmarkData == nil)
                #expect(project.recordState?.attachments["content1"]?.absolutePath == new[1].libraryKey)
                let layoutData = try #require(project.recordState?.customLayoutJSON?.data(using: .utf8))
                let decodedLayout = try JSONDecoder().decode(CompositeLayout.self, from: layoutData)
                let decodedOverlay = try #require(decodedLayout.customParts?.first)
                if case let .image(path, _) = decodedOverlay.content {
                    #expect(path == new[0].libraryKey)
                } else {
                    Issue.record("Expected relinked image overlay part.")
                }
                var collections = try #require(project.collections)
                #expect(collections.files.map(\.libraryKey) == [new[0].libraryKey, new[3].libraryKey])
                // Undoing the relink gives back the collection as it was, and the steps from before it follow the file.
                let undone = try ProjectPathRemap(files: [new[0].libraryKey: old[0].libraryKey]).updated(collections)
                #expect(undone?.files.map(\.libraryKey) == [old[0].libraryKey, new[3].libraryKey])
                #expect(collections.undo() == "Add" && collections.files.map(\.libraryKey) == [new[0].libraryKey])
                #expect(collections.undo() == "Add" && collections.redo() == "Add")
                #expect(collections.files.map(\.libraryKey) == [new[0].libraryKey])
                let look = try await project.libraryStore.look(of: new[0])
                let left = try await project.libraryStore.look(of: old[0])
                #expect(look == "film" && left == nil)
                #expect(try savedManifest().pendingMoves == nil)
            }
            // Closed after the first write: only the list of files is new.
            var cutShort = before
            for (path, ref) in zip(old, ProjectPathResolver.makeMediaRefs(for: Array(new.prefix(2)), packageURL: package)) {
                cutShort.relink(path.path, to: ref)
            }
            cutShort.pendingMoves = ProjectPathRemap(files: Dictionary(uniqueKeysWithValues: zip(old, new).map {
                ($0.libraryKey, $1.libraryKey)
            }))
            await opened.libraryStore.checkpointAndClose()
            let copy = root.appending(path: "Whole.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: package, to: copy)
            try ProjectPackageStore.saveManifest(cutShort, in: package)
            let finished = try await ProjectPackageStore.open(at: package)
            try await expectRelinked(finished)
            await finished.libraryStore.checkpointAndClose()

            // One file relinked to where the other was: it stops there and doesn't follow the other one on.
            let chain = root.appending(path: "Chain.luttyproj", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: copy, to: chain)
            let chained = ProjectPathRemap(files: [old[0].libraryKey: new[0].libraryKey, old[1].libraryKey: old[0].libraryKey])
            #expect(!chained.isSafeToRepeat && cutShort.pendingMoves?.isSafeToRepeat == true)
            cutShort.pendingMoves = chained
            try ProjectPackageStore.saveManifest(cutShort, in: chain)
            let followed = try await ProjectPackageStore.open(at: chain)
            #expect(followed.unifyState?.commit.files.map(\.libraryKey) == [new[0].libraryKey, old[0].libraryKey])
            #expect(followed.compositeProject?.sources.map(\.path) == [new[0].libraryKey])
            #expect(followed.collections?.files.map(\.libraryKey) == [new[0].libraryKey, new[3].libraryKey])
            await followed.libraryStore.close()

            // The whole of it at once gives the same project.
            try FileManager.default.removeItem(at: package)
            try FileManager.default.moveItem(at: copy, to: package)
            var whole = try await ProjectPackageStore.open(at: package)
            let moved = try await ProjectRelink.perform(moves(0, 1), in: &whole)
            #expect(moved == 1)
            try await expectRelinked(whole)
            await whole.libraryStore.checkpointAndClose()
            let again = try await ProjectPackageStore.open(at: package)
            try await expectRelinked(again)
            await again.libraryStore.close()

            // Relinking in memory also updates paths referenced inside other files' edits and snapshots.
            var slice = LibraryFolderSlice()
            var refEdit = LibrarySnapshot.Edit(look: old[0].path)
            refEdit.snapshots = [EditSnapshot(name: "Saved", edit: LibrarySnapshot.Edit(look: old[0].path))]
            let otherKey = LibraryPathKey.normalizedFilePath(new[2].path)
            slice.edits[otherKey] = refEdit
            var pending = LibraryMutationBatch()
            try #require(LibraryRelink(from: old[0], to: new[0])).apply(to: &slice, pending: &pending, bookmark: nil)
            #expect(slice.edits[otherKey]?.look == new[0].libraryKey)
            #expect(slice.edits[otherKey]?.snapshots?.first?.edit.look == new[0].libraryKey)
            #expect(pending.upsertEdits[otherKey]?.look == new[0].libraryKey)

            // A file moved while its project is open keeps its edits there, and when it is moved back while it is closed.
            let home = root.appending(path: "Media/sea.mov")
            let away = root.appending(path: "Media/moved/sea.mov")
            try Self.writeFile(home)
            try FileManager.default.createDirectory(at: away.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sea = root.appending(path: "Sea.luttyproj", directoryHint: .isDirectory)
            var open = try await ProjectPackageStore.create(at: sea, manifest: ProjectManifest(
                name: "Sea", kind: .mediaEdit,
                mediaItems: ProjectPathResolver.makeMediaRefs(for: [home], packageURL: sea)))
            try await open.libraryStore.saveMutations(.edit("film", for: home))
            #expect(ProjectRelink.movedFiles([home], in: open.manifest, packageURL: sea).isEmpty)
            try FileManager.default.moveItem(at: home, to: away)
            let found = ProjectRelink.movedFiles([home], in: open.manifest, packageURL: sea)
            #expect(found.map(\.replacement.libraryKey) == [away.libraryKey])
            try await ProjectRelink.perform(found, in: &open)
            #expect(open.manifest.mediaItems.map { URL(fileURLWithPath: $0.absolutePath).libraryKey } == [away.libraryKey])
            let lookAway = try await open.libraryStore.look(of: away)
            #expect(lookAway == "film")
            await open.libraryStore.checkpointAndClose()
            try FileManager.default.moveItem(at: away, to: home)
            let reopened = try await ProjectPackageStore.open(at: sea)
            #expect(reopened.resolvedMedia.map { $0.resolvedURL?.libraryKey } == [home.libraryKey])
            let lookHome = try await reopened.libraryStore.look(of: home)
            #expect(lookHome == "film")
            await reopened.libraryStore.close()
        }
    }

    // MARK: - Moved projects

    /// A saved project whose clip, soundtrack, take and composite source are all inside the package. Its collection also
    /// uses a film beside the package, which nothing else names.
    private static func makePackagedProject(at package: URL) async throws {
        let clip = package.appending(path: "media/clip.mov")
        let song = package.appending(path: "media/song.m4a")
        let take = package.appending(path: "takes/Take 1", directoryHint: .isDirectory)
        let voiceTake = package.appending(path: "takes/voice/take-1.wav")
        let screenTake = package.appending(path: "takes/screen/screen-1.mov")
        let manifest = ProjectManifest(name: "Packed", kind: .reel, mediaItems: [
            ProjectMediaRef(packageRelativePath: "media/clip.mov", absolutePath: clip.libraryKey),
            ProjectMediaRef(packageRelativePath: "media/lost.mov",
                            absolutePath: package.appending(path: "media/lost.mov").libraryKey),
        ])
        let opened = try await ProjectPackageStore.create(at: package, manifest: manifest)
        try writeFile(clip)
        try writeFile(song)
        try writeFile(take.appending(path: "camera.mov"))
        try writeFile(voiceTake)
        try writeFile(screenTake)
        var clipAudio = AudioEdits()
        clipAudio.voiceReplacements = [
            VoiceReplacement(start: 0.5, end: 1.5, sourcePath: voiceTake.libraryKey, sourceStart: 0.1, gainDB: -1.0),
        ]
        let clipScreens = [
            PictureReplacement(start: 0.5, end: 1.5, sourcePath: screenTake.libraryKey, sourceStart: 0.1),
        ]
        var clipBatch = LibraryMutationBatch()
        clipBatch.setEdit(
            LibrarySnapshot.Edit(look: "film", audio: clipAudio, pictureReplacements: clipScreens),
            forFilePath: clip.path
        )
        try await opened.libraryStore.saveMutations(clipBatch)

        var options = UnifyOptions()
        options.audio.soundtrack = song
        try ProjectPackageStore.saveUnifyState(
            ProjectUnifyState(commit: UnifyCommit(files: [clip], options: options)), in: package)
        try ProjectPackageStore.saveCompositeProject(CompositeProject(
            name: "Packed",
            sources: [CompositeSource(id: "camera", path: take.appending(path: "camera.mov").path, role: .camera)],
            sourceSessionDirectory: take.path), in: package)
        let beside = package.deletingLastPathComponent().appending(path: "beside.mov")
        try writeFile(beside)
        try ProjectPackageStore.saveCollections(try collections(of: [clip, beside], contents: clip), in: package)
        try ProjectPackageStore.saveRecordState(ProjectRecordState(takes: [
            ProjectTakeRef(id: "1", name: "Take 1", absoluteDirectory: take.path),
        ]), in: package)
        try ProjectPackageStore.saveExportConfiguration(ProjectExportConfiguration(
            destination: .customFolder(ProjectFolderRef(absolutePath: package.appending(path: "media").path))), in: package)
        await opened.libraryStore.checkpointAndClose()
    }

    /// Everything in the package that names a file names one inside it.
    private static func expectPathsInside(
        _ package: URL, _ opened: OpenedProjectPackage, copiedIn: Bool = false
    ) throws {
        let prefix = package.libraryKey + "/"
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
        let collected = try #require(opened.collections).files
        #expect(collected.map { inside($0.path) } == [true, copiedIn])
        #expect(collected.allSatisfy { !copiedIn || FileManager.default.fileExists(atPath: $0.path) })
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
            let movedClip = moved.appending(path: "media/clip.mov")
            let look = try await opened.libraryStore.look(of: movedClip)
            #expect(look == "film")
            let movedSnapshot = try await opened.libraryStore.loadSnapshot()
            let movedVoice = movedSnapshot.edits[movedClip.libraryKey]?.audio?.voiceReplacements.first?.sourcePath
            #expect(movedVoice == moved.appending(path: "takes/voice/take-1.wav").libraryKey)
            let movedScreen = movedSnapshot.edits[movedClip.libraryKey]?.pictureReplacements?.first?.sourcePath
            #expect(movedScreen == moved.appending(path: "takes/screen/screen-1.mov").libraryKey)
            await opened.libraryStore.checkpointAndClose()

            // It was written, not only worked out, so a second open has nothing to move.
            let again = try await ProjectPackageStore.open(at: moved)
            try Self.expectPathsInside(moved, again)
            #expect(again.pathRemap.isEmpty)
            await again.libraryStore.close()
        }
    }

    /// Copying the media in goes through a folder of its own first, so the paths move twice.
    @Test(arguments: [false, true]) func saveAsLeavesNoPathsIntoTheOriginal(consolidates: Bool) async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-saveas-paths") { root in
            let package = root.appending(path: "Old.luttyproj", directoryHint: .isDirectory)
            try await Self.makePackagedProject(at: package)
            let source = try await ProjectPackageStore.open(at: package)
            let id = UUID()
            var second = LibrarySnapshot.Edit(look: "second")
            second.virtualCopy = try VirtualCopy(name: "Second", taken: [])
            var batch = LibraryMutationBatch()
            batch.setEdit(second, forFilePath: VirtualCopyKey.path(
                copying: package.appending(path: "media/clip.mov").libraryKey, id: id))
            try await source.libraryStore.saveMutations(batch)
            let copyURL = root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory)
            let copiedClip = copyURL.appending(path: "media/clip.mov")
            var copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: source.libraryStore, to: copyURL, consolidateMedia: consolidates)
            try Self.expectPathsInside(copyURL, copy, copiedIn: consolidates)

            // Work done on the original meanwhile is addressed to the copy's own files.
            let movesFiles = try copy.movesFiles(of: source.sidecars)
            #expect(movesFiles)
            let carried = try copy.carry(
                source.sidecars, edits: .edit("later", for: package.appending(path: "media/clip.mov")))
            #expect(Array(carried.upsertEdits.keys) == [copiedClip.libraryKey])
            try Self.expectPathsInside(copyURL, copy, copiedIn: consolidates)
            await source.libraryStore.close()

            // The original goes to the Trash after a rename, so nothing may need it.
            try FileManager.default.removeItem(at: package)
            let look = try await copy.libraryStore.look(of: copiedClip)
            #expect(look == "film")
            let copiedSnapshot = try await copy.libraryStore.loadSnapshot()
            let copiedVoice = copiedSnapshot.edits[copiedClip.libraryKey]?.audio?.voiceReplacements.first?.sourcePath
            #expect(copiedVoice == copyURL.appending(path: "takes/voice/take-1.wav").libraryKey)
            let copiedScreen = copiedSnapshot.edits[copiedClip.libraryKey]?.pictureReplacements?.first?.sourcePath
            #expect(copiedScreen == copyURL.appending(path: "takes/screen/screen-1.mov").libraryKey)
            // The file's virtual copy went too, and has no file of its own.
            let secondLook = copiedSnapshot.edits[VirtualCopyKey.path(copying: copiedClip.libraryKey, id: id)]?.look
            #expect(secondLook == "second")
            await copy.libraryStore.close()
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
                try await made.libraryStore.saveMutations(.edit(look, for: photo))
                await made.libraryStore.checkpointAndClose()
                return package
            }
            func look(at package: URL) async throws -> String? {
                let opened = try await ProjectPackageStore.open(at: package)
                let look = try await opened.libraryStore.look(of: photo)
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

            // Even when the discarded copy cannot be deleted in place, putting the old project back still swaps it atomically.
            let unremovable = try await ProjectPackageStore.saveAs(
                from: new, sourceLibraryStore: nil, to: old, overwrite: true, keepsReplaced: true)
            let replacedSidecar = try #require(unremovable.replacedPackageURL)
            let lockedDir = old.appending(path: "locked", directoryHint: .isDirectory)
            try Self.writeFile(lockedDir.appending(path: "file"))
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedDir.path)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path)
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o700], ofItemAtPath: replacedSidecar.appending(path: "locked").path)
                try? FileManager.default.removeItem(at: replacedSidecar)
            }
            await ProjectPackageStore.discardCopy(unremovable)
            let restored = try await look(at: old)
            #expect(restored == "old")
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: replacedSidecar.appending(path: "locked").path)
            try? FileManager.default.removeItem(at: replacedSidecar)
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

            // Stopped partway, it leaves the old project alone too.
            let stopped = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try await ProjectPackageStore.saveAs(
                    from: new, sourceLibraryStore: nil, to: old, consolidateMedia: true, overwrite: true)
            }
            await #expect(throws: CancellationError.self) { try await stopped.value }
            let afterStopping = try await look(at: old)
            #expect(afterStopping == "new")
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
            try await source.libraryStore.saveMutations(.edit("before", for: first))

            let copyURL = root.appending(path: "Copy.luttyproj", directoryHint: .isDirectory)
            var copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: source.libraryStore, to: copyURL, newName: "Copy")

            // The person went on editing the original, which must still take their work.
            try await source.libraryStore.saveMutations(.edit("during", for: first))
            var edits = LibraryMutationBatch.edit("during", for: first)
            edits.merge(.edit("new", for: added))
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
            #expect(media == [first.libraryKey, added.libraryKey])
            let reel = (reopened.unifyState?.commit.files ?? []).map { $0.libraryKey }
            #expect(reel == [added.libraryKey, first.libraryKey])
            let looks = [try await reopened.libraryStore.look(of: first),
                         try await reopened.libraryStore.look(of: added)]
            #expect(looks == ["during", "new"])
            #expect(FileManager.default.fileExists(atPath: copyURL.appending(path: "takes/Take 2/camera.mov").path))
            await reopened.libraryStore.close()
        }
    }

    @Test func undoingACopyInKeepsTheProjectOnItsOriginals() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-undo-copy-in") { root in
            let first = root.appending(path: "first.mov")
            let second = root.appending(path: "second.mov")
            let voice = root.appending(path: "voice.wav")
            let screen = root.appending(path: "screen.mov")
            try Self.writeFile(first)
            try Self.writeFile(second)
            try Self.writeFile(voice)
            try Self.writeFile(screen)
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(at: package, manifest: ProjectManifest(
                name: "Project", kind: .mediaEdit, mediaItems: [first, second].map {
                    ProjectPathResolver.makeMediaRef(for: $0, packageURL: package, createBookmark: false)
                }))
            let store = opened.libraryStore
            var edits = LibraryMutationBatch.edit("one", for: first)
            var secondAudio = AudioEdits()
            secondAudio.voiceReplacements = [VoiceReplacement(start: 0.5, end: 1.5, sourcePath: voice.libraryKey)]
            let secondScreens = [PictureReplacement(start: 0.5, end: 1.5, sourcePath: screen.libraryKey)]
            edits.setEdit(
                LibrarySnapshot.Edit(look: "two", audio: secondAudio, pictureReplacements: secondScreens),
                forFilePath: second.path
            )
            try await store.saveMutations(edits)

            let result = try await ProjectPackageStore.consolidateMedia(in: package, libraryStore: store)
            #expect(result.copiedMediaCount == 4)
            let consolidatedEdit = try await store.loadSnapshot()
                .edits[package.appending(path: "media/second.mov").libraryKey]
            #expect(consolidatedEdit?.audio?.voiceReplacements.first?.sourcePath == package.appending(path: "media/voice.wav").libraryKey)
            #expect(consolidatedEdit?.pictureReplacements?.first?.sourcePath == package.appending(path: "media/screen.mov").libraryKey)
            // Saved while the copies were being made, so still under the original file.
            try await store.saveMutations(.edit("newer", for: first))
            try await ProjectPackageStore.undoConsolidation(
                result, in: package, libraryStore: store, keeping: opened.sidecars)
            await store.checkpointAndClose()

            let reopened = try await ProjectPackageStore.open(at: package)
            let media = reopened.resolvedMedia.compactMap { $0.resolvedURL?.path }
            #expect(media == [first.libraryKey, second.libraryKey])
            let looks = [try await reopened.libraryStore.look(of: first),
                         try await reopened.libraryStore.look(of: second)]
            #expect(looks == ["newer", "two"])
            let restoredEdit = try await reopened.libraryStore.loadSnapshot().edits[second.libraryKey]
            #expect(restoredEdit?.audio?.voiceReplacements.first?.sourcePath == voice.libraryKey)
            #expect(restoredEdit?.pictureReplacements?.first?.sourcePath == screen.libraryKey)
            let copies = try FileManager.default.contentsOfDirectory(atPath: package.appending(path: "media").path)
            #expect(copies.isEmpty)
            await reopened.libraryStore.close()
        }
    }

    // MARK: - Writing edits

    /// Save As stops when the edits can't be written first. They are still there for the next try, which copies them.
    @MainActor
    @Test func aFailedWriteKeepsItsEditsUnderNewerOnes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lutty-failed-write-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appending(path: "a.png"), second = root.appending(path: "b.png")
        let package = root.appending(path: "Source.luttyproj", directoryHint: .isDirectory)
        let store = try await ProjectPackageStore.create(
            at: package, manifest: ProjectManifest(name: "Source", kind: .mediaEdit)).libraryStore
        let queue = LibraryWriteQueue()
        queue.beginJournal()
        queue.pending = .edit("old", for: first)
        queue.pending.merge(.edit("only", for: second))

        let gate = WriteGate()
        let write = Task { @MainActor in
            try await queue.write { _ in
                await gate.arriveAndWait()
                throw DiskFull()
            }
        }
        await gate.untilArrived()
        // Made while the write was running, and still there to be seen by anything that reads unsaved edits.
        queue.pending.merge(.edit("new", for: first))
        #expect(queue.unsaved.upsertEdits[second.libraryKey]?.look == "only")
        await gate.open()
        await #expect(throws: DiskFull.self) { try await write.value }
        queue.endJournal()
        #expect(!queue.isIdle)

        try await queue.write { try await store.saveMutations($0) }
        #expect(queue.isIdle)
        let copy = try await ProjectPackageStore.saveAs(
            from: package, sourceLibraryStore: store, to: root.appending(path: "Copy.luttyproj")).libraryStore
        let looks = [try await copy.look(of: first), try await copy.look(of: second)]
        #expect(looks == ["new", "only"])
        await copy.close()
        await store.close()
    }

    @MainActor
    @Test func cancellingTheCallerDoesNotLoseTheWrite() async throws {
        let file = URL(fileURLWithPath: "/shoot/a.png")
        let queue = LibraryWriteQueue()
        queue.pending = .edit("kept", for: file)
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
        let looks = await written.looks(of: file.libraryKey)
        #expect(looks == ["kept"])
    }

    @MainActor
    @Test func anOldProjectsWriteCannotReachTheNextOne() async throws {
        let queue = LibraryWriteQueue()
        queue.pending = .edit("old project", for: URL(fileURLWithPath: "/old/a.png"))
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
        queue.pending = .edit("saved", for: saved)
        try await queue.write { _ in }
        queue.pending = .edit("waiting", for: waiting)
        let journal = queue.journaled
        #expect(journal.upsertEdits[saved.libraryKey]?.look == "saved")
        #expect(journal.upsertEdits[waiting.libraryKey]?.look == "waiting")
        queue.endJournal()
        #expect(queue.journaled.upsertEdits.count == 1)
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
            let look = try await store.look(of: clip)
            #expect(look == "film")
            let snapshot = try await store.loadSnapshot()
            #expect(Array(snapshot.edits.keys) == [clip.libraryKey])
            let folder = try await store.loadFolder(clip.deletingLastPathComponent().path)
            #expect(Array(folder.edits.keys) == [clip.libraryKey])

            // A project made from it takes the edits along.
            let spawned = try await ProjectPackageStore.spawn(
                from: moved, sourceLibraryStore: store,
                to: root.appending(path: "Spawned.luttyproj", directoryHint: .isDirectory),
                kind: .mediaEdit, name: "Spawned", selectedURLs: [clip])
            let spawnedLook = try await spawned.libraryStore.look(of: clip)
            #expect(spawnedLook == "film")
            await spawned.libraryStore.close()

            var refused = false
            do { try await store.saveMutations(.edit("mine", for: clip)) } catch { refused = true }
            #expect(refused)
            await store.checkpointAndClose()
            let after = try contents()
            #expect(after == before)
        }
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

        // Copying the media in now would leave out what is still loading, and a new Reel would start without it. Any
        // other save carries on.
        #expect(ProjectRunningWork(isLoadingMedia: true, copiesMedia: true) == .loadingMedia)
        #expect(ProjectRunningWork(isLoadingMedia: true, copiesMedia: false) == nil)
        #expect(ProjectRunningWork(isExporting: true, isLoadingMedia: true, copiesMedia: true) == .exporting)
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

        // Double-clicking a project in Finder while "Save before closing?" is on screen starts a task from inside that
        // question. It isn't part of the transition, so it waits.
        log.events = []
        var opening: Task<Void, Never>?
        await gate.run {
            log.add("save starts")
            opening = Task { @MainActor in
                #expect(!gate.isInside)
                await gate.run { log.add("open") }
            }
            for _ in 0..<20 { await Task.yield() }
            #expect(gate.isInside)
            log.add("save ends")
        }
        await opening?.value
        #expect(log.events == ["save starts", "save ends", "open"])
    }

    // MARK: - Unsaved projects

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
            try await scratch.libraryStore.saveMutations(.edit("late", for: photo))
            let look = try await scratch.libraryStore.look(of: photo)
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
            let reel = (reopened.unifyState?.commit.files ?? []).map { $0.libraryKey }
            #expect(reel == [clip.libraryKey])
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
