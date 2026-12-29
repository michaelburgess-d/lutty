import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyGeneration
import LuttyComposite
import LuttySemantic
import LuttyTimeline
import LuttyUnify
import LuttyProject

@Observable @MainActor
private final class PlaybackPosition {
    var seconds = 0.0 { didSet { updateInsideClip() } }
    @ObservationIgnored var duration = 0.0 { didSet { updateInsideClip() } }
    /// `seconds` is past the clip's start and before its end. Assigned only when it changes, so a view that reads
    /// this does not redraw on every playback tick.
    private(set) var insideClip = false

    private func updateInsideClip() {
        let inside = seconds > 0 && seconds < duration
        if inside != insideClip { insideClip = inside }
    }
}

@Observable @MainActor
private final class GenerationPreviewState {
    var activeJob: GenerationJob?
}

@Observable @MainActor
final class ViewerMetrics {
    @ObservationIgnored private(set) var owner: ObjectIdentifier?
    var pointSize = CGSize.zero
    var drawableSize = CGSize.zero
    var backingScale: CGFloat = 1

    func update(owner: ObjectIdentifier, pointSize: CGSize, drawableSize: CGSize, backingScale: CGFloat) {
        if self.owner != owner { self.owner = owner }
        if self.pointSize != pointSize { self.pointSize = pointSize }
        if self.drawableSize != drawableSize { self.drawableSize = drawableSize }
        if self.backingScale != backingScale { self.backingScale = backingScale }
    }

    func clear(owner: ObjectIdentifier) {
        guard self.owner == owner else { return }
        self.owner = nil
        if pointSize != .zero { pointSize = .zero }
        if drawableSize != .zero { drawableSize = .zero }
        if backingScale != 1 { backingScale = 1 }
    }

    /// Resolves the exact drawable pixel size for a SwiftUI overlay of `pointSize` and `displayScale`.
    /// Uses `MTKView`'s actual `drawableSize` when its bounds and backing scale match `pointSize` and
    /// `displayScale`, falling back synchronously to `round(pointSize * displayScale)` before the first
    /// AppKit layout pass or across display scale changes.
    func resolvedDrawableSize(for pointSize: CGSize, displayScale: CGFloat) -> CGSize {
        guard pointSize.width.isFinite, pointSize.height.isFinite,
              pointSize.width > 0, pointSize.height > 0 else { return .zero }
        let scale = displayScale.isFinite && displayScale > 0 ? displayScale : 1
        if drawableSize.width >= 1, drawableSize.height >= 1,
           abs(self.backingScale - scale) < 0.01,
           abs(self.pointSize.width - pointSize.width) < 0.5,
           abs(self.pointSize.height - pointSize.height) < 0.5 {
            return drawableSize
        }
        return CGSize(width: max(1, (pointSize.width * scale).rounded()),
                      height: max(1, (pointSize.height * scale).rounded()))
    }
}

/// Two-level drill-in target for `Video › Edit` (`Plan 109`, `Plan 110`, `Plan 112`).
enum VideoEditDrillTarget: Equatable, Sendable {
    case clip
    case shot(UUID)
    case transition(UUID)
    case textOverlay(UUID)
}

/// Subtabs inside the Compose (`Page.unify`) tab (`Unify | Composite`).
enum ComposeSection: String, CaseIterable, Hashable, Identifiable, Sendable {
    case unify = "Unify"
    case composite = "Composite"

    var id: Self { self }
    var title: String { rawValue }
}

/// A Focus Search request. Media and Styles focus their inspector's search and every other tab the media selector's,
/// so the request names its field: only that field acts on it and clears it, and a request left over while its field
/// was off screen never moves focus elsewhere. The serial makes a repeated request a change.
struct SearchFocusRequest: Equatable {
    enum Target: Equatable { case mediaInspector, stylesInspector, selector }

    let target: Target
    let serial: Int
}

@MainActor
final class Workspace: ObservableObject {
    let jobs = BackgroundJobs()
    let spatial = SpatialController()
    /// Failures and results for the status bar. Report failures through `report(_:doing:)` (WorkspaceNotices.swift).
    let notices = WorkspaceNotices()
    /// Privacy notice shown when original files holding a location leave Lutty (OriginalLocationNotice.swift).
    let originalLocationNotices = OriginalLocationNoticeCenter()
    /// Per-project session state (Plan 101.2): the active `.luttyproj`, its project-scoped library store
    /// and lock, Project Hub lists, and transient save/error banners. Isolated as an `@Observable` store so
    /// project bookkeeping never re-renders unrelated workspace views.
    let projectSession = ProjectSessionStore()

    var activeProject: ActiveProject? { projectSession.activeProject }
    var hasActiveProject: Bool { projectSession.hasActiveProject }
    var activeTabPolicy: ProjectTabPolicy { projectSession.activeTabPolicy }
    /// The `LibraryStore` every library read/write in this window goes through: the active project's
    /// `edits.sqlite`, or the app-global store while on the Project Hub.
    var activeLibraryStore: LibraryStore { projectSession.activeLibraryStore ?? LibraryStore.shared }
    var hasUnsavedScratchProject: Bool { projectSession.hasUnsavedScratchProject }
    var activeProjectWindowTitle: String { projectSession.windowTitle }
    var activeProjectWindowSubtitle: String { projectSession.windowSubtitle }
    var activeProjectRepresentedURL: URL? { projectSession.representedURL }
    /// Debounced (400 ms) manifest + `export.json` + kind-sidecar writer (see
    /// `scheduleProjectSidecarSave()` in `WorkspaceProject.swift`).
    var projectSidecarSaveTask: Task<Void, Never>? {
        didSet { teardownBag.track("projectSidecarSaveTask", task: projectSidecarSaveTask) }
    }
    private let generationPreview = GenerationPreviewState()
    /// Set once `generation` exists, so media selection and capture checks never instantiate it early.
    private(set) var generationLoaded = false
    lazy var generation: GenerationWorkspace = {
        generationLoaded = true
        let model = GenerationWorkspace(jobMonitor: jobs)
        model.onPreviewJobChanged = { [weak self] job in
            self?.updateGenerationPreviewJob(job)
        }
        model.fileUnavailableReason = { [weak self] file in self?.rawPictureUnavailableReason(for: file) }
        return model
    }()

    /// The generation job currently displayed in the shared preview stage, only when on AI Generation.
    var activeGenerationPreviewJob: GenerationJob? {
        page == .generation ? generationPreview.activeJob : nil
    }

    /// True while the stage is showing a generation job instead of the selected library media.
    var showingGenerationJobPreview: Bool {
        !multiPreviewEffective && activeGenerationPreviewJob != nil
    }

    private func updateGenerationPreviewJob(_ job: GenerationJob?) {
        let current = generationPreview.activeJob
        if current?.id == job?.id,
           current?.state == job?.state,
           current?.resultFiles == job?.resultFiles,
           current?.message == job?.message {
            return
        }
        generationPreview.activeJob = job
    }
    /// On-device model downloads and status for Settings › Models and the inline prompts (WorkspaceModels.swift).
    lazy var models = makeModelStoreController()
    /// Set once `models` exists, so quitting can cancel active downloads without creating the controller.
    private(set) var modelsLoaded = false

