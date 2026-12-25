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
        #expect(compositeCtx.activeScopes() == [.global, .browser, .record, .composite, .playback, .timeline])
        #expect(compositeCtx.canPerformAppShortcut(.compositeLayout1) == nil)
        #expect(compositeCtx.canPerformAppShortcut(.compositeNextFocus) == nil)
        #expect(compositeCtx.canPerformAppShortcut(.compositeCutScene) == nil)

        // 2c. In Cull its own keys come first: Space and the numbers sort pictures there, and Z looks closely.
        let keys = ShortcutProfile()
        let cullKeys: [(String, ShortcutAction, ShortcutAction?)] = [
            ("space", .toggleFiveStars, .playPause), ("z", .closeLook, .toggleZoom), ("0", .clearMark, .clearMark), ("1", .cullPicks, nil),
        ]
        for (key, inCull, outside) in cullKeys {
            for culls in [true, false] {
                // With nothing selected none of these can run. The key still belongs to the winner, not to the next in line.
                for selected in [true, false] {
                    let context = ShortcutContext(page: "media", hasSelection: selected, isVideo: true, cullMode: culls)
                    guard culls || selected else { continue }
                    #expect(context.command(for: [ShortcutChord(key)], in: keys)?.command
                        == (culls ? inCull : outside).map(KeyCommand.action), "\(key)")
                }
            }
        }
        #expect(!ShortcutContext(page: "media", isVideo: true, cullMode: true).canPerformHeadlessShortcut(.toggleFiveStars))
        #expect(ShortcutAction.allCases.allSatisfy { action in
            keys.bindings(for: action).allSatisfy { keys.conflicts(for: $0, assigning: action).isEmpty }
        })

        // 3. Unify’s playback and timeline strictly follow `unifyHasPlan` regardless of `isVideo`.
        let unifyWithPlan = ShortcutContext(page: "unify", hasSelection: false, isVideo: false, unifyHasPlan: true)
        #expect(unifyWithPlan.activeScopes() == [.global, .browser, .playback, .timeline])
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
        // (matching `ShortcutScope.canMeet` so `[`/`]` resize the brush instead of being shadowed by video speed).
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

    @Test func everyPageResolvesRegionsAndControlsConsistently() throws {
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

        // The guide names each key once, for the command the key would run, on every tab and in every mode.
        var screens = (WorkspaceSurface.allPages + [ShortcutContext.hubPage]).map {
            ShortcutContext(page: $0, hasSelection: true, isVideo: true, unifyHasPlan: true, fixedPlaces: $0 == "hub" ? [.hub] : [])
        }
        func screen(_ page: String, _ change: (inout ShortcutContext) -> Void) {
            var context = ShortcutContext(page: page, hasSelection: true, isVideo: true)
            change(&context)
            screens.append(context)
        }
        screen("media") { $0.cullMode = true; $0.escapeStep = .leaveCull }
        screen("media") { $0.clipsMode = true; $0.fixedPlaces = [.clipSequence, .clip]; $0.escapeStep = .leaveClipSequence }
        screen("picture") { $0.cropEditing = true }
        screen("touchup") {
            $0.retouchEditing = true
            $0.fixedPlaces = [.retouch, .retouchSelection, .retouchSpot, .retouchPan]
            $0.escapeStep = .leaveRetouch
        }
        screen("looks") { $0.brushEditing = true; $0.fixedPlaces = [.brushPan]; $0.escapeStep = .stopBrushing }
        screen("unify") { $0.recordCompositeActive = true; $0.fixedPlaces = [.layoutStudio, .layoutPart, .layoutCustomPart] }
        screen("unify") { $0.unifyHasPlan = true; $0.fixedPlaces = [.reelShot] }
        screen("record") { $0.recordSection = .stream; $0.fixedPlaces = [.stream] }
        screen("video") { $0.selectedTimelineSegment = true }
        screen("video") { $0.hasSelectedMoment = true; $0.hasSelectedSuggestedMoment = true; $0.fixedPlaces = [.suggestedMoment] }
        screen("text") { $0.selectedTextOverlay = true }
        screen("automation") { $0.fixedPlaces = [.workflowStep] }
        var profile = ShortcutProfile()
        profile.set(ShortcutChord("j", .option), for: .enhance)
        for context in screens {
            let scopes = context.activeScopes()
            let guide = ShortcutGuide(context: context, profile: profile, reason: { _ in nil })
            let keys = guide.rows.flatMap(\.keys)
            let label = "\(guide.title) \(context.fixedPlaces.map(\.rawValue)) \(scopes.map(\.rawValue))"
            #expect(Set(keys.map(\.chord)).count == keys.count, "\(label)")
            for key in keys {
                switch key.command {
                case .action(let action):
                    #expect(profile.matching(key.chord, in: scopes) == action, "\(label): \(key.chord.display) isn’t \(key.title)")
                    #expect(FixedKey.matching(key.chord, in: context.fixedPlaces.filter { $0.level > action.scope.level }) == nil,
                            "\(label): \(key.chord.display) isn’t \(key.title)")
                case .fixed(.escape): #expect(context.escapeStep?.title == key.title, "\(label)")
                case .fixed(let fixed): #expect(FixedKey.matching(key.chord, in: context.fixedPlaces) == fixed, "\(label)")
                case nil: Issue.record("\(label): \(key.title) runs nothing")
                }
            }
            if context.clipsMode {
                for fixed in [FixedKey.clipNavigate, .clipReorder, .clipRemove] {
                    #expect(keys.filter { $0.command == .fixed(fixed) }.map(\.chord) == fixed.chords, "\(label): \(fixed.title)")
                }
            }
            // Nothing that works is missing.
            guard context.page != ShortcutContext.hubPage else { continue }
            let listed = Set(keys.map(\.chord))
            for action in ShortcutAction.allCases {
                if let index = TabPage.actions.firstIndex(of: action), index >= TabPage.beside(context.page).count { continue }
                let own = profile.bindings(for: action).filter { scopes.contains(action.scope(for: $0)) }
                #expect(listed.isSuperset(of: own), "\(label): no \(action.title)")
            }
        }

        // On the Reel, Select Shown and Clear Selection fill and empty the reel, and are named as its buttons are.
        for (page, names) in [("unify", ["Add All Shown", "Clear Reel"]), ("media", ["Select Shown", "Clear Selection"])] {
            let guide = ShortcutGuide(context: ShortcutContext(page: page, hasSelection: true), profile: profile, reason: { _ in nil })
            let row = try #require(guide.rows.first { $0.keys.contains { $0.command == .action(.selectVisible) } })
            #expect(row.title == names.joined(separator: " or ") && row.keys.map(\.title) == names)
            for entries in [PaletteCatalog.shortcutEntries(page: page),
                            PaletteCatalog.buildCLIEntries(.init(context: ShortcutContext(page: page)))] {
                #expect([ShortcutAction.selectVisible, .clearSelection].map { action in
                    entries.first { $0.shortcutAction == action }?.title
                } == names)
                // The ordinary name still finds it.
                #expect(PaletteIndex(entries: entries).search("clear selection").contains { $0.shortcutAction == .clearSelection })
            }
        }
        #expect(ShortcutAction.selectVisible.title(onPage: nil) == "Select Shown")

        // Its badges: a crowded row of small buttons, one at the window's edge, and a command with two controls.
        let window = CGRect(x: 0, y: 0, width: 400, height: 300)
        let badge = CGSize(width: 32, height: 18)
        func control(_ command: String, _ frame: CGRect) -> KeyBadgeLayout.Control { .init(command: command, frame: frame, badge: badge) }
        let row = (0..<8).map { control("button\($0)", CGRect(x: 100 + CGFloat($0) * 30, y: 100, width: 26, height: 28)) }
        let edge = control("edge", CGRect(x: 374, y: 0, width: 26, height: 28))
        let frames = KeyBadgeLayout.frames(for: row + [edge], in: window)
        let placed = frames.compactMap { $0 }
        #expect(placed.count == 9, "every control has room for its key")
        for (index, frame) in placed.enumerated() {
            #expect(window.contains(frame), "\(frame) leaves the window")
            #expect(!placed.dropFirst(index + 1).contains(where: frame.intersects), "\(frame) covers another key")
        }
        // The rail: a symbol over a label, with the guide's panel close beside it. No key covers a label.
        let rail = (0..<4).map {
            KeyBadgeLayout.Control(command: "tab\($0)", frame: CGRect(x: 2, y: 20 + CGFloat($0) * 49, width: 52, height: 47),
                                   badge: CGSize(width: 26, height: 18))
        }
        for blocked in [[], [CGRect(x: 68, y: 40, width: 300, height: 250)]] {
            let keys = KeyBadgeLayout.frames(for: rail, in: window, avoiding: blocked)
            #expect(Set(keys.map { $0?.minX }).count == 1, "one column: \(keys)")
            for (tab, key) in zip(rail, keys) {
                let key = try #require(key)
                #expect(!rail.contains { key.intersects(CGRect(x: $0.frame.minX, y: $0.frame.maxY - 17, width: 52, height: 14)) }, "\(key) covers a label")
                #expect(!key.intersects(tab.frame.insetBy(dx: 18, dy: 6)), "\(key) covers its symbol")
            }
        }
        // Buttons narrower than their keys: the keys share one line, each over its own button.
        let small = (0..<4).map { control("small\($0)", CGRect(x: 10 + CGFloat($0) * 32, y: 270, width: 28, height: 28)) }
        let line = KeyBadgeLayout.frames(for: small, in: window).compactMap { $0 }
        #expect(line.count == 4 && Set(line.map(\.minY)).count == 1, "\(line)")
        #expect(zip(small, line).allSatisfy { $1.minX <= $0.frame.midX && $1.maxX >= $0.frame.midX }, "\(line)")
        // A label keeps its middle clear, however many keys are round it.
        let label = control("label", CGRect(x: 40, y: 200, width: 90, height: 28))
        let own = try #require(KeyBadgeLayout.frames(for: [label], in: window)[0])
        #expect(!own.intersects(label.frame.insetBy(dx: 12, dy: 7)) && own.intersects(label.frame))
        let inner = control("label", label.frame.insetBy(dx: 4, dy: 2))
        #expect(KeyBadgeLayout.frames(for: [label, inner], in: window).compactMap { $0 }.count == 1, "one command, one key")
        let panel = CGRect(x: 0, y: 190, width: 400, height: 60)
        #expect(KeyBadgeLayout.frames(for: [label], in: window, avoiding: [panel]) == [nil], "nothing over the panel")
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
        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.automationTab))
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
