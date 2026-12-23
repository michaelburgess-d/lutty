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
    }

    /// Pure workspace facts used by `ShortcutContext` for scope resolution and shortcut availability.
    var shortcutContext: ShortcutContext {
        let cullOn = cull.isCullMode
        let activeRecordSection: RecordSection? = isCompositeActive ? .composite : (page == .record ? (loadedRecord?.section ?? .capture) : nil)
        let activeRecordPhase: RecordPhaseKind? = page == .record ? (loadedRecord?.phase.kind ?? .idle) : nil
        return ShortcutContext(
            page: page.automationName,
            hasSelection: selection != nil,
            isVideo: isVideo,
            isStill: selection.map(GradeEngine.isStill) ?? false,
            isNativeVideo: selection.map { isVideo && !MediaFormats.isMatroska($0) } ?? false,
            cropEditing: cropEditing,
            retouchEditing: retouchEditing,
            selectedTimelineSegment: selectedTimelineSegment != nil,
            selectedTimelineItem: selectedTransitionSectionID != nil || selectedVideoFXID != nil
                || selectedTimelineKeyframeID != nil,
            timelineInView: timelineItemsInView,
            selectedTextOverlay: selectedTextOverlay != nil && (page == .text || timelineItemsInView),
            hasSelectedMoment: hasSelectedMoment,
            hasSelectedSuggestedMoment: hasSelectedSuggestedMoment,
            hasMoments: hasMomentLane,
            momentsRunning: moments.running,
            canKeepOnlyMoments: canKeepOnlyMoments,
            unifyHasPlan: page == .unify ? (unify.plan != nil) : (unifyLoaded && unify.plan != nil),
            recordCompositeActive: isCompositeActive,
            cullMode: cullOn,
            cullInGroup: cullOn && selection.flatMap(cull.group(for:)) != nil,
            cullCompareWithBest: cullOn && cull.compareWithBest,
            cullCanCompareWithBest: cullOn && canCompareWithBest,
            multiPreviewActive: multiPreviewEffective,
            markTargetsEmpty: markTargets.isEmpty,
            libraryMarksLoaded: libraryMarksLoaded,
            hasShotMatch: activeShotMatch?.reference.path?.isEmpty == false,
            isComparingMatchReference: isComparingMatchReference,
            viewerReferenceCompareAllowed: viewerReferenceCompareAllowed,
            shotMatchRunning: shotMatchState.isRunning,
            canEditActiveShotMatch: canEditActiveShotMatch,
            hasCaption: selection != nil && !currentPostNotes.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            hasLastShareableExport: !lastShareableExportOutputs.isEmpty,
            recordSection: activeRecordSection,
            recordPhase: activeRecordPhase,
            compositeHasDuration: (loadedRecord?.composite.duration ?? 0) > 0,
            recordReviewHasMedia: loadedRecord?.reviewPlayback.isLoaded ?? false,
            hasBatchSelection: !batchSelection.isEmpty,
            hasCompositeReturnTarget: compositeReturn.isActive || loadedRecord?.composite.activeEditorReturnContext != nil
        )
    }

    /// Whether the person can see what is selected on the clip's timeline, so Delete never acts on something hidden.
    private var timelineItemsInView: Bool {
        columnRegions.transport == .clip && (columnRegions.showsLanes || page == .video || page == .videoEffects)
    }

    var shortcutScopes: Set<ShortcutScope> {
        shortcutContext.activeScopes()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // The saved copy is taking over. Quit, Hide and Minimise still work.
        if projectSession.editingPauseReason != nil, event.type == .keyDown,
           event.window === NSApp.mainWindow, NSApp.modalWindow == nil {
            return !(event.modifierFlags.contains(.command)
                && ["q", "h", "m"].contains(event.charactersIgnoringModifiers?.lowercased()))
        }
        // While the palette is open it owns the keyboard; no shortcut reaches the workspace (CommandPalette.swift).
        if commandPalette.isPresented, event.type == .keyDown { return handlePaletteKey(event) }
        // The camera desk covers the window and has its own keys (Camera/CameraDesk.swift).
        if let desk = CameraDesk.loaded, desk.isOpen, event.type == .keyDown, NSApp.modalWindow == nil,
           let window = event.window, window === desk.window, window.attachedSheet == nil { return desk.handle(event) }
        // So does the finishing screen (Finish/FinishScreen.swift).
        if let finish = FinishScreen.loaded, finish.isOpen, event.type == .keyDown, NSApp.modalWindow == nil,
           let window = event.window, window === finish.window, window.attachedSheet == nil { return finish.handle(event) }
        // Escape and ⌘Return finish a title being typed on the picture.
        if TextCanvasEditor.ownsKey(event) { return false }
        // Escape during a drag on a timeline, or with the cutting tool out, only puts that back.
        if event.type == .keyDown, event.keyCode == 53, cancelTimelineDrag() { return true }
        // Any other key waits: an edit made now would move the footage under the pointer.
        if event.type == .keyDown, isDraggingOnTimeline { return true }
        // A focused control has first refusal of its own keys.
        if ShortcutRouter.focusOwns(event) { return false }
        if event.type == .keyDown, event.keyCode == 53, !event.isARepeat,
           event.window?.isSheet != true, event.window?.attachedSheet == nil {
            if previewFullscreen, NSApp.modalWindow == nil { leavePreviewFullscreen(); return true }
            if tutorials.expected != nil, NSApp.modalWindow == nil {
                Task { @MainActor [weak self] in
                    await self?.cancelIsolatedTutorial()
                }
                return true
            }
        }
        if handleRetouchEditorKey(event) { return true }
        // Escape ends the Shot Match reference comparison, smart-mask brush refinement, or click hover preview
        // when visible and no text/IME edit is active.
        if event.type == .keyDown, event.keyCode == 53, !event.isARepeat,
           !LuttySettings.shared.isRecordingShortcut,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText {
                if goToTimePresented {
                    goToTimePresented = false
                    return true
                }
                if frameFinderOpen {
                    closeFrameFinder()
                    return true
                }
                if isWorkflowGraphCanvasActive, exitWorkflowGraphMode() {
                    return true
                }
                if isEditingTextOnCanvas {
                    isEditingTextOnCanvas = false
                    requestViewerRedraw()
                    return true
                }
                if isCompositeActive, let rec = loadedRecord, rec.composite.isEditingFocusRegion {
                    rec.composite.cancelFocusRegionEditing()
                    return true
                }
                if page == .record, let rec = loadedRecord, rec.isLayoutStudioOpen {
                    rec.exitLayoutStudio()
                    return true
                }
                if isComparingMatchReference, viewerReferenceCompareAllowed {
                    endMatchReferenceComparison()
                    return true
                }
                if activeSectionCompare != nil {
                    clearSectionCompare()
                    return true
                }
                if cinematicFocusOverlayActive {
                    endChoosingCinematicFocus()
                    return true
                }
                if frameFXPreview.isPlayingLoop {
                    frameFXPreview.exitLoop(workspace: self)
                    return true
                }
                if page == .touchUp, isPickingDepthFocus {
                    endPickingDepthFocus()
                    return true
                }
                if page == .looks, depthSession.depthMaskPickLayerID != nil {
                    endPickingDepthMask()
                    return true
                }
                if page == .looks, styleBrush.enabled {
                    if cancelStickyBrushIfActive() { return true }
                    endBrushing()
                    return true
                }
                if page == .looks, clickMaskEditing {
                    setClickMaskEditing(false)
                    return true
                }
                if clickMaskOverlayActive, smartMaskSession.hoverPreviewMatte != nil {
                    clearClickHoverPreview()
                    return true
                }
                if styleHoverPreview != nil || hasPendingStylePreview {
                    StyleTileHoverController.shared.cancel(in: self)
                    return true
                }
                if TextPresetHoverPreviewHost.shared.hasActivePreview
                    || TextPresetHoverPreviewHost.shared.scheduler.pending != nil {
                    TextPresetHoverPreviewHost.shared.cancel()
                    return true
                }
                if page == .looks || hasPhotoStyles {
                    StyleTileHoverController.shared.cancel(in: self)
                }
                if semanticLoaded, semantic.similarAnchor != nil {
                    semantic.clearSimilar()
                    return true
                }
                // Last, so Escape steps out one level at a time.
                if page == .looks, stylesDrilledMaskID != nil {
                    exitLocalMaskDrillIn()
                    return true
                }
                if cullActive {
                    if cull.compareWithBest { toggleCompareWithBest() } else { setCullMode(false) }
                    return true
                }
            }
        }
        // Style brush `[` / `]` (size) and `⇧[` / `⇧]` (hardness) stepping works on both stills and videos
        // while painting, without adding new ShortcutActions or letting video playback speed hijack the keys.
        if event.type == .keyDown, brushEditing,
           !LuttySettings.shared.isRecordingShortcut,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            let logical = ShortcutRouter.chord(event, physical: false)
            let controlOwnsKey = window.firstResponder is NSControl
                && logical.map {
                    ($0.modifiers.isEmpty || $0.modifiers == .shift)
                        && ["space", "return", "left", "right", "up", "down"].contains($0.key)
                } == true
            if !editingText, logical?.isReserved != true, !controlOwnsKey {
                let chords = [
                    ShortcutRouter.chord(event, physical: true),
                    logical,
                ].compactMap { $0 }
                let smaller = LuttySettings.shared.shortcuts.bindings(for: .smallerRetouchBrush)
                if chords.contains(where: { smaller.contains($0) }) {
                    stepStyleBrushSize(by: -1)
                    return true
                }
                let larger = LuttySettings.shared.shortcuts.bindings(for: .largerRetouchBrush)
                if chords.contains(where: { larger.contains($0) }) {
                    stepStyleBrushSize(by: 1)
                    return true
                }
                let softer = LuttySettings.shared.shortcuts.bindings(for: .retouchSofterBrush)
                if chords.contains(where: { softer.contains($0) }) {
                    stepStyleBrushHardness(by: -1)
                    return true
                }
                let harder = LuttySettings.shared.shortcuts.bindings(for: .retouchHarderBrush)
                if chords.contains(where: { harder.contains($0) }) {
                    stepStyleBrushHardness(by: 1)
                    return true
                }
            }
        }
        // Workflow graph canvas shortcuts: Skip (S), Duplicate (⌘D), and Delete / Forward Delete
        // (disconnects selected wire, or deletes selected non-input node with connection healing).
        if event.type == .keyDown, !event.isARepeat, isWorkflowGraphCanvasEditable,
           !LuttySettings.shared.isRecordingShortcut,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText, !(window.firstResponder is NSControl),
               let logical = ShortcutRouter.chord(event, physical: false) {
                if (logical.key == "delete" || logical.key == "forward-delete"), logical.modifiers.isEmpty {
                    if let selectedEdgeID = automation.selectedEdgeID {
                        automation.disconnectGraphEdge(selectedEdgeID)
                        return true
                    }
                    if let selectedNodeID = automation.selectedNodeID,
                       let node = automation.draft.effectiveGraph.node(id: selectedNodeID),
                       !node.isInput {
                        automation.deleteGraphNode(selectedNodeID, healConnections: true)
                        return true
                    }
                }
                if let selectedNodeID = automation.selectedNodeID,
                   let node = automation.draft.effectiveGraph.node(id: selectedNodeID),
                   !node.isInput {
                    if logical.key == "s", logical.modifiers.isEmpty {
                        if skipSelectedWorkflowNode() {
                            return true
                        }
                    }
                    if logical.key == "d", logical.modifiers == .command {
                        automation.duplicateGraphNode(selectedNodeID)
                        return true
                    }
                }
            }
        }
        // Unify storyboard: Delete / Backspace removes the selected shot or title/end card from the reel (undoable with ⌘Z).
        if event.type == .keyDown, !event.isARepeat,
           page == .unify, !isCompositeActive,
           !LuttySettings.shared.isRecordingShortcut,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText, !(window.firstResponder is NSTextField),
               let logical = ShortcutRouter.chord(event, physical: false),
               (logical.key == "delete" || logical.key == "forward-delete"),
               logical.modifiers.isEmpty,
               unify.inspectedSegment != nil,
               unify.plan != nil {
                unify.removeSelectedSegment()
                return true
            }
        }
        // UX-247: ⌘[ returns to Compose › Composite whenever editing a Composite source in another tab.
        if event.type == .keyDown, !event.isARepeat,
           !isCompositeActive,
           loadedRecord?.composite.activeEditorReturnContext != nil,
           !LuttySettings.shared.isRecordingShortcut,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            if textual?.hasMarkedText() != true,
               let logical = ShortcutRouter.chord(event, physical: false),
               logical.key == "[", logical.modifiers == .command {
                completeReturnToCompositeFromEditor()
                return true
            }
        }
        // Project Hub (HCI-A13): unmodified 1–4 and ← / → select or cycle the project type immediately on launch,
        // without requiring manual focus inside ProjectHubView.
        if event.type == .keyDown, !hasActiveProject,
           !(page == .settings || page == .help || page == .updates),
           !projectSession.isTransitioning,
           !LuttySettings.shared.isRecordingShortcut,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText {
                let kinds = ProjectKind.allCases
                if event.keyCode == 123,
                   let current = kinds.firstIndex(of: projectSession.selectedHubKind) {
                    projectSession.selectedHubKind = kinds[(current - 1 + kinds.count) % kinds.count]
                    return true
                }
                if event.keyCode == 124,
                   let current = kinds.firstIndex(of: projectSession.selectedHubKind) {
                    projectSession.selectedHubKind = kinds[(current + 1) % kinds.count]
                    return true
                }
                if !event.isARepeat, let chars = event.charactersIgnoringModifiers {
                    switch chars {
                    case "1": projectSession.selectedHubKind = .mediaEdit; return true
                    case "2": projectSession.selectedHubKind = .reel; return true
                    case "3": projectSession.selectedHubKind = .composite; return true
                    case "4": projectSession.selectedHubKind = .stream; return true
                    default: break
                    }
                }
            }
        }
        if let match = shortcuts.match(event, scopes: shortcutScopes, accepting: canPerformShortcut) {
            if match.phase == .suppressedRepeat { return true }
            if match.action == .closeLook {
                if match.phase == .released { cull.endCloseLook() } else { cull.beginCloseLook() }
                return true
            }
            if match.phase == .released {
                if !releaseTimelineKey(match.action, at: event.timestamp) { compareMode = nil }
                return true
            }
            if match.isHeld, holdTimelineKey(match.action, at: event.timestamp) { return true }
            performShortcut(match.action)
            return true
        }
        // Composite transport fallback: runs AFTER `.composite` / active scopes so custom transport bindings
        // never shadow `1`–`9`, `n`, or `b`, while routing Space / J / K / L / , / . / [ / ] deterministically
        // without enabling clip `.video` editing scope.
        if event.type == .keyDown, isCompositeActive,
           !LuttySettings.shared.isRecordingShortcut,
           let window = event.window, window.isKeyWindow, !(window is NSPanel), !window.isSheet,
           window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            let logical = ShortcutRouter.chord(event, physical: false)
            let controlOwnsKey = window.firstResponder is NSControl
                && logical.map {
                    ($0.modifiers.isEmpty || $0.modifiers == .shift)
                        && ["space", "return", "left", "right", "up", "down"].contains($0.key)
                } == true
            if !editingText, logical?.isReserved != true, !controlOwnsKey {
                let chords = [
                    ShortcutRouter.chord(event, physical: true),
                    logical,
                ].compactMap { $0 }
                let profile = LuttySettings.shared.shortcuts
                for action in ShortcutContext.orderedTransportActions {
                    let bindings = profile.bindings(for: action)
                    if chords.contains(where: { bindings.contains($0) }), canPerformShortcut(action) {
                        if event.isARepeat && !action.repeats { return true }
                        performTransportShortcut(action)
                        return true
                    }
                }
            }
        }
        // Unmodified Return keeps a selected suggested moment without requiring Tab focus on the lane marker,
        // while preserving Media's `openInPicture` and Crop's `commitCrop`.
        if event.type == .keyDown, !event.isARepeat, [36, 76].contains(event.keyCode),
           !LuttySettings.shared.isRecordingShortcut,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           hasSelectedSuggestedMoment, page != .media, !cropEditing,
           let selectedID = selectedMomentID,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText, !(window.firstResponder is NSControl) {
                keepMoment(selectedID)
                return true
            }
        }
        return false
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
        return switch action {
        case .playPause: page == .unify ? unify.canTogglePlayback : true
        // Settings focuses its search bar; Styles and Media focus their inspector's search; every other tab with media focuses the media selector's.
        case .focusSearch: page == .settings || page == .media || page == .looks || showsTraySelector
        case .deleteSection: timelineDeleteTarget != nil
        case .trimStartToPlayhead, .trimEndToPlayhead: shotToTrimAtPlayhead != nil
        case .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater: shotToTrimByFrame != nil
        case .fullScreenPreview:
            previewFullscreen
                || (selection != nil && WorkspaceSurface.stagePages.contains(page.automationName))
        case .freezeFrame: canInsertFreezeFrame
        case .openSegmentSpeed: speedTarget != nil || selectedFreezeFrame != nil
        case .resetSegmentSpeed: speedTarget != nil
        case .detectShots: canDetectShots
        case .addMoment: canAddMoment
        case .disableStyle, .moveStyleUp, .moveStyleDown:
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
            case .edits: editHistory.availability(.undo).canApply || cropDraftChanged || (cropEditing && autoFrameUndo != nil)
            }
        case .redo:
            switch historyDocument {
            case .reel: unify.canRedo
            case .composite: record.composite.canRedo
            case .recordCapture: record.canRedoLayout
            case .workflowGraph: automation.canRedoGraph
            case .edits: editHistory.availability(.redo).canApply
            }
        case .revealOutput: exportJobs.contains { $0.status == .done }
        case .reviewGeneration: generation.canReview
        // Declined keys fall through to the focused control and the standard Edit menu.
        case .copyEdits: page.hasEditTargets && selection != nil
        case .pasteEdits, .pasteEditsSpecial, .sameAsPrevious:
            page.hasEditTargets && !editPasteTargets.isEmpty && !EditClipboard.shared.applying
        // Declined off Media, Styles, Picture and Audio, so E reaches Text and other tabs' controls.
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
            context.canPerformCullShortcut(.toggleGroupStacks)
                || (!context.cullActive && !versions.stacks.isEmpty
                    && (page == .media || page == .batch || columnRegions.selector == .grid))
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
             .unifyTab, .batchTab, .generationTab, .automationTab, .workflowsTab,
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

    private func performShortcut(_ action: ShortcutAction) {
        switch action {
        case .mediaTab, .stylesTab, .pictureTab, .videoTab, .audioTab, .textTab, .exportTab,
             .unifyTab, .batchTab, .generationTab, .automationTab, .workflowsTab,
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
            if page == .settings {
                showLayoutRegion(.inspector)
                LuttySettingsFocusBus.shared.focusSearch()
                return
            }
            let target: SearchFocusRequest.Target = switch page {
            case .media:
                // Cull's inspector has no search of its own.
                cullActive || (columnRegions.showsSelector && columnRegions.selector == .grid) ? .selector : .mediaInspector
            case .looks: .stylesInspector
            default: .selector
            }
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
            if page == .unify { unify.add(unifyVisibleMedia) } else { selectShown() }
        case .clearSelection:
            if page == .unify { unify.clear() } else { clearSelection() }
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
                grade.picture = PictureAdjustments()
            }
        case .disableStyle:
            if let id = selectedStyleLayer, displayedStyleLayer(withID: id) != nil {
                _ = updateStyleLayer(id, "Disable Style Layer") { $0.enabled = false }
            }
            endBrushing()
            setClickMaskEditing(false)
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
        case .exportBatch: exportBatch()
        case .grabFrame: saveCurrentFrameToExports()
        case .copyFrame: copyCurrentFrame()
        case .revealOutput:
            if let url = exportJobs.last(where: { $0.status == .done })?.destination {
                NSWorkspace.shared.activateFileViewerSelecting([url])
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
        if brushEditing,
           action == .smallerRetouchBrush || action == .largerRetouchBrush
               || action == .retouchSofterBrush || action == .retouchHarderBrush {
            return nil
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
        if action.scope == .videoArrows { return nil }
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
            case .video, .videoArrows:
                cropEditing || retouchEditing ? "Finish editing the picture first" : "Needs a video"
            case .asset: "Needs selected media on an editing tab"
            case .media: "Only on the Media tab"
            case .cull: "Only in Cull mode"
            case .browser: "Needs the library tray"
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
        case .focusSearch: "Needs media in the library"
        case .findSimilar: selection == nil ? "Needs selected media" : nil
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture:
            "Needs selected media on the Media tab"
        case .markPick, .markReject, .clearMark:
            !libraryMarksLoaded ? "Loading library…"
                : (page == .media || page == .batch ? "Needs selected media" : "Only on the Media or Batch tab")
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
        case .disableStyle, .moveStyleUp, .moveStyleDown:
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
        case .toggleGroupStacks:
            cullActive ? nil
                : (!versions.stacks.isEmpty
                    ? ((page == .media || page == .batch || columnRegions.selector == .grid)
                        ? nil
                        : "Open Media, Batch, or the Grid selector to toggle version stacks")
                    : "Only in Cull mode or when clip version stacks exist")
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup:
            shortcutContext.cullShortcutUnavailableReason(action)
        case .quickLookOriginal:
            selection == nil ? "Needs selected media" : nil
        case .matchToReference: shotMatchState.isRunning ? "Wait for the current match to finish"
            : selection == nil ? "Needs selected media" : "Move the playhead onto a shot"
        case .toggleMatchReference:
            shotMatchState.isRunning ? "Wait for the current match to finish"
                : (activeShotMatch?.reference.path?.isEmpty != false ? "Apply a Shot Match first"
                    : "Not available in this view")
        case .setReelCover: "Needs a selected video"
        case .copyCaption: selection == nil ? "Needs selected media" : "No caption drafted for this item"
        case .shareLastExport: "No finished export yet"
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