    func markModelsLoaded() { modelsLoaded = true }
    let automation = AutomationWorkspace()
    let photos = PhotosWorkspace()
    private(set) lazy var unify: UnifyWorkspace = {
        unifyLoaded = true
        let model = UnifyWorkspace(jobs: jobs)
        model.onSharedReel = { [weak self] sources, options, output in
            self?.recordSharedReel(sources, options: options, output: output)
        }
        model.grades = { [weak self] files in self?.unifyGrades(for: files) ?? [] }
        model.clipMoments = { [weak self] url in self?.clipMoments(for: url) ?? ClipMoments() }
        model.editForMeEvidence = { [weak self] files in await self?.unifyEditForMeEvidence(for: files) ?? [:] }
        model.cameraClocks = { [weak self] in self?.cameraClocks ?? CameraClocks() }
        model.onCommit = { [weak self] before, after, label, coalesces in
            if self?.lastCommandNotice != nil { self?.lastCommandNotice = nil }
            self?.automation.captureUnify(before: before, after: after, title: label, mergeKey: coalesces ? label : nil)
        }
        model.onStateChanged = { [weak self] in self?.scheduleProjectSidecarSave() }
        model.onFailure = { [weak self] in self?.report($0, isRecorded: true) }
        model.onSuccess = { [weak self] in self?.succeeded(doing: $0) }
        model.onFailureShown = { [weak self] in self?.notices.resolve($0) }
        model.showsExportResult = { [weak self] in
            guard let self else { return false }
            return self.columnRegions.showsInspector
                && (self.isReelExportActive || (self.page == .unify && self.composeSection == .unify))
        }
        model.idlePreviewConditions = { [weak self] in
            guard let self, !self.isCaptureSession else { return (false, false) }
            return (LuttySettings.shared.reelPreviewsWhileIdle, self.hasPendingExports)
        }
        return model
    }()
    /// Set once `unify` exists, so quitting can ask about its work without creating it.
    var unifyLoaded = false
    private var _record: RecordWorkspace?
    /// The Record workspace if already instantiated, without triggering lazy creation.
    var loadedRecord: RecordWorkspace? { _record }
    /// The Record tab (plan 82), created when first opened. Quitting reads `RecordWorkspace.loaded` instead.
    var record: RecordWorkspace {
        if let existing = _record { return existing }
        let model = RecordWorkspace(jobs: jobs)
        // Store before wiring bridge callbacks so synchronous loadSavedProject/replan or prefetch
        // completions never re-enter `record` initialization.
        _record = model
        configureCompositeBridge(model)
        recordHistoryNoticeObserver = Publishers.Merge(
            model.$undoLayoutTitle.dropFirst().map { _ in () },
            model.composite.$project.dropFirst().map { _ in () }
        )
        .sink { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.lastCommandNotice != nil { self?.lastCommandNotice = nil }
            }
        }
        return model
    }
    /// Session-only Record tray scope & Composite filter state (WorkspaceRecordTray.swift).
    let recordTrayState = RecordTrayState()
    /// Active `"← Back to Composite"` round-trip return state (WorkspaceRecordTray.swift).
    let compositeReturn = CompositeReturnState()
    let tutorials = GuidedTutorials()
    /// The ⌘K palette's search, results and local usage counts (CommandPalette.swift).
    let commandPalette = CommandPaletteModel()
    /// Every key on this screen, opened with `?` (ShortcutGuidePanel.swift).
    let shortcutGuide = ShortcutGuideModel()
    /// The palette's jump to a control or Settings section in progress (PaletteJump.swift).
    let paletteJump = PaletteJumpModel()
    /// Set once `collections` exists so projects that never open Collections avoid creating it early.
    private(set) var collectionsLoaded = false
    /// Project Collections controller (Media › Collections).
    lazy var collections: CollectionsController = {
        collectionsLoaded = true
        let controller = CollectionsController(workspace: self)
        // What the menus, trays and shortcuts outside the page show.
        collectionsObserver = Publishers.MergeMany([
            controller.$isOpen.dropFirst().removeDuplicates().map { [weak self] open in
                MainActor.assumeIsolated { if open, let self, self.clipsLoaded { self.clips.close() } }
            }.eraseToAnyPublisher(),
            controller.$nameSheet.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            controller.$returnCollectionID.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$selectedCollectionID.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$selectedPlacementIDs.dropFirst().map(\.count).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$liveCollection.dropFirst().map { $0 == nil }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$store.dropFirst().map { [weak self] _ in
                MainActor.assumeIsolated { self?.lastCommandNotice = nil }
            }.eraseToAnyPublisher(),
        ])
        .sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
        return controller
    }()
    /// True when the active project type offers Collections (Photo & Video and Reel).
    var supportsCollections: Bool {
        hasActiveProject && [.mediaEdit, .reel].contains(activeProject?.kind ?? .mediaEdit)
    }
    /// True when Media is showing the Collections page.
    var collectionsActive: Bool {
        page == .media && collectionsLoaded && collections.isOpen && supportsCollections
    }
    /// Set once `clips` exists so projects that never open Clip Sequence avoid creating it early.
    private(set) var clipsLoaded = false
    /// Project Clip Sequence controller (Media › Clip Sequence).
    lazy var clips: ClipSequenceController = {
        clipsLoaded = true
        let controller = ClipSequenceController(workspace: self)
        clipsObserver = Publishers.MergeMany([
            controller.$isOpen.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$filmURL.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$returnFilmURL.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$selectedClipID.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$liveSequence.dropFirst().map { $0 == nil }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$exporting.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            controller.$store.dropFirst().map { [weak self] _ in
                MainActor.assumeIsolated { self?.lastCommandNotice = nil }
            }.eraseToAnyPublisher(),
        ])
        .sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
        return controller
    }()
    /// True when the active project type offers Clip Sequences (Photo & Video and Reel).
    var supportsClips: Bool { hasActiveProject && (activeProject?.kind.supportsClipSequences ?? false) }
    /// True when Media is showing the Clip Sequence page.
    var clipsActive: Bool {
        page == .media && clipsLoaded && clips.isOpen && supportsClips
    }
    /// Set once `frameFinder` exists so normal sessions avoid instantiating it eagerly.
    private(set) var frameFinderLoaded = false
    /// Find Frames temporary inspector & candidate review controller (FrameFinder/).
    lazy var frameFinder: FrameFinderController = {
        frameFinderLoaded = true
        return FrameFinderController(workspace: self)
    }()
    /// The mode for a connected camera (Camera/).
    lazy var cameraDesk = CameraDesk(workspace: self)
    /// The screen that styles and sends the five-star photos (Finish/).
    lazy var finish = FinishScreen(workspace: self)
    lazy var exportWake = ExportWake(self)
    @Published var frameFinderOpen = false
    @Published var frameFinderContactSheet = false
    @Published var goToTimePresented = false
    @Published var shotVolumePopoverPresented = false
    let layoutStore = LayoutStore(
        captureLayout: CommandLine.arguments.contains("--capture-receipt") ? LayoutPreferences.defaults : nil
    )
    let enhanceStore = EnhanceStore()
    let stylePreviewStore = StylePreviewStore()
    let viewportStore = ViewportZoomStore()
    let exportProgressStore = ExportProgressStore()
    let searchStore = SearchFilterStore()
    let startupStore = WorkspaceStartupStore()

    private(set) var nativeFullscreen: Bool {
        get { layoutStore.nativeFullscreen }
        set { layoutStore.nativeFullscreen = newValue }
    }
    var previewMode: PreviewMode {
        get { layoutStore.previewMode }
        set {
            guard layoutStore.previewMode != newValue else { return }
            layoutStore.previewMode = newValue
            // Full Screen Preview fits by its own rule.
            syncViewerZoomIfNeeded()
        }
    }
    /// The left column's layout preferences (plan 56), stored per user in `LuttySettings` and tracked in
    /// `layoutStore` so layout mutations do not invalidate unrelated workspace views.
    ///
    /// An automation capture uses its own in-memory copy of the defaults (`captureLayout`), so a capture neither
    /// shows the person's saved layout nor saves the changes a capture's tutorial makes. Read-only: every change
    /// goes through `changeLayout` (WorkspaceLayout.swift has the named operations).
    var layout: LayoutPreferences { layoutStore.current }

    /// Whether the Inspector was hidden before arriving on an inspector-only tab (e.g. Settings) and
    /// temporarily auto-revealed (`UX-289`). Cleared on departure, explicit Inspector toggle, or `resetLayout()`.
    var inspectorAutoRevealed = false
    /// Optional explicit per-visit lanes override while on a surface whose lanes start hidden (`UX-020`).
    /// Cleared on tab switches and `resetLayout()`.
    @Published var surfaceLanesOverride: Bool? = nil
    /// True when the user explicitly hid the temporarily auto-revealed Media tray during the current visit to `Media` (Plan 115 Decision 2A).
    /// Cleared when leaving `Media`, showing the selector, or calling `resetLayout()`.
    @Published var mediaVisitManuallyHidTray = false

    /// What Expand Preview hid, for putting it back. Cleared once all of it shows again. Saved, so it is still known
    /// after a relaunch.
    var previewExpansion: PreviewExpansion? = Workspace.savedPreviewExpansion {
        didSet {
            guard previewExpansion != oldValue, !isCaptureSession else { return }
            Workspace.savedPreviewExpansion = previewExpansion
        }
    }

    /// Temporary per-visit selector reveal on `Media` when `layout.selector == .hidden` (Plan 115 Decision 2A),
    /// or while Find Frames temporarily replaces the media selector with candidate thumbnails,
    /// never mutating the user's saved hidden preference on other tabs.
    var effectiveSelectorOverride: SelectorSize? {
        if frameFinderOpen && isVideo {
            return frameFinderContactSheet ? .grid : .strip
        }
        guard page == .media,
              layout.selector == .hidden,
              !mediaVisitManuallyHidTray,
              !expandedPreviewHidesSelector,
              showsTraySelector else {
            return nil
        }
        return .strip
    }

    func openFrameFinder() {
        openFrameFinder(initialMode: nil, initialTime: nil)
    }

    func openFrameFinder(initialMode: FrameLocateMode?, initialTime: Double?) {
        guard !refusesRawPicture(of: selection) else { return }
        // Both take over the preview, so only one can be open.
        if collectionsLoaded { collections.close() }
        if clipsLoaded { clips.close() }
        frameFinder.open(initialMode: initialMode, initialTime: initialTime)
    }

    func closeFrameFinder() {
        if frameFinderLoaded {
            frameFinder.close()
        } else if frameFinderOpen {
            frameFinderOpen = false
            frameFinderContactSheet = false
        }
    }

    func openGoToTime() {
        guard isVideo && duration > 0 else {
            reportWorkflowStatus("Select a video clip first.")
            return
        }
        if shotVolumePopoverPresented { shotVolumePopoverPresented = false }
        if collectionsLoaded { collections.close() }
        if clipsLoaded { clips.close() }
        goToTimePresented = true
    }
    /// Active Settings subsection, mirrored from `WorkspaceView` so menu bar / palette section commands act on it.
    @Published var activeSettingsSection = SettingsSection.interface
    /// Active subtab inside Compose (`Page.unify`): Unify storyboard reel or multi-source Composite.
    @Published var composeSection: ComposeSection = .unify {
        didSet {
            guard oldValue != composeSection else { return }
            switch composeSection {
            case .unify:
                loadedRecord?.composite.pause()
                if loadedRecord?.section == .composite {
                    loadedRecord?.section = .capture
                }
                if page == .unify {
                    unify.refresh()
                }
            case .composite:
                if unifyLoaded {
                    unify.pausePlayback()
                    unify.clearHoverPreview()
                }
                if record.section != .composite {
                    record.section = .composite
                }
                if page == .unify {
                    loadedRecord?.refreshSessionTakes()
                    finishReturningToCompositeIfNeeded()
                }
            }
        }
    }

    /// Switches directly to Compose › Composite (`page = .unify`, `composeSection = .composite`, `record.section = .composite`).
    func openCompositeTab() {
        if composeSection != .composite {
            composeSection = .composite
        }
        if record.section != .composite {
            record.section = .composite
        }
        if page != .unify {
            page = .unify
        }
    }

    /// Opens Compose › Composite › Regions with Privacy Check in view.
    func revealPrivacyCheck() {
        leavePreviewFullscreen()
        openCompositeTab()
        LuttySectionRegistry.open("record.composite.regions")
        showLayoutRegion(.inspector)
        layoutStore.privacyCheckScrollRequest = UUID()
    }

    /// Goes to one part that needs checking, with its question in view.
    func showPrivacyIssue(_ issue: CompositePrivacyIssue) {
        revealPrivacyCheck()
        record.composite.goToPrivacyIssue(issue)
    }

    /// Switches directly to Compose › Unify (`composeSection = .unify`, `page = .unify`).
    func openUnifyTab() {
        if composeSection != .unify {
            composeSection = .unify
        }
        if page != .unify {
            page = .unify
        }
    }

    /// The app's one writer of the layout preferences (UI foundation slice D). Every control, menu, shortcut,
    /// Settings row, overlay and accessibility action applies a `LayoutPreferences` operation here, so there is no
    /// second writable copy: a capture session changes its in-memory `captureLayout`, otherwise the person's saved
    /// `LuttySettings.layout`. The value is normalized and written once, only when it changed. Layout is a setting,
    /// not an edit, so nothing here touches grade history or Automation.
    func changeLayout(dragging: Bool = false, _ change: (inout LayoutPreferences) -> Void) {
        let previousInspector = layout.inspector
        let previousLanes = layout.lanes
        let changed = layoutStore.change(dragging: dragging, change)
        guard changed else { return }
        if layout.inspector != previousInspector {
            inspectorAutoRevealed = false
        }
        if layout.lanes != previousLanes {
            surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: page.automationName) ? layout.lanes : nil
        }
        if previewExpansion?.isRestored(in: layout) == true { previewExpansion = nil }
    }
    private var cropGuideObserver: AnyCancellable?
    private var openingZoomObserver: AnyCancellable?
    private var brushDefaultsObserver: AnyCancellable?
    private var lastObservedBrushDefaults = LuttySettings.shared.brushDefaults
    private var retouchBrushDefaultsObserver: AnyCancellable?
    private var lastObservedRetouchBrushDefaults = LuttySettings.shared.retouchBrushDefaults
    var recordSectionObserver: AnyCancellable?
    var recordStatusObserver: AnyCancellable?
    var recordSetupObserver: AnyCancellable?
    var recordSetupWatch = ProjectRecordSetupWatch()
    var recordLiveTrayObserver: AnyCancellable?
    var compositeReturnContextObserver: AnyCancellable?
    private var compositeReturnURLObserver: AnyCancellable?
    private var mediaCatalogPhaseObserver: AnyCancellable?
    private var recordHistoryNoticeObserver: AnyCancellable?
    private var workflowGraphNoticeObserver: AnyCancellable?
    private var recordTrayObserver: AnyCancellable?
    private var compositeReturnObserver: AnyCancellable?
    private var cullModeObserver: AnyCancellable?
    private var collectionsObserver: AnyCancellable?
    private var clipsObserver: AnyCancellable?
    private var helpTopicObserver: AnyCancellable?
    private var smartMaskOverlayTutorialObserver: AnyCancellable?
    /// Shared Help › Search Help query & expanded HelpTopic ID (`UX-127`).
    var helpSearchQuery: String {
        get { searchStore.helpSearchQuery }
        set {
            if searchStore.helpSearchQuery != newValue {
                searchStore.helpSearchQuery = newValue
            }
        }
    }
    @Published var expandedHelpTopicID: String? = nil
    /// Standardized folder URL awaiting capture metadata completion before applying O-16 default sort/group (`UX-095`).
    var pendingFolderDefaultOrderFor: URL?
    /// The Multi preview's page, from 0. Not saved: it follows the selection.
    var multiPreviewPage: Int {
        get { layoutStore.multiPreviewPage }
        set { layoutStore.multiPreviewPage = newValue }
    }
    /// Incremented by the pinned Styles target header's Library button to scroll Style Library to the top.
    var styleLibraryScrollRequest: Int {
        get { stylePreviewStore.libraryScrollRequest }
        set { stylePreviewStore.libraryScrollRequest = newValue }
    }
    /// Local masked style layer currently drilled into on `Styles › Look` (Plan 106 / Plan 107).
    /// Cleared automatically when `selection` changes, when `page` leaves `.looks`, or when the layer is removed.
    @Published var stylesDrilledMaskID: UUID? = nil {
        didSet {
            if oldValue != stylesDrilledMaskID { endPickingColour() }
        }
    }
    /// Picking a colour in the picture (`ColourPicking.swift`).
    @Published var colourPick: ColourPick?
    /// The colour whose controls are shown.
    @Published var selectedColour: UUID?
    /// The colour whose part of the picture is marked: until it is switched off, and while its Range or Feather is held.
    @Published var colourArea: ColourPick?
    @Published var heldColourArea: ColourPick?
    var colourPickTask: Task<Void, Never>? {
        didSet { teardownBag.track("colourPickTask", task: colourPickTask) }
    }
    /// The answer of Check Exposure for the file, edit and frame on screen (`ExposureCheckControls.swift`).
    @Published var exposureCheck: ShownExposureCheck?
    @Published var exposureCheckTask: Task<Void, Never>? {
        didSet { teardownBag.track("exposureCheckTask", task: exposureCheckTask) }
    }
    /// One-shot flag consumed by `StylesPanel` to jump straight to `+ Add Mask › Brush` presets (Plan 106 / Plan 108).
    @Published var pendingOpenBrushPresets: Bool = false

    /// The matching local mask layer in `grade.styleLayers` while drilled in on `Styles › Look`, else `nil`.
    var drilledLocalMaskLayer: StyleLayerDecision? {
        guard let id = stylesDrilledMaskID,
              let layer = followingStyles({ grade.styleLayers.first(where: { $0.id == id }) }),
              layer.mask != .whole else {
            return nil
        }
        return layer
    }

    /// Drills the `Styles › Look` inspector into the local mask layer `id`, selecting it and cancelling style hover preview.
    func drillIntoLocalMask(_ id: UUID) {
        stylesDrilledMaskID = id
        selectedStyleLayer = id
        StyleTileHoverController.shared.cancel(in: self)
    }

    /// Exits local-mask drill-in mode on `Styles › Look`, ending active brushing, click-masking, and depth-mask picking.
    func exitLocalMaskDrillIn() {
        endBrushing()
        setClickMaskEditing(false)
        endPickingDepthMask()
        if stylesDrilledMaskID != nil {
            stylesDrilledMaskID = nil
        }
    }

    /// Switches to `Styles › Look`, clears any local-mask drill-in, opens Style Library, and requests brush presets.
    func openLookBrushPresets() {
        if page != .looks {
            page = .looks
        }
        if stylesDrilledMaskID != nil {
            stylesDrilledMaskID = nil
        }
        LuttySectionRegistry.open("styles.library")
        pendingOpenBrushPresets = true
    }
    var previewFullscreen: Bool { !previewMode.showsEditorChrome }
    private(set) weak var previewWindow: NSWindow?
    private var requestedNativeFullscreen = false
    private var previewTransition: PreviewTransition?
    private var previewTransitionTimeout: Task<Void, Never>? {
        didSet { teardownBag.track("previewTransitionTimeout", task: previewTransitionTimeout) }
    }
    let teardownBag = KeyedTaskBag()

    private enum PreviewTransition { case entering, leaving }

    func connectPreviewWindow(_ window: NSWindow) {
        previewWindow = window
        quickLookOriginal.attach(to: window)
        let active = window.styleMask.contains(.fullScreen)
        if nativeFullscreen != active { updateNativeFullscreen(active, window: window) }
    }

    func updateNativeFullscreen(_ active: Bool, window: NSWindow) {
        guard previewWindow === window else { return }
        if nativeFullscreen != active { nativeFullscreen = active }
        if active, previewTransition == .entering {
            previewTransitionTimeout?.cancel()
            previewTransition = nil
            if requestedNativeFullscreen { previewMode = .fullscreen }
        } else if !active {
            previewTransitionTimeout?.cancel()
            previewTransition = nil
            requestedNativeFullscreen = false
            if previewFullscreen { previewMode = .editor }
        }
    }

    func togglePreviewFullscreen() {
        guard previewTransition == nil else { return }
        if previewFullscreen {
            leavePreviewFullscreen()
        } else if selection != nil {
            cancelStylePreview()
            if let window = previewWindow, window.isVisible, !nativeFullscreen {
                requestedNativeFullscreen = true
                transitionNativePreview(.entering, in: window)
            } else {
                previewMode = .fullscreen
            }
        }
    }

    func leavePreviewFullscreen() {
        if previewTransition == .entering { requestedNativeFullscreen = false }
        guard previewFullscreen else { return }
        if requestedNativeFullscreen, let window = previewWindow, window.isVisible {
            requestedNativeFullscreen = false
            transitionNativePreview(.leaving, in: window)
        } else {
            previewMode = .editor
        }
    }

    private func transitionNativePreview(_ direction: PreviewTransition, in window: NSWindow) {
        previewTransition = direction
        window.toggleFullScreen(nil)
        // AppKit can reject a transition. Restore a usable layout if no completion arrives.
        previewTransitionTimeout?.cancel()
        previewTransitionTimeout = Task { [weak self, weak window] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let window, window === previewWindow,
                  previewTransition == direction else { return }
            nativeFullscreen = window.styleMask.contains(.fullScreen)
            previewTransition = nil
            if direction == .entering, requestedNativeFullscreen, selection != nil {
                requestedNativeFullscreen = nativeFullscreen
                previewMode = .fullscreen
            } else {
                requestedNativeFullscreen = false
                previewMode = .editor
            }
        }
    }

    /// True while the Export tab is showing a Reel project's deliverable preview and transport (`HCI-A10`, `HCI-B2`).
    var isReelExportActive: Bool { page == .export && activeProject?.kind == .reel }

    /// True while the Export tab is showing a Talk & Composite project's deliverable preview and transport (`HCI-A10`, `HCI-B2`).
    var isCompositeExportActive: Bool { page == .export && activeProject?.kind == .composite }

    /// Explicit workspace facts fed to the shared Core column-layout resolver (`LuttyCore.PreviewLayout`).
    var columnLayoutInputs: LuttyCore.PreviewLayout.Inputs {
        let media: PreviewMediaKind = (collectionsActive || clipsActive) ? .none : PreviewMediaKind(url: selection)
        let durationReady = media == .video && isSourceDurationReady
        let compositeTray = isCompositeActive || isCompositeExportActive
        let layoutPage: String = (compositeTray || isReelExportActive) ? "unify" : page.automationName
        let activeRecordSection: RecordSection? = if compositeTray {
            .composite
        } else if page == .record {
            loadedRecord?.section == .stream ? .stream : .capture
        } else {
            nil
        }
        let activeRecordPhase: RecordPhaseKind? = (page == .record || compositeTray)
            ? (loadedRecord?.phase.kind ?? .idle) : nil
        return LuttyCore.PreviewLayout.Inputs(
            page: layoutPage,
            preferences: layout,
            mode: previewMode,
            media: media,
            hasLibraryMedia: (collectionsActive || clipsActive) ? false : showsTraySelector,
            hasStoredMoments: durationReady && hasStoredVisibleMoments,
            durationReady: durationReady,
            recordSection: activeRecordSection,
            recordPhase: activeRecordPhase,
            lanesOverride: surfaceLanesOverride,
            selectorOverride: effectiveSelectorOverride,
            cullActive: page == .media && cull.isCullMode,
            needsFullStrip: needsFullStrip
        )
    }

    /// Find Frames shows its candidates in the selector's place, and only choosing files fits the slim row.
    private var needsFullStrip: Bool { frameFinderOpen || traySelectorRole != .choose }

    /// Bounds-independent region eligibility, control placement and picture anchor for the current workspace state.
    var columnRegions: LuttyCore.PreviewLayout.Regions {
        LuttyCore.PreviewLayout.resolve(columnLayoutInputs)
    }

    var hasPhotoStyles: Bool { columnRegions.showsStyleCarousel }

    /// Where the fitted picture sits on the canvas (plan 57): on its bottom edge while the tray shows the clip's
    /// lanes or the media selector, and centred when it shows neither, with no media and in full-screen preview.
    /// Resolved through `LuttyCore.PreviewLayout.resolve` without evaluating stored moments (which do not affect
    /// `pictureAnchor`), so `Viewer.draw(in:)` never touches moment lookup. The viewer, the crop, brush, text and
    /// Retouch overlays and the Export frame all read it.
    var pictureAnchor: PictureAnchor {
        let compositeTray = isCompositeActive || isCompositeExportActive
        let layoutPage: String = (compositeTray || isReelExportActive) ? "unify" : page.automationName
        let activeRecordSection: RecordSection? = if compositeTray {
            .composite
        } else if page == .record {
            loadedRecord?.section == .stream ? .stream : .capture
        } else {
            nil
        }
        let activeRecordPhase: RecordPhaseKind? = (page == .record || compositeTray)
            ? (loadedRecord?.phase.kind ?? .idle) : nil
        return LuttyCore.PreviewLayout.resolve(LuttyCore.PreviewLayout.Inputs(
            page: layoutPage,
            preferences: layout,
            mode: previewMode,
            media: PreviewMediaKind(url: selection),
            hasLibraryMedia: showsTraySelector,
            recordSection: activeRecordSection,
            recordPhase: activeRecordPhase,
            lanesOverride: surfaceLanesOverride,
            selectorOverride: effectiveSelectorOverride,
            cullActive: page == .media && cull.isCullMode,
            needsFullStrip: needsFullStrip
        )).pictureAnchor
    }

    /// What a click in the shared media selector does on the current tab.
    var traySelectorRole: TraySelectorRole {
        let compositeTray = isCompositeActive || isCompositeExportActive
        let resolvedPage = (compositeTray || isReelExportActive) ? "unify" : page.automationName
        let section: RecordSection? = if compositeTray {
            .composite
        } else if page == .record {
            loadedRecord?.section == .stream ? .stream : .capture
        } else {
            nil
        }
        return TraySelectorRole(page: resolvedPage, recordSection: section)
    }

    /// The selector strip is shown whenever the library has media (or Unify has visible bundled examples,
    /// or Compose › Composite has discovered session takes), whatever the current tab's filters, so it keeps its
    /// place; a tab whose filters match nothing shows an empty strip. Hidden completely on Record (Capture / Stream).
    var showsTraySelector: Bool {
        if collectionsActive || clipsActive { return false }
        if frameFinderOpen && isVideo { return true }
        if page == .record { return false }
        if isCompositeActive || isCompositeExportActive {
            return !media.isEmpty || !(loadedRecord?.sessionTakeMediaURLs.isEmpty ?? true)
        }
        if !media.isEmpty { return true }
        return (page == .unify || isReelExportActive) && showExamples && !workflow.visibleMarkedMedia(visibleExamples).isEmpty
    }

    /// The media the shared selector lists on the current tab, in order: the library filter's files everywhere but
    /// Unify (whose browser keeps its own filters) and Record (which supports Library | Takes and In Composite filtering).
    var trayMedia: [URL] {
        switch traySelectorRole {
        case .choose:
            return visibleMedia
        case .storyboardMembership:
            return unifyVisibleMedia
        case .compositeSources:
            let pool = recordTrayState.scope == .takes ? filteredSessionTakes : visibleMedia
            guard recordTrayState.filterInCompositeOnly, let composite = loadedRecord?.composite else {
                return pool
            }
            return pool.filter { !composite.sources(matching: $0).isEmpty }
        case .recordAttachments:
            return recordTrayState.scope == .takes ? filteredSessionTakes : visibleMedia
        }
    }

    func doubleClickPreview() {
        guard page == .media, selection != nil else { return }
        togglePreviewFullscreen()
    }

    /// Opens Cloud AI in Cloud Edit mode pre-loaded with the current file/frame, honouring `ProjectTabPolicy` (Plan 114/116).
    func openCloudEdit(at editedTime: Double? = nil) {
        openCleanup(at: editedTime ?? playhead)
    }

    func openCleanup() { openCleanup(at: playhead) }

    func openCleanup(at editedTime: Double) {
        guard activeTabPolicy.isVisible(.generation), let selection, !cropEditing else { return }
        let sourceTime = if isVideo && isCaptureSession && sourceDuration == 0 {
            editedTime
        } else if isVideo {
            grade.timeline.sourceTime(at: editedTime, sourceDuration: sourceDuration)
        } else {
            nil as Double?
        }
        generation.openCleanup(source: selection, playhead: sourceTime, input: grade.input, rendering: grade.rendering,
                               technicalLUT: grade.input.isLog ? grade.technicalLook.flatMap { styleFiles[$0.id] } : nil,
                               exposure: grade.picture.exposure, warmth: grade.picture.warmth,
                               tint: grade.picture.tint)
        page = .generation
    }
    @Published var selection: URL? {
        // Enhance: a run for the previous file is cancelled and never lands (WorkspaceEnhance.swift).
        didSet {
            if oldValue != selection {
                lastMomentSkipTarget = nil
                if activeSectionCompare != nil { activeSectionCompare = nil }
                if page == .generation, generationLoaded, selection != nil { generation.clearJobPreview() }
                enhanceSelectionChanged()
                personalAutoSelectionChanged()
                retouchSelectionChanged()
                shotSelectionChanged()
                shotMatchSelectionChanged()
                quickLookOriginalSelectionChanged()
                clearBrushTileGuardNotice()
                endPickingColour()
                clearExposureCheck()
                if stylesDrilledMaskID != nil { stylesDrilledMaskID = nil }
                carouselSplitFocusSlide = nil
                exportSelectionChanged()
                if semanticLoaded {
                    semantic.refreshSuggestions(for: selection)
                    if let selected = selection,
                       GradeEngine.isVideo(selected),
                       let matchTime = semantic.consumePendingSeekTime(for: selected) {
                        if duration > 0 {
                            seek(to: matchTime, precise: true)
                        } else {
                            // `select(_:)` resets `duration = 0` before setting `selection` and then
                            // runs `loadVideo(_:)`, which drains `queuedSeek` once the player item attaches.
                            queueSeek(to: TimelineEdits.roundedTime(max(0, matchTime)), precise: true)
                            playhead = max(0, matchTime)
                        }
                    }
                }
                frameFXPreview.reset(jobs: jobs)
                if frameFinderLoaded {
                    frameFinder.handleSelectionChanged(to: selection)
                }
                if goToTimePresented {
                    goToTimePresented = false
                }
                if shotVolumePopoverPresented {
                    shotVolumePopoverPresented = false
                }
            }
        }
    }
    @Published var media: [URL] = [] {
        didSet {
            mediaRevision &+= 1
            sortedLibrary = nil
            invalidateMediaLists()
            refreshMediaCatalog(retryFailed: true)
            pictureFacts.changed.send()
            readNewCameraFacts()
        }
    }
    @Published var examples: [URL] = [] {
        didSet {
            exampleFiles = Set(examples)
            cachedExamples = nil
            refreshMediaCatalog()
            // Tutorial steps name their samples by base name; they resolve against the bundled examples.
            tutorials.examples = examples
        }
    }
    /// Tracks whether the user explicitly toggled `showExamples`, so opening a user folder does not override their choice (`UX-034`).
    var showExamplesExplicitlySet = false
    private var updatingShowExamplesDefault = false
    @Published var showExamples = true {
        didSet {
            if !updatingShowExamplesDefault && oldValue != showExamples {
                showExamplesExplicitlySet = true
            }
        }
    }

    /// Sets `showExamples` as an automatic default without marking it as an explicit user toggle (`UX-034`).
    func setShowExamplesDefault(_ value: Bool) {
        guard !showExamplesExplicitlySet, showExamples != value else { return }
        updatingShowExamplesDefault = true
        showExamples = value
        updatingShowExamplesDefault = false
    }
    /// The one library filter's search text and kind, with `workflow.mediaMarkFilter` its mark (`libraryFilter`).
    /// Media's inspector and the media selector's filters edit the same values; `visibleMedia` lists what they match.
    var mediaSearch: String {
        get { searchStore.mediaSearch }
        set {
            let oldValue = searchStore.mediaSearch
            guard newValue != oldValue else { return }
            searchStore.mediaSearch = newValue
            invalidateMediaLists()
            // Search also matches saved place names, which need capture info. Read it only when search starts or
            // ends, not on every keystroke.
            if newValue.isEmpty != oldValue.isEmpty,
               !placeNames.savedNames.isEmpty || mediaCatalog.phase != .idle {
                refreshMediaCatalog()
            }
            if semanticLoaded {
                semantic.updateTextQuery(newValue, library: pictures)
            }
        }
    }
    @Published var mediaKind = MediaKind.all { didSet { invalidateMediaLists() } }
    @Published var mediaSort = MediaSort.name {
        didSet {
            if oldValue != mediaSort, mediaSort != .relevance, semanticLoaded, semantic.similarAnchor != nil {
                semantic.clearSimilar(restoreSort: false)
            }
            mediaOrderChanged(oldValue != mediaSort)
        }
    }
    @Published var mediaGroup = MediaGroup.none { didSet { mediaOrderChanged(oldValue != mediaGroup) } }
    /// Metadata filters, applied before sorting and grouping. Session-only, like search.
    @Published var mediaFilter = MediaFilterState() {
        didSet {
            mediaOrderChanged(oldValue != mediaFilter)
            if mediaFilter.flag == .accidental {
                cull.ensureAnalyzedForAccidentalFilter()
            } else if oldValue.flag == .accidental, !cull.isCullMode {
                cull.cancelAnalysis()
            }
        }
    }
    /// Capture metadata for the catalog-backed sorts, groups and filters, loaded only while one is chosen.
    let mediaCatalog = MediaCatalog()
    /// On-demand capture metadata for text token overlays when `mediaCatalog` has not read an item yet.
    let textTokenMetadata = TextTokenMetadataStore()
    /// Saved place names and opt-in serial reverse-geocoding for rounded media coordinates (plan 53).
    let placeNames = PlaceNameStore()
    private var placeNameSettingsObserver: AnyCancellable?
    private var placeNameRevisionObserver: AnyCancellable?
    @Published var includeSubfolders = false
    var styleSearch: String {
        get { searchStore.styleSearch }
        set {
            if searchStore.styleSearch != newValue {
                searchStore.styleSearch = newValue
            }
        }
    }
    /// Focus Search (⌘F), for the one search field it targets. That field clears it once it has focused.
    @Published var searchFocusRequest: SearchFocusRequest?
    @Published var styleCollection: StyleCollection?
    let workflow = WorkflowStore()
    /// Camera stars, and RAW and JPEG files shown as one picture. Logic is in WorkspacePictures.swift.
    let pictureFacts = PictureFacts()
    /// Cull mode (plan 51): analysis, filters, burst stacks and the viewer HUD. Logic is in WorkspaceCull.swift.
    private(set) lazy var cull: CullController = {
        let controller = CullController(workspace: self)
        cullModeObserver = controller.$isCullMode
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.objectWillChange.send() }
            }
        return controller
    }()
    /// Clip-version stacks (plan 53): duplicate & trim detection, confirmation, and stack browsing.
    private(set) lazy var versions: MediaVersionsController = MediaVersionsController(workspace: self)
    /// Automatic Moments (plan 54): cached signal lookup, background analysis, and Play Moments Only.
    private(set) var momentsLoaded = false
    private(set) lazy var moments: MomentsController = {
        momentsLoaded = true
        return MomentsController(workspace: self)
    }()
    /// On-device transcript editing and filler/pause review (Plan 20).
    private(set) lazy var transcript = TranscriptController(workspace: self)
    /// Visual similarity search (plan 50 Stage 1): Find Similar via Apple Vision.
    private(set) var semanticLoaded = false
    private(set) lazy var semantic: SemanticSearchController = {
        semanticLoaded = true
        return SemanticSearchController(workspace: self)
    }()
    /// Quick Look panel for unmodified original preview (`⌘Y`, plan 53 / 94).
    private(set) lazy var quickLookOriginal = QuickLookOriginalController(workspace: self)
    /// Holds `editHistory` and sends each new value.
    let editHistoryChanges = CurrentValueSubject<EditHistory, Never>(EditHistory(
        limit: LuttySettings.shared.historyMaxEntries,
        coalesceWindow: .milliseconds(LuttySettings.shared.historyCoalesceMs)
    ))
    var editHistory: EditHistory {
        get { editHistoryChanges.value }
        set {
            // Later ticks of one drag merge into its entry, so nothing that lists the history changes.
            if !quietSliderTick || !newValue.hasSameEntries(as: editHistoryChanges.value) { objectWillChange.send() }
            editHistoryChanges.value = newValue
            if !applyingEditHistory, lastCommandNotice != nil {
                lastCommandNotice = nil
            }
        }
    }
    @Published var showEditHistory = false
    var applyingEditHistory = false
    var editIntent: (label: String, scope: EditScope, resetCuts: Bool, leavesTimedItems: Bool, mergeKey: String?)?
    let posters = MediaPosters()
    var posterCache = PinnedLRUCache<URL>()
    let rawPreviewCache = RawPreviewStore()
    /// What the last scan of `currentFolder` found. Anything else in `media` was added from elsewhere.
    var folderFiles: Set<URL> = []
    /// Files the person added themselves. Opening another folder keeps them.
    var individuallyAddedFiles: Set<URL> = []
    /// Files the person took out of the project, which reading the folder leaves out.
    @Published var removedMedia: [URL] = []
    var currentFolder: URL? {
        didSet {
            if let folder = currentFolder, folder != oldValue, !isCaptureSession {
                LuttySettings.shared.markFirstRunStepCompleted("openFolder")
            }
        }
    }
    var folderScan: Task<(urls: [URL], dates: [URL: Date]), Error>? {
        didSet {
            if let task = folderScan {
                teardownBag.storeCleanup("folderScan") { task.cancel() }
            } else {
                teardownBag.removeCleanup("folderScan")
            }
        }
    }
    var folderScanRequest = 0
    var requestedFolder: URL?
    var mediaDates: [URL: Date] = [:] { didSet { sortedLibrary = nil } }
    /// The folder being read, and what it interrupted.
    var folderOpening: FolderOpening?
    var mediaInfoRevision: Int {
        get { searchStore.mediaInfoRevision }
        set {
            if searchStore.mediaInfoRevision != newValue {
                searchStore.mediaInfoRevision = newValue
            }
        }
    }
    var pendingPosters: Set<URL> = []
    /// URLs currently displaying a provisional Quick Look thumbnail pending Lutty's authoritative poster.
    var provisionalPosters: Set<URL> = []
    /// The last file added to or removed from the selection; shift-click extends from it, or from the current
    /// file when there is none.
    var selectionAnchor: URL?
    private var cachedMedia: [URL]?
    private var cachedMarkedMedia: (revision: Int, urls: [URL])?
    private var cachedExamples: [URL]?
    /// Counts changes to `media`, for facts derived from the whole library.
    private(set) var mediaRevision = 0
    private var cachedPickedMedia: (media: Int, marks: Int, urls: [URL])?
    private var cachedVersionablePair: (media: Int, value: Bool)?
    private var listPositions = ListPositionCache<URL>(limit: 6)
    /// `examples` as a set, kept by its observer.
    private(set) var exampleFiles: Set<URL> = []
    /// The whole library in the current ungrouped order, before search and kind, so typing never sorts.
    private var sortedLibrary: SortedLibrary?

    private struct SortedLibrary {
        let sort: MediaSort
        let direction: MediaGrouping.SortDirection
        let usesCatalog: Bool
        /// The metadata the order was made from, or nil for Name and Modified, which read only `media` and
        /// `mediaDates`; those clear the order themselves.
        let catalogRevision: Int?
        let urls: [URL]
    }

    func invalidateMediaLists() {
        cachedMedia = nil
        cachedMarkedMedia = nil
        cachedExamples = nil
        if sortedLibrary?.catalogRevision != nil { sortedLibrary = nil }
    }

    /// The order and the lists depend on camera stars and on which files are one picture.
    func pictureListChanged() {
        sortedLibrary = nil
        cachedPickedMedia = nil
        invalidateMediaLists()
    }

    /// Five-star pictures in the whole library, in library order.
    var pickedMedia: [URL] {
        let marks = workflow.markRevision
        if let cachedPickedMedia, cachedPickedMedia.media == mediaRevision, cachedPickedMedia.marks == marks {
            return cachedPickedMedia.urls
        }
        let urls = pictures.filter { workflow.mark(for: $0) == .pick }
        cachedPickedMedia = (mediaRevision, marks, urls)
        return urls
    }

    /// True when the open library contains at least two non-Matroska videos that could form clip-version stacks.
    var hasVersionableVideoPair: Bool {
        if let cachedVersionablePair, cachedVersionablePair.media == mediaRevision { return cachedVersionablePair.value }
        var videos = media.lazy.filter { MediaFormats.isVideo($0) && !MediaFormats.isMatroska($0) }.makeIterator()
        let value = videos.next() != nil && videos.next() != nil
        cachedVersionablePair = (mediaRevision, value)
        return value
    }

    /// First position of each file in `urls`, for lookups made on every render.
    func positions(in urls: [URL]) -> [URL: Int] {
        listPositions.positions(in: urls)
    }

    /// Whether the library or the bundled examples list the file.
    func listsMedia(_ url: URL) -> Bool {
        exampleFiles.contains(url) || positions(in: media)[url] != nil
    }

    private func mediaOrderChanged(_ changed: Bool) {
        guard changed else { return }
        invalidateMediaLists()
        refreshMediaCatalog()
        if !isCaptureSession, placeNames.isLookupEnabled, mediaCatalog.phase == .finished, mediaCatalogNeeded {
            resolvePlaceNamesIfNeeded()
        }
    }

    var visibleMedia: [URL] {
        // Ensure SwiftUI Observation tracks `mediaSearch` even when serving the cached list.
        _ = searchStore.mediaSearch
        let sorted: [URL]
        if let cachedMedia {
            sorted = cachedMedia
        } else {
            sorted = filteredMedia(pictures, isLibrary: true)
            cachedMedia = sorted
        }
        guard workflow.mediaMarkFilter != nil else { return sorted }
        let revision = workflow.markRevision
        if let cachedMarkedMedia, cachedMarkedMedia.revision == revision { return cachedMarkedMedia.urls }
        let marked = workflow.visibleMarkedMedia(sorted)
        cachedMarkedMedia = (revision, marked)
        return marked
    }

    /// The one library filter: search, kind and mark. Media's metadata filters (`mediaFilter`) apply on top.
    var libraryFilter: LibraryFilter {
        LibraryFilter(search: mediaSearch, kind: mediaKind.filterKind, mark: workflow.mediaMarkFilter)
    }

    /// Whether any filter hides part of the library, including Media's metadata filters.
    var libraryFiltersActive: Bool {
        libraryFilter.isActive || !mediaFilter.isEmpty || (semanticLoaded && semantic.similarAnchor != nil)
    }

    /// Shows the whole library again. The selection does not change.
    func clearLibraryFilters() {
        if !mediaSearch.isEmpty { mediaSearch = "" }
        if mediaKind != .all { mediaKind = .all }
        if workflow.mediaMarkFilter != nil { workflow.mediaMarkFilter = nil }
        if !mediaFilter.isEmpty { mediaFilter = MediaFilterState() }
        if semanticLoaded && semantic.similarAnchor != nil { semantic.clearSimilar() }
        if semanticLoaded { semantic.clearTextQuery() }
    }

    /// Selected files that the filters hide. They stay selected and are included when the selection is used.
    var hiddenSelectionCount: Int {
        guard !batchSelection.isEmpty else { return 0 }
        let shown = positions(in: visibleMedia)
        return LibrarySelection.hiddenCount(batchSelection) { shown[$0] != nil }
    }

    /// "12 selected (3 hidden by filters)".
    var selectionSummary: String {
        LibrarySelection.summary(selected: batchSelection.count, hidden: hiddenSelectionCount)
    }

    /// What a command acts on: the selection when there is one, otherwise the file on screen.
    var selectedTargets: Set<URL> { LibrarySelection.targets(current: selection, selection: batchSelection) }

    /// True when the env-gated hybrid filename+semantic text search branch is active in `filteredMedia`.
    var isHybridTextSearchActive: Bool {
        semanticLoaded
            && semantic.similarAnchor == nil
            && !mediaSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && semantic.isTextSearchAvailable
            && (!semantic.isSearchingText || !semantic.textMatches.isEmpty)
    }

    /// Existing filename / saved-place search predicate shared by standard and hybrid text filtering.
    func filenameOrPlaceMatches(_ url: URL, search: String) -> Bool {
        guard !search.isEmpty else { return true }
        if url.itemName.localizedCaseInsensitiveContains(search) { return true }
        // Only saved place names match, never coordinates.
        guard !placeNames.savedNames.isEmpty,
              let place = placeNames.savedName(for: mediaCatalog.metadata(for: url)) else {
            return false
        }
        return place.localizedCaseInsensitiveContains(search)
    }

    /// `pictures` in the current ungrouped order, or nil when the order depends on the filtered set (groups and
    /// metadata filters) or on analysis results that change without a list change.
    private func libraryInOrder() -> [URL]? {
        let usesCatalog = mediaCatalogNeeded
        let order = mediaSort.order
        let readsOnlyScanFacts = !usesCatalog || order == .name || order == .modified
        guard !usesCatalog || (mediaGroup == .none && mediaFilter.isEmpty),
              readsOnlyScanFacts || order == .captured || order == .duration || order == .size else { return nil }
        let direction = mediaSortDirection
        let catalogRevision = readsOnlyScanFacts ? nil : mediaCatalog.revision
        if let sortedLibrary, sortedLibrary.sort == mediaSort, sortedLibrary.direction == direction,
           sortedLibrary.usesCatalog == usesCatalog, sortedLibrary.catalogRevision == catalogRevision {
            return sortedLibrary.urls
        }
        let urls: [URL]
        if !usesCatalog {
            urls = LibraryListing.scanOrder(pictures, modified: mediaSort == .modified ? mediaDates : nil)
        } else if readsOnlyScanFacts {
            urls = MediaGrouping.sort(pictures.map { MediaGrouping.Item(url: $0, modificationDate: mediaDates[$0]) },
                                      by: order, direction: direction).map(\.url)
        } else {
            urls = catalogOrdered(pictures)
        }
        sortedLibrary = SortedLibrary(sort: mediaSort, direction: direction, usesCatalog: usesCatalog,
                                      catalogRevision: catalogRevision, urls: urls)
        return urls
    }

    private func filteredMedia(_ urls: [URL], isLibrary: Bool = false) -> [URL] {
        if semanticLoaded, let anchor = semantic.similarAnchor, !semantic.isFinding || !semantic.rankedMatches.isEmpty {
            let kindFilter = LibraryFilter(search: "", kind: mediaKind.filterKind)
            let available = Set(urls)
            var ordered: [URL] = []
            ordered.reserveCapacity(1 + semantic.rankedMatches.count)
            var seen: Set<URL> = []
            if available.contains(anchor),
               kindFilter.matches(name: anchor.itemName, isVideo: GradeEngine.isVideo(anchor), mark: .unmarked),
               seen.insert(anchor).inserted {
                ordered.append(anchor)
            }
            for match in semantic.rankedMatches {
                let url = match.url
                guard available.contains(url),
                      seen.insert(url).inserted,
                      kindFilter.matches(name: url.itemName, isVideo: GradeEngine.isVideo(url), mark: .unmarked) else {
                    continue
                }
                ordered.append(url)
            }
            return ordered
        }
        if isHybridTextSearchActive {
            let kindFilter = LibraryFilter(search: "", kind: mediaKind.filterKind)
            let search = mediaSearch
            var urlByStandardized: [URL: URL] = [:]
            urlByStandardized.reserveCapacity(urls.count)
            for url in urls {
                urlByStandardized[url.standardizedFileURL] = url
            }
            let filenameMatches = urls.filter { filenameOrPlaceMatches($0, search: search) }
            let scopedSemanticMatches = semantic.textMatches.filter {
                urlByStandardized[$0.url.standardizedFileURL] != nil
            }
            let merged = SemanticRanking.mergeHybrid(
                filenameMatches: filenameMatches,
                semanticMatches: scopedSemanticMatches
            )
            var ordered: [URL] = []
            ordered.reserveCapacity(merged.count)
            var seen: Set<URL> = []
            for match in merged {
                guard let url = urlByStandardized[match.url.standardizedFileURL],
                      seen.insert(url).inserted,
                      kindFilter.matches(name: url.itemName, isVideo: GradeEngine.isVideo(url), mark: .unmarked) else {
                    continue
                }
                ordered.append(url)
            }
            return ordered
        }
        // Mark filtering is cached separately in `visibleMedia`, because marks change without a list change.
        let filter = LibraryFilter(search: "", kind: mediaKind.filterKind)
        let search = mediaSearch
        func matches(_ url: URL) -> Bool {
            guard filter.matches(name: url.itemName, isVideo: GradeEngine.isVideo(url), mark: .unmarked) else {
                return false
            }
            return filenameOrPlaceMatches(url, search: search)
        }
        if isLibrary, let ordered = libraryInOrder() {
            return search.isEmpty && !filter.isActive ? ordered : ordered.filter { matches($0) }
        }
        let filtered = urls.filter { matches($0) }
        // Name and Modified without a group or metadata filter keep the immediate scan-based order.
        if mediaCatalogNeeded { return catalogOrdered(filtered) }
        return LibraryListing.scanOrder(filtered, modified: mediaSort == .modified ? mediaDates : nil)
    }

    var visibleExamples: [URL] {
        // Ensure SwiftUI Observation tracks `mediaSearch` even when serving the cached list.
        _ = searchStore.mediaSearch
        if let cachedExamples { return cachedExamples }
        let result = filteredMedia(examples)
        cachedExamples = result
        return result
    }

    func mediaTitle(_ url: URL) -> String {
        let name = url.itemStem
        guard exampleFiles.contains(url) else { return name }
        return switch name {
        case "Lavender-Rec709": "Lavender · Rec.709"
        case "Lavender-Stereo-Demo": "Lavender · Stereo"
        case "Pacific-Arena-Cove-Stereo": "Pacific Ocean · Stereo"
        case "Lavender-SLog3-Cine-Derived": "Lavender · S-Log3"
        case "SLog3-Cine-MovingChart": "Moving colour chart"
        case "Sony-a7IV": "Sony a7 IV · RAW"
        case "Sony-RX100V-Flower": "Sony RX100 V · RAW"
        default: url.itemStem
        }
    }

    @Published var looks: [Cube] = [] {
        didSet {
            cachedStyleList = nil
            cachedRepeatedStyleTitles = nil
        }
    }
    private var cachedStyleList: (collection: StyleCollection?, search: String, styles: [Cube], repeated: Set<String>)?
    private var cachedRepeatedStyleTitles: Set<String>?
    /// Titles shared by two or more of the built-in and imported styles.
    var repeatedStyleTitles: Set<String> {
        if let cachedRepeatedStyleTitles { return cachedRepeatedStyleTitles }
        let titles = EditorLabels.repeatedTitles((stockStyles + looks).map(\.title))
        cachedRepeatedStyleTitles = titles
        return titles
    }
    @Published var customStyles: [CustomAdjustmentStyle] = []
    @Published var unsupportedStyles: [URL: String] = [:]
    let stockStyles = StockLook.allCases.filter { $0 != .natural }.map { Cube(stock: $0) }
    let originalStyleID = UUID()
    var styleHoverPreview: StyleHoverPreview? {
        get { stylePreviewStore.hover }
        set { stylePreviewStore.hover = newValue }
    }
    private var pendingStylePreviewID: UUID?
    var hasPendingStylePreview: Bool { pendingStylePreviewID != nil }
    private var styleHoverTask: Task<Void, Never>? {
        didSet { teardownBag.track("styleHoverTask", task: styleHoverTask) }
    }
    @Published var selectedStyleLayer: UUID? {
        didSet {
            if let picking = depthSession.depthMaskPickLayerID, picking != selectedStyleLayer {
                endPickingDepthMask()
            }
            if oldValue != selectedStyleLayer {
                if let id = selectedStyleLayer,
                   let layer = displayedStyleLayer(withID: id),
                   layer.mask == .smart,
                   let config = layer.smartMask,
                   config.kind == .click {
                    smartMaskSession.clickMaskEditing = config.prompts.isEmpty
                    if !smartMaskSession.clickMaskEditing {
                        clearClickHoverPreview()
                    }
                } else {
                    if smartMaskSession.clickMaskEditing {
                        smartMaskSession.clickMaskEditing = false
                    }
                    clearClickHoverPreview()
                }
            }
        }
    }
    /// The Styles slider drag in progress, from its mouse-down to its mouse-up. While it is set, a continuous
    /// change is one Undo entry and one Automation step for the whole drag, however long it pauses, and the next
    /// drag starts new ones however soon it follows. Keys and scrolling keep the 650 ms rule.
    private(set) var sliderGesture: UInt64?
    private var lastSliderGesture: UInt64 = 0

    func sliderEditing(_ editing: Bool) {
        if editing {
            lastSliderGesture += 1
            sliderGesture = lastSliderGesture
            personalAutoSliderEditingBegan()
        } else {
            sliderGesture = nil
        }
        automation.sliderEditing(editing)
        sliderTickKey = nil
        if !editing {
            if hadQuietSliderTicks {
                hadQuietSliderTicks = false
                objectWillChange.send()
            }
            menuRefresh.sliderEnded()
            personalAutoSliderEditingEnded()
        }
    }

    /// What the window outside the Inspector shows about the open file's edits.
    private struct SliderTickSummary: Equatable {
        let edited: Bool
        let line: EditsLineSummary
        let scopes: Set<EditScope>
        let brushMask: StyleMaskMode?
    }

    /// True while `grade` takes a drag's later ticks on one Styles or Picture slider. Those reach only the views
    /// that read `grade` (`OpenEditStore`). The first tick, the drag's end and every other change publish
    /// `objectWillChange` as usual.
    private var quietSliderTick = false
    private var hadQuietSliderTicks = false
    /// True while `grade` takes the result of Auto in Cull, which shows it only in the picture. Like a quiet slider tick,
    /// it reaches the views that read `grade` and redraws the picture, and not the rest of the window.
    private var takesAutoQuietly = false
    private var sliderTickKey: String?
    private var sliderTickSummary: SliderTickSummary?
    private var sliderTickTimeline: NLETimelineSnapshot?
    /// Changes with the timeline's badges during a slider drag, when no `objectWillChange` announces them.
    var timelineBadgeRevision: Int { editStore.timelineBadgeRevision }

    /// Reads `grade` without redrawing the calling view on a drag's quiet ticks. Only for values that
    /// `SliderTickSummary` covers or a slider cannot change; the next `objectWillChange` refreshes them.
    func ignoringSliderTicks<Value>(_ body: () -> Value) -> Value {
        editStore.ignoringReads(body)
    }

    /// As `ignoringSliderTicks`, for values from the style layers: a drag on a style's own slider still redraws the
    /// calling view, and a picture adjustment's does not.
    func followingStyles<Value>(_ body: () -> Value) -> Value {
        _ = editStore.styleTickRevision
        return editStore.ignoringReads(body)
    }

    private func isQuietSliderTick(from original: Grade, to next: Grade) -> Bool {
        // The button check keeps a slider that never reports its end from holding the window back.
        guard sliderGesture != nil, NSEvent.pressedMouseButtons & 1 != 0, editIntent == nil, !switchingMedia,
              !applyingEditHistory, tutorials.run == nil, !multiPreview.isActive,
              let key = continuousEditKey(from: original, to: next),
              !key.hasPrefix("picture.depth."),
              ["picture.", "shotPicture.", "layerAdj.", "strength.", "glow.", "grain.", "halation."]
                .contains(where: { key.hasPrefix($0) }) else {
            sliderTickKey = nil
            return false
        }
        defer { sliderTickKey = key }
        return sliderTickKey == key
    }

    private func updateSliderTickSummary(quiet: Bool) {
        guard let sliderTickKey, let selection else { return }
        if quiet, !sliderTickKey.hasPrefix("picture."), !sliderTickKey.hasPrefix("shotPicture.") {
            editStore.styleTickRevision += 1
        }
        let regions = columnRegions
        let timeline = regions.showsLanes && regions.transport == .clip ? nleTimelineSnapshot(playheadTime: 0) : nil
        if quiet, timeline != sliderTickTimeline { editStore.timelineBadgeRevision += 1 }
        sliderTickTimeline = timeline
        let input = editSummaryInput
        let summary = SliderTickSummary(edited: isEdited(selection), line: EditSummaryGenerator.editsLine(for: input),
                                        scopes: EditSummaryGenerator.editedScopes(for: input),
                                        brushMask: activeBrushMask)
        if quiet {
            hadQuietSliderTicks = true
            if summary != sliderTickSummary { objectWillChange.send() }
        }
        sliderTickSummary = summary
    }
    private(set) lazy var menuRefresh = MenuRefresh(workspace: self)
    @Published var selectedTextOverlay: UUID? {
        didSet {
            if selectedTextOverlay != nil { keepOnlyTimelineSelection(.title) }
            if case .textOverlay(let id) = videoEditDrillTarget, id != selectedTextOverlay {
                videoEditDrillTarget = selectedTextOverlay.map { .textOverlay($0) } ?? .clip
            }
        }
    }
    @Published var styleBrush = StyleBrushSettings(defaults: LuttySettings.shared.brushDefaults) {
        didSet {
            if styleBrush.enabled { endPickingColour() }
        }
    }
    /// Transient notice shown when the user clicks a Style Library tile while actively brush painting.
    @Published var brushTileGuardNotice: String?
    var brushTileGuardTask: Task<Void, Never>? {
        didSet { teardownBag.track("brushTileGuardTask", task: brushTileGuardTask) }
    }
    /// Maps recent `"Brush Stroke"` / `"Refine Mask Brush"` edit-history entry IDs to the layer they painted,
    /// so `undoLastBrushStroke(for:)` can invoke real `Undo` (preserving Redo) when the top entry belongs to that layer.
    var brushStrokeHistoryLayerByEntryID: [UUID: UUID] = [:]
    var brushStrokeHistoryEntryOrder: [UUID] = []
    /// True while Auto Style Controls measures the picture.
    @Published var styleAutoRunning = false
    /// The last Auto Style Controls result, kept so the panel can explain each value.
    @Published var styleAutoReport: StyleAutoReport?
    var styleAutoTask: Task<Void, Never>? {
        didSet { teardownBag.track("styleAutoTask", task: styleAutoTask) }
    }
    /// Set while Auto Style Controls commits, so a recording stores the method and controls, not the numbers.
    var recordedStyleAuto: (method: StyleAutoMethod, controls: Set<StyleAutoControl>)?
    var recordedEnhance: EnhanceRecording?

    var activeBrushMask: StyleMaskMode? {
        guard page == .looks, styleBrush.enabled, sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        return ignoringSliderTicks {
            grade.styleLayers.first {
                $0.id == selectedStyleLayer && ($0.mask.usesBrush || $0.mask == .smart)
                    && $0.enabled && $0.hasActiveContent
            }?.mask
        }
    }

    var brushEditing: Bool { activeBrushMask != nil }

    var styleLayerChoices: [StyleLayerChoice] {
        (stockStyles + looks).compactMap { cube in
            styleToken(cube).map { StyleLayerChoice(id: $0, title: cube.title) }
        }
    }

    var importedLayerStyles: [String: Cube] {
        Dictionary(uniqueKeysWithValues: looks.compactMap { cube in
            styleFiles[cube.id].map { ($0.path, cube) }
        })
    }

    var currentFraming: PictureFraming {
        PictureFraming(source: CGRect(origin: .zero, size: sourceSize), geometry: grade.geometry)
    }

    var activeFraming: PictureFraming {
        PictureFraming(source: CGRect(origin: .zero, size: sourceSize), geometry: activeGeometry)
    }

    /// The delivered canvas fitted into the preview canvas, in its top-left coordinates (SwiftUI's).
    /// While cropping, uses zoom 1 and no pan over the draft framing's canvas; otherwise respects the viewer's
    /// live `zoom` and `pan` so brushing stays aligned while zoomed and panned.
    func fittedCanvasFrame(in pointSize: CGSize, displayScale: CGFloat) -> CGRect {
        let canvas = (cropEditing ? activeFraming : currentFraming).canvas.size
        let drawable = viewerMetrics.resolvedDrawableSize(for: pointSize, displayScale: displayScale)
        guard drawable.width > 0, drawable.height > 0,
              pointSize.width > 0, pointSize.height > 0 else { return .zero }
        let activeZoom: Double
        let pixelPan: CGSize
        if cropEditing {
            activeZoom = 1
            pixelPan = .zero
        } else {
            activeZoom = zoom
            let scaleX = drawable.width / pointSize.width
            let scaleY = drawable.height / pointSize.height
            pixelPan = CGSize(width: pan.width * scaleX, height: pan.height * scaleY)
        }
        guard let fit = PictureFit(extent: CGRect(origin: .zero, size: canvas), in: drawable,
                                   zoom: activeZoom, pan: pixelPan, anchor: pictureAnchor),
              let projected = fit.projected(to: pointSize) else { return .zero }
        return projected.flippedFrame
    }

    /// Adds the strokes of one brush gesture to the selected layer in a single labeled undoable edit, so a drag
    /// split where it leaves the picture is still one Undo and one Automation step. When Sticky Object mode is
    /// active, routes completed strokes into the pending sticky-object conversion path instead of appending paint strokes.
    func addStroke(_ strokes: [StyleBrushStroke]) {
        guard !strokes.isEmpty, brushEditing else { return }
        if styleBrush.stickyObject {
            handleStickyBrushStrokes(strokes)
            return
        }
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == selectedStyleLayer }) else { return }
        let targetLayer = grade.styleLayers[index]
        let label = targetLayer.mask == .smart ? "Refine Mask Brush" : "Brush Stroke"
        let strokeTime = isVideo ? currentSmartMaskSourceTime : nil
        let strokeSegment = isVideo ? TimelineSegment.containing(playhead, in: timelineSegments)?.id : nil
        let stampedStrokes = strokes.map { stroke -> StyleBrushStroke in
            var copy = stroke
            if copy.sourceTime == nil { copy.sourceTime = strokeTime }
            if copy.segmentID == nil { copy.segmentID = strokeSegment }
            return copy
        }
        var next = grade
        next.styleLayers[index].strokes.append(contentsOf: stampedStrokes)
        edit(label, scope: .styles, grade: next)
        if let entryID = editHistory.availability(.undo).entry?.id {
            brushStrokeHistoryLayerByEntryID[entryID] = targetLayer.id
            brushStrokeHistoryEntryOrder.append(entryID)
            if brushStrokeHistoryEntryOrder.count > 200 {
                let evicted = brushStrokeHistoryEntryOrder.removeFirst()
                brushStrokeHistoryLayerByEntryID.removeValue(forKey: evicted)
            }
        }
    }
    @Published var copyStyleInput = false
    @Published var styleNotice: String?
    let styleThumbnails = StyleThumbnailRenderer()
    @Published private(set) var styleThumbnailGeneration = 0
    func invalidateStyleThumbnails() {
        styleThumbnailGeneration += 1
        let generation = styleThumbnailGeneration
        Task { [styleThumbnails] in await styleThumbnails.reset(to: generation) }
    }
    @Published var exportPreviewPlan: ProductionExport.Plan?
    /// The output of the chosen export set to show on the stage. Nil shows the first one the file can make.
    @Published var exportSetPreviewMemberID: UUID?
    var exportPreviewSource: URL?
    let previewEngine = GradeEngine()
    var frameRevision = 0
    struct AutoAnalysisKey: Hashable {
        let source: URL?
        let modified: Date?
        let input: InputProfile
        let mode: AutoMode
        let technical: UUID?
        let rawLensCorrection: Bool
        let retouch: [RetouchSpot]
        let retouchOperations: [RetouchOperation]

        func hash(into hasher: inout Hasher) {
            hasher.combine(source)
            hasher.combine(modified)
            hasher.combine(input)
            hasher.combine(mode)
            hasher.combine(technical)
            hasher.combine(rawLensCorrection)
            for spot in retouch {
                hasher.combine(spot.id)
                hasher.combine(spot.mode)
                hasher.combine(spot.center.x)
                hasher.combine(spot.center.y)
                hasher.combine(spot.radius)
                hasher.combine(spot.feather)
                hasher.combine(spot.opacity)
                hasher.combine(spot.sourceOffset.x)
                hasher.combine(spot.sourceOffset.y)
            }
            for operation in retouchOperations {
                hasher.combine(operation.id)
                hasher.combine(operation.tool)
                hasher.combine(operation.visible)
                hasher.combine(operation.opacity)
                hasher.combine(operation.start)
                hasher.combine(operation.end)
                switch operation {
                case .spot(let spot):
                    hasher.combine(0)
                    hasher.combine(spot.center.x)
                    hasher.combine(spot.center.y)
                    hasher.combine(spot.radius)
                    hasher.combine(spot.sourceOffset.x)
                    hasher.combine(spot.sourceOffset.y)
                case .stroke(let stroke):
                    hasher.combine(1)
                    hasher.combine(stroke.points.count)
                    hasher.combine(stroke.points.first)
                    hasher.combine(stroke.points.last)
                    hasher.combine(stroke.radius)
                    hasher.combine(stroke.hardness)
                    hasher.combine(stroke.flow)
                    hasher.combine(stroke.strength)
                    hasher.combine(stroke.sourceTransform)
                    hasher.combine(stroke.sourceOffset?.x)
                    hasher.combine(stroke.sourceOffset?.y)
                case .patch(let patch):
                    hasher.combine(2)
                    hasher.combine(patch.contour.count)
                    hasher.combine(patch.sourceOffset.x)
                    hasher.combine(patch.sourceOffset.y)
                    hasher.combine(patch.feather)
                    hasher.combine(patch.mode)
                }
            }
        }
    }
    struct AutoTaskKey: Equatable {
        let analysis: AutoAnalysisKey
        let needsAdjustment: Bool
    }
    private var autoResults: [AutoAnalysisKey: AutoAdjustment] = [:]
    private var autoResultsOrder: [AutoAnalysisKey] = []
    var loadedAutoKey: AutoAnalysisKey?
    /// Drops Auto results measured through technical LUTs whose file was reloaded. Their identity is unchanged.
    func forgetAutoResults(technical ids: Set<UUID>) {
        autoResults = autoResults.filter { key, _ in key.technical.map { !ids.contains($0) } ?? true }
        autoResultsOrder.removeAll { key in key.technical.map { ids.contains($0) } ?? false }
        if let technical = loadedAutoKey?.technical, ids.contains(technical) { loadedAutoKey = nil }
    }
    // Personal Auto (WorkspacePersonalAuto.swift). Rendering uses only the grade's stored `autoBias`.
    /// The Picture values each item's nudge is measured from, for this session.
    var personalAutoBaselines: [URL: PersonalAutoBaseline] = [:]
    /// The selected item's resolved My Auto preference, read off the main thread.
    @Published var personalAutoPreference: PersonalAutoPreference?
    @Published var personalAutoReview: PersonalAutoReview?
    @Published var personalAutoNotice: String?
    @Published var personalAutoSuggestion: AutoBiasSuggestion?
    @Published var personalAutoBatchUpdating = false
    @Published var personalAutoBatchSummary: String?
    /// Increment for each edit request and each preference refresh, so a read that finishes late is dropped.
    var personalAutoRequest = 0
    var personalAutoPreferenceRequest = 0
    var personalAutoBatchRequest = 0
    var personalAutoSuggestionRequest = 0
    var personalAutoPendingSuggestionAsset: URL?
    var personalAutoSuggestionDebounceTask: Task<Void, Never>? {
        didSet { teardownBag.track("personalAutoSuggestionDebounce", task: personalAutoSuggestionDebounceTask) }
    }
    var personalAutoObservationTask: Task<Void, Never>? {
        didSet { teardownBag.track("personalAutoObservation", task: personalAutoObservationTask) }
    }
    var personalAutoObservationAsset: URL?
    var personalAutoSuggestionQueue: Task<Void, Never>?
    var personalAutoDismissedSuggestionKeys: Set<AutoBiasSuggestionKey> = []
    @Published var compareMode: String? {
        didSet {
            let previousSection = activeSectionCompare
            if compareMode != nil, activeSectionCompare != nil {
                activeSectionCompare = nil
            }
            if isVideo,
               (oldValue == "normalized") != (compareMode == "normalized")
                || (compareMode != nil && previousSection?.isAudioScope == true) {
                refreshAudioMix()
            }
        }
    }
    @Published var activeSectionCompare: SectionCompareScope? = nil

    func toggleSectionCompare(_ scope: SectionCompareScope) {
        let previous = activeSectionCompare
        let wasGlobalNormalized = compareMode == "normalized"
        if compareMode != nil {
            compareMode = nil
        }
        activeSectionCompare = (previous == scope) ? nil : scope
        if isVideo,
           previous?.isAudioScope == true
            || activeSectionCompare?.isAudioScope == true
            || wasGlobalNormalized {
            refreshAudioMix()
        }
        requestViewerRedraw()
    }

    func clearSectionCompare() {
        guard let previous = activeSectionCompare else { return }
        activeSectionCompare = nil
        if isVideo, previous.isAudioScope {
            refreshAudioMix()
        }
        requestViewerRedraw()
    }
    var applyingCreativeStyles: Bool {
        grade.look != nil || grade.styleLayers.contains { $0.enabled && $0.hasActiveContent }
    }

    func tileStyle(_ look: Cube) -> StyleLayerDecision? {
        guard let key = styleToken(look) else { return nil }
        let layers = followingStyles { grade.styleLayers }
        if let layer = layers.first(where: { $0.styleKey == key && $0.mask == .whole }) { return layer }
        guard let legacy = legacyStyleLayer, legacy.styleKey == key else { return nil }
        return StyleLayerDecision(id: originalStyleID, name: look.title, styleKey: key, strength: legacy.strength)
    }

    func promoteLegacyStyle(in settings: inout Grade) {
        guard let old = settings.look, let key = styleToken(old) else { return }
        settings.styleLayers.insert(.init(name: old.title, styleKey: key, strength: settings.strength), at: 0)
        settings.look = nil
    }

    func activateStyleTile(_ look: Cube?, mode: StyleTileSelection = .only) {
        cancelStylePreview()
        // Prevent destructive tile commits while actively brush painting (StyleTile, Original, Adjustment Brush).
        if brushEditing {
            notifyBrushTileBlocked()
            return
        }
        if styleBrush.enabled { styleBrush.enabled = false }
        // When a masked style layer (e.g., Click/Object/Subject/Person/Brush) is selected,
        // single-clicking a Style Library tile applies that style directly to the selected object/mask
        // (preserving its mask, prompts, refinements, and `.lmask` video track) instead of wiping the stack.
        if mode == .only, let target = styleTileMaskedTargetLayer {
            var settings = grade
            promoteLegacyStyle(in: &settings)
            if let index = settings.styleLayers.firstIndex(where: { $0.id == target.id }) {
                if let look {
                    guard let key = styleToken(look) else { return }
                    let priorKey = settings.styleLayers[index].styleKey
                    let priorTitle = priorKey.flatMap { token -> String? in
                        if let stock = StockLook(rawValue: token) { return stock.title }
                        return looks.first(where: { styleToken($0) == token })?.title
                    }
                    settings.styleLayers[index].styleKey = key
                    settings.styleLayers[index].enabled = true
                    let currentName = settings.styleLayers[index].name
                    let isGenericName = currentName == "Object"
                        || currentName == "Click"
                        || currentName == "Layer \(index + 1)"
                        || (priorTitle.map { currentName == $0 || currentName == "\($0) Object" || currentName == "\($0) · Click" } ?? false)
                    if isGenericName {
                        let maskSuffix = settings.styleLayers[index].smartMask?.kind == .click ? "Object" : nil
                        settings.styleLayers[index].name = maskSuffix.map { "\(look.title) \($0)" } ?? look.title
                    }
                    if smartMaskSession.clickMaskEditing,
                       !(settings.styleLayers[index].smartMask?.prompts.isEmpty ?? true) {
                        setClickMaskEditing(false)
                    }
                    edit("Apply \(look.title) to \(settings.styleLayers[index].name)", scope: .styles, grade: settings)
                    ensureTrackedObjectVideoTrack(for: target.id)
                    return
                } else {
                    if settings.styleLayers[index].styleKey != nil {
                        settings.styleLayers[index].styleKey = nil
                        edit("Clear Style on \(target.name)", scope: .styles, grade: settings)
                    }
                    return
                }
            }
        }
        var settings = grade
        if let look {
            guard let key = styleToken(look) else { return }
            promoteLegacyStyle(in: &settings)
            if mode == .only { settings.look = nil }
            selectedStyleLayer = mode.apply(key: key, name: look.title, to: &settings.styleLayers)
            if settings.styleLayers != grade.styleLayers || grade.look != nil ||
                settings.unresolvedCreativeStyle != grade.unresolvedCreativeStyle {
                let enabled = settings.styleLayers.first { $0.id == selectedStyleLayer }?.enabled ?? false
                let label = mode == .only ? "Choose " : (enabled ? "Enable " : "Disable ")
                edit(label + look.title, scope: .styles, grade: settings)
            }
        } else if mode == .only, settings.look != nil || settings.unresolvedCreativeStyle != nil || !settings.styleLayers.isEmpty {
            settings.look = nil
            mode.apply(key: nil, name: "", to: &settings.styleLayers)
            selectedStyleLayer = nil
            edit("Clear Styles", scope: .styles, grade: settings)
        }
    }

    func scheduleStylePreview(_ look: Cube?) {
        guard page == .looks || hasPhotoStyles, let source = selection else { return }
        cancelStylePreview()
        let id = look?.id ?? originalStyleID
        pendingStylePreviewID = id
        let delay = LuttySettings.shared.stylePreviewDelay
        styleHoverTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard let self, self.page == .looks || self.hasPhotoStyles, self.selection == source,
                  self.pendingStylePreviewID == id, !Task.isCancelled else { return }
            self.styleHoverPreview = StyleHoverPreview(id: id, look: look)
            self.styleHoverTask = nil
        }
    }

    func endStylePreview(_ look: Cube?) {
        let id = look?.id ?? originalStyleID
        if pendingStylePreviewID == id || styleHoverPreview?.id == id { cancelStylePreview() }
    }

    func cancelStylePreview() {
        styleHoverTask?.cancel()
        styleHoverTask = nil
        pendingStylePreviewID = nil
        if styleHoverPreview != nil { styleHoverPreview = nil }
    }

    func scrollStyleStrength(_ look: Cube, by amount: Double) {
        guard let key = styleToken(look) else { return }
        // A tile showing the legacy look's slot (see `tileStyle`) changes the slot's strength and keeps the slot.
        if !grade.styleLayers.contains(where: { $0.styleKey == key && $0.mask == .whole }),
           let legacy = legacyStyleLayer, legacy.styleKey == key {
            var row = legacy
            row.strength = min(1, max(0, legacy.strength + amount))
            if let settings = StyleStackEditing.committing([row] + grade.styleLayers, slot: legacy,
                                                           promotedID: UUID(), to: grade) {
                grade = settings
            }
            if selectedStyleLayer != originalStyleID { selectedStyleLayer = originalStyleID }
            return
        }
        var settings = grade
        promoteLegacyStyle(in: &settings)
        guard let index = settings.styleLayers.firstIndex(where: { $0.styleKey == key && $0.mask == .whole }) else { return }
        let current = settings.styleLayers[index].strength
        let strength = min(1, max(0, current + amount))
        if strength != current || grade.look != nil {
            settings.styleLayers[index].strength = strength
            grade = settings
        }
        let id = settings.styleLayers[index].id
        if selectedStyleLayer != id { selectedStyleLayer = id }
    }

    /// Shows the hovered style over the committed stack without changing it. See `StyleStackEditing.audition`.
    func applyHoverStyle(to settings: inout Grade) {
        guard let preview = styleHoverPreview else { return }
        if let custom = preview.custom {
            if !brushEditing { applyCustomStyleValues(custom, onto: drilledLocalMaskLayer?.id, in: &settings, stableIDs: true) }
            return
        }
        let key = styleToken(preview.look)
        if preview.look != nil, key == nil { return }
        promoteLegacyStyle(in: &settings)
        let maskedTargetID = (brushEditing || styleTileMaskedTargetLayer != nil) ? selectedStyleLayer : nil
        settings.styleLayers = StyleStackEditing.audition(
            key: key, name: preview.look?.title ?? "Original", previewID: preview.id,
            brushTarget: maskedTargetID, in: settings.styleLayers)
    }

    /// The Style Library's list for the current collection and search, with the titles that repeat within it.
    var visibleStyleList: (styles: [Cube], repeated: Set<String>) {
        let search = styleSearch
        if let cached = cachedStyleList, cached.collection == styleCollection, cached.search == search {
            return (cached.styles, cached.repeated)
        }
        let styles = visibleStyles
        let repeated = EditorLabels.repeatedTitles(styles.map(\.title))
        cachedStyleList = (styleCollection, search, styles, repeated)
        return (styles, repeated)
    }

    private var visibleStyles: [Cube] {
        let available = styleCollection.map { collection in
            stockStyles.filter { $0.stockLook?.collection == collection }
        } ?? (stockStyles + looks)
        return available.filter { styleSearch.isEmpty || $0.title.localizedCaseInsensitiveContains(styleSearch) }
    }
    var autoKey: AutoAnalysisKey {
        AutoAnalysisKey(source: selection, modified: selection.flatMap { mediaDates[$0] },
                        input: selection.map { grade.input.supported(for: $0) } ?? .display, mode: grade.autoMode,
                        technical: isVideo ? grade.technicalLook?.id : nil,
                        rawLensCorrection: !isRawStill || grade.geometry.rawLensCorrection,
                        retouch: grade.retouch,
                        retouchOperations: grade.retouchOperations)
    }
    private var hasCurrentAuto: Bool { loadedAutoKey == autoKey }
    var currentAutoAdjustment: AutoAdjustment? {
        if hasCurrentAuto, let adjustment = grade.autoAdjustment { return adjustment }
        return autoResults[autoKey]
    }
    private var needsAutoAnalysis: Bool {
        guard let selection else { return false }
        return grade.autoMode.resolved(for: selection, input: autoKey.input) != .off
    }
    var autoTaskKey: AutoTaskKey {
        AutoTaskKey(analysis: autoKey,
                    needsAdjustment: needsAutoAnalysis && (!hasCurrentAuto || grade.autoAdjustment == nil))
    }
    /// Everything the Export tab's plan depends on. The grade part is the same typed value planning reads, so an
    /// edit or undo that changes the plan's audio layout, input profile, framing or timeline plans again.
    struct ExportPreviewKey: Equatable {
        let source: URL
        let target: ExportTarget
        let userPresetID: String?
        let aspect: ExportAspect
        let fill: ProductionExport.FillMode
        let matteWidth: Double
        let matteColor: String
        let fillColor: String
        let duration: Double
        let inputs: ProductionExport.PlanInputs
        let stabilisationRevision: UInt64
        let settings: [String: String]
        let includeMetadata: Bool
        let location: Bool
        let superResolutionAssetStatus: String
    }

    /// Nil away from the Export tab or without a selection.
    var exportPreviewKey: ExportPreviewKey? {
        guard page == .export, let selection else { return nil }
        return ExportPreviewKey(source: selection, target: exportTarget, userPresetID: selectedUserExportPresetID,
                                aspect: exportAspect, fill: exportFill,
                                matteWidth: exportMatteWidth, matteColor: exportMatteColor,
                                fillColor: exportFillColor, duration: duration,
                                inputs: ProductionExport.PlanInputs(grade),
                                stabilisationRevision: stabilisationSession.solutionRevision,
                                settings: exportSettings(for: selection),
                                includeMetadata: exportIncludeMetadata,
                                location: exportLocation,
                                superResolutionAssetStatus: superResolutionAssetStatus)
    }

    /// The last message from a command. The status bar shows it when it reads as a result (`StatusLine`).
    /// Failures go through `report(_:doing:)` instead.
    @Published var status = StatusLine.idle {
        didSet { showStatusResult(status) }
    }
    /// Transient last-command notice shown in `PreviewTray` (`"Layout reset"`, `"Undid: …"`, `"Redid: …"`,
    /// `"Reverted edits on … — Undo restores"`), automatically cleared whenever a new edit commits (`UX-021`, `UX-131`).
    @Published var lastCommandNotice: String? = nil
    @Published private(set) var clearingAnalysisCache = false
    @Published var previewLoadFailed = false
    @Published var matroskaOpenFailed = false
    @Published var exporting = false
    @Published var exportMediaMode: ExportMediaKind = .photo {
        didSet { if oldValue != exportMediaMode { updateDefaultFramingForPresetChange() } }
    }
    var exportMediaModeManuallyPinned = false
    var lastAutoFollowedMediaKind: ExportMediaKind? = nil
    var lastPhotoExportTarget: ExportTarget = .original
    var lastVideoExportTarget: ExportTarget = .original
    var isApplyingSavedExportPreset = false
    /// The first preset for each kind in a project created just now, until a file of that kind is selected or the
    /// person picks a preset.
    var newProjectExportPresetIDs: [ExportMediaKind: String] = [:]
    @Published var exportTarget = ExportTarget.original {
        didSet {
            if !isApplyingSavedExportPreset {
                newProjectExportPresetIDs = [:]
                let wasUserPreset = selectedUserExportPresetID != nil
                if wasUserPreset {
                    selectedUserExportPresetID = nil
                }
                // Choosing a preset never turns location on: a project keeps leaving it out until the person says so.
                exportLocation = exportLocation && exportTarget.defaultIncludeLocation
                if wasUserPreset {
                    exportDPI = nil
                    exportIncludeMetadata = true
                }
            }
            if oldValue != exportTarget {
                if exportTarget.isPrintPreset && !isApplyingSavedExportPreset {
                    printFormatOverride = nil
                    exportDPI = nil
                }
                if exportTarget.supports(.photo) && !exportTarget.supports(.video) {
                    lastPhotoExportTarget = exportTarget
                    if !isApplyingSavedExportPreset, exportMediaMode != .photo {
                        exportMediaMode = .photo
                    }
                } else if exportTarget.supports(.video) && !exportTarget.supports(.photo) {
                    lastVideoExportTarget = exportTarget
                    if !isApplyingSavedExportPreset, exportMediaMode != .video {
                        exportMediaMode = .video
                    }
                } else if !isApplyingSavedExportPreset {
                    if exportMediaMode == .photo {
                        lastPhotoExportTarget = exportTarget
                    } else {
                        lastVideoExportTarget = exportTarget
                    }
                }
                updateDefaultFramingForPresetChange()
            }
            // An Automatic loudness target previews the selected preset's default.
            if oldValue != exportTarget, isVideo, grade.audio.normalizeLoudness, grade.audio.loudnessTarget == nil {
                refreshAudioMix()
            }
        }
    }
    @Published var exportAspect = ExportAspect.keep {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportAspect { detachUserExportPresetIfNeeded() } }
    }
    /// True while automatic framing is active (built-in Instagram photo presets default to Fill Frame until the user
    /// chooses a framing, loads a saved preset, or opens a saved project; Reset and new projects turn it back on).
    var exportFramingIsAutomatic = true
    @Published var exportFill = ProductionExport.FillMode.color {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportFill { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportMatteWidth = 0.04 {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportMatteWidth { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportMatteColor = "ffffff" {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportMatteColor { detachUserExportPresetIfNeeded() } }
    }
    /// Padding colour for Color fill on JPEG and video. Black keeps a custom JPEG's background as its padding.
    @Published var exportFillColor = "000000" {
        didSet {
            if !isApplyingSavedExportPreset && oldValue != exportFillColor {
                detachUserExportPresetIfNeeded()
                if exportFillColor != "000000" { exportFramingIsAutomatic = false }
            }
        }
    }
    @Published var exportDirectory: URL?
    @Published var deliveryBudget = DeliveryBudget() {
        didSet { if !isApplyingSavedExportPreset && oldValue != deliveryBudget { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportFrameProcessing = ExportFrameProcessing() {
        didSet {
            if !isApplyingSavedExportPreset && oldValue != exportFrameProcessing { detachUserExportPresetIfNeeded() }
            if !oldValue.enhanceResolution && exportFrameProcessing.enhanceResolution,
               tutorials.run?.source == selection {
                tutorials.perform(.enhanceResolution)
            }
        }
    }
    @Published var batchFrameProcessing = ExportFrameProcessing()
    /// VideoToolbox is asked when something first needs the answer, so launch does not wait for it.
    var superResolutionAssetStatus: String {
        get {
            if let loadedSuperResolutionAssetStatus { return loadedSuperResolutionAssetStatus }
            let status = SuperResolutionAsset.status()
            loadedSuperResolutionAssetStatus = status
            return status
        }
        set {
            objectWillChange.send()
            loadedSuperResolutionAssetStatus = newValue
        }
    }
    private var loadedSuperResolutionAssetStatus: String?
    /// Asks VideoToolbox off the main thread once launch is over, so the first visit to Export does not wait either.
    func prepareSuperResolutionAssetStatus() async {
        guard loadedSuperResolutionAssetStatus == nil else { return }
        let status = await Task.detached(priority: .utility) {
            _ = FrameFXSupport.capabilities
            return SuperResolutionAsset.status()
        }.value
        // Nothing has read the status while it is nil, so nothing has to redraw.
        if loadedSuperResolutionAssetStatus == nil { loadedSuperResolutionAssetStatus = status }
    }
    @Published var superResolutionDownloadProgress: Double? = nil
    @Published var superResolutionDownloadError: String? = nil
    var superResolutionDownloadTask: Task<Void, Never>? {
        didSet { teardownBag.track("superResolutionDownloadTask", task: superResolutionDownloadTask) }
    }
    var superResolutionDownloadJobID: UUID? = nil
    let frameFXPreview = FrameFXPreviewSession()
    /// The one multi-selection. Media, the tray on every tab but Unify, Batch, Copy and Paste Edits, recipes, styles
    /// and workflows all use it; the UI calls it "the selection". A plain click on a tile never changes it.
    @Published var batchSelection: Set<URL> = [] {
        didSet {
            if oldValue != batchSelection {
                if batchEnhance.running { batchEnhanceMembershipChanged() }
                batchExportSelectionChanged()
            }
        }
    }
    /// What Batch's Apply section commits to the target scope (Plan 116).
    @Published var batchApplyKind = BatchApplyKind.enhance
    @Published var batchTargetScope: BatchTargetScope = .selected
    @Published var batchCopiedEditGroups: Set<RecipeGroup> = PortableEditRecipe.defaultCopyGroups
    @Published var batchMatchSubMode: BatchMatchSubMode = .colour
    /// Explicit user override for `Export › Carousel` (`Split Panorama` vs `Multi-Slide`); nil auto-adapts to scope.
    @Published var carouselDeliveryModeOverride: CarouselDeliveryMode? = nil
    /// Source frame used by `poster-frame` preset when `grade.reelCover != nil` (Plan 117).
    @Published var posterFrameSource: PosterFrameSource = .playhead
    var batchWorkflowWatch: AnyCancellable?
    var workflowGraphWatch: AnyCancellable?
    var workflowDryRunTask: Task<Void, Never>? {
        didSet { teardownBag.track("workflowDryRunTask", task: workflowDryRunTask) }
    }
    var workflowDryRunToken = 0
    var workflowNodePreviewTask: Task<Void, Never>? {
        didSet { teardownBag.track("workflowNodePreviewTask", task: workflowNodePreviewTask) }
    }
    var workflowNodePreviewToken = 0
    @Published var batchTarget = ExportTarget.custom
    @Published var batchConformHighFPS = HighFPSConform.BatchOption.off
    @Published var batchCustomExport = CustomExportSettings()
    @Published var batchExportMode = BatchExportMode.files
    @Published var batchCarouselOptions = CarouselBatchOptions()
    /// Carousel options and location toggle stashed while a tutorial's practice project resets them.
    var stashedTutorialCarouselExport: (options: CarouselBatchOptions, location: Bool)?
    @Published var batchCarouselUseGridOrder = false
    @Published var exportReelCover = false
    @Published var exportWriteCaptionSidecar = false
    @Published var profileGridOrderRevision = 0
    @Published var cameraClocksRevision = 0
    @Published var postNotesRevision = 0
    @Published var snapshotsRevision = 0
    @Published var lastCompletedExportOutputs: [URL] = [] {
        didSet {
            if !lastCompletedExportOutputs.isEmpty, lastCompletedExportOutputs != oldValue, !isCaptureSession {
                LuttySettings.shared.markFirstRunStepCompleted("export")
            }
        }
    }
    @Published var carouselSplitSlides = 0 {
        didSet {
            if oldValue != carouselSplitSlides {
                carouselSplitFocusSlide = nil
            }
        }
    }
    @Published var carouselSplitAlignment = 0.0
    @Published var carouselSplitFocusSlide: Int? = nil
    @Published var exportScope = AppExportScope.current
    /// Set while `exportScope` came from a hand-off such as Export Picks, with what to go back to.
    var oneTimeExportScope: OneTimeChoice<AppExportScope>?
    var oneTimeExportScopeProjectID: UUID?
    @Published var exportLocation = false {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportLocation { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportIncludeMetadata = true {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportIncludeMetadata { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportAutoTrackMasks = true {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportAutoTrackMasks { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportDPI: Int? = nil {
        didSet { if !isApplyingSavedExportPreset && oldValue != exportDPI { detachUserExportPresetIfNeeded() } }
    }
    @Published var printFormatOverride: MediaFormats.StillFormat? = nil {
        didSet { if !isApplyingSavedExportPreset && oldValue != printFormatOverride { detachUserExportPresetIfNeeded() } }
    }
    @Published var printOrientation: String = "auto" {
        didSet { if !isApplyingSavedExportPreset && oldValue != printOrientation { detachUserExportPresetIfNeeded() } }
    }
    @Published var printColorSpace: StillColorSpace = .sRGB {
        didSet { if !isApplyingSavedExportPreset && oldValue != printColorSpace { detachUserExportPresetIfNeeded() } }
    }
    @Published var printBitDepth: Int = 16 {
        didSet { if !isApplyingSavedExportPreset && oldValue != printBitDepth { detachUserExportPresetIfNeeded() } }
    }
    @Published var portfolioFormat: MediaFormats.StillFormat = .jpeg {
        didSet { if !isApplyingSavedExportPreset && oldValue != portfolioFormat { detachUserExportPresetIfNeeded() } }
    }
    @Published var portfolioColorSpace: StillColorSpace = .displayP3 {
        didSet { if !isApplyingSavedExportPreset && oldValue != portfolioColorSpace { detachUserExportPresetIfNeeded() } }
    }
    @Published var pngAlphaBitDepth: Int = 8 {
        didSet { if !isApplyingSavedExportPreset && oldValue != pngAlphaBitDepth { detachUserExportPresetIfNeeded() } }
    }
    @Published var pngAlphaColorSpace: StillColorSpace = .displayP3 {
        didSet { if !isApplyingSavedExportPreset && oldValue != pngAlphaColorSpace { detachUserExportPresetIfNeeded() } }
    }
    @Published var archivalTIFFCompression: String = "lzw" {
        didSet { if !isApplyingSavedExportPreset && oldValue != archivalTIFFCompression { detachUserExportPresetIfNeeded() } }
    }
    @Published var archivalTIFFColorSpace: StillColorSpace = .displayP3 {
        didSet { if !isApplyingSavedExportPreset && oldValue != archivalTIFFColorSpace { detachUserExportPresetIfNeeded() } }
    }
    @Published var hdrHEIFQuality: String = "0.9" {
        didSet { if !isApplyingSavedExportPreset && oldValue != hdrHEIFQuality { detachUserExportPresetIfNeeded() } }
    }
    @Published var hdrHEIFColorSpace: StillColorSpace = .displayP3 {
        didSet { if !isApplyingSavedExportPreset && oldValue != hdrHEIFColorSpace { detachUserExportPresetIfNeeded() } }
    }
    @Published var verticalHDCodec: String = "h264" {
        didSet { if !isApplyingSavedExportPreset && oldValue != verticalHDCodec { detachUserExportPresetIfNeeded() } }
    }
    @Published var verticalHDDynamicRange: DynamicRange = .sdr {
        didSet { if !isApplyingSavedExportPreset && oldValue != verticalHDDynamicRange { detachUserExportPresetIfNeeded() } }
    }
    @Published var userExportPresets: [UserExportPreset] = []
    @Published var selectedUserExportPresetID: String? = nil
    @Published var lastDeletedUserExportPreset: UserExportPreset? = nil
    @Published var batchExportMediaMode: ExportMediaKind = .photo
    @Published var batchPhotoPresetID: String = ExportTarget.web2048.rawValue
    @Published var batchVideoPresetID: String = ExportTarget.youtubeHD.rawValue
    @Published var batchPhotoIncludeMetadata = true
    @Published var batchPhotoDPI: Int? = nil
    @Published var highDefCodec = "prores" {
        didSet { if !isApplyingSavedExportPreset && oldValue != highDefCodec { detachUserExportPresetIfNeeded() } }
    }
    @Published var highDefDynamicRange = DynamicRange.sdr {
        didSet { if !isApplyingSavedExportPreset && oldValue != highDefDynamicRange { detachUserExportPresetIfNeeded() } }
    }
    @Published var highDefColorSpace = StillColorSpace.sRGB {
        didSet { if !isApplyingSavedExportPreset && oldValue != highDefColorSpace { detachUserExportPresetIfNeeded() } }
    }
    @Published var instagramReelDynamicRange = DynamicRange.sdr {
        didSet { if !isApplyingSavedExportPreset && oldValue != instagramReelDynamicRange { detachUserExportPresetIfNeeded() } }
    }
    @Published var instagramStillAutoFit = false {
        didSet { if !isApplyingSavedExportPreset && oldValue != instagramStillAutoFit { detachUserExportPresetIfNeeded() } }
    }
    @Published var customExport = CustomExportSettings(longEdge: "1920") {
        didSet { if !isApplyingSavedExportPreset && oldValue != customExport { detachUserExportPresetIfNeeded() } }
    }
    @Published var exportJobs: [AppExportJob] = [] {
        didSet {
            guard !isCaptureSession else { return }
            let previousDone = oldValue.count(where: { $0.status == .done })
            let currentDone = exportJobs.count(where: { $0.status == .done })
            if currentDone > previousDone {
                LuttySettings.shared.markFirstRunStepCompleted("export")
            }
        }
    }
    @Published var exportSets: [ExportSet] = []
    @Published var selectedExportSetID: UUID?
    /// True when the person chose `selectedExportSetID` although it doesn't fit `exportMediaMode` (Show All), so
    /// `selectedExportSet` keeps it instead of falling back to the first set that fits.
    var exportSetChosenDespiteMediaKind = false
    @Published var batchExportSetID: UUID?
    var exportJobProgress: [UUID: Double] {
        get { exportProgressStore.jobProgress }
        set { exportProgressStore.jobProgress = newValue }
    }
    /// What the last press of Export came to, until the next one starts.
    @Published var lastExportRun: ExportRunResult?
    var exportTasks: [UUID: Task<Void, Never>] = [:] {
        didSet {
            let handles = Array(exportTasks.values)
            if handles.isEmpty {
                teardownBag.removeCleanup("exportTasks")
            } else {
                teardownBag.storeCleanup("exportTasks") {
                    for task in handles { task.cancel() }
                }
            }
        }
    }
    var pausedExportVolumes: Set<String> = []
    var activeExportStorage: [UUID: ExportFailure.Storage] = [:]
    var activeCoverExportDestinations: Set<URL> = []
    var exportSpaceRetries: [UUID: Set<String>] = [:]
    @Published var duration = 0.0 {
        didSet { playbackPosition.duration = duration }
    }
    var sourceDurationTime = CMTime.zero
    @Published var sourceDuration = 0.0 {
        didSet { refreshTimelineSegments() }
    }
    @Published var audioWaveform: StereoWaveform?
    @Published var audioChannelCount = 0
    @Published var audioLaneStatus = "Reading audio…"
    var waveformTask: Task<Void, Never>? {
        didSet { teardownBag.track("waveformTask", task: waveformTask) }
    }
    var audioMixTask: Task<Void, Never>? {
        didSet { teardownBag.track("audioMixTask", task: audioMixTask) }
    }
    @Published var loudnessAnalysis: AudioEditing.LoudnessAnalysis?
    @Published var measuringLoudness = false
    /// RNNoise and Apple Sound Isolation availability, probed off the main thread for each clip.
    @Published var audioEngines: AudioCleanupEngines?
    @Published var audioPlaybackSession: AudioEditing.PlaybackSession?
    /// In-progress voice replacement auditioned in the Replace Voice sheet before Keep.
    @Published var voiceReplacementPreview: VoiceReplacement? = nil {
        didSet {
            if voiceReplacementPreview != oldValue {
                refreshAudioMix()
            }
        }
    }
    /// True while Replace Voice is starting or recording from the microphone.
    @Published var isRecordingVoiceTake = false
    /// Stops an in-progress Replace Voice take before closing the project or quitting.
    var stopVoiceTakeForClose: (@MainActor () async -> Void)?
    /// In-progress screen replacement previewed in the Replace Screen sheet before Keep.
    @Published var pictureReplacementPreview: PictureReplacement? = nil {
        didSet {
            if pictureReplacementPreview != oldValue {
                preloadPictureReplacements()
                viewerRedraw.send()
            }
        }
    }
    /// Preview-owned screen replacement decoders, cleared when the clip or project changes.
    let previewPictureReplacements = PictureReplacementSession(mode: .preview)
    var pictureReplacementPreloadTask: Task<Void, Never>?
    /// Counts finished preloads, so the viewer redraws a frame it drew black while the replacement was still opening.
    var pictureReplacementRevision: UInt64 = 0
    weak var audioPlaybackItem: AVPlayerItem?
    var audioPlaybackTransitions: [ResolvedTransitionSpan] = []
    var retimedCarrier: RetimedPlaybackCarrier?

    /// Lock-free dual-frame transition mailbox fed by `TransitionVideoCompositor` during transition playback (Plan 110).
    let transitionMailbox = TransitionFrameMailbox()

    /// Incoming `Section.id` of the currently selected cut-boundary transition in `Video › Edit` / NLE timeline.
    /// The inspector and the timeline's highlight follow it.
    @Published var selectedTransitionSectionID: UUID? = nil {
        didSet {
            if let id = selectedTransitionSectionID {
                keepOnlyTimelineSelection(.cut)
                if videoEditDrillTarget != .transition(id) { videoEditDrillTarget = .transition(id) }
            } else if case .transition = videoEditDrillTarget {
                videoEditDrillTarget = .clip
            }
            let joinID = selectedTransitionSectionID.flatMap { timelineJoinID(forIncomingSectionID: $0) }
            if nleTimelineState.selectedTransitionID != joinID { nleTimelineState.selectedTransitionID = joinID }
        }
    }
    /// Currently selected `VideoFXSpan.id` in `Video › Effects` / NLE timeline.
    @Published var selectedVideoFXID: UUID? = nil {
        didSet { if selectedVideoFXID != nil { keepOnlyTimelineSelection(.effect) } }
    }
    /// The selected keyframe's timeline item. An effect's keyframe keeps its effect selected as well, because the
    /// inspector shows that effect; Delete then acts on the keyframe.
    @Published var selectedTimelineKeyframeID: String? = nil {
        didSet { if selectedTimelineKeyframeID != nil { keepOnlyTimelineSelection(.keyframe) } }
    }
    /// Active two-level drill-in target inside `Video › Edit` (Plan 109 / 110 / 112).
    /// Going into a shot, cut or title selects it, so the inspector never shows one thing while the speed control
    /// and Delete act on another.
    @Published var videoEditDrillTarget: VideoEditDrillTarget = .clip {
        didSet {
            switch videoEditDrillTarget {
            case .clip: break
            case .shot(let id): if selectedTimelineSegment != id { selectedTimelineSegment = id }
            case .transition(let id): if selectedTransitionSectionID != id { selectedTransitionSectionID = id }
            case .textOverlay(let id): if selectedTextOverlay != id { selectedTextOverlay = id }
            }
        }
    }
    /// True when direct on-canvas text drag/resize mode (`CanvasModeBar.textEdit`) is active across tabs (Plan 112).
    @Published var isEditingTextOnCanvas: Bool = false

    /// Edited video clip duration in seconds, or `0` for stills / empty selection.
    var videoDuration: Double { isVideo ? duration : 0 }

    @Published var selectedTimelineSegment: UUID? {
        didSet {
            if selectedTimelineSegment != nil { keepOnlyTimelineSelection(.shot) }
            if case .shot(let id) = videoEditDrillTarget, id != selectedTimelineSegment {
                videoEditDrillTarget = selectedTimelineSegment.map { .shot($0) } ?? .clip
            }
        }
    }
    @Published var selectedMomentID: UUID? {
        didSet { if selectedMomentID != nil { keepOnlyTimelineSelection(.moment) } }
    }

    enum TimelineSelectionKind { case shot, cut, title, effect, keyframe, moment, suggestedCut }

    /// The timeline has one selection: choosing one kind of thing lets go of the others.
    func keepOnlyTimelineSelection(_ kind: TimelineSelectionKind?) {
        if kind != .shot, selectedTimelineSegment != nil { selectedTimelineSegment = nil }
        if kind != .cut, selectedTransitionSectionID != nil { selectedTransitionSectionID = nil }
        if kind != .title, selectedTextOverlay != nil { selectedTextOverlay = nil }
        if kind != .effect, kind != .keyframe, selectedVideoFXID != nil { selectedVideoFXID = nil }
        if kind != .keyframe, selectedTimelineKeyframeID != nil { selectedTimelineKeyframeID = nil }
        if kind != .moment, selectedMomentID != nil { selectedMomentID = nil }
        if kind != .suggestedCut, shots.selected != nil { shots.selected = nil }
    }

    /// The timeline's identifier for the cut where `sectionID` starts.
    func timelineJoinID(forIncomingSectionID sectionID: UUID) -> String? {
        guard let index = timelineSegments.firstIndex(where: { $0.sectionID == sectionID }), index > 0 else { return nil }
        return "join:\(timelineSegments[index - 1].id):\(timelineSegments[index].id)"
    }
    var lastMomentSkipTarget: Double?
    var gapFrame = false
    var showingTimelineGap: Bool { gapFrame }

    private(set) var timelineSegments: [TimelineSegment] = []
    /// Waits for a pause in a transition slider's drag before preparing playback again.
    var transitionReloadTask: Task<Void, Never>? {
        didSet { teardownBag.track("transitionReloadTask", task: transitionReloadTask) }
    }

    // MARK: Shot suggestions (WorkspaceShotDetection.swift). Session-only, in exact source time, never saved.
    @Published var shots = ShotSuggestionState()
    var shotTask: Task<Void, Never>? {
        didSet { teardownBag.track("shotTask", task: shotTask) }
    }
    var shotRequest = 0

    // MARK: Shot Picture grading (WorkspaceShotGrading.swift)
    struct DisplayedFrameStamp: Equatable {
        let source: URL
        let playerItemID: ObjectIdentifier?
        let time: CMTime
    }
    @Published var pictureEditScope = PictureEditScope.clip {
        didSet {
            if oldValue != pictureEditScope {
                endShotPictureGesture()
                syncMatchReferenceSession()
            }
        }
    }
    var shotPictureGestureSectionID: UUID?
    var snappedShotSegmentsState = SnappedShotSegmentsState()
    /// Exact edited timestamp of the frame currently shown on screen, scoped to its source and player item.
    var displayedFrameStamp: DisplayedFrameStamp?
    var shotPictureSeekTarget: CMTime?

    // MARK: Shot Match (WorkspaceShotMatch.swift)
    @Published var shotMatchState = ShotMatchWorkspaceState()
    @Published var matchReferenceSession: MatchReferenceSession?
    @Published var isActiveShotMatchStale = false
    let shotMatchRuntime = ShotMatchRuntime()

    func refreshTimelineSegments() {
        timelineSegments = snappedShotSegments ?? grade.timeline.segments(sourceDuration: sourceDuration)
    }

    @Published var playing = false {
        didSet {
            if playing {
                clearExposureCheck()
                frameFXPreview.exitLoop(workspace: self, redraw: false)
                frameFXPreview.cancelPausedRender()
            } else if oldValue != playing {
                frameFXPreview.schedulePausedPreviewIfNeeded(workspace: self)
            }
        }
    }

    private(set) var profileTabRequest: UInt64?
    var profilePreviewRequest: UInt64?
    var profileSeekWaitingForFrame: UInt64?
    var profileLastSeek: UInt64 = 0
    var profileScrub: UInt64?

    private var revertingPageTransition = false
    @Published var requestedSettingsSection: SettingsSection?
    @Published var page = Page.media {
        didSet {
            guard oldValue != page, !revertingPageTransition else { return }
            if oldValue == .media, collectionsLoaded { collections.commitPendingGesture() }
            if oldValue == .media, clipsLoaded { clips.commitPendingGesture() }
            if oldValue == .picture, cropEditing {
                if cropDraftChanged {
                    let destination = page
                    revertingPageTransition = true
                    page = oldValue
                    revertingPageTransition = false
                    leaveCropOrConfirm { [weak self] in
                        self?.page = destination
                    }
                    return
                }
                cancelCrop()
            }
            if oldValue == .export { endOneTimeExportScope() }
            leavePreviewFullscreen()
            TextPresetHoverPreviewHost.shared.cancel()
            TextInlineEditFocusBus.shared.clear()
            if surfaceLanesOverride != nil { surfaceLanesOverride = nil }
            if shotVolumePopoverPresented { shotVolumePopoverPresented = false }
            if oldValue == .media && page != .media && mediaVisitManuallyHidTray {
                mediaVisitManuallyHidTray = false
            }
            let inspectorTransition = WorkspaceNavigationReducer.inspectorTransition(
                from: oldValue.automationName,
                to: page.automationName,
                inspectorShown: layout.inspector,
                inspectorAutoRevealed: inspectorAutoRevealed
            )
            inspectorAutoRevealed = inspectorTransition.inspectorAutoRevealed
            if inspectorTransition.inspectorChanged {
                _ = layoutStore.change { $0.setShown(inspectorTransition.inspectorShown, .inspector) }
            }
            let profile = LuttyProfiler.active
            let pageName = page.automationName
            let trace = profile?.begin("tab.request", page: pageName, outcome: oldValue.automationName)
            profileTabRequest = trace
            profilePreviewRequest = trace
            defer {
                if let trace {
                    profile?.record("tab.state", trace: trace, since: trace, page: pageName)
                }
            }
            shortcuts.cancelHeld()
            OptionTooltips.dismissAll()
            compareMode = nil
            clearSectionCompare()
            if (oldValue == .touchUp || page != .touchUp), retouchEditing { endRetouch(resumeCrop: false) }
            depthPageChanged(from: oldValue, to: page)
            // A Focus Search request belongs to the tab it was made on.
            if searchFocusRequest != nil { searchFocusRequest = nil }
            if oldValue == .looks {
                endBrushing()
                setClickMaskEditing(false)
                endPickingColour()
                if stylesDrilledMaskID != nil { stylesDrilledMaskID = nil }
                StyleTileHoverController.shared.cancel(in: self)
            } else if oldValue == .media {
                StyleTileHoverController.shared.cancel(in: self)
            }
            // The tray drives the clip on every tab except Unify, Record, and Reel/Composite Export;
            // silence hidden clip playback when entering any of those deliverable surfaces.
            if (isReelExportActive || isCompositeExportActive || !WorkspaceSurface.keepsPlayback(
                for: page.automationName,
                recordSection: page == .record ? loadedRecord?.section : nil
            )), playing {
                stopTransport()
                invalidateNavigation()
            }
            if oldValue == .unify || oldValue == .export {
                if unifyLoaded {
                    unify.pausePlayback()
                    unify.clearHoverPreview()
                }
                loadedRecord?.composite.pause()
            }
            if page == .unify {
                if composeSection == .composite {
                    if record.section != .composite { record.section = .composite }
                    loadedRecord?.refreshSessionTakes()
                    finishReturningToCompositeIfNeeded()
                } else {
                    unify.refresh()
                }
            } else if isReelExportActive {
                unify.refresh()
            } else if isCompositeExportActive {
                loadedRecord?.refreshSessionTakes()
            }
            if oldValue == .record && page != .record {
                loadedRecord?.composite.pause()
                loadedRecord?.pauseReviewPlayback()
            }
            if page == .record {
                if loadedRecord?.section == .composite {
                    loadedRecord?.section = .capture
                }
                loadedRecord?.refreshSessionTakes()
            }
        }
    }
    private let editStore = OpenEditStore()
    var grade: Grade {
        get { editStore.current }
        set {
            let oldValue = editStore.untracked
            let quiet = isQuietSliderTick(from: oldValue, to: newValue) || takesAutoQuietly
            if !quiet { objectWillChange.send() }
            quietSliderTick = quiet
            editStore.grade = newValue
            gradeDidChange(from: oldValue)
            quietSliderTick = false
            updateSliderTickSummary(quiet: quiet)
            // `Viewer` otherwise redraws because the workspace published.
            if quiet { requestViewerRedraw() }
        }
    }

    /// Clears `grade.lookLink` in place without re-entering `gradeDidChange`.
    func clearCurrentLookLink(notify: Bool = true) {
        guard editStore.untracked.lookLink != nil else { return }
        editStore.grade.lookLink = nil
        if let selection, decisions[selection] != nil {
            decisions[selection]?.lookLink = nil
        }
        if notify { objectWillChange.send() }
    }

    private func gradeDidChange(from oldValue: Grade) {
        clearExposureCheck()
        do {
            if oldValue.timeline != grade.timeline {
                refreshTimelineSegments()
                shotPictureTimelineChanged(from: oldValue.timeline, to: grade.timeline)
            } else if oldValue.shotGrades != grade.shotGrades {
                shotPictureGradesChanged()
            }
            shotMatchGradeDidChange(from: oldValue, to: grade)
            frameFXPreview.handleEditChanged(workspace: self)
            if oldValue.styleLayers != grade.styleLayers,
               let drilledID = stylesDrilledMaskID,
               !grade.styleLayers.contains(where: { $0.id == drilledID && $0.mask != .whole }) {
                stylesDrilledMaskID = nil
            }
            // A shot can take a style layer with a time range with it.
            if oldValue.timeline != grade.timeline, let selectedStyleLayer,
               oldValue.styleLayers.contains(where: { $0.id == selectedStyleLayer }),
               !grade.styleLayers.contains(where: { $0.id == selectedStyleLayer }) {
                repairStyleSelection()
            }
            if oldValue.retouch != grade.retouch, let selectedRetouchSpot {
                selectRetouchSpot(selectedRetouchSpot)
            }
            if oldValue.retouchOperations != grade.retouchOperations,
               let selectedRetouchOperation,
               !grade.retouchOperations.contains(where: { $0.id == selectedRetouchOperation }) {
                self.selectedRetouchOperation = nil
            }
            if oldValue.textOverlays != grade.textOverlays, let selection {
                ensureTextTokenMetadata(for: selection)
            }
            let shotVolumesChanged = oldValue.timeline != grade.timeline
                && oldValue.timeline.withoutShotVolumes == grade.timeline.withoutShotVolumes
            if (oldValue.audio != grade.audio || shotVolumesChanged), !switchingMedia, isVideo { refreshAudioMix() }
            if !switchingMedia, isRawStill, let selection {
                if oldValue.geometry.rawLensCorrection != grade.geometry.rawLensCorrection,
                   stillLensCorrection != grade.geometry.rawLensCorrection {
                    loadStill(selection)
                } else if (oldValue.input == .cameraRaw) != (grade.input == .cameraRaw) {
                    // Develop again for Camera or Lutty Scene RAW rendering, keeping the lens setting on screen.
                    loadStill(selection, lensCorrection: stillLensCorrection)
                }
            }
            if oldValue.input != grade.input || oldValue.rendering != grade.rendering ||
                oldValue.look?.id != grade.look?.id || oldValue.unresolvedCreativeStyle != grade.unresolvedCreativeStyle ||
                oldValue.technicalLook?.id != grade.technicalLook?.id ||
                oldValue.unresolvedTechnicalStyle != grade.unresolvedTechnicalStyle || oldValue.strength != grade.strength ||
                oldValue.lookLink != grade.lookLink ||
                oldValue.crop != grade.crop || oldValue.cropRectangle != grade.cropRectangle ||
                oldValue.customCropRatio != grade.customCropRatio || oldValue.cropVariants != grade.cropVariants ||
                oldValue.geometry != grade.geometry || oldValue.stabilisation != grade.stabilisation ||
                oldValue.autoMode != grade.autoMode || oldValue.autoBias != grade.autoBias ||
                oldValue.shotMatch != grade.shotMatch ||
                oldValue.picture != grade.picture || oldValue.shotGrades != grade.shotGrades ||
                oldValue.retouch != grade.retouch || oldValue.retouchOperations != grade.retouchOperations ||
                oldValue.styleLayers != grade.styleLayers || oldValue.textOverlays != grade.textOverlays ||
                oldValue.timeline != grade.timeline || oldValue.audio != grade.audio ||
                oldValue.clipMotion != grade.clipMotion || oldValue.videoFX != grade.videoFX ||
                oldValue.pictureReplacements != grade.pictureReplacements ||
                oldValue.reelCover != grade.reelCover {
                if oldValue.pictureReplacements != grade.pictureReplacements {
                    preloadPictureReplacements()
                }
                if !switchingMedia, !applyingEditHistory, let selection {
                    let intent = editIntent.map { (label: $0.label, scope: $0.scope) } ?? labelEdit(from: oldValue)
                    let merge: String? = if let editIntent {
                        editIntent.mergeKey
                    } else {
                        continuousEditKey(from: oldValue, to: grade)
                    }
                    let gesture = merge == nil ? nil : sliderGesture
                    var recordedChanges = [EditHistoryChange(media: selection, before: oldValue, after: grade)]
                    let linkedChanges = LinkedLooks.propagating(&recordedChanges) { id in
                        linkedLookMembers(for: id)
                    }
                    let detachedLink = recordedChanges[0].after.lookLink == nil && grade.lookLink != nil
                    let wasSharingLook = detachedLink && isLookLinked(selection)
                    if detachedLink {
                        clearCurrentLookLink(notify: quietSliderTick)
                    }
                    if editHistory.record(recordedChanges,
                                          label: intent.label, scope: intent.scope, coalescingKey: merge,
                                          gesture: gesture) {
                        if !linkedChanges.isEmpty {
                            applyLinkedLookChanges(linkedChanges)
                        }
                        if wasSharingLook {
                            let reason = LinkedLooks.localisedMask(from: oldValue, to: grade)
                                ? "part of it is masked"
                                : "a style layer has a time range"
                            let message = "This file no longer shares its look, because \(reason)."
                            status = message
                            luttyAnnounce(message)
                        }
                        automation.capture(asset: selection, before: oldValue, after: grade,
                                           title: intent.label,
                                           mergeKey: merge.map { key in gesture.map { "\(key)#\($0)" } ?? key },
                                           holdsOpen: gesture != nil,
                                           resetCuts: editIntent?.resetCuts ?? false,
                                           leavesTimedItems: editIntent?.leavesTimedItems ?? false,
                                           autoFrameMode: editIntent == nil ? nil : recordedAutoFrameMode,
                                           styleAuto: editIntent == nil ? nil : recordedStyleAuto,
                                           enhance: editIntent == nil ? nil : recordedEnhance)
                        // Turning framing or loudness on by hand allows that Enhance step again. Undo never does.
                        enhanceDirectEditCommitted(from: oldValue, to: grade, asset: selection)
                        personalAutoGradeCommitted(from: oldValue, to: grade, asset: selection)
                        if recordedEnhance != nil, !isCaptureSession {
                            LuttySettings.shared.markFirstRunStepCompleted("enhance")
                        }
                    }
                }
                if !switchingMedia, tutorials.run != nil, selection == tutorials.run?.source {
                    reportTutorialGradeChanges(from: oldValue, to: grade)
                    reportStylesTutorialGradeChanges(from: oldValue, to: grade) // STYLES & TOUCHUP tutorials
                    reportVideoAudioTextTutorialChanges(from: oldValue, to: grade) // VIDEO, AUDIO & TEXT tutorials
                }
                updateSavedDecision()
            }
            stabilisationGradeDidChange(from: oldValue)
            if oldValue.crop != grade.crop || oldValue.cropRectangle != grade.cropRectangle ||
                oldValue.customCropRatio != grade.customCropRatio || oldValue.geometry != grade.geometry {
                syncViewerZoomIfNeeded()
            }
        }
    }
    var zoom: Double {
        get { viewportStore.zoom }
        set {
            if viewportStore.zoom != newValue {
                viewportStore.zoom = newValue
            }
        }
    }
    private let playbackPosition = PlaybackPosition()
    var playhead: Double {
        get { playbackPosition.seconds }
        set {
            let changed = playbackPosition.seconds != newValue
            playbackPosition.seconds = newValue
            if changed {
                clearExposureCheck()
                frameFXPreview.schedulePausedPreviewIfNeeded(workspace: self)
            }
        }
    }
    /// Whether the playhead is where a cut can go. Changes only at the clip's ends, unlike `playhead`.
    var playheadInsideClip: Bool { playbackPosition.insideClip }
    @Published var sourceSize = CGSize.zero
    @Published var cropEditing = false {
        didSet {
            if cropEditing, depthSession.isPickingFocus { endPickingDepthFocus() }
            if cropEditing, depthSession.depthMaskPickLayerID != nil { endPickingDepthMask() }
            if cropEditing { endPickingColour() }
            if cropEditing, smartMaskSession.clickMaskEditing { setClickMaskEditing(false) }
            if cropEditing != oldValue { syncViewerZoomIfNeeded() }
        }
    }
    /// Picture › Retouch is open: the viewer shows the delivered picture with spot guides and takes clicks.
    /// Never true while `cropEditing` is; each mode leaves the other through its normal API.
    @Published var retouchEditing = false {
        didSet {
            if retouchEditing, depthSession.isPickingFocus { endPickingDepthFocus() }
            if retouchEditing, depthSession.depthMaskPickLayerID != nil { endPickingDepthMask() }
            if retouchEditing { endPickingColour() }
            if retouchEditing, smartMaskSession.clickMaskEditing { setClickMaskEditing(false) }
        }
    }
    @Published var selectedRetouchSpot: UUID?
    @Published var selectedRetouchOperation: UUID?
    /// The settings for the next spot, and the selected spot's settings while one is selected.
    @Published var retouchBrush = RetouchBrush()
    @Published var showRetouchSpots = true
    /// Pointer, drag and source-search state for Retouch, published separately from the workspace.
    let retouchSession = RetouchSession()
    /// Transient analysis status and preview overlay state for Smart Masks, published separately from the workspace.
    let smartMaskSession = SmartMaskSession()
    /// Transient analysis, caching and crop-preview state for video stabilisation, published separately from the workspace.
    let stabilisationSession = StabilisationSession()
    /// Transient analysis status, focus picking, and overlay state for Depth Effects, published separately from the workspace.
    let depthSession = DepthSession()
    @Published var cropPreset = FrameCrop.original
    @Published var cropGuide = LuttySettings.shared.cropGuide {
        didSet {
            if LuttySettings.shared.cropGuide != cropGuide {
                LuttySettings.shared.cropGuide = cropGuide
            }
        }
    }
    var geometryDragging: Bool {
        get { viewportStore.geometryDragging }
        set {
            if viewportStore.geometryDragging != newValue {
                viewportStore.geometryDragging = newValue
            }
        }
    }
    let cropRegion = CropDraft()
    var activeCropPreset: FrameCrop { cropEditing ? cropPreset : grade.crop }
    var activeGeometry: PictureGeometry { cropEditing ? cropRegion.geometry : grade.geometry }
    var activeCustomCropRatio: Double? { cropEditing ? cropRegion.customRatio : grade.customCropRatio }
    var cropDragStart: CGRect?
    var detectedFocalLength35: Double?
    @Published var speed = 1.0 {
        didSet {
            updatePlayerMute()
            if playing {
                invalidateNavigation()
                startTransport()
            }
        }
    }
    var steppedPlayback: Task<Void, Never>? {
        didSet { teardownBag.track("steppedPlayback", task: steppedPlayback) }
    }
    var keyMonitor: Any? {
        didSet { teardownBag.storeEventMonitor("keyMonitor", token: keyMonitor) }
    }
    let shortcuts = ShortcutRouter()
    var shortcutFocusObserver: NSObjectProtocol? {
        didSet { teardownBag.storeNotificationObserver("shortcutFocusObserver", token: shortcutFocusObserver) }
    }
    var shortcutMenuObserver: NSObjectProtocol? {
        didSet { teardownBag.storeNotificationObserver("shortcutMenuObserver", token: shortcutMenuObserver) }
    }
    var viewportSize: CGSize {
        get { viewportStore.viewportSize }
        set { if viewportStore.viewportSize != newValue { viewportStore.viewportSize = newValue } }
    }
    let viewerMetrics = ViewerMetrics()
    var scrubbing: Bool {
        get { viewportStore.scrubbing }
        set {
            if viewportStore.scrubbing != newValue {
                viewportStore.scrubbing = newValue
                frameFXPreview.schedulePausedPreviewIfNeeded(workspace: self)
            }
        }
    }
    var queuedSeek: (time: CMTime, precise: Bool)?
    /// The selected clip's frame timeline. A failed read is not kept, so the next split or step reads again.
    let timelineLoad = SharedAsyncLoad<VideoFrameTimeline>()
    var timelineCuts = TimelineCutQueue()
    var stepTask: Task<Void, Never>? {
        didSet { teardownBag.track("stepTask", task: stepTask) }
    }
    var stepPosition: CMTime?
    var accumulatedSteps = 0
    var navigationRevision = 0
    var activeSeek: CMTime?
    var seeking: Bool { activeSeek != nil }
    /// Viewer pan offset in logical view points (y up).
    var pan: CGSize {
        get { viewportStore.pan }
        set {
            if viewportStore.pan != newValue {
                viewportStore.pan = newValue
            }
        }
    }

    let player = AVPlayer()
    let viewerRedraw = PassthroughSubject<Void, Never>()
    var videoOutput: AVPlayerItemVideoOutput?
    var videoOutputDelegate: VideoOutputPullDelegate?
    var itemStatusObservation: NSKeyValueObservation?
    var lastPixels: CVPixelBuffer? {
        didSet { decodedFrame = nil }
    }
    var decodedFrame: (input: InputProfile, image: CIImage)?
    /// The exact preview of the selected still. Scopes, Auto, face crops, masks and saved pictures read this one.
    var stillImage: CIImage?
    /// The camera's own picture of the selected still, only for the viewer to draw until `stillImage` is ready.
    var provisionalStill: CIImage?
    /// Which way the person last stepped through the media: 1 or -1.
    var previewStep = 1
    var previewStepTime: ContinuousClock.Instant?
    /// The last two steps came close together.
    var previewStepsQuickly = false
    var stillSourceScale: CGFloat = 1
    /// The still at full resolution, used where the viewer magnifies the reduced preview.
    var fullResolutionStill: (url: URL, lensCorrection: Bool, input: InputProfile, image: CIImage)?
    var fullResolutionStillTask: Task<Void, Never>? {
        didSet { teardownBag.track("fullResolutionStillTask", task: fullResolutionStillTask) }
    }
    /// The input `stillImage` was developed for: Display, or `cameraRaw` for a RAW developed as scene light.
    var stillInput = InputProfile.display
    var orientation = CGAffineTransform.identity
    /// Clean aperture, orientation and natural size, shared with export.
    var videoGeometry: VideoFrameGeometry?
    var videoPixelSettings: [String: NSNumber]?
    /// HLG or PQ source, which lets the viewer request EDR.
    var sourceIsHighDynamicRange = false
    /// Keeps a prepared MKV remux from cache eviction while it is the selected clip.
    var preparedVideo: MediaFormats.PreparedVideo?
    /// Reverse play through `ReverseFrameBuffer`, which drives `lastPixels` itself.
    var bufferedPlaybackActive = false
    /// Notices when native reverse or fast play stops at the start of the timeline.
    var transportWatch: Task<Void, Never>? {
        didSet { teardownBag.track("transportWatch", task: transportWatch) }
    }
    var videoFrameRate = 30.0
    @Published var nativeSourceFPS = 30.0
    var sourceFrameDuration: CMTime? = nil
    @Published var hasAudioTrack = false
    @Published var showingSegmentSpeedPopover = false
    var loadedExamples: Bool {
        get { startupStore.loadedExamples }
        set {
            if startupStore.loadedExamples != newValue {
                startupStore.loadedExamples = newValue
            }
        }
    }
    var loadExamplesTask: Task<Void, Never>? {
        didSet { teardownBag.track("loadExamplesTask", task: loadExamplesTask) }
    }
    var captureReceipt: URL?
    var captureContent: URL?
    var needsContentSnapshot: Bool { captureContent != nil }
    var captureTargetTime: Double?
    var lastFrameTime: Double? {
        didSet {
            if lastFrameTime == nil {
                displayedFrameStamp = nil
            } else if let stamp = displayedFrameStamp, stamp.time.seconds != lastFrameTime {
                displayedFrameStamp = nil
            }
        }
    }
    var overlayTime: Double? {
        guard isVideo else { return nil }
        return playing || retimedCarrier != nil ? lastFrameTime ?? playhead : playhead
    }
    var captureState = CaptureState.pending
    @Published var captureImage: NSImage?
    var decisions: [URL: Grade] = [:]
    var importedLooks: Set<URL> = []
    var styleImportTask: Task<Void, Never>? {
        didSet { teardownBag.track("styleImportTask", task: styleImportTask) }
    }
    var pendingStyleImports = 0
    var styleFiles: [UUID: URL] = [:]
    /// The on-disk revision each imported style was parsed from. See `reloadChangedStyleFiles()`.
    var styleRevisions = StyleFileRevisions()
    var styleReloadTask: Task<Void, Never>? {
        didSet { teardownBag.track("styleReloadTask", task: styleReloadTask) }
    }
    var styleReloadRequested = false
    var styleFileObservation: NSObjectProtocol? {
        didSet { teardownBag.storeNotificationObserver("styleFileObservation", token: styleFileObservation) }
    }
    @Published var recentFolders: [URL] = []
    @Published var missingFiles: [URL] = []
    /// What Locate Folder… found, waiting for the person to relink or cancel.
    @Published var missingFolderSearch: MissingFolderSearch?
    var missingFolderSearchTask: Task<Void, Never>? {
        didSet { teardownBag.track("missingFolderSearchTask", task: missingFolderSearchTask) }
    }
    var sampleMissingFiles: [URL] = []
    struct PendingBookmarkCapture {
        let id: UUID
        let task: Task<Void, Never>
        var updateEdit: Bool
        var updateMoments: Bool
    }
    var libraryGlobal = LibraryGlobalState()
    var librarySlice = LibraryFolderSlice()
    /// Edits waiting to be written, and the write in progress.
    let libraryWrites = LibraryWriteQueue()
    var pendingLibraryMutations: LibraryMutationBatch {
        get { libraryWrites.pending }
        // Changes the batch in place, so recording one edit doesn't copy all the others.
        _modify { yield &libraryWrites.pending }
    }
    var loadedLibraryFiles: Set<String> = [] { didSet { readNewCameraFacts() } }
    var libraryBookmarkTasks: [String: PendingBookmarkCapture] = [:] {
        didSet {
            let handles = libraryBookmarkTasks.values.map(\.task)
            if handles.isEmpty {
                teardownBag.removeCleanup("libraryBookmarkTasks")
            } else {
                teardownBag.storeCleanup("libraryBookmarkTasks") {
                    for task in handles { task.cancel() }
                }
            }
        }
    }
    var activeSamplesDirectory: URL? = nil
    var missingReconcileTask: Task<Void, Never>? = nil {
        didSet { teardownBag.track("missingReconcileTask", task: missingReconcileTask) }
    }
    @Published var checkingMissingFiles = false
    @Published var libraryMarksLoaded = false
    var writeLibraryTask: Task<Void, Never>? {
        didSet { teardownBag.track("writeLibraryTask", task: writeLibraryTask) }
    }
    var flushingLibrary = false
    /// The project's files are being rewritten by something else, so autosave waits.
    var holdsProjectSidecarSaves = false
    var libraryRevision = 0
    var savedLibraryRevision = 0
    @Published var libraryRecoveryMessage: String?
    var saveEnabled = false { didSet { if saveEnabled { readNewCameraFacts() } } }
    var switchingMedia = false
    var loadTask: Task<Void, Never>? {
        didSet { teardownBag.track("loadTask", task: loadTask) }
    }
    private var playerObservation: Any?
    private var playerRateObservation: NSKeyValueObservation?
    var endObservation: NSObjectProtocol? {
        didSet { teardownBag.storeNotificationObserver("endObservation", token: endObservation) }
    }
    var isVideo: Bool { selection.map(GradeEngine.isVideo) ?? false }
    /// A Sony RAW still, which can develop with macOS's rendering or as linear scene light.
    var isRawStill: Bool { selection.map { !GradeEngine.isVideo($0) && $0.pathExtension.lowercased() == "arw" } ?? false }
    var viewerPlaysContinuously: Bool { isVideo && (player.rate != 0 || seeking || bufferedPlaybackActive) }

    func requestViewerRedraw() {
        viewerRedraw.send()
    }

    final class VideoOutputPullDelegate: NSObject, AVPlayerItemOutputPullDelegate, Sendable {
        let onMediaDataWillChange: @Sendable () -> Void

        nonisolated init(_ onMediaDataWillChange: @escaping @Sendable () -> Void) {
            self.onMediaDataWillChange = onMediaDataWillChange
        }

        nonisolated func outputMediaDataWillChange(_ sender: AVPlayerItemOutput) {
            onMediaDataWillChange()
        }
    }

    init() {
        layoutStore.onLayoutChanged = { [weak self] in self?.requestViewerRedraw() }
        stylePreviewStore.onHoverChanged = { [weak self] in self?.requestViewerRedraw() }
        viewportStore.onRedrawNeeded = { [weak self] in self?.requestViewerRedraw() }
        recordTrayObserver = recordTrayState.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
        compositeReturnObserver = compositeReturn.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
        compositeReturnURLObserver = compositeReturn.$returnSourceURL
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] url in
                MainActor.assumeIsolated {
                    guard let self, let url else { return }
                    self.syncCompositeEditorReturnContext(for: url)
                }
            }
        mediaCatalogPhaseObserver = mediaCatalog.$phase
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] phase in
                MainActor.assumeIsolated {
                    guard let self, phase == .finished,
                          let pending = self.pendingFolderDefaultOrderFor,
                          self.currentFolder?.standardizedFileURL == pending else { return }
                    self.pendingFolderDefaultOrderFor = nil
                    Task { @MainActor [weak self] in
                        guard let self, self.currentFolder?.standardizedFileURL == pending else { return }
                        self.applyFolderDefaultOrderIfNeeded()
                    }
                }
            }
        cropGuideObserver = LuttySettings.shared.$cropGuide.dropFirst().removeDuplicates()
            .sink { [weak self] next in
                MainActor.assumeIsolated {
                    guard let self, self.cropGuide != next else { return }
                    self.cropGuide = next
                }
            }
        // "Media opens at" also decides what Fit does, so an open picture follows it at once.
        openingZoomObserver = LuttySettings.shared.objectWillChange
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.syncViewerZoomIfNeeded() }
            }
        brushDefaultsObserver = LuttySettings.shared.$brushDefaults.dropFirst().removeDuplicates()
            .sink { [weak self] next in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let previous = self.lastObservedBrushDefaults
                    guard previous != next else { return }
                    self.styleBrush.rebase(from: previous, to: next)
                    self.lastObservedBrushDefaults = next
                }
            }
        retouchBrush.apply(
            LuttySettings.shared.retouchBrushDefaults(for: retouchBrush.tool.brushFamily),
            sourceSize: sourceSize
        )
        retouchBrushDefaultsObserver = LuttySettings.shared.$retouchBrushDefaults.dropFirst().removeDuplicates()
            .sink { [weak self] next in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let previous = self.lastObservedRetouchBrushDefaults
                    guard previous != next else { return }
                    let family = self.retouchBrush.tool.brushFamily
                    let oldDefaults = previous[family] ?? RetouchBrushFamilyDefaults.factory(for: family)
                    let newDefaults = next[family] ?? RetouchBrushFamilyDefaults.factory(for: family)
                    self.retouchBrush.rebase(from: oldDefaults, to: newDefaults, sourceSize: self.sourceSize)
                    self.lastObservedRetouchBrushDefaults = next
                }
            }
        let launchedForCapture = layoutStore.captureLayout != nil
        if !launchedForCapture { resumeCloudJobsAtLaunch() }
        placeNames.onPersist = { [weak self] dictionary in
            guard let self, !self.isCaptureSession, !launchedForCapture else { return }
            self.persistPlaceNames(dictionary)
        }
        workflow.onMarkDeltasChanged = { [weak self] changes in
            guard let self, !self.isCaptureSession, !launchedForCapture else { return }
            self.persistMarkChanges(changes)
        }
        workflow.onMarkVisibilityChanged = { [weak self] in
            guard let self else { return }
            if self.mediaSort == .stars || self.mediaFilter.minStars > 0 { self.invalidateMediaLists() }
            self.objectWillChange.send()
            if self.grade.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                self.requestViewerRedraw()
            }
        }
        placeNames.setLookupEnabled(!launchedForCapture && !isCaptureSession && LuttySettings.shared.lookUpPlaceNames)
        placeNameSettingsObserver = LuttySettings.shared.$lookUpPlaceNames.dropFirst().removeDuplicates()
            .sink { [weak self] enabled in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.placeNames.setLookupEnabled(!launchedForCapture && !self.isCaptureSession && enabled)
                    if enabled, !launchedForCapture, !self.isCaptureSession { self.resolvePlaceNamesIfNeeded() }
                }
            }
        // A new or cleared place name changes headers, tooltips and search matches.
        placeNameRevisionObserver = placeNames.$revision.dropFirst().removeDuplicates()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.mediaCatalog.sectionCache = nil
                    self.invalidateMediaLists()
                    if self.mediaCatalogNeeded, self.mediaCatalog.phase == .idle {
                        self.refreshMediaCatalog()
                    } else if !self.mediaCatalogNeeded, self.mediaCatalog.phase != .idle {
                        self.refreshMediaCatalog()
                    }
                    self.objectWillChange.send()
                    self.requestViewerRedraw()
                }
            }
        // Plan 116: Workflows no longer hijacks Batch's Apply picker.
        batchWorkflowWatch = nil
        workflowGraphWatch = Publishers.MergeMany([
            automation.$viewMode.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            automation.$graphUndo.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            automation.$recordingAsset.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            automation.$recordingUnify.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            automation.$recordingComposite.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            automation.$recordingCapturedCount.dropFirst().removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ])
        .sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
        workflowGraphNoticeObserver = automation.$graphUndo.dropFirst()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.lastCommandNotice != nil { self?.lastCommandNotice = nil }
                }
            }
        automation.onFailure = { [weak self] in self?.report($0) }
        automation.onSuccess = { [weak self] in self?.succeeded(doing: $0) }
        automation.onInvalidateDryRun = { [weak self] in
            guard let self else { return }
            self.workflowDryRunTask?.cancel()
            self.workflowDryRunTask = nil
            self.workflowDryRunToken += 1
            self.workflowNodePreviewTask?.cancel()
            self.workflowNodePreviewTask = nil
            self.workflowNodePreviewToken += 1
        }
        tutorials.isWorkflowRecordingActive = { [weak self] in
            guard let self, let source = self.tutorials.run?.source else { return false }
            return self.automation.isRecording && self.automation.recordingAsset == source
        }
        tutorials.onRunBegan = { [weak self] guide, stepIndex in
            guard let self else { return }
            if guide.steps.contains(where: { $0.action.kind == .record }) {
                let hadUserDraft = self.automation.unsaved
                    || !self.automation.draft.steps.isEmpty
                    || self.automation.draft.actionableCount > 0
                self.automation.beginTutorialWorkflowDraft()
                self.tutorials.markStashedWorkflowDraft(hadUserDraft || self.automation.usingTutorialWorkflowDraft)
            }
            if let addIndex = guide.steps.firstIndex(where: { $0.action.kind == .reelAdd }),
               stepIndex <= addIndex, self.unifyLoaded, !self.unify.selection.isEmpty {
                self.tutorials.setPendingReelChoice(true)
            }
            if guide == .smartMasks || guide == .objectTracking {
                LuttySectionRegistry.open("styles.layers")
            } else if guide == .depth {
                LuttySectionRegistry.open("picture.depth")
            }
        }
        tutorials.onRunEnded = { [weak self] guide, _, source, stashedWorkflowDraft, stashedUnifyReel in
            guard let self else { return }
            if stashedWorkflowDraft || self.automation.usingTutorialWorkflowDraft {
                self.automation.endTutorialWorkflowDraft()
            } else if guide.steps.contains(where: { $0.action.kind == .record }),
                      let source,
                      self.automation.recordingAsset == source {
                self.pauseWorkflowRecording()
            }
            if stashedUnifyReel || (self.unifyLoaded && self.unify.hasStashedTutorialReel) {
                self.unify.restoreStashedReelAfterTutorial()
            }
            if let saved = self.stashedTutorialCarouselExport {
                self.stashedTutorialCarouselExport = nil
                self.batchCarouselOptions = saved.options
                self.exportLocation = saved.location
            }
        }
        helpTopicObserver = Publishers.Merge(
            LuttySettingsFocusBus.shared.$requestedHelpQuerySerial.dropFirst().map { _ in
                LuttySettingsFocusBus.shared.requestedHelpQuery
            },
            LuttySettingsFocusBus.shared.$requestedHelpTopicID.dropFirst()
        )
        .sink { [weak self] topic in
            MainActor.assumeIsolated {
                guard let self, let topic, !topic.isEmpty else { return }
                self.openHelp(topicQuery: topic)
            }
        }
        smartMaskOverlayTutorialObserver = smartMaskSession.$overlay
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] mode in
                MainActor.assumeIsolated {
                    guard let self, mode != .off,
                          self.tutorials.expected == .maskOverlay,
                          self.selection == self.tutorials.run?.source else { return }
                    self.tutorials.perform(.maskOverlay)
                }
            }
        profileTabRequest = LuttyProfiler.active?.begin("tab.request", page: page.automationName, outcome: "launch")
        profilePreviewRequest = profileTabRequest
        playerRateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.requestViewerRedraw() }
        }
        playerObservation = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15),
                                                           queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, self.isVideo, !self.scrubbing, !self.seeking, time.seconds.isFinite else { return }
                let position = min(self.duration, max(0, time.seconds))
                if self.playhead != position { self.playhead = position }
                self.enforcePlayMomentsOnlyIfNeeded(at: position)
            }
        }
        teardownBag.storeTimeObserver("playerObservation", token: playerObservation, on: player)
        let workspaceID = ObjectIdentifier(self)
        teardownBag.storeCleanup("analysisPlaybackTracker") {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    AnalysisPlaybackTracker.shared.unregister(workspaceID: workspaceID)
                }
            } else {
                Task { @MainActor in
                    AnalysisPlaybackTracker.shared.unregister(workspaceID: workspaceID)
                }
            }
        }
        let autoBiasObserver = NotificationCenter.default.addObserver(
            forName: .luttyAutoBiasStoreDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPersonalAutoPreference()
            }
        }
        teardownBag.storeNotificationObserver("autoBiasStoreChange", token: autoBiasObserver)
        let sharedHistoryObserver = NotificationCenter.default.addObserver(
            forName: .luttySharedHistoryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.hasActiveProject else { return }
                async let entries = SharedHistoryStore.shared.resolvedEntries()
                async let copiesBytes = SharedHistoryStore.shared.totalCopiesBytes()
                self.projectSession.sharedItems = await entries
                self.projectSession.sharedCopiesBytes = await copiesBytes
            }
        }
        teardownBag.storeNotificationObserver("sharedHistoryChange", token: sharedHistoryObserver)
        loadExportSets()
        loadUserExportPresets()
    }

    deinit {
        teardownBag.cancelAll()
    }

    var autoFrameTask: Task<Void, Never>? {
        didSet { teardownBag.track("autoFrameTask", task: autoFrameTask) }
    }
    var autoFrameRequest = 0
    /// The draft from before the last applied suggestion, so Undo can step back without discarding the whole crop.
    var autoFrameUndo: Grade?
    /// The mode and resulting draft of the last suggestion placed in the crop draft, so Apply can record it as a
    /// step that analyses each target again, unless the crop was adjusted by hand afterwards.
    var autoFrameResult: (mode: AutoFrameMode, draft: Grade)?
    /// Set while Apply commits an unchanged Auto Frame suggestion, so a recording stores the mode and not the numbers.
    var recordedAutoFrameMode: AutoFrameMode?
    /// The RAW lens profile setting the shown still was developed with, or nil before one is requested.
    var stillLensCorrection: Bool?
    @Published var autoFraming = false

    // MARK: Multi preview storage (plan 56, MultiPreviewPlayback.swift)
    /// The Multi preview's cells, cell players and audio routing. Idle, with no players, while Single shows.
    lazy var multiPreview = MultiPreviewModel(workspace: self)

    // MARK: Enhance storage (WorkspaceEnhance.swift)
    /// Session-only results per file, read by the Enhance control's chips. Never saved. Saved Frame and Audio opt-outs
    /// live in `librarySlice.enhanceByFile`; this revision redraws the bar when one changes without an edit.
    var enhanceReceipts: [URL: EnhanceReceipt] {
        get { enhanceStore.receipts }
        set {
            enhanceStore.receipts = newValue
            if !newValue.isEmpty, !isCaptureSession {
                LuttySettings.shared.markFirstRunStepCompleted("enhance")
            }
        }
    }
    var enhancePreferenceRevision: Int {
        get { enhanceStore.preferenceRevision }
        set { enhanceStore.preferenceRevision = newValue }
    }
    /// A failure or "nothing to change" note, shown in the bar only for the file it belongs to.
    var enhanceNotice: (asset: URL, text: String)? {
        get { enhanceStore.notice }
        set { enhanceStore.notice = newValue }
    }
    /// The file a run is analysing, from the press until its result lands or is dropped.
    var enhancingAsset: URL? {
        get { enhanceStore.enhancingAsset }
        set { enhanceStore.enhancingAsset = newValue }
    }
    /// True once a run has taken over 500 ms, so quick runs never flash a spinner.
    var enhanceSpinner: Bool {
        get { enhanceStore.spinner }
        set { enhanceStore.spinner = newValue }
    }
    var enhanceTask: Task<Void, Never>? {
        didSet { teardownBag.track("enhanceTask", task: enhanceTask) }
    }
    var enhanceSpinnerTask: Task<Void, Never>? {
        didSet { teardownBag.track("enhanceSpinnerTask", task: enhanceSpinnerTask) }
    }
    /// Bumped by every run and cancel, so a superseded result can tell it belongs to nobody.
    var enhanceRequest = 0
    /// How many Enhance runs on the open file have finished, even if they found nothing to change.
    var enhanceRunsFinished = 0
    /// Batch Enhance (WorkspaceBatchEnhance.swift): progress and the last run's summary, then its run and request.
    var batchEnhance: BatchEnhanceState {
        get { enhanceStore.batch }
        set {
            enhanceStore.batch = newValue
            if !newValue.running, newValue.summary != nil, !isCaptureSession {
                LuttySettings.shared.markFirstRunStepCompleted("enhance")
            }
        }
    }
    var batchEnhanceTask: Task<Void, Never>? {
        didSet { teardownBag.track("batchEnhanceTask", task: batchEnhanceTask) }
    }
    var batchEnhanceRequest = 0
    /// The files the running Batch Enhance was given, or nil when it uses Batch's own targets.
    var batchEnhanceFiles: [URL]?
    /// The last request whose result was applied, even if it found nothing to change.
    var batchEnhanceAppliedRequest: Int?
    /// Enhance on Open (WorkspaceFolderEnhance.swift): the open folder's setting, its one serial run and request,
    /// the run's Jobs row, a re-check for files added mid-run, the pause while other work runs, and per-session
    /// analysis failures by path and revision.
    var folderEnhanceEnabled: Bool {
        get { enhanceStore.folderEnabled }
        set { enhanceStore.folderEnabled = newValue }
    }
    var folderEnhanceTask: Task<Void, Never>? {
        didSet { teardownBag.track("folderEnhanceTask", task: folderEnhanceTask) }
    }
    var folderEnhanceRequest = 0
    var folderEnhanceJob: UUID?
    var folderEnhanceRecheck = false
    var folderEnhanceWaiter: CheckedContinuation<Void, Never>?
    var folderEnhanceWatch: AnyCancellable?
    var folderEnhanceFailures: [String: UnifyFileFingerprint] = [:]
    /// Analyse on Open (WorkspaceFolderAnalyze.swift): the open folder's setting, its background runner task,
    /// request token, Jobs row, folder watcher, pending recheck URLs, and Combine pause waiter.
    @Published var folderAnalyzeEnabled = false
    var folderAnalyzeTask: Task<Void, Never>? {
        didSet { teardownBag.track("folderAnalyzeTask", task: folderAnalyzeTask) }
    }
    var folderAnalyzeRequest = 0
    var folderAnalyzeJob: UUID?
    var folderAnalyzePendingURLs: [URL] = []
    var folderAnalyzeHasPendingFullScan = false
    var folderAnalyzeWatcher: FolderWatcher?
    var folderAnalyzeWatchedFolder: URL?
    var folderAnalyzeWatchedRecursive = false
    let folderAnalyzePauseWaiter = FolderAnalysisCombineWaiter()

    private func labelEdit(from original: Grade) -> (label: String, scope: EditScope) {
        if original.timeline != grade.timeline { return ("Edit Timeline", .timeline) }
        if original.reelCover != grade.reelCover {
            if let before = original.reelCover, let after = grade.reelCover,
               before.timeSeconds == after.timeSeconds,
               before.sourceTimeSeconds == after.sourceTimeSeconds,
               before.gridOffset != after.gridOffset {
                return ("Adjust Reel Cover", .timeline)
            }
            return grade.reelCover == nil ? ("Clear Reel Cover", .timeline) : ("Set Reel Cover", .timeline)
        }
        if original.audio != grade.audio { return ("Adjust Audio", .audio) }
        if original.pictureReplacements != grade.pictureReplacements { return ("Replace Screen", .timeline) }
        if original.textOverlays != grade.textOverlays { return ("Edit Text Overlays", .text) }
        if original.geometry.normalized != grade.geometry.normalized {
            if original.geometry.straighten != grade.geometry.straighten { return ("Straighten", .picture) }
            if original.geometry.vertical != grade.geometry.vertical || original.geometry.horizontal != grade.geometry.horizontal {
                return ("Adjust Perspective", .picture)
            }
            if original.geometry.distortion != grade.geometry.distortion { return ("Adjust Lens Distortion", .picture) }
            if original.geometry.stretch != grade.geometry.stretch { return ("Adjust Stretch", .picture) }
            return ("Change Geometry", .picture)
        }
        if original.crop != grade.crop || original.cropRectangle != grade.cropRectangle ||
            original.customCropRatio != grade.customCropRatio || original.cropVariants != grade.cropVariants {
            return ("Change Crop", .picture)
        }
        if original.stabilisation != grade.stabilisation { return stabilisationEditLabel(from: original) }
        if original.retouch != grade.retouch || original.retouchOperations != grade.retouchOperations, let selection {
            let change = EditHistoryChange(media: selection, before: original, after: grade)
            return (change.inferredLabel, change.inferredScope ?? .picture)
        }
        if original.shotMatch != grade.shotMatch {
            return labelShotMatchEdit(from: original)
        }
        if original.shotGrades != grade.shotGrades {
            if let matchLabel = labelShotMatchEditIfOnlyShotMatchChanged(from: original) { return matchLabel }
            if original.picture != grade.picture { return ("Edit Adjustments", .styles) }
            return ("Edit Shot Adjustments", .styles)
        }
        if original.picture != grade.picture {
            var depthProbe = original.picture
            depthProbe.depth = grade.picture.depth
            if depthProbe == grade.picture && original.picture.depth != grade.picture.depth {
                let inferred = EditHistoryChange(media: selection ?? URL(fileURLWithPath: "/"), before: original, after: grade).inferredLabel
                return (inferred == "Edit Media" ? "Depth Effects" : inferred, .picture)
            }
            var probe = original.picture
            probe.rgb = grade.picture.rgb
            if probe == grade.picture && original.picture.rgb != grade.picture.rgb {
                return ("Adjust RGB", .styles)
            }
            return ("Edit Adjustments", .styles)
        }
        if original.input != grade.input, original.input == .cameraRaw || grade.input == .cameraRaw {
            return ("Change RAW Rendering", .styles)
        }
        if original.input != grade.input || original.technicalLook?.id != grade.technicalLook?.id ||
            original.unresolvedTechnicalStyle != grade.unresolvedTechnicalStyle {
            return ("Change Input Profile", .styles)
        }
        if original.rendering != grade.rendering {
            return (grade.input == .cameraRaw ? "Change RAW Rendering" : "Change Base Contrast", .styles)
        }
        if original.autoMode != grade.autoMode { return ("Change Auto", .styles) }
        if let maskLabel = smartMaskContinuousEditLabel(from: original) { return (maskLabel, .styles) }
        let inferred = EditHistoryChange(media: selection ?? URL(fileURLWithPath: "/"), before: original, after: grade).inferredLabel
        if inferred != "Edit Media" && inferred != "Adjust Style" {
            return (inferred, .styles)
        }
        return ("Edit Styles", .styles)
    }

    private func continuousEditKey(from original: Grade, to grade: Grade) -> String? {
        if let before = original.reelCover, let after = grade.reelCover,
           before.gridOffset != after.gridOffset,
           before.timeSeconds == after.timeSeconds,
           before.sourceTimeSeconds == after.sourceTimeSeconds {
            var probe = original
            probe.reelCover = after
            if probe.shotMatch == grade.shotMatch,
               probe.shotGrades == grade.shotGrades,
               probe.matchesCommittedFieldsExceptShotMatchAndShotGrades(grade) {
                return "reelCover.gridOffset"
            }
        }
        if let key = grade.shotMatchContinuousEditKey(from: original) { return key }
        if original.shotGrades != grade.shotGrades {
            return grade.shotPictureContinuousEditKey(from: original)
        }
        if original.geometry.normalized != grade.geometry.normalized {
            let before = original.geometry.normalized
            let after = grade.geometry.normalized
            let controls: [(String, KeyPath<PictureGeometry, Double>)] = [
                ("straighten", \.straighten), ("vertical", \.vertical),
                ("horizontal", \.horizontal), ("stretch", \.stretch), ("distortion", \.distortion),
            ]
            let changed = controls.filter { before[keyPath: $0.1] != after[keyPath: $0.1] }
            if changed.count == 1, before.quarterTurns == after.quarterTurns,
               before.flipHorizontal == after.flipHorizontal, before.flipVertical == after.flipVertical {
                return "geometry." + changed[0].0
            }
        }
        if let key = stabilisationContinuousEditKey(from: original) { return key }
        if original.audio != grade.audio {
            let before = original.audio
            let after = grade.audio
            if before.gainDB != after.gainDB, before.noiseReduction == after.noiseReduction { return "audio.gain" }
            if before.noiseReduction != after.noiseReduction, before.gainDB == after.gainDB { return "audio.noise" }
            let changed = AudioEdits.EQBand.allCases.filter { band in
                AudioEdits.EQChannel.allCases.contains { channel in
                    before.eqGain(for: band, channel: channel) != after.eqGain(for: band, channel: channel)
                }
            }
            if changed.count == 1, let band = changed.first { return "audio.eq.\(band.rawValue)" }
        }
        if grade.onlyClipPictureChanged(from: original) {
            if let depthKey = depthContinuousEditKey(from: original.picture, to: grade.picture) {
                return depthKey
            }
            return pictureContinuousEditKey(from: original.picture, to: grade.picture, prefix: "picture")
        }
        if let key = StyleStackEditing.slotStrengthEditKey(from: original, to: grade) { return key }
        if original.styleLayers != grade.styleLayers,
           original.styleLayers.map(\.id) == grade.styleLayers.map(\.id) {
            let changes = zip(original.styleLayers, grade.styleLayers).filter(!=)
            guard changes.count == 1, let (old, next) = changes.first else { return nil }
            var comparable = old
            comparable.name = next.name
            if comparable == next { return "layerName." + next.id.uuidString }
            comparable = old
            comparable.strength = next.strength
            if comparable == next { return "strength." + next.id.uuidString }
            comparable = old
            comparable.adjustments = next.adjustments
            if comparable == next {
                return adjustmentLayerContinuousEditKey(id: next.id, from: old.adjustments, to: next.adjustments)
            }
            comparable = old
            comparable.texture = next.texture
            if comparable == next {
                let oldTexture = old.texture ?? StyleTexture()
                let texture = next.texture ?? StyleTexture()
                let changed = [(oldTexture.glow != texture.glow, "glow."), (oldTexture.grain != texture.grain, "grain."),
                               (oldTexture.halation != texture.halation, "halation.")].filter(\.0)
                if changed.count == 1 { return changed[0].1 + next.id.uuidString }
            }
            if let key = SmartMaskEditing.refinementEditKey(from: old, to: next) { return key }
        }
        if original.retouchOperations != grade.retouchOperations,
           original.retouchOperations.map(\.id) == grade.retouchOperations.map(\.id) {
            let changes = zip(original.retouchOperations, grade.retouchOperations).filter(!=)
            if changes.count == 1, let (old, next) = changes.first {
                var comparable = old
                comparable.opacity = next.opacity
                if comparable == next { return "retouch-opacity." + next.id.uuidString }
                comparable = old
                comparable.start = next.start
                comparable.end = next.end
                if comparable == next { return "retouch-time." + next.id.uuidString }
                if case .stroke(var oldStroke) = old, case .stroke(let nextStroke) = next {
                    oldStroke.strength = nextStroke.strength
                    if oldStroke == nextStroke { return "retouch-strength." + next.id.uuidString }
                }
            }
        }
        if original.textOverlays != grade.textOverlays,
           original.textOverlays.map(\.id) == grade.textOverlays.map(\.id) {
            let changes = zip(original.textOverlays, grade.textOverlays).filter(!=)
            guard changes.count == 1, let (old, next) = changes.first else { return nil }
            var comparable = old
            comparable.content = next.content
            if comparable == next { return "text." + next.id.uuidString }
            comparable = old
            comparable.position = next.position
            if comparable == next { return "text-position." + next.id.uuidString }
            comparable = old
            comparable.fontScale = next.fontScale
            if comparable == next { return "text-size." + next.id.uuidString }
            comparable = old
            comparable.opacity = next.opacity
            if comparable == next { return "text-opacity." + next.id.uuidString }
            comparable = old
            comparable.start = next.start
            if comparable == next { return "text-start." + next.id.uuidString }
            comparable = old
            comparable.end = next.end
            if comparable == next { return "text-end." + next.id.uuidString }
        }
        return nil
    }

    func clearPreviewCache() {
        posterCache.clearEntries()
        rawPreviewCache.clear()
        fullResolutionStillTask?.cancel()
        fullResolutionStillTask = nil
        fullResolutionStill = nil
        posters.reset()
        provisionalPosters.removeAll()
        styleThumbnailGeneration += 1
        let generation = styleThumbnailGeneration
        Task { [styleThumbnails] in await styleThumbnails.reset(to: generation) }
        do {
            _ = try PreviewCache.configured().clear()
            succeeded(doing: "clear the preview cache")
            status = "Preview cache cleared."
        } catch {
            report(error, doing: "clear the preview cache")
        }
    }

    /// Removes reusable analysis records on a background task.
    func clearAnalysisCache() {
        guard !clearingAnalysisCache else { return }
        clearingAnalysisCache = true
        status = "Emptying analysis cache…"
        Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> Result<Int, any Error>? in
                guard let cache = AnalysisCache.shared else { return nil }
                return Result { try cache.clear() }
            }.value
            await StabilisationAnalyzer.shared.clearMemoryCache()
            guard let self else { return }
            self.stabilisationCacheCleared()
            self.clearingAnalysisCache = false
            switch outcome {
            case nil:
                self.status = "The analysis cache is disabled."
            case .success(let removed):
                self.succeeded(doing: "empty the analysis cache")
                self.status = removed == 0
                    ? "Analysis cache is already empty."
                    : "Analysis cache emptied (\(removed) \(removed == 1 ? "entry" : "entries") removed)."
            case .failure(let error):
                self.report(error, doing: "empty the analysis cache")
            }
        }
    }

    func copyDebugInfo() {
        copyDetailedDebugInfo()
    }

    /// Opens Help (and optionally expands Search Help filtered to `topicQuery`) without cancelling a running tutorial (`UX-127`).
    func openHelp(topicQuery: String? = nil) {
        OptionTooltips.dismissAll()
        if previewFullscreen { leavePreviewFullscreen() }
        if page != .help {
            page = .help
        }
        if !layout.isShown(.inspector) {
            showLayoutRegion(.inspector)
        }
        if let topicQuery {
            let trimmed = topicQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                LuttySectionRegistry.open("help.search")
                if let topic = HelpTopic.allHelpTopics.first(where: {
                    $0.id == trimmed || $0.title.caseInsensitiveCompare(trimmed) == .orderedSame
                }) {
                    helpSearchQuery = topic.title
                    expandedHelpTopicID = topic.id
                } else {
                    helpSearchQuery = trimmed
                    expandedHelpTopicID = nil
                }
            }
        }
    }

    /// Pauses the running tutorial immediately, releasing the spotlight and saving the resume point (`UX-128`).
    func pauseTutorial() {
        tutorials.pause()
    }

    /// Restores any stashed workflow draft or Unify reel during app termination without clearing the saved tutorial resume point (`UX-287`, `UX-128`).
    func restoreTutorialStashesForQuit() {
        if automation.usingTutorialWorkflowDraft || tutorials.run?.stashedWorkflowDraft == true {
            automation.endTutorialWorkflowDraft()
        } else if let run = tutorials.run,
                  run.guide.steps.contains(where: { $0.action.kind == .record }),
                  let source = run.source,
                  automation.recordingAsset == source {
            pauseWorkflowRecording()
        }
        if unifyLoaded && (unify.hasStashedTutorialReel || tutorials.run?.stashedUnifyReel == true) {
            unify.restoreStashedReelAfterTutorial()
        }
        if let saved = stashedTutorialCarouselExport {
            stashedTutorialCarouselExport = nil
            batchCarouselOptions = saved.options
            exportLocation = saved.location
        }
    }

    /// Resumes a paused or cancelled tutorial at `stepIndex`, preparing samples and layout regions (`UX-128`).
    func resumeTutorial(_ guide: TutorialGuide, at stepIndex: Int) {
        let samples = prepareTutorialLayoutAndSamples(for: guide, clearSelectionOnSelectStep: false)
        var effectiveStepIndex = stepIndex
        if guide == .workflows,
           let recordIndex = guide.steps.firstIndex(where: { $0.action.kind == .record }),
           effectiveStepIndex > recordIndex,
           !automation.usingTutorialWorkflowDraft || automation.draft.actionableCount == 0 {
            effectiveStepIndex = recordIndex
        } else if let addIndex = guide.steps.firstIndex(where: { $0.action.kind == .reelAdd }),
                  effectiveStepIndex > addIndex,
                  !unifyLoaded || unify.selection.isEmpty {
            effectiveStepIndex = addIndex
        } else if guide.steps.indices.contains(effectiveStepIndex),
                  guide.steps[effectiveStepIndex].action.kind == .revealExport,
                  currentExportResult?.outputs.isEmpty != false,
                  let exportIndex = guide.steps[..<effectiveStepIndex].lastIndex(where: { $0.action.kind == .export }) {
            effectiveStepIndex = exportIndex
        }
        tutorials.resume(guide, at: effectiveStepIndex)
        if !samples.isEmpty {
            let missing = samples.filter { !media.contains($0) }
            if !missing.isEmpty { add(missing, preservingOrder: true) }
            if libraryFiltersActive { clearLibraryFilters() }
        }
        if let targetPage = tutorials.run?.step.page, page != targetPage {
            page = targetPage
        }
        if tutorials.expected == .cullSelectPicks {
            setCullMode(true)
        }
        if let source = tutorials.run?.source, selection != source {
            openExample(source)
        }
        tutorials.focusTarget()
    }

    /// Auto-advances `UX-218` Smart Masks and Depth Blur tutorial steps when the user completes them via any UI path.
    private func reportTutorialGradeChanges(from previous: Grade, to current: Grade) {
        guard let expected = tutorials.expected else { return }
        switch expected {
        case .addStyleLayer:
            if current.styleLayers.count > previous.styleLayers.count {
                tutorials.perform(.addStyleLayer)
            }
        case .maskSubject:
            if current.styleLayers.contains(where: { $0.mask == .smart && $0.smartMask?.kind == .subject }) {
                tutorials.perform(.maskSubject)
            }
        case .maskObjectSelect:
            if current.styleLayers.contains(where: {
                $0.mask == .smart
                    && $0.smartMask?.kind == .object
                    && !($0.smartMask?.objectTrack?.keyframes.isEmpty ?? true)
            }) {
                tutorials.perform(.maskObjectSelect)
            }
        case .duplicateInvertedMask:
            if current.styleLayers.count > previous.styleLayers.count {
                let added = current.styleLayers.filter { layer in
                    !previous.styleLayers.contains(where: { $0.id == layer.id })
                }
                let isInvertedCopy = added.contains { candidate in
                    previous.styleLayers.contains { original in
                        original.mask == candidate.mask && original.maskInverted != candidate.maskInverted
                    }
                }
                if isInvertedCopy {
                    tutorials.perform(.duplicateInvertedMask)
                }
            }
        case .depthPickFocus:
            if current.picture.depth?.blur.focusMode == .point {
                tutorials.perform(.depthPickFocus)
            }
        case .depthBlur:
            let oldAmount = previous.picture.depth?.blur.amount ?? 0
            let newAmount = current.picture.depth?.blur.amount ?? 0
            if newAmount > 0 && newAmount != oldAmount {
                tutorials.perform(.depthBlur)
            }
        case .depthHaze:
            let oldAmount = previous.picture.depth?.haze.amount ?? 0
            let newAmount = current.picture.depth?.haze.amount ?? 0
            if newAmount > 0 && newAmount != oldAmount {
                tutorials.perform(.depthHaze)
            }
        case .motionBlur:
            if current.picture.motionBlur > 0 && current.picture.motionBlur != previous.picture.motionBlur {
                tutorials.perform(.motionBlur)
            }
        default:
            break
        }
    }

    func styleTooltip(_ title: String, look: Cube?) -> String {
        guard let look else { return "Show the image with its input and Auto adjustments, without a creative style." }
        if let stock = look.stockLook {
            if let detail = stock.detail { return detail }
            switch stock {
            case .warm: return "Built-in style. Warms the overall colour balance."
            case .cool: return "Built-in style. Cools the overall colour balance."
            case .mono: return "Built-in style. Renders the image in black and white."
            case .richContrast: return "Built-in style. Deepens shadows and strengthens contrast."
            case .vibrant: return "Built-in style. Boosts colour intensity."
            default: return "Built-in creative style."
            }
        }
        let source = styleFiles[look.id]?.lastPathComponent ?? title
        if look.partial {
            return [source, "Applied " + look.applied.joined(separator: ", "),
                    look.approximated.isEmpty ? "" : "Approximated " + look.approximated.joined(separator: ", "),
                    look.skipped.isEmpty ? "" : "Skipped " + look.skipped.joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        guard let analysis = look.analysis else { return "Imported style · " + source }
        return (["Imported style · " + source, analysis.summary] + analysis.warnings).joined(separator: "\n")
    }

    private func takeAuto(_ adjustment: AutoAdjustment?) {
        takesAutoQuietly = cullActive && !multiPreview.isActive
        defer { takesAutoQuietly = false }
        grade.autoAdjustment = adjustment
    }

    func refreshAuto() async {
        guard let selection else { return }
        let key = autoKey
        if !needsAutoAnalysis {
            loadedAutoKey = key
            if grade.autoAdjustment != nil { takeAuto(nil) }
            return
        }
        if hasCurrentAuto, grade.autoAdjustment != nil { return }
        if let cached = autoResults[key] {
            if let index = autoResultsOrder.firstIndex(of: key) { autoResultsOrder.remove(at: index) }
            autoResultsOrder.append(key)
            loadedAutoKey = key
            takeAuto(cached)
            return
        }
        let profile = LuttyProfiler.active
        let trace = profile?.begin("auto.start", page: page.automationName)
        defer { profile?.record("auto.end", trace: trace, since: trace, outcome: Task.isCancelled ? "cancelled" : nil) }
        var settings = grade
        settings.styleLayers = []
        settings.autoAdjustment = nil
        if grade.autoAdjustment != nil { takeAuto(nil) }
        let engine = previewEngine
        let task = Task.detached(priority: .utility) {
            try await engine.preparedGrade(for: selection, with: settings).autoAdjustment
        }
        do {
            let adjustment = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled, key == autoKey else { return }
            if let adjustment {
                if let index = autoResultsOrder.firstIndex(of: key) { autoResultsOrder.remove(at: index) }
                autoResultsOrder.append(key)
                autoResults[key] = adjustment
                while autoResultsOrder.count > 64 {
                    autoResults[autoResultsOrder.removeFirst()] = nil
                }
            }
            loadedAutoKey = key
            takeAuto(adjustment)
            succeeded(doing: "work out Auto Adjust")
        } catch where !Task.isCancelled {
            report(error, doing: "work out Auto Adjust", unaffected: "Your edits are unchanged.")
        } catch {}
    }
}
