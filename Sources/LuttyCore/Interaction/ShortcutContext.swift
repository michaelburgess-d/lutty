import Foundation

/// Pure, value-type workspace state facts that govern keyboard shortcut scope resolution
/// and shortcut/palette availability across both `LuttyApp` and `LuttyCLI`.
public struct ShortcutContext: Equatable, Sendable {
    public var page: String
    public var hasSelection: Bool
    public var isVideo: Bool
    public var isStill: Bool
    public var isNativeVideo: Bool
    public var cropEditing: Bool
    public var retouchEditing: Bool
    public var selectedTimelineSegment: Bool
    /// A cut, transition, effect or keyframe is selected on the timeline, or a title away from the Text tab.
    public var selectedTimelineItem: Bool
    /// False when the timeline and its controls are off screen, so Delete never acts on something hidden.
    public var timelineInView: Bool
    public var selectedTextOverlay: Bool
    public var hasSelectedMoment: Bool
    public var hasSelectedSuggestedMoment: Bool
    public var hasMoments: Bool
    public var momentsRunning: Bool
    public var canKeepOnlyMoments: Bool
    public var unifyHasPlan: Bool
    public var recordCompositeActive: Bool
    public var cullMode: Bool
    public var cullInGroup: Bool
    public var cullCompareWithBest: Bool
    public var cullCanCompareWithBest: Bool
    public var multiPreviewActive: Bool
    public var markTargetsEmpty: Bool
    public var libraryMarksLoaded: Bool
    public var hasShotMatch: Bool
    public var isComparingMatchReference: Bool
    public var viewerReferenceCompareAllowed: Bool
    public var shotMatchRunning: Bool
    public var canEditActiveShotMatch: Bool
    public var hasCaption: Bool
    public var hasLastShareableExport: Bool
    public var recordSection: RecordSection?
    public var recordPhase: RecordPhaseKind?
    public var compositeHasDuration: Bool
    public var recordReviewHasMedia: Bool
    public var hasBatchSelection: Bool
    public var hasCompositeReturnTarget: Bool

    public init(
        page: String = "media",
        hasSelection: Bool = false,
        isVideo: Bool = false,
        isStill: Bool = false,
        isNativeVideo: Bool = false,
        cropEditing: Bool = false,
        retouchEditing: Bool = false,
        selectedTimelineSegment: Bool = false,
        selectedTimelineItem: Bool = false,
        timelineInView: Bool = true,
        selectedTextOverlay: Bool = false,
        hasSelectedMoment: Bool = false,
        hasSelectedSuggestedMoment: Bool = false,
        hasMoments: Bool = false,
        momentsRunning: Bool = false,
        canKeepOnlyMoments: Bool = false,
        unifyHasPlan: Bool = false,
        recordCompositeActive: Bool = false,
        cullMode: Bool = false,
        cullInGroup: Bool = false,
        cullCompareWithBest: Bool = false,
        cullCanCompareWithBest: Bool = false,
        multiPreviewActive: Bool = false,
        markTargetsEmpty: Bool = true,
        libraryMarksLoaded: Bool = true,
        hasShotMatch: Bool = false,
        isComparingMatchReference: Bool = false,
        viewerReferenceCompareAllowed: Bool = false,
        shotMatchRunning: Bool = false,
        canEditActiveShotMatch: Bool = false,
        hasCaption: Bool = false,
        hasLastShareableExport: Bool = false,
        recordSection: RecordSection? = nil,
        recordPhase: RecordPhaseKind? = nil,
        compositeHasDuration: Bool = false,
        recordReviewHasMedia: Bool = false,
        hasBatchSelection: Bool = false,
        hasCompositeReturnTarget: Bool = false
    ) {
        self.page = page
        self.hasSelection = hasSelection
        self.isVideo = isVideo
        self.isStill = isStill
        self.isNativeVideo = isNativeVideo
        self.cropEditing = cropEditing
        self.retouchEditing = retouchEditing
        self.selectedTimelineSegment = selectedTimelineSegment
        self.selectedTimelineItem = selectedTimelineItem
        self.timelineInView = timelineInView
        self.selectedTextOverlay = selectedTextOverlay
        self.hasSelectedMoment = hasSelectedMoment
        self.hasSelectedSuggestedMoment = hasSelectedSuggestedMoment
        self.hasMoments = hasMoments
        self.momentsRunning = momentsRunning
        self.canKeepOnlyMoments = canKeepOnlyMoments
        self.unifyHasPlan = unifyHasPlan
        self.recordCompositeActive = recordCompositeActive
        self.cullMode = cullMode
        self.cullInGroup = cullInGroup
        self.cullCompareWithBest = cullCompareWithBest
        self.cullCanCompareWithBest = cullCanCompareWithBest
        self.multiPreviewActive = multiPreviewActive
        self.markTargetsEmpty = markTargetsEmpty
        self.libraryMarksLoaded = libraryMarksLoaded
        self.hasShotMatch = hasShotMatch
        self.isComparingMatchReference = isComparingMatchReference
        self.viewerReferenceCompareAllowed = viewerReferenceCompareAllowed
        self.shotMatchRunning = shotMatchRunning
        self.canEditActiveShotMatch = canEditActiveShotMatch
        self.hasCaption = hasCaption
        self.hasLastShareableExport = hasLastShareableExport
        self.recordSection = recordSection
        self.recordPhase = recordPhase
        self.compositeHasDuration = compositeHasDuration
        self.recordReviewHasMedia = recordReviewHasMedia
        self.hasBatchSelection = hasBatchSelection
        self.hasCompositeReturnTarget = hasCompositeReturnTarget
    }

