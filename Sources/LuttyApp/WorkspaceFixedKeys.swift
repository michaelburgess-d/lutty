import AppKit
import LuttyCore
import LuttyProject
import LuttyRecord
import SwiftUI

/// The keys that belong to one place (`FixedKey`), what Escape does next, and the pages inside a tab.
@MainActor
extension Workspace {
    // MARK: Places

    /// Where fixed keys work now. A place is listed only when its keys would do something.
    var fixedKeyPlaces: Set<FixedKey.Place> {
        var places: Set<FixedKey.Place> = []
        if collectionsActive {
            if !collections.isSearchActive {
                places.insert(.collection)
            }
            return places
        }
        if clipsActive {
            if !clips.activeClips.isEmpty { places.insert(.clipSequence) }
            if clips.selectedClipID != nil { places.insert(.clip) }
            return places
        }
        if page == .touchUp, retouchEditing {
            places.insert(.retouch)
            if selectedRetouchOperation != nil || selectedRetouchSpot != nil { places.insert(.retouchSelection) }
            if canNudgeRetouchSpot { places.insert(.retouchSpot) }
            // A fitted video has nowhere to move to, so Space plays it.
            if zoom > 1 || !isVideo { places.insert(.retouchPan) }
        }
        if brushEditing, zoom > 1 || !isVideo { places.insert(.brushPan) }
        if isWorkflowGraphCanvasEditable {
            if automation.selectedEdgeID != nil { places.insert(.workflowWire) }
            if let id = automation.selectedNodeID, automation.draft.effectiveGraph.node(id: id)?.isInput == false {
                places.insert(.workflowStep)
            }
        }
        if page == .unify, !isCompositeActive, unify.inspectedSegment != nil, unify.plan != nil { places.insert(.reelShot) }
        // On Media, Return opens the picture. While cropping it applies the crop.
        if hasSelectedSuggestedMoment, page != .media, !cropEditing, !retouchEditing { places.insert(.suggestedMoment) }
        if page == .record, loadedRecord?.section == .stream { places.insert(.stream) }
        if isCompositeActive, let composite = loadedRecord?.composite, composite.isEditingRegions {
            if composite.selectedRegionID != nil { places.insert(.region) }
        } else if let studio = editableLayoutStudio {
            places.insert(.layoutStudio)
            // The arrows keep stepping frames, and Delete does nothing, while the callout is out of sight.
            if isCompositeActive, loadedRecord?.composite.selectedAnnotationIsVisible == true { places.insert(.annotation) }
            if let id = studio.selectedPartID {
                places.insert(.layoutPart)
                if studio.isCustomPart(id) { places.insert(.layoutCustomPart) }
            }
        }
        return places
    }

    /// The layout being edited on the stage, in Capture or Composite.
    private var editableLayoutStudio: RecordLayoutStudioAdapter? {
        guard let record = loadedRecord else { return nil }
        if page == .record, record.section == .capture, record.phase == .idle { return record.captureStudioAdapter() }
        let composite = record.composite
        guard isCompositeActive, composite.hasContent, !composite.isPlaying, !composite.isComparingOriginal, !composite.isEditingFocusRegion,
              composite.titleTyping == nil else { return nil }
        return record.compositeStudioAdapter()
    }

    // MARK: Actions

