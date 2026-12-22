import CoreGraphics
import Foundation
@testable import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct InteractionReducerTests {
    // MARK: - ShortcutContext.activeScopes()

    @Test func activeScopesMatchesCanonicalRulesAcrossAllFourteenPages() {
        let allFourteenPages = [
            "media", "looks", "touchup", "picture", "video", "video-effects", "audio", "text", "export",
            "record", "unify", "batch", "generation", "automation", "settings", "help", "updates",
        ]
        #expect(Set(allFourteenPages) == Set(WorkspaceSurface.allPages))

        let expectedTabScope: [String: ShortcutScope?] = [
            "media": .media,
            "looks": .styles,
            "touchup": .picture,
            "picture": .picture,
            "video": nil,
            "video-effects": nil,
            "audio": .audio,
            "text": .text,
            "export": .export,
            "batch": .batch,
            "generation": .generation,
            "record": .record,
            "unify": nil,
            "automation": nil,
            "settings": nil,
            "help": nil,
            "updates": nil,
        ]

        // 1. Without selection: `.asset` MUST NOT be present on any of the 17 pages.
        for page in allFourteenPages {
            let ctx = ShortcutContext(page: page, hasSelection: false, isVideo: false, unifyHasPlan: false)
            let scopes = ctx.activeScopes()
            #expect(scopes.contains(.global), "page \(page) must include .global")
            #expect(scopes.contains(.browser), "page \(page) must include .browser")
            #expect(!scopes.contains(.asset), "page \(page) must omit .asset when !hasSelection")
            #expect(!scopes.contains(.video), "page \(page) must omit .video when !isVideo && !unifyHasPlan")
            if let tabScope = expectedTabScope[page] ?? nil {
                #expect(scopes.contains(tabScope), "page \(page) must include \(tabScope)")
            }
        }

        // 2. With selection on editing tabs vs non-editing tabs.
        let editingTabs: Set<String> = ["media", "looks", "touchup", "picture", "video", "video-effects", "audio", "text", "export", "batch"]
        for page in allFourteenPages {
            let ctx = ShortcutContext(page: page, hasSelection: true, isVideo: true, unifyHasPlan: false)
            let scopes = ctx.activeScopes()
            #expect(scopes.contains(.asset) == editingTabs.contains(page), "page \(page) .asset mismatch")
            if page == "unify" {
                #expect(!scopes.contains(.video), "unify without plan must omit .video even if isVideo")
            } else if page == "record" {
                #expect(!scopes.contains(.video), "record idle capture must omit .video even if isVideo")
            } else {
                #expect(scopes.contains(.video), "page \(page) with isVideo must include .video")
            }
        }

        // 2b. Record > Composite activates `.composite` and omits `.video` and `.asset` even when video is selected.
        let compositeCtx = ShortcutContext(page: "record", hasSelection: true, isVideo: true, recordCompositeActive: true)
        #expect(compositeCtx.activeScopes() == [.global, .browser, .record, .composite])
        #expect(compositeCtx.canPerformAppShortcut(.compositeLayout1) == nil)
        #expect(compositeCtx.canPerformAppShortcut(.compositeNextFocus) == nil)
        #expect(compositeCtx.canPerformAppShortcut(.compositeCutScene) == nil)

        // 3. Unify `.video` strictly follows `unifyHasPlan` regardless of `isVideo`.
        let unifyWithPlan = ShortcutContext(page: "unify", hasSelection: false, isVideo: false, unifyHasPlan: true)
        #expect(unifyWithPlan.activeScopes() == [.global, .browser, .video, .videoArrows])
        let unifyWithoutPlan = ShortcutContext(page: "unify", hasSelection: true, isVideo: true, unifyHasPlan: false)
        #expect(unifyWithoutPlan.activeScopes() == [.global, .browser])

        // 4. Editing sub-scopes: crop, retouch, timelineSelection, overlaySelection, momentSelection.
        let pictureCropCtx = ShortcutContext(
            page: "picture",
            hasSelection: true,
            isVideo: true,
            cropEditing: true,
            retouchEditing: false,
            selectedTimelineSegment: true,
            selectedTextOverlay: true,
            hasSelectedMoment: true
        )
        let pictureCropScopes = pictureCropCtx.activeScopes()
        #expect(pictureCropScopes.contains(.crop))
        #expect(!pictureCropScopes.contains(.retouch))
        #expect(pictureCropScopes.contains(.video))
        #expect(pictureCropScopes.contains(.timelineSelection))
        #expect(!pictureCropScopes.contains(.overlaySelection), "overlaySelection only applies on text tab")
        #expect(pictureCropScopes.contains(.momentSelection))

        // Retouch on a video activates `.retouch` and omits `.crop`, `.video`, `.timelineSelection`, `.momentSelection`
        // (matching `ShortcutScope.canOverlap` so `[`/`]` resize the brush instead of being shadowed by video speed).
        let pictureRetouchCtx = ShortcutContext(
            page: "picture",
            hasSelection: true,
            isVideo: true,
            cropEditing: true,
            retouchEditing: true,
            selectedTimelineSegment: true,
            selectedTextOverlay: true,
            hasSelectedMoment: true
        )
        let pictureRetouchScopes = pictureRetouchCtx.activeScopes()
        #expect(pictureRetouchScopes.contains(.retouch))
        #expect(pictureRetouchScopes.contains(.picture))
        #expect(pictureRetouchScopes.contains(.asset))
        #expect(!pictureRetouchScopes.contains(.crop))
        #expect(!pictureRetouchScopes.contains(.video))
        #expect(!pictureRetouchScopes.contains(.timelineSelection))
        #expect(!pictureRetouchScopes.contains(.momentSelection))
        #expect(!pictureRetouchScopes.contains(.overlaySelection))

        let textCtx = ShortcutContext(
            page: "text",
            hasSelection: true,
            isVideo: true,
            selectedTimelineSegment: true,
            selectedTextOverlay: true,
            hasSelectedMoment: true
        )
        let textScopes = textCtx.activeScopes()
        #expect(textScopes.contains(.text))
        #expect(textScopes.contains(.overlaySelection))
        #expect(!textScopes.contains(.timelineSelection), "timelineSelection is excluded on text tab")
        #expect(textScopes.contains(.momentSelection))

        // Non-editing tabs never inherit crop/retouch/timelineSelection/overlaySelection/momentSelection.
        for page in ["unify", "generation", "record", "automation", "settings", "help", "updates"] {
            let ctx = ShortcutContext(
                page: page,
                hasSelection: true,
                isVideo: true,
                cropEditing: true,
                retouchEditing: true,
                selectedTimelineSegment: true,
                selectedTextOverlay: true,
                hasSelectedMoment: true,
                unifyHasPlan: true
            )
            let scopes = ctx.activeScopes()
            #expect(!scopes.contains(.asset))
            #expect(!scopes.contains(.crop))
            #expect(!scopes.contains(.retouch))
            #expect(!scopes.contains(.timelineSelection))
            #expect(!scopes.contains(.overlaySelection))
            #expect(!scopes.contains(.momentSelection))
        }
    }

    // MARK: - ShortcutContext Availability & Unavailability Reasons

    @Test func shortcutContextUnavailabilityReasonsForCullEnhanceMarksShotDetectionAndMatch() {
        // Cull shortcuts
        let offMedia = ShortcutContext(page: "picture", cullMode: true)
        #expect(!offMedia.canPerformCullShortcut(.toggleCullMode))
        #expect(offMedia.cullShortcutUnavailableReason(.toggleCullMode) == "Only on the Media tab")
        #expect(offMedia.headlessPaletteUnavailableReason(for: .toggleGroupStacks) == "Only on the Media tab")

        let mediaNoCull = ShortcutContext(page: "media", hasSelection: true, cullMode: false)
        #expect(mediaNoCull.canPerformCullShortcut(.toggleCullMode))
        #expect(!mediaNoCull.canPerformCullShortcut(.toggleGroupStacks))
        #expect(mediaNoCull.cullShortcutUnavailableReason(.toggleGroupStacks) == "Only in Cull mode")
        #expect(mediaNoCull.headlessPaletteUnavailableReason(for: .toggleGroupStacks) == "Only in Cull mode")

        let cullNoSelection = ShortcutContext(page: "media", hasSelection: false, cullMode: true)
        #expect(cullNoSelection.cullActive)
        #expect(cullNoSelection.canPerformCullShortcut(.toggleGroupStacks))
        #expect(cullNoSelection.canPerformCullShortcut(.toggleCullOverlay))
        #expect(!cullNoSelection.canPerformCullShortcut(.toggleFaceLoupe))
        #expect(cullNoSelection.cullShortcutUnavailableReason(.toggleFaceLoupe) == "Needs selected media")
        #expect(!cullNoSelection.canPerformCullShortcut(.previousInGroup))
        #expect(cullNoSelection.cullShortcutUnavailableReason(.previousInGroup) == "Needs a shot in a burst group")

        let cullMulti = ShortcutContext(
            page: "media", hasSelection: true, cullMode: true, cullInGroup: true, multiPreviewActive: true
        )
        #expect(!cullMulti.canPerformCullShortcut(.compareGroupBest))
        #expect(cullMulti.cullShortcutUnavailableReason(.compareGroupBest) == "Only in single preview")

        let cullBestAlready = ShortcutContext(
            page: "media", hasSelection: true, cullMode: true, cullInGroup: true, cullCanCompareWithBest: false
        )
        #expect(!cullBestAlready.canPerformCullShortcut(.compareGroupBest))
        #expect(cullBestAlready.cullShortcutUnavailableReason(.compareGroupBest) == "Already the best in its group")

        let cullCanCompare = ShortcutContext(
            page: "media", hasSelection: true, cullMode: true, cullInGroup: true, cullCanCompareWithBest: true
        )
        #expect(cullCanCompare.canPerformCullShortcut(.compareGroupBest))
        #expect(cullCanCompare.canPerformCullShortcut(.previousInGroup))
        #expect(cullCanCompare.canPerformCullShortcut(.nextInGroup))
        #expect(cullCanCompare.headlessPaletteUnavailableReason(for: .compareGroupBest) == nil)

        // Enhance
        #expect(ShortcutContext(page: "media", hasSelection: false).enhanceUnavailableReason == "Select media first")
        #expect(
            ShortcutContext(page: "batch", hasSelection: true).enhanceUnavailableReason
                == "Open Media, Styles, Picture, Audio, Text or Export"
        )
        #expect(ShortcutContext(page: "looks", hasSelection: true).enhanceUnavailableReason == nil)

        // Marks
        #expect(ShortcutContext(page: "media", markTargetsEmpty: false, libraryMarksLoaded: false).markUnavailableReason == "Loading library…")
        #expect(ShortcutContext(page: "picture", markTargetsEmpty: false).markUnavailableReason == "Only on the Media or Batch tab")
        #expect(ShortcutContext(page: "media", markTargetsEmpty: true).markUnavailableReason == "Select media first")
        #expect(ShortcutContext(page: "batch", markTargetsEmpty: false).markUnavailableReason == nil)

        // Shot detection
        #expect(ShortcutContext(isNativeVideo: false).shotDetectionUnavailableReason == "Needs a native video clip")
        #expect(ShortcutContext(isNativeVideo: true).shotDetectionUnavailableReason == nil)

        // Selection-gated `.asset` and `.picture`/`.global` actions when `!hasSelection` on editing tabs
        let mediaEmpty = ShortcutContext(page: "media", hasSelection: false, markTargetsEmpty: true)
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .enhance) == "Select media first")
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .markPick) == "Select media first")
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .matchToReference) == "Select media first")
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .toggleMatchReference) == "Apply a Shot Match first")
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .resetEdits) == "Select media first")
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .nextMedia) == "Select media first")
        #expect(mediaEmpty.headlessPaletteUnavailableReason(for: .compareCreative) == "Hold the shortcut to compare")

        let pictureEmpty = ShortcutContext(page: "picture", hasSelection: false, markTargetsEmpty: true)
        #expect(pictureEmpty.headlessPaletteUnavailableReason(for: .autoFrame) == "Select media first")
        #expect(pictureEmpty.headlessPaletteUnavailableReason(for: .rotateLeft) == "Select media first")
        #expect(pictureEmpty.headlessPaletteUnavailableReason(for: .markPick) == "Only on the Media or Batch tab")

        // Batch tab when !hasSelection && !markTargetsEmpty: marks remain enabled while selection-only asset actions report their reason.
        let batchMarkedNoCurrent = ShortcutContext(page: "batch", hasSelection: false, markTargetsEmpty: false)
        #expect(batchMarkedNoCurrent.headlessPaletteUnavailableReason(for: .markPick) == nil)
        #expect(batchMarkedNoCurrent.headlessPaletteUnavailableReason(for: .markReject) == nil)
        #expect(batchMarkedNoCurrent.headlessPaletteUnavailableReason(for: .clearMark) == nil)
        #expect(batchMarkedNoCurrent.headlessPaletteUnavailableReason(for: .enhance) == "Select media first")
        #expect(batchMarkedNoCurrent.headlessPaletteUnavailableReason(for: .matchToReference) == "Select media first")
        #expect(batchMarkedNoCurrent.headlessPaletteUnavailableReason(for: .toggleMatchReference) == "Apply a Shot Match first")

        let settingsEmpty = ShortcutContext(page: "settings", hasSelection: false)
        #expect(settingsEmpty.headlessPaletteUnavailableReason(for: .enhance) == "Open the relevant tab or select its target")
        #expect(settingsEmpty.headlessPaletteUnavailableReason(for: .split) == "Select a video in an editing tab")

        // Unify with plan: `.playPause` allowed, other `.video` actions blocked.
        let unifyPlan = ShortcutContext(page: "unify", unifyHasPlan: true)
        #expect(unifyPlan.canPerformHeadlessShortcut(.playPause))
        #expect(!unifyPlan.canPerformHeadlessShortcut(.split))
        #expect(unifyPlan.headlessPaletteUnavailableReason(for: .playPause) == nil)
        #expect(unifyPlan.headlessPaletteUnavailableReason(for: .split) == "Select a video in an editing tab")
        #expect(unifyPlan.canPerformAppShortcut(.playPause) == nil)
        #expect(unifyPlan.canPerformAppShortcut(.split) == false)

        // App shortcut pure decisions vs nil (runtime-checked)
        let matchReady = ShortcutContext(
            page: "looks",
            hasSelection: true,
            isStill: true,
            hasShotMatch: true,
            viewerReferenceCompareAllowed: true,
            shotMatchRunning: false,
            canEditActiveShotMatch: true
        )
        #expect(matchReady.canPerformAppShortcut(.matchToReference) == true)
        #expect(matchReady.canPerformAppShortcut(.toggleMatchReference) == true)
        #expect(matchReady.canPerformAppShortcut(.addGenerationReference) == true)
        #expect(matchReady.canPerformAppShortcut(.enhance) == nil)
        #expect(matchReady.canPerformAppShortcut(.undo) == nil)
        #expect(matchReady.canPerformAppShortcut(.toggleGroupStacks) == nil)

        var matchBusy = matchReady
        matchBusy.shotMatchRunning = true
        #expect(matchBusy.canPerformAppShortcut(.matchToReference) == false)
        #expect(matchBusy.canPerformAppShortcut(.toggleMatchReference) == false)

        // Automatic Moments shortcuts (Plan 54 C2 M2) evaluated purely via ShortcutContext.
        let momentsReady = ShortcutContext(
            page: "picture",
            hasSelection: true,
            isVideo: true,
            isNativeVideo: true,
            hasSelectedMoment: true,
            hasSelectedSuggestedMoment: true,
            hasMoments: true,
            momentsRunning: false,
            canKeepOnlyMoments: true
        )
        #expect(momentsReady.canPerformAppShortcut(.findMoments) == true)
        #expect(momentsReady.canPerformAppShortcut(.keepMoment) == true)
        #expect(momentsReady.canPerformAppShortcut(.keepOnlyMoments) == true)
        #expect(momentsReady.canPerformAppShortcut(.previousMoment) == true)
        #expect(momentsReady.canPerformAppShortcut(.nextMoment) == true)
        #expect(momentsReady.canPerformAppShortcut(.dismissMoment) == true)

        var momentsBusy = momentsReady
        momentsBusy.momentsRunning = true
        momentsBusy.hasSelectedSuggestedMoment = false
        momentsBusy.canKeepOnlyMoments = false
        #expect(momentsBusy.canPerformAppShortcut(.findMoments) == false)
        #expect(momentsBusy.canPerformAppShortcut(.keepMoment) == false)
        #expect(momentsBusy.canPerformAppShortcut(.keepOnlyMoments) == false)
        #expect(momentsBusy.canPerformAppShortcut(.dismissMoment) == true)

        let stillNoMoments = ShortcutContext(page: "picture", hasSelection: true, isStill: true)
        #expect(stillNoMoments.canPerformAppShortcut(.findMoments) == false)
        #expect(stillNoMoments.canPerformAppShortcut(.keepMoment) == false)
        #expect(stillNoMoments.canPerformAppShortcut(.keepOnlyMoments) == false)

        // Speed & Freeze shortcuts (Plan 42 C2 M3): openSegmentSpeed/resetSegmentSpeed are runtime-checked in app,
        // and freezeFrame is allowed on any video (including MKV, where isNativeVideo == false).
        let mkvVideo = ShortcutContext(
            page: "picture",
            hasSelection: true,
            isVideo: true,
            isNativeVideo: false,
            selectedTimelineSegment: true
        )
        #expect(mkvVideo.canPerformAppShortcut(.openSegmentSpeed) == nil)
        #expect(mkvVideo.canPerformAppShortcut(.resetSegmentSpeed) == nil)
        #expect(mkvVideo.canPerformAppShortcut(.freezeFrame) == nil)
        #expect(mkvVideo.headlessPaletteUnavailableReason(for: .freezeFrame) == nil)
        #expect(mkvVideo.headlessPaletteUnavailableReason(for: .openSegmentSpeed) == "Available in the app")
        #expect(mkvVideo.headlessPaletteUnavailableReason(for: .resetSegmentSpeed) == nil)

        let noSegmentSelected = ShortcutContext(
            page: "picture",
            hasSelection: true,
            isVideo: true,
            isNativeVideo: false,
            selectedTimelineSegment: false
        )
        #expect(noSegmentSelected.headlessPaletteUnavailableReason(for: .freezeFrame) == nil)
        #expect(noSegmentSelected.headlessPaletteUnavailableReason(for: .openSegmentSpeed) == "Available in the app")
        #expect(noSegmentSelected.headlessPaletteUnavailableReason(for: .resetSegmentSpeed) == "Needs a selected shot on the timeline")
    }

    @Test func deleteNeverActsOnATimelineThatIsOffScreen() {
        var context = ShortcutContext(page: "looks", hasSelection: true, isVideo: true, selectedTimelineSegment: true)
        #expect(context.activeScopes().contains(.timelineSelection))
        #expect(context.canPerformAppShortcut(.deleteSection) == nil, "the app checks what is selected")
        context.timelineInView = false
        #expect(!context.activeScopes().contains(.timelineSelection))
        #expect(context.canPerformAppShortcut(.deleteSection) == false)
        context.selectedTimelineSegment = false
        context.selectedTimelineItem = true
        #expect(!context.activeScopes().contains(.timelineSelection))
    }

    // MARK: - PaletteCatalog

    @Test func paletteCatalogBuildsStableCLIAndAppEntriesInExpectedOrder() throws {
        let context = ShortcutContext(page: "media", hasSelection: true, isVideo: true, isNativeVideo: true)
        let cliEntries = PaletteCatalog.buildCLIEntries(.init(
            context: context,
            shortcuts: ShortcutProfile(),
            importedStyles: [
                .init(token: "/styles/custom.cube", title: "Custom Film", disabledReason: nil),
            ],
            mediaPaths: ["/photos/IMG_001.jpg"],
            recentFolders: ["/Users/demo/Trip"],
            exportPresets: [
                .init(idPrefix: "exportPreset", id: "web-1080p", title: "Web 1080p",
                      suggestedAction: "Export", disabledReason: "Use export run with a destination"),
            ]
        ))

        // Verify provider ordering: actions < tabs < styles < media < recentFolders < exportPresets < textPresets < controls.
        let firstAction = try #require(cliEntries.firstIndex { $0.kind == .action })
        let firstTab = try #require(cliEntries.firstIndex { $0.kind == .tab })
        let firstStyle = try #require(cliEntries.firstIndex { $0.kind == .style })
        let firstMedia = try #require(cliEntries.firstIndex { $0.kind == .media })
        let firstFolder = try #require(cliEntries.firstIndex { $0.kind == .recentFolder })
        let firstExport = try #require(cliEntries.firstIndex { $0.kind == .exportPreset })
        let firstText = try #require(cliEntries.firstIndex { $0.kind == .textPreset })
        let firstControl = try #require(cliEntries.firstIndex { $0.kind == .control || $0.kind == .setting })

        #expect(firstAction < firstTab)
        #expect(firstTab < firstStyle)
        #expect(firstStyle < firstMedia)
        #expect(firstMedia < firstFolder)
        #expect(firstFolder < firstExport)
        #expect(firstExport < firstText)
        #expect(firstText < firstControl)

        // Verify exact CLI IDs and no duplicate tab:automation.
        let tabIDs = cliEntries.filter { $0.kind == .tab }.map(\.id)
        #expect(tabIDs.filter { $0 == "tab:automation" }.count == 1)
        #expect(tabIDs.contains("tab:help"))
        #expect(tabIDs.contains("tab:updates"))
        #expect(cliEntries.contains { $0.id == "recentFolder:/Users/demo/Trip" && $0.title == "Trip" })
        #expect(cliEntries.contains { $0.id == "exportPreset:web-1080p" && $0.suggestedAction == "Export" })
        #expect(cliEntries.contains { $0.id == "textPreset:\(TextPreset.openingTitle.rawValue)" })
        #expect(cliEntries.contains { $0.id == "media:/photos/IMG_001.jpg" && $0.title == "IMG_001.jpg" })

        // Verify searchCLI finds expected entries cleanly.
        let pictureTab = try #require(PaletteCatalog.searchCLI("Go to Picture", inputs: .init(context: context), limit: 1).first)
        #expect(pictureTab.id == "action:pictureTab" && pictureTab.isEnabled && pictureTab.shortcutText == "⌘3")
        let updatesResults = PaletteCatalog.searchCLI("changelog", inputs: .init(context: context), limit: 5)
        #expect(updatesResults.contains { $0.id == "tab:updates" && $0.isEnabled })
        let speedResults = PaletteCatalog.searchCLI("Segment Speed", inputs: .init(context: context), limit: 10)
        #expect(speedResults.contains { $0.id == "action:openSegmentSpeed" })
        #expect(speedResults.contains { $0.id == "action:resetSegmentSpeed" })

        // Verify App-prefix builders preserve App ID conventions and media subfolder keywords.
        let folderEntry = PaletteCatalog.folderEntry(.init(
            idPrefix: "folder", path: "/Users/demo/Trip", title: "Trip", keywords: ["recent folder", "/Users/demo/Trip"]
        ))
        #expect(folderEntry.id == "folder:/Users/demo/Trip")

        let exportEntry = PaletteCatalog.exportPresetEntry(.init(
            idPrefix: "export", id: "web", title: "Web", keywords: ["MP4", "export", "preset"],
            suggestedAction: "Export Current Media"
        ))
        #expect(exportEntry.id == "export:web" && exportEntry.suggestedAction == "Export Current Media")

        let textEntry = PaletteCatalog.textPresetEntry(.init(
            idPrefix: "text", id: "openingTitle", title: "Opening Title", keywords: ["Title", "text", "overlay"]
        ))
        #expect(textEntry.id == "text:openingTitle")

        let recipeID = UUID()
        let recipeEntry = PaletteCatalog.recipeEntry(.init(id: recipeID, name: "Warm Look", groupTitles: ["Styles"]))
        #expect(recipeEntry.id == "recipe:\(recipeID.uuidString)" && recipeEntry.keywords == ["recipe", "Styles"])

        let unifyEntry = PaletteCatalog.unifyStyleEntry(.init(rawValue: "noir", title: "Noir"))
        #expect(unifyEntry.id == "unify:noir" && unifyEntry.suggestedAction == "Use")

        let root = URL(fileURLWithPath: "/photos")
        let nested = PaletteCatalog.MediaDescriptor(url: URL(fileURLWithPath: "/photos/day1/shot.jpg"), folder: root)
        let direct = PaletteCatalog.MediaDescriptor(url: URL(fileURLWithPath: "/photos/shot.jpg"), folder: root)
        let external = PaletteCatalog.MediaDescriptor(url: URL(fileURLWithPath: "/other/day1/shot.jpg"), folder: root)
        #expect(nested.keywords == ["day1"])
        #expect(direct.keywords.isEmpty)
        #expect(external.keywords.isEmpty)

        // Verify controlEntries with a custom disabledReason override replaces base disabledReason while keeping metadata.
        let customControls = PaletteCatalog.controlEntries(hasSelection: true, isVideo: true) { destination in
            destination == .mediaSort ? "Custom sort lock" : nil
        }
        let sortEntry = try #require(customControls.first { $0.id == PaletteDestination.mediaSort.entryID })
        let groupEntry = try #require(customControls.first { $0.id == PaletteDestination.mediaGroup.entryID })
        let baseSortEntry = PaletteDestination.mediaSort.entry(hasSelection: true, isVideo: true)
        #expect(sortEntry.disabledReason == "Custom sort lock")
        #expect(sortEntry.title == baseSortEntry.title && sortEntry.keywords == baseSortEntry.keywords)
        #expect(sortEntry.suggestedAction == baseSortEntry.suggestedAction)
        #expect(groupEntry.disabledReason == nil)
    }

    // MARK: - WorkspaceNavigationReducer

    @Test func navigationReducerHandlesFullscreenAndPreviewClicks() throws {
        var state = WorkspaceNavigationState(page: "settings", currentFile: nil)
        #expect(throws: WorkspaceNavigationError.selectMediaBeforeFullscreen) {
            try WorkspaceNavigationReducer.reduce(state: &state, action: .fullscreen(.on))
        }

        state.currentFile = "/clip.mov"
        try WorkspaceNavigationReducer.reduce(state: &state, action: .fullscreen(.on))
        #expect(state.page == "media" && state.previewMode == .fullscreen)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .fullscreen(.toggle))
        #expect(state.previewMode == nil)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .previewDoubleClick)
        #expect(state.previewMode == .fullscreen)

        // Double click does nothing off Media.
        state.page = "looks"
        state.previewMode = nil
        try WorkspaceNavigationReducer.reduce(state: &state, action: .previewDoubleClick)
        #expect(state.previewMode == nil)

        // Single click plays/pauses video on Media and clears cullCompareWithBest when starting playback.
        state.page = "media"
        state.cullCompareWithBest = true
        try WorkspaceNavigationReducer.reduce(state: &state, action: .previewSingleClick(isCurrentVideo: false))
        #expect(!state.playing && state.cullCompareWithBest)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .previewSingleClick(isCurrentVideo: true))
        #expect(state.playing && !state.cullCompareWithBest)
    }

    @Test func navigationReducerEscapePriorityAndAllGuardBranches() throws {
        // 1. Fullscreen takes priority over Shot Match reference dismissal.
        var state = WorkspaceNavigationState(
            page: "looks",
            previewMode: .fullscreen,
            currentFile: "/a.jpg",
            matchReferenceFile: "/a.jpg"
        )
        let firstEffects = try WorkspaceNavigationReducer.reduce(
            state: &state, action: .escape(editingText: false, multiPreviewActive: false)
        )
        #expect(firstEffects == [.escapeHandled])
        #expect(state.previewMode == nil)
        #expect(state.matchReferenceFile == "/a.jpg", "fullscreen exit must consume Escape before match reference")

        // 2. Guard branches that prevent dismissing Shot Match reference:
        // editingText == true
        #expect(try WorkspaceNavigationReducer.reduce(
            state: &state, action: .escape(editingText: true, multiPreviewActive: false)
        ).isEmpty)
        #expect(state.matchReferenceFile == "/a.jpg")

        // multiPreviewActive == true
        #expect(try WorkspaceNavigationReducer.reduce(
            state: &state, action: .escape(editingText: false, multiPreviewActive: true)
        ).isEmpty)
        #expect(state.matchReferenceFile == "/a.jpg")

        // cropDraft != nil
        state.cropDraft = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        #expect(try WorkspaceNavigationReducer.reduce(
            state: &state, action: .escape(editingText: false, multiPreviewActive: false)
        ).isEmpty)
        state.cropDraft = nil

        // page == "export" or "text"
        for blockedPage in ["export", "text"] {
            state.page = blockedPage
            #expect(try WorkspaceNavigationReducer.reduce(
                state: &state, action: .escape(editingText: false, multiPreviewActive: false)
            ).isEmpty)
            #expect(state.matchReferenceFile == "/a.jpg")
        }

        // matchReferenceFile != currentFile
        state.page = "looks"
        state.currentFile = "/b.jpg"
        #expect(try WorkspaceNavigationReducer.reduce(
            state: &state, action: .escape(editingText: false, multiPreviewActive: false)
        ).isEmpty)
        #expect(state.matchReferenceFile == "/a.jpg")

        // 3. All guards clear -> dismisses Shot Match reference and returns .escapeHandled.
        state.currentFile = "/a.jpg"
        let dismissEffects = try WorkspaceNavigationReducer.reduce(
            state: &state, action: .escape(editingText: false, multiPreviewActive: false)
        )
        #expect(dismissEffects == [.escapeHandled])
        #expect(state.matchReferenceFile == nil)
    }

    @Test func navigationReducerSelectionAndLayoutTransitions() throws {
        let library = ["/a.jpg", "/b.jpg", "/c.jpg", "/d.jpg"]
        var state = WorkspaceNavigationState(page: "media", currentFile: "/a.jpg", selectedFiles: ["/a.jpg"])

        // Non-extending move emits activateFile without changing selectedFiles.
        let moveEffects = try WorkspaceNavigationReducer.reduce(
            state: &state,
            action: .moveSelection(target: "/b.jpg", extending: false, shown: library, library: library)
        )
        #expect(moveEffects == [.activateFile("/b.jpg")])
        #expect(state.selectedFiles == ["/a.jpg"])

        // Extending move updates selectedFiles range and anchor.
        state.currentFile = "/b.jpg"
        let extendEffects = try WorkspaceNavigationReducer.reduce(
            state: &state,
            action: .moveSelection(target: "/d.jpg", extending: true, shown: library, library: library)
        )
        #expect(extendEffects == [.activateFile("/d.jpg")])
        #expect(state.selectedFiles == ["/a.jpg", "/b.jpg", "/c.jpg", "/d.jpg"])
        #expect(state.selectionAnchor == "/d.jpg")

        // Clear and select visible on standard page vs unify.
        #expect(try WorkspaceNavigationReducer.reduce(state: &state, action: .clearSelection).isEmpty)
        #expect(state.selectedFiles.isEmpty && state.selectionAnchor == nil)

        #expect(try WorkspaceNavigationReducer.reduce(state: &state, action: .selectVisible(shown: ["/a.jpg", "/c.jpg"])).isEmpty)
        #expect(state.selectedFiles == ["/a.jpg", "/c.jpg"])

        state.page = "unify"
        #expect(try WorkspaceNavigationReducer.reduce(state: &state, action: .selectVisible(shown: library)) == [.unifyAddVisible])
        #expect(try WorkspaceNavigationReducer.reduce(state: &state, action: .clearSelection) == [.unifyClear])

        // Layout toggles & multi-page clamping
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleMediaGrid)
        #expect(state.layout.selector == .rows && state.previewGallery == .grid)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleMediaGrid)
        #expect(state.layout.selector == .strip && state.previewGallery == .filmstrip)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleInspector)
        #expect(!state.layout.inspector)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleLanes)
        #expect(!state.layout.lanes)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .setSafeZoneGuide(.instagramReel))
        #expect(state.layout.safeZoneGuide == .instagramReel)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .setArrangement(.multi))
        #expect(state.layout.arrangement == .multi)

        // 10 files with default multiPerPage == 4 -> 3 pages
        try WorkspaceNavigationReducer.reduce(state: &state, action: .multiPage(.next, fileCount: 10))
        #expect(state.multiPage == 2)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .multiPage(.number(99), fileCount: 10))
        #expect(state.multiPage == 3)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .multiPage(.previous, fileCount: 10))
        #expect(state.multiPage == 2)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .multiPage(.number(0), fileCount: 0))
        #expect(state.multiPage == 1)

        state.currentFile = "/a.jpg"
        state.page = "media"
        try WorkspaceNavigationReducer.reduce(state: &state, action: .fullscreen(.on))
        #expect(state.previewMode == .fullscreen)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .resetUI)
        #expect(state.layout == .defaults && state.previewGallery == nil && state.multiPage == nil)
        #expect(state.previewMode != .fullscreen, "Reset UI leaves Full Screen Preview")

        // Expand Preview hides all three regions, and puts back what it hid.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleExpandedPreview)
        #expect(state.layout.isPreviewExpanded)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleExpandedPreview)
        #expect(state.layout.inspector && state.layout.lanes && state.layout.selector == LayoutPreferences.defaults.selector)
        #expect(state.previewExpansion == nil)

        // Settings can make it hide the inspector only.
        state.expandPreviewHides = .inspector
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleExpandedPreview)
        #expect(!state.layout.inspector && state.layout.lanes)
        #expect(state.layout.selector == LayoutPreferences.defaults.selector)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleExpandedPreview)
        #expect(state.layout == .defaults && state.previewExpansion == nil)
    }

    @Test func navigationReducerCropDraftPaletteJumpMatchCullAndTrays() throws {
        var state = WorkspaceNavigationState(
            page: "media",
            previewMode: .fullscreen,
            layout: LayoutPreferences(inspector: false),
            currentFile: "/a.jpg",
            playing: true,
            compare: "creative",
            previewLook: "warm"
        )

        // Tab shortcut clears compare & previewLook and exits fullscreen on page switch.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.workflowsTab))
        #expect(state.page == "automation" && state.previewMode == nil)
        #expect(state.compare == nil && state.previewLook == nil)

        // Palette jump on same tab exits fullscreen and reveals hidden inspector.
        state.page = "media"
        state.previewMode = .fullscreen
        state.layout.inspector = false
        let sameTabEffects = try WorkspaceNavigationReducer.reduce(
            state: &state, action: .jumpToPaletteDestination(pageName: "media")
        )
        #expect(sameTabEffects == [.paletteJumped(pageName: "media", exitedFullscreen: true, revealedInspector: true)])
        #expect(state.previewMode == nil && state.layout.inspector)

        // Cross-page palette jump while in fullscreen reports exitedFullscreen == true and switches page.
        state.page = "media"
        state.previewMode = .fullscreen
        state.layout.inspector = false
        let crossTabFullscreenEffects = try WorkspaceNavigationReducer.reduce(
            state: &state, action: .jumpToPaletteDestination(pageName: "picture")
        )
        #expect(crossTabFullscreenEffects == [.paletteJumped(pageName: "picture", exitedFullscreen: true, revealedInspector: true)])
        #expect(state.page == "picture" && state.previewMode == nil && state.layout.inspector)

        // Cross-page palette jump when not in fullscreen reports exitedFullscreen == false.
        let crossTabNormalEffects = try WorkspaceNavigationReducer.reduce(
            state: &state, action: .jumpToPaletteDestination(pageName: "looks")
        )
        #expect(crossTabNormalEffects == [.paletteJumped(pageName: "looks", exitedFullscreen: false, revealedInspector: false)])
        #expect(state.page == "looks" && state.previewMode == nil)

        // Crop draft lifecycle: same file preserves geometryDraft, new file resets geometryDraft.
        let rect1 = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        var geo = PictureGeometry()
        geo.straighten = 2.5
        try WorkspaceNavigationReducer.reduce(state: &state, action: .setCropDraft(rect1, geometry: geo, file: "/a.jpg"))
        try WorkspaceNavigationReducer.reduce(state: &state, action: .dragCrop(CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)))
        #expect(state.page == "picture" && !state.playing)
        #expect(state.geometryDraft == geo && state.draftFile == "/a.jpg")

        state.currentFile = "/b.jpg"
        try WorkspaceNavigationReducer.reduce(state: &state, action: .dragCrop(rect1))
        #expect(state.geometryDraft == nil && state.draftFile == "/b.jpg")

        try WorkspaceNavigationReducer.reduce(state: &state, action: .discardCropDraft)
        #expect(state.cropDraft == nil && state.geometryDraft == nil && state.draftFile == nil)

        // Match picker & reference comparison
        state.currentFile = nil
        #expect(throws: WorkspaceNavigationError.selectMediaBeforeMatchPicker) {
            try WorkspaceNavigationReducer.reduce(state: &state, action: .openMatchPicker)
        }

        state.currentFile = "/b.jpg"
        state.layout.inspector = false
        state.playing = true
        state.compare = "creative"
        state.previewLook = "cool"
        try WorkspaceNavigationReducer.reduce(state: &state, action: .openMatchPicker)
        #expect(state.page == "looks" && state.layout.inspector && !state.playing)
        #expect(state.compare == nil && state.previewLook == nil && state.matchPickerFile == "/b.jpg")

        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleMatchReference(currentHasShotMatch: false))
        #expect(state.matchReferenceFile == nil)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleMatchReference(currentHasShotMatch: true))
        #expect(state.matchReferenceFile == "/b.jpg")
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleMatchReference(currentHasShotMatch: true))
        #expect(state.matchReferenceFile == nil)

        // Cull mode toggle & cache-load effect
        state.currentFile = nil
        let cullOnEffects = try WorkspaceNavigationReducer.reduce(state: &state, action: .setCullMode(.on))
        #expect(state.cullMode && state.page == "media")
        #expect(cullOnEffects == [.loadCullCache(activateFirstIfUnselected: true)])

        state.cullCompareWithBest = true
        let cullOffEffects = try WorkspaceNavigationReducer.reduce(state: &state, action: .setCullMode(.off))
        #expect(!state.cullMode && !state.cullCompareWithBest && cullOffEffects.isEmpty)

        // Plan 58 History & Jobs trays + Reset Edits cleanup
        try WorkspaceNavigationReducer.reduce(state: &state, action: .setHistoryTray(.toggle))
        #expect(state.historyTrayOpen)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .setHistoryTray(.off))
        #expect(!state.historyTrayOpen)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .setJobsTray(.on))
        #expect(state.jobsTrayOpen)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .setJobsTray(.toggle))
        #expect(!state.jobsTrayOpen)

        state.previewLook = "warm"
        state.cropDraft = rect1
        state.matchReferenceFile = "/b.jpg"
        try WorkspaceNavigationReducer.reduce(state: &state, action: .resetEditsCleanup(clearCropDraft: true))
        #expect(state.previewLook == nil && state.cropDraft == nil && state.matchReferenceFile == nil)
    }
}
