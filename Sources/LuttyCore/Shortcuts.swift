import Foundation

public enum ShortcutScope: String, Codable, Hashable, Sendable {
    case global, asset, media, browser, picture, crop, retouch, styles, audio, text, batch, export, video, timelineSelection, overlaySelection, momentSelection, generation
    /// The Record tab (plan 82): start and stop a recording and switch its Capture, Composite and Stream subtabs.
    case record
    /// Record › Composite subtab (plan 80): layout switching (`1`–`9`), focus cycling (`n`), and scene cut (`b`).
    case composite

    private var page: Self? {
        switch self {
        case .media, .picture, .styles, .audio, .text, .batch, .export, .generation, .record: self
        case .composite: .record
        case .crop, .retouch: .picture
        case .overlaySelection: .text
        default: nil
        }
    }

    func canOverlap(_ other: Self) -> Bool {
        if self == .browser || other == .browser { return true }
        let outsideComposite: Set<Self> = [
            .asset, .video, .crop, .retouch, .timelineSelection, .overlaySelection, .momentSelection,
        ]
        if self == .composite, outsideComposite.contains(other) { return false }
        if other == .composite, outsideComposite.contains(self) { return false }
        let outsideRetouch: Set<Self> = [.crop, .video, .timelineSelection, .momentSelection]
        if self == .retouch, outsideRetouch.contains(other) { return false }
        if other == .retouch, outsideRetouch.contains(self) { return false }
        let selectionScopes: Set<Self> = [.timelineSelection, .overlaySelection, .momentSelection]
        if self != other, selectionScopes.contains(self), selectionScopes.contains(other) { return false }
        guard let first = page, let second = other.page else { return true }
        return first == second
    }

    fileprivate var newlyOverlapsBrowser: Bool {
        page.map { $0 != .media && $0 != .batch } ?? false
    }
}

public struct ShortcutModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let command = Self(rawValue: 1)
    public static let option = Self(rawValue: 2)
    public static let control = Self(rawValue: 4)
    public static let shift = Self(rawValue: 8)

    public var display: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") +
        (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

public struct ShortcutChord: Codable, Hashable, Sendable {
    public let key: String
    public let modifiers: ShortcutModifiers

    public init(_ key: String, _ modifiers: ShortcutModifiers = []) {
        self.key = key.precomposedStringWithCanonicalMapping.lowercased()
        self.modifiers = modifiers
    }

    private enum CodingKeys: String, CodingKey { case key, modifiers }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try values.decode(String.self, forKey: .key),
                  try values.decode(ShortcutModifiers.self, forKey: .modifiers))
    }

    public var display: String {
        let glyph: String = switch key {
        case "space": "Space"
        case "return": "↩"
        case "tab": "⇥"
        case "escape": "⎋"
        case "delete": "⌫"
        case "forward-delete": "⌦"
        case "left": "←"
        case "right": "→"
        case "up": "↑"
        case "down": "↓"
        case "home": "↖"
        case "end": "↘"
        case "page-up": "⇞"
        case "page-down": "⇟"
        default: key.uppercased()
        }
        return modifiers.display + glyph
    }

    public var isReserved: Bool {
        if key == "tab" { return true }
        if modifiers == .command { return ["a", "c", "v", "x", "h", "m", "q", "w"].contains(key) }
        return modifiers.contains(.command) && modifiers.contains(.option) && key == "escape"
    }

    public var isValid: Bool {
        let named = ["space", "return", "tab", "escape", "delete", "forward-delete", "left", "right",
                     "up", "down", "home", "end", "page-up", "page-down"]
        let functionKey = key.hasPrefix("f") && Int(key.dropFirst()).map { (1...20).contains($0) } == true
        let physical = key.hasPrefix("code-") && UInt16(key.dropFirst(5)).map { $0 < 128 } == true
        let printable = key.count == 1 && key.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        return modifiers.rawValue < 16 && (named.contains(key) || functionKey || physical || printable)
    }
}

