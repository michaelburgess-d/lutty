import CoreGraphics
import Darwin
import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyTestSupport
import LuttyUnify
import Testing

/// Closing, trashing and reopening projects: nothing a person made is ever removed for good without asking.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectSafetyTests {
    /// A draft whose Composite hides people is shown without a picture, never with an uncovered one.
    @Test(arguments: [true, false])
    func aDraftThatHidesPeopleHasNoUncoveredPicture(hides: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LuttyDraftPicture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let package = root.appending(path: "Class.luttyproj")
        let opened = try await ProjectPackageStore.create(
            at: package, manifest: ProjectManifest(name: "Class", kind: .composite),
            compositeProject: CompositeProject(name: "Class", hideIgnoredRegions: hides))
        try ProjectPackageStore.saveThumbnail(Data("uncovered".utf8), in: package)
        let picture = await ProjectDraftPicture.cachedPicture(
            for: package, opened: opened, snapshot: LibrarySnapshot(), cacheDirectory: root.appending(path: "Pictures"))
        #expect((picture == nil) == hides)
    }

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

            // SharedHistoryStore: LUTTY_STATE_DIR override, full edit round-trip, deduplication,
            // 200-entry cap with thumbnail cleanup, damaged-file recovery, newer-version refusal,
            // concurrent writers, and optional-field decoding (Snap-compatible).
            let stateDir = dir.appending(path: "shared-state", directoryHint: .isDirectory)
            #expect(
                SharedHistoryStore.defaultFileURL(environment: ["LUTTY_STATE_DIR": stateDir.path]).standardizedFileURL.path
                    == stateDir.appending(path: "shared.json").standardizedFileURL.path
            )
            let sharedFile = stateDir.appending(path: "shared.json")
            let sharedStore = SharedHistoryStore(file: sharedFile)
            #expect(await sharedStore.load().isEmpty)

            // Rich edit with look, strength, Auto, picture adjustments, crop and trim comes back equal.
            var trimmed = TimelineEdits()
            _ = trimmed.split(at: 1.5, sourceDuration: 10.0)
            if let leadingSegment = trimmed.segments(sourceDuration: 10.0).first?.id {
                _ = trimmed.delete(segmentID: leadingSegment, sourceDuration: 10.0)
            }
            #expect(trimmed.hasEdits)
            var picture = PictureAdjustments()
            picture.exposure = 0.35
            picture.contrast = 0.15
            let richEdit = LibrarySnapshot.Edit(
                input: InputProfile.display.rawValue,
                look: StockLook.cool.rawValue,
                strength: 0.72,
                crop: FrameCrop.portrait.rawValue,
                rectangle: CGRect(x: 0.1, y: 0.05, width: 0.7, height: 0.85),
                auto: AutoMode.auto.rawValue,
                picture: picture,
                timeline: trimmed
            )
            let originalFile = dir.appending(path: "clip.mov")
            let finishedCopy = dir.appending(path: "clip__whatsapp.mp4")
            try Data("orig".utf8).write(to: originalFile, options: .atomic)
            try Data("copy".utf8).write(to: finishedCopy, options: .atomic)
            let fakeThumb = Data([0xFF, 0xD8, 0xFF, 0xD9])
            let baseTime = Date(timeIntervalSince1970: 1_766_660_000)
            // This clip has no capture date of its own, so the store compares when its file was made.
            let originalDate = try #require(
                try originalFile.resourceValues(forKeys: [.creationDateKey]).creationDate)
            let originalNumber = try #require(
                try FileManager.default.attributesOfItem(atPath: originalFile.path)[.systemFileNumber] as? UInt64)

            let recorded = try await sharedStore.record(
                SharedItem(
                    date: baseTime,
                    isVideo: true,
                    originalPath: originalFile.path,
                    originalBookmark: SharedHistoryStore.createBookmark(for: originalFile),
                    originalFileSize: 4,
                    originalFileNumber: originalNumber,
                    captureDate: originalDate,
                    destinationID: "whatsapp",
                    destinationName: "WhatsApp",
                    outputPaths: [finishedCopy.path],
                    edit: richEdit
                ),
                thumbnailJPEG: fakeThumb
            )
            let loadedOne = try #require(await sharedStore.item(id: recorded.id))
            #expect(loadedOne.edit == richEdit.withoutBookmark())
            #expect(loadedOne.destinationID == "whatsapp")
            #expect(FileManager.default.fileExists(atPath: sharedStore.thumbnailURL(for: recorded.id).path))

            // Sharing the same file, edit and destination within 60 seconds updates the existing entry
            // and keeps all finished output files (e.g. multi-format exports).
            let secondFinishedCopy = dir.appending(path: "clip__whatsapp.jpg")
            try Data("copy2".utf8).write(to: secondFinishedCopy, options: .atomic)
            let updatedWithinMinute = try await sharedStore.record(
                SharedItem(
                    date: baseTime.addingTimeInterval(30),
                    isVideo: true,
                    originalPath: originalFile.path,
                    destinationID: "whatsapp",
                    destinationName: "WhatsApp",
                    outputPaths: [secondFinishedCopy.path],
                    edit: richEdit
                )
            )
            #expect(updatedWithinMinute.id == recorded.id)
            #expect(await sharedStore.load().count == 1)
            #expect(Set(updatedWithinMinute.outputPaths) == Set([finishedCopy.path, secondFinishedCopy.path]))
            #expect(SharedHistoryStore.isFinishedCopy(finishedCopy, of: updatedWithinMinute))
            #expect(SharedHistoryStore.isFinishedCopy(secondFinishedCopy, of: updatedWithinMinute))

            // Moving the original is found by its bookmark; placing a different file at the old path
            // does not fool resolution, and removing the moved original never falls back to a finished copy.
            let movedOriginal = dir.appending(path: "moved-clip.mov")
            try FileManager.default.moveItem(at: originalFile, to: movedOriginal)
            let resolvedAfterMove = sharedStore.resolve(updatedWithinMinute)
            #expect(resolvedAfterMove.resolvedOriginalURL?.standardizedFileURL == movedOriginal.standardizedFileURL)
            let resolvedForOpenAfterMove = await sharedStore.resolveForOpen(updatedWithinMinute)
            #expect(resolvedForOpenAfterMove.resolvedOriginalURL?.standardizedFileURL == movedOriginal.standardizedFileURL)

            // A different file (different size) placed at the old path is never opened. macOS then follows the bookmark to
            // that file too, so the moved original is found by its number on the disk.
            try Data("different-file-placed-at-old-path".utf8).write(to: originalFile, options: .atomic)
            let resolvedWithImpostor = sharedStore.resolve(updatedWithinMinute)
            #expect(resolvedWithImpostor.resolvedOriginalURL?.resolvingSymlinksInPath() == movedOriginal.resolvingSymlinksInPath())
            let resolvedForOpenWithImpostor = await sharedStore.resolveForOpen(updatedWithinMinute)
            #expect(resolvedForOpenWithImpostor.resolvedOriginalURL?.resolvingSymlinksInPath() == movedOriginal.resolvingSymlinksInPath())

            // Once the moved original is gone too, neither the impostor nor any finished copy is opened.
            try FileManager.default.removeItem(at: movedOriginal)
            let resolvedMissingOriginal = sharedStore.resolve(updatedWithinMinute)
            #expect(resolvedMissingOriginal.resolvedOriginalURL == nil)
            #expect(resolvedMissingOriginal.resolvedOutputURLs.count == 2)
            let resolvedForOpenMissing = await sharedStore.resolveForOpen(updatedWithinMinute)
            #expect(resolvedForOpenMissing.resolvedOriginalURL == nil)
            // The Hub shows "Original missing" for exactly this: no original, no kept copy, and no disk to connect.
            #expect(!resolvedMissingOriginal.canOpen && !resolvedMissingOriginal.isOriginalUnmountedVolume)
            try FileManager.default.removeItem(at: originalFile)

            // Remove deletes the entry and its thumbnail.
            _ = try await sharedStore.remove(id: recorded.id)
            #expect(await sharedStore.load().isEmpty)
            #expect(!FileManager.default.fileExists(atPath: sharedStore.thumbnailURL(for: recorded.id).path))

            // A shared virtual copy keeps its edit with the real file, because nothing is at the copy's own path.
            let copiedPhoto = dir.appending(path: "copied-photo.jpg")
            try Data("photo".utf8).write(to: copiedPhoto, options: .atomic)
            let copyID = UUID()
            let virtualCopy = URL(fileURLWithPath: VirtualCopyKey.path(copying: copiedPhoto.path, id: copyID))
            VirtualCopyNames.set("Mono", for: virtualCopy.path)
            let sharedCopy = try #require(await SharedHistoryStore.recordShareOffMain(
                store: sharedStore, source: virtualCopy, outputs: [], edit: richEdit,
                destinationID: "whatsapp", destinationName: "WhatsApp"))
            #expect(sharedCopy.originalPath == LibraryPathKey.normalizedFilePath(copiedPhoto.path))
            #expect(sharedCopy.originalBookmark != nil)
            #expect(sharedCopy.originalFileSize == 5)
            #expect(sharedCopy.edit == richEdit.withoutBookmark())
            // It says which copy that was, or reopening it would put the copy's edit on the photo itself.
            #expect(await sharedStore.item(id: sharedCopy.id)?.virtualCopyID == copyID)
            #expect(sharedCopy.virtualCopyName == "Mono")
            let samePhoto = try #require(await SharedHistoryStore.recordShareOffMain(
                store: sharedStore, source: copiedPhoto, outputs: [], edit: richEdit,
                destinationID: "whatsapp", destinationName: "WhatsApp"))
            #expect(samePhoto.id != sharedCopy.id && samePhoto.virtualCopyID == nil)
            _ = try await sharedStore.remove(id: samePhoto.id)
            let reopenedCopy = await sharedStore.resolveForOpen(sharedCopy)
            #expect(reopenedCopy.resolvedOriginalURL?.standardizedFileURL == copiedPhoto.standardizedFileURL)
            _ = try await sharedStore.remove(id: sharedCopy.id)

            // Calling record from a cancelled task must never treat the healthy list as damaged.
            let keptBeforeCancel = try await sharedStore.record(SharedItem(
                date: baseTime,
                isVideo: false,
                originalPath: dir.appending(path: "kept-before-cancel.jpg").path,
                destinationID: "whatsapp",
                destinationName: "WhatsApp"
            ))
            let cancelledWrite = Task {
                while !Task.isCancelled {
                    await Task.yield()
                }
                _ = try? await sharedStore.record(SharedItem(
                    date: baseTime.addingTimeInterval(120),
                    isVideo: false,
                    originalPath: dir.appending(path: "written-while-cancelled.jpg").path,
                    destinationID: "whatsapp",
                    destinationName: "WhatsApp"
                ))
            }
            cancelledWrite.cancel()
            _ = await cancelledWrite.value
            let afterCancelledRecord = await sharedStore.load()
            #expect(afterCancelledRecord.contains(where: { $0.id == keptBeforeCancel.id }))
            #expect(afterCancelledRecord.count == 2)
            let stateFilesAfterCancel = try FileManager.default.contentsOfDirectory(atPath: stateDir.path)
            #expect(!stateFilesAfterCancel.contains { $0.hasPrefix("shared.unreadable-") })
            try await sharedStore.clear()

            // Cap at 200 newest entries and remove evicted thumbnails.
            var recordedIDs: [UUID] = []
            for index in 0..<205 {
                let item = SharedItem(
                    date: baseTime.addingTimeInterval(Double(index * 120)),
                    isVideo: false,
                    originalPath: dir.appending(path: "photo-\(index).jpg").path,
                    destinationID: "whatsapp",
                    destinationName: "WhatsApp",
                    outputPaths: [dir.appending(path: "out-\(index).jpg").path],
                    edit: LibrarySnapshot.Edit(look: StockLook.warm.rawValue, strength: 0.5)
                )
                let saved = try await sharedStore.record(item, thumbnailJPEG: fakeThumb)
                recordedIDs.append(saved.id)
            }
            let cappedShared = await sharedStore.load()
            #expect(cappedShared.count == SharedHistoryStore.maxEntries)
            #expect(cappedShared.first?.id == recordedIDs[204])
            #expect(cappedShared.last?.id == recordedIDs[5])
            #expect(!FileManager.default.fileExists(atPath: sharedStore.thumbnailURL(for: recordedIDs[0]).path))
            #expect(FileManager.default.fileExists(atPath: sharedStore.thumbnailURL(for: recordedIDs[204]).path))

            // Two concurrent writers against the same file do not lose entries.
            try await sharedStore.clear()
            #expect(await sharedStore.load().isEmpty)
            let writerA = SharedHistoryStore(file: sharedFile)
            let writerB = SharedHistoryStore(file: sharedFile)
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for i in 0..<15 {
                        _ = try await writerA.record(SharedItem(
                            date: baseTime.addingTimeInterval(Double(i * 120)),
                            isVideo: false,
                            originalPath: dir.appending(path: "writer-a-\(i).jpg").path,
                            destinationID: "whatsapp",
                            destinationName: "WhatsApp"
                        ))
                    }
                }
                group.addTask {
                    for i in 0..<15 {
                        _ = try await writerB.record(SharedItem(
                            date: baseTime.addingTimeInterval(Double(i * 120 + 60)),
                            isVideo: false,
                            originalPath: dir.appending(path: "writer-b-\(i).jpg").path,
                            destinationID: "instagram-feed",
                            destinationName: "Instagram Feed"
                        ))
                    }
                }
                try await group.waitForAll()
            }
            let afterConcurrent = await sharedStore.load()
            #expect(afterConcurrent.count == 30)

            // Entry with optional fields omitted (e.g. from another device) still loads cleanly.
            let remoteID = UUID()
            let minimalJSON = """
            {"version":1,"sent":[{"id":"\(remoteID.uuidString)","date":"2026-12-25T10:00:00Z","isVideo":false}]}
            """
            try Data(minimalJSON.utf8).write(to: sharedFile, options: .atomic)
            let loadedMinimal = await sharedStore.load()
            #expect(loadedMinimal.count == 1)
            #expect(loadedMinimal[0].id == remoteID)
            #expect(loadedMinimal[0].originalPath == nil)
            #expect(sharedStore.resolve(loadedMinimal[0]).hasOriginalOnThisMac == false)

            // Damaged JSON: load returns [], next write sets the damaged file aside and recovers cleanly.
            try Data("{ damaged json".utf8).write(to: sharedFile, options: .atomic)
            #expect(await sharedStore.load().isEmpty)
            _ = try await sharedStore.record(SharedItem(
                date: baseTime,
                isVideo: false,
                originalPath: dir.appending(path: "recovered.jpg").path,
                destinationID: "whatsapp",
                destinationName: "WhatsApp"
            ))
            #expect(await sharedStore.load().count == 1)
            let stateContents = try FileManager.default.contentsOfDirectory(atPath: stateDir.path)
            #expect(stateContents.contains { $0.hasPrefix("shared.unreadable-") && $0.hasSuffix(".json") })

            // Newer version file is left completely untouched on disk.
            let futureSharedPayload = Data("{\"version\":99,\"sent\":[{\"future\":true}]}\n".utf8)
            try futureSharedPayload.write(to: sharedFile, options: .atomic)
            #expect(await sharedStore.load().isEmpty)
            await #expect(throws: LuttyError.self) {
                _ = try await sharedStore.record(SharedItem(
                    date: baseTime,
                    isVideo: false,
                    originalPath: dir.appending(path: "blocked.jpg").path
                ))
            }
            await #expect(throws: LuttyError.self) {
                try await sharedStore.clear()
            }
            #expect(try Data(contentsOf: sharedFile) == futureSharedPayload)

            // Kept copies of originals: pendingCopy queue + single drainer, deduplication by size then bytes,
            // same-size different bytes, reference counting across remove / removeCopy / cap eviction (including
            // shared copy surviving eviction) / removeAllCopies, symlinked Originals/ refusal, source-changed
            // refusal, Remove Copy while pending refusing late attach, damaged-store preservation, saved vs
            // scratch project packages, and non-overwriting restore (including across gaps).
            let copiesStateDir = dir.appending(path: "shared-copies-state", directoryHint: .isDirectory)
            let copiesFile = copiesStateDir.appending(path: "shared.json")
            let copiesStore = SharedHistoryStore(file: copiesFile)

            func nonLockFiles(in folder: URL) -> [String] {
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                    .filter { $0 != ".copy.lock" }
                    .sorted()
            }

            func fileIdentity(_ url: URL) throws -> FileStatIdentity {
                try #require(FileStatIdentity.stat(at: url.resolvingSymlinksInPath().standardizedFileURL))
            }

            #expect(SharedHistoryStore.isValidGeneratedCopyName("\(UUID().uuidString)"))
            #expect(SharedHistoryStore.isValidGeneratedCopyName("\(UUID().uuidString).jpg"))
            #expect(!SharedHistoryStore.isValidGeneratedCopyName("not-a-uuid.jpg"))
            #expect(!SharedHistoryStore.isValidGeneratedCopyName("../escape.jpg"))
            #expect(!SharedHistoryStore.isValidGeneratedCopyName("\(UUID().uuidString).tar.gz"))
            #expect(copiesStore.keptCopyURL(for: "arbitrary-name.jpg") == nil)

            let copySourceA = dir.appending(path: "IMG_1001.jpg")
            let copySourceATwin = dir.appending(path: "subfolder/IMG_1001_copy.jpg")
            let copySourceSameSize = dir.appending(path: "IMG_1002.jpg")
            try FileManager.default.createDirectory(
                at: copySourceATwin.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let bytesA = Data("original-photo-bytes-AAAA-1234567890".utf8)
            let bytesSameSize = Data("original-photo-bytes-BBBB-0987654321".utf8)
            #expect(bytesA.count == bytesSameSize.count)
            try bytesA.write(to: copySourceA, options: .atomic)
            try bytesA.write(to: copySourceATwin, options: .atomic)
            try bytesSameSize.write(to: copySourceSameSize, options: .atomic)
            let statA = try fileIdentity(copySourceA)
            let statATwin = try fileIdentity(copySourceATwin)
            let statSameSize = try fileIdentity(copySourceSameSize)

            // 1. Sharing the same file twice makes one kept copy and counts its space once.
            let share1 = try await copiesStore.record(SharedItem(
                date: baseTime,
                isVideo: false,
                originalPath: copySourceA.path,
                originalFileSize: statA.size,
                originalModifiedSeconds: statA.mtimeSeconds,
                originalModifiedNanoseconds: statA.mtimeNanoseconds,
                captureDate: baseTime.addingTimeInterval(-600),
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true,
                edit: richEdit
            ))
            let share2 = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(10),
                isVideo: false,
                originalPath: copySourceA.path,
                originalFileSize: statA.size,
                originalModifiedSeconds: statA.mtimeSeconds,
                originalModifiedNanoseconds: statA.mtimeNanoseconds,
                captureDate: baseTime.addingTimeInterval(-600),
                destinationID: "instagram-feed",
                destinationName: "Instagram Feed",
                pendingCopy: true,
                edit: richEdit
            ))
            await SharedOriginalCopies.drainPending(in: copiesStore)
            let drained1 = try #require(await copiesStore.item(id: share1.id))
            let drained2 = try #require(await copiesStore.item(id: share2.id))
            let copyNameA = try #require(drained1.keptCopyFileName)
            #expect(drained1.pendingCopy == false && drained2.pendingCopy == false)
            #expect(drained2.keptCopyFileName == copyNameA)
            #expect(drained1.keptCopySize == Int64(bytesA.count))
            #expect(nonLockFiles(in: copiesStore.originalsDirectory) == [copyNameA])
            #expect(await copiesStore.totalCopiesBytes() == Int64(bytesA.count))

            // 2. Identical bytes at another path make no second copy.
            let shareTwin = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(20),
                isVideo: false,
                originalPath: copySourceATwin.path,
                originalFileSize: statATwin.size,
                originalModifiedSeconds: statATwin.mtimeSeconds,
                originalModifiedNanoseconds: statATwin.mtimeNanoseconds,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(in: copiesStore)
            let drainedTwin = try #require(await copiesStore.item(id: shareTwin.id))
            #expect(drainedTwin.keptCopyFileName == copyNameA && drainedTwin.pendingCopy == false)
            #expect(nonLockFiles(in: copiesStore.originalsDirectory) == [copyNameA])

            // 3. A different file of the exact same size makes a second copy.
            let shareSameSize = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(30),
                isVideo: false,
                originalPath: copySourceSameSize.path,
                originalFileSize: statSameSize.size,
                originalModifiedSeconds: statSameSize.mtimeSeconds,
                originalModifiedNanoseconds: statSameSize.mtimeNanoseconds,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(in: copiesStore)
            let drainedSameSize = try #require(await copiesStore.item(id: shareSameSize.id))
            let copyNameB = try #require(drainedSameSize.keptCopyFileName)
            #expect(copyNameB != copyNameA)
            #expect(Set(nonLockFiles(in: copiesStore.originalsDirectory)) == Set([copyNameA, copyNameB]))
            #expect(await copiesStore.totalCopiesBytes() == Int64(bytesA.count + bytesSameSize.count))

            // 4. Removing one of multiple entries sharing a copy keeps the file; removing the last deletes it.
            let copyAURL = try #require(copiesStore.keptCopyURL(for: copyNameA))
            let copyBURL = try #require(copiesStore.keptCopyURL(for: copyNameB))
            _ = try await copiesStore.remove(id: shareTwin.id)
            #expect(FileManager.default.fileExists(atPath: copyAURL.path))
            #expect(try await copiesStore.removeCopy(id: share2.id) == true)
            #expect(await copiesStore.item(id: share2.id)?.keptCopyFileName == nil)
            #expect(FileManager.default.fileExists(atPath: copyAURL.path))

            // 4b. With a new modification time, the file is still the original if it holds the same bytes as its kept copy.
            let newTime: [FileAttributeKey: Any] = [.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)]
            try FileManager.default.setAttributes(newTime, ofItemAtPath: copySourceA.path)
            let resolvedNewTime = await copiesStore.resolveForOpen(drained1)
            #expect(resolvedNewTime.resolvedOriginalURL?.standardizedFileURL == copySourceA.standardizedFileURL)
            try bytesSameSize.write(to: copySourceA, options: .atomic)
            try FileManager.default.setAttributes(newTime, ofItemAtPath: copySourceA.path)
            let resolvedOtherBytes = await copiesStore.resolveForOpen(drained1)
            #expect(resolvedOtherBytes.resolvedOriginalURL == nil)
            #expect(resolvedOtherBytes.keptCopyURL?.standardizedFileURL == copyAURL.standardizedFileURL)

            // 5. Restoring from a kept copy puts the file outside Originals/, never overwrites a
            // different file with the same name, reuses an identical already-restored file even
            // across a gap, and survives removing the Shared entry (which deletes Originals/<copy>).
            try FileManager.default.removeItem(at: copySourceA)
            let itemForRestore = try #require(await copiesStore.item(id: share1.id))
            let resolvedMissingA = await copiesStore.resolveForOpen(itemForRestore)
            #expect(resolvedMissingA.resolvedOriginalURL == nil)
            #expect(resolvedMissingA.keptCopyURL?.standardizedFileURL == copyAURL.standardizedFileURL)
            #expect(resolvedMissingA.canOpen)

            let isolatedRestoreBase = SharedOriginalCopies.defaultRestoreBaseDirectory(
                environment: ["LUTTY_STATE_DIR": copiesStateDir.path]
            )
            #expect(isolatedRestoreBase.isDefaultPicturesFolder == false)
            #expect(isolatedRestoreBase.url.standardizedFileURL.path == copiesStateDir.appending(path: "Restored").standardizedFileURL.path)

            // An import folder on a drive that isn't connected can't take the file.
            let unplugged = "/Volumes/LuttyMissingDrive-\(UUID().uuidString)/Photos"
            #expect(SharedOriginalCopies.defaultRestoreBaseDirectory(environment: [:], importFolder: unplugged)
                .isDefaultPicturesFolder)
            #expect(!SharedOriginalCopies.defaultRestoreBaseDirectory(environment: [:], importFolder: dir.path)
                .isDefaultPicturesFolder)

            let restoreBase = dir.appending(path: "restored-pictures", directoryHint: .isDirectory)
            let dayFolder = restoreBase.appending(
                path: String((itemForRestore.captureDate ?? itemForRestore.date)
                    .ISO8601Format(.iso8601Date(timeZone: .current)).prefix(10)),
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(at: dayFolder, withIntermediateDirectories: true)
            let existingOther = dayFolder.appending(path: "IMG_1001.jpg")
            let existingOtherBytes = Data("unrelated-existing-photo".utf8)
            try existingOtherBytes.write(to: existingOther, options: .atomic)

            let restored1 = try SharedOriginalCopies.restoreFromKeptCopy(
                item: itemForRestore,
                copyURL: copyAURL,
                baseDirectoryOverride: restoreBase
            )
            #expect(restored1.url.lastPathComponent == "IMG_1001 (2).jpg")
            #expect(try Data(contentsOf: existingOther) == existingOtherBytes)
            #expect(try Data(contentsOf: restored1.url) == bytesA)
            #expect(!copiesStore.isInsideOriginalsDirectory(restored1.url))

            // Remove the #1 file to create a gap; restoring again must still find and reuse "IMG_1001 (2).jpg".
            try FileManager.default.removeItem(at: existingOther)
            let restoredAcrossGap = try SharedOriginalCopies.restoreFromKeptCopy(
                item: itemForRestore,
                copyURL: copyAURL,
                baseDirectoryOverride: restoreBase
            )
            #expect(restoredAcrossGap.url.standardizedFileURL == restored1.url.standardizedFileURL)

            // Removing the last Shared entry deletes the kept copy in Originals/ while the restored file stays.
            _ = try await copiesStore.remove(id: share1.id)
            #expect(!FileManager.default.fileExists(atPath: copyAURL.path))
            #expect(FileManager.default.fileExists(atPath: restored1.url.path))
            #expect(try Data(contentsOf: restored1.url) == bytesA)
            #expect(try await copiesStore.removeAllCopies() == 1)
            #expect(await copiesStore.item(id: shareSameSize.id)?.keptCopyFileName == nil)
            #expect(!FileManager.default.fileExists(atPath: copyBURL.path))
            #expect(nonLockFiles(in: copiesStore.originalsDirectory).isEmpty)

            // 6. Failed copy (low free space for real copy, missing source, or source changed after record)
            // clears pendingCopy, leaves the entry intact with no copy, leaves no leftovers, and cleans stale temps.
            let leftoverTemp = copiesStore.originalsDirectory.appending(path: ".shared-copy-interrupted.tmp")
            try Data("half-written".utf8).write(to: leftoverTemp, options: .atomic)
            let lowSpaceEntry = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(40),
                isVideo: false,
                originalPath: copySourceSameSize.path,
                originalFileSize: statSameSize.size,
                originalModifiedSeconds: statSameSize.mtimeSeconds,
                originalModifiedNanoseconds: statSameSize.mtimeNanoseconds,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(
                in: copiesStore,
                allowClone: false,
                freeSpaceProvider: { _ in 5_000_000_000 }
            )
            let afterLowSpace = try #require(await copiesStore.item(id: lowSpaceEntry.id))
            #expect(afterLowSpace.keptCopyFileName == nil && afterLowSpace.pendingCopy == false)
            #expect(!FileManager.default.fileExists(atPath: leftoverTemp.path))
            #expect(nonLockFiles(in: copiesStore.originalsDirectory).isEmpty)

            // A source changed after the share was recorded is NOT copied and has pendingCopy cleared.
            let mutableSource = dir.appending(path: "changed-after-share.jpg")
            try Data("version-one-bytes".utf8).write(to: mutableSource, options: .atomic)
            let beforeChangeStat = try fileIdentity(mutableSource)
            let changedEntry = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(45),
                isVideo: false,
                originalPath: mutableSource.path,
                originalFileSize: beforeChangeStat.size,
                originalModifiedSeconds: beforeChangeStat.mtimeSeconds,
                originalModifiedNanoseconds: beforeChangeStat.mtimeNanoseconds,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            // Replace atomically with different bytes (new modification time, same byte length).
            try Data("version-two-bytes".utf8).write(to: mutableSource, options: .atomic)
            await SharedOriginalCopies.drainPending(in: copiesStore)
            let afterChangedSource = try #require(await copiesStore.item(id: changedEntry.id))
            #expect(afterChangedSource.keptCopyFileName == nil && afterChangedSource.pendingCopy == false)
            #expect(nonLockFiles(in: copiesStore.originalsDirectory).isEmpty)

            // 7. Remove Copy while a copy is pending: pendingCopy is cleared and a later attach is refused.
            let pendingEntry = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(48),
                isVideo: false,
                originalPath: copySourceSameSize.path,
                originalFileSize: statSameSize.size,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            let stagedTemp = copiesStore.originalsDirectory.appending(path: ".shared-copy-in-flight.tmp")
            try bytesSameSize.write(to: stagedTemp, options: .atomic)
            _ = try await copiesStore.removeCopy(id: pendingEntry.id)
            #expect(await copiesStore.item(id: pendingEntry.id)?.pendingCopy == false)
            let lateFinalName = "\(UUID().uuidString).jpg"
            let lateAttached = try await copiesStore.attachStagedKeptCopy(
                entryID: pendingEntry.id,
                stagedTempURL: stagedTemp,
                finalFileName: lateFinalName,
                size: Int64(bytesSameSize.count)
            )
            #expect(lateAttached == false)
            #expect(await copiesStore.item(id: pendingEntry.id)?.keptCopyFileName == nil)
            #expect(!FileManager.default.fileExists(atPath: try #require(copiesStore.keptCopyURL(for: lateFinalName)).path))
            try? FileManager.default.removeItem(at: stagedTemp)

            // 8. Saved project package media is skipped; unsaved scratch project media IS copied.
            let testScratchRoot = dir.appending(path: "TestScratch", directoryHint: .isDirectory)
            let savedPkgMedia = dir.appending(path: "SavedShoot.\(ProjectPackageLayout.fileExtension)/\(ProjectPackageLayout.mediaDirectoryName)/shot.jpg")
            let scratchPkgMedia = testScratchRoot.appending(path: "\(UUID().uuidString).\(ProjectPackageLayout.fileExtension)/\(ProjectPackageLayout.mediaDirectoryName)/shot.jpg")
            try FileManager.default.createDirectory(at: savedPkgMedia.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: scratchPkgMedia.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("saved-project-managed-bytes".utf8).write(to: savedPkgMedia, options: .atomic)
            try Data("scratch-project-ephemeral-bytes".utf8).write(to: scratchPkgMedia, options: .atomic)
            let savedStat = try fileIdentity(savedPkgMedia)
            let scratchStat = try fileIdentity(scratchPkgMedia)

            #expect(SharedOriginalCopies.isManagedBySavedProject(source: savedPkgMedia, scratchRoot: testScratchRoot))
            #expect(!SharedOriginalCopies.isManagedBySavedProject(source: scratchPkgMedia, scratchRoot: testScratchRoot))

            let savedEntry = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(50),
                isVideo: false,
                originalPath: savedPkgMedia.path,
                originalFileSize: savedStat.size,
                originalModifiedSeconds: savedStat.mtimeSeconds,
                originalModifiedNanoseconds: savedStat.mtimeNanoseconds,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            let scratchEntry = try await copiesStore.record(SharedItem(
                date: baseTime.addingTimeInterval(60),
                isVideo: false,
                originalPath: scratchPkgMedia.path,
                originalFileSize: scratchStat.size,
                originalModifiedSeconds: scratchStat.mtimeSeconds,
                originalModifiedNanoseconds: scratchStat.mtimeNanoseconds,
                destinationID: "whatsapp",
                destinationName: "WhatsApp",
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(in: copiesStore, scratchRoot: testScratchRoot)
            #expect(await copiesStore.item(id: savedEntry.id)?.keptCopyFileName == nil)
            #expect(await copiesStore.item(id: savedEntry.id)?.pendingCopy == false)
            #expect(await copiesStore.item(id: scratchEntry.id)?.keptCopyFileName != nil)

            // 9. Cap eviction deletes unreferenced copies AND keeps a copy shared between an evicted
            // entry and a surviving entry.
            let tinyCapStore = SharedHistoryStore(
                file: dir.appending(path: "tiny-cap/shared.json"),
                limit: 2
            )
            let capSharedFile = dir.appending(path: "cap-shared.jpg")
            let capOtherFile = dir.appending(path: "cap-other.jpg")
            let capThirdFile = dir.appending(path: "cap-third.jpg")
            try Data("cap-shared-bytes".utf8).write(to: capSharedFile, options: .atomic)
            try Data("cap-other-bytes-longer".utf8).write(to: capOtherFile, options: .atomic)
            try Data("cap-third-bytes-even-longer".utf8).write(to: capThirdFile, options: .atomic)
            let capSharedStat = try fileIdentity(capSharedFile)
            let capOtherStat = try fileIdentity(capOtherFile)
            let capThirdStat = try fileIdentity(capThirdFile)

            let evictedShared = try await tinyCapStore.record(SharedItem(
                date: baseTime,
                isVideo: false,
                originalPath: capSharedFile.path,
                originalFileSize: capSharedStat.size,
                originalModifiedSeconds: capSharedStat.mtimeSeconds,
                originalModifiedNanoseconds: capSharedStat.mtimeNanoseconds,
                destinationID: "whatsapp",
                pendingCopy: true
            ))
            let survivingShared = try await tinyCapStore.record(SharedItem(
                date: baseTime.addingTimeInterval(120),
                isVideo: false,
                originalPath: capSharedFile.path,
                originalFileSize: capSharedStat.size,
                originalModifiedSeconds: capSharedStat.mtimeSeconds,
                originalModifiedNanoseconds: capSharedStat.mtimeNanoseconds,
                destinationID: "instagram-feed",
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(in: tinyCapStore)
            let sharedCapCopyName = try #require(await tinyCapStore.item(id: evictedShared.id)?.keptCopyFileName)
            #expect(await tinyCapStore.item(id: survivingShared.id)?.keptCopyFileName == sharedCapCopyName)

            // Adding a 3rd entry evicts `evictedShared`, while `survivingShared` keeps `sharedCapCopyName` alive.
            _ = try await tinyCapStore.record(SharedItem(
                date: baseTime.addingTimeInterval(240),
                isVideo: false,
                originalPath: capOtherFile.path,
                originalFileSize: capOtherStat.size,
                originalModifiedSeconds: capOtherStat.mtimeSeconds,
                originalModifiedNanoseconds: capOtherStat.mtimeNanoseconds,
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(in: tinyCapStore)
            #expect(await tinyCapStore.item(id: evictedShared.id) == nil)
            #expect(await tinyCapStore.item(id: survivingShared.id) != nil)
            #expect(FileManager.default.fileExists(atPath: try #require(tinyCapStore.keptCopyURL(for: sharedCapCopyName)).path))

            // Adding a 4th entry evicts `survivingShared` too, so `sharedCapCopyName` is now deleted.
            _ = try await tinyCapStore.record(SharedItem(
                date: baseTime.addingTimeInterval(360),
                isVideo: false,
                originalPath: capThirdFile.path,
                originalFileSize: capThirdStat.size,
                originalModifiedSeconds: capThirdStat.mtimeSeconds,
                originalModifiedNanoseconds: capThirdStat.mtimeNanoseconds,
                pendingCopy: true
            ))
            #expect(!FileManager.default.fileExists(atPath: try #require(tinyCapStore.keptCopyURL(for: sharedCapCopyName)).path))

            // 10. Symlinked Originals/ is refused for reads, writes and deletes, and the target's files survive.
            let symlinkStateDir = dir.appending(path: "symlink-originals-state", directoryHint: .isDirectory)
            let symlinkTargetDir = dir.appending(path: "symlink-originals-target", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: symlinkStateDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: symlinkTargetDir, withIntermediateDirectories: true)
            let targetPrecious = symlinkTargetDir.appending(path: "precious.jpg")
            let targetUUIDFile = symlinkTargetDir.appending(path: "\(UUID().uuidString).jpg")
            try Data("precious-user-file".utf8).write(to: targetPrecious, options: .atomic)
            try Data("uuid-named-user-file".utf8).write(to: targetUUIDFile, options: .atomic)
            let symlinkStore = SharedHistoryStore(file: symlinkStateDir.appending(path: "shared.json"))
            try FileManager.default.createSymbolicLink(at: symlinkStore.originalsDirectory, withDestinationURL: symlinkTargetDir)

            let symlinkEntry = try await symlinkStore.record(SharedItem(
                date: baseTime,
                isVideo: false,
                originalPath: capOtherFile.path,
                originalFileSize: capOtherStat.size,
                originalModifiedSeconds: capOtherStat.mtimeSeconds,
                originalModifiedNanoseconds: capOtherStat.mtimeNanoseconds,
                keptCopyFileName: targetUUIDFile.lastPathComponent,
                keptCopySize: 20,
                pendingCopy: true
            ))
            await SharedOriginalCopies.drainPending(in: symlinkStore)
            #expect(await symlinkStore.totalCopiesBytes() == 0)
            #expect(symlinkStore.resolve(symlinkEntry).keptCopyURL == nil)
            _ = try await symlinkStore.removeAllCopies()
            try await symlinkStore.clear()
            #expect(FileManager.default.fileExists(atPath: targetPrecious.path))
            #expect(FileManager.default.fileExists(atPath: targetUUIDFile.path))

            // 11. Damaged shared.json set aside: cleanup preserves unreferenced copies, totalCopiesBytes counts
            // them, and removeAllCopies deletes them.
            let damagedStateDir = dir.appending(path: "damaged-copies-state", directoryHint: .isDirectory)
            let damagedStore = SharedHistoryStore(file: damagedStateDir.appending(path: "shared.json"))
            try FileManager.default.createDirectory(at: damagedStore.originalsDirectory, withIntermediateDirectories: true)
            let survivingCopyFile = damagedStore.originalsDirectory.appending(path: "\(UUID().uuidString).jpg")
            let survivingCopyBytes = Data("only-remaining-original".utf8)
            try survivingCopyBytes.write(to: survivingCopyFile, options: .atomic)
            try Data("{ damaged".utf8).write(to: damagedStore.file, options: .atomic)
            // Trigger damaged-file recovery by recording a fresh entry, then run cleanup.
            _ = try await damagedStore.record(SharedItem(date: baseTime, isVideo: false, originalPath: capOtherFile.path))
            await SharedOriginalCopies.drainPending(in: damagedStore)
            #expect(FileManager.default.fileExists(atPath: survivingCopyFile.path))
            #expect(await damagedStore.totalCopiesBytes() == Int64(survivingCopyBytes.count))
            _ = try await damagedStore.removeAllCopies()
            #expect(!FileManager.default.fileExists(atPath: survivingCopyFile.path))
            #expect(await damagedStore.totalCopiesBytes() == 0)
        }
    }

    // MARK: - Kept copies of shared originals

    private static let shareTime = Date(timeIntervalSince1970: 1_750_000_000)

    private static func write(_ contents: Data, to file: URL, modified seconds: TimeInterval = 0) throws {
        try contents.write(to: file, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: shareTime.addingTimeInterval(seconds)], ofItemAtPath: file.path)
    }

    /// Records `file` as it is now, `seconds` after `shareTime`, with its copy still to be made.
    @discardableResult
    private static func share(
        _ file: URL, in store: SharedHistoryStore, after seconds: TimeInterval = 0, to destination: String = "whatsapp"
    ) async throws -> SharedItem {
        let stat = try #require(SharedHistoryStore.regularFileStat(at: file))
        return try await store.record(SharedItem(
            date: shareTime.addingTimeInterval(seconds),
            isVideo: false,
            originalPath: file.path,
            originalFileSize: stat.size,
            originalModifiedSeconds: stat.mtimeSeconds,
            originalModifiedNanoseconds: stat.mtimeNanoseconds,
            destinationID: destination,
            pendingCopy: true
        ))
    }

    private static func keptBytes(of id: UUID, in store: SharedHistoryStore) async throws -> Data {
        let name = try #require(await store.item(id: id)?.keptCopyFileName)
        return try Data(contentsOf: try #require(store.keptCopyURL(for: name)))
    }

    private static func files(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != ".copy.lock" }
    }

    @Test func sharedPicksKeepTheirOwnFramesAfterCardRemovalAndRecovery() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-picks") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"))
            let card = dir.appending(path: "card")
            let package = dir.appending(path: "draft.luttyproj")
            let output = dir.appending(path: "delivery.jpg")
            try Self.write(Data("finished".utf8), to: output)
            var refs: [ProjectMediaRef] = []
            var picks: [URL] = []
            var bytes: [UUID: Data] = [:]
            for view in ["left", "right"] {
                let folder = card.appending(path: view)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let pick = folder.appending(path: "pick.tiff")
                picks.append(pick)
                let parent = UUID()
                for name in ["pick.tiff", "1.arw", "2.arw", "3.arw"] {
                    let url = folder.appending(path: name)
                    // Identical first exposures may share storage but need distinct project references.
                    let data = Data((name == "1.arw" ? name : view + name).utf8)
                    try Self.write(data, to: url)
                    let ref = ProjectPathResolver.makeMediaRef(
                        for: url, packageURL: package, id: url == pick ? parent : UUID(),
                        roleHint: url == pick ? nil : "source-for:" + parent.uuidString
                    )
                    refs.append(ref)
                    bytes[ref.id] = data
                }
            }
            let manifest = ProjectManifest(name: "Draft", kind: .mediaEdit, mediaItems: refs)
            let draft = try await ProjectPackageStore.create(at: package, manifest: manifest)
            await draft.libraryStore.checkpointAndClose()
            let single = try #require(await SharedHistoryStore.recordShareOffMain(
                store: store, source: picks[0], outputs: [output], edit: .init(strength: 0.4),
                destinationID: "whatsapp", destinationName: nil, projectID: manifest.id, projectPath: package.path
            ))
            #expect(Set(single.sources.compactMap(\.mediaID)) == Set(refs.prefix(4).map(\.id)))
            let reel = ProjectUnifyState(commit: UnifyCommit(files: picks, options: UnifyOptions()))
            let saved = try #require(await SharedHistoryStore.recordShareOffMain(
                store: store, source: picks[0], outputs: [output], edit: .init(strength: 0.4),
                destinationID: nil, destinationName: nil, projectID: manifest.id, projectPath: package.path,
                reel: reel, reelInputs: picks.map { SharedReelInput(UnifySource(url: $0)) }, projectMedia: refs
            ))
            await SharedOriginalCopies.drainPending(in: store)
            try FileManager.default.removeItem(at: card)
            try FileManager.default.removeItem(at: package)
            let item = try #require(await store.item(id: saved.id))
            let entries = await store.resolveSources(item)
            let version = try SharedVersion(item, resolved: entries, restoreDirectory: dir.appending(path: "restore"))
            #expect(version.restored.count == 8)
            #expect(version.edits.first?.strength == 0.4)
            let root = dir.appending(path: "scratch")
            var scratch = try await ScratchProjectManager.createScratch(kind: .mediaEdit, root: root)
            var restored = ProjectPathResolver.makeMediaRefs(for: Array(version.media.reversed()), packageURL: scratch.packageURL)
            version.restoreSourceLinks(in: &restored)
            scratch.manifest.mediaItems = restored
            try ProjectPackageStore.saveManifest(scratch.manifest, in: scratch.packageURL)
            await scratch.libraryStore.checkpointAndClose()
            let recovery = try #require(ScratchProjectManager.discoverRecoverableScratchProjects(in: root).first)
            var opened = try await ProjectPackageStore.open(at: recovery.packageURL)
            let moves = try [refs[0], refs[5]].map { ref in
                let old = try #require(restored.first { $0.id == ref.id })
                let from = URL(fileURLWithPath: old.absolutePath)
                let to = dir.appending(path: "moved-" + from.lastPathComponent)
                try FileManager.default.moveItem(at: from, to: to)
                return ProjectRelink.Move(missing: from, replacement: to)
            }
            try await ProjectRelink.perform(moves, in: &opened)
            await opened.libraryStore.checkpointAndClose()
            let reopened = try await ProjectPackageStore.open(at: recovery.packageURL)
            for ref in refs {
                let file = try #require(reopened.resolvedMedia.first { $0.ref.id == ref.id })
                #expect(file.ref.roleHint == ref.roleHint)
                let url = try #require(file.resolvedURL)
                #expect(try Data(contentsOf: url) == bytes[ref.id])
            }
            let nextOutput = dir.appending(path: "second.jpg")
            try Self.write(Data("new version".utf8), to: nextOutput)
            let second = try #require(await SharedHistoryStore.recordShareOffMain(
                store: store, source: moves[0].replacement, outputs: [nextOutput], edit: .init(strength: 0.7),
                destinationID: "instagram", destinationName: nil, projectID: reopened.manifest.id,
                projectPath: reopened.packageURL.path
            ))
            #expect(Set(second.sources.compactMap(\.mediaID)) == Set(refs.prefix(4).map(\.id)))
            #expect(await store.item(id: single.id)?.edit.strength == 0.4)
            await reopened.libraryStore.checkpointAndClose()
            #expect(try Data(contentsOf: output) == Data("finished".utf8))
        }
    }

    @Test func sharedReelKeepsEveryOriginalAndRepeatedShot() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-reel") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"), limit: 1)
            let first = dir.appending(path: "first.jpg")
            let second = dir.appending(path: "second.mov")
            let output = dir.appending(path: "delivered.mp4")
            try Self.write(Data("photo".utf8), to: first)
            try Self.write(Data("source".utf8), to: second)
            try Self.write(Data("result".utf8), to: output)
            let files = [first, second, second]
            var options = UnifyOptions()
            options.canvas = .portrait1080
            options.shotIDs = options.resolvedShotIDs(for: files)
            let lastID = try #require(options.shotIDs?.last)
            options.shots[lastID] = UnifyShotSettings(sourceStart: 0.4, duration: 0.3)
            let reel = ProjectUnifyState(commit: UnifyCommit(files: files, options: options))
            let match = ShotMatchLayer(reference: ShotMatchReference(path: second.path))
            let inputs = files.map { url in
                SharedReelInput(UnifySource(url: url), edit: .init(
                    strength: url == first ? 0.25 : 0.75, shotMatch: url == first ? match : nil
                ))
            }
            let saved = try #require(await SharedHistoryStore.recordShareOffMain(
                store: store, source: first, outputs: [output], edit: inputs[0].edit,
                destinationID: options.canvas.rawValue, destinationName: "Reel", reel: reel, reelInputs: inputs
            ))
            await SharedOriginalCopies.drainPending(in: store)
            let item = try #require(await store.item(id: saved.id))
            #expect(item.sources.count == 2)
            #expect(!item.needsCopies)
            #expect(await store.totalCopiesBytes() == 11)
            #expect(await store.hasUnlistedCopies() == false)
            try FileManager.default.removeItem(at: second)
            // Only the second file is missing. Pruning must still keep the delivery.
            try await Self.share(first, in: store)
            #expect(await store.item(id: saved.id) != nil)
            #expect(await store.lastOriginals(removing: saved.id).map(\.id) == item.additionalSources.map(\.id))
            let entries = await store.resolveSources(item)
            let version = try SharedVersion(item, resolved: entries, restoreDirectory: dir.appending(path: "restore"))
            let restored = try #require(version.restored.first)
            #expect(try Data(contentsOf: restored) == Data("source".utf8))
            #expect(version.reel?.commit.files.map(\.path) == [first.path, restored.path, restored.path])
            #expect(version.reel?.commit.options.shots[lastID]?.sourceStart == 0.4)
            #expect(version.edits.map(\.strength) == [0.25, 0.75])
            #expect(version.edits[0].shotMatch?.reference.path == restored.path)
            #expect(await store.item(id: saved.id)?.reel == reel)
            #expect(try Data(contentsOf: output) == Data("result".utf8))
            let copy = try #require(entries.last?.keptCopyURL)
            try Data([1]).write(to: copy)
            let missing = await store.resolveSources(item)
            #expect(throws: LuttyError.self) { try SharedVersion(item, resolved: missing) }
            let alias = dir.appending(path: "fake-original.mov")
            try FileManager.default.linkItem(at: output, to: alias)
            #expect(throws: LuttyError.self) {
                try SharedVersion(item, resolved: missing, replacements: [item.additionalSources[0].id: alias])
            }
            #expect(try await store.removeCopy(id: saved.id))
            #expect(await store.totalCopiesBytes() == 0)
        }
    }

    @Test(arguments: [false, true])
    func sharedFilmRelinksWithoutChangingDeliveredEdit(sequence: Bool) async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-film") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"))
            let film = dir.appending(path: "missing.mov")
            let moved = dir.appending(path: "found.mov")
            try Self.write(Data("film".utf8), to: moved)
            let cuts = ClipSequence(path: film.path, clips: [SequenceClip(start: 0.1, end: 0.8)])
            let item = try await store.record(SharedItem(
                isVideo: true, originalPath: film.path, originalFileSize: 4,
                edit: .init(strength: 0.6), clipSequence: sequence ? cuts : nil
            ))
            let entries = await store.resolveSources(item)
            #expect(throws: LuttyError.self) { try SharedVersion(item, resolved: entries) }
            let version = try SharedVersion(item, resolved: entries, replacements: [item.id: moved])
            #expect(version.media == [moved])
            #expect(version.sequence?.path == (sequence ? moved.path : nil))
            #expect(version.sequence?.clips == (sequence ? cuts.clips : nil))
            var changed = version.edits[0]
            changed.strength = 0.2
            #expect(changed != item.edit)
            #expect(await store.item(id: item.id)?.edit.strength == 0.6)
            #expect(await store.item(id: item.id)?.clipSequence == (sequence ? cuts : nil))
        }
    }

    @Test func eachVersionOfASharedOriginalKeepsItsOwnCopy() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-versions") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"))
            let one = Data("version-one".utf8)
            let two = Data("version-two".utf8)

            let photo = dir.appending(path: "photo.jpg")
            try Self.write(one, to: photo)
            let first = try await Self.share(photo, in: store)
            await SharedOriginalCopies.drainPending(in: store)
            try Self.write(two, to: photo, modified: 5)
            let second = try await Self.share(photo, in: store, after: 10)
            #expect(second.id != first.id)
            await SharedOriginalCopies.drainPending(in: store)
            #expect(try await Self.keptBytes(of: first.id, in: store) == one)
            #expect(try await Self.keptBytes(of: second.id, in: store) == two)
            // The same version again is the same entry.
            #expect(try await Self.share(photo, in: store, after: 20).id == second.id)

            // The file changed before its first version could be copied. That version is lost, and the new one isn't.
            let quick = dir.appending(path: "quick.jpg")
            try Self.write(one, to: quick)
            let lost = try await Self.share(quick, in: store)
            try Self.write(two, to: quick, modified: 5)
            let kept = try await Self.share(quick, in: store, after: 10)
            #expect(kept.id != lost.id)
            await SharedOriginalCopies.drainPending(in: store)
            let lostEntry = try #require(await store.item(id: lost.id))
            #expect(lostEntry.keptCopyFileName == nil && !lostEntry.pendingCopy)
            #expect(try await Self.keptBytes(of: kept.id, in: store) == two)

            // Files that differ only after the first 64 KB aren't the same.
            let long = Data(repeating: 1, count: 70_000)
            var other = long
            other[69_999] = 2
            let longFile = dir.appending(path: "long.jpg")
            let otherFile = dir.appending(path: "other.jpg")
            try Self.write(long, to: longFile)
            try Self.write(other, to: otherFile)
            let longEntry = try await Self.share(longFile, in: store)
            let otherEntry = try await Self.share(otherFile, in: store)
            await SharedOriginalCopies.drainPending(in: store)
            #expect(try await Self.keptBytes(of: longEntry.id, in: store) == long)
            #expect(try await Self.keptBytes(of: otherEntry.id, in: store) == other)
        }
    }

    /// Holds `.copy.lock` as another process would, until the drainer waits for it.
    private actor CopyLockHolder {
        private var descriptor: Int32
        private(set) var pauses = 0

        init(originals: URL) throws {
            try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
            let opened = Darwin.open(originals.appending(path: ".copy.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            let locked = opened >= 0 && flock(opened, LOCK_EX | LOCK_NB) == 0
            try #require(locked)
            descriptor = opened
        }

        func pause() {
            pauses += 1
            if descriptor >= 0 { _ = Darwin.close(descriptor) }
            descriptor = -1
        }
    }

    @Test func sharedCopiesWaitForAnotherCopierAndForACardThatIsAway() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-waiting") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"))
            let photo = dir.appending(path: "photo.jpg")
            try Self.write(Data("photo".utf8), to: photo)
            let entry = try await Self.share(photo, in: store)

            let holder = try CopyLockHolder(originals: store.originalsDirectory)
            #expect(await SharedOriginalCopies.drainPending(in: store) == .lockHeld)
            #expect(await store.item(id: entry.id)?.pendingCopy == true)
            let drainer = SharedOriginalCopyDrainer(pauseWhileLockIsHeld: { await holder.pause() })
            await drainer.kick(store: store)
            await drainer.waitUntilIdle()
            #expect(try await Self.keptBytes(of: entry.id, in: store) == Data("photo".utf8))
            #expect(await holder.pauses == 1)

            // A card that is away keeps its place, and doesn't hold up the others.
            let away = try await store.record(SharedItem(
                date: Self.shareTime, isVideo: false,
                originalPath: "/Volumes/LuttyMissingCard-\(UUID().uuidString)/DCIM/IMG_1.jpg", pendingCopy: true))
            let photo2 = dir.appending(path: "photo2.jpg")
            try Self.write(Data("photo2".utf8), to: photo2)
            let here = try await Self.share(photo2, in: store)
            #expect(await SharedOriginalCopies.drainPending(in: store) == .finished)
            #expect(await store.item(id: away.id)?.pendingCopy == true)
            #expect(try await Self.keptBytes(of: here.id, in: store) == Data("photo2".utf8))

            // A list that can't be written ends the pass, and leaves no copy behind that nothing lists.
            let photo3 = dir.appending(path: "photo3.jpg")
            try Self.write(Data("photo3".utf8), to: photo3)
            let blocked = try await Self.share(photo3, in: store)
            let state = store.file.deletingLastPathComponent()
            let copies = try Self.files(in: store.originalsDirectory).count
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: state.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path) }
            #expect(await SharedOriginalCopies.drainPending(in: store) == .stopped)
            #expect(await store.item(id: blocked.id)?.pendingCopy == true)
            #expect(try Self.files(in: store.originalsDirectory).count == copies)
        }
    }

    @Test func aCopyThatStopsHalfWayNeverCountsAsKept() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-half") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"))
            let photo = dir.appending(path: "photo.jpg")
            try Self.write(Data(repeating: 7, count: 4096), to: photo)
            let entry = try await Self.share(photo, in: store)
            // The space is checked once the original is open and its size is known. Then half of it goes away.
            await SharedOriginalCopies.drainPending(in: store, allowClone: false, minimumFreeBytes: 0, freeSpaceProvider: { _ in
                _ = Darwin.truncate(photo.path, 2048)
                return .max
            })
            #expect(try Data(contentsOf: photo).count == 2048)

            let after = try #require(await store.item(id: entry.id))
            #expect(after.keptCopyFileName == nil && after.keptCopySize == nil)
            #expect(await store.resolveForOpen(after).hasKeptCopy == false)
            #expect(await store.totalCopiesBytes() == 0)
            #expect(try Self.files(in: store.originalsDirectory).isEmpty)
        }
    }

    @Test func aLockedOriginalGetsACopyThatCanBeRemoved() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-locked") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"))
            let photo = dir.appending(path: "locked.jpg")
            try Self.write(Data("locked".utf8), to: photo)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: photo.path)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: photo.path) }

            let entry = try await Self.share(photo, in: store)
            await SharedOriginalCopies.drainPending(in: store)
            #expect(try await Self.keptBytes(of: entry.id, in: store) == Data("locked".utf8))
            #expect(try Self.files(in: store.originalsDirectory).count == 1)
            _ = try await store.remove(id: entry.id)
            #expect(try Self.files(in: store.originalsDirectory).isEmpty)
        }
    }

    @Test func theLastOriginalOutlivesTheLimitAndIsAskedAbout() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-shared-last") { dir in
            let store = SharedHistoryStore(file: dir.appending(path: "state/shared.json"), limit: 2)
            var entries: [SharedItem] = []
            for index in 0..<4 {
                let photo = dir.appending(path: "photo-\(index).jpg")
                try Self.write(Data("photo-\(index)".utf8), to: photo)
                entries.append(try await Self.share(photo, in: store, after: Double(index)))
                await SharedOriginalCopies.drainPending(in: store)
                // The card of the first one is wiped.
                if index == 0 { try FileManager.default.removeItem(at: photo) }
            }
            #expect(await store.load().map(\.id) == [entries[3].id, entries[2].id, entries[0].id])
            #expect(try await Self.keptBytes(of: entries[0].id, in: store) == Data("photo-0".utf8))
            #expect(await store.lastOriginals().map(\.id) == [entries[0].id])
            #expect(await store.lastOriginals(removing: entries[0].id).map(\.id) == [entries[0].id])
            #expect(await store.lastOriginals(removing: entries[2].id).isEmpty)

            // Two entries use one copy, so removing one of them loses nothing.
            let pairStore = SharedHistoryStore(file: dir.appending(path: "pair/shared.json"))
            let photo = dir.appending(path: "pair.jpg")
            try Self.write(Data("pair".utf8), to: photo)
            let one = try await Self.share(photo, in: pairStore)
            try await Self.share(photo, in: pairStore, to: "instagram-feed")
            await SharedOriginalCopies.drainPending(in: pairStore)
            try FileManager.default.removeItem(at: photo)
            #expect(await pairStore.lastOriginals(removing: one.id).isEmpty)
            #expect(await pairStore.lastOriginals().count == 1)

            // A camera file still in the cache will be deleted without asking, so its copy is already the last original.
            let cache = URL.cachesDirectory.appending(path: "lutty-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: cache) }
            let shot = cache.appending(path: "shot.jpg")
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try Self.write(Data("shot".utf8), to: shot)
            let cacheStore = SharedHistoryStore(file: dir.appending(path: "cache/shared.json"))
            let cached = try await Self.share(shot, in: cacheStore)
            #expect(await cacheStore.resolveForOpen(cached).isOriginalAvailable)
            await SharedOriginalCopies.drainPending(in: cacheStore)
            #expect(await cacheStore.lastOriginals(removing: cached.id).map(\.id) == [cached.id])

            // Clear List and Remove All Copies also delete copies that no entry uses.
            #expect(await pairStore.hasUnlistedCopies() == false)
            try Data("unlisted".utf8).write(to: pairStore.originalsDirectory.appending(path: "\(UUID().uuidString).jpg"))
            #expect(await pairStore.hasUnlistedCopies())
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
