import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkspaceNavigationReducerTests {
    @Test func enteringRecordOrUnifyStopsPlaybackWhileEditingTabsKeepPlayback() throws {
        // Navigating between editing tabs keeps clip playback alive.
        var state = WorkspaceNavigationState(page: "media", currentFile: "/clip.mov", playing: true)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "looks"))
        #expect(state.page == "looks" && state.playing)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.pictureTab))
        #expect(state.page == "picture" && state.playing)

        // Navigating to Record via .navigate pauses background clip playback.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "record"))
        #expect(state.page == "record" && !state.playing)

        // Navigating to Record via .tabShortcut(.recordTab) pauses playback.
        state.page = "media"
        state.playing = true
        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.recordTab))
        #expect(state.page == "record" && !state.playing)

        // Navigating to Record via palette jump pauses playback.
        state.page = "looks"
        state.playing = true
        try WorkspaceNavigationReducer.reduce(state: &state, action: .jumpToPaletteDestination(pageName: "record"))
        #expect(state.page == "record" && !state.playing)

        // Navigating to Unify also pauses background clip playback.
        state.page = "media"
        state.playing = true
        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.unifyTab))
        #expect(state.page == "unify" && !state.playing)
    }

    @Test func navigationStateHistoryDocumentTracksPageRecordSectionAndPhase() {
        var state = WorkspaceNavigationState(page: "media")
        #expect(state.historyDocument == .edits)

        state.page = "unify"
        #expect(state.historyDocument == .reel)

        state.page = "record"
        state.recordSection = .capture
        state.recordPhase = .idle
        #expect(state.historyDocument == .recordCapture)

        state.recordPhase = nil
        #expect(state.historyDocument == .recordCapture)

        for phase in [RecordPhaseKind.countdown, .recording, .finalising, .review] {
            state.recordPhase = phase
            #expect(state.historyDocument == .edits, "phase \(phase)")
        }

        state.recordSection = .composite
        state.recordPhase = .idle
        #expect(state.historyDocument == .composite)

        state.recordSection = .stream
        state.recordPhase = .idle
        #expect(state.historyDocument == .recordCapture)

        state.recordPhase = nil
        #expect(state.historyDocument == .recordCapture)

        for phase in [RecordPhaseKind.countdown, .recording, .finalising, .review] {
            state.recordPhase = phase
            #expect(state.historyDocument == .edits, "stream phase \(phase)")
        }
    }

    @Test func shortcutContextRoutesScopesAndTransportActionsAcrossAllTrayTransports() {
        // 1. .clip transport (editing tab with video)
        let clipCtx = ShortcutContext(page: "media", hasSelection: true, isVideo: true)
        #expect(clipCtx.activeTrayTransport == .clip)
        #expect(clipCtx.activeScopes().contains(.video))
        for action in ShortcutContext.transportActions {
            #expect(clipCtx.canPerformAppShortcut(action) == true, "clip app \(action)")
            #expect(clipCtx.canPerformHeadlessShortcut(action) == true, "clip headless \(action)")
        }
        #expect(clipCtx.headlessPaletteUnavailableReason(for: .playPause) == nil)
        #expect(clipCtx.headlessPaletteUnavailableReason(for: .stop) == nil)
        #expect(clipCtx.headlessPaletteUnavailableReason(for: .nextFrame) == "Available in the app")

        // 2. .none transport (Capture idle / Stream / still on Media)
        let captureIdleCtx = ShortcutContext(
            page: "record", hasSelection: true, isVideo: true,
            recordSection: .capture, recordPhase: .idle
        )
        #expect(captureIdleCtx.activeTrayTransport == .none)
        #expect(captureIdleCtx.activeScopes() == [.global, .browser, .record])
        for action in ShortcutContext.transportActions {
            #expect(captureIdleCtx.canPerformAppShortcut(action) == false, "capture idle app \(action)")
            #expect(captureIdleCtx.canPerformHeadlessShortcut(action) == false, "capture idle headless \(action)")
            #expect(captureIdleCtx.headlessPaletteUnavailableReason(for: action) == "Only available while previewing media, Review, or Composite")
        }

        let streamCtx = ShortcutContext(
            page: "record", hasSelection: true, isVideo: true,
            recordSection: .stream, recordPhase: .review
        )
        #expect(streamCtx.activeTrayTransport == .none)
        #expect(streamCtx.activeScopes() == [.global, .browser, .record])
        #expect(streamCtx.canPerformAppShortcut(.playPause) == false)

        // 3. .composite transport
        let compositeReady = ShortcutContext(
            page: "record", hasSelection: true, isVideo: true,
            recordSection: .composite, compositeHasDuration: true
        )
        #expect(compositeReady.activeTrayTransport == .composite)
        #expect(compositeReady.activeScopes() == [.global, .browser, .record, .composite])
        #expect(!compositeReady.activeScopes().contains(.video))
        for action in ShortcutContext.transportActions {
            #expect(compositeReady.canPerformAppShortcut(action) == nil, "composite app \(action)")
            #expect(compositeReady.canPerformHeadlessShortcut(action) == true, "composite headless \(action)")
        }
        #expect(compositeReady.headlessPaletteUnavailableReason(for: .playPause) == nil)
        #expect(compositeReady.headlessPaletteUnavailableReason(for: .stop) == nil)

        let compositeEmpty = ShortcutContext(
            page: "record", recordSection: .composite, compositeHasDuration: false
        )
        for action in ShortcutContext.transportActions {
            #expect(compositeEmpty.canPerformAppShortcut(action) == nil)
            #expect(compositeEmpty.canPerformHeadlessShortcut(action) == false)
            #expect(compositeEmpty.headlessPaletteUnavailableReason(for: action) == "Only available while previewing media, Review, or Composite")
        }

        // 4. .recordReview transport
        let reviewReady = ShortcutContext(
            page: "record", hasSelection: true, isVideo: true,
            recordSection: .capture, recordPhase: .review, recordReviewHasMedia: true
        )
        #expect(reviewReady.activeTrayTransport == .recordReview)
        #expect(reviewReady.activeScopes() == [.global, .browser, .record, .video, .videoArrows])
        for action in ShortcutContext.transportActions {
            #expect(reviewReady.canPerformAppShortcut(action) == nil, "review app \(action)")
            #expect(reviewReady.canPerformHeadlessShortcut(action) == true, "review headless \(action)")
        }
        #expect(reviewReady.headlessPaletteUnavailableReason(for: .playPause) == nil)
        #expect(reviewReady.headlessPaletteUnavailableReason(for: .stop) == nil)

        // Non-transport .video editing actions (including .grabFrame and .copyFrame) are disallowed during Record Review.
        #expect(ShortcutContext.recordReviewDisallowedVideoActions.contains(.grabFrame))
        #expect(ShortcutContext.recordReviewDisallowedVideoActions.contains(.copyFrame))
        for blocked in ShortcutContext.recordReviewDisallowedVideoActions {
            #expect(reviewReady.canPerformAppShortcut(blocked) == false, "review blocked app \(blocked)")
            #expect(reviewReady.canPerformHeadlessShortcut(blocked) == false, "review blocked headless \(blocked)")
            #expect(reviewReady.headlessPaletteUnavailableReason(for: blocked) == "Select a video in an editing tab", "review blocked palette \(blocked)")
        }

        // .toggleTimelineLanes is gated directly on activeTrayTransport.supportsLanes with context-specific reasons.
        #expect(clipCtx.canPerformAppShortcut(.toggleTimelineLanes) == true)
        #expect(clipCtx.canPerformHeadlessShortcut(.toggleTimelineLanes) == true)
        #expect(clipCtx.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == nil)

        #expect(compositeReady.canPerformAppShortcut(.toggleTimelineLanes) == true)
        #expect(compositeReady.canPerformHeadlessShortcut(.toggleTimelineLanes) == true)
        #expect(compositeReady.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == nil)

        #expect(reviewReady.canPerformAppShortcut(.toggleTimelineLanes) == true)
        #expect(reviewReady.canPerformHeadlessShortcut(.toggleTimelineLanes) == true)
        #expect(reviewReady.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == nil)

        #expect(captureIdleCtx.canPerformAppShortcut(.toggleTimelineLanes) == false)
        #expect(captureIdleCtx.canPerformHeadlessShortcut(.toggleTimelineLanes) == false)
        #expect(captureIdleCtx.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == "Not used while setting up Capture.")

        #expect(streamCtx.canPerformAppShortcut(.toggleTimelineLanes) == false)
        #expect(streamCtx.canPerformHeadlessShortcut(.toggleTimelineLanes) == false)
        #expect(streamCtx.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == "Not used while streaming.")

        let stillMediaCtx = ShortcutContext(page: "media", hasSelection: true, isVideo: false, isStill: true)
        #expect(stillMediaCtx.canPerformAppShortcut(.toggleTimelineLanes) == false)
        #expect(stillMediaCtx.canPerformHeadlessShortcut(.toggleTimelineLanes) == false)
        #expect(stillMediaCtx.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == "Needs a video clip, Reel, Review, or Composite")

        let reviewEmpty = ShortcutContext(
            page: "record", recordSection: .capture, recordPhase: .review, recordReviewHasMedia: false
        )
        #expect(reviewEmpty.activeTrayTransport == .recordReview)
        #expect(reviewEmpty.activeScopes() == [.global, .browser, .record])
        for action in ShortcutContext.transportActions {
            #expect(reviewEmpty.canPerformAppShortcut(action) == nil)
            #expect(reviewEmpty.canPerformHeadlessShortcut(action) == false)
            #expect(reviewEmpty.headlessPaletteUnavailableReason(for: action) == "Only available while previewing media, Review, or Composite")
        }

        // 5. .storyboard transport (Unify) — full transport & timeline parity
        let unifyPlan = ShortcutContext(page: "unify", unifyHasPlan: true)
        #expect(unifyPlan.activeTrayTransport == .storyboard)
        #expect(unifyPlan.canPerformAppShortcut(.toggleTimelineLanes) == true)
        #expect(unifyPlan.canPerformHeadlessShortcut(.toggleTimelineLanes) == true)
        #expect(unifyPlan.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == nil)
        for action in ShortcutContext.transportActions {
            #expect(unifyPlan.canPerformAppShortcut(action) == nil, "unify app \(action)")
            #expect(unifyPlan.canPerformHeadlessShortcut(action) == true, "unify headless \(action)")
            let expectedReason: String? = (action == .playPause || action == .stop) ? nil : "Available in the app"
            #expect(unifyPlan.headlessPaletteUnavailableReason(for: action) == expectedReason, "unify reason \(action)")
        }

        let unifyEmpty = ShortcutContext(page: "unify", unifyHasPlan: false)
        for action in ShortcutContext.transportActions {
            #expect(unifyEmpty.canPerformAppShortcut(action) == false, "unify empty app \(action)")
            #expect(unifyEmpty.canPerformHeadlessShortcut(action) == false, "unify empty headless \(action)")
        }
    }

    @Test func newRecordTrayAndCompositeRoundTripShortcutActionsAndNoConflicts() {
        let profile = ShortcutProfile()
        #expect(profile.validationProblems().isEmpty)

        // Verify .composite and .video remain non-overlapping for `B` (.split vs .compositeCutScene).
        #expect(profile.conflicts(for: ShortcutChord("b"), assigning: .compositeCutScene).isEmpty)
        #expect(profile.matching(ShortcutChord("b"), in: [.global, .browser, .record, .composite]) == .compositeCutScene)
        #expect(profile.matching(ShortcutChord("b"), in: [.global, .browser, .picture, .video]) == .split)

        for action in [ShortcutAction.addSelectionToComposite, .returnToComposite, .switchTrayToTakes] {
            #expect(action.scope == .global)
            #expect(action.defaults.isEmpty)
        }
        #expect(ShortcutAction.addSelectionToComposite.title == "Add Selection to Composite")
        #expect(ShortcutAction.returnToComposite.title == "Back to Composite")
        #expect(ShortcutAction.switchTrayToTakes.title == "Show Session Takes in Media Selector")

        // Availability & unavailable reasons
        let noSelectionMedia = ShortcutContext(page: "media", hasBatchSelection: false, hasCompositeReturnTarget: false)
        #expect(noSelectionMedia.canPerformAppShortcut(.addSelectionToComposite) == false)
        #expect(noSelectionMedia.canPerformHeadlessShortcut(.addSelectionToComposite) == false)
        #expect(noSelectionMedia.headlessPaletteUnavailableReason(for: .addSelectionToComposite) == "Select media first")
        #expect(noSelectionMedia.canPerformAppShortcut(.returnToComposite) == false)
        #expect(noSelectionMedia.canPerformHeadlessShortcut(.returnToComposite) == false)
        #expect(noSelectionMedia.headlessPaletteUnavailableReason(for: .returnToComposite) == "Open a Composite source in the editor first")
        #expect(noSelectionMedia.canPerformAppShortcut(.switchTrayToTakes) == false)
        #expect(noSelectionMedia.canPerformHeadlessShortcut(.switchTrayToTakes) == false)
        #expect(noSelectionMedia.headlessPaletteUnavailableReason(for: .switchTrayToTakes) == "Only on Compose › Composite")

        let readyEditor = ShortcutContext(page: "looks", hasBatchSelection: true, hasCompositeReturnTarget: true)
        #expect(readyEditor.canPerformAppShortcut(.addSelectionToComposite) == true)
        #expect(readyEditor.canPerformHeadlessShortcut(.addSelectionToComposite) == true)
        #expect(readyEditor.headlessPaletteUnavailableReason(for: .addSelectionToComposite) == nil)
        #expect(readyEditor.canPerformAppShortcut(.returnToComposite) == true)
        #expect(readyEditor.canPerformHeadlessShortcut(.returnToComposite) == true)
        #expect(readyEditor.headlessPaletteUnavailableReason(for: .returnToComposite) == nil)
        #expect(readyEditor.canPerformAppShortcut(.switchTrayToTakes) == false)

        let onComposite = ShortcutContext(
            page: "unify",
            recordCompositeActive: true,
            hasBatchSelection: true,
            hasCompositeReturnTarget: true
        )
        #expect(onComposite.canPerformAppShortcut(.returnToComposite) == false)
        #expect(onComposite.canPerformHeadlessShortcut(.returnToComposite) == false)
        #expect(onComposite.headlessPaletteUnavailableReason(for: .returnToComposite) == "Open a Composite source in the editor first")
        #expect(onComposite.canPerformAppShortcut(.switchTrayToTakes) == true)
        #expect(onComposite.canPerformHeadlessShortcut(.switchTrayToTakes) == true)
        #expect(onComposite.headlessPaletteUnavailableReason(for: .switchTrayToTakes) == nil)
    }

    // MARK: - UX-289: Settings inspector auto-reveal & explicit hide recovery

    @Test func tabKindClassifiesSettingsAsInspectorOnlyAndAllOtherPagesAsPreview() {
        #expect(WorkspaceSurface.isInspectorOnly(page: "settings"))
        #expect(WorkspaceNavigationReducer.tabKind(for: "settings") == .inspectorOnly)

        for page in WorkspaceSurface.allPages where page != "settings" {
            #expect(!WorkspaceSurface.isInspectorOnly(page: page), "\(page)")
            #expect(WorkspaceNavigationReducer.tabKind(for: page) == .preview, "\(page)")
        }
    }

    @Test func settingsAutoRevealsHiddenInspectorAndRestoresOnReturnToPreviewTab() throws {
        // 1. Hide Inspector on Media, navigate to Settings -> auto-reveals Inspector.
        var state = WorkspaceNavigationState(
            page: "media",
            layout: LayoutPreferences(inspector: false)
        )
        #expect(!state.layout.inspector && !state.inspectorAutoRevealed && !state.showsInspectorOnlyEmptyState)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "settings"))
        #expect(state.page == "settings")
        #expect(state.layout.inspector)
        #expect(state.inspectorAutoRevealed)
        #expect(!state.showsInspectorOnlyEmptyState)

        // Navigating away from Settings to a preview tab restores hidden Inspector.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "looks"))
        #expect(state.page == "looks")
        #expect(!state.layout.inspector)
        #expect(!state.inspectorAutoRevealed)

        // 2. Round-trip via tab shortcuts (Cmd+, -> Settings, Cmd+1 -> Media).
        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.settingsTab))
        #expect(state.page == "settings" && state.layout.inspector && state.inspectorAutoRevealed)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .tabShortcut(.mediaTab))
        #expect(state.page == "media" && !state.layout.inspector && !state.inspectorAutoRevealed)

        // 3. Round-trip via Command Palette jump to Settings.
        let effects = try WorkspaceNavigationReducer.reduce(
            state: &state,
            action: .jumpToPaletteDestination(pageName: "settings")
        )
        #expect(effects == [.paletteJumped(pageName: "settings", exitedFullscreen: false, revealedInspector: true)])
        #expect(state.page == "settings" && state.layout.inspector && state.inspectorAutoRevealed)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "picture"))
        #expect(state.page == "picture" && !state.layout.inspector && !state.inspectorAutoRevealed)

        // 4. Preview tabs preserve hidden Inspector on arrival.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "help"))
        #expect(state.page == "help" && !state.layout.inspector && !state.inspectorAutoRevealed)

        // 5. Already-visible Inspector stays visible when leaving Settings.
        var shownState = WorkspaceNavigationState(page: "media", layout: LayoutPreferences(inspector: true))
        try WorkspaceNavigationReducer.reduce(state: &shownState, action: .navigate(page: "settings"))
        #expect(shownState.layout.inspector && !shownState.inspectorAutoRevealed)
        try WorkspaceNavigationReducer.reduce(state: &shownState, action: .navigate(page: "media"))
        #expect(shownState.layout.inspector && !shownState.inspectorAutoRevealed)
    }

    @Test func explicitHideInspectorOnSettingsStaysHiddenAndClearsTemporaryReveal() throws {
        var state = WorkspaceNavigationState(
            page: "media",
            layout: LayoutPreferences(inspector: false)
        )
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "settings"))
        #expect(state.layout.inspector && state.inspectorAutoRevealed)

        // Explicitly hide Inspector while already on Settings -> stays hidden, renders recovery state.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleInspector)
        #expect(state.page == "settings")
        #expect(!state.layout.inspector)
        #expect(!state.inspectorAutoRevealed)
        #expect(state.showsInspectorOnlyEmptyState)

        // Re-navigating to the already-active Settings tab keeps the explicit hide intact.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "settings"))
        #expect(!state.layout.inspector && state.showsInspectorOnlyEmptyState)

        // Clicking recovery button / toggling Inspector back ON explicitly keeps it shown after leaving Settings.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleInspector)
        #expect(state.layout.inspector && !state.inspectorAutoRevealed && !state.showsInspectorOnlyEmptyState)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "media"))
        #expect(state.page == "media" && state.layout.inspector && !state.inspectorAutoRevealed)

        // Reset UI while on auto-revealed Settings clears temporary reveal so leaving Settings keeps Inspector shown.
        var resetState = WorkspaceNavigationState(page: "media", layout: LayoutPreferences(inspector: false))
        try WorkspaceNavigationReducer.reduce(state: &resetState, action: .navigate(page: "settings"))
        #expect(resetState.layout.inspector && resetState.inspectorAutoRevealed)
        try WorkspaceNavigationReducer.reduce(state: &resetState, action: .resetUI)
        #expect(resetState.layout.inspector && !resetState.inspectorAutoRevealed)
        try WorkspaceNavigationReducer.reduce(state: &resetState, action: .navigate(page: "media"))
        #expect(resetState.layout.inspector && !resetState.inspectorAutoRevealed)

        // Direct pure transition helper matches reducer semantics.
        let arrive = WorkspaceNavigationReducer.inspectorTransition(
            from: "media", to: "settings", inspectorShown: false, inspectorAutoRevealed: false
        )
        #expect(arrive == InspectorRevealTransition(
            inspectorShown: true, inspectorAutoRevealed: true, inspectorChanged: true
        ))
        let depart = WorkspaceNavigationReducer.inspectorTransition(
            from: "settings", to: "media", inspectorShown: true, inspectorAutoRevealed: true
        )
        #expect(depart == InspectorRevealTransition(
            inspectorShown: false, inspectorAutoRevealed: false, inspectorChanged: true
        ))
    }

    @Test func paletteJumpFromAutoRevealedSettingsRevealsInspectorAfterPageSwitch() throws {
        // Hide Inspector on Media, then navigate to Settings (temporarily auto-revealing Inspector).
        var state = WorkspaceNavigationState(
            page: "media",
            layout: LayoutPreferences(inspector: false)
        )
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "settings"))
        #expect(state.page == "settings")
        #expect(state.layout.inspector)
        #expect(state.inspectorAutoRevealed)

        // Pure plan recognizes that leaving auto-revealed Settings would close the Inspector,
        // so it schedules an Inspector reveal for the destination preview tab.
        let plan = WorkspaceNavigationReducer.paletteJumpPlan(
            currentPage: "settings",
            targetPage: "picture",
            isFullscreen: false,
            inspectorShown: true,
            inspectorAutoRevealed: true
        )
        #expect(plan == PaletteJumpPlan(
            targetPageName: "picture",
            shouldSwitchPage: true,
            shouldLeaveFullscreen: false,
            shouldRevealInspector: true
        ))

        // Jumping from auto-revealed Settings to a preview tab's inspector control switches first,
        // then explicitly reveals the Inspector so restoring pre-Settings hidden state never closes it.
        let effects = try WorkspaceNavigationReducer.reduce(
            state: &state,
            action: .jumpToPaletteDestination(pageName: "picture")
        )
        #expect(effects == [.paletteJumped(pageName: "picture", exitedFullscreen: false, revealedInspector: true)])
        #expect(state.page == "picture")
        #expect(state.layout.inspector)
        #expect(!state.inspectorAutoRevealed)

        // Subsequent navigation keeps the explicitly revealed Inspector open.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "looks"))
        #expect(state.page == "looks")
        #expect(state.layout.inspector)
        #expect(!state.inspectorAutoRevealed)
    }

    // MARK: - UX-020: Per-surface lanes toggle in WorkspaceNavigationReducer

    @Test func settingsAndHelpHideLanesWithoutMutatingStoredPreferenceUnlessExplicitlyToggled() throws {
        var state = WorkspaceNavigationState(page: "media", layout: LayoutPreferences(lanes: true))
        #expect(state.layout.lanes && state.effectiveLanes)

        // Switching Media -> Settings hides effective lanes while leaving global layout.lanes untouched.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "settings"))
        #expect(state.layout.lanes)
        #expect(!state.effectiveLanes)
        #expect(state.surfaceLanesOverride == nil)

        // Switching Settings -> Styles restores clip lanes untouched.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "looks"))
        #expect(state.layout.lanes && state.effectiveLanes)

        // Visiting Help hides effective lanes; explicitly toggling Timeline turns them ON for this visit.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "help"))
        #expect(state.layout.lanes && !state.effectiveLanes)

        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleLanes)
        #expect(state.layout.lanes && state.effectiveLanes && state.surfaceLanesOverride == true)

        // Toggling Timeline OFF again on Help updates the global sticky preference to false.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleLanes)
        #expect(!state.layout.lanes && !state.effectiveLanes && state.surfaceLanesOverride == false)

        // Leaving Help clears the per-visit override and honours the explicit global false.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "media"))
        #expect(state.surfaceLanesOverride == nil && !state.layout.lanes && !state.effectiveLanes)

        // Starting with global lanes = false, toggling Timeline ON while on Settings makes lanes sticky ON.
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "settings"))
        #expect(!state.layout.lanes && !state.effectiveLanes)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .toggleLanes)
        #expect(state.layout.lanes && state.effectiveLanes && state.surfaceLanesOverride == true)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "looks"))
        #expect(state.layout.lanes && state.effectiveLanes && state.surfaceLanesOverride == nil)

        // Updates shares reference-tab lanes honesty (`UX-020`): starts hidden without mutating global lanes.
        #expect(WorkspaceSurface.lanesStartHidden(page: "updates"))
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "updates"))
        #expect(state.layout.lanes && !state.effectiveLanes && state.surfaceLanesOverride == nil)
        try WorkspaceNavigationReducer.reduce(state: &state, action: .navigate(page: "media"))
        #expect(state.layout.lanes && state.effectiveLanes)
    }
}
