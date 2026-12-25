import Foundation
import LuttyCore
import LuttyTestSupport
import Testing
import LuttyUnify
import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectExportPlanTests {
    // MARK: - Export destinations

    /// The folder used and the one named on screen agree. A carousel gets a folder of its own.
    @Test func exportsGoToTheFolderThatIsNamed() {
        struct Case {
            var name: String, destination = ProjectExportDestination.projectExportsFolder
            var isSaved = true, isExample = false
            var folder: String, label: String, carouselFolder: String, carouselLabel: String
        }
        let documents = URL.documentsDirectory.path
        let source = URL(fileURLWithPath: "/Users/test/Shoot/IMG_0042.ARW")
        for item in [
            Case(name: "saved project",
                 folder: "/Users/test/Projects/Exports/Summer Trip", label: "Exports/Summer Trip/",
                 carouselFolder: "/Users/test/Projects/Exports/Summer Trip/Summer Trip-carousel",
                 carouselLabel: "Exports/Summer Trip/Summer Trip-carousel/"),
            Case(name: "unsaved project", isSaved: false,
                 folder: "/Users/test/Shoot/export", label: "export/",
                 carouselFolder: "/Users/test/Shoot/export-carousel", carouselLabel: "export-carousel/"),
            // Lutty's own samples are inside the app, where nothing can be written.
            Case(name: "example", isSaved: false, isExample: true,
                 folder: "\(documents)/export", label: "Documents/export/",
                 carouselFolder: "\(documents)/export-carousel", carouselLabel: "Documents/export-carousel/"),
            Case(name: "beside the source", destination: .besideSource,
                 folder: "/Users/test/Shoot/export", label: "export/ beside each source",
                 carouselFolder: "/Users/test/Shoot/export-carousel", carouselLabel: "export-carousel/ beside source"),
            Case(name: "chosen folder", destination: .customFolder(ProjectFolderRef(absolutePath: "/Volumes/Media/Out")),
                 folder: "/Volumes/Media/Out", label: "Out/",
                 carouselFolder: "/Volumes/Media/Out", carouselLabel: "Out/"),
        ] {
            let package = item.isSaved ? URL(fileURLWithPath: "/Users/test/Projects/Summer Trip.luttyproj") : nil
            var config = ProjectExportConfiguration.defaultConfiguration(for: .mediaEdit)
            config.destination = item.destination
            #expect(ProjectExportPlan.resolveDestinationURL(
                configuration: config, projectName: "Summer Trip", packageURL: package, isScratch: !item.isSaved,
                firstSourceURL: source, isBundledExample: item.isExample).path == item.folder, "\(item.name)")
            #expect(ProjectExportPlan.resolveDestinationLabel(
                configuration: config, projectName: "Summer Trip", packageURL: package, isScratch: !item.isSaved,
                isBundledExample: item.isExample) == item.label, "\(item.name)")

            config.mediaEdit.mode = .carousel
            #expect(CarouselBatchPlan.destinationDirectory(
                configuration: config, projectName: "Summer Trip", packageURL: package, isScratch: !item.isSaved,
                firstSourceURL: source, isBundledExample: item.isExample).path == item.carouselFolder, "\(item.name)")
            let plan = ProjectExportPlan.resolveMediaEdit(
                projectName: "Summer Trip", packageURL: package, isScratch: !item.isSaved, config: config,
                scopedFiles: ["1.jpg", "2.jpg"].map { ProjectExportScopedFile(name: $0, isVideo: false) },
                currentFileName: "1.jpg", exportSetName: nil, exportSetOutputCount: 0,
                photoPresetTitle: "Feed", videoPresetTitle: "Reel", activePresetTitle: "Feed",
                isBundledExample: item.isExample)
            #expect(plan.destinationLabel == item.carouselLabel, "\(item.name)")
        }
    }

    // MARK: - Export plans per kind

    private var savedPackage: URL { URL(fileURLWithPath: "/Users/test/Projects/Product Shoot.luttyproj") }

    @Test func mediaEditPlanHandlesSingleMixedCarouselSetAndEmptyScopes() {
        let config = ProjectExportConfiguration.defaultConfiguration(for: .mediaEdit)

        let single = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: config,
            scopedFiles: [ProjectExportScopedFile(name: "IMG_0042.ARW", isVideo: false)],
            currentFileName: "IMG_0042.ARW", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Instagram Feed 4:5", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Instagram Feed 4:5")
        #expect(single.kind == .mediaEdit)
        #expect(single.actionTitle == "Export")
        #expect(single.consequenceLine == "IMG_0042.ARW · Instagram Feed 4:5 · → Exports/Product Shoot/")
        #expect(single.exampleFilename == "IMG_0042.ARW")
        #expect(!single.isBlocked)
        #expect(single.photoCount == 1 && single.videoCount == 0 && single.targetCount == 1)

        let mixedFiles = (1...8).map { ProjectExportScopedFile(name: "P\($0).jpg", isVideo: false) }
            + (1...4).map { ProjectExportScopedFile(name: "V\($0).mov", isVideo: true) }
        let mixed = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: config,
            scopedFiles: mixedFiles, currentFileName: "P1.jpg", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Web Crisp 2048")
        #expect(mixed.actionTitle == "Export 12 Files")
        #expect(mixed.consequenceLine
            == "8 photos → Web Crisp 2048 · 4 videos → YouTube 1080p · → Exports/Product Shoot/")
        #expect(mixed.photoCount == 8 && mixed.videoCount == 4 && mixed.targetCount == 12)

        var carouselConfig = config
        carouselConfig.mediaEdit.mode = .carousel
        let carousel = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: carouselConfig,
            scopedFiles: Array(mixedFiles.prefix(6)), currentFileName: "P1.jpg",
            exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Web Crisp 2048")
        #expect(carousel.actionTitle == "Export Carousel (6 Slides)")
        #expect(carousel.consequenceLine == "Feed 4:5 · Profile Grid order · → Exports/Product Shoot/Product Shoot-carousel/")
        #expect(!carousel.isBlocked)

        // The order named is the one the slides will have, whatever the saved flag asks for.
        let oneSlide = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: carouselConfig,
            scopedFiles: [ProjectExportScopedFile(name: "P1.jpg", isVideo: false)], currentFileName: "P1.jpg",
            exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Web Crisp 2048", carouselOrderTitle: "Library order")
        #expect(oneSlide.actionTitle == "Export Carousel (1 Slide)")
        #expect(oneSlide.consequenceLine.contains("Library order"))
        #expect(oneSlide.blockedReason == ProjectExportPlan.carouselNeedsMoreFiles)

        let bundledExample = ProjectExportPlan.resolveMediaEdit(
            projectName: "Untitled Photo & Video", packageURL: nil, isScratch: true, config: config,
            scopedFiles: [ProjectExportScopedFile(name: "Lavender-Rec709.mp4", isVideo: true)], currentFileName: "Lavender-Rec709.mp4",
            exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "Instagram Feed (4:5)",
            activePresetTitle: "Instagram Feed (4:5)", isBundledExample: true)
        #expect(bundledExample.destinationLabel == "Documents/export/")

        var setConfig = config
        setConfig.mediaEdit.mode = .exportSet
        let exportSet = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: setConfig,
            scopedFiles: Array(mixedFiles.prefix(3)), currentFileName: "P1.jpg",
            exportSetName: "Video + Vertical + Poster", exportSetOutputCount: 9,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Web Crisp 2048")
        #expect(exportSet.actionTitle == "Export Set (9 Outputs)")
        #expect(exportSet.consequenceLine == "Video + Vertical + Poster · 3 files · → Exports/Product Shoot/")
        let oneOutput = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: setConfig,
            scopedFiles: Array(mixedFiles.prefix(1)), currentFileName: "P1.jpg",
            exportSetName: "Poster", exportSetOutputCount: 1,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Web Crisp 2048")
        #expect(oneOutput.actionTitle == "Export Set (1 Output)")

        let empty = ProjectExportPlan.resolveMediaEdit(
            projectName: "Product Shoot", packageURL: savedPackage, isScratch: false, config: config,
            scopedFiles: [], currentFileName: nil, exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Web Crisp 2048", videoPresetTitle: "YouTube 1080p",
            activePresetTitle: "Web Crisp 2048")
        #expect(empty.isBlocked)
        #expect(empty.blockedReason == "Select at least one photo or clip to export.")
        #expect(empty.blockedFixSectionID == "media")
        #expect(empty.targetCount == 0)
    }

    // MARK: - Export defaults

    /// A settings folder and saved presets of its own, so nothing here reads the person's.
    private static func withSettings(
        _ body: (SettingsStore, UserExportPresetStore) throws -> Void
    ) throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-new-project") { folder in
            try body(SettingsStore(directory: folder),
                     UserExportPresetStore(fileURL: folder.appending(path: "ExportPresets.json")))
        }
    }

    private static func mediaEdit(
        _ kind: ProjectKind, _ settings: SettingsStore, _ presets: UserExportPresetStore
    ) -> MediaEditExportSettings {
        ProjectExportConfiguration.newProject(kind, defaults: .current(store: settings, savedPresets: presets)).mediaEdit
    }

    @Test func newProjectsFollowTheSettings() throws {
        try Self.withSettings { settings, presets in
            let original = ExportPresetCatalog.originalID
            #expect(NewProjectExportDefaults.current(store: settings, savedPresets: presets) == .standard)
            for kind in ProjectKind.allCases {
                let standard = ProjectExportConfiguration.newProject(kind, defaults: .standard)
                #expect(standard == .defaultConfiguration(for: kind))
                #expect(standard.mediaEdit.stripGPS)
                #expect([standard.mediaEdit.photoPresetID, standard.mediaEdit.videoPresetID,
                         standard.mediaEdit.activePresetID] == [original, original, original])
            }

            _ = try settings.set(.string("include"), for: ExportLocationChoice.settingKey)
            _ = try settings.set(.string("web-2048"), for: FirstExportPreset.photoSettingKey)
            _ = try settings.set(.string("youtube-4k"), for: FirstExportPreset.videoSettingKey)
            let edit = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(!edit.stripGPS)
            #expect(edit.photoPresetID == "web-2048" && edit.videoPresetID == "youtube-4k")
            #expect(edit.activePresetID == "web-2048" && edit.aspect == "Original")
            #expect(Self.mediaEdit(.reel, settings, presets).activePresetID == "youtube-4k")

            // A new project whose first photo preset is a fixed-frame Instagram preset opens with Fill Frame.
            _ = try settings.set(.string("instagram-feed"), for: FirstExportPreset.photoSettingKey)
            let instagramEdit = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(instagramEdit.activePresetID == "instagram-feed" && instagramEdit.aspect == "set")
            #expect(Self.mediaEdit(.reel, settings, presets).aspect == "Original")

            // Last Used is remembered for photos and videos apart. Nothing is exported yet.
            for key in [FirstExportPreset.photoSettingKey, FirstExportPreset.videoSettingKey] {
                _ = try settings.set(.string("lastUsed"), for: key)
            }
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).photoPresetID == original)
            LastExportPresets.record("print-4x6", kind: .photo, requestedAt: 20, in: settings.directory)
            // One asked for earlier that finishes later doesn't replace it.
            LastExportPresets.record("instagram-feed", kind: .photo, requestedAt: 10, in: settings.directory)
            let photoOnly = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(photoOnly.photoPresetID == "print-4x6" && photoOnly.videoPresetID == original)
            LastExportPresets.record("instagram-reel", kind: .video, requestedAt: 20, in: settings.directory)
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).videoPresetID == "instagram-reel")

            // A saved preset brings its own choices, over the location setting.
            let saved = try presets.save(UserExportPreset(
                name: "Client", mediaKind: .photo, basePreset: "web-2048", aspect: "keep",
                includeLocation: false, includeMetadata: false, settings: ["dpi": "240"]))
            _ = try settings.set(.string(saved.id), for: FirstExportPreset.photoSettingKey)
            let client = Self.mediaEdit(.mediaEdit, settings, presets)
            #expect(client.photoPresetID == saved.id && client.activePresetID == saved.id)
            #expect(client.stripGPS && !client.includeMetadata && client.dpi == 240 && client.aspect == "keep")
            // For the other kind, or once deleted, it can't be used.
            _ = try settings.set(.string(saved.id), for: FirstExportPreset.videoSettingKey)
            #expect(Self.mediaEdit(.reel, settings, presets).activePresetID == original)
            _ = try settings.set(.string("user:deleted"), for: FirstExportPreset.photoSettingKey)
            #expect(Self.mediaEdit(.mediaEdit, settings, presets).activePresetID == original)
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