public enum ShortcutAction: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case openFolder, importMedia, importStyles, mediaTab, stylesTab, pictureTab, audioTab, textTab, exportTab, unifyTab, batchTab, settingsTab
    /// Plan 96 UX-216 / UX-284: open Settings › On-Device Models (unbound by default).
    case openModels
    /// The desk for a connected camera.
    case openCamera
    /// Plan 57 UX-024: Go to Help (`⌘?`) and Go to Updates (`⌥⌘?`).
    case helpTab, updatesTab
    case previousMedia, nextMedia, extendPreviousMedia, extendNextMedia, openInPicture, focusSearch, findSimilar, selectVisible, clearSelection
    case markPick, markReject, clearMark
    /// Cull mode (plan 51). The single keys and ⌥ chords act only in Cull mode on Media, outside text entry.
    case toggleCullMode, toggleGroupStacks, toggleFaceLoupe, toggleCullOverlay, compareGroupBest, previousInGroup, nextInGroup
    case playPause, stop, previousFrame, nextFrame, slower, faster, shuttleReverse, shuttleForward, fastReverse, fastForward
    case zoomFit, zoomActual, toggleZoom, compareCreative, compareNormalized
    case split, freezeFrame, openSegmentSpeed, resetSegmentSpeed, detectShots, deleteSection, rippleDelete, resetCuts
    case crop, commitCrop, cancelCrop, cropLeft, cropRight, cropUp, cropDown, nudgeLeft, nudgeRight, nudgeUp, nudgeDown
    case retouch, nextRetouchSource, smallerRetouchBrush, largerRetouchBrush
    case retouchSofterBrush, retouchHarderBrush, toggleRetouchAligned, retouchFindDust, nextRetouchTool
    case rotateLeft, rotateRight, flipHorizontal, flipVertical, resetGeometry, autoFrame
    case resetPicture, disableStyle, toggleBrush, undoStroke, moveStyleUp, moveStyleDown
    case addTitle, addText, addWatermark, deleteOverlay
    case quickExport, exportBatch, grabFrame, copyFrame, revealOutput
    case undo, redo, showHistory, resetEdits
    case copyEdits, pasteEdits, pasteEditsSpecial, sameAsPrevious

    public var worksWhileTyping: Bool {
        switch self {
        case .openFolder, .importMedia, .importStyles, .settingsTab, .openModels, .openCamera, .helpTab, .updatesTab,
             .mediaTab, .stylesTab, .pictureTab, .audioTab, .textTab, .exportTab,
             .unifyTab, .batchTab, .generationTab, .automationTab, .workflowsTab, .focusGenerationPrompt, .reviewGeneration, .focusSearch,
             .recordTab, .startRecording:
            true
        default: false
        }
    }
    case generationTab, automationTab, workflowsTab, focusGenerationPrompt, addGenerationReference, reviewGeneration
    case commandPalette, enhance
    case addMoment, findMoments, previousMoment, nextMoment, keepMoment, dismissMoment, keepOnlyMoments
    case cycleMediaSelector, toggleMediaSelector
    case toggleInspector, toggleTimelineLanes
    /// Reset UI (plan 57): the default layout, and later every section collapsed. A layout preference with no
    /// default chord, listed here so the palette, Settings ▸ Keys and the CLI reach it like any other action.
    case resetUI
    /// Plan 82: Go to Record, start or stop a recording, and the Record tab's three subtabs.
    case recordTab, startRecording, recordCaptureTab, recordCompositeTab, recordStreamTab
    /// Plan 80: Record › Composite manual vision-mixer keys (`1`–`9` layouts, `n` next focus, `b` cut scene).
    case compositeLayout1, compositeLayout2, compositeLayout3, compositeLayout4, compositeLayout5
    case compositeLayout6, compositeLayout7, compositeLayout8, compositeLayout9
    case compositeNextFocus, compositeCutScene
    /// Shot Match (plan 31): open the Match reference picker in Styles, and show or hide the viewer's reference comparison.
    case matchToReference, toggleMatchReference
    /// Plan 53 / 94: preview the selected file's unmodified original in Quick Look (`⌘Y`).
    case quickLookOriginal
    /// Instagram safe-zone guides (plan 84): cycle through the view-only safe-zone guide overlays.
    case toggleSafeZoneGuide
    /// Smart Masks (plan 10): toggle preview mask overlay and invert the selected layer's mask.
    case toggleMaskOverlay, invertMask
    /// Object Tracking & Sticky Object Brush (plan 15): find objects, toggle sticky brush mode, and correct an object track.
    case findObjects, toggleStickyBrush, correctObjectTrack
    /// Video stabilisation (plan 41): toggle on-device stabilisation on the current video.
    case toggleStabilisation
    /// Instagram Reel Cover & Profile Grid (plan 86) and Phone Handoff & Post Notes (plan 88).
    case setReelCover, toggleProfileGrid, copyCaption, shareLastExport
    /// Depth Effects (plan 11): pick focus point (`F`) and toggle depth overlay (`D`) in Picture.
    case pickFocusPoint, toggleDepthOverlay
    /// Plan 64: Record, Composite & Stream shared tray & cross-tab round-trip actions.
    case addSelectionToComposite, returnToComposite, switchTrayToTakes
    /// Video Frame Processing (plan 40): 2-second FX preview loop and live/paused FX preview mode toggle.
    case previewFrameEffects, toggleFrameEffectsPreview
    /// Plan 118: Menu Bar Companion quick captures and live microphone mute toggle.
    case quickCaptureLast, quickCaptureDesktop, quickCaptureAllSources, quickCaptureWindow
    case toggleRecordMicrophoneMute

    public var id: Self { self }

    public enum Group: String, CaseIterable, Sendable {
        case navigation = "Navigation"
        case media = "Media"
        case viewer = "Viewer and Playback"
        case timeline = "Timeline"
        case picture = "Picture"
        case styles = "Styles"
        case text = "Text"
        case delivery = "Export and Batch"
        case history = "History"
        case generation = "AI Generation"
        case record = "Record"
    }

    public var group: Group {
        switch self {
        case .openFolder, .importMedia, .importStyles, .mediaTab, .stylesTab, .pictureTab, .audioTab, .textTab, .exportTab, .unifyTab,
             .batchTab, .generationTab, .automationTab, .workflowsTab, .settingsTab, .openModels, .openCamera, .helpTab, .updatesTab, .commandPalette, .toggleInspector,
             .resetUI, .recordTab:
            .navigation
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture, .focusSearch, .findSimilar, .selectVisible,
             .clearSelection, .markPick, .markReject, .clearMark, .enhance, .cycleMediaSelector, .toggleMediaSelector,
             .toggleCullMode, .toggleGroupStacks, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup, .quickLookOriginal:
            .media
        case .playPause, .stop, .previousFrame, .nextFrame, .slower, .faster, .shuttleReverse, .shuttleForward,
             .fastReverse, .fastForward, .zoomFit, .zoomActual, .toggleZoom, .compareCreative, .compareNormalized,
             .toggleSafeZoneGuide, .toggleProfileGrid, .previewFrameEffects:
            .viewer
        case .split, .freezeFrame, .openSegmentSpeed, .resetSegmentSpeed, .detectShots, .deleteSection, .rippleDelete, .resetCuts,
             .addMoment, .findMoments, .previousMoment, .nextMoment, .keepMoment, .dismissMoment, .keepOnlyMoments,
             .toggleTimelineLanes:
            .timeline
        case .crop, .commitCrop, .cancelCrop, .cropLeft, .cropRight, .cropUp, .cropDown,
             .nudgeLeft, .nudgeRight, .nudgeUp, .nudgeDown,
             .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical, .resetGeometry, .autoFrame, .resetPicture,
             .retouch, .nextRetouchSource, .smallerRetouchBrush, .largerRetouchBrush,
             .retouchSofterBrush, .retouchHarderBrush, .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool,
             .toggleStabilisation, .pickFocusPoint, .toggleDepthOverlay, .toggleFrameEffectsPreview:
            .picture
        case .disableStyle, .toggleBrush, .undoStroke, .moveStyleUp, .moveStyleDown, .matchToReference,
             .toggleMatchReference, .toggleMaskOverlay, .invertMask,
             .findObjects, .toggleStickyBrush, .correctObjectTrack:
            .styles
        case .addTitle, .addText, .addWatermark, .deleteOverlay:
            .text
        case .quickExport, .exportBatch, .grabFrame, .copyFrame, .revealOutput,
             .setReelCover, .copyCaption, .shareLastExport:
            .delivery
        case .undo, .redo, .showHistory, .resetEdits, .copyEdits, .pasteEdits, .pasteEditsSpecial, .sameAsPrevious:
            .history
        case .focusGenerationPrompt, .addGenerationReference, .reviewGeneration:
            .generation
        case .startRecording, .recordCaptureTab, .recordCompositeTab, .recordStreamTab,
             .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
             .compositeNextFocus, .compositeCutScene,
             .addSelectionToComposite, .returnToComposite, .switchTrayToTakes,
             .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow,
             .toggleRecordMicrophoneMute:
            .record
        }
    }

    public var title: String {
        switch self {
        case .openFolder: "Open Folder"
        case .importMedia: "Add Media Files"
        case .importStyles: "Import Styles"
        case .mediaTab: "Go to Media"
        case .stylesTab: "Go to Styles"
        case .pictureTab: "Go to Styles › Frame"
        case .audioTab: "Go to Audio"
        case .textTab: "Go to Text"
        case .exportTab: "Go to Export"
        case .unifyTab: "Go to Unify"
        case .batchTab: "Go to Batch"
        case .generationTab: "Go to AI Generation"
        case .automationTab: "Go to Workflows"
        // Workflows and Repeat became one page. Both actions open it so saved shortcut profiles still resolve.
        case .workflowsTab: "Go to Workflows (Alternate)"
        case .settingsTab: "Go to Settings"
        case .openModels: "Open On-Device Models"
        case .openCamera: "Open Camera"
        case .helpTab: "Go to Help"
        case .updatesTab: "Go to Updates"
        case .previousMedia: "Previous Media"
        case .nextMedia: "Next Media"
        case .extendPreviousMedia: "Extend Selection to Previous Media"
        case .extendNextMedia: "Extend Selection to Next Media"
        case .openInPicture: "Open Current File in Picture"
        case .focusSearch: "Focus Search"
        case .findSimilar: "Find Similar Media"
        case .selectVisible: "Select Shown"
        case .clearSelection: "Clear Selection"
        case .markPick: "Mark Pick"
        case .markReject: "Mark Reject"
        case .clearMark: "Clear Mark"
        case .toggleCullMode: "Toggle Cull Mode"
        case .toggleGroupStacks: "Group Burst Stacks"
        case .toggleFaceLoupe: "Toggle Eye Loupe"
        case .toggleCullOverlay: "Toggle Quality Overlay"
        case .compareGroupBest: "Compare with Best in Group"
        case .previousInGroup: "Previous in Burst Group"
        case .nextInGroup: "Next in Burst Group"
        case .playPause: "Play or Pause"
        case .stop: "Stop Playback"
        case .previousFrame: "Previous Frame"
        case .nextFrame: "Next Frame"
        case .slower: "Decrease Playback Speed"
        case .faster: "Increase Playback Speed"
        case .shuttleReverse: "Play in Reverse"
        case .shuttleForward: "Play Forward"
        case .fastReverse: "Shuttle Backward"
        case .fastForward: "Shuttle Forward"
        case .zoomFit: "Zoom to Fit"
        case .zoomActual: "Actual Size"
        case .toggleZoom: "Toggle Zoom"
        case .compareCreative: "Compare Styles"
        case .compareNormalized: "Compare Input"
        case .split: "Split at Playhead"
        case .freezeFrame: "Freeze Frame"
        case .openSegmentSpeed: "Shot Speed"
        case .resetSegmentSpeed: "Reset Shot Speed"
        case .detectShots: "Detect Shots"
        case .deleteSection: "Delete Section"
        case .rippleDelete: "Toggle Ripple Delete"
        case .resetCuts: "Reset Cuts"
        case .crop: "Edit Crop"
        case .retouch: "Toggle Retouch"
        case .nextRetouchSource: "Next Retouch Source"
        case .smallerRetouchBrush: "Decrease Retouch Size"
        case .largerRetouchBrush: "Increase Retouch Size"
        case .retouchSofterBrush: "Decrease Retouch Hardness"
        case .retouchHarderBrush: "Increase Retouch Hardness"
        case .toggleRetouchAligned: "Toggle Retouch Alignment"
        case .retouchFindDust: "Find Dust Spots"
        case .nextRetouchTool: "Next Retouch Tool"
        case .commitCrop: "Apply Crop"
        case .cancelCrop: "Cancel Crop"
        case .cropLeft: "Move Crop Left"
        case .cropRight: "Move Crop Right"
        case .cropUp: "Move Crop Up"
        case .cropDown: "Move Crop Down"
        case .nudgeLeft: "Move Crop Left by 10 Pixels"
        case .nudgeRight: "Move Crop Right by 10 Pixels"
        case .nudgeUp: "Move Crop Up by 10 Pixels"
        case .nudgeDown: "Move Crop Down by 10 Pixels"
        case .rotateLeft: "Rotate Left"
        case .rotateRight: "Rotate Right"
        case .flipHorizontal: "Flip Horizontal"
        case .flipVertical: "Flip Vertical"
        case .resetGeometry: "Reset Geometry"
        case .autoFrame: "Auto Frame"
        case .resetPicture: "Reset Picture Adjustments"
        case .disableStyle: "Disable Selected Style"
        case .toggleBrush: "Toggle Brush"
        case .undoStroke: "Undo Brush Stroke"
        case .moveStyleUp: "Move Style Up"
        case .moveStyleDown: "Move Style Down"
        case .addTitle: "Add Title"
        case .addText: "Add Text"
        case .addWatermark: "Add Watermark"
        case .deleteOverlay: "Delete Selected Overlay"
        case .quickExport: "Quick Export"
        case .exportBatch: "Export Batch"
        case .grabFrame: "Save Frame"
        case .copyFrame: "Copy Frame"
        case .revealOutput: "Reveal Latest Export"
        case .undo: "Undo"
        case .redo: "Redo"
        case .showHistory: "Show History"
        case .resetEdits: "Revert Edits"
        case .copyEdits: "Copy Edits"
        case .pasteEdits: "Paste Edits"
        case .pasteEditsSpecial: "Paste Edits Special"
        case .sameAsPrevious: "Same as Previous"
        case .focusGenerationPrompt: "Focus Generation Prompt"
        case .addGenerationReference: "Add Current File as Reference"
        case .reviewGeneration: "Review Generation Cost"
        case .commandPalette: "Command Palette"
        case .enhance: "Enhance"
        case .addMoment: "Add Moment at Playhead"
        case .findMoments: "Find Moments"
        case .previousMoment: "Previous Moment"
        case .nextMoment: "Next Moment"
        case .keepMoment: "Keep Selected Moment"
        case .dismissMoment: "Dismiss Selected Moment"
        case .keepOnlyMoments: "Keep Only Moments"
        case .cycleMediaSelector: "Cycle Media Selector Size"
        case .toggleMediaSelector: "Hide or Show Media Selector"
        case .toggleInspector: "Hide or Show Inspector"
        case .toggleTimelineLanes: "Hide or Show Timeline Lanes"
        case .resetUI: "Reset UI"
        case .recordTab: "Go to Record"
        case .startRecording: "Start or Stop Recording"
        case .recordCaptureTab: "Show Capture"
        case .recordCompositeTab: "Show Composite"
        case .recordStreamTab: "Show Stream"
        case .compositeLayout1: "Composite Layout 1"
        case .compositeLayout2: "Composite Layout 2"
        case .compositeLayout3: "Composite Layout 3"
        case .compositeLayout4: "Composite Layout 4"
        case .compositeLayout5: "Composite Layout 5"
        case .compositeLayout6: "Composite Layout 6"
        case .compositeLayout7: "Composite Layout 7"
        case .compositeLayout8: "Composite Layout 8"
        case .compositeLayout9: "Composite Layout 9"
        case .compositeNextFocus: "Composite Next Focus"
        case .compositeCutScene: "Composite Cut Scene"
        case .matchToReference: "Match to Reference"
        case .toggleMatchReference: "Toggle Match Reference View"
        case .quickLookOriginal: "Quick Look Original"
        case .toggleSafeZoneGuide: "Cycle Safe-Zone Guide"
        case .toggleMaskOverlay: "Toggle Mask Overlay"
        case .invertMask: "Invert Mask"
        case .findObjects: "Find Objects"
        case .toggleStickyBrush: "Toggle Sticky Object Brush"
        case .correctObjectTrack: "Correct Object Track"
        case .toggleStabilisation: "Toggle Video Stabilisation"
        case .setReelCover: "Set as Reel Cover"
        case .toggleProfileGrid: "Toggle Profile Grid"
        case .copyCaption: "Copy Caption"
        case .shareLastExport: "Share Last Export"
        case .pickFocusPoint: "Pick Focus Point"
        case .toggleDepthOverlay: "Toggle Depth Overlay"
        case .addSelectionToComposite: "Add Selection to Composite"
        case .returnToComposite: "Back to Composite"
        case .switchTrayToTakes: "Show Session Takes in Media Selector"
        case .previewFrameEffects: "Preview Frame Effects (2 s)"
        case .toggleFrameEffectsPreview: "Toggle Live Frame FX"
        case .quickCaptureLast: "Record 'til Stop"
        case .quickCaptureDesktop: "Record Desktop"
        case .quickCaptureAllSources: "Record All Sources"
        case .quickCaptureWindow: "Record Frontmost Window"
        case .toggleRecordMicrophoneMute: "Mute Capture Microphone"
        }
    }

    public var scope: ShortcutScope {
        switch self {
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture,
             .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup:
            .media
        case .selectVisible, .clearSelection, .toggleGroupStacks:
            .browser
        case .markPick, .markReject, .clearMark, .zoomFit, .zoomActual, .toggleZoom, .compareCreative,
             .compareNormalized, .quickExport, .copyEdits, .pasteEdits, .pasteEditsSpecial, .sameAsPrevious, .enhance,
             .matchToReference, .toggleMatchReference, .quickLookOriginal, .copyCaption:
            .asset
        case .playPause, .stop, .previousFrame, .nextFrame, .slower, .faster, .shuttleReverse, .shuttleForward,
             .fastReverse, .fastForward, .split, .freezeFrame, .detectShots, .rippleDelete, .resetCuts, .grabFrame, .copyFrame,
             .addMoment, .findMoments, .previousMoment, .nextMoment, .keepOnlyMoments, .toggleStabilisation, .setReelCover,
             .previewFrameEffects, .toggleFrameEffectsPreview:
            .video
        case .deleteSection, .openSegmentSpeed, .resetSegmentSpeed: .timelineSelection
        case .keepMoment, .dismissMoment: .momentSelection
        case .crop, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical, .resetGeometry, .autoFrame, .resetPicture, .retouch,
             .pickFocusPoint, .toggleDepthOverlay:
            .picture
        case .nextRetouchSource, .smallerRetouchBrush, .largerRetouchBrush,
             .retouchSofterBrush, .retouchHarderBrush, .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool: .retouch
        case .commitCrop, .cancelCrop, .cropLeft, .cropRight, .cropUp, .cropDown, .nudgeLeft,
             .nudgeRight, .nudgeUp, .nudgeDown:
            .crop
        case .disableStyle, .toggleBrush, .undoStroke, .moveStyleUp, .moveStyleDown, .toggleMaskOverlay, .invertMask,
             .findObjects, .toggleStickyBrush, .correctObjectTrack: .styles
        case .addTitle, .addText, .addWatermark: .text
        case .deleteOverlay: .overlaySelection
        case .exportBatch: .batch
        case .focusGenerationPrompt, .addGenerationReference, .reviewGeneration: .generation
        case .startRecording, .recordCaptureTab, .recordStreamTab, .toggleRecordMicrophoneMute: .record
        case .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
             .compositeNextFocus, .compositeCutScene:
            .composite
        case .openFolder, .importMedia, .importStyles, .mediaTab, .stylesTab, .pictureTab, .audioTab, .textTab, .exportTab, .unifyTab,
             .batchTab, .generationTab, .automationTab, .workflowsTab, .settingsTab, .openModels, .openCamera, .helpTab, .updatesTab, .focusSearch, .findSimilar, .revealOutput,
             .undo, .redo, .showHistory, .resetEdits, .commandPalette, .cycleMediaSelector, .toggleMediaSelector,
             .toggleInspector, .toggleTimelineLanes, .resetUI, .recordTab, .recordCompositeTab, .toggleSafeZoneGuide,
             .toggleProfileGrid, .shareLastExport,
             .addSelectionToComposite, .returnToComposite, .switchTrayToTakes,
             .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow:
            .global
        }
    }

    public var holds: Bool { self == .compareCreative || self == .compareNormalized }

    public var repeats: Bool {
        switch self {
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .previousFrame, .nextFrame,
             .previousInGroup, .nextInGroup,
             .cropLeft, .cropRight, .cropUp, .cropDown, .nudgeLeft, .nudgeRight, .nudgeUp, .nudgeDown,
             .smallerRetouchBrush, .largerRetouchBrush, .retouchSofterBrush, .retouchHarderBrush:
            true
        default: false
        }
    }

    public var defaults: [ShortcutChord] {
        defaults(forScheme: ShortcutProfile.currentSchemeVersion)
    }

    /// Factory default chords for a given shortcut scheme version.
    /// - Scheme 1: legacy pre-UX-024 defaults preserved for existing customised profiles.
    /// - Scheme 2 (Plan 57 UX-024): rail-aligned `⌘1`–`⌘9` (Media through Export), `⌘,` Settings,
    ///   `⌘?` Help, header sub-pages (`⌥⌘1` AI Generation, `⌥⌘8` Workflows, `⌥⌘?` Updates), and
    ///   newly assigned high-value defaults.
    public func defaults(forScheme schemeVersion: Int) -> [ShortcutChord] {
        if schemeVersion <= 1 {
            switch self {
            case .audioTab: return [.init("0", .command)]
            case .textTab: return [.init("4", .command)]
            case .exportTab: return [.init("5", .command)]
            case .unifyTab: return [.init("u", [.command, .shift])]
            case .batchTab: return [.init("6", .command)]
            case .generationTab: return [.init("7", .command)]
            case .automationTab: return [.init("8", .command)]
            case .workflowsTab: return [.init("9", .command)]
            case .recordTab: return [.init("r", [.command, .shift])]
            case .helpTab, .updatesTab,
                 .resetEdits, .grabFrame, .copyFrame, .showHistory,
                 .selectVisible, .clearSelection, .openSegmentSpeed, .addText:
                return []
            default:
                break
            }
        }
        return switch self {
        case .openFolder: [.init("o", .command)]
        case .importMedia: [.init("i", [.command, .shift])]
        case .importStyles: [.init("l", .command)]
        // Plan 57 UX-024: rail-order ⌘1–⌘9 (Media through Export), ⌘, Settings, ⌘? Help.
        case .mediaTab: [.init("1", .command)]
        case .stylesTab: [.init("2", .command)]
        case .pictureTab: [.init("3", .command)]
        case .audioTab: [.init("4", .command)]
        case .textTab: [.init("5", .command)]
        case .recordTab: [.init("6", .command)]
        case .unifyTab: [.init("7", .command)]
        case .batchTab: [.init("8", .command)]
        case .exportTab: [.init("9", .command)]
        case .settingsTab: [.init(",", .command)]
        case .helpTab: [.init("?", .command)]
        // Header sub-pages add ⌥ to their parent rail tab.
        case .generationTab: [.init("1", [.command, .option])]
        case .automationTab: [.init("8", [.command, .option])]
        case .updatesTab: [.init("?", [.command, .option])]
        // Legacy decode alias kept so saved profiles resolve cleanly; no factory default in scheme 2.
        case .workflowsTab: []
        case .focusSearch: [.init("f", .command)]
        case .findSimilar: [.init("f", [.command, .shift])]
        case .selectVisible: [.init("a", [.command, .option])]
        case .clearSelection: [.init("a", [.command, .shift])]
        case .openInPicture: [.init("return")]
        case .previousMedia: [.init("left"), .init("up")]
        case .nextMedia: [.init("right"), .init("down")]
        case .extendPreviousMedia: [.init("left", .shift), .init("up", .shift)]
        case .extendNextMedia: [.init("right", .shift), .init("down", .shift)]
        case .markPick: [.init("p")]
        case .markReject: [.init("x")]
        case .clearMark: [.init("u")]
        case .toggleCullMode: [.init("c", .option)]
        case .toggleGroupStacks: [.init("g")]
        case .toggleFaceLoupe: [.init("f")]
        case .toggleCullOverlay: [.init("i")]
        case .compareGroupBest: [.init("space", .option)]
        case .previousInGroup: [.init("left", .option)]
        case .nextInGroup: [.init("right", .option)]
        case .playPause: [.init("space")]
        case .stop: [.init("k")]
        case .previousFrame: [.init(",")]
        case .nextFrame: [.init(".")]
        case .slower: [.init("[")]
        case .faster: [.init("]")]
        case .shuttleReverse: [.init("j")]
        case .shuttleForward: [.init("l")]
        case .fastReverse: [.init("j", .shift)]
        case .fastForward: [.init("l", .shift)]
        case .zoomFit: [.init("1")]
        case .zoomActual: [.init("2")]
        case .toggleZoom: [.init("0")]
        case .compareCreative: [.init("`")]
        case .compareNormalized: [.init("`", .shift)]
        case .split: [.init("b")]
        case .freezeFrame: [.init("f", .shift)]
        case .openSegmentSpeed: [.init("s")]
        case .detectShots: [.init("b", .shift)]
        case .deleteSection, .deleteOverlay, .dismissMoment: [.init("delete"), .init("forward-delete")]
        case .crop: [.init("c")]
        case .retouch: [.init("h")]
        case .nextRetouchSource: [.init("/")]
        case .smallerRetouchBrush: [.init("[")]
        case .largerRetouchBrush: [.init("]")]
        case .retouchSofterBrush: [.init("[", .shift)]
        case .retouchHarderBrush: [.init("]", .shift)]
        case .autoFrame: [.init("c", .shift)]
        case .rotateLeft: [.init("r", .command)]
        case .rotateRight: [.init("r", [.command, .option])]
        case .commitCrop: [.init("return")]
        case .cancelCrop: [.init("escape")]
        case .cropLeft: [.init("left")]
        case .cropRight: [.init("right")]
        case .cropUp: [.init("up")]
        case .cropDown: [.init("down")]
        case .nudgeLeft: [.init("left", .shift)]
        case .nudgeRight: [.init("right", .shift)]
        case .nudgeUp: [.init("up", .shift)]
        case .nudgeDown: [.init("down", .shift)]
        case .addText: [.init("t")]
        case .quickExport: [.init("e", .command)]
        case .grabFrame: [.init("s", [.command, .shift])]
        case .copyFrame: [.init("c", [.command, .option, .shift])]
        case .undo: [.init("z", .command)]
        case .redo: [.init("z", [.command, .shift])]
        case .showHistory: [.init("h", [.command, .shift])]
        case .resetEdits: [.init("r", [.command, .option, .shift])]
        case .copyEdits: [.init("c", [.command, .shift])]
        case .pasteEdits: [.init("v", [.command, .shift])]
        case .pasteEditsSpecial: [.init("v", [.command, .option, .shift])]
        case .sameAsPrevious: [.init("d", .command)]
        case .commandPalette: [.init("k", .command)]
        case .openCamera: [.init("k", [.command, .shift])]
        case .enhance: [.init("e")]
        case .addMoment: [.init("m")]
        case .findMoments: [.init("m", .shift)]
        case .previousMoment: [.init(",", .option)]
        case .nextMoment: [.init(".", .option)]
        case .cycleMediaSelector: [.init("m", [.command, .shift])]
        case .toggleMediaSelector: [.init("m", [.command, .control])]
        case .toggleInspector: [.init("i", [.command, .option])]
        case .toggleTimelineLanes: [.init("l", [.command, .option])]
        // ⌘Return and ⌃1–⌃3 act only while the Record tab is in front.
        case .startRecording: [.init("return", .command)]
        case .quickCaptureLast: [.init("r", [.control, .option])]
        case .recordCaptureTab: [.init("1", .control)]
        case .recordCompositeTab: [.init("2", .control)]
        case .recordStreamTab: [.init("3", .control)]
        case .compositeLayout1: [.init("1")]
        case .compositeLayout2: [.init("2")]
        case .compositeLayout3: [.init("3")]
        case .compositeLayout4: [.init("4")]
        case .compositeLayout5: [.init("5")]
        case .compositeLayout6: [.init("6")]
        case .compositeLayout7: [.init("7")]
        case .compositeLayout8: [.init("8")]
        case .compositeLayout9: [.init("9")]
        case .compositeNextFocus: [.init("n")]
        case .compositeCutScene: [.init("b")]
        case .matchToReference: [.init("m", .option)]
        case .toggleMatchReference: [.init("v", .option)]
        case .quickLookOriginal: [.init("y", .command)]
        case .toggleMaskOverlay: [.init("m", [.option, .shift])]
        case .invertMask: [.init("i", .shift)]
        // Plain K stops playback (`.stop`, `.video`) and B/⇧B split and detect shots, so the
        // brush toggle takes ⇧K in `.styles`: the Lightroom adjustment-brush key, shifted.
        case .toggleBrush: [.init("k", .shift)]
        case .findObjects: [.init("o", [.option, .shift])]
        case .pickFocusPoint: [.init("f")]
        case .toggleDepthOverlay: [.init("d")]
        default: []
        }
    }

    /// Hidden one-release compatibility chords (Plan 57 UX-024): matched only as a fallback on
    /// scheme 2+ when no primary binding claims the chord and the target action has no user
    /// override. Never shown in menus, tooltips, or Settings › Shortcuts, and never blocks user remapping.
    public var compatibilityAliases: [ShortcutChord] {
        switch self {
        case .audioTab: [.init("0", .command)]
        case .recordTab: [.init("r", [.command, .shift])]
        case .unifyTab: [.init("u", [.command, .shift])]
        default: []
        }
    }
}

