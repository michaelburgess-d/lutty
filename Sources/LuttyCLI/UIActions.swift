import CoreGraphics
import Foundation
import LuttyCore
import LuttyRecord
import LuttyUnify
import LuttyComposite

enum WorkspaceInteraction {
    struct Key: Decodable {
        enum Phase: String, Decodable {
            case down, up
        }

        let key: String
        let file: String?
        let shift: Bool?
        let command: Bool?
        let option: Bool?
        let control: Bool?
        let physicalCode: UInt16?
        let editingText: Bool?
        let composingText: Bool?
        let modal: Bool?
        let isRepeat: Bool?
        let phase: Phase?

        private var keyName: String {
            ["enter": "return", "grave": "`"][key.lowercased()] ?? key
        }

        var isValid: Bool {
            ShortcutChord(keyName).isValid || physicalCode.map { $0 < 128 } == true
        }

        var chords: [ShortcutChord] {
            var modifiers: ShortcutModifiers = []
            if shift == true { modifiers.insert(.shift) }
            if command == true { modifiers.insert(.command) }
            if option == true { modifiers.insert(.option) }
            if control == true { modifiers.insert(.control) }
            let logical = ShortcutChord(keyName, modifiers)
            guard !logical.isReserved else { return [] }
            let physical = physicalCode.map { ShortcutChord("code-\($0)", modifiers) }
            return [physical, logical].compactMap { $0 }.filter(\.isValid)
        }
    }

    struct PaletteRequest: Decodable {
        let query: String
        let run: Int
    }

    struct StyleClick: Decodable {
        let style: String
        let clicks: Int
    }

    enum LayerRef: Sendable {
        case index(Int)
        case id(UUID)
    }

    struct TimelineDelete: Decodable {
        let time: Double
        let ripple: Bool?
    }

    enum SegmentRef: Sendable {
        case index(Int)
        case id(UUID)
    }

    struct TimelineSpeedEdit: Sendable {
        let segment: SegmentRef?
        let rate: RationalRate
        let audioMode: SegmentAudioSpeedMode?
        let slowMotionMethod: SlowMotionMethod?
        let retimeOverlays: Bool
    }

    struct TimelineFreezeEdit: Sendable {
        let time: Double?
        let duration: Double?
        let retimeOverlays: Bool
    }

    struct TimelineRampEdit: Sendable {
        let segment: SegmentRef?
        let ramp: SpeedRamp?
        let audioMode: SegmentAudioSpeedMode?
        let slowMotionMethod: SlowMotionMethod?
        let retimeOverlays: Bool
    }

    struct TimelineConformEdit: Sendable {
        let target: FrameRate?
        let retimeOverlays: Bool
    }

    /// A Multi page to show: a one-based page number, or the next or previous page.
    typealias MultiPageRequest = MultiPageStep

    struct History: Decodable {
        let direction: String
        let scope: String?
        let through: UInt64?
    }

    /// A change on the Unify tab, as its browser, storyboard and inspector make it (UnifyReelActions.swift).
    enum UnifyEdit {
        case add([String])
        case remove([String])
        case clear
        case move(file: String, before: String?)
        case style(UnifyStyle)
        case defaults
        case options([String: Any])
        case recipe(String)
        case workflow(String)
    }

    /// A Layout Studio or live-preview action on the Record tab (`RecordWorkspace.swift`, Plan 89).
    enum RecordStudioAction {
        enum LayerOrder {
            case front, forward, backward, back
        }

        struct TargetPayload: Decodable {
            let partID: String?
            let layout: String?
            let project: String?
        }

        struct StylePayload: Decodable {
            let partID: String
            let styleID: String
            let layout: String?
            let project: String?
            let stylesFile: String?
        }

        case selectPart(TargetPayload)
        case reorder(LayerOrder, TargetPayload?)
        case pausePreview(String?)
        case applyStyle(StylePayload)
    }

    /// Stream virtual-display and On Air controls (`StreamWorkspace.swift`, Plan 83).
    enum StreamAction {
        case onAir
        case offAir
        case toggleOnAir
        case setSize(StreamDisplaySize)
        case setFPS(StreamFrameRate)
        case setOutputMode(StreamOutputModePreference)
        case toggleSafeArea(String?)
        case togglePointerGuard(String?)
        case toggleRecordToo(String?)
        case setConnectApp(StreamConnectApp)
    }

    case drop([String])
    case key(Key)
    case palette(PaletteRequest)
    case hoverLook(String)
    case hoverScrub
    case scrub(Double)
    case dragCrop(CGRect)
    case styleClick(StyleClick)
    case maskSelect(StyleMaskChoice, LayerRef?)
    case maskClick(SmartMaskPrompt, Bool, LayerRef?)
    case maskObjects(time: Double?, minConfidence: Double)
    case maskObjectSelect(index: Int, time: Double?, layer: LayerRef?)
    /// Plan 15 Stage 2: headless Sticky Object brush stroke (`points` and optional `erasePoints` in top-left normalized `[0, 1]^2`).
    case maskSticky(points: [StyleMaskPoint], erasePoints: [StyleMaskPoint], time: Double?, layer: LayerRef?)
    case maskOverlay(MaskOverlayMode)
    case resetEdits
    /// Opens, closes, or toggles the Edit History status-bar tray (`ui action history`, matching `.showHistory`).
    case showHistory(String)
    /// Opens, closes, or toggles the Background Jobs status-bar tray (`ui action jobs`).
    case showJobs(String)
    case deleteOverlay(Int)
    case timelineCut(Double)
    case timelineDelete(TimelineDelete)
    case timelineSpeed(TimelineSpeedEdit)
    case timelineFreeze(TimelineFreezeEdit)
    case timelineRamp(TimelineRampEdit)
    case timelineConform(TimelineConformEdit)
    case detectShots
    case acceptShotSplits
    case fullscreen(String)
    case cullMode(String)
    case previewDoubleClick
    case previewSingleClick
    case toggleMediaGrid
    case setSelector(SelectorSize)
    case toggleLanes
    case toggleInspector
    case setSafeZoneGuide(SafeZoneGuide)
    case profileGrid(String)
    /// Reset UI: the CLI's view layout returns to the defaults, as `view layout-reset`. Sections are app-only.
    case resetUI
    case setArrangement(PreviewArrangement)
    case multiPage(MultiPageRequest)
    case openCleanup
    /// Styles' Match to… picker: opens Styles with the picker shown for the current file.
    case openMatchPicker
    /// The viewer's Shot Match reference comparison (`⌥V`): on when the current file has a Match Layer, or off.
    case toggleMatchReference
    /// Video stabilisation update on the current clip (`ui action stabilize`).
    case stabilize(StabilisationSettings)
    case history(History)
    case unify(UnifyEdit)
    case recordStudio(RecordStudioAction)
    case stream(StreamAction)
    case sequence([WorkspaceInteraction])

    var needsVideo: Bool {
        switch self {
        case .scrub, .timelineCut, .timelineDelete, .timelineSpeed, .timelineFreeze, .timelineRamp, .timelineConform,
             .detectShots, .acceptShotSplits, .stabilize:
            true
        case .sequence(let steps): steps.contains(where: \.needsVideo)
        default: false
        }
    }
}

protocol WorkspaceInteractionAdapter {
    mutating func perform(_ interaction: WorkspaceInteraction) async throws
    var snapshot: WorkspaceInteractionSnapshot { get }
}

struct WorkspaceInteractionSnapshot: Encodable {
    struct CullSnapshot: Encodable {
        let enabled: Bool
        let active: Bool
        let stacks: Bool
        let overlay: Bool
        let faceLoupe: Bool
        let compareBest: Bool
        let autoAdvance: Bool
        let groupCount: Int
        /// The open pile or list, as `media cull list --filter` names it.
        let filter: String
    }

    struct HistoryTraySnapshot: Encodable {
        let open: Bool
        let document: String
        let canUndo: Bool
        let canRedo: Bool
        let undoLabel: String?
        let redoLabel: String?
        let entryCount: Int
    }

    struct JobsTraySnapshot: Encodable {
        struct JobRow: Encodable {
            let id: String
            let name: String
            let scope: String
            let state: String
            let pauseReason: String?
            let progress: Double?
            let source: String

            private enum CodingKeys: String, CodingKey {
                case id, name, scope, state, pauseReason, progress, source
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(id, forKey: .id)
                try container.encode(name, forKey: .name)
                try container.encode(scope, forKey: .scope)
                try container.encode(state, forKey: .state)
                try container.encode(pauseReason, forKey: .pauseReason)
                try container.encode(progress, forKey: .progress)
                try container.encode(source, forKey: .source)
            }
        }

        let open: Bool
        let activeCount: Int
        let pausedCount: Int
        let failedCount: Int
        let totalCount: Int
        let jobs: [JobRow]
    }

    struct RecordStudioSnapshot: Encodable {
        let layoutID: String
        let selectedPartID: String?
        let previewPaused: Bool
        let suspensionReason: String?
        let layerOrder: [String]
        let layout: CompositeLayout
    }

    struct StreamSnapshot: Encodable {
        let onAir: Bool
        let preset: String
        let width: Int
        let height: Int
        let formatted: String
        let fps: Int
        let showSafeArea: Bool
        let pointerGuard: Bool
        let recordToo: Bool
        let connectApp: String
        let outputMode: String
    }

    struct MaskObjectsSnapshot: Encodable {
        let time: Double?
        let count: Int
        let labels: [String]
        let objects: [DetectedObject]
    }

    let folder: String?
    let page: String
    let recordSection: String?
    let settingsSection: String?
    let mediaCount: Int
    let current: String?
    let mark: MediaMark?
    let marks: [String: MediaMark]
    let selected: [String]
    let previewLook: String?
    let committedLook: String?
    let lookCommitted: Bool
    let compare: String?
    let crop: [Double]?
    let cropEdited: Bool
    /// The geometry an Auto Frame suggestion would apply, while it waits in the crop draft.
    let cropGeometry: PictureGeometry?
    /// Current video stabilisation settings for the active item.
    let stabilisation: StabilisationSettings?
    let playhead: Double
    let playing: Bool
    let shortcutAction: String?
    /// The command the last key belongs to and why it couldn't run. Nothing else ran in its place.
    let shortcutBlocked: String?
    let paletteDestination: String?
    let styleLayers: [StyleLayerDecision]
    let maskOverlay: MaskOverlayMode?
    let maskObjects: MaskObjectsSnapshot?
    let depthOverlay: DepthOverlayMode?
    let pickingFocusPoint: Bool
    let overlayCount: Int
    /// Shots with their own grade.
    let shotGradeCount: Int
    let timelineDuration: Double?
    let moments: [Moment]?
    let selectedMomentID: UUID?
    let shotSuggestions: [Double]?
    let history: [UIActionEdits.HistoryEntry]
    let previewMode: PreviewMode
    let previewGallery: PreviewGallery
    /// Layout preferences, next to the legacy gallery: selector size, lanes, inspector and arrangement.
    let selector: SelectorSize
    let lanes: Bool
    let inspector: Bool
    let side: LayoutSide
    let safeZoneGuide: String
    let previewArrangement: PreviewArrangement
    let multiStyle: MultiPreviewStyle
    let profileGridAspect: ProfileGridAspect
    let multiPerPage: Int
    /// The Multi page shown (one-based) and the page count, when Multi shows; Single otherwise.
    let multiPage: Int?
    let multiPages: Int?
    let multiFiles: [String]?
    let cleanupSource: String?
    let cleanupSourceTime: Double?
    /// Whether Styles' Match to… picker is open for the current file.
    let matchPicker: Bool
    /// The viewer's Shot Match reference comparison for the current file: "side-by-side", or nil when off.
    let matchReference: String?
    /// The Unify reel and its undo history, on the Unify tab or once it has been changed.
    let unify: UnifyReelSnapshot?
    /// Cull mode state (plan 51): mode, stack grouping, viewer toggles, auto-advance, and cached burst group count.
    let cull: CullSnapshot
    /// Lower-left status bar Edit History tray state (plan 58).
    let historyTray: HistoryTraySnapshot
    /// Lower-left status bar Background Jobs tray state (plan 58).
    let jobsTray: JobsTraySnapshot
    /// Record Layout Studio & preview state (plan 89), shown on the Record tab or after a record.* action.
    let recordStudio: RecordStudioSnapshot?
    /// Stream virtual-display and On Air state (plan 83), shown on Record › Stream or after a stream.* action.
    let stream: StreamSnapshot?
}

struct HeadlessWorkspaceInteraction: WorkspaceInteractionAdapter {
    private var state: WorkspaceState
    private let shortcuts: ShortcutProfile
    private var edits = UIActionEdits()
    private var nav = WorkspaceNavigationState()
    private var committedStyle = false
    private var shortcutAction: ShortcutAction?
    private var shortcutBlocked: String?
    private var paletteDestination: PaletteDestination?
    private var settingsSection: String?
    private var selectedMoment: (file: String, id: UUID)?
    private var cleanupSource: String?
    private var cleanupSourceTime: Double?
    private var maskOverlay: MaskOverlayMode?
    private var depthOverlay: DepthOverlayMode?
    private var lastDepthOverlay: DepthOverlayMode = .depthMap
    private var pickingFocusPoint = false
    private var compareKey: String?
    private var comparePhysicalCode: UInt16?
    /// The Unify tab's reel. Like the app's, it starts empty and has its own undo history.
    private var reel = HeadlessUnifyReel()
    /// Record Layout Studio & preview state (plan 89).
    private var recordLayout: CompositeLayout = CompositeLayout.builtIn[0]
    private var recordSelectedPartID: String?
    private var recordPreviewPaused = false
    private var recordStudioActive = false
    private var compositeReturnTarget = false
    private var recordTrayShowsTakes = false
    /// Tracks whether a `stream.*` action has run in this headless session.
    private var streamTouched = false
    /// Cull mode session state (plan 51), matching `CullController` defaults.
    private var cullFilter = CullFilter.unreviewed
    /// The rows last shown, so nothing moves around the picture in view.
    private var cullShown: [PickRow<URL>] = []
    private var cullStacks = true
    private var cullAutoAdvance = true
    private var cullShowOverlay = true
    private var cullShowFaceLoupe = true
    private var cullExpandedGroups: Set<String> = []
    private var cullLoupeDismissed: URL?
    private var cullAnalyses: [URL: CullAnalysis] = [:]
    private var cullGroups: [CullGroup] = []
    private var cullMembership: [URL: CullGroup] = [:]
    private var cullLoadedFiles: [String]?
    /// Live `AnalysisScheduler` snapshot captured after each async interaction (`UX-208`, `UX-285`).
    private var schedulerJobs: [AnalysisJobSnapshot] = []
    /// Tracks whether `.resetUI` ran in this headless session so `SettingsStore.shared`'s stored
    /// `appearance.layout.side` does not overwrite the reset back to `"left"` without mutating disk settings.
    private var sideResetInSession = false

