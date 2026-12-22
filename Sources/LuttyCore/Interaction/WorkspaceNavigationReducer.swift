import CoreGraphics
import Foundation

/// Three-state toggle input shared by fullscreen, cull mode, and status-bar tray actions.
public enum ToggleChoice: String, Equatable, Sendable {
    case on, off, toggle

    public func resolved(current: Bool) -> Bool {
        self == .on || (self == .toggle && !current)
    }
}

/// A Multi preview page target: a one-based page number, or the next or previous page.
public enum MultiPageStep: Equatable, Sendable {
    case number(Int)
    case next
    case previous
}

/// Validation errors thrown by pure navigation transitions.
public enum WorkspaceNavigationError: Error, Equatable, Sendable {
    case selectMediaBeforeFullscreen
    case selectMediaBeforeMatchPicker

    public var message: String {
        switch self {
        case .selectMediaBeforeFullscreen:
            "Select media before opening full-screen preview."
        case .selectMediaBeforeMatchPicker:
            "Select media before opening the Match picker."
        }
    }
}

/// Tab navigation classification used for Inspector auto-reveal (`UX-289`).
public enum WorkspaceTabKind: String, Codable, CaseIterable, Sendable {
    /// Preview tabs (Media, Styles, Picture, Audio, Text, Export, Record, Batch, Unify, AI Generation,
    /// Workflows, Help, Updates) preserve a hidden Inspector on arrival.
    case preview
    /// Inspector-only tabs (currently Settings) automatically reveal a hidden Inspector on arrival and
    /// restore the previous hidden state when leaving for a preview tab.
    case inspectorOnly
}

/// Pure Inspector visibility transition computed when navigating between pages (`UX-289`).
public struct InspectorRevealTransition: Equatable, Sendable {
    /// Effective Inspector visibility after navigation completes.
    public let inspectorShown: Bool
    /// Updated temporary auto-reveal flag to hold until departure or an explicit Inspector change.
    public let inspectorAutoRevealed: Bool
    /// Whether `inspectorShown` changed from its pre-navigation value.
    public let inspectorChanged: Bool

    public init(inspectorShown: Bool, inspectorAutoRevealed: Bool, inspectorChanged: Bool) {
        self.inspectorShown = inspectorShown
        self.inspectorAutoRevealed = inspectorAutoRevealed
        self.inspectorChanged = inspectorChanged
    }
}

/// Pure, value-type UI navigation, layout, selection, draft, mode, and status-tray state.
public struct WorkspaceNavigationState: Equatable, Sendable {
    public var page: String
    public var previewMode: PreviewMode?
    public var layout: LayoutPreferences
    public var previewGallery: PreviewGallery?
    public var multiPage: Int?
    public var currentFile: String?
    public var selectedFiles: [String]
    public var selectionAnchor: String?
    public var playing: Bool
    public var compare: String?
    public var previewLook: String?
    public var cropDraft: CGRect?
    public var geometryDraft: PictureGeometry?
    public var draftFile: String?
    public var matchPickerFile: String?
    public var matchReferenceFile: String?
    public var cullMode: Bool
    public var cullCompareWithBest: Bool
    public var historyTrayOpen: Bool
    public var jobsTrayOpen: Bool
    public var recordSection: RecordSection?
    public var recordPhase: RecordPhaseKind?
    /// Whether the Inspector was hidden before arriving on an inspector-only tab (e.g. Settings) and
    /// temporarily auto-revealed (`UX-289`). Cleared on departure, explicit Inspector toggle, or `resetLayout()`.
    public var inspectorAutoRevealed: Bool
    /// Optional explicit per-visit lanes override while on a surface whose lanes start hidden (`UX-020`).
    /// Cleared on tab switches and `resetLayout()`.
    public var surfaceLanesOverride: Bool?
    /// What Expand Preview hid, for putting it back.
    public var previewExpansion: PreviewExpansion?
    /// What Expand Preview hides, from the person's setting.
    public var expandPreviewHides: ExpandPreviewChoice

