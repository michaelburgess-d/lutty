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
        recordPhase: RecordPhaseKind? = nil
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
    }

    /// Active Undo/Redo history document for the current page, Record subtab, and Capture phase.
    public var historyDocument: HistoryDocument {
        WorkspaceSurface.historyDocument(
            page: page,
            recordSection: recordSection,
            recordPhase: recordPhase
        )
    }

    public mutating func navigate(to destination: String) {
        if page != destination { previewMode = nil }
        page = destination
    }

    public mutating func setFullscreen(_ show: Bool) {
        if show && !WorkspaceSurface.stagePages.contains(page) { navigate(to: "media") }
        previewMode = show ? .fullscreen : nil
    }

    public mutating func updateLayout(_ change: (inout LayoutPreferences) -> Void) {
        var next = layout.normalized()
        change(&next)
        next = next.normalized()
        layout = next
        if let gallery = next.selector.gallery { previewGallery = gallery }
    }

    public mutating func resetLayout() {
        layout = .defaults
        previewGallery = nil
        multiPage = nil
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
    case toggleInspector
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
    /// Computes the pure page/fullscreen/inspector plan for a palette destination jump.
    public static func paletteJumpPlan(
        currentPage: String,
        targetPage: String,
        isFullscreen: Bool,
        inspectorShown: Bool
    ) -> PaletteJumpPlan {
        let samePage = currentPage == targetPage
        return PaletteJumpPlan(
            targetPageName: targetPage,
            shouldSwitchPage: !samePage,
            shouldLeaveFullscreen: samePage && isFullscreen,
            shouldRevealInspector: !inspectorShown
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
            state.updateLayout { $0.toggle(.lanes) }
            return []

        case .toggleInspector:
            state.updateLayout { $0.toggle(.inspector) }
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
            state.resetLayout()
            return []

        case .jumpToPaletteDestination(let pageName):
            let wasFullscreen = state.previewMode == .fullscreen
            let plan = paletteJumpPlan(
                currentPage: state.page,
                targetPage: pageName,
                isFullscreen: wasFullscreen,
                inspectorShown: state.layout.isShown(.inspector)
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
            if plan.shouldRevealInspector {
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