    /// Canonical tab shortcut-to-page mapping shared by the app, CLI, and command palette.
    public static let shortcutPages: [ShortcutAction: String] = [
        .mediaTab: "media",
        .stylesTab: "looks",
        .pictureTab: "picture",
        .audioTab: "audio",
        .textTab: "text",
        .recordTab: "record",
        .unifyTab: "unify",
        .batchTab: "batch",
        .exportTab: "export",
        .settingsTab: "settings",
        .helpTab: "help",
        .generationTab: "generation",
        .automationTab: "automation",
        .updatesTab: "updates",
        .videoTab: "video",
        .workflowsTab: "automation",
    ]

    /// Deterministic rail-order list of tab shortcuts (excluding the alternate `.workflowsTab` alias;
    /// `help` and `updates` are currently appended with extra palette keywords in `PaletteCatalog`).
    public static let canonicalTabShortcuts: [(action: ShortcutAction, page: String)] = [
        (.mediaTab, "media"),
        (.stylesTab, "looks"),
        (.pictureTab, "picture"),
        (.videoTab, "video"),
        (.audioTab, "audio"),
        (.textTab, "text"),
        (.recordTab, "record"),
        (.unifyTab, "unify"),
        (.batchTab, "batch"),
        (.exportTab, "export"),
        (.generationTab, "generation"),
        (.automationTab, "automation"),
        (.settingsTab, "settings"),
    ]

    /// Editing tabs (plus Batch) that carry `.asset` when media is selected.
    public static let editingTabPages: Set<String> = [
        "media", "looks", "touchup", "picture", "audio", "text", "export", "batch",
    ]

    /// Cull mode shortcuts (plan 51).
    public static let cullShortcutActions: Set<ShortcutAction> = [
        .toggleCullMode, .toggleGroupStacks, .toggleFaceLoupe, .toggleCullOverlay,
        .compareGroupBest, .previousInGroup, .nextInGroup,
        .cullPicks, .cullReview, .cullAll, .toggleFiveStars, .closeLook,
    ]

    /// Deterministic order for transport shortcut resolution across `.clip`, `.storyboard`, `.composite`, and `.recordReview`.
    public static let orderedTransportActions: [ShortcutAction] = [
        .playPause, .stop, .previousFrame, .nextFrame,
        .slower, .faster, .shuttleReverse, .shuttleForward,
        .fastReverse, .fastForward,
    ]