    public init(
        page: String = "media",
        previewMode: PreviewMode? = nil,
        layout: LayoutPreferences = .defaults,
        previewGallery: PreviewGallery? = nil,
        multiPage: Int? = nil,
        currentFile: String? = nil,
        selectedFiles: [String] = [],
        selectionAnchor: String? = nil,
        playing: Bool = false,
        compare: String? = nil,
        previewLook: String? = nil,
        cropDraft: CGRect? = nil,
        geometryDraft: PictureGeometry? = nil,
        draftFile: String? = nil,
        matchPickerFile: String? = nil,
        matchReferenceFile: String? = nil,
        cullMode: Bool = false,
        cullCompareWithBest: Bool = false,
        historyTrayOpen: Bool = false,
        jobsTrayOpen: Bool = false,
        recordSection: RecordSection? = nil,
        recordPhase: RecordPhaseKind? = nil,
        inspectorAutoRevealed: Bool = false,
        surfaceLanesOverride: Bool? = nil,
        previewExpansion: PreviewExpansion? = nil,
        expandPreviewHides: ExpandPreviewChoice = .standard
    ) {
        self.page = page
        self.previewMode = previewMode
        self.layout = layout
        self.previewGallery = previewGallery
        self.multiPage = multiPage
        self.currentFile = currentFile
        self.selectedFiles = selectedFiles
        self.selectionAnchor = selectionAnchor
        self.playing = playing
        self.compare = compare
        self.previewLook = previewLook
        self.cropDraft = cropDraft
        self.geometryDraft = geometryDraft
        self.draftFile = draftFile
        self.matchPickerFile = matchPickerFile
        self.matchReferenceFile = matchReferenceFile
        self.cullMode = cullMode
        self.cullCompareWithBest = cullCompareWithBest
        self.historyTrayOpen = historyTrayOpen
        self.jobsTrayOpen = jobsTrayOpen
        self.recordSection = recordSection
        self.recordPhase = recordPhase
        self.inspectorAutoRevealed = inspectorAutoRevealed
        self.surfaceLanesOverride = surfaceLanesOverride
        self.previewExpansion = previewExpansion
        self.expandPreviewHides = expandPreviewHides
    }

    /// Active Undo/Redo history document for the current page, Record subtab, and Capture phase.
    public var historyDocument: HistoryDocument {
        WorkspaceSurface.historyDocument(
            page: page,
            recordSection: recordSection,
            recordPhase: recordPhase
        )
    }

    /// Navigation kind (`.preview` vs `.inspectorOnly`) for the active page (`UX-289`).
    public var tabKind: WorkspaceTabKind {
        WorkspaceNavigationReducer.tabKind(for: page)
    }

    /// Whether the active page is inspector-only while the Inspector is explicitly hidden, so the app
    /// should render its interactive recovery line instead of an empty canvas (`UX-289`).
    public var showsInspectorOnlyEmptyState: Bool {
        tabKind == .inspectorOnly && !layout.inspector
    }

    /// Effective lanes visibility for the active page, accounting for per-surface starting state on
    /// Settings and Help without mutating `layout.lanes` (`UX-020`).
    public var effectiveLanes: Bool {
        WorkspaceSurface.effectiveLanes(
            for: page,
            storedLanes: layout.lanes,
            lanesOverride: surfaceLanesOverride
        )
    }

    public mutating func navigate(to destination: String) {
        guard page != destination else { return }
        previewMode = nil
        surfaceLanesOverride = nil
        let transition = WorkspaceNavigationReducer.inspectorTransition(
            from: page,
            to: destination,
            inspectorShown: layout.inspector,
            inspectorAutoRevealed: inspectorAutoRevealed
        )
        layout.inspector = transition.inspectorShown
        inspectorAutoRevealed = transition.inspectorAutoRevealed
        page = destination
    }

    public mutating func setFullscreen(_ show: Bool) {
        if show && !WorkspaceSurface.stagePages.contains(page) { navigate(to: "media") }
        previewMode = show ? .fullscreen : nil
    }