    func perform(_ key: FixedKey, chord: ShortcutChord) {
        let ten = chord.modifiers.contains(.shift) ? 10.0 : 1.0
        let right = chord.key == "left" ? -ten : chord.key == "right" ? ten : 0
        let up = chord.key == "down" ? -ten : chord.key == "up" ? ten : 0
        switch key {
        case .hubKind:
            if let index = key.chords.firstIndex(of: chord) {
                projectSession.selectedHubKind = [.mediaEdit, .reel, .composite, .stream][index]
            }
        case .hubPreviousKind, .hubNextKind:
            let kinds = ProjectKind.allCases
            guard let current = kinds.firstIndex(of: projectSession.selectedHubKind) else { return }
            projectSession.selectedHubKind = kinds[(current + (key == .hubNextKind ? 1 : -1) + kinds.count) % kinds.count]
        case .hubStart: startProject(kind: projectSession.selectedHubKind)
        case .retouchDone: endRetouch(resumeCrop: false)
        case .retouchCompare: toggleRetouchTemporaryCompare()
        case .retouchOpacity:
            if let digit = Double(chord.key) { setRetouchBrushOpacity(digit == 0 ? 1 : digit / 10) }
        case .retouchDelete:
            if let id = selectedRetouchOperation {
                deleteRetouchOperation(id)
            } else if let id = selectedRetouchSpot {
                deleteRetouchSpot(id)
            }
        case .retouchNudge, .retouchNudgeTen: _ = nudgeSelectedRetouchSpot(dxSteps: right, dySteps: up)
        case .retouchPan:
            retouchSession.spacePanHeld = true
            retouchSession.revision &+= 1
        case .brushPan: break
        case .workflowDisconnect: if let id = automation.selectedEdgeID { automation.disconnectGraphEdge(id) }
        case .workflowDelete: if let id = automation.selectedNodeID { automation.deleteGraphNode(id, healConnections: true) }
        case .workflowSkip: _ = skipSelectedWorkflowNode()
        case .workflowDuplicate: if let id = automation.selectedNodeID { automation.duplicateGraphNode(id) }
        case .reelRemove: unify.removeSelectedSegment()
        case .momentKeep: if let id = selectedMomentID { keepMoment(id) }
        case .streamLayout:
            if let number = Int(chord.key) {
                record.stream.selectLayout(number: number)
                tutorials.perform(.streamLayout)
            }
        case .streamNextFocus:
            record.stream.cycleFocus()
            tutorials.perform(.streamFocus)
        case .layoutNextPart, .layoutPreviousPart: editableLayoutStudio?.cycleSelection(forward: key == .layoutNextPart)
        case .layoutNudge, .layoutNudgeTen:
            guard let studio = editableLayoutStudio else { return }
            studio.nudgeSelected(dx: right / max(1, studio.logicalCanvasSize.width),
                                 dy: -up / max(1, studio.logicalCanvasSize.height))
        case .layoutDuplicate, .layoutDelete:
            guard let studio = editableLayoutStudio, let id = studio.selectedPartID else { return }
            if key == .layoutDuplicate { studio.duplicateCustomPart(id) } else { studio.deleteCustomPart(id) }
        case .annotationNudge, .annotationNudgeTen:
            loadedRecord?.composite.nudgeSelectedAnnotation(dxPixels: right, dyPixels: -up)
        case .annotationDelete:
            if let composite = loadedRecord?.composite, let id = composite.selectedAnnotationID {
                composite.deleteAnnotation(id: id)
            }
        case .regionNudge, .regionNudgeTen:
            guard let composite = loadedRecord?.composite, let id = composite.selectedRegionID,
                  var moved = composite.activeDraftStretch?.regions.first(where: { $0.id == id })?.rect else { return }
            moved.x += right / max(1, composite.regionDraftNaturalSize.width)
            moved.y -= up / max(1, composite.regionDraftNaturalSize.height)
            composite.updateDraftRegion(id: id, rect: CompositeWorkspace.clampedDraftRect(moved))
        case .regionDelete:
            if let composite = loadedRecord?.composite, let id = composite.selectedRegionID { composite.removeDraftRegion(id: id) }
        case .collectionNavigate:
            if let dir = Self.collectionDirection(for: chord.key) {
                collections.navigate(dir, extending: false)
            }
        case .collectionExtendSelection:
            if let dir = Self.collectionDirection(for: chord.key) {
                collections.navigate(dir, extending: true)
            }
        case .collectionReorder:
            if let dir = Self.collectionDirection(for: chord.key) {
                collections.reorderByKeys(dir)
            }
        case .collectionToggleLarge:
            collections.toggleLarge()
        case .collectionRemove:
            collections.removeSelected()
        case .collectionRate:
            if let digit = Int(chord.key) { collections.setRating(digit) }
        case .collectionPreviousFrame:
            collections.stepSelectedFrame(by: -1)
        case .collectionNextFrame:
            collections.stepSelectedFrame(by: 1)
        case .clipNavigate: clips.selectAdjacent(delta: chord.key == "up" ? -1 : 1)
        case .clipReorder: clips.reorderSelected(by: chord.key == "up" ? -1 : 1)
        case .clipRemove:
            if let id = clips.selectedClipID { clips.remove(id) }
        case .escape:
            let step = escapeStep
            // A style about to be previewed is dropped along with anything else.
            if page == .looks || hasPhotoStyles { StyleTileHoverController.shared.cancel(in: self) }
            if let step { perform(step) }
        }
    }

    // MARK: Escape