/// What the media selector's shortcuts and View menu commands do (plan 56). The layout itself is a preference, not
/// an edit: the app stores it in its settings and the CLI in its view state.
extension SelectorSize {
    /// Cycle Media Selector Size: Strip, Rows and Grid in turn. A hidden selector comes back as the strip.
    public var cycled: SelectorSize {
        switch self {
        case .hidden, .grid: .strip
        case .strip: .rows
        case .rows: .grid
        }
    }

    /// Hide or Show Media Selector: a shown selector hides; a hidden one comes back as the strip.
    public var toggledVisibility: SelectorSize { self == .hidden ? .strip : .hidden }
}

public struct ShortcutProfile: Codable, Equatable, Sendable {
    public struct Override: Codable, Equatable, Sendable {
        public let chord: ShortcutChord?
        public init(chord: ShortcutChord?) { self.chord = chord }
    }

    /// Latest factory shortcut scheme version.
    /// - 1: legacy pre-UX-024 defaults.
    /// - 2: rail-aligned tab shortcuts (`⌘1`–`⌘9`, `⌘,`, `⌘?`, `⌥⌘1`, `⌥⌘8`, `⌥⌘?`) and
    ///   newly assigned high-value defaults (Plan 57 UX-024).
    public static let currentSchemeVersion = 2