    public mutating func updateLayout(_ change: (inout LayoutPreferences) -> Void) {
        let previousInspector = layout.inspector
        let previousLanes = layout.lanes
        var next = layout.normalized()
        change(&next)
        next = next.normalized()
        layout = next
        if next.inspector != previousInspector {
            inspectorAutoRevealed = false
        }
        if next.lanes != previousLanes {
            surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: page) ? next.lanes : nil
        }
        if let gallery = next.selector.gallery { previewGallery = gallery }
        if previewExpansion?.isRestored(in: next) == true { previewExpansion = nil }
    }

    public mutating func toggleExpandedPreview() {
        inspectorAutoRevealed = false
        var saved = previewExpansion
        let hides = expandPreviewHides
        updateLayout { saved = $0.togglePreviewExpansion(saved: saved, hiding: hides) }
        previewExpansion = saved
        surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: page) ? layout.lanes : nil
    }

    public mutating func resetLayout() {
        previewExpansion = nil
        layout = .defaults
        previewGallery = nil
        multiPage = nil
        inspectorAutoRevealed = false
        surfaceLanesOverride = nil
    }
}

/// Pure navigation/layout/mode/selection/draft actions handled by `WorkspaceNavigationReducer`.
public enum WorkspaceNavigationAction: Equatable, Sendable {
    case navigate(page: String, clearTransientPreview: Bool = false)
    case tabShortcut(ShortcutAction)
    case openInPicture
    case fullscreen(ToggleChoice)
    case previewDoubleClick
    case previewSingleClick(isCurrentVideo: Bool)
    case togglePlayPause
    case stopPlayback
    case escape(editingText: Bool, multiPreviewActive: Bool)
    case moveSelection(target: String, extending: Bool, shown: [String], library: [String])
    case selectVisible(shown: [String])
    case clearSelection
    case toggleMediaGrid
    case setSelector(SelectorSize)
    case cycleSelector
    case toggleSelector
    case toggleLanes
    case setLanes(Bool)
    case toggleInspector
    case toggleExpandedPreview
    case setInspector(Bool)
    case setSide(LayoutSide)
    case setInspectorWidth(Double?)
    case setSafeZoneGuide(SafeZoneGuide)
    case cycleSafeZoneGuide
    case setProfileGrid(String)
    case setArrangement(PreviewArrangement)
    case multiPage(MultiPageStep, fileCount: Int)
    case resetUI
    case jumpToPaletteDestination(pageName: String)
    case dragCrop(CGRect)
    case setCropDraft(CGRect, geometry: PictureGeometry?, file: String)
    case discardCropDraft
    case openMatchPicker
    case toggleMatchReference(currentHasShotMatch: Bool)
    case setCullMode(ToggleChoice)
    case setHistoryTray(ToggleChoice)
    case setJobsTray(ToggleChoice)
    case resetEditsCleanup(clearCropDraft: Bool = true)
}

/// Side effects requested by `WorkspaceNavigationReducer` for callers to execute.
public enum WorkspaceNavigationEffect: Equatable, Sendable {
    case activateFile(String)
    case unifyAddVisible
    case unifyClear
    case loadCullCache(activateFirstIfUnselected: Bool)
    case escapeHandled
    case paletteJumped(pageName: String, exitedFullscreen: Bool, revealedInspector: Bool)
}

/// Pure plan for jumping to a palette control or Settings section, shared by `LuttyApp` and `LuttyCLI`.
public struct PaletteJumpPlan: Equatable, Sendable {
    public let targetPageName: String
    public let shouldSwitchPage: Bool
    public let shouldLeaveFullscreen: Bool
    public let shouldRevealInspector: Bool

    public init(
        targetPageName: String,
        shouldSwitchPage: Bool,
        shouldLeaveFullscreen: Bool,
        shouldRevealInspector: Bool
    ) {
        self.targetPageName = targetPageName
        self.shouldSwitchPage = shouldSwitchPage
        self.shouldLeaveFullscreen = shouldLeaveFullscreen
        self.shouldRevealInspector = shouldRevealInspector
    }
}

/// Pure, deterministic reducer for workspace navigation, layout, selection, draft, mode, and tray state.
public enum WorkspaceNavigationReducer {
    /// Classifies a canonical page name into `.preview` or `.inspectorOnly` (`UX-289`).
    public static func tabKind(for page: String) -> WorkspaceTabKind {
        WorkspaceSurface.isInspectorOnly(page: page) ? .inspectorOnly : .preview
    }