    /// Transport actions routed uniformly across `.clip`, `.storyboard`, `.composite`, `.recordReview`, and `.none`.
    public static let transportActions: Set<ShortcutAction> = Set(orderedTransportActions)

    /// Timeline view controls, which also work on a planned reel's storyboard.
    public static let timelineViewActions: Set<ShortcutAction> = [
        .toggleSnapping, .timelineZoomIn, .timelineZoomOut, .timelineFit,
    ]

    /// Non-transport `.video` editing actions disallowed during `Record › Capture › Review`.
    public static let recordReviewDisallowedVideoActions: Set<ShortcutAction> = [
        .split, .freezeFrame, .openSegmentSpeed, .resetSegmentSpeed,
        .detectShots, .deleteSection, .rippleDelete, .resetCuts,
        .addMoment, .findMoments, .previousMoment, .nextMoment,
        .keepMoment, .dismissMoment, .keepOnlyMoments,
        .toggleStabilisation, .setReelCover,
        .grabFrame, .copyFrame,
        .goToStart, .goToEnd, .previousEdit, .nextEdit, .backTenFrames, .forwardTenFrames,
        .trimStartToPlayhead, .trimEndToPlayhead,
        .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater,
        .toggleSnapping, .timelineZoomIn, .timelineZoomOut, .timelineFit,
    ]

    /// Resolved tray transport for the current page, media, Record subtab, and Capture phase.
    public var activeTrayTransport: TrayTransport {
        WorkspaceSurface.resolved(page: page).transport(
            video: isVideo,
            page: page,
            recordSection: recordCompositeActive ? .composite : recordSection,
            recordPhase: recordPhase
        )
    }

    /// Cull mode is on and Media is showing it.
    public var cullActive: Bool { page == "media" && cullMode }

    /// Canonical active shortcut scopes for the current workspace state.
    /// Shared by `WorkspaceShortcuts.swift` and `UIActions.swift`.
    public func activeScopes() -> Set<ShortcutScope> {
        var scopes: Set<ShortcutScope> = [.global, .browser]
        switch page {
        case "unify":
            if activeTrayTransport == .composite {
                scopes.insert(.composite)
            } else if unifyHasPlan {
                // Transport shortcuts (Space, J/K/L, ,/., [/]) route to Unify; non-transport video actions are refused below.
                scopes.formUnion([.video, .videoArrows])
            }
            return scopes
        case "generation":
            scopes.insert(.generation)
            if isVideo { scopes.formUnion([.video, .videoArrows]) }
            return scopes
        case "record":
            scopes.insert(.record)
            switch activeTrayTransport {
            case .composite:
                scopes.insert(.composite)
            case .recordReview:
                if recordReviewHasMedia { scopes.formUnion([.video, .videoArrows]) }
            case .none, .clip, .storyboard:
                break
            }
            return scopes
        case "automation", "settings", "help", "updates":
            if isVideo { scopes.formUnion([.video, .videoArrows]) }
            return scopes
        case "media":
            scopes.insert(.media)
            if cullMode { scopes.insert(.cull) }
        case "looks":
            scopes.insert(.styles)
        case "picture", "touchup":
            scopes.insert(.picture)
        case "video", "video-effects":
            break
        case "audio":
            scopes.insert(.audio)
        case "text":
            scopes.insert(.text)
        case "export":
            scopes.insert(.export)
        case "batch":
            scopes.insert(.batch)
        default:
            if let tabScope = ShortcutScope(rawValue: page) { scopes.insert(tabScope) }
        }
        if hasSelection { scopes.insert(.asset) }
        if retouchEditing {
            scopes.insert(.retouch)
            return scopes
        }
        if cropEditing { scopes.insert(.crop) }
        if isVideo {
            scopes.insert(.video)
            if page != "media", !cropEditing { scopes.insert(.videoArrows) }
            // On the Text tab a selected title belongs to the overlay commands, so Delete has one target.
            if timelineInView, selectedTextOverlay ? page != "text" : selectedTimelineSegment || selectedTimelineItem {
                scopes.insert(.timelineSelection)
            }
        }
        if page == "text" && selectedTextOverlay { scopes.insert(.overlaySelection) }
        if hasSelectedMoment { scopes.insert(.momentSelection) }
        return scopes
    }