    /// What Escape does next, one level at a time from the most particular.
    var escapeStep: EscapeStep? {
        if previewFullscreen { return .leaveFullScreen }
        if tutorials.expected != nil { return .leaveTutorial }
        if page == .touchUp, retouchEditing { return retouchEscapeStep }
        if goToTimePresented { return .closeGoToTime }
        if shotVolumePopoverPresented { return .closeShotVolume }
        if frameFinderOpen { return .closeFrameFinder }
        if clipsActive { return .leaveClipSequence }
        if isWorkflowGraphCanvasActive { return .leaveWorkflowGraph }
        if isEditingTextOnCanvas { return .stopEditingText }
        if isCompositeActive, let composite = loadedRecord?.composite {
            if composite.isEditingRegions { return composite.selectedRegionID == nil ? .leaveRegions : .deselectRegion }
            if composite.isEditingFocusRegion { return .leaveFocusRegion }
            if composite.selectedAnnotationID != nil { return .deselectAnnotation }
            if composite.passageMarkStart != nil { return .clearPassageMark }
        }
        if editableLayoutStudio?.selectedPartID != nil { return .deselectLayoutPart }
        if page == .record, loadedRecord?.isLayoutStudioOpen == true { return .leaveLayoutStudio }
        if isComparingMatchReference, viewerReferenceCompareAllowed { return .leaveMatchReference }
        if activeSectionCompare != nil { return .leaveSectionCompare }
        if cinematicFocusOverlayActive { return .stopChoosingFocus }
        if frameFXPreview.isPlayingLoop { return .stopEffectsPreview }
        if page == .touchUp, isPickingDepthFocus { return .stopPickingFocusPoint }
        if page == .looks {
            if colourPickOverlayActive { return .stopPickingColour }
            if depthSession.depthMaskPickLayerID != nil { return .stopPickingDepth }
            if styleBrush.enabled { return hasStickyBrushToCancel ? .cancelObjectBrush : .stopBrushing }
            if clickMaskEditing { return .stopPickingObject }
        }
        if clickMaskOverlayActive, smartMaskSession.hoverPreviewMatte != nil { return .clearMaskPreview }
        if styleHoverPreview != nil || hasPendingStylePreview { return .clearStylePreview }
        if TextPresetHoverPreviewHost.shared.hasActivePreview || TextPresetHoverPreviewHost.shared.scheduler.pending != nil {
            return .clearTextPreview
        }
        if semanticLoaded, semantic.similarAnchor != nil { return .clearSimilar }
        if page == .looks, stylesDrilledMaskID != nil { return .leaveMaskDetails }
        if cullActive { return cull.compareWithBest ? .leaveCompareWithBest : .leaveCull }
        if collectionsActive {
            if collections.viewMode != .grid { return .closeCollectionLarge }
            if collections.isSearchActive { return .clearCollectionSearch }
            return .leaveCollections
        }
        return nil
    }

    func perform(_ step: EscapeStep) {
        switch step {
        case .leaveFullScreen: leavePreviewFullscreen()
        case .leaveTutorial: Task { @MainActor [weak self] in await self?.cancelIsolatedTutorial() }
        case .retouchDiscardDrag, .retouchStopComparing, .retouchCancelSearch, .retouchCancelDust, .retouchDismissDust,
             .retouchDeselect, .leaveRetouch: stepBackInRetouch(step)
        case .closeGoToTime: goToTimePresented = false
        case .closeShotVolume: shotVolumePopoverPresented = false
        case .closeFrameFinder: closeFrameFinder()
        case .leaveWorkflowGraph: _ = exitWorkflowGraphMode()
        case .stopEditingText:
            isEditingTextOnCanvas = false
            requestViewerRedraw()
        case .deselectRegion: loadedRecord?.composite.selectedRegionID = nil
        case .leaveRegions: loadedRecord?.composite.cancelRegionEditing()
        case .leaveFocusRegion: loadedRecord?.composite.cancelFocusRegionEditing()
        case .deselectAnnotation: loadedRecord?.composite.selectAnnotation(nil)
        case .clearPassageMark: loadedRecord?.composite.clearPassageMark()
        case .deselectLayoutPart: editableLayoutStudio?.onSelectPart(nil)
        case .leaveLayoutStudio: loadedRecord?.exitLayoutStudio()
        case .leaveMatchReference: endMatchReferenceComparison()
        case .leaveSectionCompare: clearSectionCompare()
        case .stopChoosingFocus: endChoosingCinematicFocus()
        case .stopEffectsPreview: frameFXPreview.exitLoop(workspace: self)
        case .stopPickingFocusPoint: endPickingDepthFocus()
        case .stopPickingDepth: endPickingDepthMask()
        case .stopPickingColour: endPickingColour()
        case .cancelObjectBrush: _ = cancelStickyBrushIfActive()
        case .stopBrushing: endBrushing()
        case .stopPickingObject: setClickMaskEditing(false)
        case .clearMaskPreview: clearClickHoverPreview()
        case .clearStylePreview: StyleTileHoverController.shared.cancel(in: self)
        case .clearTextPreview: TextPresetHoverPreviewHost.shared.cancel()
        case .clearSimilar: semantic.clearSimilar()
        case .leaveMaskDetails: exitLocalMaskDrillIn()
        case .leaveCompareWithBest: toggleCompareWithBest()
        case .leaveCull: setCullMode(false)
        case .closeCollectionLarge: collections.setViewMode(.grid)
        case .clearCollectionSearch: collections.closeSearch()
        case .leaveCollections: collections.close()
        case .leaveClipSequence: clips.close()
        }
    }

