import Foundation
import LuttyCore
import LuttyProject
import LuttyTestSupport
import Testing

/// Closing, trashing and reopening projects: nothing a person made is ever removed for good without asking.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectSafetyTests {

    // MARK: - Closing

    @Test func onlyUntouchedProjectsAreRemovedWithoutTheTrash() {
        let choices: [UnsavedProjectChoice?] = [.save, .dontSave, .cancel, nil]
        for choice in choices {
            #expect(ProjectClosePolicy.disposal(neverSaved: false, hasUserChanges: true, choice: choice) == .keep)
            #expect(ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: false, choice: choice) == .removeUntouched)
        }
        #expect(ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: true, choice: .dontSave) == .moveToTrash)
        #expect(ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: true, choice: .save) == .keep)
        #expect(ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: true, choice: .cancel) == .keep)
        // Nobody was asked, for example after a crash: keep the work.
        #expect(ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: true) == .keep)
        #expect(ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: true, isCaptureSession: true) == .removeUntouched)
        #expect(ProjectClosePolicy.disposal(neverSaved: false, hasUserChanges: true, isCaptureSession: true) == .keep)
    }

    @Test func practiceProjectsNeverWaitAsUnsavedWork() {
        func disposal(changed: Bool = true, neverSaved: Bool = true, choice: UnsavedProjectChoice? = nil) -> ProjectDisposal {
            ProjectClosePolicy.disposal(neverSaved: neverSaved, hasUserChanges: changed, isPractice: true,
                                        choice: choice, dontSave: .keepCopy)
        }
        #expect(disposal() == .moveToTrash)
        #expect(disposal(changed: false) == .removeUntouched)
        // Once it is saved it is a project like any other.
        #expect(disposal(neverSaved: false) == .keep)
        #expect(disposal(choice: .save) == .keep)
    }

    @Test func dontSaveDoesWhatTheSettingSays() {
        func disposal(_ setting: DontSaveChoice, choice: UnsavedProjectChoice? = .dontSave, changed: Bool = true)
            -> ProjectDisposal {
            ProjectClosePolicy.disposal(neverSaved: true, hasUserChanges: changed, choice: choice, dontSave: setting)
        }
        #expect(DontSaveChoice.standard == .moveToTrash)
        #expect(disposal(.moveToTrash) == .moveToTrash)
        #expect(!disposal(.moveToTrash).keepsFiles)
        #expect(disposal(.keepCopy) == .keepToRecover)
        #expect(disposal(.keepCopy).keepsFiles && ProjectDisposal.keep.keepsFiles)
        // The setting is only about Don’t Save.
        #expect(disposal(.keepCopy, choice: .cancel) == .keep)
        #expect(disposal(.keepCopy, changed: false) == .removeUntouched)
        #expect(ProjectClosePolicy.disposal(
            neverSaved: false, hasUserChanges: true, choice: .dontSave, dontSave: .moveToTrash) == .keep)
    }

    @Test func theQuestionSaysWhatDontSaveWillDo() {
        for quitting in [false, true] {
            let trash = UnsavedProjectQuestion(projectName: "Holiday", quitting: quitting, dontSave: .moveToTrash)
            #expect(trash.title.contains("‘Holiday’") && trash.title.contains("quitting") == quitting)
            #expect(trash.message.contains("Trash") && trash.dontSaveIsDestructive)

            let copy = UnsavedProjectQuestion(projectName: "Holiday", quitting: quitting, dontSave: .keepCopy)
            #expect(copy.message.contains("Project Hub") && !copy.message.contains("Trash"))
            #expect(!copy.dontSaveIsDestructive)
        }
    }

    @Test func oneQuestionCoversEverythingLive() throws {
        #expect(LiveWorkQuestion(action: .quit, recording: .none, isOnAir: false) == nil)
        #expect(LiveWorkQuestion(action: .closeProject, recording: .none, isOnAir: false) == nil)

        let onAir = try #require(LiveWorkQuestion(action: .quit, recording: .none, isOnAir: true))
        #expect(onAir.title.contains("on air"))
        #expect(onAir.confirmTitle == "Go Off Air and Quit")

        let both = try #require(LiveWorkQuestion(action: .quit, recording: .running, isOnAir: true))
        #expect(both.title.contains("on air") && both.title.contains("recording"))
        #expect(both.message.contains("Nothing recorded so far is lost"))

        let closing = try #require(LiveWorkQuestion(action: .closeProject, recording: .running, isOnAir: false))
        #expect(closing.confirmTitle == "Stop Recording and Close")
        #expect(!closing.title.contains("Quit"))
    }

    @Test func subtitleSaysNotSavedOnlyAfterAChange() {
        let kind = ProjectKind.reel
        #expect(kind.windowSubtitle(projectName: "Holiday", neverSaved: true, hasUserChanges: false) == "Reel")
        #expect(kind.windowSubtitle(projectName: "Holiday", neverSaved: true, hasUserChanges: true) == "Reel · Not saved yet")
        #expect(kind.windowSubtitle(projectName: "Holiday", neverSaved: false, hasUserChanges: true) == "Reel")
        #expect(kind.windowSubtitle(projectName: kind.untitledName, neverSaved: true, hasUserChanges: false).isEmpty)
        #expect(kind.windowSubtitle(projectName: kind.untitledName, neverSaved: true, hasUserChanges: true) == "Not saved yet")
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

    @Test func launchLeavesAProjectNobodyWantedSavedInTheHub() {
        let draft = Self.unsaved("Draft", modified: 300)
        let older = Self.unsaved("Older Draft", modified: 200)
        let recent = Self.recent("Recent", opened: 100)
        func destination(_ unsaved: [ScratchProjectSummary], declined: Set<UUID>) -> ProjectStartupPolicy.Destination {
            ProjectStartupPolicy.destination(
                reopensLastProject: true, recents: [recent], unsaved: unsaved, declined: declined,
                isOpenElsewhere: { _ in false })
        }
        #expect(destination([draft], declined: []) == .project(draft.packageURL))
        #expect(destination([draft], declined: [draft.id]) == .project(URL(filePath: "/tmp/Recent.luttyproj")))
        #expect(destination([draft, older], declined: [draft.id]) == .project(older.packageURL))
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
            var batch = LibraryMutationBatch()
            batch.setEdit(LibrarySnapshot.Edit(look: "kept", strength: 0.5), forFilePath: "/tmp/a.jpg")
            try await project.libraryStore.saveMutations(batch)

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
            let key = LibraryPathKey.normalizedFilePath("/tmp/a.jpg")
            let slice = try await reopened.libraryStore.loadFiles([key])
            #expect(slice.edits[key]?.look == "kept")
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

            var batch = LibraryMutationBatch()
            batch.setEdit(LibrarySnapshot.Edit(look: "late", strength: 1), forFilePath: "/tmp/a.jpg")
            await #expect(throws: (any Error).self) { try await project.libraryStore.saveMutations(batch) }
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

    // MARK: - Export defaults

    private static func decodeExport(_ json: String) throws -> ProjectExportConfiguration {
        try JSONDecoder().decode(ProjectExportConfiguration.self, from: Data(json.utf8))
    }

    @Test func newProjectsStartAtOriginalSizeWithoutLocation() {
        for kind in ProjectKind.allCases {
            let settings = ProjectExportConfiguration.defaultConfiguration(for: kind).mediaEdit
            #expect(settings.stripGPS)
            #expect(settings.photoPresetID == ExportPresetCatalog.originalID)
            #expect(settings.videoPresetID == ExportPresetCatalog.originalID)
            #expect(settings.activePresetID == ExportPresetCatalog.originalID)
        }
    }

    /// A settings folder and saved presets of its own, so nothing here reads the person's.
    private static func withSettings(
        _ body: (SettingsStore, UserExportPresetStore) throws -> Void
    ) throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "lutty-new-project-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(SettingsStore(directory: folder),
                 UserExportPresetStore(fileURL: folder.appending(path: "ExportPresets.json")))
    }

    private static func mediaEdit(
        _ kind: ProjectKind, _ settings: SettingsStore, _ presets: UserExportPresetStore
    ) -> MediaEditExportSettings {
        ProjectExportConfiguration.newProject(kind, defaults: .current(store: settings, savedPresets: presets)).mediaEdit
    }

    @Test func newProjectsFollowTheSettings() throws {
        try Self.withSettings { settings, presets in
            #expect(NewProjectExportDefaults.current(store: settings, savedPresets: presets) == .standard)
            for kind in ProjectKind.allCases {
                #expect(ProjectExportConfiguration.newProject(kind, defaults: .standard) == .defaultConfiguration(for: kind))
            }

            _ = try settings.set(.string("include"), for: ExportLocationChoice.settingKey)
            _ = try settings.set(.string("web-2048"), for: FirstExportPreset.photoSettingKey)
            _ = try settings.set(.string("youtube-4k"), for: FirstExportPreset.videoSettingKey)
            let edit = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(!edit.stripGPS)
            #expect(edit.photoPresetID == "web-2048" && edit.videoPresetID == "youtube-4k")
            #expect(edit.activePresetID == "web-2048")
            #expect(Self.mediaEdit(.reel, settings, presets).activePresetID == "youtube-4k")

            // Projects saved earlier never read the settings.
            #expect(try Self.decodeExport("{}").mediaEdit.photoPresetID == "instagram-feed")
        }
    }

    @Test func lastUsedIsRememberedForEachKind() throws {
        try Self.withSettings { settings, presets in
            for key in [FirstExportPreset.photoSettingKey, FirstExportPreset.videoSettingKey] {
                _ = try settings.set(.string("lastUsed"), for: key)
            }
            // Nothing exported yet.
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).photoPresetID == ExportPresetCatalog.originalID)

            LastExportPresets.record("print-4x6", kind: .photo, in: settings.directory)
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).photoPresetID == "print-4x6")
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).videoPresetID == ExportPresetCatalog.originalID)

            LastExportPresets.record("instagram-reel", kind: .video, in: settings.directory)
            let both = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(both.photoPresetID == "print-4x6" && both.videoPresetID == "instagram-reel")
        }
    }

    @Test func aSavedPresetBringsItsOwnChoicesAndAMissingOneBecomesOriginal() throws {
        try Self.withSettings { settings, presets in
            let saved = try presets.save(UserExportPreset(
                name: "Client", mediaKind: .photo, basePreset: "web-2048", aspect: "keep",
                includeLocation: false, includeMetadata: false, settings: ["dpi": "240"]))
            _ = try settings.set(.string("include"), for: ExportLocationChoice.settingKey)
            _ = try settings.set(.string(saved.id), for: FirstExportPreset.photoSettingKey)
            let edit = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(edit.photoPresetID == saved.id && edit.activePresetID == saved.id)
            #expect(edit.stripGPS && !edit.includeMetadata && edit.dpi == 240 && edit.aspect == "keep")

            // For the other kind, or once deleted, it can't be used.
            _ = try settings.set(.string(saved.id), for: FirstExportPreset.videoSettingKey)
            #expect(Self.mediaEdit(.reel, settings, presets).activePresetID == ExportPresetCatalog.originalID)
            _ = try settings.set(.string("user:deleted"), for: FirstExportPreset.photoSettingKey)
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).activePresetID == ExportPresetCatalog.originalID)
        }
    }

    @Test func savedProjectsKeepTheDefaultsTheyWereSavedUnder() async throws {
        for json in ["{}", #"{"mediaEdit": {}}"#] {
            let old = try Self.decodeExport(json).mediaEdit
            #expect(!old.stripGPS)
            #expect(old.photoPresetID == "instagram-feed")
            #expect(old.videoPresetID == "instagram-reel")
            #expect(old.activePresetID == "instagram-feed")
        }
        #expect(try Self.decodeExport(#"{"mediaEdit": {"stripGPS": true}}"#).mediaEdit.stripGPS)
        #expect(try !Self.decodeExport(#"{"mediaEdit": {"stripGPS": false}}"#).mediaEdit.stripGPS)

        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-proj-old-export") { root in
            let package = root.appending(path: "Old.luttyproj", directoryHint: .isDirectory)
            let created = try await ProjectPackageStore.create(
                at: package, manifest: ProjectManifest(name: "Old", kind: .reel),
                exportConfiguration: .defaultConfiguration(for: .reel), overwrite: false)
            await created.libraryStore.close()
            try FileManager.default.removeItem(at: package.appending(path: ProjectPackageLayout.exportConfigFileName))
            let opened = try await ProjectPackageStore.open(at: package)
            #expect(!opened.exportConfiguration.mediaEdit.stripGPS)
            #expect(opened.exportConfiguration.mediaEdit.activePresetID == "instagram-reel")
            await opened.libraryStore.close()
        }
    }

    @Test func exportSummarySaysWhenLocationIsIncluded() {
        func plan(
            _ mode: MediaEditExportMode, stripGPS: Bool, metadata: Bool = true, video: Bool = false, set: Bool? = nil
        ) -> ProjectExportPlan {
            var config = ProjectExportConfiguration.defaultConfiguration(for: .mediaEdit)
            config.mediaEdit.mode = mode
            config.mediaEdit.stripGPS = stripGPS
            config.mediaEdit.includeMetadata = metadata
            return ProjectExportPlan.resolveMediaEdit(
                projectName: "Trip", packageURL: URL(filePath: "/tmp/Trip.luttyproj"), isScratch: false, config: config,
                scopedFiles: [ProjectExportScopedFile(name: video ? "A.mov" : "A.jpg", isVideo: video)],
                currentFileName: nil, exportSetName: "Set", exportSetOutputCount: 1,
                photoPresetTitle: "Original Size", videoPresetTitle: "Original Size",
                activePresetTitle: "Original Size", exportSetIncludesLocation: set)
        }
        for mode in MediaEditExportMode.allCases {
            let included = plan(mode, stripGPS: false)
            #expect(included.includesLocation)
            #expect(included.consequenceLine.contains("Includes location · → "))
            let left = plan(mode, stripGPS: true)
            #expect(!left.includesLocation)
            #expect(!left.consequenceLine.contains(ProjectExportPlan.includesLocationNote))
        }
        // Leaving out all metadata takes a photo's location with it; videos only have the location switch.
        #expect(!plan(.presets, stripGPS: false, metadata: false).includesLocation)
        #expect(plan(.presets, stripGPS: false, metadata: false, video: true).includesLocation)
        // An export set can make its own choice.
        #expect(plan(.exportSet, stripGPS: true, set: true).includesLocation)
        #expect(!plan(.exportSet, stripGPS: false, set: false).includesLocation)
    }
}