    public var enhanceUnavailableReason: String? {
        guard hasSelection else { return "Select media first" }
        guard WorkspaceSurface.stagePages.contains(page) else {
            return "Open Media, Styles, Picture, Audio, Text or Export"
        }
        return nil
    }

    public var markUnavailableReason: String? {
        guard libraryMarksLoaded else { return "Loading library…" }
        guard page == "media" || page == "batch" else {
            return "Only on the Media or Batch tab"
        }
        guard !markTargetsEmpty else { return "Select media first" }
        return nil
    }

    public var shotDetectionUnavailableReason: String? {
        isNativeVideo ? nil : "Needs a native video clip"
    }

    public func canPerformCullShortcut(_ action: ShortcutAction) -> Bool {
        switch action {
        case .toggleCullMode: page == "media"
        case .toggleGroupStacks, .toggleCullOverlay, .cullPicks, .cullReview, .cullAll: cullActive
        case .toggleFaceLoupe: cullActive && hasSelection
        case .toggleFiveStars: cullActive && markUnavailableReason == nil
        case .closeLook: cullActive && hasSelection && !multiPreviewActive
        case .compareGroupBest: cullActive && (cullCompareWithBest || cullCanCompareWithBest)
        case .previousInGroup, .nextInGroup: cullActive && cullInGroup
        default: false
        }
    }

    public func cullShortcutUnavailableReason(_ action: ShortcutAction) -> String {
        guard page == "media" else { return "Only on the Media tab" }
        guard cullMode else { return "Only in Cull mode" }
        return switch action {
        case .compareGroupBest:
            if multiPreviewActive {
                "Only in single preview"
            } else {
                !cullInGroup ? "Needs a picture in a burst" : "Already the best of its burst"
            }
        case .previousInGroup, .nextInGroup: "Needs a picture in a burst"
        case .toggleFiveStars: markUnavailableReason ?? "Needs selected media"
        case .closeLook where multiPreviewActive: "Only in single preview"
        default: "Needs selected media"
        }
    }

    /// Whether the headless CLI interaction runner should accept `action` in the current context.
    public func canPerformHeadlessShortcut(_ action: ShortcutAction) -> Bool {
        if action == .toggleTimelineLanes {
            return activeTrayTransport.supportsLanes
        }
        if Self.transportActions.contains(action) {
            switch activeTrayTransport {
            case .none:
                return false
            case .storyboard:
                return unifyHasPlan
            case .composite:
                return compositeHasDuration
            case .recordReview:
                return recordReviewHasMedia
            case .clip:
                return activeScopes().contains(.video)
            }
        }
        if page == "record", activeTrayTransport == .recordReview,
           Self.recordReviewDisallowedVideoActions.contains(action) {
            return false
        }
        if page == "unify", action.scope == .video || action.scope == .videoArrows {
            return (Self.transportActions.contains(action) || Self.timelineViewActions.contains(action)) && unifyHasPlan
        }
        if ShortcutAction.clipTimelineActions.contains(action) || Self.timelineViewActions.contains(action) {
            return isVideo
        }
        if action == .addSelectionToComposite { return hasBatchSelection }
        if action == .returnToComposite { return hasCompositeReturnTarget && !recordCompositeActive }
        if action == .switchTrayToTakes { return recordCompositeActive }
        if action == .enhance { return enhanceUnavailableReason == nil }
        if action == .detectShots { return shotDetectionUnavailableReason == nil }
        if action == .markPick || action == .markReject || action == .clearMark {
            return markUnavailableReason == nil
        }
        if Self.cullShortcutActions.contains(action) {
            return canPerformCullShortcut(action)
        }
        if action == .matchToReference { return hasSelection }
        if action == .toggleMatchReference { return isComparingMatchReference || hasShotMatch }
        if action == .setReelCover { return isVideo && hasSelection }
        return true
    }

