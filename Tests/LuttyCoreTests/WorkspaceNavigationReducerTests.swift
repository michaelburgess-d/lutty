import Foundation
import Testing
@testable import LuttyCore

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
        #expect(reviewReady.activeScopes() == [.global, .browser, .record, .video])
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
        #expect(stillMediaCtx.headlessPaletteUnavailableReason(for: .toggleTimelineLanes) == "Needs a video clip, Review, or Composite")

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

        // 5. .storyboard transport (Unify)
        let unifyPlan = ShortcutContext(page: "unify", unifyHasPlan: true)
        #expect(unifyPlan.activeTrayTransport == .storyboard)
        #expect(unifyPlan.canPerformAppShortcut(.playPause) == nil)
        #expect(unifyPlan.canPerformHeadlessShortcut(.playPause) == true)
        #expect(unifyPlan.headlessPaletteUnavailableReason(for: .playPause) == nil)
        for nonPlay in ShortcutContext.transportActions where nonPlay != .playPause {
            #expect(unifyPlan.canPerformAppShortcut(nonPlay) == false, "unify app \(nonPlay)")
            #expect(unifyPlan.canPerformHeadlessShortcut(nonPlay) == false, "unify headless \(nonPlay)")
        }

        let unifyEmpty = ShortcutContext(page: "unify", unifyHasPlan: false)
        #expect(unifyEmpty.canPerformAppShortcut(.playPause) == false)
        #expect(unifyEmpty.canPerformHeadlessShortcut(.playPause) == false)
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
        #expect(ShortcutAction.addSelectionToComposite.title == "Add Selected Media to Composite")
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
        #expect(noSelectionMedia.headlessPaletteUnavailableReason(for: .switchTrayToTakes) == "Only on the Record tab")

        let readyEditor = ShortcutContext(page: "looks", hasBatchSelection: true, hasCompositeReturnTarget: true)
        #expect(readyEditor.canPerformAppShortcut(.addSelectionToComposite) == true)
        #expect(readyEditor.canPerformHeadlessShortcut(.addSelectionToComposite) == true)
        #expect(readyEditor.headlessPaletteUnavailableReason(for: .addSelectionToComposite) == nil)
        #expect(readyEditor.canPerformAppShortcut(.returnToComposite) == true)
        #expect(readyEditor.canPerformHeadlessShortcut(.returnToComposite) == true)
        #expect(readyEditor.headlessPaletteUnavailableReason(for: .returnToComposite) == nil)
        #expect(readyEditor.canPerformAppShortcut(.switchTrayToTakes) == false)

        let onRecord = ShortcutContext(page: "record", hasBatchSelection: true, hasCompositeReturnTarget: true)
        #expect(onRecord.canPerformAppShortcut(.returnToComposite) == false)
        #expect(onRecord.canPerformHeadlessShortcut(.returnToComposite) == false)
        #expect(onRecord.headlessPaletteUnavailableReason(for: .returnToComposite) == "Open a Composite source in the editor first")
        #expect(onRecord.canPerformAppShortcut(.switchTrayToTakes) == true)
        #expect(onRecord.canPerformHeadlessShortcut(.switchTrayToTakes) == true)
        #expect(onRecord.headlessPaletteUnavailableReason(for: .switchTrayToTakes) == nil)
    }
}
