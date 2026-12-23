import CoreGraphics
import Foundation
@testable import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct InteractionReducerTests {
    // MARK: - Shortcuts

    @Test func activeScopesMatchTheRulesOnEveryPage() {
        let pages = [
            "media", "looks", "touchup", "picture", "video", "video-effects", "audio", "text", "export",
            "record", "unify", "batch", "generation", "automation", "settings", "help", "updates",
        ]
        #expect(Set(pages) == Set(WorkspaceSurface.allPages))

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

        // 1. Without selection: `.asset` MUST NOT be present on any page.
        for page in pages {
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
        for page in pages {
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

        // 2c. In Cull its own keys come first: Space, 0 and the numbers sort pictures there and play or zoom elsewhere.
        let keys = ShortcutProfile()
        for (key, inCull, outside) in [
            ("space", ShortcutAction.toggleFiveStars, ShortcutAction.playPause), ("0", .clearMark, .toggleZoom), ("1", .cullPicks, .zoomFit),
        ] {
            for culls in [true, false] {
                let scopes = ShortcutContext(page: "media", hasSelection: true, isVideo: true, cullMode: culls).activeScopes()
                #expect(keys.matching(ShortcutChord(key), in: scopes) == (culls ? inCull : outside), "\(key)")
            }
        }
        #expect(ShortcutAction.allCases.allSatisfy { action in
            keys.bindings(for: action).allSatisfy { keys.conflicts(for: $0, assigning: action).isEmpty }
        })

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

        // 5. Delete never acts on a timeline that is off screen.
        var offScreen = ShortcutContext(page: "looks", hasSelection: true, isVideo: true, selectedTimelineSegment: true)
        #expect(offScreen.activeScopes().contains(.timelineSelection))
        #expect(offScreen.canPerformAppShortcut(.deleteSection) == nil, "the app checks what is selected")
        offScreen.timelineInView = false
        #expect(!offScreen.activeScopes().contains(.timelineSelection))
        #expect(offScreen.canPerformAppShortcut(.deleteSection) == false)
        offScreen.selectedTimelineSegment = false
        offScreen.selectedTimelineItem = true
        #expect(!offScreen.activeScopes().contains(.timelineSelection))
    }

    // MARK: - Page layout

    @Test func everyPageResolvesRegionsAndControlsConsistently() {
        let expectedPages: [(page: String, surface: WorkspaceSurface, role: TraySelectorRole,
                             clipTransport: TrayTransport, stillTransport: TrayTransport,
                             hasStyleShelf: Bool, showsPreviewControls: Bool)] = [
            ("media", .stage, .choose, .clip, .none, true, true),
            ("looks", .stage, .choose, .clip, .none, true, true),
            ("touchup", .stage, .choose, .clip, .none, false, true),
            ("picture", .stage, .choose, .clip, .none, false, true),
            ("video", .stage, .choose, .clip, .none, false, true),
            ("video-effects", .stage, .choose, .clip, .none, false, true),
            ("audio", .stage, .choose, .clip, .none, false, true),
            ("text", .stage, .choose, .clip, .none, false, true),
            ("export", .stage, .choose, .clip, .none, false, true),
            ("record", .stage, .recordAttachments, .none, .none, false, false),
            ("unify", .storyboard, .storyboardMembership, .storyboard, .storyboard, false, false),
            ("batch", .stage, .choose, .clip, .none, false, true),
            ("generation", .stage, .choose, .clip, .none, false, true),
            ("automation", .stage, .choose, .clip, .none, false, true),
            ("settings", .stage, .choose, .clip, .none, false, true),
            ("help", .stage, .choose, .clip, .none, false, true),
            ("updates", .stage, .choose, .clip, .none, false, true),
            ("unknown", .page, .choose, .clip, .none, false, false),
            ("workflows", .page, .choose, .clip, .none, false, false),
            ("styles", .page, .choose, .clip, .none, false, false),
        ]
        #expect(Array(expectedPages.prefix(WorkspaceSurface.allPages.count).map(\.page)) == WorkspaceSurface.allPages)
        for row in expectedPages {
            #expect(WorkspaceSurface.resolved(page: row.page) == row.surface, "\(row.page)")
            #expect(WorkspaceSurface.hasPhotoStyleShelf(page: row.page) == row.hasStyleShelf, "\(row.page)")
            // Undo acts on what the page shows: the reel, the recording layout, or the file's own edits.
            let undone: HistoryDocument = ["unify": .reel, "record": .recordCapture][row.page] ?? .edits
            #expect(WorkspaceSurface.historyDocument(page: row.page) == undone, "\(row.page)")
            for media in PreviewMediaKind.allCases {
                for hasLibraryMedia in [false, true] {
                    for mode in [PreviewMode.editor, .fullscreen] {
                        let regions = PreviewLayout.resolve(PreviewLayout.Inputs(
                            page: row.page, mode: mode, media: media, hasLibraryMedia: hasLibraryMedia
                        ))
                        let label = "\(row.page) \(media) lib:\(hasLibraryMedia) \(mode)"
                        let expectedTransport = media == .video ? row.clipTransport : row.stillTransport
                        let expectedPlacement: PreviewControlsPlacement = if row.showsPreviewControls {
                            media == .video ? .clipTransport : .standaloneRow
                        } else {
                            .none
                        }
                        #expect(regions.surface == row.surface, "\(label)")
                        #expect(regions.selectorRole == row.role, "\(label)")
                        #expect(regions.transport == expectedTransport, "\(label)")
                        #expect(regions.controlsPlacement == expectedPlacement, "\(label)")
                        #expect(regions.showsPreviewControls == row.showsPreviewControls, "\(label)")
                        #expect(regions.controlsRowHeight == (expectedPlacement == .standaloneRow ? 34 : 0), "\(label)")
                        #expect(regions.showsStyleCarousel == (mode == .editor && row.hasStyleShelf
                                                               && media == .still), "\(label)")
                        let expectedLanes = expectedTransport.supportsLanes && !WorkspaceSurface.lanesStartHidden(page: row.page)
                        #expect(regions.showsLanes == expectedLanes, "\(label)")
                    }
                }
            }
        }
    }

    // MARK: - WorkspaceNavigationReducer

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

        // 4. Full Screen Preview opens from anywhere with a file, and by a double click on Media.
        state = WorkspaceNavigationState(page: "settings", currentFile: nil)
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

        // History and Jobs trays, and what Reset Edits clears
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
