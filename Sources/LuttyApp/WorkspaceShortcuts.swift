import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify
import LuttyProject

/// Keyboard shortcuts, media navigation, shuttle, crop nudges and viewer zoom.
@MainActor
extension Workspace {
    func installKeyboardControls() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
        shortcuts.onCancelHeld = { [weak self] in
            self?.endHeldTimelineKeys()
            self?.cull.endCloseLook()
        }
        shortcutFocusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.compareMode = nil
                self.releaseHeldKeys()
                StyleTileHoverController.shared.cancel(in: self)
                TextPresetHoverPreviewHost.shared.cancel()
            }
        }
        // An open menu takes the release of a held key too.
        shortcutMenuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.releaseHeldKeys() }
        }
    }

    /// Ends everything that lasts while a key is held, when its release will never arrive.
    private func releaseHeldKeys() {
        // Compare switched on with its button stays on.
        if shortcuts.isHolding([.compareCreative, .compareNormalized]) { compareMode = nil }
        shortcuts.cancelHeld()
        if retouchSession.optionKeyHeld { retouchSession.optionKeyHeld = false }
        if retouchSession.spacePanHeld { retouchSession.spacePanHeld = false }
        if retouchSession.temporaryCompareActive {
            retouchSession.temporaryCompareActive = false
            requestViewerRedraw()
        }
        if collectionsLoaded {
            collections.commitPendingGesture()
        }
        FinishScreen.loaded?.saveOrder()
        if clipsLoaded {
            clips.commitPendingGesture()
        }
    }

    /// Pure workspace facts used by `ShortcutContext` for scope resolution and shortcut availability.
    var shortcutContext: ShortcutContext {
        let cullOn = cull.isCullMode
        let activeRecordSection: RecordSection? = isCompositeActive ? .composite : (page == .record ? (loadedRecord?.section ?? .capture) : nil)
        let activeRecordPhase: RecordPhaseKind? = page == .record ? (loadedRecord?.phase.kind ?? .idle) : nil
        let step = escapeStep
        guard !showsProjectHub else {
            return ShortcutContext(page: ShortcutContext.hubPage,
                                   fixedPlaces: projectSession.isTransitioning ? [] : [.hub], escapeStep: step)
        }
        return ShortcutContext(
            page: page.automationName,
            hasSelection: clipsActive ? false : selection != nil,
            isVideo: clipsActive ? false : isVideo,
            isStill: clipsActive ? false : (selection.map(GradeEngine.isStill) ?? false),
            isNativeVideo: clipsActive ? false : (selection.map { isVideo && !MediaFormats.isMatroska($0) } ?? false),
            cropEditing: cropEditing,
            retouchEditing: retouchEditing,
            selectedTimelineSegment: clipsActive ? false : selectedTimelineSegment != nil,
            selectedTimelineItem: clipsActive ? false : (selectedTransitionSectionID != nil || selectedVideoFXID != nil
                || selectedTimelineKeyframeID != nil),
            timelineInView: clipsActive ? false : timelineItemsInView,
            selectedTextOverlay: clipsActive ? false : (selectedTextOverlay != nil && (page == .text || timelineItemsInView)),
            hasSelectedMoment: clipsActive ? false : hasSelectedMoment,
            hasSelectedSuggestedMoment: clipsActive ? false : hasSelectedSuggestedMoment,
            hasMoments: clipsActive ? false : hasMomentLane,
            momentsRunning: moments.running,
            canKeepOnlyMoments: clipsActive ? false : canKeepOnlyMoments,
            unifyHasPlan: page == .unify ? (unify.plan != nil) : (unifyLoaded && unify.plan != nil),
            recordCompositeActive: isCompositeActive,
            cullMode: clipsActive ? false : cullOn,
            collectionMode: collectionsActive,
            clipsMode: clipsActive,
            collectionHasSelection: collectionsActive && !collections.isSearchActive && !collections.selectedPlacementIDs.isEmpty,
            collectionCanExport: collectionsActive && collections.canExport,
            cullInGroup: cullOn && selection.flatMap(cull.group(for:)) != nil,
            cullCompareWithBest: cullOn && cull.compareWithBest,
            cullCanCompareWithBest: cullOn && canCompareWithBest,
            multiPreviewActive: multiPreviewEffective,
            markTargetsEmpty: clipsActive ? true : markTargets.isEmpty,
            libraryMarksLoaded: libraryMarksLoaded,
            hasShotMatch: clipsActive ? false : (activeShotMatch?.reference.path?.isEmpty == false),
            isComparingMatchReference: isComparingMatchReference,
            viewerReferenceCompareAllowed: viewerReferenceCompareAllowed,
            shotMatchRunning: shotMatchState.isRunning,
            canEditActiveShotMatch: canEditActiveShotMatch,
            hasCaption: clipsActive ? false : (selection != nil && !currentPostNotes.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
            hasLastShareableExport: !lastShareableExportOutputs.isEmpty,
            recordSection: activeRecordSection,
            recordPhase: activeRecordPhase,
            compositeHasDuration: (loadedRecord?.composite.duration ?? 0) > 0,
            recordReviewHasMedia: loadedRecord?.reviewPlayback.isLoaded ?? false,
            hasBatchSelection: clipsActive ? false : !batchSelection.isEmpty,
            hasCompositeReturnTarget: compositeReturn.isActive || loadedRecord?.composite.activeEditorReturnContext != nil,
            gridShown: columnRegions.showsSelector && columnRegions.selector == .grid,
            brushEditing: brushEditing,
            fixedPlaces: fixedKeyPlaces,
            escapeStep: step
        )
    }

    /// The Hub, which is there until a project opens. Settings, Help and Updates open without one.
    var showsProjectHub: Bool { !hasActiveProject && ![.settings, .help, .updates].contains(page) }

    /// Whether the person can see what is selected on the clip's timeline, so Delete never acts on something hidden.
    private var timelineItemsInView: Bool {
        columnRegions.transport == .clip && (columnRegions.showsLanes || page == .video || page == .videoEffects)
    }

    var shortcutScopes: Set<ShortcutScope> { shortcutContext.activeScopes() }

    private func handleKey(_ event: NSEvent) -> Bool {
        // The saved copy is taking over. Quit, Hide and Minimise still work.
        if projectSession.editingPauseReason != nil, event.type == .keyDown,
           event.window === NSApp.mainWindow, NSApp.modalWindow == nil {
            return !(event.modifierFlags.contains(.command)
                && ["q", "h", "m"].contains(event.charactersIgnoringModifiers?.lowercased()))
        }
        // While the palette is open it owns the keyboard; no shortcut reaches the workspace (CommandPalette.swift).
        if commandPalette.isPresented, event.type == .keyDown { return handlePaletteKey(event) }
        if shortcutGuide.takesEscape(event) { return true }
        // The camera desk covers the window and has its own keys (Camera/CameraDesk.swift).
        if let desk = CameraDesk.loaded, desk.isOpen, event.type == .keyDown, NSApp.modalWindow == nil,
           let window = event.window, window === desk.window, window.attachedSheet == nil { return desk.handle(event) }
        // So does the finishing screen (Finish/FinishScreen.swift).
        if let finish = FinishScreen.loaded, finish.isOpen, event.type == .keyDown, NSApp.modalWindow == nil,
           let window = event.window, window === finish.window, window.attachedSheet == nil { return finish.handle(event) }
        // Letting go of ← or → ends moving files there.
        if event.type == .keyUp, [123, 124].contains(event.keyCode) { FinishScreen.loaded?.saveOrder() }
        // Escape and ⌘Return finish a title being typed on the picture.
        if TextCanvasEditor.ownsKey(event) { return false }
        // Escape during a drag on a timeline, or with the cutting tool out, only puts that back.
        if event.type == .keyDown, event.keyCode == 53, cancelTimelineDrag() { return true }
        // Any other key waits: an edit made now would move the footage under the pointer.
        if event.type == .keyDown, isDraggingOnTimeline { return true }
        // Letting go of Space ends the pan even when the keyboard has moved to a text field.
        if event.type == .keyUp, event.keyCode == 49, retouchSession.spacePanHeld {
            retouchSession.spacePanHeld = false
            retouchSession.revision &+= 1
            return true
        }
        // A focused control has first refusal of its own keys.
        if ShortcutRouter.focusOwns(event) { return false }
        // These two come first, even while someone types.
        if event.type == .keyDown, event.keyCode == 53, !event.isARepeat, NSApp.modalWindow == nil,
           event.window?.isSheet != true, event.window?.attachedSheet == nil,
           let step = escapeStep, [.leaveFullScreen, .leaveTutorial].contains(step) {
            perform(step)
            return true
        }
        if clipsActive, clips.handleKey(event) { return true }
        guard let match = shortcuts.match(event, in: shortcutContext) else { return false }
        switch (match.command, match.phase) {
        // The brush's own canvas pans, and may see the key after this.
        case (.fixed(.brushPan), _): return false
        case (_, .suppressedRepeat): break
        case (.fixed(let key), _):
            shortcutGuide.ran()
            perform(key, chord: match.chord)
        case (.action(.closeLook), .released): cull.endCloseLook()
        case (.action(let action), .released):
            if !releaseTimelineKey(action, at: event.timestamp) { compareMode = nil }
        case (.action(let action), .pressed):
            guard canPerformShortcut(action) else {
                // The key still belongs to this command, so nothing else may run in its place.
                shortcuts.forget(event)
                if !event.isARepeat { reportUnavailable(action) }
                break
            }
            // First, so nothing that opens finds the guide in front of it.
            shortcutGuide.ran(keepsOpen: ShortcutGuideModel.keepsOpen(action.rawValue))
            if action == .closeLook {
                cull.beginCloseLook()
            } else if !(match.isHeld && holdTimelineKey(action, at: event.timestamp)) {
                performShortcut(action)
            }
        }
        return true
    }

    /// Runs a command clicked in the guide, as its key would.
    func performShortcutFromGuide(_ action: ShortcutAction) {
        if canPerformShortcut(action) { performShortcut(action) } else { reportUnavailable(action) }
    }

    /// Settings › Shortcuts.
    func customiseShortcuts() {
        requestedSettingsSection = .shortcuts
        if page != .settings { page = .settings }
        showLayoutRegion(.inspector)
    }

    /// Says why a key did nothing.
    private func reportUnavailable(_ action: ShortcutAction) {
        let reason = keyUnavailableReason(action) ?? "Not available here"
        status = "\(action.title(onPage: page.automationName)) isn’t available. \(reason)" + (reason.hasSuffix(".") ? "" : ".")
    }

    /// Why `action`'s key would do nothing now. Nil: it would run.
    func keyUnavailableReason(_ action: ShortcutAction) -> String? {
        guard !canPerformShortcut(action) else { return nil }
        guard !action.holds else { return selection == nil ? "Select media first" : "Not available here" }
        return paletteUnavailableReason(action) ?? "Not available here"
    }

    func canPerformShortcut(_ action: ShortcutAction) -> Bool {
        if activeCanvasModeLockReason != nil {
            switch action {
            case .enhance, .grabFrame, .copyFrame, .compareCreative, .compareNormalized:
                return false
            default:
                break
            }
        }
        if action == .toggleTimelineLanes {
            return columnRegions.transport.supportsLanes
        }
        if ShortcutContext.timelineViewActions.contains(action) { return timelineViewUnavailableReason(action) == nil }
        if ShortcutAction.projectActions.contains(action) { return projectCommandUnavailableReason(action) == nil }
        if ShortcutContext.transportActions.contains(action) {
            return switch columnRegions.transport {
            case .clip: isVideo
            case .storyboard: action == .playPause ? unify.canTogglePlayback : (unify.plan != nil && !unify.isStale)
            case .composite: loadedRecord?.composite.canTogglePlayback ?? false
            case .recordReview: loadedRecord?.reviewPlayback.isLoaded ?? false
            case .none: false
            }
        }
        if action == .goToStart || action == .goToEnd, columnRegions.transport == .storyboard {
            return unify.plan != nil && !unify.isStale
        }
        if action == .goToStart || action == .goToEnd, columnRegions.transport == .composite {
            return loadedRecord?.composite.canTogglePlayback ?? false
        }
        let context = shortcutContext
        if let allowed = context.canPerformAppShortcut(action) { return allowed }
        if clipsActive {
            if action == .undo { return clipsLoaded && clips.canUndo }
            if action == .redo { return clipsLoaded && clips.canRedo }
            if action == .quickExport { return false }
        }
        return switch action {
        case .playPause: page == .unify ? unify.canTogglePlayback : true
        // Settings focuses its search bar; Styles and Media focus their inspector's search; every other tab with media focuses the media selector's.
        case .focusSearch: (collectionsActive && collections.canSearch) || (!collectionsActive && !clipsActive && (page == .settings || page == .media || page == .looks || showsTraySelector))
        case .deleteSection: timelineDeleteTarget != nil
        case .trimStartToPlayhead, .trimEndToPlayhead: shotToTrimAtPlayhead != nil
        case .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater: shotToTrimByFrame != nil
        case .fullScreenPreview:
            previewFullscreen
                || (!collectionsActive && !clipsActive && selection != nil && WorkspaceSurface.stagePages.contains(page.automationName))
        case .freezeFrame: canInsertFreezeFrame
        case .openSegmentSpeed: speedTarget != nil || selectedFreezeFrame != nil
        case .resetSegmentSpeed: speedTarget != nil
        case .detectShots: canDetectShots
        case .addMoment: canAddMoment
        case .toggleStyle, .moveStyleUp, .moveStyleDown:
            selectedStyleLayer.flatMap(displayedStyleLayer(withID:)) != nil
        case .toggleBrush:
            selectedStyleLayer.flatMap(displayedStyleLayer(withID:)).map { $0.enabled && $0.hasActiveContent } ?? false
        case .undoStroke:
            if let layer = selectedStyleLayer.flatMap(displayedStyleLayer(withID:)) {
                if layer.mask == .smart, layer.smartMask?.kind == .click, !styleBrush.enabled {
                    !(layer.smartMask?.prompts.isEmpty ?? true)
                } else {
                    !layer.strokes.isEmpty
                }
            } else {
                false
            }
        case .toggleMaskOverlay, .invertMask:
            selectedStyleLayer.flatMap(displayedStyleLayer(withID:)).map { $0.mask != .whole } ?? false
        case .findObjects:
            selection != nil && selectedStyleLayerDecision != nil
        case .toggleStickyBrush:
            canToggleStickyBrush
        case .correctObjectTrack:
            canCorrectSelectedObjectTrack
        // On Unify, Undo and Redo apply to the reel; in Record › Composite they apply to the Composite project;
        // in Record › Capture (while idle) they apply to the Capture Layout Studio.
        case .undo:
            switch historyDocument {
            case .reel: unify.canUndo
            case .composite: record.composite.canUndo
            case .recordCapture: record.canUndoLayout
            case .workflowGraph: automation.canUndoGraph
            case .collections: collectionsLoaded && collections.canUndo
            case .edits: editHistory.availability(.undo).canApply || cropDraftChanged || (cropEditing && autoFrameUndo != nil)
            }
        case .redo:
            switch historyDocument {
            case .reel: unify.canRedo
            case .composite: record.composite.canRedo
            case .recordCapture: record.canRedoLayout
            case .workflowGraph: automation.canRedoGraph
            case .collections: collectionsLoaded && collections.canRedo
            case .edits: editHistory.availability(.redo).canApply
            }
        case .exportCollection: collectionsActive && collections.canExport
        case .copyForWhatsApp: copyForWhatsAppUnavailableReason == nil
        case .firstPage, .secondPage, .thirdPage: tabPageUnavailableReason(action) == nil
        case .applyBatch: batchApplyUnavailableReason == nil
        case .revealOutput: exportJobs.contains { $0.status == .done }
        case .reviewGeneration: generation.canReview
        case .copyEdits: !collectionsActive && !clipsActive && page.hasEditTargets && selection != nil
        case .pasteEdits, .pasteEditsSpecial, .sameAsPrevious:
            !collectionsActive && !clipsActive && page.hasEditTargets && !editPasteTargets.isEmpty && !EditClipboard.shared.applying
        case .enhance: enhanceUnavailableReason == nil
        case .retouch: retouchEditing || ((page == .touchUp || page == .picture) && retouchUnavailableReason == nil)
        case .nextRetouchSource:
            selectedRetouchSpotValue != nil || selectedRetouchOperation != nil || retouchSession.activeDonorSource != nil
        case .smallerRetouchBrush, .largerRetouchBrush, .retouchSofterBrush, .retouchHarderBrush:
            brushEditing || canRetouch
        case .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool: canRetouch
        case .startRecording: record.canToggleRecording
        case .quickCaptureLast:
            if let loaded = loadedRecord {
                loaded.phase == .idle || loaded.phase == .review || loaded.isRecording || loaded.phase.kind == .countdown
            } else {
                true
            }
        case .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow:
            loadedRecord.map { $0.phase == .idle || $0.phase == .review } ?? true
        case .toggleRecordMicrophoneMute:
            loadedRecord?.liveState.recordingMicrophone.isEnabled ?? false
        case .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9:
            isCompositeActive
        case .compositeNextFocus: isCompositeActive && !record.composite.project.sources.isEmpty
        case .compositeCutScene: isCompositeActive && record.composite.duration > 0
        // Cull mode's single keys and ⌥ chords act only in Cull mode on Media (WorkspaceCull.swift);
        // G also toggles clip-version stacks on Media, Batch, or when the Grid selector is open.
        case .toggleGroupStacks:
            !clipsActive && (context.canPerformCullShortcut(.toggleGroupStacks) || (!context.cullActive && !versions.stacks.isEmpty))
        default: true
        }
    }

    /// Runs a shortcut action through the workspace's unified shortcut handler (`UX-284`).
    func perform(_ action: ShortcutAction) {
        performShortcut(action)
    }

    /// Returns a calm status explanation when a tab or subtab shortcut cannot switch in the current project
    /// state (Project Hub with no open project, or hidden by the active project's `ProjectTabPolicy`).
    func tabShortcutBlockedReason(for action: ShortcutAction) -> String? {
        switch action {
        case .settingsTab, .helpTab, .updatesTab:
            return nil
        case .mediaTab, .stylesTab, .pictureTab, .videoTab, .audioTab, .textTab, .exportTab,
             .unifyTab, .batchTab, .generationTab, .automationTab,
             .recordTab, .recordCaptureTab, .recordCompositeTab, .recordStreamTab, .openInPicture:
            break
        default:
            return nil
        }
        guard let project = activeProject else {
            return "Open or start a project first."
        }
        let policy = project.tabPolicy
        let kind = project.kind
        func blockedMessage(_ targetLabel: String) -> String {
            "\(targetLabel) is not part of a \(kind.displayName) project — customise tabs in Project Settings or start another project."
        }
        switch action {
        case .recordCaptureTab:
            return policy.isVisible(.recordCapture) ? nil : blockedMessage("Capture")
        case .recordStreamTab:
            return policy.isVisible(.recordStream) ? nil : blockedMessage("Stream")
        case .recordCompositeTab:
            return policy.isVisible(.composite) ? nil : blockedMessage("Composite")
        case .openInPicture:
            return policy.isVisible(.picture) ? nil : blockedMessage("Frame")
        default:
            guard let targetPage = ShortcutContext.shortcutPages[action],
                  let destination = Page.allCases.first(where: { $0.automationName == targetPage }) else {
                return nil
            }
            if policy.isPageAllowed(destination.automationName) {
                return nil
            }
            let targetLabel = destination == .unify ? "Compose" : (destination == .picture ? "Frame" : destination.rawValue)
            return blockedMessage(targetLabel)
        }
    }

    /// The search field Find goes to.
    var searchTarget: SearchFocusRequest.Target {
        switch page {
        case .media:
            // Cull's inspector has no search of its own.
            cullActive || (columnRegions.showsSelector && columnRegions.selector == .grid) ? .selector : .mediaInspector
        case .looks: .stylesInspector
        default: .selector
        }
    }

    private func performShortcut(_ action: ShortcutAction) {
        switch action {
        case .mediaTab, .stylesTab, .pictureTab, .videoTab, .audioTab, .textTab, .exportTab,
             .unifyTab, .batchTab, .generationTab, .automationTab,
             .settingsTab, .helpTab, .updatesTab, .recordTab:
            if let blocked = tabShortcutBlockedReason(for: action) {
                status = blocked
                return
            }
            if let targetPage = ShortcutContext.shortcutPages[action],
               let destination = Page.allCases.first(where: { $0.automationName == targetPage }) {
                if !hasActiveProject, [.settings, .help, .updates].contains(destination) {
                    page = destination
                    showLayoutRegion(.inspector)
                    return
                }
                let policy = activeTabPolicy
                switch destination {
                case .looks:
                    page = (!policy.isVisible(.styles) && policy.isVisible(.picture)) ? .picture : .looks
                case .video:
                    if policy.isVisible(.video) {
                        page = .video
                    } else if policy.isVisible(.videoEffects) {
                        page = .videoEffects
                    } else if policy.isVisible(.audio) {
                        page = .audio
                    } else {
                        page = .video
                    }
                case .unify:
                    if policy.isVisible(.composite) && !policy.isVisible(.unify) {
                        openCompositeTab()
                    } else if policy.isVisible(.unify) && !policy.isVisible(.composite) {
                        openUnifyTab()
                    } else {
                        page = .unify
                    }
                case .record:
                    if policy.isVisible(.recordStream) && !policy.isVisible(.recordCapture) {
                        record.section = .stream
                    } else if policy.isVisible(.recordCapture) && !policy.isVisible(.recordStream) {
                        record.section = .capture
                    }
                    page = .record
                case .batch:
                    page = (!policy.isVisible(.batch) && policy.isVisible(.workflows)) ? .automation : .batch
                default:
                    page = destination
                }
                tutorials.perform(.tab(page))
            }
        case .openFolder: openFolder()
        case .newProject: presentNewProjectHub()
        case .openProject: openProjectPanel()
        case .saveProject: Task { @MainActor [weak self] in await self?.saveProject() }
        case .saveProjectAs: saveProjectAsPanel()
        case .projectSettings: presentProjectSettings()
        case .closeProject: Task { @MainActor [weak self] in _ = await self?.closeCurrentProject(confirmUnsaved: true) }
        case .importMedia: importMedia()
        case .importStyles: importLooks()
        case .openInPicture:
            if let blocked = tabShortcutBlockedReason(for: .openInPicture) {
                status = blocked
                return
            }
            page = .picture
        case .startRecording: record.toggleRecording()
        case .quickCaptureLast:
            if let loaded = loadedRecord, loaded.isRecording {
                Task { @MainActor in await loaded.stopRecording() }
            } else if let loaded = loadedRecord, loaded.phase.kind == .countdown {
                loaded.cancelCountdown()
            } else {
                let target = record
                Task { @MainActor in await target.startQuickCapture(mode: .last) }
            }
        case .quickCaptureDesktop:
            let target = record
            Task { @MainActor in await target.startQuickCapture(mode: .desktop) }
        case .quickCaptureAllSources:
            let target = record
            Task { @MainActor in await target.startQuickCapture(mode: .all) }
        case .quickCaptureWindow:
            let windowID = MenuBarCompanion.frontmostExternalWindowID()
            let target = record
            Task { @MainActor in
                await target.startQuickCapture(mode: .frontmostWindow, frontmostWindowID: windowID)
            }
        case .toggleRecordMicrophoneMute:
            record.toggleMicrophoneMute()
        case .recordCaptureTab:
            if let blocked = tabShortcutBlockedReason(for: .recordCaptureTab) {
                status = blocked
                return
            }
            record.section = .capture
            if page != .record { page = .record }
        case .recordCompositeTab:
            if let blocked = tabShortcutBlockedReason(for: .recordCompositeTab) {
                status = blocked
                return
            }
            openCompositeTab()
        case .recordStreamTab:
            if let blocked = tabShortcutBlockedReason(for: .recordStreamTab) {
                status = blocked
                return
            }
            record.section = .stream
            if page != .record { page = .record }
        case .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
             .compositeNextFocus, .compositeCutScene:
            performCompositeShortcut(action)
        case .focusGenerationPrompt: generation.focusPrompt()
        case .addGenerationReference:
            if let selection { generation.addReferences([selection]) }
        case .reviewGeneration:
            generation.review(folder: currentFolder)
        case .previousMedia: navigateMedia(by: -1, extending: false)
        case .nextMedia: navigateMedia(by: 1, extending: false)
        case .extendPreviousMedia: navigateMedia(by: -1, extending: true)
        case .extendNextMedia: navigateMedia(by: 1, extending: true)
        case .focusSearch:
            if collectionsActive {
                collections.focusSearchField()
                return
            }
            if page == .settings {
                showLayoutRegion(.inspector)
                LuttySettingsFocusBus.shared.focusSearch()
                return
            }
            let target = searchTarget
            if target == .selector {
                // The selector's search is in its grid header or its filter popover, so a hidden selector shows first.
                showLayoutRegion(.selector)
            } else {
                // Media (outside Grid) and Styles search in their inspector, so a hidden inspector shows first.
                showLayoutRegion(.inspector)
            }
            searchFocusRequest = SearchFocusRequest(target: target, serial: (searchFocusRequest?.serial ?? 0) + 1)
        case .findSimilar:
            if let selection {
                semantic.findSimilar(to: selection)
            }
        case .selectVisible:
            if clipsActive { return }
            if collectionsActive { collections.selectAll() }
            else if page == .unify { unify.add(unifyVisibleMedia) }
            else { selectShown() }
        case .clearSelection:
            if clipsActive { return }
            if collectionsActive { collections.clearSelection() }
            else if page == .unify { unify.clear() }
            else { clearSelection() }
        case .markPick: markCurrent(.pick)
        case .markReject: markCurrent(.reject)
        case .clearMark: markCurrent(.unmarked)
        case .playPause, .stop, .previousFrame, .nextFrame, .slower, .faster,
             .shuttleReverse, .shuttleForward, .fastReverse, .fastForward:
            performTransportShortcut(action)
        case .goToStart where columnRegions.transport == .storyboard, .goToEnd where columnRegions.transport == .storyboard:
            unify.pausePlayback()
            unify.scrub(to: action == .goToStart ? 0 : unify.plan?.duration ?? 0)
        case .goToStart where columnRegions.transport == .composite, .goToEnd where columnRegions.transport == .composite:
            if let composite = loadedRecord?.composite {
                composite.pause()
                composite.seek(to: action == .goToStart ? 0 : composite.duration)
            }
        case .goToStart, .goToEnd:
            stopTransport()
            scrub(to: action == .goToStart ? 0 : duration, precise: true)
        case .previousEdit: goToTimelineEdit(forward: false)
        case .nextEdit: goToTimelineEdit(forward: true)
        case .backTenFrames: step(-10)
        case .forwardTenFrames: step(10)
        case .trimStartToPlayhead: trimShotToPlayhead(.start)
        case .trimEndToPlayhead: trimShotToPlayhead(.end)
        case .trimStartEarlier: trimShotEdge(.leading, frames: -1)
        case .trimStartLater: trimShotEdge(.leading, frames: 1)
        case .trimEndEarlier: trimShotEdge(.trailing, frames: -1)
        case .trimEndLater: trimShotEdge(.trailing, frames: 1)
        case .toggleSnapping: toggleTimelineSnapping()
        case .timelineZoomIn: zoomInTimeline()
        case .timelineZoomOut: zoomOutTimeline()
        case .timelineFit: fitTimeline()
        case .expandPreview: toggleExpandedPreview()
        case .fullScreenPreview: togglePreviewFullscreen()
        case .addSelectionToComposite:
            composeSelectedInComposite()
        case .returnToComposite:
            completeReturnToCompositeFromEditor()
        case .switchTrayToTakes:
            toggleTrayTakesScope()
        case .zoomFit: fit()
        case .zoomActual: setViewerZoom(percent: 100)
        case .toggleZoom:
            toggleViewerZoom()
        case .compareCreative: compareMode = "creative"
        case .compareNormalized: compareMode = "normalized"
        case .split:
            splitShot(at: playhead)
        case .freezeFrame: insertFreezeFrame()
        case .openSegmentSpeed:
            if speedTarget != nil || selectedFreezeFrame != nil {
                // The speed controls open from the timeline, so it has to be showing.
                if !columnRegions.showsLanes { showLayoutRegion(.lanes) }
                showingSegmentSpeedPopover = true
            } else {
                status = "Shot Speed didn’t open. " + (speedUnavailableReason ?? "Select a shot first.")
            }
        case .resetSegmentSpeed: resetSelectedSegmentSpeed()
        case .detectShots: detectShots()
        case .addMoment:
            if canAddMoment {
                addMoment(at: playhead)
            } else {
                status = "No moment added. Move the playhead over footage first."
            }
        case .findMoments: findMomentsForCurrent()
        case .previousMoment: navigateMoment(forward: false)
        case .nextMoment: navigateMoment(forward: true)
        case .keepMoment: if let id = selectedMomentID { keepMoment(id) }
        case .dismissMoment: if let id = selectedMomentID { dismissMoment(id) }
        case .keepOnlyMoments: keepOnlyMoments()
        case .deleteSection: deleteSelectedTimelineItem()
        case .rippleDelete: rippleDelete.toggle()
        case .resetCuts: resetTimeline()
        case .crop:
            if cropEditing {
                finishCrop()
            } else {
                if page != .picture { page = .picture }
                beginCrop()
            }
        case .retouch: if retouchEditing { endRetouch(resumeCrop: false) } else { beginRetouch() }
        case .nextRetouchSource: cycleOrResetRetouchSource()
        case .smallerRetouchBrush:
            if brushEditing { stepStyleBrushSize(by: -1) } else { stepRetouchSize(by: -1) }
        case .largerRetouchBrush:
            if brushEditing { stepStyleBrushSize(by: 1) } else { stepRetouchSize(by: 1) }
        case .retouchSofterBrush:
            if brushEditing { stepStyleBrushHardness(by: -1) } else { stepRetouchHardness(by: -1) }
        case .retouchHarderBrush:
            if brushEditing { stepStyleBrushHardness(by: 1) } else { stepRetouchHardness(by: 1) }
        case .toggleRetouchAligned: toggleRetouchAligned()
        case .retouchFindDust: runFindDust()
        case .nextRetouchTool: selectNextRetouchTool()
        case .commitCrop: finishCrop()
        case .cancelCrop: cancelCrop()
        case .cropLeft: nudgeCrop(x: -1, y: 0)
        case .cropRight: nudgeCrop(x: 1, y: 0)
        case .cropUp: nudgeCrop(x: 0, y: 1)
        case .cropDown: nudgeCrop(x: 0, y: -1)
        case .nudgeLeft: nudgeCrop(x: -10, y: 0)
        case .nudgeRight: nudgeCrop(x: 10, y: 0)
        case .nudgeUp: nudgeCrop(x: 0, y: 10)
        case .nudgeDown: nudgeCrop(x: 0, y: -10)
        case .rotateLeft: turnPicture(clockwise: false)
        case .rotateRight: turnPicture(clockwise: true)
        case .flipHorizontal: flipPicture(horizontal: true)
        case .flipVertical: flipPicture(horizontal: false)
        case .resetGeometry: resetGeometry()
        case .autoFrame: runAutoFrame()
        case .resetPicture:
            if let layer = selectedAdjustmentLayer {
                resetAdjustmentLayer(layer.id)
            } else if isEditingShotPicture {
                resetActiveShotPicture()
            } else {
                resetWholeImageAdjustments()
            }
        case .toggleStyle:
            if let id = selectedStyleLayer, let layer = displayedStyleLayer(withID: id) {
                let isOn = !layer.enabled
                _ = updateStyleLayer(id, isOn ? "Turn On \(layer.name)" : "Turn Off \(layer.name)") { $0.enabled = isOn }
                if !isOn {
                    endBrushing()
                    setClickMaskEditing(false)
                }
            }
        case .toggleBrush:
            if let id = selectedStyleLayer,
               let layer = displayedStyleLayer(withID: id),
               layer.enabled && layer.hasActiveContent {
                if styleBrush.enabled {
                    endBrushing()
                } else {
                    let targetID: UUID
                    if !layer.mask.usesBrush && layer.mask != .smart {
                        guard let updated = updateStyleLayer(id, "Set Mask to Brush", { $0.mask = .brush }) else { return }
                        targetID = updated
                        selectedStyleLayer = targetID
                    } else if id == originalStyleID,
                              let promoted = updateStyleLayer(id, "Brush on \(layer.name)", { _ in }) {
                        targetID = promoted
                        selectedStyleLayer = targetID
                    } else {
                        targetID = id
                    }
                    if layer.mask == .smart {
                        setClickMaskEditing(false)
                        clearClickHoverPreview()
                        if depthSession.depthMaskPickLayerID != nil {
                            endPickingDepthMask()
                        }
                        if smartMaskSession.objectPickLayerID != nil {
                            smartMaskSession.objectPickLayerID = nil
                            smartMaskSession.hoveredObjectIndex = nil
                        }
                        if smartMaskSession.objectCorrectionLayerID != nil {
                            smartMaskSession.objectCorrectionLayerID = nil
                        }
                    }
                    selectedStyleLayer = targetID
                    beginBrushing(fresh: false)
                }
            }
        case .undoStroke:
            if let id = selectedStyleLayer,
               let layer = displayedStyleLayer(withID: id) {
                if layer.mask == .smart,
                   layer.smartMask?.kind == .click,
                   !styleBrush.enabled {
                    undoLastSmartMaskPrompt(on: id)
                } else {
                    undoLastBrushStroke(for: id)
                }
            }
        case .moveStyleUp:
            if let id = selectedStyleLayer { moveStyleLayer(id, by: 1) }
        case .moveStyleDown:
            if let id = selectedStyleLayer { moveStyleLayer(id, by: -1) }
        case .addTitle: addTitle()
        case .addText: addTextOverlay(.centeredCaption)
        case .addWatermark: addTextOverlay(.signature)
        case .deleteOverlay: if let selectedTextOverlay { deleteTextOverlay(selectedTextOverlay) }
        case .quickExport: quickExport()
        case .copyForWhatsApp: copyForWhatsApp()
        case .exportCollection: collections.startExport()
        case .exportBatch: exportBatch()
        case .applyBatch: applyToBatchTargets()
        case .showShortcuts: toggleShortcutGuide()
        case .firstPage, .secondPage, .thirdPage:
            if let tabPage = TabPage.opened(by: action, from: page.automationName) { open(tabPage) }
        case .grabFrame: saveCurrentFrameToExports()
        case .copyFrame: copyCurrentFrame()
        case .revealOutput:
            if let url = exportJobs.last(where: { $0.status == .done })?.destination {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                tutorials.perform(.revealExport)
            }
        case .undo: performHistory(.undo)
        case .redo: performHistory(.redo)
        case .showHistory: openHistory()
        case .resetEdits: resetCurrentEdits()
        case .copyEdits: copyEdits()
        case .pasteEdits: pasteEdits()
        case .pasteEditsSpecial: pasteEditsSpecial()
        case .sameAsPrevious: applyPreviousEdits()
        case .commandPalette: openCommandPalette()
        case .enhance: triggerEnhanceShortcut()
        case .cycleMediaSelector: cycleSelectorSize()
        case .toggleMediaSelector: toggleLayoutRegion(.selector)
        case .toggleInspector: toggleLayoutRegion(.inspector)
        case .toggleTimelineLanes: toggleLayoutRegion(.lanes)
        case .resetUI: resetUI()
        case .toggleGroupStacks:
            if cullActive { performCullShortcut(.toggleGroupStacks) } else { versions.stacksEnabled.toggle() }
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup, .cullPicks, .cullReview, .cullAll, .toggleFiveStars, .closeLook:
            performCullShortcut(action)
        case .quickLookOriginal:
            toggleQuickLookOriginal()
        case .matchToReference: openMatchPicker()
        case .toggleMatchReference: toggleMatchReferenceComparison()
        case .toggleSafeZoneGuide: toggleSafeZoneGuide()
        case .toggleMaskOverlay:
            toggleSmartMaskOverlay()
        case .invertMask:
            toggleSmartMaskInvert()
        case .findObjects:
            if let id = selectedStyleLayer, displayedStyleLayer(withID: id) != nil {
                setStyleLayerMaskChoice(id, to: .object)
            }
        case .toggleStickyBrush:
            toggleStickyObjectBrush()
        case .correctObjectTrack:
            if let id = selectedStyleLayer {
                correctObjectTrackHere(id)
            }
        case .toggleStabilisation:
            toggleStabilisation()
        case .setReelCover: setReelCoverToPlayhead()
        case .toggleProfileGrid: toggleProfileGrid()
        case .copyCaption: _ = copyCaptionToPasteboard()
        case .shareLastExport: shareLastExportOutputs()
        case .pickFocusPoint:
            togglePickingDepthFocus()
        case .toggleDepthOverlay:
            toggleDepthOverlay()
        case .openModels:
            requestedSettingsSection = .models
            if page != .settings { page = .settings }
            showLayoutRegion(.inspector)
        case .openCamera: cameraDesk.open()
        case .styleAndSend: openFinish()
        case .previewFrameEffects:
            toggleFrameFXPreviewLoop()
        case .toggleFrameEffectsPreview:
            cycleFrameFXPreviewMode()
        }
    }

    /// Why the palette cannot run an action now, using the same scopes and checks as its shortcut. Nil means it can.
    func paletteUnavailableReason(_ action: ShortcutAction) -> String? {
        // Compare shows the other version only while a key is held; a palette row has no release to end it.
        if action.holds {
            let keys = LuttySettings.shared.shortcuts.bindings(for: action).map(\.display)
            return keys.isEmpty ? "Works only while a key is held. Assign one in Settings ▸ Shortcuts."
                : "Hold \(keys.joined(separator: " or ")) to \(action == .closeLook ? "look closely" : "compare"); it ends when you let go."
        }
        if action == .commandPalette { return "Open now" }
        if let projectReason = projectShortcutPaletteUnavailableReason(for: action) {
            return projectReason
        }
        if ShortcutContext.timelineViewActions.contains(action) { return timelineViewUnavailableReason(action) }
        if ShortcutAction.projectActions.contains(action) { return projectCommandUnavailableReason(action) }
        if action == .goToStart || action == .goToEnd, columnRegions.transport == .storyboard {
            return unify.plan != nil && !unify.isStale ? nil : "Add media to the reel first"
        }
        if action == .goToStart || action == .goToEnd, columnRegions.transport == .composite {
            return loadedRecord?.composite.canTogglePlayback == true ? nil : "Add a source first"
        }
        // A row or menu item runs the command itself, so the pages that keep the arrow keys don't matter here.
        if ShortcutAction.clipTimelineActions.contains(action) {
            guard selection != nil, isVideo, duration > 0 else { return "Needs a video" }
            guard columnRegions.transport == .clip else { return "Open the video on an editing tab first" }
        }
        if ShortcutContext.transportActions.contains(action) {
            return switch columnRegions.transport {
            case .none:
                "Only available while previewing media, Review, or Composite"
            case .storyboard:
                (action == .playPause ? unify.canTogglePlayback : (unify.plan != nil && !unify.isStale))
                    ? nil
                    : "Add media to the reel first"
            case .composite:
                (loadedRecord?.composite.canTogglePlayback ?? false) ? nil : "Add a source in Composite first"
            case .recordReview:
                (loadedRecord?.reviewPlayback.isLoaded ?? false) ? nil : "No playable take loaded"
            case .clip:
                isVideo ? nil : "Needs a video"
            }
        }
        if action == .toggleTimelineLanes {
            guard !columnRegions.transport.supportsLanes else { return nil }
            if page == .record {
                return loadedRecord?.section == .stream
                    ? "Not used while streaming."
                    : "Not used while setting up Capture."
            }
            return "Needs a video clip, Reel, Review, or Composite"
        }
        let scopes = shortcutScopes
        guard action.scope == .global || scopes.contains(action.scope) else {
            if page == .unify, !isCompositeActive, action.scope == .video { return "Not used in a Reel" }
            return switch action.scope {
            case .video, .playback, .timeline:
                cropEditing || retouchEditing ? "Finish editing the picture first" : "Needs a video"
            case .marks: "Only on the Media or Batch tab"
            case .brush: "Open Styles › TouchUp › Retouch or paint with a style brush"
            case .asset: "Needs selected media on an editing tab"
            case .media: "Only on the Media tab"
            case .cull: "Only in Cull mode"
            case .collection: "Only in Collections"
            case .browser: "Needs the library tray"
            case .grid: "Open Media, Batch, or the Grid selector to toggle version stacks"
            case .picture: "Only on Styles › TouchUp or Frame"
            case .audio: "Only on the Audio tab"
            case .crop: "Only while editing a crop"
            case .retouch: "Open Styles › TouchUp › Retouch"
            case .styles: "Only on the Styles tab"
            case .text: "Only on the Text tab"
            case .batch: "Only on the Batch tab"
            case .export: "Only on the Export tab"
            case .timelineSelection: isVideo ? timelineDeleteUnavailableReason ?? "Select something on the timeline first." : "Needs a video"
            case .overlaySelection: "Needs a selected text overlay on the Text tab"
            case .momentSelection: "Needs a selected moment"
            case .generation: "Only on Cloud AI"
            case .record: "Only on the Record tab"
            case .composite: "Only in Composite"
            case .global: nil
            }
        }
        guard !canPerformShortcut(action) else { return nil }
        if let lockReason = activeCanvasModeLockReason,
           [.enhance, .grabFrame, .copyFrame, .compareCreative, .compareNormalized].contains(action) {
            return lockReason
        }
        if page == .unify, !isCompositeActive, action.scope == .video { return "Only playback controls work on Reel" }
        return switch action {
        case .focusSearch: collectionsActive ? "Add pictures to this collection first" : "Needs media in the library"
        case .findSimilar: clipsActive ? "Not available in Clip Sequence" : (selection == nil ? "Needs selected media" : nil)
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture:
            "Needs selected media on the Media tab"
        case .markPick, .markReject, .clearMark:
            if collectionsActive {
                action == .markReject ? "Reject isn’t used in Collections" : "Select a picture first"
            } else {
                !libraryMarksLoaded ? "Loading library…"
                    : (page == .media || page == .batch ? "Needs selected media" : "Only on the Media or Batch tab")
            }
        case .deleteSection:
            timelineDeleteUnavailableReason
                ?? (timelineItemsInView ? "Select something on the timeline first." : "Show the timeline first, so you can see what goes.")
        case .trimStartToPlayhead, .trimEndToPlayhead: "Move the playhead inside a shot first."
        case .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater: "Select a shot first."
        case .fullScreenPreview:
            selection == nil ? "Select media first" : "Open the file on an editing tab first"
        case .freezeFrame: freezeUnavailableReason
        case .openSegmentSpeed: speedUnavailableReason ?? "Select a shot first."
        case .resetSegmentSpeed: speedUnavailableReason ?? "Select a shot first."
        case .detectShots: shotDetectionUnavailableReason
        case .addMoment: "Needs the playhead over visible clip footage"
        case .findMoments: moments.running ? "Wait for the current analysis to finish" : "Needs a video"
        case .previousMoment, .nextMoment: "Needs a clip with moments"
        case .keepMoment: "Needs a selected suggested moment"
        case .keepOnlyMoments: "Needs a video with moments to keep"
        case .toggleStyle, .moveStyleUp, .moveStyleDown:
            "Needs a selected style layer"
        case .toggleBrush:
            selectedStyleLayer.flatMap(displayedStyleLayer(withID:)) == nil
                ? "Needs a selected style layer"
                : "Needs an active style or adjustment layer"
        case .undoStroke:
            selectedStyleLayer.flatMap(displayedStyleLayer(withID:)) == nil
                ? "Needs a selected style layer"
                : "No strokes or points to undo"
        case .toggleMaskOverlay, .invertMask:
            selectedStyleLayer.flatMap(displayedStyleLayer(withID:)) == nil
                ? "Needs a selected style layer"
                : "Needs a masked style layer"
        case .findObjects:
            selection == nil ? "Needs selected media" : "Needs a selected style layer"
        case .toggleStickyBrush:
            "Needs a brushable style layer"
        case .correctObjectTrack:
            !isVideo ? "Needs a video" : "Needs a selected layer bound to an object"
        case .undo: "Nothing to undo"
        case .redo: "Nothing to redo"
        case .revealOutput: "No finished export yet"
        case .firstPage, .secondPage, .thirdPage: tabPageUnavailableReason(action)
        case .applyBatch: batchApplyUnavailableReason
        case .addGenerationReference: "Needs a selected photo"
        case .reviewGeneration: "Nothing to review yet"
        case .copyEdits: "Needs selected media on an editing tab"
        case .pasteEdits, .pasteEditsSpecial, .sameAsPrevious: "Needs copied edits and media to paste onto"
        case .enhance: enhanceUnavailableReason ?? "Not available here"
        case .retouch: retouchUnavailableReason ?? "Open Styles › TouchUp"
        case .nextRetouchSource: "Select a retouch edit or pick a donor source"
        case .smallerRetouchBrush, .largerRetouchBrush, .retouchSofterBrush, .retouchHarderBrush:
            brushEditing ? nil : (retouchUnavailableReason ?? "Open Styles › TouchUp › Retouch or paint with a style brush")
        case .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool:
            retouchUnavailableReason ?? "Open Styles › TouchUp › Retouch"
        case .startRecording: record.recordUnavailableReason ?? "Not available now"
        case .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow:
            "A recording is already in progress"
        case .toggleRecordMicrophoneMute:
            loadedRecord?.liveState.recordingMicrophone.disabledReason ?? "Start a recording with a microphone first"
        case .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9:
            "Only in Composite"
        case .compositeNextFocus: isCompositeActive ? "Add a source in Composite first" : "Only in Composite"
        case .compositeCutScene: isCompositeActive ? "Needs a Composite timeline with duration" : "Only in Composite"
        case .addSelectionToComposite: "Select media first"
        case .returnToComposite: "Open a Composite source in the editor first"
        case .switchTrayToTakes: "Only in Composite"
        case .toggleGroupStacks: "Only in Cull mode or when clip version stacks exist"
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup:
            shortcutContext.cullShortcutUnavailableReason(action)
        case .quickLookOriginal:
            clipsActive ? "Not available in Clip Sequence" : (selection == nil ? "Needs selected media" : nil)
        case .matchToReference: shotMatchState.isRunning ? "Wait for the current match to finish"
            : selection == nil ? "Needs selected media" : "Move the playhead onto a shot"
        case .toggleMatchReference:
            shotMatchState.isRunning ? "Wait for the current match to finish"
                : (activeShotMatch?.reference.path?.isEmpty != false ? "Apply a Shot Match first"
                    : "Not available in this view")
        case .setReelCover: "Needs a selected video"
        case .copyCaption: selection == nil ? "Needs selected media" : "No caption drafted for this item"
        case .shareLastExport: "No finished export yet"
        case .copyForWhatsApp: copyForWhatsAppUnavailableReason ?? "Select a photo or video first"
        case .exportCollection:
            if !collectionsActive { "Only in Collections" }
            else if collections.activeCollection == nil { "Create a collection first" }
            else if collections.activePlacements.isEmpty { "Add pictures to export" }
            else if collections.exporting { "Wait for the export to finish" }
            else { "Fix the blocked pictures to export" }
        default: selection == nil ? "Needs selected media" : "Not available here"
        }
    }

    /// Why a project command can't run now, for its key, menu item and palette row.
    func projectCommandUnavailableReason(_ action: ShortcutAction) -> String? {
        if !loadedExamples { return "Library is still loading." }
        if projectSession.isTransitioning { return "Wait for the current project to finish opening or closing." }
        if action == .newProject || action == .openProject { return nil }
        return hasActiveProject ? nil : "Open or create a project first."
    }

    /// Runs an action from the palette through its shortcut's handler, checking availability again first.
    @discardableResult
    func performPaletteAction(_ action: ShortcutAction) -> String? {
        if let reason = paletteUnavailableReason(action) { return reason }
        performShortcut(action)
        return nil
    }

    func navigateMedia(by direction: Int, extending: Bool) {
        if cropDraftNeedsConfirmation {
            leaveCropOrConfirm { [weak self] in
                self?.navigateMedia(by: direction, extending: extending)
            }
            return
        }
        // Cull mode moves through what its grid shows: the filter's files, one tile per collapsed stack.
        if navigateCull(by: direction, extending: extending) { return }
        if versionStacksActive, let current = selection {
            let tiles = versionStackedTiles(for: visibleMedia)
            if let next = MediaVersions.advanceTarget(from: current, tiles: tiles, stacks: versions.stacks, step: direction) {
                chooseMedia(next, modifiers: extending ? .shift : [])
            }
            return
        }
        let items = visibleMedia
        guard let selection, let index = items.firstIndex(of: selection) else { return }
        let next = items[min(items.count - 1, max(0, index + direction))]
        chooseMedia(next, modifiers: extending ? .shift : [])
    }

    func shuttle(direction: Double, fast: Bool) {
        let rates = fast ? [4.0, 8] : [1.0, 1.5, 2, 3]
        let current = speed * direction
        speed = direction * (rates.first { $0 > current } ?? rates[0])
        if !playing { togglePlayback() }
    }

    private func nudgeCrop(x: Double, y: Double) {
        // A held drag or pinch keeps its own starting rectangle and would snap a nudge straight back.
        guard cropEditing, cropDragStart == nil, cropRegion.pinchStart == nil else { return }
        let framing = activeFraming
        let canvas = framing.canvas.size
        guard canvas.width > 0, canvas.height > 0 else { return }
        let start = cropRegion.rect
        let proposed = CropGeometry.adjust(start, edges: [],
            delta: CGSize(width: x / canvas.width, height: y / canvas.height),
            minimum: CGSize(width: 1 / canvas.width, height: 1 / canvas.height))
        let moved = framing.constrain(from: start, to: proposed)
        if moved != start {
            cropRegion.rect = moved
            updateStabilisationCropPreview()
        }
        cropRegion.noteEdit(blocked: moved == start, holding: false)
    }

    private var canToggleStickyBrush: Bool {
        guard selection != nil,
              let layer = selectedStyleLayerDecision,
              layer.enabled,
              layer.hasActiveContent else { return false }
        return layer.mask.usesBrush || layer.mask == .smart
    }

    private var canCorrectSelectedObjectTrack: Bool {
        guard isVideo,
              selection != nil,
              let layer = selectedStyleLayerDecision,
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind == .object else { return false }
        return config.objectTrack != nil
    }

    private func toggleStickyObjectBrush() {
        guard canToggleStickyBrush else { return }
        if styleBrush.stickyObject {
            cancelPendingStickyStrokes(resetToPaint: true)
            return
        }
        clearClickHoverPreview()
        if depthSession.depthMaskPickLayerID != nil {
            endPickingDepthMask()
        }
        if smartMaskSession.objectPickLayerID != nil {
            smartMaskSession.objectPickLayerID = nil
            smartMaskSession.hoveredObjectIndex = nil
        }
        if smartMaskSession.objectCorrectionLayerID != nil {
            smartMaskSession.objectCorrectionLayerID = nil
        }
        if !styleBrush.enabled {
            beginBrushing(fresh: false)
        }
        styleBrush.erases = false
        styleBrush.stickyObject = true
        viewerRedraw.send()
    }
}

/// A command's own key in words people read, so no text can disagree with what they set.
@MainActor
extension ShortcutAction {
    /// The key as it is set now, such as "⌘K". Nil: it has none.
    var keyText: String? { LuttySettings.shared.shortcuts.bindings(for: self).first?.display }

    /// "Filter Media (⌘F)".
    func named(_ title: String) -> String { keyText.map { "\(title) (\($0))" } ?? title }

    /// A native menu's title, with the key after it.
    func menuTitle(_ title: String) -> String { keyText.map { "\(title)  \($0)" } ?? title }

    /// "Press M to mark one by hand."
    func pressed(_ outcome: String) -> String {
        keyText.map { "Press \($0) to \(outcome)." } ?? "Use \(title) to \(outcome)."
    }
}