    public let version: Int
    public let schemeVersion: Int
    public var overrides: [String: Override]

    public var usesCurrentScheme: Bool { schemeVersion == Self.currentSchemeVersion }

    public init(overrides: [String: Override] = [:], schemeVersion: Int = ShortcutProfile.currentSchemeVersion) {
        self.version = 1
        self.schemeVersion = schemeVersion
        self.overrides = overrides
    }

    private enum CodingKeys: String, CodingKey { case version, schemeVersion, overrides }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        overrides = try container.decode([String: Override].self, forKey: .overrides)
        let decodedScheme = try container.decodeIfPresent(Int.self, forKey: .schemeVersion)
        // Legacy profiles saved before `schemeVersion` existed keep scheme 1 whenever the user
        // has any custom override so remapped shortcuts stay completely untouched. Unmodified
        // factory profiles (`overrides.isEmpty` with no saved scheme) receive the latest scheme.
        if let decodedScheme {
            schemeVersion = decodedScheme
        } else {
            schemeVersion = overrides.isEmpty ? Self.currentSchemeVersion : 1
        }
        // These actions were added after editable profiles shipped. Older mappings
        // win when they already use one of the newly introduced defaults.
        for action in [ShortcutAction.importMedia, .workflowsTab, .rotateLeft, .rotateRight, .autoFrame, .unifyTab,
                       .copyEdits, .pasteEdits, .pasteEditsSpecial, .sameAsPrevious, .commandPalette,
                       .addMoment, .findMoments, .previousMoment, .nextMoment, .dismissMoment, .enhance,
                       .retouch, .nextRetouchSource, .smallerRetouchBrush, .largerRetouchBrush,
                       .retouchSofterBrush, .retouchHarderBrush, .toggleRetouchAligned, .retouchFindDust, .nextRetouchTool,
                       .freezeFrame, .detectShots,
                       .cycleMediaSelector, .toggleMediaSelector, .toggleInspector, .toggleTimelineLanes,
                       .markPick, .markReject, .clearMark,
                       .recordTab, .startRecording, .recordCaptureTab, .recordCompositeTab, .recordStreamTab,
                       .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
                       .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
                       .compositeNextFocus, .compositeCutScene,
                       .toggleCullMode, .toggleGroupStacks, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
                       .previousInGroup, .nextInGroup,
                       .matchToReference, .toggleMatchReference, .quickLookOriginal,
                       .toggleMaskOverlay, .invertMask, .toggleBrush,
                       .findObjects, .toggleStickyBrush, .correctObjectTrack,
                       .pickFocusPoint, .toggleDepthOverlay,
                       .generationTab, .automationTab, .helpTab, .updatesTab,
                       .resetEdits, .grabFrame, .copyFrame, .showHistory,
                       .selectVisible, .clearSelection, .openSegmentSpeed, .addText,
                       .findSimilar, .quickCaptureLast, .openCamera]
            where overrides[action.rawValue] == nil {
            if action.defaults(forScheme: schemeVersion).contains(where: { !conflicts(for: $0, assigning: action).isEmpty }) {
                set(nil, for: action)
            }
        }
        // The shared tray expanded these shortcuts to every page. Keep an existing page-specific
        // binding when both actions had been assigned the same chord on separate pages.
        for action in [ShortcutAction.selectVisible, .clearSelection, .toggleGroupStacks] {
            if let chord = overrides[action.rawValue]?.chord,
               conflicts(for: chord, assigning: action).contains(where: { $0.scope.newlyOverlapsBrowser }) {
                set(nil, for: action)
            }
        }
    }

    public func bindings(for action: ShortcutAction) -> [ShortcutChord] {
        guard let override = overrides[action.rawValue] else { return action.defaults(forScheme: schemeVersion) }
        return override.chord.map { [$0] } ?? []
    }

    public mutating func set(_ chord: ShortcutChord?, for action: ShortcutAction) {
        overrides[action.rawValue] = Override(chord: chord)
    }

    public mutating func reset(_ action: ShortcutAction) {
        overrides[action.rawValue] = nil
    }

    public func hasOverrides(in group: ShortcutAction.Group) -> Bool {
        ShortcutAction.allCases.contains { $0.group == group && overrides[$0.rawValue] != nil }
    }

    /// Restores every action in `group` to its factory bindings, disabling any conflicting override outside `group`
    /// so the resulting profile stays conflict-free.
    public mutating func resetGroup(_ group: ShortcutAction.Group) {
        let groupActions = ShortcutAction.allCases.filter { $0.group == group }
        for action in groupActions {
            overrides[action.rawValue] = nil
        }
        for action in groupActions {
            for defaultChord in action.defaults(forScheme: schemeVersion) {
                for conflict in conflicts(for: defaultChord, assigning: action) where conflict.group != group {
                    set(nil, for: conflict)
                }
            }
        }
    }

    public func matching(_ chord: ShortcutChord, in scopes: Set<ShortcutScope>,
                         accepting: (ShortcutAction) -> Bool = { _ in true }) -> ShortcutAction? {
        if let primary = ShortcutAction.allCases.first(where: { action in
            (action.scope == .global || scopes.contains(action.scope))
                && bindings(for: action).contains(chord)
                && accepting(action)
        }) {
            return primary
        }
        guard schemeVersion >= Self.currentSchemeVersion else { return nil }
        return ShortcutAction.allCases.first { action in
            overrides[action.rawValue] == nil
                && (action.scope == .global || scopes.contains(action.scope))
                && action.compatibilityAliases.contains(chord)
                && accepting(action)
        }
    }

    public func conflicts(for chord: ShortcutChord, assigning action: ShortcutAction) -> [ShortcutAction] {
        ShortcutAction.allCases.filter {
            $0 != action && $0.scope.canOverlap(action.scope) && bindings(for: $0).contains(chord)
        }
    }

    public func validationProblems() -> [String] {
        if version != 1 { return ["Unsupported shortcut profile version \(version)."] }
        if !(1...Self.currentSchemeVersion).contains(schemeVersion) {
            return ["Unsupported shortcut scheme version \(schemeVersion)."]
        }
        return overrides.keys.sorted().flatMap { id -> [String] in
            guard let action = ShortcutAction(rawValue: id) else { return ["Unknown shortcut action \(id)."] }
            guard let chord = overrides[id]?.chord else { return [] }
            if !chord.isValid || chord.isReserved { return ["\(action.title) uses a reserved or invalid shortcut."] }
            return conflicts(for: chord, assigning: action).map {
                "\(action.title) conflicts with \($0.title) for \(chord.display)."
            }
        }
    }
}