    init(state: WorkspaceState, shortcuts: ShortcutProfile) {
        self.state = state
        self.shortcuts = shortcuts
        self.nav.page = state.view.page
        self.nav.previewMode = state.view.previewMode
        self.nav.layout = state.view.layoutPreferences
        self.nav.previewGallery = state.view.previewGallery
        self.nav.multiPage = state.view.multiPage
        self.nav.inspectorAutoRevealed = state.view.inspectorAutoRevealed == true
        self.nav.surfaceLanesOverride = state.view.surfaceLanesOverride
    }

    private var selectedMomentID: UUID? {
        guard let selectedMoment, selectedMoment.file == state.current,
              edits.moments(for: URL(fileURLWithPath: selectedMoment.file), in: state).moments.contains(where: {
                  $0.id == selectedMoment.id && $0.state != .dismissed
              }) else { return nil }
        return selectedMoment.id
    }

    var snapshot: WorkspaceInteractionSnapshot {
        let source = state.current.map { URL(fileURLWithPath: $0) }
        let original = state.current.map(state.decision)
        let moments = source.map { edits.moments(for: $0, in: state).moments } ?? []
        let grade = source.flatMap(edits.editedGrade)
        let stabilisation = grade?.stabilisation ?? original?.stabilisation
        let layers = grade?.styleLayers ?? original?.styleLayers ?? []
        let legacy = grade.map { $0.look != nil ? original?.look : nil } ?? original?.look
        let committedLook = layers.last(where: { $0.enabled && $0.styleKey != nil })?.styleKey ?? legacy
        let preferences = state.view.layoutPreferences
        let multi = multiPreview
        let onUnify = state.view.page == "unify"
        let activeRecordSection: RecordSection? = state.view.page == "record"
            ? (RecordSection(rawValue: state.view.recordSection ?? "capture") ?? .capture)
            : nil
        let activeRecordPhase: RecordPhaseKind? = state.view.page == "record" ? .idle : nil
        let activeHistoryDocument = WorkspaceSurface.historyDocument(
            page: state.view.page,
            recordSection: activeRecordSection,
            recordPhase: activeRecordPhase
        )
        let historyTray: WorkspaceInteractionSnapshot.HistoryTraySnapshot = if onUnify {
            .init(open: nav.historyTrayOpen, document: activeHistoryDocument.rawValue,
                  canUndo: !reel.snapshot.undo.isEmpty, canRedo: !reel.snapshot.redo.isEmpty,
                  undoLabel: reel.snapshot.undo.first, redoLabel: reel.snapshot.redo.first,
                  entryCount: edits.entries.count)
        } else {
            {
                let undo = edits.history.availability(.undo)
                let redo = edits.history.availability(.redo)
                return .init(open: nav.historyTrayOpen, document: activeHistoryDocument.rawValue,
                             canUndo: undo.canApply, canRedo: redo.canApply,
                             undoLabel: undo.entry?.label, redoLabel: redo.entry?.label,
                             entryCount: edits.entries.count)
            }()
        }
        let activeStatuses: Set<String> = ["queued", "running", "cancelling", "waiting", "rendering", "publishing"]
        var jobRows: [WorkspaceInteractionSnapshot.JobsTraySnapshot.JobRow] = state.jobs.map { job in
            let normalizedStatus = job.status.lowercased()
            let isPaused = normalizedStatus == "paused"
            let pauseReason: String? = isPaused
                ? (job.metadata?["pauseReason"] ?? job.error ?? "user")
                : nil
            let progress: Double? = job.metadata?["progress"].flatMap(Double.init)
                ?? (normalizedStatus == "done" ? 1.0 : nil)
            let name = job.groupName ?? job.recipe.map { "Export (\($0.preset))" } ?? "Export"
            let scope = URL(fileURLWithPath: job.file).lastPathComponent
            return .init(
                id: job.id,
                name: name,
                scope: scope,
                state: normalizedStatus,
                pauseReason: pauseReason,
                progress: progress,
                source: "export.queue"
            )
        }
        var activeJobCount = state.jobs.count { activeStatuses.contains($0.status.lowercased()) }
        var pausedJobCount = state.jobs.count { $0.status.lowercased() == "paused" }
        let failedJobCount = state.jobs.count { $0.status.lowercased() == "failed" }
        for job in schedulerJobs {
            let rowState: String
            switch job.state {
            case .queued:
                rowState = "queued"
                activeJobCount += 1
            case .running:
                rowState = "running"
                activeJobCount += 1
            case .paused:
                rowState = "paused"
                pausedJobCount += 1
            }
            let sourceName: String = switch job.featureID {
            case "media.cull": "media.cull"
            case "media.moments": "media.moments"
            default:
                if job.featureID.hasPrefix("mask") || job.featureID.hasPrefix("picture")
                    || job.featureID.hasPrefix("depth") || job.featureID.hasPrefix("stabilis") {
                    "picture"
                } else {
                    "media"
                }
            }
            jobRows.append(.init(
                id: job.id.uuidString,
                name: job.title,
                scope: job.sourceURL.lastPathComponent,
                state: rowState,
                pauseReason: job.pauseReason?.cliSlug,
                progress: job.progress?.fraction,
                source: sourceName
            ))
        }
        let jobsTray = WorkspaceInteractionSnapshot.JobsTraySnapshot(
            open: nav.jobsTrayOpen,
            activeCount: activeJobCount,
            pausedCount: pausedJobCount,
            failedCount: failedJobCount,
            totalCount: jobRows.count,
            jobs: jobRows
        )
        var resolvedPreferences = preferences
        if !sideResetInSession,
           SettingsStore.shared.isOverridden("appearance.layout.side"),
           let side = SettingsStore.shared.string(for: "appearance.layout.side").flatMap(LayoutSide.init(rawValue:)) {
            resolvedPreferences.setSide(side)
        }
        let hasMoments = moments.contains { $0.state != .dismissed }
        let layoutRegions = PreviewLayout.resolve(PreviewLayout.Inputs(
            page: state.view.page,
            preferences: resolvedPreferences,
            mode: state.view.previewMode ?? .editor,
            media: PreviewMediaKind(url: source),
            hasLibraryMedia: !state.files.isEmpty,
            hasStoredMoments: hasMoments,
            durationReady: true,
            recordSection: activeRecordSection,
            recordPhase: activeRecordPhase,
            lanesOverride: nav.surfaceLanesOverride
        ))
        let maskObjectsSnapshot: WorkspaceInteractionSnapshot.MaskObjectsSnapshot? = source
            .flatMap(edits.detectedObjects)
            .map { cache in
                .init(
                    time: cache.sourceTime,
                    count: cache.objects.count,
                    labels: cache.objects.map(\.label),
                    objects: cache.objects
                )
            }
        return WorkspaceInteractionSnapshot(
            folder: state.folder, page: state.view.page, recordSection: state.view.recordSection,
            settingsSection: state.view.page == "settings" ? settingsSection : nil,
            mediaCount: state.pictures.count,
            current: state.current, mark: source.map { edits.mark(for: $0, in: state) },
            marks: edits.marks(in: state), selected: state.selected,
            previewLook: nav.previewLook, committedLook: committedLook,
            lookCommitted: committedStyle, compare: nav.compare,
            crop: nav.cropDraft.map { [$0.minX, $0.minY, $0.width, $0.height] }, cropEdited: nav.cropDraft != nil,
            cropGeometry: nav.geometryDraft,
            stabilisation: stabilisation,
            playhead: state.transport.time, playing: state.transport.playing, shortcutAction: shortcutAction?.rawValue,
            shortcutBlocked: shortcutBlocked,
            paletteDestination: paletteDestination?.entryID,
            styleLayers: layers, maskOverlay: maskOverlay, maskObjects: maskObjectsSnapshot, depthOverlay: depthOverlay,
            pickingFocusPoint: pickingFocusPoint,
            overlayCount: grade?.textOverlays.count ?? original?.textOverlays?.count ?? 0,
            shotGradeCount: (grade?.shotGrades ?? original?.shotGrades)?.count ?? 0,
            timelineDuration: source.flatMap { edits.duration(for: $0, in: state) },
            moments: moments.isEmpty ? nil : moments, selectedMomentID: selectedMomentID,
            shotSuggestions: source.flatMap { edits.shotSuggestions(for: $0, in: state) }, history: edits.entries,
            previewMode: state.view.previewMode ?? .editor, previewGallery: state.view.gallery,
            selector: layoutRegions.selector, lanes: layoutRegions.effectiveLanes, inspector: layoutRegions.preferences.inspector,
            side: layoutRegions.side,
            safeZoneGuide: preferences.safeZoneGuide.rawValue,
            previewArrangement: preferences.arrangement,
            multiStyle: preferences.multiStyle,
            profileGridAspect: preferences.profileGridAspect,
            multiPerPage: preferences.multiPerPage,
            multiPage: multi.map { $0.0.page + 1 }, multiPages: multi.map { $0.0.pageCount }, multiFiles: multi.map { $0.1 },
            cleanupSource: cleanupSource, cleanupSourceTime: cleanupSourceTime,
            matchPicker: nav.matchPickerFile != nil && nav.matchPickerFile == state.current,
            matchReference: nav.matchReferenceFile != nil && nav.matchReferenceFile == state.current && currentHasShotMatch
                ? "side-by-side" : nil,
            unify: state.view.page == "unify" || reel.isChanged ? reel.snapshot : nil,
            cull: .init(enabled: nav.cullMode, active: shortcutContext.cullActive, stacks: cullStacks, overlay: cullShowOverlay,
                        faceLoupe: cullShowFaceLoupe, compareBest: nav.cullCompareWithBest,
                        autoAdvance: cullAutoAdvance, groupCount: cullGroups.count, filter: cullFilter.rawValue),
            historyTray: historyTray,
            jobsTray: jobsTray,
            recordStudio: recordStudioSnapshot,
            stream: streamSnapshot
        )
    }

    private var recordStudioSnapshot: WorkspaceInteractionSnapshot.RecordStudioSnapshot? {
        guard state.view.page == "record" || recordStudioActive else { return nil }
        let section = RecordMonitorSection(rawValue: state.view.recordSection ?? "capture") ?? .capture
        let streamOnAir = state.stream?.onAir ?? false
        let decision = RecordMonitorPolicy.evaluate(RecordMonitorInput(
            stageVisible: true,
            section: section,
            phase: .idle,
            appActive: true,
            windowVisible: true,
            previewPaused: recordPreviewPaused,
            hasCamera: true,
            cameraAuthorized: true,
            hasScreen: true,
            screenAuthorizedOrPicker: true,
            streamPreviewActive: section == .stream,
            streamOnAir: streamOnAir
        ))
        return .init(
            layoutID: recordLayout.id,
            selectedPartID: recordSelectedPartID,
            previewPaused: recordPreviewPaused,
            suspensionReason: decision.suspensionReason?.rawValue,
            layerOrder: recordLayout.unifiedLayerOrder(),
            layout: recordLayout
        )
    }

    private var streamSnapshot: WorkspaceInteractionSnapshot.StreamSnapshot? {
        let onStreamSection = state.view.page == "record" && state.view.recordSection == "stream"
        guard onStreamSection || state.stream != nil || streamTouched else { return nil }
        let s = state.stream ?? WorkspaceState.StreamState()
        return .init(
            onAir: s.onAir,
            preset: s.preset,
            width: s.width,
            height: s.height,
            formatted: s.formatted,
            fps: s.fps,
            showSafeArea: s.showSafeArea,
            pointerGuard: s.pointerGuard,
            recordToo: s.recordToo,
            connectApp: s.connectApp,
            outputMode: s.outputMode
        )
    }

    /// The Multi preview, when it shows. Cropping needs the one canvas, so a crop draft shows Single, as Picture
    /// with a current file does (`WorkspaceState.multiPreview`). The cell frames do not matter here, only the page.
    private var multiPreview: (MultiPreviewLayout, [String])? {
        state.multiPreview(in: CGSize(width: 800, height: 450), singleCanvasToolActive: nav.cropDraft != nil)
    }

