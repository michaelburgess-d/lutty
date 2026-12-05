import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Keyboard shortcuts, media navigation, shuttle, crop nudges and viewer zoom.
@MainActor
extension Workspace {
    func installKeyboardControls() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
        shortcutFocusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.shortcuts.cancelHeld()
                self?.compareMode = nil
                self?.cancelStylePreview()
            }
        }
    }

    private var shortcutScopes: Set<ShortcutScope> {
        var scopes: Set<ShortcutScope> = [.global]
        switch page {
        case .media: scopes.insert(.media)
        case .looks: scopes.insert(.styles)
        case .picture: scopes.insert(.picture)
        case .audio: scopes.insert(.audio)
        case .text: scopes.insert(.text)
        case .export: scopes.insert(.export)
        case .batch: scopes.insert(.batch)
        case .unify:
            // Space plays and pauses the storyboard; the other transport keys are refused in canPerformShortcut.
            scopes.insert(.browser)
            if unify.plan != nil { scopes.insert(.video) }
            return scopes
        case .generation:
            // The shared tray, its transport and the one selection are on screen on every tab, so their keys
            // follow it. Select Shown and Clear Selection have no default chord, so they never take a text key.
            scopes.formUnion([.generation, .browser])
            if isVideo { scopes.insert(.video) }
            return scopes
        case .automation, .settings, .help, .updates:
            scopes.insert(.browser)
            if isVideo { scopes.insert(.video) }
            return scopes
        case .record:
            // ⌘Return records and ⌃1–⌃3 switch subtabs. In Composite, `.composite` owns `1`–`9`, `n`, and `b`
            // without `.video` or `.asset` overlapping them; Space routes to Composite playback in `handleKey`.
            if record.section == .composite {
                scopes.formUnion([.record, .composite, .browser])
                return scopes
            }
            // Otherwise, the shared tray's keys work as on the other non-editing tabs.
            scopes.formUnion([.record, .browser])
            if isVideo { scopes.insert(.video) }
            return scopes
        }
        // Select Shown and Clear Selection act on the one selection, which the tray shows on every tab with it.
        scopes.insert(.browser)
        if selection != nil { scopes.insert(.asset) }
        if cropEditing { scopes.insert(.crop) }
        if retouchEditing { scopes.insert(.retouch) }
        // Batch shows the shared canvas and tray too, so the transport keys work there as on the editing tabs.
        if isVideo {
            scopes.insert(.video)
            if selectedTimelineSegment != nil && page != .text { scopes.insert(.timelineSelection) }
        }
        if page == .text && selectedTextOverlay != nil { scopes.insert(.overlaySelection) }
        if hasSelectedMoment { scopes.insert(.momentSelection) }
        return scopes
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // While the palette is open it owns the keyboard; no shortcut reaches the workspace (CommandPalette.swift).
        if commandPalette.isPresented, event.type == .keyDown { return handlePaletteKey(event) }
        if shotMarkerFocused, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           [36, 51, 76, 117].contains(event.keyCode) { return false }
        if momentMarkerFocused, event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers.isEmpty, [36, 49, 51, 76, 117].contains(event.keyCode) { return false }
            if (modifiers == .option || modifiers == .shift), [123, 124].contains(event.keyCode) { return false }
        }
        if matchWipeHandleFocused, event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if (modifiers.isEmpty || modifiers == .shift), [123, 124].contains(event.keyCode) { return false }
        }
        if event.type == .keyDown, event.keyCode == 53, !event.isARepeat,
           event.window?.isSheet != true, event.window?.attachedSheet == nil {
            if previewFullscreen { leavePreviewFullscreen(); return true }
            if tutorials.expected != nil, NSApp.modalWindow == nil {
                cancelTutorial()
                return true
            }
        }
        if handleRetouchEditorKey(event) { return true }
        // Escape ends the Shot Match reference comparison only when it is visible and no text/IME edit is active.
        if event.type == .keyDown, event.keyCode == 53, !event.isARepeat,
           isComparingMatchReference, viewerReferenceCompareAllowed,
           !LuttySettings.shared.isRecordingShortcut,
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
           !(window is NSPanel), !window.isSheet, window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText {
                endMatchReferenceComparison()
                return true
            }
        }
        // Composite live vision-mixer keys: plain Tab cycles focus ONLY while playing (preserving keyboard
        // focus navigation when paused), and Play/Pause (`Space`) drives Composite playback without `.video` scope.
        if event.type == .keyDown, !event.isARepeat, isCompositeActive,
           !LuttySettings.shared.isRecordingShortcut,
           let window = event.window, window.isKeyWindow, !(window is NSPanel), !window.isSheet,
           window.attachedSheet == nil, NSApp.modalWindow == nil {
            let textual = window.firstResponder as? NSTextView
            let editingText = textual?.isEditable == true || textual?.isFieldEditor == true
                || textual?.hasMarkedText() == true
            if !editingText {
                let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == 48, mods.isEmpty, record.composite.isPlaying {
                    record.composite.cycleFocus()
                    return true
                }
                if !(window.firstResponder is NSControl),
                   let logical = ShortcutRouter.chord(event, physical: false),
                   LuttySettings.shared.shortcuts.bindings(for: .playPause).contains(logical),
                   record.composite.canTogglePlayback {
                    record.composite.togglePlayback()
                    return true
                }
            }
        }
        if let match = shortcuts.match(event, scopes: shortcutScopes, accepting: canPerformShortcut) {
            if match.phase == .suppressedRepeat { return true }
            if match.phase == .released {
                compareMode = nil
                return true
            }
            performShortcut(match.action)
            return true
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

    private func canPerformShortcut(_ action: ShortcutAction) -> Bool {
        if page == .unify, action.scope == .video { return action == .playPause && unify.canTogglePlayback }
        return switch action {
        // Styles and Media focus their inspector's search; every other tab with media focuses the media selector's.
        case .focusSearch: page == .media || page == .looks || showsTraySelector
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture:
            page == .media && selection != nil
        case .markPick, .markReject, .clearMark:
            libraryMarksLoaded && (page == .media || page == .batch) && !markTargets.isEmpty
        case .deleteSection: canDeleteTimelineSegment
        case .freezeFrame: canInsertFreezeFrame
        case .detectShots: canDetectShots
        case .addMoment: canAddMoment
        case .findMoments: isVideo && !moments.running
        case .previousMoment, .nextMoment: hasMomentLane
        case .keepMoment: hasSelectedSuggestedMoment
        case .dismissMoment: hasSelectedMoment
        case .keepOnlyMoments: canKeepOnlyMoments
        case .disableStyle, .toggleBrush, .undoStroke, .moveStyleUp, .moveStyleDown:
            grade.styleLayers.contains { $0.id == selectedStyleLayer }
        case .addTitle, .addText, .addWatermark, .crop, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical,
             .resetGeometry, .autoFrame, .resetPicture, .resetEdits:
            selection != nil
        // On Unify, Undo and Redo apply to the reel; in Record › Composite they apply to the Composite project.
        case .undo:
            switch historyDocument {
            case .reel: unify.canUndo
            case .composite: record.composite.canUndo
            case .edits: editHistory.availability(.undo).canApply || cropDraftChanged || (cropEditing && autoFrameUndo != nil)
            }
        case .redo:
            switch historyDocument {
            case .reel: unify.canRedo
            case .composite: record.composite.canRedo
            case .edits: editHistory.availability(.redo).canApply
            }
        case .revealOutput: exportJobs.contains { $0.status == .done }
        case .addGenerationReference: selection.map(GradeEngine.isStill) == true
        case .reviewGeneration: generation.canReview
        // Declined keys fall through to the focused control and the standard Edit menu.
        case .copyEdits: page.hasEditTargets && selection != nil
        case .pasteEdits, .pasteEditsSpecial, .sameAsPrevious:
            page.hasEditTargets && !editPasteTargets.isEmpty && !EditClipboard.shared.applying
        // Declined off Media, Styles, Picture and Audio, so E reaches Text and other tabs' controls.
        case .enhance: enhanceUnavailableReason == nil
        case .retouch: retouchEditing || canRetouch
        case .nextRetouchSource: selectedRetouchSpotValue != nil
        case .smallerRetouchBrush, .largerRetouchBrush: canRetouch
        case .startRecording: record.canToggleRecording
        case .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9:
            isCompositeActive
        case .compositeNextFocus: isCompositeActive && !record.composite.project.sources.isEmpty
        case .compositeCutScene: isCompositeActive && record.composite.duration > 0
        // Cull mode's single keys and ⌥ chords act only in Cull mode on Media (WorkspaceCull.swift);
        // G also toggles clip-version stacks on Media, Batch, or when the Grid selector is open.
        case .toggleGroupStacks:
            canPerformCullShortcut(.toggleGroupStacks)
                || (!cullActive && !versions.stacks.isEmpty
                    && (page == .media || page == .batch || layout.selector == .grid))
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup:
            canPerformCullShortcut(action)
        case .quickLookOriginal:
            selection != nil
        case .matchToReference: selection != nil && canEditActiveShotMatch && !shotMatchState.isRunning
        case .toggleMatchReference:
            isComparingMatchReference
                || (viewerReferenceCompareAllowed && !shotMatchState.isRunning
                    && activeShotMatch?.reference.path?.isEmpty == false)
        default: true
        }
    }

    private func performShortcut(_ action: ShortcutAction) {
        switch action {
        case .openFolder: openFolder()
        case .importMedia: importMedia()
        case .importStyles: importLooks()
        case .mediaTab: page = .media
        case .stylesTab: page = .looks
        case .pictureTab, .openInPicture: page = .picture
        case .audioTab: page = .audio
        case .textTab: page = .text
        case .exportTab: page = .export
        case .unifyTab: page = .unify
        case .batchTab: page = .batch
        case .generationTab: page = .generation
        case .automationTab: page = .automation
        case .workflowsTab: page = .automation
        case .settingsTab: page = .settings
        case .recordTab: page = .record
        case .startRecording: record.toggleRecording()
        case .recordCaptureTab: record.section = .capture
        case .recordCompositeTab: record.section = .composite
        case .recordStreamTab: record.section = .stream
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
            let target: SearchFocusRequest.Target = switch page {
            case .media: .mediaInspector
            case .looks: .stylesInspector
            default: .selector
            }
            if target == .selector {
                // The selector's search is in its grid header or its filter popover, so a hidden selector shows first.
                showLayoutRegion(.selector)
            } else {
                // Media and Styles search in their inspector, so a hidden inspector shows first.
                showLayoutRegion(.inspector)
            }
            searchFocusRequest = SearchFocusRequest(target: target, serial: (searchFocusRequest?.serial ?? 0) + 1)
        case .selectVisible:
            if page == .unify { unify.add(unifyVisibleMedia) } else { selectShown() }
        case .clearSelection:
            if page == .unify { unify.clear() } else { clearSelection() }
        case .markPick: markCurrent(.pick)
        case .markReject: markCurrent(.reject)
        case .clearMark: markCurrent(.unmarked)
        case .playPause:
            if page == .unify { unify.togglePlayback() }
            else if isCompositeActive { record.composite.togglePlayback() }
            else { togglePlayback() }
        case .stop: stopTransport(); invalidateNavigation()
        case .previousFrame: step(-1)
        case .nextFrame: step(1)
        case .slower: changePreviewSpeed(by: -1)
        case .faster: changePreviewSpeed(by: 1)
        case .shuttleReverse: shuttle(direction: -1, fast: false)
        case .shuttleForward: shuttle(direction: 1, fast: false)
        case .fastReverse: shuttle(direction: -1, fast: true)
        case .fastForward: shuttle(direction: 1, fast: true)
        case .zoomFit: fit()
        case .zoomActual: zoomToActual()
        case .toggleZoom: if zoom == 1 { zoomToActual() } else { fit() }
        case .compareCreative: compareMode = "creative"
        case .compareNormalized: compareMode = "normalized"
        case .split: splitTimeline()
        case .freezeFrame: insertFreezeFrame()
        case .detectShots: detectShots()
        case .addMoment: addMoment(at: playhead)
        case .findMoments: findMomentsForCurrent()
        case .previousMoment: navigateMoment(forward: false)
        case .nextMoment: navigateMoment(forward: true)
        case .keepMoment: if let id = selectedMomentID { keepMoment(id) }
        case .dismissMoment: if let id = selectedMomentID { dismissMoment(id) }
        case .keepOnlyMoments: keepOnlyMoments()
        case .deleteSection: deleteTimelineSegment()
        case .rippleDelete: rippleDelete.toggle()
        case .resetCuts: resetTimeline()
        case .crop: if cropEditing { finishCrop() } else { beginCrop() }
        case .retouch: if retouchEditing { endRetouch(resumeCrop: true) } else { beginRetouch() }
        case .nextRetouchSource: nextRetouchSource()
        case .smallerRetouchBrush: stepRetouchSize(by: -1)
        case .largerRetouchBrush: stepRetouchSize(by: 1)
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
        case .disableStyle: changeSelectedLayer { $0.enabled = false }; styleBrush.enabled = false
        case .toggleBrush:
            if let layer = grade.styleLayers.first(where: { $0.id == selectedStyleLayer }),
               layer.enabled && layer.hasActiveContent {
                if !layer.mask.usesBrush {
                    changeSelectedLayer { $0.mask = .brush }
                    styleBrush.erases = false
                }
                styleBrush.enabled.toggle()
            }
        case .undoStroke: changeSelectedLayer { _ = $0.strokes.popLast() }
        case .moveStyleUp: moveSelectedLayer(by: 1)
        case .moveStyleDown: moveSelectedLayer(by: -1)
        case .addTitle: addTextOverlay(.openingTitle)
        case .addText: addTextOverlay(.centeredCaption)
        case .addWatermark: addTextOverlay(.signature)
        case .deleteOverlay: if let selectedTextOverlay { deleteTextOverlay(selectedTextOverlay) }
        case .quickExport: quickExport()
        case .exportBatch: exportBatch()
        case .grabFrame: saveCurrentFrame()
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
        case .enhance: enhanceCurrent()
        case .cycleMediaSelector: cycleSelectorSize()
        case .toggleMediaSelector: toggleLayoutRegion(.selector)
        case .toggleInspector: toggleLayoutRegion(.inspector)
        case .toggleTimelineLanes: toggleLayoutRegion(.lanes)
        case .resetUI: resetUI()
        case .toggleGroupStacks:
            if cullActive { performCullShortcut(.toggleGroupStacks) } else { versions.stacksEnabled.toggle() }
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup:
            performCullShortcut(action)
        case .quickLookOriginal:
            toggleQuickLookOriginal()
        case .matchToReference: openMatchPicker()
        case .toggleMatchReference: toggleMatchReferenceComparison()
        case .toggleSafeZoneGuide: toggleSafeZoneGuide()
        }
    }

    /// Why the palette cannot run an action now, using the same scopes and checks as its shortcut. Nil means it can.
    func paletteUnavailableReason(_ action: ShortcutAction) -> String? {
        // Compare shows the other version only while a key is held; a palette row has no release to end it.
        if action.holds {
            let keys = LuttySettings.shared.shortcuts.bindings(for: action).map(\.display)
            return keys.isEmpty ? "Works only while a key is held. Assign one in Settings ▸ Shortcuts."
                : "Hold \(keys.joined(separator: " or ")) to compare; it ends when you let go."
        }
        if action == .commandPalette { return "Open now" }
        let scopes = shortcutScopes
        guard action.scope == .global || scopes.contains(action.scope) else {
            if page == .unify, action.scope == .video { return "Needs a planned reel" }
            return switch action.scope {
            case .video: "Needs a video"
            case .asset: "Needs selected media on an editing tab"
            case .media: "Only on the Media tab"
            case .browser: "Needs the library tray"
            case .picture: "Only on the Picture tab"
            case .audio: "Only on the Audio tab"
            case .crop: "Only while editing a crop"
            case .retouch: "Open Picture › Retouch"
            case .styles: "Only on the Styles tab"
            case .text: "Only on the Text tab"
            case .batch: "Only on the Batch tab"
            case .export: "Only on the Export tab"
            case .timelineSelection: "Needs a selected section on the timeline"
            case .overlaySelection: "Needs a selected text overlay on the Text tab"
            case .momentSelection: "Needs a selected moment"
            case .generation: "Only on AI Generation"
            case .record: "Only on the Record tab"
            case .composite: "Only in Record › Composite"
            case .global: nil
            }
        }
        guard !canPerformShortcut(action) else { return nil }
        if page == .unify, action.scope == .video { return "On Unify only Play or Pause works" }
        return switch action {
        case .focusSearch: "Needs media in the library"
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture:
            "Needs selected media on the Media tab"
        case .markPick, .markReject, .clearMark:
            !libraryMarksLoaded ? "Loading library…"
                : (page == .media || page == .batch ? "Needs selected media" : "Only on the Media or Batch tab")
        case .deleteSection: "Needs a section that can be deleted"
        case .freezeFrame: freezeUnavailableReason
        case .detectShots: shotDetectionUnavailableReason
        case .addMoment: "Needs the playhead over visible clip footage"
        case .findMoments: moments.running ? "Wait for the current analysis to finish" : "Needs a video"
        case .previousMoment, .nextMoment: "Needs a clip with moments"
        case .keepMoment: "Needs a selected suggested moment"
        case .keepOnlyMoments: "Needs a video with moments to keep"
        case .disableStyle, .toggleBrush, .undoStroke, .moveStyleUp, .moveStyleDown: "Needs a selected style layer"
        case .undo: "Nothing to undo"
        case .redo: "Nothing to redo"
        case .revealOutput: "No finished export yet"
        case .addGenerationReference: "Needs a selected photo"
        case .reviewGeneration: "Nothing to review yet"
        case .copyEdits: "Needs selected media on an editing tab"
        case .pasteEdits, .pasteEditsSpecial, .sameAsPrevious: "Needs copied edits and media to paste onto"
        case .enhance: enhanceUnavailableReason ?? "Not available here"
        case .retouch: retouchUnavailableReason ?? "Open Picture"
        case .nextRetouchSource: "Select a retouch spot"
        case .smallerRetouchBrush, .largerRetouchBrush: retouchUnavailableReason ?? "Open Picture › Retouch"
        case .startRecording: record.recordUnavailableReason ?? "Not available now"
        case .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9:
            "Only in Record › Composite"
        case .compositeNextFocus: "Add a source in Composite first"
        case .compositeCutScene: "Needs a Composite timeline with duration"
        case .toggleGroupStacks:
            cullActive ? nil
                : (!versions.stacks.isEmpty
                    ? ((page == .media || page == .batch || layout.selector == .grid)
                        ? nil
                        : "Open Media, Batch, or the Grid selector to toggle version stacks")
                    : "Only in Cull mode or when clip version stacks exist")
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup:
            cullShortcutUnavailableReason(action)
        case .quickLookOriginal:
            selection == nil ? "Needs selected media" : nil
        case .matchToReference: shotMatchState.isRunning ? "Wait for the current match to finish"
            : selection == nil ? "Needs selected media" : "Move the playhead onto a shot"
        case .toggleMatchReference:
            shotMatchState.isRunning ? "Wait for the current match to finish"
                : (activeShotMatch?.reference.path?.isEmpty != false ? "Apply a Shot Match first"
                    : "Not available in this view")
        default: selection == nil ? "Needs selected media" : "Not available here"
        }
    }

    /// Runs an action from the palette through its shortcut's handler, checking availability again first.
    @discardableResult
    func performPaletteAction(_ action: ShortcutAction) -> String? {
        if let reason = paletteUnavailableReason(action) { return reason }
        performShortcut(action)
        return nil
    }

    func navigateMedia(by direction: Int, extending: Bool) {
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

    private func shuttle(direction: Double, fast: Bool) {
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
        if moved != start { cropRegion.rect = moved }
        cropRegion.noteEdit(blocked: moved == start, holding: false)
    }

    private func changeSelectedLayer(_ modify: (inout StyleLayerDecision) -> Void) {
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == selectedStyleLayer }) else { return }
        modify(&grade.styleLayers[index])
    }

    private func moveSelectedLayer(by offset: Int) {
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == selectedStyleLayer }),
              grade.styleLayers.indices.contains(index + offset) else { return }
        grade.styleLayers.swapAt(index, index + offset)
    }

    private func zoomToActual() {
        guard !cropEditing, viewportSize.width > 0, viewportSize.height > 0, sourceSize.width > 0 else { return }
        let crop = grade.normalizedCrop(for: sourceSize)
        zoom = min(8, max(0.15, max(crop.width * sourceSize.width / viewportSize.width,
                                     crop.height * sourceSize.height / viewportSize.height)))
        pan = .zero
        requestViewerRedraw()
    }

    func fit() {
        pan = .zero
        zoom = 1
        requestViewerRedraw()
    }
}
