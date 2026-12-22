import Foundation
import LuttyCore
import LuttyTestSupport
import Testing
import LuttyUnify
import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectModelAndExportTests {
    // MARK: - ProjectManifest Codable & validation

    private func sampleManifest() -> ProjectManifest {
        ProjectManifest(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            name: "Summer Trip",
            kind: .reel,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_700_100_000),
            mediaStorageMode: .referenced,
            linkedFolder: ProjectFolderRef(
                absolutePath: "/Users/test/Shoot",
                siblingRelativePath: "Shoot",
                includeSubfolders: true
            ),
            mediaItems: [
                ProjectMediaRef(
                    id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
                    siblingRelativePath: "Shoot/Beach.mov",
                    absolutePath: "/Users/test/Shoot/Beach.mov",
                    addedAt: Date(timeIntervalSince1970: 1_700_000_500),
                    roleHint: "clip"
                ),
            ],
            tabOverrides: ProjectTabOverrides(enabled: [.workflows], disabled: [.cull]),
            viewState: ProjectViewState(lastPage: "unify", composeSection: "unify")
        )
    }

    @Test func manifestValidationRejectsEscapingPackageRelativePaths() {
        var escaping = sampleManifest()
        escaping.mediaItems[0].packageRelativePath = "../outside.mov"
        #expect(throws: ProjectError.self) { try escaping.validated() }

        var absolute = sampleManifest()
        absolute.mediaItems[0].packageRelativePath = "/etc/passwd"
        #expect(throws: ProjectError.self) { try absolute.validated() }

        var nested = sampleManifest()
        nested.mediaItems[0].packageRelativePath = "media/sub/../escape.mov"
        #expect(throws: ProjectError.self) { try nested.validated() }

        var inside = sampleManifest()
        inside.mediaItems[0].packageRelativePath = "media/Beach.mov"
        #expect((try? inside.validated()) != nil)

        // Sibling-relative paths may legitimately climb out of the package folder; they are not checked.
        var sibling = sampleManifest()
        sibling.mediaItems[0].siblingRelativePath = "../Shoot/Beach.mov"
        #expect((try? sibling.validated()) != nil)
    }

    // MARK: - Sidecar round-trips

    @Test func aReelClosedBeforeItsFirstMediaSetTheShapeStillWaitsForIt() throws {
        let waiting = ProjectUnifyState(canvasFollowsMedia: true)
        let data = try JSONEncoder().encode(waiting)
        #expect(try JSONDecoder().decode(ProjectUnifyState.self, from: data) == waiting)
    }

    // MARK: - Export destinations

    @Test func destinationResolutionMatchesPlan103Rules() {
        let package = URL(fileURLWithPath: "/Users/test/Projects/Summer Trip.luttyproj")
        let saved = ProjectExportConfiguration.defaultConfiguration(for: .reel)
        let savedURL = ProjectExportPlan.resolveDestinationURL(
            configuration: saved, projectName: "Summer Trip", packageURL: package,
            isScratch: false, firstSourceURL: nil, isBundledExample: false)
        #expect(savedURL.path == "/Users/test/Projects/Exports/Summer Trip")
        #expect(ProjectExportPlan.resolveDestinationLabel(
            configuration: saved, projectName: "Summer Trip", packageURL: package,
            isScratch: false, isBundledExample: false) == "Exports/Summer Trip/")

        let source = URL(fileURLWithPath: "/Users/test/Shoot/IMG_0042.ARW")
        let scratchURL = ProjectExportPlan.resolveDestinationURL(
            configuration: saved, projectName: "Untitled Reel", packageURL: nil,
            isScratch: true, firstSourceURL: source, isBundledExample: false)
        #expect(scratchURL.path == "/Users/test/Shoot/export")
        #expect(ProjectExportPlan.resolveDestinationLabel(
            configuration: saved, projectName: "Untitled Reel", packageURL: nil,
            isScratch: true, isBundledExample: false) == "export/")

        let exampleURL = ProjectExportPlan.resolveDestinationURL(
            configuration: saved, projectName: "Examples", packageURL: nil,
            isScratch: true, firstSourceURL: source, isBundledExample: true)
        #expect(exampleURL.lastPathComponent == "export")
        #expect(ProjectExportPlan.resolveDestinationLabel(
            configuration: saved, projectName: "Examples", packageURL: nil,
            isScratch: true, isBundledExample: true) == "Documents/export/")

        var beside = saved
        beside.destination = .besideSource
        #expect(ProjectExportPlan.resolveDestinationURL(
            configuration: beside, projectName: "Shoot", packageURL: package,
            isScratch: false, firstSourceURL: source, isBundledExample: false).path
            == "/Users/test/Shoot/export")
        #expect(ProjectExportPlan.resolveDestinationLabel(
            configuration: beside, projectName: "Shoot", packageURL: package,
            isScratch: false, isBundledExample: false) == "export/ beside each source")

        var custom = saved
        custom.destination = .customFolder(ProjectFolderRef(absolutePath: "/Volumes/Media/Out"))
        #expect(ProjectExportPlan.resolveDestinationURL(
            configuration: custom, projectName: "Shoot", packageURL: package,
            isScratch: false, firstSourceURL: source, isBundledExample: false).path
            == "/Volumes/Media/Out")
        #expect(ProjectExportPlan.resolveDestinationLabel(
            configuration: custom, projectName: "Shoot", packageURL: package,
            isScratch: false, isBundledExample: false) == "Out/")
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
}