    /// Why a shortcut action is unavailable in the headless CLI command palette. `nil` means available.
    public func headlessPaletteUnavailableReason(for action: ShortcutAction) -> String? {
        if Self.shortcutPages[action] != nil { return nil }
        if action.holds { return action == .closeLook ? "Hold the shortcut to look closely" : "Hold the shortcut to compare" }
        if Self.cullShortcutActions.contains(action) {
            return canPerformCullShortcut(action) ? nil : cullShortcutUnavailableReason(action)
        }
        let scopes = activeScopes()
        if action == .toggleTimelineLanes {
            guard !activeTrayTransport.supportsLanes else { return nil }
            if page == "record" {
                return recordSection == .stream
                    ? "Not used while streaming."
                    : "Not used while setting up Capture."
            }
            return "Needs a video clip, Reel, Review, or Composite"
        }
        if Self.transportActions.contains(action) {
            switch activeTrayTransport {
            case .none:
                return "Only available while previewing media, Review, or Composite"
            case .storyboard:
                guard unifyHasPlan else {
                    return "Needs a planned reel"
                }
                return (action == .playPause || action == .stop) ? nil : "Available in the app"
            case .composite:
                guard compositeHasDuration else {
                    return "Only available while previewing media, Review, or Composite"
                }
                return (action == .playPause || action == .stop) ? nil : "Available in the app"
            case .recordReview:
                guard recordReviewHasMedia else {
                    return "Only available while previewing media, Review, or Composite"
                }
                return (action == .playPause || action == .stop) ? nil : "Available in the app"
            case .clip:
                guard scopes.contains(.video) else {
                    return "Select a video in an editing tab"
                }
                return (action == .playPause || action == .stop) ? nil : "Available in the app"
            }
        }
        if page == "record", activeTrayTransport == .recordReview,
           Self.recordReviewDisallowedVideoActions.contains(action) {
            return "Select a video in an editing tab"
        }
        if action == .deleteSection, !scopes.contains(.timelineSelection) {
            return "Needs a shot, cut, title or effect selected on the timeline"
        }
        if Self.timelineViewActions.contains(action) { return "Available in the app" }
        if ShortcutAction.clipTimelineActions.contains(action) {
            guard canPerformHeadlessShortcut(action) else { return "Select a video in an editing tab" }
            switch action {
            // These move an edge of the shot selected on the app's timeline. `timeline trim` names the shot instead.
            case .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater: return "Available in the app"
            default: return nil
            }
        }
        if !scopes.contains(action.scope) {
            if page == "unify", action.scope == .video {
                return "Select a video in an editing tab"
            }
            // `.asset` is strictly omitted from `activeScopes()` when `!hasSelection`.
            // On editing tabs, return the specific selection-required reasons for headless palette rows.
            if action.scope == .asset, !hasSelection, Self.editingTabPages.contains(page) {
                switch action {
                case .enhance: return enhanceUnavailableReason
                case .markPick, .markReject, .clearMark: return markUnavailableReason
                case .matchToReference: return "Select media first"
                case .toggleMatchReference: return "Apply a Shot Match first"
                case .copyCaption: return "Add a caption first"
                default: return "Available in the app"
                }
            }
            if action == .setReelCover { return "Select a video first" }
            return action.scope == .video
                ? "Select a video in an editing tab"
                : "Open the relevant tab or select its target"
        }
        if page == "unify", action.scope == .video {
            return Self.transportActions.contains(action) ? nil : "Select a video in an editing tab"
        }
        switch action {
        case .addSelectionToComposite:
            return hasBatchSelection ? nil : "Select media first"
        case .returnToComposite:
            return (hasCompositeReturnTarget && !recordCompositeActive) ? nil : "Open a Composite source in the editor first"
        case .switchTrayToTakes:
            return recordCompositeActive ? nil : "Only in Composite"
        case .enhance:
            return enhanceUnavailableReason
        case .freezeFrame:
            return isVideo ? nil : "Select a video in an editing tab"
        case .openSegmentSpeed:
            return "Available in the app"
        case .resetSegmentSpeed:
            return selectedTimelineSegment ? nil : "Needs a selected shot on the timeline"
        case .detectShots:
            return shotDetectionUnavailableReason
        case .markPick, .markReject, .clearMark:
            return markUnavailableReason
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture,
             .autoFrame, .resetEdits,
             .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical, .resetGeometry,
             .pickFocusPoint, .toggleDepthOverlay:
            return hasSelection ? nil : "Select media first"
        case .selectVisible, .clearSelection, .playPause, .stop, .split, .commitCrop, .cancelCrop,
             .undo, .redo, .showHistory, .addMoment, .dismissMoment, .toggleStabilisation,
             .cycleMediaSelector, .toggleMediaSelector, .toggleInspector, .resetUI,
             .toggleProfileGrid, .openModels, .expandPreview, .resetCuts,
             .zoomFit, .zoomActual, .toggleZoom:
            return nil
        case .fullScreenPreview:
            return hasSelection ? nil : "Select media first"
        case .setReelCover:
            return (isVideo && hasSelection) ? nil : "Select a video first"
        case .copyCaption:
            return (hasSelection && hasCaption) ? nil : "Add a caption first"
        case .matchToReference:
            return hasSelection ? nil : "Select media first"
        case .toggleMatchReference:
            return hasShotMatch ? nil : "Apply a Shot Match first"
        case .previousMoment, .nextMoment:
            return hasMoments ? nil : "Needs a clip with moments"
        case .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow,
             .toggleRecordMicrophoneMute:
            return "Available in the app"
        default:
            return "Available in the app"
        }
    }