    private static func collectionDirection(for key: String) -> CollectionsController.Direction? {
        switch key {
        case "left": .left
        case "right": .right
        case "up": .up
        case "down": .down
        default: nil
        }
    }

    // MARK: Pages inside a tab

    /// Whether this project shows `tabPage` at the top of its tab.
    func shows(_ tabPage: TabPage) -> Bool {
        let policy = activeTabPolicy
        return switch tabPage {
        case .media: policy.isVisible(.media)
        case .cull: policy.isVisible(.cull)
        case .collections: policy.isVisible(.media) && supportsCollections
        case .look: policy.isVisible(.styles)
        case .touchUp, .frame: policy.isVisible(.picture)
        case .edit: policy.isVisible(.video)
        case .effects: policy.isVisible(.videoEffects)
        case .audio: policy.isVisible(.audio)
        case .capture: policy.isVisible(.recordCapture)
        case .stream: policy.isVisible(.recordStream)
        case .reel: policy.isVisible(.unify)
        case .composite: policy.isVisible(.composite)
        case .batch: policy.isVisible(.batch)
        case .workflows: policy.isVisible(.workflows)
        case .generate, .cloudEdit: policy.isVisible(.generation)
        // A Reel or Composite project exports one thing.
        case .files, .carousel, .sets: policy.isVisible(.export) && ![.reel, .composite].contains(activeProject?.kind)
        case .help: policy.isVisible(.help)
        case .updates: policy.isVisible(.updates)
        }
    }

    /// Why ⌃1, ⌃2 or ⌃3 opens nothing here. Nil: it opens a page.
    func tabPageUnavailableReason(_ action: ShortcutAction) -> String? {
        let pages = TabPage.beside(page.automationName).filter(shows)
        guard pages.count > 1 else { return "This tab has one page" }
        guard let target = TabPage.opened(by: action, from: page.automationName) else { return "This tab has \(pages.count) pages" }
        return pages.contains(target) ? nil : "\(target.title) isn’t part of this project"
    }

    /// Opens a page from the words at the top of the tab, or its key.
    func open(_ tabPage: TabPage) {
        func go(_ destination: Page) {
            if page != destination { page = destination }
            tutorials.perform(.tab(destination))
        }
        func export(_ mode: BatchExportMode) {
            if mode == .exportSet { tutorials.perform(.exportSets) }
            if mode == .carousel { tutorials.perform(.exportCarousel) }
            guard batchExportMode != mode else { return }
            batchExportMode = mode
            if mode == .carousel && effectiveCarouselDeliveryMode == .splitPanorama { ensureValidCarouselSplitSlideCount() }
            persistExportConfigurationChange()
        }
        switch tabPage {
        case .media:
            if collectionsLoaded { collections.close() }
            if clipsLoaded { clips.close() }
            setCullMode(false)
            if page != .media { page = .media }
            tutorials.perform(.tab(.media))
        case .cull:
            if collectionsLoaded { collections.close() }
            if clipsLoaded { clips.close() }
            if page != .media { page = .media }
            setCullMode(true)
            tutorials.perform(.cullEnter)
        case .collections:
            if clipsLoaded { clips.close() }
            collections.open()
        case .look: go(.looks)
        case .touchUp: go(.touchUp)
        case .frame: go(.picture)
        case .edit: go(.video)
        case .effects: go(.videoEffects)
        case .audio: go(.audio)
        case .capture: record.section = .capture
        case .stream: record.section = .stream
        case .reel: composeSection = .unify
        case .composite: openCompositeTab()
        case .batch: go(.batch)
        case .workflows: go(.automation)
        case .generate: generation.selectSection(.generate)
        case .cloudEdit: generation.selectSection(.edit)
        case .files: export(.files)
        case .carousel: export(.carousel)
        case .sets: export(.exportSet)
        case .help: go(.help)
        case .updates: go(.updates)
        }
    }
}