    private var shortcutContext: ShortcutContext {
        let url = state.current.map { URL(fileURLWithPath: $0) }
        let isVideo = url.map(GradeEngine.isVideo) ?? false
        let isStill = url.map(GradeEngine.isStill) ?? false
        let isNativeVideo = (try? state.video()).map { !MediaFormats.isMatroska($0) } ?? false
        let hasMoments = url.map {
            edits.moments(for: $0, in: state).moments.contains { $0.state != .dismissed }
        } ?? false
        let multiActive = multiPreview != nil
        let recordSection: RecordSection? = state.view.page == "record"
            ? (RecordSection(rawValue: state.view.recordSection ?? "capture") ?? .capture)
            : nil
        let recordPhase: RecordPhaseKind? = state.view.page == "record" ? .idle : nil
        return ShortcutContext(
            page: state.view.page,
            hasSelection: state.current != nil,
            isVideo: isVideo,
            isStill: isStill,
            isNativeVideo: isNativeVideo,
            cropEditing: nav.cropDraft != nil,
            retouchEditing: false,
            selectedTimelineSegment: false,
            selectedTextOverlay: false,
            hasSelectedMoment: selectedMomentID != nil,
            hasMoments: hasMoments,
            unifyHasPlan: !reel.commit.files.isEmpty,
            recordCompositeActive: state.view.page == "record" && state.view.recordSection == "composite",
            cullMode: nav.cullMode,
            cullInGroup: currentURL.flatMap { cullMembership[$0] } != nil,
            cullCompareWithBest: nav.cullCompareWithBest,
            cullCanCompareWithBest: canCompareWithBest,
            multiPreviewActive: multiActive,
            markTargetsEmpty: markTargets.isEmpty,
            libraryMarksLoaded: true,
            hasShotMatch: currentHasShotMatch,
            isComparingMatchReference: nav.matchReferenceFile != nil && nav.matchReferenceFile == state.current,
            viewerReferenceCompareAllowed: nav.cropDraft == nil && !multiActive
                && state.view.page != "export" && state.view.page != "text" && state.current != nil,
            shotMatchRunning: false,
            canEditActiveShotMatch: state.current != nil,
            hasCaption: state.current.map { !state.postNotes(for: $0).caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false,
            recordSection: recordSection,
            recordPhase: recordPhase,
            compositeHasDuration: state.compositeProject?.sources.isEmpty == false,
            hasBatchSelection: !state.selected.isEmpty,
            hasCompositeReturnTarget: compositeReturnTarget,
            gridShown: state.view.layoutPreferences.selector == .grid
        )
    }

    @discardableResult
    private mutating func applyNavigation(_ action: WorkspaceNavigationAction) async throws -> [WorkspaceNavigationEffect] {
        nav.page = state.view.page
        nav.previewMode = state.view.previewMode
        let previousLayout = state.view.layoutPreferences
        nav.layout = previousLayout
        nav.previewGallery = state.view.previewGallery
        nav.multiPage = state.view.multiPage
        nav.currentFile = state.current
        nav.selectedFiles = state.selected
        nav.playing = state.transport.playing
        nav.inspectorAutoRevealed = state.view.inspectorAutoRevealed == true
        nav.surfaceLanesOverride = state.view.surfaceLanesOverride
        nav.expandPreviewHides = .current()
        let wasCulling = nav.cullMode

        let effects: [WorkspaceNavigationEffect]
        do {
            effects = try WorkspaceNavigationReducer.reduce(state: &nav, action: action)
        } catch let error as WorkspaceNavigationError {
            throw CLIError.usage(error.message)
        }

        state.view.page = nav.page
        state.view.previewMode = nav.previewMode
        state.view.inspectorAutoRevealed = nav.inspectorAutoRevealed ? true : nil
        state.view.surfaceLanesOverride = nav.surfaceLanesOverride
        if nav.layout != previousLayout || nav.previewGallery != state.view.previewGallery || action == .resetUI {
            state.view.layout = nav.layout
            state.view.previewGallery = nav.previewGallery
        }
        if action == .resetUI {
            sideResetInSession = true
        }
        state.view.multiPage = nav.multiPage
        state.selected = nav.selectedFiles
        state.transport.playing = nav.playing

        for effect in effects {
            switch effect {
            case .activateFile(let path):
                state.activate(path)
                cullSelectionChanged()
            case .unifyAddVisible:
                try reel.perform(.add(state.pictures))
            case .unifyClear:
                try reel.perform(.clear)
            case .loadCullCache(let activateFirst):
                await ensureCullCacheLoaded()
                if !wasCulling {
                    // As the app does: the piles sort by mark, and with nothing left to review all pictures show.
                    state.filter.mark = nil
                    if cullFilter == .unreviewed, cullTiles.isEmpty { cullFilter = .all }
                    showPictureOfCullPile()
                } else if activateFirst {
                    showPictureOfCullPile()
                }
            case .escapeHandled, .paletteJumped:
                break
            }
        }
        return effects
    }

    mutating func perform(_ interaction: WorkspaceInteraction) async throws {
        committedStyle = false
        paletteDestination = nil
        let previousPage = state.view.page
        let previousFile = state.current
        defer {
            if state.view.page != "picture" || state.view.page != previousPage || state.current != previousFile {
                pickingFocusPoint = false
            }
        }
        switch interaction {
        case .drop(let paths):
            nav.previewLook = nil
            try state.add(paths, drop: true)
            if nav.cullMode { await ensureCullCacheLoaded() }
        case .key(let key):
            try await handleKey(key)
        case .palette(let request):
            try await runPaletteResult(request)
        case .hoverLook(let name):
            try hoverLook(name)
        case .hoverScrub:
            break
        case .scrub(let seconds):
            if state.current != nil {
                let info = try await GradeEngine.videoInfo(state.video())
                state.transport.time = min(seconds, info.duration)
            } else {
                state.transport.time = seconds
            }
            state.transport.playing = false
        case .dragCrop(let rectangle):
            try await applyNavigation(.dragCrop(rectangle))
        case .styleClick(let click):
            nav.previewLook = nil
            committedStyle = try edits.style(click.style, clicks: click.clicks, in: state)
        case .maskSelect(let choice, let layer):
            nav.previewLook = nil
            try edits.selectMask(choice, layer: layer, in: state)
        case .maskClick(let prompt, let clear, let layer):
            nav.previewLook = nil
            try edits.clickMask(prompt: prompt, clear: clear, layer: layer, in: state)
        case .maskObjects(let time, let minConfidence):
            nav.previewLook = nil
            try await edits.detectMaskObjects(
                time: time,
                minConfidence: minConfidence,
                playhead: state.transport.time,
                in: state
            )
        case .maskObjectSelect(let index, let time, let layer):
            nav.previewLook = nil
            try await edits.selectMaskObject(
                index: index,
                time: time,
                layer: layer,
                playhead: state.transport.time,
                in: state
            )
        case .maskSticky(let points, let erasePoints, let time, let layer):
            nav.previewLook = nil
            try await edits.stickyMaskObject(
                points: points,
                erasePoints: erasePoints,
                time: time,
                layer: layer,
                playhead: state.transport.time,
                in: state
            )
        case .maskOverlay(let mode):
            maskOverlay = mode
        case .resetEdits:
            pickingFocusPoint = false
            try await applyNavigation(.resetEditsCleanup(clearCropDraft: true))
            try edits.reset(in: state)
        case .showHistory(let choice):
            try await applyNavigation(.setHistoryTray(ToggleChoice(rawValue: choice) ?? .off))
        case .showJobs(let choice):
            try await applyNavigation(.setJobsTray(ToggleChoice(rawValue: choice) ?? .off))
        case .deleteOverlay(let index):
            try edits.deleteOverlay(index: index, in: state)
        case .timelineCut(let time):
            if let cut = try await edits.cut(at: time, in: state) { state.transport.time = cut }
        case .timelineDelete(let deletion):
            if let time = try await edits.deleteSection(at: deletion.time, ripple: deletion.ripple ?? true, in: state) {
                state.transport.time = time
            }
        case .timelineSpeed(let edit):
            if let time = try await edits.setSpeed(edit, playhead: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .timelineFreeze(let edit):
            if let hold = try await edits.freeze(
                at: edit.time ?? state.transport.time,
                duration: edit.duration,
                retimeOverlays: edit.retimeOverlays,
                in: state
            ) {
                state.transport.time = hold
                state.transport.playing = false
            }
        case .timelineRamp(let edit):
            if let time = try await edits.setSpeedRamp(edit, playhead: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .timelineConform(let edit):
            if let time = try await edits.conform(edit, playhead: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .detectShots: try await edits.detectShots(in: state)
        case .acceptShotSplits: try await edits.acceptShotSplits(in: state)
        case .fullscreen(let choice):
            try await applyNavigation(.fullscreen(ToggleChoice(rawValue: choice) ?? .off))
        case .cullMode(let choice):
            try await applyNavigation(.setCullMode(ToggleChoice(rawValue: choice) ?? .off))
        case .previewDoubleClick:
            try await applyNavigation(.previewDoubleClick)
        case .previewSingleClick:
            let isCurrentVideo = state.current.map { GradeEngine.isVideo(URL(fileURLWithPath: $0)) } ?? false
            try await applyNavigation(.previewSingleClick(isCurrentVideo: isCurrentVideo))
        case .toggleMediaGrid:
            try await applyNavigation(.toggleMediaGrid)
        case .setSelector(let size):
            try await applyNavigation(.setSelector(size))
        case .toggleLanes:
            try await applyNavigation(.toggleLanes)
        case .toggleInspector:
            try await applyNavigation(.toggleInspector)
        case .setSafeZoneGuide(let guide):
            try await applyNavigation(.setSafeZoneGuide(guide))
        case .profileGrid(let value):
            try await applyNavigation(.setProfileGrid(value))
        case .resetUI:
            try await applyNavigation(.resetUI)
        case .setArrangement(let arrangement):
            try await applyNavigation(.setArrangement(arrangement))
        case .multiPage(let request):
            try await applyNavigation(.multiPage(request, fileCount: state.multiPreviewFiles.count))
        case .openCleanup:
            let file = try state.item()
            let source = URL(fileURLWithPath: file)
            cleanupSource = file
            cleanupSourceTime = nil
            if GradeEngine.isVideo(source) {
                let timeline = edits.editedGrade(for: source)?.timeline ?? state.decision(file).timeline ?? TimelineEdits()
                let duration = try await GradeEngine.videoInfo(source).duration
                cleanupSourceTime = timeline.sourceTime(at: state.transport.time, sourceDuration: duration)
            }
            try await applyNavigation(.navigate(page: "generation"))
            try await applyNavigation(.stopPlayback)
        case .openMatchPicker:
            try await applyNavigation(.openMatchPicker)
        case .toggleMatchReference:
            try await applyNavigation(.toggleMatchReference(currentHasShotMatch: currentHasShotMatch))
        case .stabilize(let settings):
            try edits.stabilize(settings, in: state)
        case .history(let request):
            let scope = request.scope.flatMap(EditScope.init(rawValue:))
            try edits.apply(request.direction == "undo" ? .undo : .redo, scope: scope, through: request.through, in: state)
            if let path = state.current, let duration = edits.duration(for: URL(fileURLWithPath: path), in: state) {
                state.transport.time = min(state.transport.time, duration)
            }
        case .unify(let edit):
            try await applyNavigation(.navigate(page: "unify"))
            try await applyNavigation(.stopPlayback)
            try reel.perform(edit)
        case .recordStudio(let action):
            try performRecordStudio(action)
        case .stream(let action):
            try performStream(action)
        case .sequence(let steps):
            for step in steps { try await perform(step) }
        }
        if case .sequence = interaction {} else {
            schedulerJobs = await AnalysisScheduler.shared.activeJobs()
        }
    }

    private mutating func performRecordStudio(_ action: WorkspaceInteraction.RecordStudioAction) throws {
        recordStudioActive = true
        state.view.navigate(to: "record")
        state.transport.playing = false

        func loadLayoutIfRequested(layoutID: String?, projectPath: String?) throws {
            if let projectPath, !projectPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let url = URL(fileURLWithPath: WorkspaceState.path(projectPath))
                let project: CompositeProject
                do {
                    project = try CompositeProject.load(from: url)
                } catch {
                    throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
                }
                if let layoutID, !layoutID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let explicit = project.layout(forID: layoutID) else {
                        let known = (CompositeLayout.builtIn.map(\.id) + project.customLayouts.map(\.id)).joined(separator: ", ")
                        throw CLIError.usage("Unknown layout '\(layoutID)' in project. Available layouts: \(known).")
                    }
                    recordLayout = explicit
                } else if let firstScene = project.scenes.first {
                    recordLayout = firstScene.customLayout
                        ?? project.layout(forID: firstScene.layoutID)
                        ?? CompositeLayout.builtIn[0]
                } else {
                    recordLayout = CompositeLayout.builtIn[0]
                }
            } else if let layoutID, !layoutID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let found = CompositeLayout.builtIn(id: layoutID) else {
                    let known = CompositeLayout.builtIn.map(\.id).joined(separator: ", ")
                    throw CLIError.usage("Unknown layout '\(layoutID)'. Built-in layouts: \(known).")
                }
                recordLayout = found
            }
        }

        func requirePartExists(_ partID: String) throws {
            guard recordLayout.slot(id: partID) != nil || recordLayout.customPart(id: partID) != nil else {
                let known = recordLayout.unifiedLayerOrder().joined(separator: ", ")
                throw CLIError.usage("Unknown layout part '\(partID)'. Available parts: \(known).")
            }
        }

        switch action {
        case let .selectPart(payload):
            try loadLayoutIfRequested(layoutID: payload.layout, projectPath: payload.project)
            if let partID = payload.partID, !partID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try requirePartExists(partID)
                recordSelectedPartID = partID
            } else {
                recordSelectedPartID = nil
            }

        case let .reorder(direction, payload):
            try loadLayoutIfRequested(layoutID: payload?.layout, projectPath: payload?.project)
            let targetID = payload?.partID
                ?? recordSelectedPartID
                ?? recordLayout.slot(id: "focus")?.id
                ?? recordLayout.slots.first?.id
            guard let targetID else {
                throw CLIError.usage("No layout part available to reorder.")
            }
            try requirePartExists(targetID)
            recordSelectedPartID = targetID
            switch direction {
            case .front:
                recordLayout = recordLayout.bringingToFront(id: targetID)
            case .forward:
                recordLayout = recordLayout.bringingForward(id: targetID)
            case .backward:
                recordLayout = recordLayout.sendingBackward(id: targetID)
            case .back:
                recordLayout = recordLayout.sendingToBack(id: targetID)
            }

        case let .pausePreview(mode):
            switch (mode ?? "toggle").lowercased() {
            case "on", "true", "1", "pause":
                recordPreviewPaused = true
            case "off", "false", "0", "resume":
                recordPreviewPaused = false
            case "toggle":
                recordPreviewPaused.toggle()
            default:
                throw CLIError.usage("record.pause-preview expects \"on\", \"off\", or \"toggle\".")
            }

        case let .applyStyle(payload):
            try loadLayoutIfRequested(layoutID: payload.layout, projectPath: payload.project)
            try requirePartExists(payload.partID)
            let stylesURL = payload.stylesFile.map { URL(fileURLWithPath: WorkspaceState.path($0)) }
            let userStyles = (try? RecordLayoutAssetStore.loadUserStyles(from: stylesURL)) ?? []
            guard let style = userStyles.first(where: { $0.id == payload.styleID })
                ?? RecordPartStyle.builtIn(id: payload.styleID) else {
                let available = (RecordPartStyle.builtIn + userStyles).map(\.id).joined(separator: ", ")
                throw CLIError.usage("Unknown style '\(payload.styleID)'. Available styles: \(available).")
            }
            recordLayout = recordLayout.applyingStyle(style, to: payload.partID)
            recordSelectedPartID = payload.partID
        }
    }