    /// Pure decision for context-determined actions in `LuttyApp`.
    /// Returns `nil` for actions that require live AppKit/workspace runtime checks
    /// (`editHistory`, `exportJobs`, `generation.canReview`, `record.canToggleRecording`,
    /// `retouch`, `styleLayers`, `focusSearch`, `toggleGroupStacks` version stacks, etc.).
    public func canPerformAppShortcut(_ action: ShortcutAction) -> Bool? {
        if Self.transportActions.contains(action) {
            switch activeTrayTransport {
            case .none:
                return false
            case .storyboard:
                return unifyHasPlan ? nil : false
            case .composite:
                return nil
            case .recordReview:
                return nil
            case .clip:
                return activeScopes().contains(.video)
            }
        }
        if page == "record", activeTrayTransport == .recordReview,
           Self.recordReviewDisallowedVideoActions.contains(action) {
            return false
        }
        if page == "unify", action.scope == .video || action.scope == .videoArrows {
            return Self.transportActions.contains(action) || Self.timelineViewActions.contains(action)
                ? (unifyHasPlan ? nil : false) : false
        }
        return switch action {
        case .toggleTimelineLanes:
            activeTrayTransport.supportsLanes
        case .addSelectionToComposite:
            hasBatchSelection
        case .returnToComposite:
            hasCompositeReturnTarget && !recordCompositeActive
        case .switchTrayToTakes:
            recordCompositeActive
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture:
            page == "media" && hasSelection
        case .markPick, .markReject, .clearMark:
            markUnavailableReason == nil
        case .findMoments:
            isVideo && !momentsRunning
        case .goToStart, .goToEnd, .previousEdit, .nextEdit, .backTenFrames, .forwardTenFrames:
            isVideo && hasSelection
        case .previousMoment, .nextMoment:
            hasMoments
        case .keepMoment:
            hasSelectedSuggestedMoment
        case .dismissMoment:
            hasSelectedMoment
        case .keepOnlyMoments:
            canKeepOnlyMoments
        case .addTitle, .addText, .addWatermark, .crop, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical,
             .resetGeometry, .autoFrame, .resetPicture, .resetEdits, .quickLookOriginal,
             .pickFocusPoint, .toggleDepthOverlay, .findSimilar:
            hasSelection
        case .toggleStabilisation, .previewFrameEffects, .toggleFrameEffectsPreview:
            isVideo && hasSelection
        case .addGenerationReference:
            hasSelection && isStill
        case .enhance:
            enhanceUnavailableReason == nil ? nil : false
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup, .cullPicks, .cullReview, .cullAll, .toggleFiveStars, .closeLook:
            canPerformCullShortcut(action)
        case .matchToReference:
            hasSelection && canEditActiveShotMatch && !shotMatchRunning
        case .toggleMatchReference:
            isComparingMatchReference || (viewerReferenceCompareAllowed && !shotMatchRunning && hasShotMatch)
        case .setReelCover:
            isVideo && hasSelection
        case .copyCaption:
            hasSelection && hasCaption
        case .shareLastExport:
            hasLastShareableExport
        case .deleteSection:
            timelineInView ? nil : false
        case .focusSearch, .freezeFrame, .openSegmentSpeed, .resetSegmentSpeed, .detectShots, .addMoment,
             .disableStyle, .toggleBrush, .undoStroke, .moveStyleUp, .moveStyleDown,
             .toggleMaskOverlay, .invertMask,
             .findObjects, .toggleStickyBrush, .correctObjectTrack,
             .undo, .redo, .revealOutput, .reviewGeneration,
             .copyEdits, .pasteEdits, .pasteEditsSpecial, .sameAsPrevious,
             .retouch, .nextRetouchSource, .smallerRetouchBrush, .largerRetouchBrush,
             .retouchSofterBrush, .retouchHarderBrush, .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool,
             .startRecording,
             .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow,
             .toggleRecordMicrophoneMute,
             .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
             .compositeNextFocus, .compositeCutScene,
             .toggleGroupStacks,
             .trimStartToPlayhead, .trimEndToPlayhead,
             .trimStartEarlier, .trimStartLater, .trimEndEarlier, .trimEndLater,
             .toggleSnapping, .timelineZoomIn, .timelineZoomOut, .timelineFit,
             .newProject, .openProject, .saveProject, .saveProjectAs, .closeProject, .projectSettings, .fullScreenPreview:
            nil
        case .openFolder, .importMedia, .importStyles,
             .mediaTab, .stylesTab, .pictureTab, .audioTab, .textTab, .exportTab, .unifyTab, .batchTab,
             .settingsTab, .openModels, .openCamera, .styleAndSend, .helpTab, .updatesTab, .generationTab, .automationTab, .workflowsTab,
             .recordTab, .recordCaptureTab, .recordCompositeTab, .recordStreamTab,
             .selectVisible, .clearSelection,
             .playPause, .stop, .previousFrame, .nextFrame, .slower, .faster,
             .shuttleReverse, .shuttleForward, .fastReverse, .fastForward,
             .zoomFit, .zoomActual, .toggleZoom, .compareCreative, .compareNormalized,
             .split, .rippleDelete, .resetCuts,
             .commitCrop, .cancelCrop,
             .cropLeft, .cropRight, .cropUp, .cropDown,
             .nudgeLeft, .nudgeRight, .nudgeUp, .nudgeDown,
             .deleteOverlay,
             .quickExport, .exportBatch, .grabFrame, .copyFrame,
             .showHistory, .focusGenerationPrompt, .commandPalette,
             .cycleMediaSelector, .toggleMediaSelector, .toggleInspector, .resetUI,
             .toggleSafeZoneGuide, .toggleProfileGrid,
             .videoTab, .expandPreview:
            true
        }
    }
}
