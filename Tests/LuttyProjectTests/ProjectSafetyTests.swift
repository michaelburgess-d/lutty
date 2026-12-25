import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyTestSupport
import Testing

/// Closing, trashing and reopening projects: nothing a person made is ever removed for good without asking.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectSafetyTests {
    // MARK: - Closing

    @Test func onlyUntouchedProjectsAreRemovedWithoutTheTrash() {
        let answers: [UnsavedProjectChoice?] = [.save, .dontSave, .cancel, nil]
        func expect(
            _ expected: ProjectDisposal, neverSaved: Bool = true, changed: Bool = true, readOnly: Bool = false,
            capture: Bool = false, practice: Bool = false, dontSave: DontSaveChoice = .standard,
            answers: [UnsavedProjectChoice?], sourceLocation: SourceLocation = #_sourceLocation
        ) {
            for answer in answers {
                #expect(ProjectClosePolicy.disposal(
                    neverSaved: neverSaved, hasUserChanges: changed, isReadOnly: readOnly, isCaptureSession: capture,
                    isPractice: practice, choice: answer, dontSave: dontSave) == expected,
                    "\(String(describing: answer))", sourceLocation: sourceLocation)
            }
        }
        expect(.removeUntouched, changed: false, answers: answers)
        expect(.moveToTrash, answers: [.dontSave])
        // Not asked, for example after a crash: keep the work.
        expect(.keep, answers: [.save, .cancel, nil])
        expect(.keep, neverSaved: false, answers: answers)
        // Another copy of Lutty has the project.
        expect(.keep, readOnly: true, answers: answers)
        #expect(ProjectKind.reel.windowSubtitle(
            projectName: "Holiday", neverSaved: false, hasUserChanges: true, isReadOnly: true).contains("Read only"))

        expect(.removeUntouched, capture: true, answers: answers)
        expect(.keep, neverSaved: false, capture: true, answers: answers)

        // The setting is only about Don’t Save.
        #expect(DontSaveChoice.standard == .moveToTrash)
        expect(.keepToRecover, dontSave: .keepCopy, answers: [.dontSave])
        expect(.keep, dontSave: .keepCopy, answers: [.save, .cancel, nil])
        expect(.removeUntouched, changed: false, dontSave: .keepCopy, answers: answers)
        #expect(ProjectDisposal.keep.keepsFiles && ProjectDisposal.keepToRecover.keepsFiles)
        #expect(!ProjectDisposal.moveToTrash.keepsFiles)

        // A tutorial's project never waits as unsaved work, unless the person saves it.
        expect(.moveToTrash, practice: true, dontSave: .keepCopy, answers: [nil])
        expect(.keep, practice: true, dontSave: .keepCopy, answers: [.save])
        expect(.removeUntouched, changed: false, practice: true, dontSave: .keepCopy, answers: [nil])
        expect(.keep, neverSaved: false, practice: true, dontSave: .keepCopy, answers: [nil])

        // Slides and the layout set up for a class are work too. What Lutty sets up itself isn't.
        var setup = ProjectRecordSetup(layout: CompositeLayout.builtIn[0])
        var watch = ProjectRecordSetupWatch()
        let slides = URL(filePath: "/tmp/slides.mov")
        let edits: [(inout ProjectRecordSetup) -> Void] = [
            { $0.background = slides }, { $0.content1 = slides }, { $0.content2 = slides }, { $0.content1 = nil },
            { $0.layout = CompositeLayout.builtIn[1] }, { $0.displayPreset = "hd" }, { $0.recordsStream = true },
        ]
        let beforeOpening = watch.isChanged(by: setup)
        #expect(!beforeOpening)
        watch.opened(with: setup)
        for (index, edit) in edits.enumerated() {
            let untouched = watch.isChanged(by: setup)
            expect(.removeUntouched, changed: untouched, answers: [.dontSave])
            edit(&setup)
            let changed = watch.isChanged(by: setup)
            #expect(changed, "edit \(index)")
            expect(.moveToTrash, changed: changed, answers: [.dontSave])
        }
        // Lutty suiting the layout to the sources isn't an edit, but doesn't hide one made with it.
        setup.layout = CompositeLayout.builtIn[2]
        watch.matchedLayout(setup.layout)
        let matched = watch.isChanged(by: setup)
        #expect(!matched)
        setup.background = nil
        setup.layout = CompositeLayout.builtIn[1]
        watch.matchedLayout(setup.layout)
        let editedToo = watch.isChanged(by: setup)
        #expect(editedToo)
        watch.closed()
        setup.content2 = nil
        let clearedByClosing = watch.isChanged(by: setup)
        #expect(!clearedByClosing)
        // Ending the tutorial closes that project only, not one opened meanwhile.
        let practice = UUID()
        #expect(ProjectClosePolicy.tutorialCloses(openProject: practice, practiceProject: practice))
        #expect(!ProjectClosePolicy.tutorialCloses(openProject: UUID(), practiceProject: practice))
        #expect(!ProjectClosePolicy.tutorialCloses(openProject: nil, practiceProject: nil))
    }

    // MARK: - Reopening at launch

    private static func recent(
        _ name: String, opened: TimeInterval, available: Bool = true, unmounted: Bool = false
    ) -> ResolvedRecentProject {
        let url = URL(filePath: "/tmp/\(name).luttyproj")
        let date = Date(timeIntervalSince1970: opened)
        return ResolvedRecentProject(
            entry: RecentProjectEntry(
                id: UUID(), name: name, kind: .mediaEdit, packagePath: url.path,
                lastOpenedAt: date, modifiedAt: date, mediaCount: 1),
            resolvedURL: available ? url : nil, isAvailable: available, isUnmountedVolume: unmounted,
            thumbnailURL: nil)
    }

    private static func unsaved(_ name: String, modified: TimeInterval) -> ScratchProjectSummary {
        ScratchProjectSummary(
            id: UUID(), packageURL: URL(filePath: "/tmp/scratch-\(name).luttyproj"), name: name, kind: .reel,
            modifiedAt: Date(timeIntervalSince1970: modified), mediaCount: 1)
    }

    @Test func launchReopensTheProjectUsedLast() {
        let older = Self.recent("Older", opened: 100)
        let newer = Self.recent("Newer", opened: 200)
        func destination(
            on: Bool = true, skips: Bool = false, failed: Bool = false,
            recents: [ResolvedRecentProject], unsaved: [ScratchProjectSummary] = [], elsewhere: Bool = false
        ) -> ProjectStartupPolicy.Destination {
            ProjectStartupPolicy.destination(
                reopensLastProject: on, skipsReopening: skips, lastAttemptFailed: failed,
                recents: recents, unsaved: unsaved, isOpenElsewhere: { _ in elsewhere })
        }

        #expect(destination(recents: []) == .hub)
        #expect(destination(recents: [older, newer]) == .project(URL(filePath: "/tmp/Newer.luttyproj")))
        #expect(destination(on: false, recents: [newer]) == .hub)
        #expect(destination(skips: true, recents: [newer]) == .hub)

        let draft = Self.unsaved("Draft", modified: 300)
        #expect(destination(recents: [newer], unsaved: [draft]) == .project(draft.packageURL))
        #expect(destination(recents: [newer], unsaved: [Self.unsaved("Old Draft", modified: 50)])
            == .project(URL(filePath: "/tmp/Newer.luttyproj")))

        // Anything that can't be opened leads to the Project Hub, with the reason.
        for result in [
            destination(failed: true, recents: [newer]),
            destination(recents: [newer], elsewhere: true),
            destination(recents: [Self.recent("Newer", opened: 1, available: false)]),
            destination(recents: [Self.recent("Newer", opened: 1, available: false, unmounted: true)]),
        ] {
            guard case .hubBecause(let reason) = result else {
                Issue.record("Expected the Hub with a reason, got \(result)")
                continue
            }
            #expect(reason.contains("‘Newer’"))
        }
    }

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

    // MARK: - Trash

    private static func fakeTrash(in root: URL) throws -> (folder: URL, move: ScratchProjectManager.TrashOperation) {
        let folder = root.appending(path: "Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (folder, { url in
            let destination = folder.appending(path: url.lastPathComponent, directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
    }

    @Test func unsavedProjectGoesToTheTrashUnderItsNameAndComesBack() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-trash") { root in
            let scratchRoot = root.appending(path: "Scratch", directoryHint: .isDirectory)
            let trash = try Self.fakeTrash(in: root)
            let project = try await ScratchProjectManager.createScratch(
                kind: .reel, name: "Beach: Day 1/2", root: scratchRoot)
            let photo = URL(filePath: "/tmp/a.jpg")
            try await project.libraryStore.saveMutations(.edit("kept", for: photo))

            let trashed = try await ScratchProjectManager.trashScratch(
                at: project.packageURL, libraryStore: project.libraryStore, root: scratchRoot, moveToTrash: trash.move)
            #expect(trashed.name == "Beach: Day 1/2")
            #expect(trashed.trashURL.lastPathComponent == "Beach- Day 1-2.luttyproj")
            #expect(FileManager.default.fileExists(atPath: trashed.trashURL.path))
            #expect(!FileManager.default.fileExists(atPath: project.packageURL.path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: scratchRoot.path).isEmpty)

            try ScratchProjectManager.putBack(trashed)
            let reopened = try await ProjectPackageStore.open(at: project.packageURL)
            #expect(reopened.manifest.id == project.manifest.id)
            let look = try await reopened.libraryStore.look(of: photo)
            #expect(look == "kept")
            await reopened.libraryStore.close()
        }
    }

    /// A save that was already on its way when the project was trashed must not bring an empty copy back.
    @Test func lateSavesCannotRecreateATrashedProject() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-trash-late") { root in
            let scratchRoot = root.appending(path: "Scratch", directoryHint: .isDirectory)
            let trash = try Self.fakeTrash(in: root)
            let project = try await ScratchProjectManager.createScratch(kind: .mediaEdit, root: scratchRoot)
            _ = try await ScratchProjectManager.trashScratch(
                at: project.packageURL, libraryStore: project.libraryStore, root: scratchRoot, moveToTrash: trash.move)

            await #expect(throws: (any Error).self) {
                try await project.libraryStore.saveMutations(.edit("late", for: URL(filePath: "/tmp/a.jpg")))
            }
            #expect(throws: (any Error).self) {
                try ProjectPackageStore.saveManifest(project.manifest, in: project.packageURL)
            }
            #expect(throws: (any Error).self) {
                try ProjectPackageStore.saveExportConfiguration(project.exportConfiguration, in: project.packageURL)
            }
            #expect(!FileManager.default.fileExists(atPath: project.packageURL.path))
        }
    }

    @Test func failedTrashLeavesTheProjectWhereItWas() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-trash-fail") { root in
            let scratchRoot = root.appending(path: "Scratch", directoryHint: .isDirectory)
            let project = try await ScratchProjectManager.createScratch(
                kind: .composite, name: "Talk", root: scratchRoot)
            await #expect(throws: ProjectTrashError.self) {
                _ = try await ScratchProjectManager.trashScratch(
                    at: project.packageURL, libraryStore: project.libraryStore, root: scratchRoot,
                    moveToTrash: { _ in throw CocoaError(.featureUnsupported) })
            }
            #expect(FileManager.default.fileExists(atPath: project.packageURL.path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: scratchRoot.path).count == 1)

            // An open project, or one outside the unsaved folder, is refused.
            let trash = try Self.fakeTrash(in: root)
            let lock = try ProjectPackageStore.acquireLock(for: project.packageURL, exclusive: true)
            await #expect(throws: ProjectTrashError.openElsewhere) {
                _ = try await ScratchProjectManager.trashScratch(
                    at: project.packageURL, libraryStore: nil, root: scratchRoot, moveToTrash: trash.move)
            }
            lock.release()
            await #expect(throws: ProjectTrashError.notFound) {
                _ = try await ScratchProjectManager.trashScratch(
                    at: project.packageURL, libraryStore: nil,
                    root: root.appending(path: "Elsewhere", directoryHint: .isDirectory), moveToTrash: trash.move)
            }
            #expect(FileManager.default.fileExists(atPath: project.packageURL.path))
        }
    }
}