    /// Computes the Inspector auto-reveal / restore transition when navigating between pages (`UX-289`).
    public static func inspectorTransition(
        from fromPage: String,
        to toPage: String,
        inspectorShown: Bool,
        inspectorAutoRevealed: Bool
    ) -> InspectorRevealTransition {
        guard fromPage != toPage else {
            return InspectorRevealTransition(
                inspectorShown: inspectorShown,
                inspectorAutoRevealed: inspectorAutoRevealed,
                inspectorChanged: false
            )
        }
        switch tabKind(for: toPage) {
        case .inspectorOnly:
            if !inspectorShown {
                return InspectorRevealTransition(
                    inspectorShown: true,
                    inspectorAutoRevealed: true,
                    inspectorChanged: true
                )
            }
            return InspectorRevealTransition(
                inspectorShown: true,
                inspectorAutoRevealed: inspectorAutoRevealed,
                inspectorChanged: false
            )
        case .preview:
            if inspectorAutoRevealed {
                return InspectorRevealTransition(
                    inspectorShown: false,
                    inspectorAutoRevealed: false,
                    inspectorChanged: inspectorShown
                )
            }
            return InspectorRevealTransition(
                inspectorShown: inspectorShown,
                inspectorAutoRevealed: false,
                inspectorChanged: false
            )
        }
    }

    /// Computes the pure page/fullscreen/inspector plan for a palette destination jump.
    ///
    /// Accounts for temporary Inspector auto-reveal (`UX-289`): when jumping away from an inspector-only tab
    /// (e.g. Settings) whose Inspector was only temporarily auto-revealed, switching pages restores the hidden
    /// state, so the destination still needs the Inspector explicitly revealed after the page switch.
    public static func paletteJumpPlan(
        currentPage: String,
        targetPage: String,
        isFullscreen: Bool,
        inspectorShown: Bool,
        inspectorAutoRevealed: Bool = false
    ) -> PaletteJumpPlan {
        let samePage = currentPage == targetPage
        let postSwitchInspectorShown: Bool = if samePage {
            inspectorShown
        } else {
            inspectorTransition(
                from: currentPage,
                to: targetPage,
                inspectorShown: inspectorShown,
                inspectorAutoRevealed: inspectorAutoRevealed
            ).inspectorShown
        }
        return PaletteJumpPlan(
            targetPageName: targetPage,
            shouldSwitchPage: !samePage,
            shouldLeaveFullscreen: samePage && isFullscreen,
            shouldRevealInspector: !inspectorShown || !postSwitchInspectorShown
        )
    }

    /// Computes the clamped one-based Multi preview page after applying `step`.
    public static func clampedMultiPage(
        current: Int?,
        step: MultiPageStep,
        fileCount: Int,
        perPage: Int
    ) -> Int {
        let effectivePerPage = max(1, LayoutPreferences.allowedMultiPerPage(perPage))
        let pages = max(1, (fileCount + effectivePerPage - 1) / effectivePerPage)
        let clampedCurrent = min(max(1, current ?? 1), pages)
        let target = switch step {
        case .number(let number): number
        case .next: clampedCurrent + 1
        case .previous: clampedCurrent - 1
        }
        return min(max(1, target), pages)
    }