    private mutating func performStream(_ action: WorkspaceInteraction.StreamAction) throws {
        streamTouched = true
        state.view.navigate(to: "record")
        state.view.recordSection = "stream"
        state.transport.playing = false

        var s = state.stream ?? WorkspaceState.StreamState()

        func applyToggle(_ current: Bool, mode: String?) throws -> Bool {
            switch (mode ?? "toggle").lowercased() {
            case "on", "true", "1":
                return true
            case "off", "false", "0":
                return false
            case "toggle":
                return !current
            default:
                throw CLIError.usage("Expected \"on\", \"off\", or \"toggle\".")
            }
        }

        switch action {
        case .onAir:
            s.onAir = true
        case .offAir:
            s.onAir = false
        case .toggleOnAir:
            s.onAir.toggle()
        case .setSize(let size):
            s.width = size.width
            s.height = size.height
            s.preset = size.matchedPreset.rawValue
        case .setFPS(let rate):
            s.fps = rate.rawValue
        case .setOutputMode(let mode):
            s.outputMode = mode.rawValue
        case .toggleSafeArea(let mode):
            s.showSafeArea = try applyToggle(s.showSafeArea, mode: mode)
        case .togglePointerGuard(let mode):
            s.pointerGuard = try applyToggle(s.pointerGuard, mode: mode)
        case .toggleRecordToo(let mode):
            s.recordToo = try applyToggle(s.recordToo, mode: mode)
        case .setConnectApp(let app):
            s.connectApp = app.cliID
        }

        state.stream = s
    }

    private mutating func handleKey(_ event: WorkspaceInteraction.Key) async throws {
        shortcutAction = nil
        shortcutBlocked = nil
        if event.phase == .up {
            if event.chords.contains(where: { $0.key == compareKey }) ||
                (comparePhysicalCode != nil && event.physicalCode == comparePhysicalCode) {
                nav.compare = nil
            }
            return
        }
        guard event.modal != true, event.composingText != true else { return }
        if event.chords.contains(ShortcutChord("escape")) {
            let effects = try await applyNavigation(.escape(editingText: event.editingText == true,
                                                            multiPreviewActive: multiPreview != nil))
            if effects.contains(.escapeHandled) { return }
            if event.editingText != true, state.view.page == "picture", pickingFocusPoint {
                pickingFocusPoint = false
                return
            }
        }
        if let file = event.file, event.editingText != true {
            let path = WorkspaceState.path(file)
            if !state.files.contains(path) { try state.add([path], drop: false) }
            state.select([try state.item(path)], extend: event.shift == true)
            if nav.cullMode {
                await ensureCullCacheLoaded()
                cullSelectionChanged()
            }
        }
        let context = shortcutContext
        guard case .action(let matched) = context.command(for: event.chords, in: shortcuts,
                                                          typing: event.editingText == true)?.command,
              event.isRepeat != true || matched.repeats else { return }
        guard context.canPerformHeadlessShortcut(matched) else {
            shortcutBlocked = "\(matched.rawValue): \(context.headlessKeyUnavailableReason(matched) ?? "Not available here")"
            return
        }
        try await runShortcut(matched, event: event)
    }

