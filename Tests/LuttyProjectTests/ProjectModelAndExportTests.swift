import Foundation
import LuttyCore
import Testing
import LuttyUnify
import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectModelAndExportTests {

    // MARK: - ProjectKind metadata

    @Test func projectKindMetadataCoversEveryKind() {
        #expect(ProjectKind.allCases == [.mediaEdit, .reel, .composite, .stream])

        #expect(ProjectKind.mediaEdit.cliName == "edit")
        #expect(ProjectKind.reel.cliName == "reel")
        #expect(ProjectKind.composite.cliName == "composite")
        #expect(ProjectKind.stream.cliName == "stream")

        #expect(ProjectKind.mediaEdit.displayName == "Photo & Video")
        #expect(ProjectKind.reel.displayName == "Reel")
        #expect(ProjectKind.composite.displayName == "Talk & Composite")
        #expect(ProjectKind.stream.displayName == "Live Stream")

        #expect(ProjectKind.mediaEdit.untitledName == "Untitled Photo & Video")
        #expect(ProjectKind.reel.untitledName == "Untitled Reel")
        #expect(ProjectKind.composite.untitledName == "Untitled Talk & Composite")
        #expect(ProjectKind.stream.untitledName == "Untitled Live Stream")

        #expect(ProjectKind.mediaEdit.shortDeliverableBadge == "Files")
        #expect(ProjectKind.reel.shortDeliverableBadge == "1 Reel")
        #expect(ProjectKind.composite.shortDeliverableBadge == "1 Video")
        #expect(ProjectKind.stream.shortDeliverableBadge == "Live")

        #expect(ProjectKind.mediaEdit.startingPageName == "media")
        #expect(ProjectKind.reel.startingPageName == "unify")
        #expect(ProjectKind.composite.startingPageName == "unify")
        #expect(ProjectKind.stream.startingPageName == "record")

        #expect(ProjectKind.reel.defaultComposeSectionName == "unify")
        #expect(ProjectKind.composite.defaultComposeSectionName == "composite")
        #expect(ProjectKind.mediaEdit.defaultComposeSectionName == nil)
        #expect(ProjectKind.stream.defaultComposeSectionName == nil)

        #expect(ProjectKind.composite.defaultRecordSection == .capture)
        #expect(ProjectKind.stream.defaultRecordSection == .stream)
        #expect(ProjectKind.mediaEdit.defaultRecordSection == nil)
        #expect(ProjectKind.reel.defaultRecordSection == nil)

        #expect(ProjectKind.mediaEdit.supportsExportTab)
        #expect(ProjectKind.reel.supportsExportTab)
        #expect(ProjectKind.composite.supportsExportTab)
        #expect(!ProjectKind.stream.supportsExportTab)

        for kind in ProjectKind.allCases {
            #expect(!kind.subtitle.isEmpty)
            #expect(!kind.deliverableSummary.isEmpty)
            #expect(!kind.symbolName.isEmpty)
            #expect(kind.id == kind)
        }
        #expect(Set(ProjectKind.allCases.map(\.symbolName)).count == ProjectKind.allCases.count)
    }

    @Test func projectKindCLINameParsingAcceptsAliasesCaseInsensitively() {
        #expect(ProjectKind(cliName: "edit") == .mediaEdit)
        #expect(ProjectKind(cliName: "mediaEdit") == .mediaEdit)
        #expect(ProjectKind(cliName: "media-edit") == .mediaEdit)
        #expect(ProjectKind(cliName: "MEDIA-EDIT") == .mediaEdit)
        #expect(ProjectKind(cliName: " Reel ") == .reel)
        #expect(ProjectKind(cliName: "COMPOSITE") == .composite)
        #expect(ProjectKind(cliName: "stream") == .stream)
        #expect(ProjectKind(cliName: "photo") == nil)
        #expect(ProjectKind(cliName: "") == nil)
        for kind in ProjectKind.allCases {
            #expect(ProjectKind(cliName: kind.cliName) == kind)
        }
    }

    // MARK: - ProjectTabPolicy defaults (Plan 102 §3.1)

    @Test func defaultTabsMatchPlan102Matrix() {
        #expect(ProjectTabPolicy.defaultTabs(for: .mediaEdit) == [
            .media, .cull, .generation, .styles, .picture, .video, .videoEffects, .audio, .text,
            .batch, .workflows, .export, .settings, .help, .updates,
        ])
        #expect(ProjectTabPolicy.defaultTabs(for: .reel) == [
            .media, .cull, .generation, .styles, .picture, .video, .videoEffects, .audio, .text,
            .unify, .export, .settings, .help, .updates,
        ])
        #expect(ProjectTabPolicy.defaultTabs(for: .composite) == [
            .media, .generation, .styles, .picture, .video, .videoEffects, .audio, .recordCapture,
            .composite, .export, .settings, .help, .updates,
        ])
        #expect(ProjectTabPolicy.defaultTabs(for: .stream) == [
            .media, .recordStream, .settings, .help, .updates,
        ])

        #expect(ProjectTabPolicy.toggleableOptionalTabs(for: .mediaEdit)
            == [.video, .text, .cull, .generation, .batch, .workflows])
        #expect(ProjectTabPolicy.toggleableOptionalTabs(for: .reel)
            == [.video, .cull, .generation, .text, .workflows])
        #expect(ProjectTabPolicy.toggleableOptionalTabs(for: .composite)
            == [.generation, .text, .workflows])
        #expect(ProjectTabPolicy.toggleableOptionalTabs(for: .stream) == [.generation])
    }

    @Test func conflictingDeliverableTabsCanNeverBeEnabledByOverrides() {
        let everything = ProjectTabOverrides(enabled: Set(ProjectTab.allCases))

        let mediaEdit = ProjectTabPolicy(kind: .mediaEdit, overrides: everything)
        #expect(!mediaEdit.isVisible(.recordCapture))
        #expect(!mediaEdit.isVisible(.recordStream))
        #expect(!mediaEdit.isVisible(.unify))
        #expect(!mediaEdit.isVisible(.composite))

        let reel = ProjectTabPolicy(kind: .reel, overrides: everything)
        #expect(reel.isVisible(.unify))
        #expect(!reel.isVisible(.composite))
        #expect(!reel.isVisible(.recordCapture))
        #expect(!reel.isVisible(.recordStream))
        #expect(!reel.isVisible(.batch))
        #expect(reel.isVisible(.workflows))

        let composite = ProjectTabPolicy(kind: .composite, overrides: everything)
        #expect(composite.isVisible(.composite))
        #expect(composite.isVisible(.recordCapture))
        #expect(!composite.isVisible(.unify))
        #expect(!composite.isVisible(.recordStream))
        #expect(!composite.isVisible(.cull))
        #expect(!composite.isVisible(.batch))
        #expect(composite.isVisible(.text))
        #expect(composite.isVisible(.workflows))

        let stream = ProjectTabPolicy(kind: .stream, overrides: everything)
        #expect(stream.isVisible(.recordStream))
        #expect(stream.isVisible(.generation))
        #expect(!stream.isVisible(.recordCapture))
        #expect(!stream.isVisible(.export))
        #expect(!stream.isVisible(.styles))
        #expect(!stream.isVisible(.picture))
        #expect(!stream.isVisible(.audio))
        #expect(!stream.isVisible(.text))
        #expect(!stream.isVisible(.unify))
        #expect(!stream.isVisible(.composite))
        #expect(!stream.isVisible(.batch))
        #expect(!stream.isVisible(.workflows))
    }

    @Test func requiredTabsCanNeverBeHiddenByOverrides() {
        let hideEverything = ProjectTabOverrides(disabled: Set(ProjectTab.allCases))
        for kind in ProjectKind.allCases {
            let policy = ProjectTabPolicy(kind: kind, overrides: hideEverything)
            #expect(policy.isVisible(.media), "media must stay visible for \(kind)")
            #expect(policy.isVisible(.settings), "settings must stay visible for \(kind)")
            #expect(policy.isVisible(.help), "help must stay visible for \(kind)")
            #expect(policy.isVisible(.updates), "updates must stay visible for \(kind)")
        }
        #expect(ProjectTabPolicy(kind: .mediaEdit, overrides: hideEverything).isVisible(.export))
        #expect(ProjectTabPolicy(kind: .mediaEdit, overrides: hideEverything).isVisible(.styles))
        #expect(ProjectTabPolicy(kind: .mediaEdit, overrides: hideEverything).isVisible(.picture))
        #expect(ProjectTabPolicy(kind: .reel, overrides: hideEverything).isVisible(.unify))
        #expect(ProjectTabPolicy(kind: .reel, overrides: hideEverything).isVisible(.export))
        #expect(ProjectTabPolicy(kind: .composite, overrides: hideEverything).isVisible(.composite))
        #expect(ProjectTabPolicy(kind: .composite, overrides: hideEverything).isVisible(.recordCapture))
        #expect(ProjectTabPolicy(kind: .stream, overrides: hideEverything).isVisible(.recordStream))
    }

    @Test func toggleableTabsFollowOverridesWithDisabledWinningTies() {
        let minimalPhoto = ProjectTabPolicy(
            kind: .mediaEdit,
            overrides: ProjectTabOverrides(disabled: [.video, .text, .cull, .generation, .batch, .workflows])
        )
        #expect(!minimalPhoto.isVisible(.video))
        #expect(!minimalPhoto.isVisible(.videoEffects))
        #expect(!minimalPhoto.isVisible(.audio))
        #expect(!minimalPhoto.isVisible(.text))
        #expect(!minimalPhoto.isVisible(.cull))
        #expect(!minimalPhoto.isVisible(.generation))
        #expect(!minimalPhoto.isVisible(.batch))
        #expect(!minimalPhoto.isVisible(.workflows))
        #expect(minimalPhoto.visibleRailPages == ["media", "looks", "export", "settings", "help"])

        let reelWorkflows = ProjectTabPolicy(kind: .reel, overrides: ProjectTabOverrides(enabled: [.workflows]))
        #expect(reelWorkflows.isVisible(.workflows))
        #expect(reelWorkflows.visibleSubtabs(forRailPage: "batch") == [.workflows])

        let tie = ProjectTabPolicy(
            kind: .mediaEdit,
            overrides: ProjectTabOverrides(enabled: [.video], disabled: [.video])
        )
        #expect(!tie.isVisible(.video))
        #expect(!tie.isVisible(.audio))

        #expect(ProjectTabOverrides().isEmpty)
        #expect(!ProjectTabOverrides(enabled: [.video]).isEmpty)
    }

    @Test func railPagesSubtabsAndPageGuardsFollowPolicy() {
        let mediaEdit = ProjectTabPolicy(kind: .mediaEdit)
        #expect(mediaEdit.visibleRailPages == [
            "media", "looks", "video", "text", "batch", "generation", "export", "settings", "help",
        ])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "media") == [.media, .cull])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "generation") == [.generation])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "looks") == [.styles, .picture])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "video") == [.video, .videoEffects, .audio])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "batch") == [.batch, .workflows])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "help") == [.help, .updates])
        #expect(mediaEdit.visibleSubtabs(forRailPage: "unify").isEmpty)
        #expect(mediaEdit.visibleTabsSummary == "Media · Styles · Video · Text · Batch · Cloud AI · Export")
        #expect(mediaEdit.composeRailLabel == "Compose")
        #expect(mediaEdit.allowedWorkflowRunScopes == ["current", "selected", "picked", "shown"])
        #expect(mediaEdit.isPageAllowed("looks"))
        #expect(mediaEdit.isPageAllowed("touchup"))
        #expect(mediaEdit.isPageAllowed("picture"))
        #expect(mediaEdit.isPageAllowed("video"))
        #expect(mediaEdit.isPageAllowed("video-effects"))
        #expect(mediaEdit.isPageAllowed("audio"))
        #expect(!mediaEdit.isPageAllowed("record"))
        #expect(!mediaEdit.isPageAllowed("unify"))
        #expect(mediaEdit.fallbackPage(for: "record") == "media")
        #expect(mediaEdit.fallbackPage(for: "export") == "export")

        let reel = ProjectTabPolicy(kind: .reel)
        #expect(reel.visibleRailPages == [
            "media", "looks", "video", "text", "unify", "generation", "export", "settings", "help",
        ])
        #expect(reel.visibleSubtabs(forRailPage: "unify") == [.unify])
        #expect(reel.composeRailLabel == "Reel")
        #expect(reel.allowedWorkflowRunScopes == ["unifyReel", "current", "selected"])
        #expect(reel.isPageAllowed("unify"))
        #expect(reel.isPageAllowed("touchup"))
        #expect(reel.isPageAllowed("video"))
        #expect(reel.fallbackPage(for: "batch") == "unify")
        #expect(reel.visibleTabsSummary == "Media · Styles · Video · Text · Reel · Cloud AI · Export")

        let composite = ProjectTabPolicy(kind: .composite)
        #expect(composite.visibleRailPages == [
            "media", "looks", "video", "record", "unify", "generation", "export", "settings", "help",
        ])
        #expect(composite.visibleSubtabs(forRailPage: "record") == [.recordCapture])
        #expect(composite.visibleSubtabs(forRailPage: "unify") == [.composite])
        #expect(composite.visibleSubtabs(forRailPage: "media") == [.media])
        #expect(composite.visibleSubtabs(forRailPage: "generation") == [.generation])
        #expect(composite.composeRailLabel == "Composite")
        #expect(composite.recordSectionForKind == .capture)
        #expect(composite.allowedWorkflowRunScopes == ["compositeProject", "current", "selected"])
        #expect(composite.isPageAllowed("record"))
        #expect(composite.isPageAllowed("touchup"))
        #expect(composite.isPageAllowed("video"))
        #expect(composite.visibleTabsSummary == "Media · Styles · Video · Record · Composite · Cloud AI · Export")

        let stream = ProjectTabPolicy(kind: .stream)
        #expect(stream.visibleRailPages == ["media", "record", "settings", "help"])
        #expect(stream.visibleSubtabs(forRailPage: "record") == [.recordStream])
        #expect(stream.recordSectionForKind == .stream)
        #expect(stream.allowedWorkflowRunScopes.isEmpty)
        #expect(!stream.isPageAllowed("export"))
        #expect(!stream.isPageAllowed("touchup"))
        #expect(!stream.isPageAllowed("video"))
        #expect(stream.fallbackPage(for: "export") == "record")
        #expect(stream.recordRailLabel == "Stream")
        #expect(stream.visibleTabsSummary == "Media · Stream")
    }

    @Test func projectTabNamesMatchWorkspaceSurfaceNaming() {
        #expect(ProjectTab.styles.automationPageName == "looks")
        #expect(ProjectTab.styles.railPageName == "looks")
        #expect(ProjectTab.picture.automationPageName == "picture")
        #expect(ProjectTab.picture.railPageName == "looks")
        #expect(ProjectTab.picture.displayTitle == "Frame")
        #expect(ProjectTab.video.automationPageName == "video")
        #expect(ProjectTab.video.railPageName == "video")
        #expect(ProjectTab.videoEffects.automationPageName == "video-effects")
        #expect(ProjectTab.videoEffects.railPageName == "video")
        #expect(ProjectTab.audio.automationPageName == "audio")
        #expect(ProjectTab.audio.railPageName == "video")
        #expect(ProjectTab.recordCapture.automationPageName == "record")
        #expect(ProjectTab.recordStream.railPageName == "record")
        #expect(ProjectTab.composite.automationPageName == "unify")
        #expect(ProjectTab.workflows.automationPageName == "automation")
        #expect(ProjectTab.workflows.railPageName == "batch")
        #expect(ProjectTab.updates.railPageName == "help")
        #expect(ProjectTab.generation.railPageName == "generation")
        #expect(ProjectTab.generation.displayTitle == "Cloud AI")
        for tab in ProjectTab.allCases {
            #expect(!tab.displayTitle.isEmpty)
            #expect(["media", "looks", "video", "text", "record", "unify",
                     "batch", "generation", "export", "settings", "help"].contains(tab.railPageName))
        }
    }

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

    @Test func manifestRoundTripPreservesKnownFields() throws {
        let manifest = sampleManifest()
        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(ProjectManifest.self, from: data)
        #expect(decoded == manifest)
        #expect(decoded.tabPolicy.isVisible(.workflows))
        #expect(!decoded.tabPolicy.isVisible(.cull))
        #expect(decoded.tabPolicy.kind == .reel)
    }

    @Test func manifestRoundTripPreservesUnknownFieldsLosslessly() throws {
        let json = """
        {
          "schemaVersion": 1,
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "Future Project",
          "kind": "mediaEdit",
          "createdAt": 725811200,
          "modifiedAt": 725811200,
          "mediaStorageMode": "managed",
          "mediaItems": [],
          "includesExamples": false,
          "tabOverrides": {"enabled": [], "disabled": []},
          "viewState": {"lastPage": "media", "futureViewKey": {"nested": [1, 2, 3]}},
          "requiredCapabilities": ["project.v1"],
          "futureFeature": {"enabled": true, "level": 2},
          "futureList": ["a", "b"]
        }
        """
        let decoded = try JSONDecoder().decode(ProjectManifest.self, from: Data(json.utf8))
        #expect(decoded.name == "Future Project")
        #expect(decoded.unknownFields["futureFeature"] == .object(["enabled": .bool(true), "level": .int(2)]))
        #expect(decoded.unknownFields["futureList"] == .array([.string("a"), .string("b")]))
        #expect(decoded.viewState.unknownFields["futureViewKey"]
            == .object(["nested": .array([.int(1), .int(2), .int(3)])]))

        let reEncoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(ProjectManifest.self, from: reEncoded)
        #expect(roundTripped == decoded)
        let text = String(decoding: reEncoded, as: UTF8.self)
        #expect(text.contains("futureFeature"))
        #expect(text.contains("futureViewKey"))
    }

    @Test func manifestValidationAcceptsValidAndTrimsName() throws {
        var manifest = sampleManifest()
        manifest.name = "  Summer Trip  "
        let validated = try manifest.validated()
        #expect(validated.name == "Summer Trip")
        #expect(validated.requiredCapabilities == [ProjectCapability.v1])
        #expect(ProjectCapability.supported == ["project.v1"])
    }

    @Test func manifestValidationRejectsBadSchemaEmptyNameAndUnknownCapabilities() {
        var future = sampleManifest()
        future.schemaVersion = ProjectManifest.currentSchemaVersion + 1
        #expect(throws: ProjectError.unsupportedSchemaVersion(
            found: ProjectManifest.currentSchemaVersion + 1,
            maxSupported: ProjectManifest.currentSchemaVersion)) { try future.validated() }

        var zero = sampleManifest()
        zero.schemaVersion = 0
        #expect(throws: ProjectError.unsupportedSchemaVersion(
            found: 0, maxSupported: ProjectManifest.currentSchemaVersion)) { try zero.validated() }

        var unnamed = sampleManifest()
        unnamed.name = "   "
        #expect(throws: ProjectError.self) { try unnamed.validated() }

        var demanding = sampleManifest()
        demanding.requiredCapabilities = [ProjectCapability.v1, "project.holograms"]
        #expect(throws: ProjectError.unsupportedCapabilities(["project.holograms"])) {
            try demanding.validated()
        }
        #expect((try? demanding.validated(supportedCapabilities: [ProjectCapability.v1, "project.holograms"])) != nil)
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

    @Test func sidecarModelsRoundTripWithUnknownFields() throws {
        let record = ProjectRecordState(
            layoutID: "two-up",
            takes: [ProjectTakeRef(
                id: "take-1", name: "Take 1",
                packageRelativeDirectory: "takes/take-1",
                absoluteDirectory: "/tmp/take-1",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                durationSeconds: 42.5
            )],
            streamRecordToo: true,
            unknownFields: ["futureRecordKey": .string("kept")]
        )
        let decodedRecord = try JSONDecoder().decode(
            ProjectRecordState.self, from: JSONEncoder().encode(record))
        #expect(decodedRecord == record)

        var batch = ProjectBatchState()
        batch.unknownFields = ["futureBatchKey": .int(7)]
        let decodedBatch = try JSONDecoder().decode(
            ProjectBatchState.self, from: JSONEncoder().encode(batch))
        #expect(decodedBatch == batch)

        let unify = ProjectUnifyState(
            commit: UnifyCommit(
                files: [URL(fileURLWithPath: "/tmp/Beach.mov")],
                options: UnifyOptions()
            ),
            unknownFields: ["futureUnifyKey": .bool(true)]
        )
        let decodedUnify = try JSONDecoder().decode(
            ProjectUnifyState.self, from: JSONEncoder().encode(unify))
        #expect(decodedUnify == unify)
        #expect(decodedUnify.commit.files.map(\.path) == ["/tmp/Beach.mov"])
        #expect(!decodedUnify.canvasFollowsMedia)
    }

    @Test func aReelClosedBeforeItsFirstMediaSetTheShapeStillWaitsForIt() throws {
        let waiting = ProjectUnifyState(canvasFollowsMedia: true)
        let data = try JSONEncoder().encode(waiting)
        #expect(try JSONDecoder().decode(ProjectUnifyState.self, from: data) == waiting)
    }

    // MARK: - Export configuration

    @Test func exportConfigurationRoundTripAndDefaults() throws {
        for kind in ProjectKind.allCases {
            let config = ProjectExportConfiguration.defaultConfiguration(for: kind)
            #expect(config.schemaVersion == ProjectExportConfiguration.currentSchemaVersion)
            #expect(config.destination == .projectExportsFolder)
            let decoded = try JSONDecoder().decode(
                ProjectExportConfiguration.self, from: JSONEncoder().encode(config))
            #expect(decoded == config)
        }

        var custom = ProjectExportConfiguration.defaultConfiguration(for: .mediaEdit)
        custom.destination = .customFolder(ProjectFolderRef(absolutePath: "/Volumes/Media/Out"))
        custom.mediaEdit.mode = .carousel
        custom.mediaEdit.scope = .picked
        custom.reel.filenameStem = "My Reel"
        custom.unknownFields = ["futureExportKey": .double(1.5)]
        let decoded = try JSONDecoder().decode(
            ProjectExportConfiguration.self, from: JSONEncoder().encode(custom))
        #expect(decoded == custom)
        #expect(decoded.destination == .customFolder(ProjectFolderRef(absolutePath: "/Volumes/Media/Out")))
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

    @Test func reelPlanSummarisesMovieAndBlocksWhenEmptyOrBroken() {
        let config = ProjectExportConfiguration.defaultConfiguration(for: .reel)
        let plan = ProjectExportPlan.resolveReel(
            projectName: "Summer Trip", packageURL: savedPackage, isScratch: false, config: config,
            shotCount: 11, durationSeconds: 34, resolutionLabel: "1080×1920", fpsLabel: "30 fps",
            codecLabel: "H.264", dynamicRangeLabel: "SDR", hasFailedItems: false)
        #expect(plan.kind == .reel)
        #expect(plan.actionTitle == "Export Reel")
        #expect(plan.exampleFilename == "Summer Trip.mp4")
        #expect(plan.consequenceLine.contains("Summer Trip.mp4 · 1080×1920 · 30 fps · H.264 SDR · 0:34"))
        #expect(plan.consequenceLine.contains("(11 shots)"))
        #expect(!plan.isBlocked)
        #expect(plan.targetCount == 11)

        let empty = ProjectExportPlan.resolveReel(
            projectName: "Summer Trip", packageURL: savedPackage, isScratch: false, config: config,
            shotCount: 0, durationSeconds: 0, resolutionLabel: "1080×1920", fpsLabel: "30 fps",
            codecLabel: "H.264", dynamicRangeLabel: "SDR", hasFailedItems: false)
        #expect(empty.isBlocked)
        #expect(empty.blockedReason == "Add at least one photo or clip — Open Reel")
        #expect(empty.blockedFixSectionID == "unify")

        let broken = ProjectExportPlan.resolveReel(
            projectName: "Summer Trip", packageURL: savedPackage, isScratch: false, config: config,
            shotCount: 3, durationSeconds: 9, resolutionLabel: "1080×1920", fpsLabel: "30 fps",
            codecLabel: "H.264", dynamicRangeLabel: "SDR", hasFailedItems: true)
        #expect(broken.blockedReason == "Fix unreadable clip — Open Reel")

        var named = config
        named.reel.filenameStem = "Summer-Trip Final"
        let customName = ProjectExportPlan.resolveReel(
            projectName: "Summer Trip", packageURL: savedPackage, isScratch: false, config: named,
            shotCount: 1, durationSeconds: 3, resolutionLabel: "1080×1920", fpsLabel: "30 fps",
            codecLabel: "HEVC", dynamicRangeLabel: "HLG", hasFailedItems: false)
        #expect(customName.exampleFilename == "Summer-Trip Final.mp4")
    }

    @Test func compositePlanSummarisesProgrammeAndBlocksOnMissingSources() {
        let config = ProjectExportConfiguration.defaultConfiguration(for: .composite)
        let plan = ProjectExportPlan.resolveComposite(
            projectName: "Q4 Demo", packageURL: savedPackage, isScratch: false, config: config,
            sceneCount: 8, sourceCount: 5, durationSeconds: 862, resolutionLabel: "1920×1080",
            fpsLabel: "30 fps", codecLabel: "H.264", containerExtension: "mp4",
            dynamicRangeLabel: "SDR", missingSourceCount: 0)
        #expect(plan.kind == .composite)
        #expect(plan.actionTitle == "Export Composite")
        #expect(plan.exampleFilename == "Q4 Demo.mp4")
        #expect(plan.consequenceLine.contains("Q4 Demo.mp4 · 1920×1080 · 30 fps · H.264 SDR · 14:22"))
        #expect(plan.consequenceLine.contains("(8 scenes)"))
        #expect(!plan.isBlocked)
        #expect(plan.targetCount == 5)

        let empty = ProjectExportPlan.resolveComposite(
            projectName: "Q4 Demo", packageURL: savedPackage, isScratch: false, config: config,
            sceneCount: 0, sourceCount: 0, durationSeconds: 0, resolutionLabel: "1920×1080",
            fpsLabel: "30 fps", codecLabel: "H.264", containerExtension: "mp4",
            dynamicRangeLabel: "SDR", missingSourceCount: 0)
        #expect(empty.blockedReason == "Add at least one source — Open Sources")
        #expect(empty.blockedFixSectionID == "composite")

        let missingOne = ProjectExportPlan.resolveComposite(
            projectName: "Q4 Demo", packageURL: savedPackage, isScratch: false, config: config,
            sceneCount: 2, sourceCount: 3, durationSeconds: 60, resolutionLabel: "1920×1080",
            fpsLabel: "30 fps", codecLabel: "H.264", containerExtension: ".mov",
            dynamicRangeLabel: "SDR", missingSourceCount: 1)
        #expect(missingOne.blockedReason == "Missing source file — Open Sources")
        #expect(missingOne.exampleFilename == "Q4 Demo.mov")

        let missingMany = ProjectExportPlan.resolveComposite(
            projectName: "Q4 Demo", packageURL: savedPackage, isScratch: false, config: config,
            sceneCount: 2, sourceCount: 4, durationSeconds: 60, resolutionLabel: "1920×1080",
            fpsLabel: "30 fps", codecLabel: "H.264", containerExtension: "mp4",
            dynamicRangeLabel: "SDR", missingSourceCount: 2)
        #expect(missingMany.blockedReason == "2 missing source files — Open Sources")
    }

    @Test func streamPlanPresentsOnAirInsteadOfFileExport() {
        let live = ProjectExportPlan.resolveStream(projectName: "Morning Show", recordedTakeCount: 0)
        #expect(live.kind == .stream)
        #expect(live.actionTitle == "Go On Air")
        #expect(live.destinationLabel == "Virtual display (On Air)")
        #expect(live.exampleFilename == nil)
        #expect(!live.isBlocked)
        #expect(live.targetCount == 0)

        let withTakes = ProjectExportPlan.resolveStream(projectName: "Morning Show", recordedTakeCount: 2)
        #expect(withTakes.targetCount == 2)
        #expect(withTakes.consequenceLine.contains("2 recorded takes"))
        #expect(withTakes.consequenceLine.contains("Talk & Composite"))
    }
}