    @discardableResult
    public static func reduce(
        state: inout WorkspaceNavigationState,
        action: WorkspaceNavigationAction
    ) throws -> [WorkspaceNavigationEffect] {
        switch action {
        case .navigate(let page, let clearTransientPreview):
            state.navigate(to: page)
            if !WorkspaceSurface.keepsPlayback(for: state.page, recordSection: state.recordSection) {
                state.playing = false
            }
            if clearTransientPreview {
                state.compare = nil
                state.previewLook = nil
            }
            return []

        case .tabShortcut(let shortcut):
            guard let page = ShortcutContext.shortcutPages[shortcut] else { return [] }
            state.navigate(to: page)
            if !WorkspaceSurface.keepsPlayback(for: state.page, recordSection: state.recordSection) {
                state.playing = false
            }
            state.compare = nil
            state.previewLook = nil
            return []

        case .openInPicture:
            if state.currentFile != nil, state.page == "media" {
                state.navigate(to: "picture")
            }
            return []

        case .fullscreen(let choice):
            let show = choice.resolved(current: state.previewMode == .fullscreen)
            if show, state.currentFile == nil {
                throw WorkspaceNavigationError.selectMediaBeforeFullscreen
            }
            state.setFullscreen(show)
            return []

        case .previewDoubleClick:
            if state.page == "media", state.currentFile != nil {
                state.setFullscreen(state.previewMode != .fullscreen)
            }
            return []

        case .previewSingleClick(let isCurrentVideo):
            if state.page == "media", state.currentFile != nil, isCurrentVideo {
                state.playing.toggle()
                if state.playing && state.cullCompareWithBest { state.cullCompareWithBest = false }
            }
            return []

        case .togglePlayPause:
            state.playing.toggle()
            if state.playing && state.cullCompareWithBest { state.cullCompareWithBest = false }
            return []

        case .stopPlayback:
            state.playing = false
            return []

        case .escape(let editingText, let multiPreviewActive):
            if state.previewMode == .fullscreen {
                state.setFullscreen(false)
                return [.escapeHandled]
            }
            if !editingText,
               state.cropDraft == nil,
               state.page != "export", state.page != "text",
               !multiPreviewActive,
               let referenceFile = state.matchReferenceFile, referenceFile == state.currentFile {
                state.matchReferenceFile = nil
                return [.escapeHandled]
            }
            return []

        case .moveSelection(let target, let extending, let shown, let library):
            if extending {
                let anchor = state.selectionAnchor ?? state.currentFile
                let selected = LibrarySelection.toggling(
                    target,
                    in: Set(state.selectedFiles),
                    shown: shown,
                    anchor: anchor,
                    extends: true
                )
                state.selectedFiles = LibrarySelection.ordered(selected, shown: shown, library: library)
                state.selectionAnchor = target
            }
            return [.activateFile(target)]

        case .selectVisible(let shown):
            if state.page == "unify" {
                return [.unifyAddVisible]
            }
            let selected = Set(state.selectedFiles)
            state.selectedFiles.append(contentsOf: shown.filter { !selected.contains($0) })
            return []

        case .clearSelection:
            if state.page == "unify" {
                return [.unifyClear]
            }
            state.selectedFiles = []
            state.selectionAnchor = nil
            return []

        case .toggleMediaGrid:
            let next: SelectorSize = state.layout.selector == .rows ? .strip : .rows
            state.updateLayout { $0.setSelector(next) }
            return []

        case .setSelector(let size):
            state.updateLayout { $0.setSelector(size) }
            return []

        case .cycleSelector:
            state.updateLayout { $0.cycleSelector() }
            return []

        case .toggleSelector:
            state.updateLayout { $0.toggle(.selector) }
            return []

        case .toggleLanes:
            let nextLanes = !state.effectiveLanes
            state.updateLayout { $0.setShown(nextLanes, .lanes) }
            state.surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: state.page) ? nextLanes : nil
            return []

        case .setLanes(let shown):
            state.updateLayout { $0.setShown(shown, .lanes) }
            state.surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: state.page) ? shown : nil
            return []

        case .toggleExpandedPreview:
            state.toggleExpandedPreview()
            return []

        case .toggleInspector:
            state.inspectorAutoRevealed = false
            state.updateLayout { $0.toggle(.inspector) }
            return []

        case .setInspector(let shown):
            state.inspectorAutoRevealed = false
            state.updateLayout { $0.setShown(shown, .inspector) }
            return []

        case .setSide(let side):
            state.updateLayout { $0.setSide(side) }
            return []

        case .setInspectorWidth(let width):
            state.updateLayout { $0.setInspectorWidth(width) }
            return []

        case .setSafeZoneGuide(let guide):
            state.updateLayout { $0.setSafeZoneGuide(guide) }
            return []

        case .cycleSafeZoneGuide:
            state.updateLayout { $0.cycleSafeZoneGuide() }
            return []