    private mutating func runShortcut(_ matched: ShortcutAction, event: WorkspaceInteraction.Key? = nil) async throws {
        shortcutAction = matched
        if ShortcutContext.shortcutPages[matched] != nil {
            try await applyNavigation(.tabShortcut(matched))
            return
        }
        if let tabPage = TabPage.opened(by: matched, from: state.view.page) {
            try await open(tabPage)
            return
        }
        let context = shortcutContext
        switch matched {
        case .openInPicture:
            try await applyNavigation(.openInPicture)
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia:
            let files = state.filtered()
            guard state.view.page == "media", let current = state.current else { return }
            let offset = matched == .previousMedia || matched == .extendPreviousMedia ? -1 : 1
            let target: String
            if context.cullActive {
                await ensureCullCacheLoaded()
                let url = URL(fileURLWithPath: current).standardizedFileURL, tiles = cullTiles
                // A picture opened from elsewhere may not be in the pile. The keys then go to its first one.
                let isListed = tiles.contains { $0.url == url }
                    || tiles.contains { $0.isStackHead && $0.groupKey != nil && $0.groupKey == cullMembership[url].map(CullBrowsing.groupKey) }
                guard let next = isListed
                    ? CullBrowsing.advanceTarget(from: url, tiles: tiles, membership: cullMembership, step: offset)
                    : tiles.first?.url else { return }
                target = next.path
            } else {
                guard let index = files.firstIndex(of: current) else { return }
                target = files[min(files.count - 1, max(0, index + offset))]
            }
            let shown = context.cullActive ? cullTiles.map(\.url.path) : files
            let extending = matched == .extendPreviousMedia || matched == .extendNextMedia
            try await applyNavigation(.moveSelection(target: target, extending: extending, shown: shown, library: state.pictures))
        case .selectVisible:
            let shown = context.cullActive ? cullTiles.map(\.url.path) : state.filtered()
            try await applyNavigation(.selectVisible(shown: shown))
        case .clearSelection:
            try await applyNavigation(.clearSelection)
        case .playPause:
            try await applyNavigation(.togglePlayPause)
        case .stop:
            try await applyNavigation(.stopPlayback)
        case .split:
            if let cut = try await edits.cut(at: state.transport.time, in: state) { state.transport.time = cut }
        case .freezeFrame:
            if let hold = try await edits.freeze(at: state.transport.time, in: state) {
                state.transport.time = hold
                state.transport.playing = false
            }
        case .resetSegmentSpeed:
            if let time = try await edits.resetSpeed(at: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .goToStart, .goToEnd, .previousEdit, .nextEdit, .backTenFrames, .forwardTenFrames:
            if let time = try await edits.navigationTime(matched, from: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .trimStartToPlayhead, .trimEndToPlayhead:
            if let time = try await edits.trimShot(matched == .trimStartToPlayhead ? .start : .end,
                                                   toPlayhead: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .resetCuts:
            if let time = try await edits.resetCuts(at: state.transport.time, in: state) {
                state.transport.time = time
                state.transport.playing = false
            }
        case .expandPreview:
            try await applyNavigation(.toggleExpandedPreview)
        case .fullScreenPreview:
            try await applyNavigation(.fullscreen(.toggle))
        // As `view zoom`.
        case .zoomFit, .zoomActual, .toggleZoom:
            let showsActual = matched == .zoomActual || (matched == .toggleZoom && state.view.zoomMode != "actual")
            state.view.zoomMode = showsActual ? "actual" : "fit"
            state.view.zoom = 1
            state.view.pan = [0, 0]
        case .detectShots: try await edits.detectShots(in: state)
        case .addMoment:
            if let file = state.current {
                let id = try await edits.addMoment(at: state.transport.time, in: state)
                selectedMoment = (file, id)
            }
        case .previousMoment, .nextMoment:
            if let file = state.current,
               let target = try await edits.navigationMoment(from: state.transport.time, forward: matched == .nextMoment, in: state) {
                selectedMoment = (file, target.id)
                state.transport.time = target.time
                state.transport.playing = false
            }
        case .dismissMoment:
            if let id = selectedMomentID {
                try edits.dismissMoment(id, in: state)
            }
        case .compareCreative, .compareNormalized:
            nav.compare = matched == .compareCreative ? "creative" : "normalized"
            compareKey = event?.chords.last?.key
            comparePhysicalCode = event?.physicalCode
        case .markPick, .markReject, .clearMark:
            guard context.markUnavailableReason == nil else { return }
            let mark: MediaMark = matched == .markPick ? .pick : (matched == .markReject ? .reject : .unmarked)
            await setMark(mark)
        case .toggleFiveStars:
            guard context.canPerformCullShortcut(.toggleFiveStars) else { return }
            let isPick = markTargets.allSatisfy { edits.mark(for: URL(fileURLWithPath: $0).standardizedFileURL, in: state) == .pick }
            await setMark(isPick ? .unmarked : .pick, stays: true)
        case .cullPicks, .cullReview, .cullAll:
            guard context.canPerformCullShortcut(matched) else { return }
            cullFilter = matched == .cullPicks ? .picks : matched == .cullReview ? .unreviewed : .all
            cullShown = []
            await ensureCullCacheLoaded()
            showPictureOfCullPile()
        // The viewer's own, and only while the key is down.
        case .closeLook: break
        case .toggleCullMode:
            guard context.canPerformCullShortcut(.toggleCullMode) else { return }
            try await applyNavigation(.setCullMode(.toggle))
        case .toggleGroupStacks:
            guard context.canPerformCullShortcut(.toggleGroupStacks) else { return }
            cullStacks.toggle()
        case .toggleFaceLoupe:
            guard context.canPerformCullShortcut(.toggleFaceLoupe) else { return }
            toggleFaceLoupe()
        case .toggleCullOverlay:
            guard context.canPerformCullShortcut(.toggleCullOverlay) else { return }
            cullShowOverlay.toggle()
        case .compareGroupBest:
            guard context.canPerformCullShortcut(.compareGroupBest) else { return }
            nav.cullCompareWithBest = nav.cullCompareWithBest ? false : canCompareWithBest
        case .previousInGroup, .nextInGroup:
            guard context.canPerformCullShortcut(matched) else { return }
            await stepInCullGroup(matched == .previousInGroup ? -1 : 1)
        case .enhance:
            if state.current != nil {
                try await edits.enhance(in: state, keepingCropDraft: nav.draftFile == state.current)
            }
        case .autoFrame:
            // As in the app, the suggestion goes into the crop draft: Return applies it and Escape discards it.
            if let file = state.current {
                let grade = try state.decision(file).grade(library: state.styleURLs)
                try await applyNavigation(.navigate(page: "picture"))
                try await applyNavigation(.stopPlayback)
                guard let proposal = try await GradeEngine(context: SharedCIContexts.working).suggestFrame(for: URL(fileURLWithPath: file), grade: grade) else { return }
                try await applyNavigation(.setCropDraft(proposal.rectangle, geometry: proposal.geometry.normalized, file: file))
            }
        case .commitCrop:
            if let file = state.current, file == nav.draftFile, let rectangle = nav.cropDraft {
                var decision = state.decision(file)
                var grade = try decision.grade(library: state.styleURLs)
                if let geometryDraft = nav.geometryDraft { grade.geometry = geometryDraft }
                grade.cropRectangle = rectangle
                store(grade, in: &decision)
                state.decisions[file] = decision
            }
            try await applyNavigation(.discardCropDraft)
        case .cancelCrop:
            try await applyNavigation(.discardCropDraft)
        case .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical, .resetGeometry:
            if let file = state.current {
                var decision = state.decision(file)
                var grade = try decision.grade(library: state.styleURLs)
                switch matched {
                case .rotateLeft, .rotateRight:
                    let source = try await Render().frame(file, at: nil, grade: grade)
                    grade.turnPicture(clockwise: matched == .rotateRight, sourceSize: source.image.extent.size)
                case .flipHorizontal: grade.flipPicture(horizontal: true)
                case .flipVertical: grade.flipPicture(horizontal: false)
                case .resetGeometry:
                    grade.geometry = PictureGeometry()
                    grade.cropRectangle = nil
                default: break
                }
                store(grade, in: &decision)
                state.decisions[file] = decision
            }
        // On Unify, as in the app, Undo and Redo apply to the reel; grades are undone on their own tabs.
        case .undo:
            if state.view.page == "unify" { reel.undo() } else { try edits.apply(.undo, scope: nil, through: nil, in: state) }
        case .redo:
            if state.view.page == "unify" { reel.redo() } else { try edits.apply(.redo, scope: nil, through: nil, in: state) }
        case .showHistory:
            try await applyNavigation(.setHistoryTray(.on))
        case .resetEdits:
            if state.current != nil {
                try await applyNavigation(.resetEditsCleanup(clearCropDraft: false))
                try edits.reset(in: state)
            }
        case .cycleMediaSelector:
            try await applyNavigation(.cycleSelector)
        case .toggleMediaSelector:
            try await applyNavigation(.toggleSelector)
        case .toggleInspector:
            try await applyNavigation(.toggleInspector)
        case .toggleTimelineLanes:
            try await applyNavigation(.toggleLanes)
        case .toggleMaskOverlay:
            maskOverlay = (maskOverlay ?? .off) == .off ? .ruby : .off
        case .invertMask:
            try edits.invertMask(layer: nil, in: state)
        case .findObjects, .toggleStickyBrush, .correctObjectTrack:
            break
        case .pickFocusPoint:
            pickingFocusPoint.toggle()
        case .toggleDepthOverlay:
            if (depthOverlay ?? .off) == .off {
                depthOverlay = lastDepthOverlay
            } else {
                lastDepthOverlay = depthOverlay ?? .depthMap
                depthOverlay = .off
            }
        // As `reset-ui`: the view layout's defaults. Section state is app-only.
        case .resetUI:
            try await applyNavigation(.resetUI)
        case .matchToReference:
            if state.current != nil { try await applyNavigation(.openMatchPicker) }
        case .toggleMatchReference:
            try await applyNavigation(.toggleMatchReference(currentHasShotMatch: currentHasShotMatch))
        case .toggleSafeZoneGuide:
            try await applyNavigation(.cycleSafeZoneGuide)
        case .toggleProfileGrid:
            try await applyNavigation(.setProfileGrid("toggle"))
        case .setReelCover:
            if let file = state.current, GradeEngine.isVideo(URL(fileURLWithPath: file)) {
                var decision = state.decision(file)
                let offset = decision.reelCover?.gridOffset ?? 0
                decision.reelCover = ReelCover(timeSeconds: max(0, state.transport.time), gridOffset: offset)
                state.decisions[file] = decision
            }
        case .copyCaption, .shareLastExport:
            break
        case .recordCaptureTab:
            if state.view.page == "record" { state.view.recordSection = "capture" }
        case .recordCompositeTab:
            if state.view.page == "record" { state.view.recordSection = "composite" }
        case .recordStreamTab:
            if state.view.page == "record" { state.view.recordSection = "stream" }
        case .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow,
             .toggleRecordMicrophoneMute:
            break
        case .addSelectionToComposite:
            guard !state.selected.isEmpty else { return }
            let project = state.compositeProject ?? CompositeProject(
                name: "Untitled Composite",
                sources: [],
                customLayouts: [],
                scenes: [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter")]
            )
            let selectedURLs = state.selected.map {
                URL(fileURLWithPath: WorkspaceState.path($0)).standardizedFileURL
            }
            state.compositeProject = project.addingSmartSources(selectedURLs).project
            try await applyNavigation(.navigate(page: "record"))
            state.view.recordSection = "composite"
            try await applyNavigation(.stopPlayback)
        case .returnToComposite:
            guard compositeReturnTarget && state.view.page != "record" else { return }
            compositeReturnTarget = false
            try await applyNavigation(.navigate(page: "record"))
            state.view.recordSection = "composite"
            try await applyNavigation(.stopPlayback)
        case .switchTrayToTakes:
            if state.view.page == "record" {
                recordTrayShowsTakes.toggle()
            }
        case .toggleStabilisation:
            try edits.toggleStabilisation(in: state)
        case .openModels:
            settingsSection = "models"
            try await applyNavigation(.jumpToPaletteDestination(pageName: "settings"))
        default: break
        }
    }

    /// Opens a page named at the top of a tab. Cloud AI's and Export's pages are the app's own.
    private mutating func open(_ tabPage: TabPage) async throws {
        let page: String? = switch tabPage {
        case .media, .cull, .collections: "media"
        case .look: "looks"
        case .touchUp: "touchup"
        case .frame: "picture"
        case .edit: "video"
        case .effects: "video-effects"
        case .audio: "audio"
        case .capture, .stream, .composite: "record"
        case .reel: "unify"
        case .batch: "batch"
        case .workflows: "automation"
        case .help: "help"
        case .updates: "updates"
        case .generate, .cloudEdit, .files, .carousel, .sets: nil
        }
        guard let page else { return }
        if tabPage == .media { try await applyNavigation(.setCullMode(.off)) }
        if state.view.page != page { try await applyNavigation(.navigate(page: page)) }
        if tabPage == .cull { try await applyNavigation(.setCullMode(.on)) }
        if page == "record" { state.view.recordSection = tabPage.rawValue }
    }

    /// The places `shortcuts list --page` accepts besides the workspace's own pages.
    static let guidePlaces = [ShortcutContext.hubPage, "cull", "composite", "stream"]

    /// The rows of the shortcut guide on `place`.
    mutating func shortcutGuide(on place: String) -> ShortcutGuide {
        var context: ShortcutContext
        if place == ShortcutContext.hubPage {
            context = ShortcutContext(page: place, fixedPlaces: [.hub])
        } else {
            nav.cullMode = place == "cull"
            state.view.page = place == "cull" ? "media" : ["composite", "stream"].contains(place) ? "record" : place
            if state.view.page == "record" { state.view.recordSection = place == "record" ? "capture" : place }
            context = shortcutContext
            if place == "stream" { context.fixedPlaces.insert(.stream) }
            if nav.cullMode { context.escapeStep = .leaveCull }
        }
        return ShortcutGuide(context: context, profile: shortcuts, reason: context.headlessKeyUnavailableReason)
    }

    func paletteResults(_ query: String, limit: Int) -> [PaletteEntry] {
        let context = shortcutContext
        let needsSelection = context.hasSelection ? nil : "Select media first"
        let imported = state.looks.map { look in
            let ready = ["ready", "partial"].contains(look.status) && look.role != "input"
            return PaletteCatalog.StyleDescriptor(
                token: look.path,
                title: look.title,
                disabledReason: ready ? needsSelection : (look.reason ?? "This creative style is unavailable")
            )
        }
        let presets = Preset.all.map { preset in
            var keywords = [preset.category, preset.container] + preset.mediaKinds
            if preset.isUserPreset {
                keywords += ["saved", "custom"]
            }
            return PaletteCatalog.PresetDescriptor(
                idPrefix: "exportPreset",
                id: preset.id,
                title: preset.title,
                keywords: keywords,
                suggestedAction: "Export",
                disabledReason: "Use export run with a destination"
            )
        }
        let baseEntries = PaletteCatalog.buildCLIEntries(
            .init(
                context: context,
                shortcuts: shortcuts,
                importedStyles: imported,
                mediaPaths: state.pictures,
                recentFolders: state.recentFolders ?? [],
                exportPresets: presets,
                hasFolder: state.folder != nil
            )
        )
        let settingEntries = PaletteIndex.settingEntries()
        let tutorialEntries = PaletteIndex.tutorialEntries()
        let helpTopicEntries = PaletteIndex.helpTopicEntries()
        let whatsNewEntries = PaletteIndex.whatsNewEntries(releases: ReleaseChangelog.loadDefault().releases)
        return PaletteIndex(entries: baseEntries + settingEntries + tutorialEntries + helpTopicEntries + whatsNewEntries)
            .search(query, limit: limit)
    }

    /// Whether the current file has a clip-level or per-shot Match Layer, with this session's edits.
    private var currentHasShotMatch: Bool {
        guard let file = state.current else { return false }
        let url = URL(fileURLWithPath: file)
        guard let grade = edits.editedGrade(for: url) ?? (try? state.decision(file).grade(library: state.styleURLs)) else {
            return false
        }
        return grade.shotMatch != nil || grade.shotGrades.sectionIDs.contains { grade.shotGrades.shotMatch(for: $0) != nil }
    }

    private var markTargets: [String] {
        if state.view.page == "batch" { return state.selected }
        let current = state.current.map { URL(fileURLWithPath: $0) }
        let selected = Set(state.selected.map { URL(fileURLWithPath: $0) })
        // Not `shortcutContext.cullActive`: the shortcut context asks for these targets.
        let cullActive = state.view.page == "media" && nav.cullMode
        return LibrarySelection.markTargets(current: current, selection: selected,
                                            cullingFullSize: cullActive && multiPreview == nil)
            .map(\.path).sorted()
    }

    private var currentURL: URL? {
        state.current.map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    private var canCompareWithBest: Bool {
        guard multiPreview == nil, let current = currentURL, let group = cullMembership[current] else { return false }
        return group.bestURL != current
    }

    private var cullBursts: [URL: String] { CullBrowsing.burstKeys(cullGroups) }

    private var cullRows: [PickRow<URL>] {
        let order = state.filtered().map { URL(fileURLWithPath: $0).standardizedFileURL }
        let stars = state.cameraStars
        let pictures = CullBrowsing.candidates(order, analyses: cullAnalyses, bursts: cullBursts, stars: { stars[$0.path] ?? 0 },
                                               mark: { edits.mark(for: $0, in: state) })
        return CullBrowsing.rows(cullFilter, of: pictures, analyses: cullAnalyses, membership: cullMembership, shown: cullShown,
                                 current: currentURL)
    }

    private var cullTiles: [CullTile] {
        CullBrowsing.tiles(cullRows, bursts: cullBursts, stacksEnabled: cullStacks, expanded: cullExpandedGroups)
    }

    /// Puts the first picture of the pile in view when the one in view is not in it.
    private mutating func showPictureOfCullPile() {
        let tiles = cullTiles
        if let current = currentURL, tiles.contains(where: { $0.url == current }) { return }
        guard let first = tiles.first else { return }
        state.activate(first.url.path)
        cullSelectionChanged()
    }

    private mutating func ensureCullCacheLoaded() async {
        let pictures = state.pictures
        guard cullLoadedFiles != pictures else { return }
        cullLoadedFiles = pictures
        let urls = pictures.map { URL(fileURLWithPath: $0).standardizedFileURL }
        cullAnalyses = await Self.loadCachedCullAnalyses(for: urls, state: state)
        cullGroups = CullGrouper.group(urls: urls, analyses: cullAnalyses, sensitivity: .normal)
        cullMembership = CullBrowsing.membership(cullGroups)
        let keys = Set(cullGroups.map(CullBrowsing.groupKey))
        cullExpandedGroups = cullExpandedGroups.intersection(keys)
    }

    /// Reads already-cached `media.cull` and `media.feature-print` entries from `AnalysisCache.shared` without running Vision.
    private static func loadCachedCullAnalyses(
        for urls: [URL],
        state: WorkspaceState
    ) async -> [URL: CullAnalysis] {
        guard let cache = AnalysisCache.shared, !urls.isEmpty else { return [:] }
        state.seedCameraLogTags()
        var lookups: [(url: URL, key: AnalysisCacheKey, featurePrintKey: AnalysisCacheKey?)] = []
        lookups.reserveCapacity(urls.count)
        for url in urls {
            let inherited = CullCommands.explicitInputProfile(for: url, in: state)
            let resolvedInput = await CullAnalyzer.resolvedInputProfile(for: url, inherited: inherited)
            if let fp = SourceFingerprint(url),
               let key = CullAnalyzer.cacheKey(for: fp, inputProfile: resolvedInput) {
                let fpKey = CullAnalyzer.featurePrintCacheKey(for: fp, inputProfile: resolvedInput)
                lookups.append((url, key, fpKey))
            }
        }
        var keysToFetch: [AnalysisCacheKey] = []
        keysToFetch.reserveCapacity(lookups.count * 2)
        for entry in lookups {
            keysToFetch.append(entry.key)
            if let fpKey = entry.featurePrintKey { keysToFetch.append(fpKey) }
        }
        guard !keysToFetch.isEmpty, let snapshot = try? cache.get(keysToFetch, touchLRU: false) else { return [:] }
        let decoder = JSONDecoder()
        var results: [URL: CullAnalysis] = [:]
        for entry in lookups {
            guard let data = snapshot.hits[entry.key],
                  let decoded = try? decoder.decode(CullAnalysis.self, from: data),
                  decoded.version == CullAnalysis.currentVersion,
                  !decoded.analysisFailed else { continue }
            if decoded.featurePrintData == nil,
               let fpKey = entry.featurePrintKey,
               let fpData = snapshot.hits[fpKey] {
                results[entry.url] = decoded.withFeaturePrintData(fpData)
            } else {
                results[entry.url] = decoded
            }
        }
        return results
    }

    /// Marks what the keys act on. In full-size Cull, rejecting a burst that isn't open rejects all of it, and five stars
    /// and Reject move on to the next picture that still needs a decision, unless `stays`.
    private mutating func setMark(_ mark: MediaMark, stays: Bool = false) async {
        guard shortcutContext.cullActive, multiPreview == nil, let current = currentURL else {
            edits.setMark(mark, files: markTargets.map { URL(fileURLWithPath: $0).standardizedFileURL }, in: state)
            return
        }
        await ensureCullCacheLoaded()
        let rows = cullRows, bursts = cullBursts
        let targets = CullBrowsing.targets(mark, on: current, rows: rows, bursts: bursts, stacksEnabled: cullStacks,
                                           expanded: cullExpandedGroups)
        let next = stays || mark == .unmarked || !cullAutoAdvance ? nil : CullBrowsing.nextAfterMarking(
            current, tiles: cullTiles, bursts: bursts, marked: Set(targets),
            settledBurst: mark == .pick && cullFilter == .unreviewed ? bursts[current] : nil)
        cullShown = rows
        edits.setMark(mark, files: targets, in: state)
        if let next { state.activate(next.path) }
        cullSelectionChanged()
    }

    private mutating func cullSelectionChanged() {
        guard nav.cullMode else { return }
        cullShown = cullRows
        if nav.cullCompareWithBest, let current = currentURL,
           cullMembership[current].map({ $0.bestURL == current }) ?? true {
            nav.cullCompareWithBest = false
        }
    }

    private mutating func stepInCullGroup(_ step: Int) async {
        await ensureCullCacheLoaded()
        let rows = cullRows
        guard let current = currentURL, let group = cullMembership[current],
              let target = CullBrowsing.stepInBurst(from: current, rows: rows, group: group, order: rows.flatMap(\.members), step: step)
        else { return }
        let key = CullBrowsing.groupKey(group)
        if cullStacks, !cullExpandedGroups.contains(key) { cullExpandedGroups.insert(key) }
        state.activate(target.path)
        cullSelectionChanged()
    }

    private mutating func toggleFaceLoupe() {
        let visible = currentURL.map(cullLoupeVisible) ?? false
        let next = CullBrowsing.toggledLoupe(current: currentURL, showLoupe: cullShowFaceLoupe,
                                             dismissed: cullLoupeDismissed, visible: visible)
        cullShowFaceLoupe = next.showLoupe
        cullLoupeDismissed = next.dismissed
    }

    private func cullLoupeVisible(_ url: URL) -> Bool {
        CullBrowsing.loupeVisible(url, analysis: cullAnalyses[url], isStill: GradeEngine.isStill(url),
                                  showLoupe: cullShowFaceLoupe, dismissed: cullLoupeDismissed)
    }

    private mutating func runPaletteResult(_ request: WorkspaceInteraction.PaletteRequest) async throws {
        let results = paletteResults(request.query, limit: request.run + 1)
        guard results.indices.contains(request.run) else { throw CLIError.failed("E_UI", "Palette result is out of range.") }
        let entry = results[request.run]
        if let reason = entry.disabledReason { throw CLIError.failed("E_UI", reason) }
        shortcutAction = nil
        if let action = entry.shortcutAction {
            try await runShortcut(action)
            return
        }

        let target = String(entry.id.dropFirst(entry.kind.rawValue.count + 1))
        switch entry.kind {
        case .tab:
            try await applyNavigation(.navigate(page: target))
        case .control, .setting:
            if let settingKey = entry.settingKey, let descriptor = SettingsRegistry.descriptor(for: settingKey) {
                settingsSection = SettingsRegistry.uiSectionID(forKey: settingKey, descriptor: descriptor)
                try await applyNavigation(.jumpToPaletteDestination(pageName: "settings"))
                return
            }
            guard let destination = PaletteDestination(rawValue: target) else {
                throw CLIError.failed("E_UI", "That palette destination is unavailable.")
            }
            paletteDestination = destination
            if let section = Self.settingsSectionName(for: destination) {
                settingsSection = section
            }
            try await applyNavigation(.jumpToPaletteDestination(pageName: destination.pageName))
            if destination == .compositeRegions {
                state.view.recordSection = "composite"
            }
            if destination == .recordStream {
                state.view.recordSection = "stream"
            }
        case .tutorial, .helpTopic:
            try await applyNavigation(.jumpToPaletteDestination(pageName: "help"))
        case .whatsNew:
            try await applyNavigation(.jumpToPaletteDestination(pageName: "updates"))
        case .style:
            nav.previewLook = nil
            committedStyle = try edits.style(target, clicks: 1, in: state)
        case .media:
            state.activate(try state.item(target))
            cullSelectionChanged()
        case .recentFolder:
            nav.previewLook = nil
            try state.open(target, recursive: false)
            if nav.cullMode {
                await ensureCullCacheLoaded()
                cullSelectionChanged()
            }
        default: throw CLIError.failed("E_UI", "That palette result cannot run in a headless session.")
        }
    }

    /// Writes a picture's framing into its decision. Turns and flips carry the saved crops with the picture.
    private func store(_ grade: Grade, in decision: inout Decision) {
        decision.geometry = grade.geometry.isIdentity ? nil : grade.geometry.normalized
        decision.customCropRatio = grade.customCropRatio
        decision.crop = grade.crop == .original && grade.cropRectangle != nil ? "free" : grade.crop.rawValue
        decision.rectangle = grade.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
        decision.cropVariants = grade.cropVariants.isEmpty ? nil
            : grade.cropVariants.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
    }

    private static func settingsSectionName(for destination: PaletteDestination) -> String? {
        switch destination {
        case .keyboardSettings: "shortcuts"
        case .toolSettings: "editing"
        case .appearanceSettings: "interface"
        case .modelsSettings: "models"
        case .generationSettings: "ai"
        case .privacySettings: "privacy"
        default: nil
        }
    }

    private mutating func hoverLook(_ name: String) throws {
        if let stock = StockLook(name: name) {
            nav.previewLook = stock.rawValue
            return
        }
        if let imported = try? state.look(name) {
            guard ["ready", "partial"].contains(imported.status) else {
                throw CLIError.failed("E_LOOK", imported.reason ?? "This look cannot be previewed.")
            }
            nav.previewLook = imported.path
            return
        }
        let url = URL(fileURLWithPath: WorkspaceState.path(name))
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw CLIError.failed("E_LOOK", "Provide an imported look name or a look file.")
        }
        var preview = state
        guard let look = try preview.importLooks([url.path]).first, ["ready", "partial"].contains(look.status) else {
            throw CLIError.failed("E_LOOK", "This look cannot be previewed.")
        }
        nav.previewLook = look.path
    }
}

extension AdditionalCommands {
    static func paletteSearch(_ command: Invocation, state: WorkspaceState) throws -> [[String: Any]] {
        let limit = try command.integer(command["limit"] ?? "20", in: 0...500, label: "result limit")
        let results = HeadlessWorkspaceInteraction(state: state, shortcuts: ShortcutProfile())
            .paletteResults(command.arguments[0], limit: limit)
        return results.map { entry in
            var item: [String: Any] = ["id": entry.id, "kind": entry.kind.rawValue, "title": entry.title,
                                       "action": entry.suggestedAction, "enabled": entry.isEnabled]
            if let reason = entry.disabledReason { item["disabledReason"] = reason }
            if let shortcut = entry.shortcutText { item["shortcut"] = shortcut }
            if let settingKey = entry.settingKey { item["settingKey"] = settingKey }
            if let subtitle = entry.subtitle { item["subtitle"] = subtitle }
            return item
        }
    }

    /// `shortcuts list --page`: the rows the app's shortcut guide shows on that screen.
    static func shortcutGuide(_ command: Invocation, page: String, profile: ShortcutProfile, state: WorkspaceState) throws -> [String: Any] {
        let places = WorkspaceState.ViewState.pages + HeadlessWorkspaceInteraction.guidePlaces
        let place = try command.choice(WorkspaceState.ViewState.page(named: page), from: places, label: "page")
        var interaction = HeadlessWorkspaceInteraction(state: state, shortcuts: profile)
        let guide = interaction.shortcutGuide(on: place)
        func rows(_ sections: [ShortcutGuide.Section]) -> [[String: Any]] {
            sections.map { section in
                ["title": section.title, "rows": section.rows.map { row -> [String: Any] in
                    var item: [String: Any] = ["title": row.title, "keys": row.keys.map { key in
                        var item = ["id": key.id, "key": key.chord.display]
                        if case .fixed = key.command { item["fixed"] = "true" }
                        if let reason = key.unavailable { item["unavailable"] = reason }
                        return item
                    }]
                    if let reason = row.unavailable { item["unavailable"] = reason }
                    return item
                }] as [String: Any]
            }
        }
        return ["page": place, "title": guide.title, "onThisScreen": rows(guide.onScreen), "everywhere": rows(guide.everywhere)]
    }

    static func uiAction(_ command: Invocation, state: WorkspaceState? = nil) async throws -> [String: Any] {
        let interaction = try uiInteraction(command)
        let samples: URL?
        if let app = command["app"] {
            let url = URL(fileURLWithPath: WorkspaceState.path(app))
            guard let resource = Bundle(url: url)?.resourceURL else {
                throw CLIError.failed("E_UI", "Provide a Lutty app bundle.")
            }
            samples = resource.appending(path: "Samples")
        } else {
            samples = nil
        }
        var workspace = state ?? WorkspaceState()
        if interaction.needsVideo, workspace.current == nil, let samples {
            let folder = samples.appending(path: "Media")
            if FileManager.default.fileExists(atPath: folder.path) {
                try workspace.open(folder.path, recursive: false)
                let firstVideo = workspace.files.first { GradeEngine.isVideo(URL(fileURLWithPath: $0)) }
                workspace.select(firstVideo.map { [$0] } ?? [])
            }
        }
        // Unedited videos show the input the app opens them with (their camera log tag).
        await workspace.refreshCameraLogTags()
        let profile = try command["profile"].map(LuttyCLI.loadShortcutProfile) ?? ShortcutProfile()
        let problems = profile.validationProblems()
        guard problems.isEmpty else { throw CLIError.usage(problems.joined(separator: "\n")) }
        var adapter: any WorkspaceInteractionAdapter = HeadlessWorkspaceInteraction(state: workspace, shortcuts: profile)
        try await adapter.perform(interaction)
        return ["action": command.arguments[0], "state": try json(adapter.snapshot)]
    }

    private static func uiInteraction(_ command: Invocation) throws -> WorkspaceInteraction {
        let action = command.arguments[0]
        if action == "open-cleanup", command["value"] == nil { return .openCleanup }
        if action == "open-match-picker", command["value"] == nil { return .openMatchPicker }
        if action == "toggle-match-reference", command["value"] == nil { return .toggleMatchReference }
        if action == "preview-double-click", command["value"] == nil { return .previewDoubleClick }
        if action == "preview-single-click", command["value"] == nil { return .previewSingleClick }
        if action == "toggle-media-grid", command["value"] == nil { return .toggleMediaGrid }
        if action == "toggle-lanes", command["value"] == nil { return .toggleLanes }
        if action == "toggle-inspector", command["value"] == nil { return .toggleInspector }
        if action == "reset-ui", command["value"] == nil { return .resetUI }
        if (action == "reset-edits" || action == "revert-edits"), command["value"] == nil { return .resetEdits }
        if action == "history", command["value"] == nil { return .showHistory("toggle") }
        if action == "jobs", command["value"] == nil { return .showJobs("toggle") }
        if action == "profile-grid", command["value"] == nil { return .profileGrid("toggle") }
        if action == "detect-shots", command["value"] == nil { return .detectShots }
        if action == "accept-shot-splits", command["value"] == nil { return .acceptShotSplits }
        if action == "mask-objects", command["value"] == nil {
            return .maskObjects(time: nil, minConfidence: 0)
        }
        if action == "record.bring-to-front", command["value"] == nil { return .recordStudio(.reorder(.front, nil)) }
        if action == "record.bring-forward", command["value"] == nil { return .recordStudio(.reorder(.forward, nil)) }
        if action == "record.send-backward", command["value"] == nil { return .recordStudio(.reorder(.backward, nil)) }
        if action == "record.send-to-back", command["value"] == nil { return .recordStudio(.reorder(.back, nil)) }
        if action == "record.pause-preview", command["value"] == nil { return .recordStudio(.pausePreview("toggle")) }
        if action == "stream.on-air", command["value"] == nil { return .stream(.onAir) }
        if action == "stream.off-air", command["value"] == nil { return .stream(.offAir) }
        if action == "stream.toggle-on-air", command["value"] == nil { return .stream(.toggleOnAir) }
        if action == "stream.toggle-safe-area", command["value"] == nil { return .stream(.toggleSafeArea("toggle")) }
        if action == "stream.toggle-pointer-guard", command["value"] == nil { return .stream(.togglePointerGuard("toggle")) }
        if action == "stream.toggle-record-too", command["value"] == nil { return .stream(.toggleRecordToo("toggle")) }
        if action == "timeline-freeze", command["value"] == nil {
            return .timelineFreeze(.init(time: nil, duration: nil, retimeOverlays: true))
        }
        guard let value = command["value"] else { throw CLIError.usage("Provide --value JSON for \(action).") }
        return try uiInteraction(action: action, data: Data(value.utf8), command: command)
    }

    /// A JSON string value, or the raw text when it is not JSON, so `--value grid` works like `--value '"grid"'`.
    private static func jsonString(_ data: Data) -> String? {
        if let value = try? JSONDecoder().decode(String.self, from: data) { return value }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when raw `--value` payload is empty or JSON `null` (not the quoted JSON string `"null"`).
    private static func isRawNullOrEmpty(_ data: Data) -> Bool {
        if data.isEmpty { return true }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "null"
    }

    private static func uiInteraction(action: String, data: Data, command: Invocation) throws -> WorkspaceInteraction {
        let decoder = JSONDecoder()
        switch action {
        case "detect-shots": return .detectShots
        case "accept-shot-splits": return .acceptShotSplits
        case "drop":
            guard let paths = try? decoder.decode([String].self, from: data),
                  (1...MediaFiles.limit).contains(paths.count), paths.allSatisfy({ !$0.isEmpty }) else {
                throw CLIError.usage("Drop needs a JSON array of one or more paths.")
            }
            return .drop(paths)
        case "key":
            guard let key = try? decoder.decode(WorkspaceInteraction.Key.self, from: data), key.isValid else {
                throw CLIError.usage("Provide a valid logical key or physical key code.")
            }
            return .key(key)
        case "palette":
            guard let request = try? decoder.decode(WorkspaceInteraction.PaletteRequest.self, from: data),
                  (0..<500).contains(request.run) else {
                throw CLIError.usage("Provide a query and a zero-based result index between 0 and 499.")
            }
            return .palette(request)
        case "hover-look":
            guard let name = try? decoder.decode(String.self, from: data), !name.isEmpty else {
                throw CLIError.usage("Hover look needs a JSON string containing a look name or path.")
            }
            return .hoverLook(name)
        case "hover-scrub", "scrub":
            guard let seconds = try? decoder.decode(Double.self, from: data) else {
                throw CLIError.usage("Scrub needs a JSON number in seconds.")
            }
            let time = try command.number(String(seconds), in: 0...86_400, label: "time")
            return action == "hover-scrub" ? .hoverScrub : .scrub(time)
        case "drag-crop":
            guard let values = try? decoder.decode([Double].self, from: data), values.count == 4 else {
                throw CLIError.usage("Drag crop needs a JSON array [x, y, width, height].")
            }
            let rectangle = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            guard CropGeometry.isValid(rectangle) else {
                throw CLIError.usage("Crop rectangle needs X,Y,W,H within 0...1 and positive dimensions.")
            }
            return .dragCrop(rectangle)
        case "click-style":
            guard let click = try? decoder.decode(WorkspaceInteraction.StyleClick.self, from: data),
                  !click.style.isEmpty, (1...2).contains(click.clicks) else {
                throw CLIError.usage("Style clicks need a style name and a click count of 1 or 2.")
            }
            return .styleClick(click)
        case "mask-select":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kindRaw = object["kind"] as? String,
                  let choice = StyleMaskChoice(rawValue: kindRaw) else {
                throw CLIError.usage("Mask select needs {\"kind\":\"whole|subject|person|click|depth|brush\"} with optional \"layer\".")
            }
            let layerRef: WorkspaceInteraction.LayerRef?
            if let rawLayer = object["layer"], !(rawLayer is NSNull) {
                if let number = rawLayer as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let index = Int(exactly: number.doubleValue), index >= 0 {
                    layerRef = .index(index)
                } else if let text = rawLayer as? String, let uuid = UUID(uuidString: text) {
                    layerRef = .id(uuid)
                } else {
                    throw CLIError.usage("Mask select layer must be a zero-based index or layer UUID.")
                }
            } else {
                layerRef = nil
            }
            return .maskSelect(choice, layerRef)
        case "mask-click":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let xNum = object["x"] as? NSNumber, CFGetTypeID(xNum) != CFBooleanGetTypeID(),
                  let yNum = object["y"] as? NSNumber, CFGetTypeID(yNum) != CFBooleanGetTypeID() else {
                throw CLIError.usage("Mask click needs {\"x\":0.5,\"y\":0.5,\"positive\":true} with optional \"layer\" and \"clear\".")
            }
            let x = xNum.doubleValue
            let y = yNum.doubleValue
            let positive = (object["positive"] as? Bool) ?? true
            let clear = (object["clear"] as? Bool) ?? false
            let prompt = SmartMaskPrompt(kind: .point(x: x, y: y, positive: positive))
            guard prompt.isValid else {
                throw CLIError.usage("Mask click x and y must be finite numbers in 0...1.")
            }
            let layerRef: WorkspaceInteraction.LayerRef?
            if let rawLayer = object["layer"], !(rawLayer is NSNull) {
                if let number = rawLayer as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let index = Int(exactly: number.doubleValue), index >= 0 {
                    layerRef = .index(index)
                } else if let text = rawLayer as? String, let uuid = UUID(uuidString: text) {
                    layerRef = .id(uuid)
                } else {
                    throw CLIError.usage("Mask click layer must be a zero-based index or layer UUID.")
                }
            } else {
                layerRef = nil
            }
            return .maskClick(prompt, clear, layerRef)
        case "mask-objects":
            if isRawNullOrEmpty(data) {
                return .maskObjects(time: nil, minConfidence: 0)
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Mask objects takes an optional JSON object {\"time\":SECONDS,\"minConfidence\":0.5}.")
            }
            let time: Double?
            if let rawTime = object["time"], !(rawTime is NSNull) {
                guard let num = rawTime as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    throw CLIError.usage("Mask objects time must be a number in seconds.")
                }
                time = try command.number(String(num.doubleValue), in: 0...86_400, label: "time")
            } else {
                time = nil
            }
            let minConfidence: Double
            if let rawConf = object["minConfidence"] ?? object["min-confidence"], !(rawConf is NSNull) {
                guard let num = rawConf as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    throw CLIError.usage("Mask objects minConfidence must be a number in 0...1.")
                }
                minConfidence = try command.number(String(num.doubleValue), in: 0...1, label: "minConfidence")
            } else {
                minConfidence = 0
            }
            return .maskObjects(time: time, minConfidence: minConfidence)
        case "mask-object-select":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let indexNum = object["index"] as? NSNumber, CFGetTypeID(indexNum) != CFBooleanGetTypeID(),
                  let index = Int(exactly: indexNum.doubleValue), index >= 0 else {
                throw CLIError.usage("Mask object select needs {\"index\":0} with optional \"layer\" and \"time\".")
            }
            let time: Double?
            if let rawTime = object["time"], !(rawTime is NSNull) {
                guard let num = rawTime as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    throw CLIError.usage("Mask object select time must be a number in seconds.")
                }
                time = try command.number(String(num.doubleValue), in: 0...86_400, label: "time")
            } else {
                time = nil
            }
            let layerRef: WorkspaceInteraction.LayerRef?
            if let rawLayer = object["layer"], !(rawLayer is NSNull) {
                if let number = rawLayer as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let layerIndex = Int(exactly: number.doubleValue), layerIndex >= 0 {
                    layerRef = .index(layerIndex)
                } else if let text = rawLayer as? String, let uuid = UUID(uuidString: text) {
                    layerRef = .id(uuid)
                } else {
                    throw CLIError.usage("Mask object select layer must be a zero-based index or layer UUID.")
                }
            } else {
                layerRef = nil
            }
            return .maskObjectSelect(index: index, time: time, layer: layerRef)
        case "mask-sticky":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawPoints = object["points"] else {
                throw CLIError.usage("Mask sticky needs {\"points\":[[x,y],...]} in top-left normalized 0...1 coordinates with optional \"erasePoints\", \"layer\", and \"time\".")
            }
            let points = try parseStickyPoints(rawPoints, field: "points", allowEmpty: false)
            let erasePoints: [StyleMaskPoint]
            if let rawErase = object["erasePoints"], !(rawErase is NSNull) {
                erasePoints = try parseStickyPoints(rawErase, field: "erasePoints", allowEmpty: true)
            } else {
                erasePoints = []
            }
            guard points.count + erasePoints.count <= ObjectKeyframe.maximumStickyStrokePoints else {
                throw CLIError.usage("Mask sticky accepts at most \(ObjectKeyframe.maximumStickyStrokePoints) total points across points and erasePoints.")
            }
            let time: Double?
            if let rawTime = object["time"], !(rawTime is NSNull) {
                guard let num = rawTime as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    throw CLIError.usage("Mask sticky time must be a number in seconds.")
                }
                time = try command.number(String(num.doubleValue), in: 0...86_400, label: "time")
            } else {
                time = nil
            }
            let layerRef: WorkspaceInteraction.LayerRef?
            if let rawLayer = object["layer"], !(rawLayer is NSNull) {
                if let number = rawLayer as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let layerIndex = Int(exactly: number.doubleValue), layerIndex >= 0 {
                    layerRef = .index(layerIndex)
                } else if let text = rawLayer as? String, let uuid = UUID(uuidString: text) {
                    layerRef = .id(uuid)
                } else {
                    throw CLIError.usage("Mask sticky layer must be a zero-based index or layer UUID.")
                }
            } else {
                layerRef = nil
            }
            return .maskSticky(points: points, erasePoints: erasePoints, time: time, layer: layerRef)
        case "mask-overlay":
            let modeRaw: String?
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                modeRaw = object["mode"] as? String
            } else {
                modeRaw = jsonString(data)
            }
            guard let modeRaw, let mode = MaskOverlayMode(rawValue: modeRaw) else {
                throw CLIError.usage("Mask overlay needs {\"mode\":\"off|ruby|outline|alpha\"}.")
            }
            return .maskOverlay(mode)
        case "reset-edits", "revert-edits": return .resetEdits
        case "delete-overlay":
            guard let index = try? decoder.decode(Int.self, from: data), index >= 0 else {
                throw CLIError.usage("Provide a zero-based overlay index.")
            }
            return .deleteOverlay(index)
        case "cut-at":
            guard let seconds = try? decoder.decode(Double.self, from: data) else {
                throw CLIError.usage("Provide the cut time in seconds.")
            }
            return .timelineCut(try command.number(String(seconds), in: 0...86_400, label: "time"))
        case "delete-section":
            guard let deletion = try? decoder.decode(WorkspaceInteraction.TimelineDelete.self, from: data),
                  (0...86_400).contains(deletion.time) else {
                throw CLIError.usage("Provide a time in seconds and an optional ripple boolean.")
            }
            return .timelineDelete(deletion)
        case "timeline-speed":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Timeline speed needs {\"rate\": 0.5} with optional \"segment\", \"pitch\", \"method\", and \"retimeOverlays\".")
            }
            let rateString: String?
            if let text = object["rate"] as? String {
                rateString = text
            } else if let num = object["rate"] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                rateString = num.stringValue
            } else {
                rateString = nil
            }
            guard let rateString, let rate = WorkspaceOperation.timelineRate(rateString) else {
                throw CLIError.usage("Timeline speed rate must be a decimal or fraction from 0.1 to 16.")
            }
            let segmentRef = try parseSegmentRef(object["segment"])
            let audioMode = try parseAudioSpeedMode(object["pitch"])
            let method = try parseSlowMotionMethod(object["method"])
            let retimeOverlays = (object["retimeOverlays"] as? Bool) ?? true
            return .timelineSpeed(.init(segment: segmentRef, rate: rate, audioMode: audioMode,
                                        slowMotionMethod: method, retimeOverlays: retimeOverlays))
        case "timeline-freeze":
            if isRawNullOrEmpty(data) {
                return .timelineFreeze(.init(time: nil, duration: nil, retimeOverlays: true))
            }
            if let seconds = try? decoder.decode(Double.self, from: data) {
                let time = try command.number(String(seconds), in: 0...86_400, label: "time")
                return .timelineFreeze(.init(time: time, duration: nil, retimeOverlays: true))
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Timeline freeze needs optional {\"time\": SECONDS, \"duration\": SECONDS, \"retimeOverlays\": true}.")
            }
            let time: Double?
            if let rawTime = object["time"], !(rawTime is NSNull) {
                guard let num = rawTime as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    throw CLIError.usage("Timeline freeze time must be a number in seconds.")
                }
                time = try command.number(String(num.doubleValue), in: 0...86_400, label: "time")
            } else {
                time = nil
            }
            let duration: Double?
            if let rawDuration = object["duration"], !(rawDuration is NSNull) {
                guard let num = rawDuration as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    throw CLIError.usage("Timeline freeze duration must be a number in seconds.")
                }
                duration = try command.number(String(num.doubleValue), in: 0.001...86_400, label: "hold duration")
            } else {
                duration = nil
            }
            let retimeOverlays = (object["retimeOverlays"] as? Bool) ?? true
            return .timelineFreeze(.init(time: time, duration: duration, retimeOverlays: retimeOverlays))
        case "timeline-ramp":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Timeline ramp needs {\"preset\": \"ease-in|ease-out|dip|off\"} or {\"points\": [...]} with optional \"segment\", \"pitch\", \"method\", and \"retimeOverlays\".")
            }
            let segmentRef = try parseSegmentRef(object["segment"])
            let audioMode = try parseAudioSpeedMode(object["pitch"])
            let method = try parseSlowMotionMethod(object["method"])
            let retimeOverlays = (object["retimeOverlays"] as? Bool) ?? true
            let hasPoints = object["points"] != nil && !(object["points"] is NSNull)
            let hasPreset = object["preset"] != nil && !(object["preset"] is NSNull)
            guard hasPoints != hasPreset else {
                throw CLIError.usage("Timeline ramp needs either \"preset\" or \"points\".")
            }
            let ramp: SpeedRamp?
            if let rawPreset = object["preset"] as? String {
                switch rawPreset.lowercased() {
                case "ease-in": ramp = .easeIn()
                case "ease-out": ramp = .easeOut()
                case "dip": ramp = .pulseSlowMo()
                case "off": ramp = nil
                default: throw CLIError.usage("Choose preset ease-in, ease-out, dip, or off.")
                }
            } else if let rawPoints = object["points"],
                      let pointsData = try? JSONSerialization.data(withJSONObject: rawPoints),
                      let decoded = try? decoder.decode([SpeedRampPoint].self, from: pointsData),
                      let parsed = SpeedRamp(points: decoded) {
                ramp = parsed
            } else {
                throw CLIError.usage("Provide 2 to 6 ramp points starting at 0, ending at 1, with rates from 0.1 to 16.")
            }
            return .timelineRamp(.init(segment: segmentRef, ramp: ramp, audioMode: audioMode,
                                       slowMotionMethod: method, retimeOverlays: retimeOverlays))
        case "timeline-conform":
            let rawFPS: String?
            let retimeOverlays: Bool
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let str = object["fps"] as? String {
                    rawFPS = str
                } else if let num = object["fps"] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                    rawFPS = num.stringValue
                } else {
                    rawFPS = nil
                }
                retimeOverlays = (object["retimeOverlays"] as? Bool) ?? true
            } else {
                rawFPS = jsonString(data)
                retimeOverlays = true
            }
            guard let rawFPS, let option = HighFPSConform.BatchOption(rawValue: rawFPS.lowercased()) else {
                throw CLIError.usage("Timeline conform needs fps off, 23.976, 24, 25, 29.97, or 30.")
            }
            return .timelineConform(.init(target: option.frameRate, retimeOverlays: retimeOverlays))
        case "history":
            if let history = try? decoder.decode(WorkspaceInteraction.History.self, from: data) {
                guard ["undo", "redo"].contains(history.direction),
                      history.scope == nil || history.scope.flatMap(EditScope.init(rawValue:)) != nil else {
                    throw CLIError.usage("History takes an undo or redo direction, optional scope, and optional through sequence.")
                }
                return .history(history)
            }
            if isRawNullOrEmpty(data) {
                return .showHistory("toggle")
            }
            if let choice = jsonString(data), ["on", "off", "toggle"].contains(choice) {
                return .showHistory(choice)
            }
            throw CLIError.usage("History takes an undo or redo direction, optional scope, and optional through sequence, or \"on\", \"off\", or \"toggle\".")
        case "jobs":
            if isRawNullOrEmpty(data) {
                return .showJobs("toggle")
            }
            guard let choice = jsonString(data), ["on", "off", "toggle"].contains(choice) else {
                throw CLIError.usage("Jobs needs \"on\", \"off\", or \"toggle\".")
            }
            return .showJobs(choice)
        case "unify":
            return .unify(try HeadlessUnifyReel.edit(from: data))
        case "fullscreen":
            guard let choice = try? decoder.decode(String.self, from: data), ["on", "off", "toggle"].contains(choice) else {
                throw CLIError.usage("Fullscreen needs \"on\", \"off\", or \"toggle\".")
            }
            return .fullscreen(choice)
        case "cull-mode":
            guard let choice = jsonString(data), ["on", "off", "toggle"].contains(choice) else {
                throw CLIError.usage("Cull mode needs \"on\", \"off\", or \"toggle\".")
            }
            return .cullMode(choice)
        case "preview-double-click": return .previewDoubleClick
        case "preview-single-click": return .previewSingleClick
        case "toggle-media-grid": return .toggleMediaGrid
        case "toggle-lanes": return .toggleLanes
        case "toggle-inspector": return .toggleInspector
        case "reset-ui": return .resetUI
        case "safe-zone-guide":
            guard let guide = jsonString(data).flatMap(SafeZoneGuide.init(rawValue:)) else {
                throw CLIError.usage("Safe-zone guide must be off, follow-export-preset, instagram-reel, instagram-story, or instagram-grid-crop.")
            }
            return .setSafeZoneGuide(guide)
        case "profile-grid":
            let allowed = ["on", "off", "toggle"] + ProfileGridAspect.allCases.map(\.rawValue)
            guard let choice = jsonString(data), allowed.contains(choice) else {
                throw CLIError.usage("Profile grid needs \"on\", \"off\", \"toggle\", \"3:4\", \"4:5\", or \"1:1\".")
            }
            return .profileGrid(choice)
        case "set-selector":
            guard let size = jsonString(data).flatMap(SelectorSize.init(rawValue:)) else {
                throw CLIError.usage("Selector size must be \"hidden\", \"strip\", \"rows\", or \"grid\".")
            }
            return .setSelector(size)
        case "set-arrangement":
            guard let arrangement = jsonString(data).flatMap(PreviewArrangement.init(rawValue:)) else {
                throw CLIError.usage("Preview arrangement must be \"single\" or \"multi\".")
            }
            return .setArrangement(arrangement)
        case "multi-page":
            if let number = try? decoder.decode(Int.self, from: data), (1...10_000).contains(number) {
                return .multiPage(.number(number))
            }
            switch jsonString(data) {
            case "next": return .multiPage(.next)
            case "previous": return .multiPage(.previous)
            default: throw CLIError.usage("Multi page needs a page number from 1, \"next\", or \"previous\".")
            }
        case "open-cleanup": return .openCleanup
        case "open-match-picker": return .openMatchPicker
        case "toggle-match-reference": return .toggleMatchReference
        case "stabilize":
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Stabilize needs a JSON object.")
            }
            let settings = try EditRecipe.updatingStabilisation(StabilisationSettings(), with: object)
            return .stabilize(settings)
        case "record.select-part":
            if let payload = try? decoder.decode(WorkspaceInteraction.RecordStudioAction.TargetPayload.self, from: data) {
                return .recordStudio(.selectPart(payload))
            }
            if let partID = jsonString(data), !partID.isEmpty {
                return .recordStudio(.selectPart(.init(partID: partID, layout: nil, project: nil)))
            }
            throw CLIError.usage("record.select-part needs a part ID string or {\"partID\":\"...\"}.")
        case "record.bring-to-front", "record.bring-forward", "record.send-backward", "record.send-to-back":
            let direction: WorkspaceInteraction.RecordStudioAction.LayerOrder = switch action {
            case "record.bring-to-front": .front
            case "record.bring-forward": .forward
            case "record.send-backward": .backward
            default: .back
            }
            if let payload = try? decoder.decode(WorkspaceInteraction.RecordStudioAction.TargetPayload.self, from: data) {
                return .recordStudio(.reorder(direction, payload))
            }
            if let partID = jsonString(data), !partID.isEmpty, partID != "null" {
                return .recordStudio(.reorder(direction, .init(partID: partID, layout: nil, project: nil)))
            }
            return .recordStudio(.reorder(direction, nil))
        case "record.pause-preview":
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let paused = object["paused"] as? Bool {
                    return .recordStudio(.pausePreview(paused ? "on" : "off"))
                }
                if let mode = object["mode"] as? String {
                    return .recordStudio(.pausePreview(mode))
                }
                return .recordStudio(.pausePreview("toggle"))
            }
            if let flag = try? decoder.decode(Bool.self, from: data) {
                return .recordStudio(.pausePreview(flag ? "on" : "off"))
            }
            return .recordStudio(.pausePreview(jsonString(data) ?? "toggle"))
        case "record.apply-style":
            guard let payload = try? decoder.decode(WorkspaceInteraction.RecordStudioAction.StylePayload.self, from: data),
                  !payload.partID.isEmpty, !payload.styleID.isEmpty else {
                throw CLIError.usage("record.apply-style needs {\"partID\":\"...\",\"styleID\":\"...\"}.")
            }
            return .recordStudio(.applyStyle(payload))
        case "stream.on-air":
            let mode = try parseStreamToggle(data, action: action, emptyDefault: "on")
            switch mode {
            case "on": return .stream(.onAir)
            case "off": return .stream(.offAir)
            default: return .stream(.toggleOnAir)
            }
        case "stream.off-air":
            let mode = try parseStreamToggle(data, action: action, emptyDefault: "off")
            switch mode {
            case "on": return .stream(.onAir)
            case "off": return .stream(.offAir)
            default: return .stream(.toggleOnAir)
            }
        case "stream.toggle-on-air":
            let mode = try parseStreamToggle(data, action: action, emptyDefault: "toggle")
            switch mode {
            case "on": return .stream(.onAir)
            case "off": return .stream(.offAir)
            default: return .stream(.toggleOnAir)
            }
        case "stream.toggle-safe-area":
            return .stream(.toggleSafeArea(try parseStreamToggle(data, action: action, emptyDefault: "toggle")))
        case "stream.toggle-pointer-guard":
            return .stream(.togglePointerGuard(try parseStreamToggle(data, action: action, emptyDefault: "toggle")))
        case "stream.toggle-record-too":
            return .stream(.toggleRecordToo(try parseStreamToggle(data, action: action, emptyDefault: "toggle")))
        case "stream.set-size":
            let size = try parseStreamDisplaySize(data)
            return .stream(.setSize(size))
        case "stream.set-fps":
            let rate = try parseStreamFrameRate(data)
            return .stream(.setFPS(rate))
        case "stream.set-output-mode":
            let mode = try parseStreamOutputMode(data)
            return .stream(.setOutputMode(mode))
        case "stream.set-connect-app":
            let app = try parseStreamConnectApp(data)
            return .stream(.setConnectApp(app))
        case "sequence":
            guard let steps = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], (1...64).contains(steps.count) else {
                throw CLIError.usage("Provide an array of one to 64 UI actions.")
            }
            return .sequence(try steps.map { step in
                guard let name = step["action"] as? String, name != "sequence", let value = step["value"] else {
                    throw CLIError.usage("Each step needs an action and value, without nested sequences.")
                }
                return try uiInteraction(action: name, data: JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
                                         command: command)
            })
        default:
            throw CLIError.usage("Unsupported UI action.")
        }
    }

    private static func parseStreamToggle(_ data: Data, action: String, emptyDefault: String) throws -> String {
        if isRawNullOrEmpty(data) { return emptyDefault }
        if let flag = try? JSONDecoder().decode(Bool.self, from: data) {
            return flag ? "on" : "off"
        }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if object.isEmpty { return emptyDefault }
            if let enabled = object["enabled"] as? Bool { return enabled ? "on" : "off" }
            if let mode = object["mode"] as? String {
                return try normalizeStreamToggle(mode, action: action)
            }
            throw CLIError.usage("\(action) expects \"on\", \"off\", or \"toggle\".")
        }
        if let raw = jsonString(data) {
            return try normalizeStreamToggle(raw, action: action)
        }
        throw CLIError.usage("\(action) expects \"on\", \"off\", or \"toggle\".")
    }

    private static func normalizeStreamToggle(_ raw: String, action: String) throws -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on", "true", "1":
            return "on"
        case "off", "false", "0":
            return "off"
        case "toggle":
            return "toggle"
        default:
            throw CLIError.usage("\(action) expects \"on\", \"off\", or \"toggle\".")
        }
    }

    private static func parseStreamDisplaySize(_ data: Data) throws -> StreamDisplaySize {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let wNum = object["width"] as? NSNumber, CFGetTypeID(wNum) != CFBooleanGetTypeID(),
               let hNum = object["height"] as? NSNumber, CFGetTypeID(hNum) != CFBooleanGetTypeID(),
               let width = Int(exactly: wNum.doubleValue),
               let height = Int(exactly: hNum.doubleValue) {
                do {
                    return try StreamDisplaySize.validated(width: width, height: height)
                } catch {
                    throw CLIError.usage(error.localizedDescription)
                }
            }
            if let raw = (object["size"] as? String) ?? (object["preset"] as? String) {
                do {
                    return try StreamDisplaySize.parse(raw)
                } catch {
                    throw CLIError.usage(error.localizedDescription)
                }
            }
            throw CLIError.usage("stream.set-size needs a preset (full-hd, hd, qhd, 4k, vertical, square), WxH string, or {\"width\":W,\"height\":H}.")
        }
        guard let raw = jsonString(data), !raw.isEmpty else {
            throw CLIError.usage("stream.set-size needs a preset or WxH dimensions.")
        }
        do {
            return try StreamDisplaySize.parse(raw)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private static func parseStreamFrameRate(_ data: Data) throws -> StreamFrameRate {
        let value: Int?
        if let number = try? JSONDecoder().decode(Int.self, from: data) {
            value = number
        } else if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let num = object["fps"] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                value = Int(exactly: num.doubleValue)
            } else if let str = object["fps"] as? String {
                value = Int(str.replacingOccurrences(of: "fps", with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                value = nil
            }
        } else if let raw = jsonString(data) {
            let cleaned = raw
                .replacingOccurrences(of: "fps", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            value = Int(cleaned)
        } else {
            value = nil
        }
        guard let value else {
            throw CLIError.usage("stream.set-fps expects 30 or 60.")
        }
        do {
            return try StreamFrameRate.validated(value)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private static func parseStreamOutputMode(_ data: Data) throws -> StreamOutputModePreference {
        let raw: String?
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            raw = (object["mode"] as? String) ?? (object["outputMode"] as? String)
        } else {
            raw = jsonString(data)
        }
        guard let raw, let parsed = StreamOutputModePreference.parse(raw) else {
            throw CLIError.usage("stream.set-output-mode expects one of: automatic, virtual-display, real-display, output-window.")
        }
        return parsed
    }

    private static func parseStreamConnectApp(_ data: Data) throws -> StreamConnectApp {
        let raw: String?
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            raw = object["app"] as? String
        } else {
            raw = jsonString(data)
        }
        guard let raw, !raw.isEmpty else {
            throw CLIError.usage("stream.set-connect-app expects one of: zoom, teams, meet, slack, other.")
        }
        do {
            return try StreamConnectApp.validated(raw)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private static func parseStickyPoints(_ raw: Any, field: String, allowEmpty: Bool) throws -> [StyleMaskPoint] {
        guard let array = raw as? [Any] else {
            throw CLIError.usage("Mask sticky \(field) must be a JSON array of [x, y] normalized 0...1 points.")
        }
        if !allowEmpty && array.isEmpty {
            throw CLIError.usage("Mask sticky \(field) must contain at least one [x, y] point.")
        }
        guard array.count <= ObjectKeyframe.maximumStickyStrokePoints else {
            throw CLIError.usage("Mask sticky \(field) exceeds the \(ObjectKeyframe.maximumStickyStrokePoints)-point limit.")
        }
        var result: [StyleMaskPoint] = []
        result.reserveCapacity(array.count)
        for item in array {
            guard let pair = item as? [Any], pair.count == 2,
                  let xNum = pair[0] as? NSNumber, CFGetTypeID(xNum) != CFBooleanGetTypeID(),
                  let yNum = pair[1] as? NSNumber, CFGetTypeID(yNum) != CFBooleanGetTypeID() else {
                throw CLIError.usage("Each entry in mask sticky \(field) must be a [x, y] numeric pair.")
            }
            let x = xNum.doubleValue
            let y = yNum.doubleValue
            guard x.isFinite, y.isFinite, (0.0...1.0).contains(x), (0.0...1.0).contains(y) else {
                throw CLIError.usage("Mask sticky \(field) coordinates must be finite numbers in 0...1 (top-left origin).")
            }
            result.append(StyleMaskPoint(x: x, y: y))
        }
        return result
    }

    private static func parseSegmentRef(_ raw: Any?) throws -> WorkspaceInteraction.SegmentRef? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           let index = Int(exactly: number.doubleValue), index >= 0 {
            return .index(index)
        }
        if let text = raw as? String {
            if let uuid = UUID(uuidString: text) { return .id(uuid) }
            if let index = Int(text), index >= 0 { return .index(index) }
        }
        throw CLIError.usage("Timeline shot must be a zero-based index or shot UUID.")
    }

    private static func parseAudioSpeedMode(_ raw: Any?) throws -> SegmentAudioSpeedMode? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String, let parsed = SegmentAudioSpeedMode.parse(text) else {
            throw CLIError.usage("Pitch mode must be keep, varispeed, or mute.")
        }
        return parsed
    }

    private static func parseSlowMotionMethod(_ raw: Any?) throws -> SlowMotionMethod? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let text = raw as? String, let parsed = SlowMotionMethod.parse(text) else {
            throw CLIError.usage("Slow-motion method must be auto, nearest, blend, or optical-flow.")
        }
        return parsed
    }
}