        case .setProfileGrid(let value):
            state.updateLayout { preferences in
                switch value {
                case "on":
                    preferences.setArrangement(.multi)
                    preferences.setMultiStyle(.profileGrid)
                case "off":
                    preferences.setMultiStyle(.compare)
                case "toggle":
                    if preferences.arrangement != .multi {
                        preferences.setArrangement(.multi)
                        preferences.setMultiStyle(.profileGrid)
                    } else {
                        preferences.toggleProfileGrid()
                    }
                default:
                    if let aspect = ProfileGridAspect(rawValue: value) {
                        preferences.setArrangement(.multi)
                        preferences.setMultiStyle(.profileGrid)
                        preferences.setProfileGridAspect(aspect)
                    }
                }
            }
            return []

        case .setArrangement(let arrangement):
            state.updateLayout { $0.setArrangement(arrangement) }
            return []

        case .multiPage(let step, let fileCount):
            state.multiPage = clampedMultiPage(
                current: state.multiPage,
                step: step,
                fileCount: fileCount,
                perPage: state.layout.normalized().multiPerPage
            )
            return []

        case .resetUI:
            state.setFullscreen(false)
            state.resetLayout()
            return []

        case .jumpToPaletteDestination(let pageName):
            let wasFullscreen = state.previewMode == .fullscreen
            let plan = paletteJumpPlan(
                currentPage: state.page,
                targetPage: pageName,
                isFullscreen: wasFullscreen,
                inspectorShown: state.layout.isShown(.inspector),
                inspectorAutoRevealed: state.inspectorAutoRevealed
            )
            if plan.shouldLeaveFullscreen {
                state.setFullscreen(false)
            }
            if plan.shouldSwitchPage {
                state.navigate(to: pageName)
                if !WorkspaceSurface.keepsPlayback(for: state.page, recordSection: state.recordSection) {
                    state.playing = false
                }
            }
            if !state.layout.isShown(.inspector) {
                state.updateLayout { $0.setShown(true, .inspector) }
            }
            return [.paletteJumped(
                pageName: pageName,
                exitedFullscreen: wasFullscreen && state.previewMode != .fullscreen,
                revealedInspector: plan.shouldRevealInspector
            )]

        case .dragCrop(let rectangle):
            if state.draftFile != state.currentFile { state.geometryDraft = nil }
            state.cropDraft = rectangle
            state.draftFile = state.currentFile
            state.navigate(to: "picture")
            state.playing = false
            return []

        case .setCropDraft(let rectangle, let geometry, let file):
            state.cropDraft = rectangle
            state.geometryDraft = geometry
            state.draftFile = file
            return []

        case .discardCropDraft:
            state.cropDraft = nil
            state.geometryDraft = nil
            state.draftFile = nil
            return []

        case .openMatchPicker:
            guard let file = state.currentFile else {
                throw WorkspaceNavigationError.selectMediaBeforeMatchPicker
            }
            state.navigate(to: "looks")
            if !state.layout.inspector {
                state.updateLayout { $0.inspector = true }
            }
            state.playing = false
            state.compare = nil
            state.previewLook = nil
            state.matchPickerFile = file
            return []

        case .toggleMatchReference(let currentHasShotMatch):
            guard let file = state.currentFile else { return [] }
            if state.matchReferenceFile == file {
                state.matchReferenceFile = nil
            } else if currentHasShotMatch {
                state.matchReferenceFile = file
            }
            return []

        case .setCullMode(let choice):
            let on = choice.resolved(current: state.cullMode)
            let changed = state.cullMode != on
            state.cullMode = on
            if on {
                state.navigate(to: "media")
                return [.loadCullCache(activateFirstIfUnselected: changed && state.currentFile == nil)]
            } else {
                state.cullCompareWithBest = false
                return []
            }

        case .setHistoryTray(let choice):
            state.historyTrayOpen = choice.resolved(current: state.historyTrayOpen)
            return []

        case .setJobsTray(let choice):
            state.jobsTrayOpen = choice.resolved(current: state.jobsTrayOpen)
            return []

        case .resetEditsCleanup(let clearCropDraft):
            state.previewLook = nil
            if clearCropDraft {
                state.cropDraft = nil
                state.geometryDraft = nil
                state.draftFile = nil
            }
            state.matchReferenceFile = nil
            return []
        }
    }
}
