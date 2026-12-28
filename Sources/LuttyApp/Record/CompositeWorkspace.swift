import AppKit
import AVFoundation
import Combine
import CoreMedia
import Foundation
import LuttyCore
import os
import SwiftUI
import UniformTypeIdentifiers
import LuttyComposite
import LuttyProject
import LuttyWorkflow

/// Scope controlling whether region edits in the Regions inspector apply to the active stretch or every stretch.
enum CompositeRegionApplyScope: String, CaseIterable, Identifiable {
    case thisStretch = "This stretch"
    case wholeRecording = "Whole recording"

    var id: Self { self }
}

/// Manual focus-region presets for `CompositeScene.focusRegion` (Plan 80 Stage 1).
enum CompositeFocusRegionPreset: String, CaseIterable, Identifiable {
    case full = "Whole"
    case center = "Centre Zoom (60%)"
    case topLeft = "Top Left"
    case topRight = "Top Right"
    case bottomLeft = "Bottom Left"
    case bottomRight = "Bottom Right"

    var id: Self { self }

    var rect: CompositeRect? {
        switch self {
        case .full: nil
        case .center: CompositeRect(x: 0.20, y: 0.20, width: 0.60, height: 0.60)
        case .topLeft: CompositeRect(x: 0.0, y: 0.0, width: 0.55, height: 0.55)
        case .topRight: CompositeRect(x: 0.45, y: 0.0, width: 0.55, height: 0.55)
        case .bottomLeft: CompositeRect(x: 0.0, y: 0.45, width: 0.55, height: 0.55)
        case .bottomRight: CompositeRect(x: 0.45, y: 0.45, width: 0.55, height: 0.55)
        }
    }

    static func matching(_ region: CompositeRect?) -> Self {
        guard let region else { return .full }
        for preset in allCases where preset != .full {
            if let r = preset.rect,
               abs(r.x - region.x) < 0.02,
               abs(r.y - region.y) < 0.02,
               abs(r.width - region.width) < 0.02,
               abs(r.height - region.height) < 0.02 {
                return preset
            }
        }
        return .center
    }
}

/// Output canvas resolution preset for Composite.
enum CompositeCanvasPreset: String, CaseIterable, Identifiable {
    case landscape1080 = "16:9 · 1080p"
    case landscape4K = "16:9 · 4K"
    case portrait1080 = "9:16 · Vertical"
    case square1080 = "1:1 · Square"

    var id: Self { self }

    var size: (width: Int, height: Int) {
        switch self {
        case .landscape1080: (1920, 1080)
        case .landscape4K: (3840, 2160)
        case .portrait1080: (1080, 1920)
        case .square1080: (1080, 1080)
        }
    }

    static func matching(width: Int, height: Int) -> Self {
        allCases.first { $0.size.width == width && $0.size.height == height } ?? .landscape1080
    }
}

/// Active round-trip context when jumping from Composite into Styles/Picture/Audio (UX-247).
/// Exposed for Batch 2's UXP-4 `CanvasModeBar` `"Editing Camera source for 'Talk' — [Back to Composite] [×]"` pill.
struct CompositeEditorReturnContext: Equatable, Sendable {
    let sourceURL: URL
    let sourceRoleTitle: String
    let projectName: String

    var modeBarHeadline: String {
        "Editing \(sourceRoleTitle) source for ‘\(projectName)’"
    }
}

/// Request emitted by Composite canvas/inspector to jump to an editor tab (`UX-247`).
struct CompositeFixInEditorRequest: Identifiable, Equatable {
    let id = UUID()
    let sourceURL: URL
    let targetPage: Page
}

/// Factual outcome reported per source after running Audio Sync (`UX-248`).
enum CompositeAudioSyncOutcome: Equatable, Sendable {
    case synced(offsetSeconds: Double)
    case noSharedSound

    var displayText: String {
        switch self {
        case let .synced(offset):
            let sign = offset >= 0 ? "+" : "-"
            return String(format: "Synced by sound · %@%.2f s", sign, abs(offset))
        case .noSharedSound:
            return "Couldn’t sync — no shared sound. Nudge against the waveforms."
        }
    }
}

/// Ephemeral scene cut proposal rendered as a dashed block on `CompositeTimeline` until accepted or cleared (`UX-248`).
struct CompositeSuggestedScene: Identifiable, Equatable, Sendable {
    let id: String
    let startSeconds: Double
    let endSeconds: Double
    let layoutID: String
    let layoutName: String
    let reason: String
}

/// Output format & codec delivery preset for Composite.
enum CompositeFormatPreset: String, CaseIterable, Identifiable {
    case mp4H264 = "MP4 · H.264"
    case mp4HEVC = "MP4 · HEVC"
    case mp4HEVC10 = "MP4 · HEVC 10-bit"
    case movProRes = "MOV · ProRes 422"

    var id: Self { self }

    var delivery: (container: MediaFormats.VideoContainer, codec: MediaFormats.VideoCodec) {
        switch self {
        case .mp4H264: (.mp4, .h264)
        case .mp4HEVC: (.mp4, .hevc)
        case .mp4HEVC10: (.mp4, .hevc10)
        case .movProRes: (.mov, .proRes)
        }
    }

    static func matching(container: MediaFormats.VideoContainer, codec: MediaFormats.VideoCodec) -> Self {
        if container == .mov || codec == .proRes || codec == .proResHQ { return .movProRes }
        switch codec {
        case .h264: return .mp4H264
        case .hevc: return .mp4HEVC
        case .hevc10: return .mp4HEVC10
        case .proRes, .proResHQ: return .movProRes
        }
    }
}

/// State and editor controller for `Record › Composite` (Plan 80 Stage 1).
///
/// Owns the active `CompositeProject`, pure `CompositePlan`, Route A `CompositePlaybackEngine`,
/// bounded undo/redo stack (`HistoryDocument.composite`), Capture take handover, JSON import/export,
/// and background offline export via `CompositeRender.export`.
@MainActor
final class CompositeWorkspace: ObservableObject {
    private struct HistorySnapshot {
        let project: CompositeProject
        let selectedSceneID: String?
        let selectedSourceID: String?
        let selectedAnnotationID: String?

        init(
            project: CompositeProject,
            selectedSceneID: String?,
            selectedSourceID: String?,
            selectedAnnotationID: String? = nil
        ) {
            self.project = project
            self.selectedSceneID = selectedSceneID
            self.selectedSourceID = selectedSourceID
            self.selectedAnnotationID = selectedAnnotationID
        }
    }

    private let jobs: BackgroundJobs
    let playback = CompositePlaybackEngine()

    @Published private(set) var project: CompositeProject
    @Published private(set) var plan: CompositePlan?
    @Published private(set) var planError: String?
    @Published var selectedSceneID: String?
    @Published var selectedSourceID: String?
    @Published var selectedStudioPartID: String? {
        didSet {
            if selectedStudioPartID != nil, selectedAnnotationID != nil {
                selectedAnnotationID = nil
            }
        }
    }
    @Published var selectedAnnotationID: String?
    @Published var studioSnapEnabled = true
    @Published var studioShowSafeMargins = false
    @Published private(set) var sourceDurations: [String: CMTime] = [:]
    @Published private(set) var sourceSizes: [String: CGSize] = [:]
    @Published private(set) var isProbingSources = false
    @Published private(set) var isExporting = false
    @Published private(set) var exportProgress: Double = 0
    @Published var lastExportURL: URL?
    @Published var lastExportDelivery: DeliveredFile?
    @Published var lastCompletedExportJobID: UUID?
    @Published var exportError: String?
    @Published private(set) var notice: String? { didSet { noticeSeverity = .info } }
    /// Set after `notice`, which starts each one as information.
    @Published private(set) var noticeSeverity: LuttyNoticeSeverity = .info
    @Published private(set) var passageMarkStart: Double?
    @Published private(set) var videoTimingMismatchWarning: String?

    // Saved lesson themes state (Plan 157)
    @Published var lessonThemeSheet: LessonThemeSheet?
    @Published var savedLessonThemes: [SavedCompositeLessonTheme] = []
    @Published var lessonThemesLoadError: String?

    // Ephemeral draft improvement, Compare Original, and Review Changes state (Plan 178 item 2; never saved/exported)
    @Published var isImprovingDraft = false
    @Published var isComparingOriginal = false
    @Published var draftAnalysisNotice: String?
    @Published var draftAnalysisDidFail = false
    var draftAnalysisGeneration: UInt64 = 0
    var draftAnalysisTask: Task<Void, Never>? {
        didSet { teardownBag.track("draftImprove", task: draftAnalysisTask) }
    }

    // Single-recording Regions editing & detection state (Plan 81)
    @Published private(set) var isEditingRegions = false
    @Published private(set) var isDetectingRegions = false
    @Published private(set) var regionDetectionProgress: Double = 0
    @Published private(set) var regionDetectionError: String?
    @Published private(set) var regionDraftRecordingURL: URL?
    @Published private(set) var regionDraftNaturalSize: CGSize = CGSize(width: 1920, height: 1080)
    @Published private(set) var regionDraftDuration: Double = 0
    @Published private(set) var regionDraftHasAudio = true
    @Published private(set) var regionDraftStretches: [CompositeRegionStretch] = []
    @Published var selectedStretchIndex: Int = 0
    @Published var selectedRegionID: String?
    @Published var regionApplyScope: CompositeRegionApplyScope = .thisStretch
    @Published private(set) var regionDraftFrameImage: NSImage?
    @Published private(set) var regionDraftSilenceTrim: (start: Double?, end: Double?)?
    @Published private(set) var regionDraftCheckedRanges: [CompositeCheckedTimeRange]?
    @Published private(set) var privacyIssues: [CompositePrivacyIssue] = []
    @Published private(set) var exportPrivacyBlocker: CompositeExportPrivacyBlocker?

    // Undo / redo state (bounded at 100 snapshots)
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var undoTitle: String?
    @Published private(set) var redoTitle: String?
    /// Labels of steps available to undo, most recent first (`HCI-B18`).
    @Published private(set) var undoLabels: [String] = []
    /// Labels of steps available to redo, most recent first (`HCI-B18`).
    @Published private(set) var redoLabels: [String] = []

    // UX-247: Fix in Editor round-trip context (Batch 2 CanvasModeBar return pill hook)
    @Published var activeEditorReturnContext: CompositeEditorReturnContext?
    @Published var pendingFixInEditorRequest: CompositeFixInEditorRequest?

    // UX-248: Reviewed-before-committed suggestions (ephemeral until accepted)
    @Published private(set) var suggestedRoleSourceIDs: Set<String> = []
    @Published private(set) var audioSyncOutcomes: [String: CompositeAudioSyncOutcome] = [:]
    @Published private(set) var isSyncingAudio = false
    @Published private(set) var sourceWaveforms: [String: [Float]] = [:]
    @Published private(set) var suggestedScenes: [CompositeSuggestedScene] = []

    /// Zoom and snapping for the transport row, set by the workspace that owns them.
    var timelineControls: CompositeTimelineControls?
    /// True while the lanes show, so the transport row offers zoom and snapping only with a timeline to act on.
    @Published var showsTimelineTools = false

    /// Something to watch: a recording, or a title card. An empty project's placeholder scene doesn't count.
    var hasContent: Bool {
        !project.sources.isEmpty || project.scenes.contains { $0.titleCard != nil }
    }

    // UX-249: Direct Focus Region drawing mode
    @Published private(set) var isEditingFocusRegion = false
    @Published var focusRegionDraft = CompositeRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
    private var focusRegionOriginal: CompositeRect?
    private var offsetDragBaselineProject: CompositeProject?
    var annotationDragBaselineProject: CompositeProject?
    let teardownBag = KeyedTaskBag()
    private var waveformLoadTask: Task<Void, Never>? {
        didSet { teardownBag.track("waveformLoad", task: waveformLoadTask) }
    }
    private var speechActivityTask: Task<Void, Never>? {
        didSet { teardownBag.track("speechActivity", task: speechActivityTask) }
    }
    private struct SpeechAnalysisKey: Equatable, Sendable {
        let primaryVoiceID: String
        let urlPath: String
        let fingerprint: SourceFingerprint?
        let trimStartSeconds: Double?
        let trimEndSeconds: Double?
        let removedRanges: [CompositeRemovedRange]
        let durationSeconds: Double?
        let timeMap: TimelineTimeMap?
    }
    private var primaryVoiceSpeechKey: SpeechAnalysisKey?
    private var primaryVoiceSpeechRanges: [String: [SpeechActivityRange]] = [:]
    private var audioSyncTask: Task<Void, Never>? {
        didSet { teardownBag.track("audioSync", task: audioSyncTask) }
    }

    private var history = BoundedSnapshotHistory<HistorySnapshot>(maxDepth: 100)
    private var undoLabelStack: [String] = []
    private var redoLabelStack: [String] = []
    /// The edit that just went into history, while more of the same can still join it.
    private var lastJoinedEdit: (key: String, at: TimeInterval)?
    /// The chapter mark whose name field currently has focus, so typing one title stays a single Undo step.
    private var editingChapterMarkID: String?
    /// The title card words being typed on the picture.
    @Published private(set) var titleTyping: TitleTyping?
    /// Those words as they are drawn while they are typed, once they have changed.
    private var typedTitleWords: String?
    /// What typing began with, so that a session which changes nothing leaves nothing to undo.
    private var titleTypingStart: (undo: TitleCardTypingUndo, history: BoundedSnapshotHistory<HistorySnapshot>,
                                   undoLabels: [String], redoLabels: [String])?
    private var studioDragBaselineProject: CompositeProject?

    private var playbackCancellables: Set<AnyCancellable> = []
    private var loadedProjectDirectory: URL?
    private var probeTask: Task<Void, Never>? {
        didSet { teardownBag.track("probe", task: probeTask) }
    }
    private var exportTask: Task<Void, Never>? {
        didSet { teardownBag.track("export", task: exportTask) }
    }
    private var exportJobID: UUID?
    private var exportGeneration: UInt64 = 0
    private var exportTime = ExportTimeEstimate()
    /// The name of the file being written.
    private var exportFileName = ""
    /// Runs the failed export again with everything it was first given.
    private(set) var retryLastExport: (() -> Void)?
    private lazy var photosSaver = PhotosWorkspace()
    private var regionDetectionTask: Task<Void, Never>? {
        didSet { teardownBag.track("regionDetection", task: regionDetectionTask) }
    }
    private var regionFrameTask: Task<Void, Never>? {
        didSet { teardownBag.track("regionFrame", task: regionFrameTask) }
    }
    private var regionDetectionGeneration: UInt64 = 0
    private var regionFrameGeneration: UInt64 = 0

    /// Bridges per-file saved grades/timelines/audio edits from `Workspace` into Composite preview & export.
    var sourceEditsProvider: (([CompositeSource]) -> [String: CompositeSourceEditOverrides])?
    /// Reads whether the active project's export setting includes chapters in the exported video file.
    var includeChaptersProvider: (() -> Bool)?
    /// Notifies `Workspace` to persist `CompositeProject` into the open project.
    var onProjectChanged: ((CompositeProject) -> Void)?
    /// Saves lengths and sound details read from the files themselves. Nobody changed anything, so opening a project
    /// must not make it ask to be saved.
    var onSourceFactsRead: ((CompositeProject) -> Void)?
    /// Synchronizes layout selection back to `RecordWorkspace` (Capture/Composite share one project).
    var onLayoutSynced: ((String) -> Void)?
    /// Shows a failure in the status bar. The flag is true when Activity already has a row for it.
    var onFailure: ((FailureText, Bool) -> Void)?
    var onSuccess: ((String) -> Void)?
    var onStatusNotice: ((String) -> Void)?
    /// Told when a failure shows somewhere better than the status bar. It still counts as failed in Activity.
    var onFailureShown: ((String) -> Void)?
    /// Whether the export's result is on screen, beside the button that starts it. A failure is told there, or in the
    /// status bar when it isn't, never in both.
    var showsExportResult: (() -> Bool)?
    /// Reports committed Composite mutations as Automation steps when workflow recording is active.
    var onAutomationStep: ((AutomationCompositeStep) -> Void)?
    /// Told when Undo takes back the edit that reported a step.
    var onAutomationStepUndone: ((UUID) -> Void)?
    /// Persists camera `ClipMoments` extracted from Capture marks onto the camera file in `Workspace`.
    var onCameraMomentsExtracted: ((URL, ClipMoments) -> Void)?
    /// Synchronizes Composite canvas size / frame rate changes into Stream while Stream is idle.
    var onOutputChanged: ((CompositeOutputSettings) -> Void)?

    private struct NotifiedOutputDimensions: Equatable {
        let width: Int
        let height: Int
        let frameRate: FrameRate
    }

    private var lastNotifiedDimensionsAndRate: NotifiedOutputDimensions?
    private var isReplayingAutomation = false

    init(jobs: BackgroundJobs, initialLayoutID: String = "presenter") {
        self.jobs = jobs
        let initialScene = CompositeScene(
            id: "scene-1",
            startSeconds: 0,
            layoutID: CompositeLayout.builtIn(id: initialLayoutID) != nil ? initialLayoutID : "presenter",
            transitionIn: .cut
        )
        self.project = CompositeProject(
            name: "Untitled Composite",
            sources: [],
            customLayouts: [],
            scenes: [initialScene]
        )
        self.selectedSceneID = initialScene.id

        // Forward only discrete playback state changes (never 60 Hz `currentTime` ticks) so inspector views
        // and layout tiles do not re-render every frame; transport and playhead subviews observe `playback` directly.
        playback.$isPlaying.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$playbackRate.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$isLoading.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$loadError.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$isPreparingSound.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$duration.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$halfScaleActive.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        playback.$activeSceneID.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &playbackCancellables)
        replan(notifyPersistence: false)
    }

    deinit {
        teardownBag.cancelAll()
    }

    // MARK: - Playback & Active State Accessors

    // Times are always the edited project's. Compare Original also plays the silence the draft cut from the start.
    var currentTime: Double {
        var time = playback.currentTime
        if let cut = comparedStartCut, time > cut.at { time = max(cut.at, time - cut.seconds) }
        return isComparingOriginal ? min(duration, time) : time
    }
    var duration: Double { isComparingOriginal ? plan?.duration.seconds ?? 0 : playback.duration }
    var isPlaying: Bool { playback.isPlaying }
    var canTogglePlayback: Bool { duration > 0 }

    func togglePlayback() { playback.togglePlayback() }
    func play() { playback.play() }
    func pause() { playback.pause() }
    func stop() { playback.stop() }
    func seek(to seconds: Double) {
        guard let cut = comparedStartCut, seconds > cut.at else { return playback.seek(to: seconds) }
        playback.seek(to: seconds + cut.seconds)
    }
    func stepFrames(_ delta: Int) { playback.stepFrames(delta) }
    func changeSpeed(by steps: Int) { playback.changeSpeed(by: steps) }
    func shuttle(direction: Double, fast: Bool) { playback.shuttle(direction: direction, fast: fast) }

    var activeSceneAtPlayhead: CompositeScene? {
        project.scene(at: currentTime) ?? project.scenes.first
    }

    var selectedScene: CompositeScene? {
        if let selectedSceneID, let found = project.scenes.first(where: { $0.id == selectedSceneID }) {
            return found
        }
        return activeSceneAtPlayhead
    }

    var selectedSource: CompositeSource? {
        if let selectedSourceID, let found = project.sources.first(where: { $0.id == selectedSourceID }) {
            return found
        }
        return project.sources.first
    }

    var activeLayoutID: String {
        activeSceneAtPlayhead?.layoutID ?? project.scenes.first?.layoutID ?? "presenter"
    }

    var activeLayoutName: String {
        selectedScene?.customLayout?.name ?? project.layout(forID: activeLayoutID)?.name ?? "Presenter"
    }

    /// Editable layout for the selected (or active) scene in Layout Studio.
    var activeEditableLayout: CompositeLayout {
        if let custom = selectedScene?.customLayout {
            return custom
        }
        let id = selectedScene?.layoutID ?? activeLayoutID
        return project.layout(forID: id) ?? CompositeLayout.builtIn[0]
    }

    var activeFocusLabel: String {
        guard let focusID = activeSceneAtPlayhead?.focusSourceID,
              let src = project.source(forID: focusID) else {
            return "None"
        }
        return Self.displayLabel(for: src)
    }

    var tokenContext: TextTokenContext {
        project.tokenContext(title: selectedScene?.name, baseDirectory: baseDirectory)
    }

    var baseDirectory: URL? {
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return loadedProjectDirectory
    }

    // MARK: - Undo / Redo

    private var currentHistorySnapshot: HistorySnapshot {
        HistorySnapshot(
            project: project,
            selectedSceneID: selectedSceneID,
            selectedSourceID: selectedSourceID,
            selectedAnnotationID: selectedAnnotationID
        )
    }

    func undo() {
        undo(steps: 1)
    }

    func undo(steps: Int) {
        guard steps > 0 else { return }
        lastJoinedEdit = nil
        setCompareOriginal(false)
        var applied = 0
        let sources = project.sources
        let projectID = project.id
        for _ in 0..<steps {
            guard let entry = history.undo(current: currentHistorySnapshot) else { break }
            if !undoLabelStack.isEmpty { undoLabelStack.removeLast() }
            redoLabelStack.append(entry.title)
            if redoLabelStack.count > history.maxDepth {
                redoLabelStack.removeFirst(redoLabelStack.count - history.maxDepth)
            }
            project = entry.snapshot.project
            selectedSceneID = entry.snapshot.selectedSceneID
            selectedSourceID = entry.snapshot.selectedSourceID
            selectedAnnotationID = entry.snapshot.selectedAnnotationID
            applied += 1
        }
        guard applied > 0 else { return }
        if project.id != projectID { resetDraftReviewState() }
        takeBackAutomationSteps()
        syncHistoryFlags()
        replan(notifyPersistence: true)
        readFoundFiles(since: sources)
        passageMarkStart = nil
        notice = nil
    }

    func redo() {
        redo(steps: 1)
    }

    func redo(steps: Int) {
        guard steps > 0 else { return }
        lastJoinedEdit = nil
        setCompareOriginal(false)
        var applied = 0
        let sources = project.sources
        let projectID = project.id
        for _ in 0..<steps {
            guard let entry = history.redo(current: currentHistorySnapshot) else { break }
            if !redoLabelStack.isEmpty { redoLabelStack.removeLast() }
            undoLabelStack.append(entry.title)
            if undoLabelStack.count > history.maxDepth {
                undoLabelStack.removeFirst(undoLabelStack.count - history.maxDepth)
            }
            project = entry.snapshot.project
            selectedSceneID = entry.snapshot.selectedSceneID
            selectedSourceID = entry.snapshot.selectedSourceID
            selectedAnnotationID = entry.snapshot.selectedAnnotationID
            applied += 1
        }
        guard applied > 0 else { return }
        if project.id != projectID { resetDraftReviewState() }
        while let step = undoneSteps.last, step.depth <= undoLabelStack.count {
            recordedSteps.append(undoneSteps.removeLast())
            onAutomationStep?(step.step)
        }
        syncHistoryFlags()
        replan(notifyPersistence: true)
        readFoundFiles(since: sources)
        passageMarkStart = nil
        notice = nil
    }

    /// Undoing or redoing Find File… gives a source another file.
    private func readFoundFiles(since before: [CompositeSource]) {
        let paths = Dictionary(before.map { ($0.id, $0.path) }) { first, _ in first }
        let changed = project.sources.filter { source in paths[source.id].map { $0 != source.path } ?? false }
        guard !changed.isEmpty else { return }
        for source in changed { sourceWaveforms.removeValue(forKey: source.id) }
        probeAllSources()
    }

    private func recordHistorySnapshot(_ snapshot: HistorySnapshot, title: String) {
        titleTypingStart?.undo.steps += 1
        history.record(snapshot, title: title)
        undoLabelStack.append(title)
        if undoLabelStack.count > history.maxDepth {
            undoLabelStack.removeFirst(undoLabelStack.count - history.maxDepth)
            recordedSteps = recordedSteps.compactMap { $0.depth > 1 ? ($0.depth - 1, $0.step) : nil }
        }
        redoLabelStack.removeAll()
        undoneSteps.removeAll()
        lastJoinedEdit = nil
        recordedEditID = UUID()
    }

    /// The recorded step of the last edit. Edits that join it in Undo replace that step.
    private var recordedEditID = UUID()

    /// The step each edit sent to a workflow, with how many edits Undo held after it. Undo takes the step back.
    private var recordedSteps: [(depth: Int, step: AutomationCompositeStep)] = []
    /// What Undo took back, last first, for Redo to send again.
    private var undoneSteps: [(depth: Int, step: AutomationCompositeStep)] = []

    private func takeBackAutomationSteps() {
        while let last = recordedSteps.last, last.depth > undoLabelStack.count {
            undoneSteps.append(recordedSteps.removeLast())
            onAutomationStepUndone?(last.step.id)
        }
    }

    /// Edits that share a `joining` key within a second of each other become one undo step, so typing a word or
    /// dragging a slider doesn't fill the history. Typing on a title card is one step however long it takes.
    func commit(_ label: String, joining key: String? = nil, _ mutate: (inout CompositeProject) -> Void) {
        var next = project
        mutate(&next)
        guard next != project else { return }
        setCompareOriginal(false)

        let now = ProcessInfo.processInfo.systemUptime
        let joinsChapterTyping = editingChapterMarkID.map { key == "chapterName.\($0)" } ?? false
        let isRecent = titleTyping != nil || joinsChapterTyping || now - (lastJoinedEdit?.at ?? 0) < 1
        let joins = key != nil && lastJoinedEdit?.key == key && isRecent && history.canUndo
        if !joins {
            recordHistorySnapshot(currentHistorySnapshot, title: label)
        }
        lastJoinedEdit = key.map { ($0, now) }
        project = next
        repairSelection()
        syncHistoryFlags()
        replan(notifyPersistence: true)
    }

    /// Commits a change to the scenes, and records all of them as the edit left them.
    private func commitScenes(_ label: String, joining key: String? = nil, _ mutate: (inout CompositeProject) -> Void) {
        let before = project
        commit(label, joining: key, mutate)
        guard project != before else { return }
        let used = Set(project.scenes.map(\.layoutID))
        let openingShift = AutomationCompositeStep.openingTitleCardOffset(in: project)
        emitAutomationStep(
            label,
            change: .scenes(
                project.scenes,
                layouts: project.customLayouts.filter { used.contains($0.id) },
                openingShiftSeconds: openingShift > 0 ? openingShift : nil
            ),
            id: recordedEditID
        )
    }

    /// Commits a change to timed teaching annotations, recording one Undo step and one `.annotations` Automation step.
    func commitAnnotations(_ label: String, joining key: String? = nil, _ mutate: (inout CompositeProject) -> Void) {
        let before = project
        commit(label, joining: key, mutate)
        guard project != before else { return }
        emitAutomationStep(label, change: .annotations(project.annotations), id: recordedEditID)
    }

    /// Commits a change to chapter marks, recording one Undo step and one `.marks` Automation step.
    func commitMarks(_ label: String, joining key: String? = nil, _ mutate: (inout CompositeProject) -> Void) {
        let before = project
        commit(label, joining: key, mutate)
        guard project != before else { return }
        emitAutomationStep(label, change: .marks(project.marks), id: recordedEditID)
    }

    /// Resolved chapters in exported time derived from `project.marks`.
    var plannedChapters: [CompositePlannedChapter] {
        plan?.chapters ?? project.plannedChapters()
    }

    /// Adds a chapter mark at the current playhead without changing any layout or scene.
    func addChapterAtPlayhead() {
        addChapter(at: currentTime, name: nil)
    }

    func addChapter(at seconds: Double, name: String?) {
        let clamped = duration > 0 ? min(max(0, seconds), max(0, duration - 1e-3)) : max(0, seconds)
        let id = project.nextMarkID()
        let mark = CompositeMark(id: id, timeSeconds: clamped, label: name)
        commitMarks("Add Chapter") { proj in
            proj = proj.addingMark(mark)
        }
        LuttySectionRegistry.open("record.composite.chapters")
    }

    /// Marks the chapter name field as active so typing one name stays a single Undo and Automation step.
    func beginEditingChapterName(id: String) {
        editingChapterMarkID = id
    }

    /// Ends the chapter name typing session so a later edit creates a fresh Undo step.
    func endEditingChapterName(id: String) {
        if editingChapterMarkID == id {
            // What was typed or pasted is kept on one line, as part of the same step.
            if let label = project.mark(forID: id)?.label, ExportChapter.cleanedTitle(label) != label {
                renameChapter(id: id, to: ExportChapter.cleanedTitle(label) ?? "")
            }
            editingChapterMarkID = nil
        }
        if lastJoinedEdit?.key == "chapterName.\(id)" {
            lastJoinedEdit = nil
        }
    }

    /// Renames one chapter mark in place without touching layouts or scenes.
    func renameChapter(id: String, to name: String) {
        guard project.mark(forID: id) != nil else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String? = trimmed.isEmpty ? nil : name
        commitMarks("Rename Chapter", joining: "chapterName.\(id)") { proj in
            proj = proj.renamingMark(id: id, label: resolved)
        }
    }

    /// Removes one chapter mark without touching layouts or scenes.
    func deleteChapter(id: String) {
        guard project.mark(forID: id) != nil else { return }
        endEditingChapterName(id: id)
        commitMarks("Delete Chapter") { proj in
            proj = proj.removingMark(id: id)
        }
    }

    /// Moves the playhead to a chapter mark's timestamp.
    func seekToChapter(seconds: Double) {
        let clamped = duration > 0 ? min(max(0, seconds), max(0, duration - 1e-3)) : max(0, seconds)
        seek(to: clamped)
    }

    /// Applies a transient live preview project state during an annotation drag without recording Undo or persistence.
    func applyPreviewedAnnotationProject(_ previewProject: CompositeProject) {
        setCompareOriginal(false)
        project = previewProject
        replan(notifyPersistence: false)
    }

    /// Puts back the project from before a drag, for a commit that plans again straight away.
    func restoreAnnotationBaseline(_ baseline: CompositeProject) {
        project = baseline
    }

    /// Whether a drag, a title being typed or a region being drawn hasn't finished its Undo step yet.
    var isMidEdit: Bool {
        titleTyping != nil || editingChapterMarkID != nil || isEditingRegions || isEditingFocusRegion || annotationDragBaselineProject != nil
            || offsetDragBaselineProject != nil || studioDragBaselineProject != nil
    }

    private func syncHistoryFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
        undoTitle = history.undoMenuTitle
        redoTitle = history.redoMenuTitle
        undoLabels = Array(undoLabelStack.reversed())
        redoLabels = Array(redoLabelStack.reversed())
    }

    /// Clears transient export receipts, errors, notices, suggestions, and undo history on project switch (`HCI-B5`).
    func resetForProjectSwitch() {
        exportGeneration &+= 1
        cancelExport()
        isExporting = false
        exportTask = nil
        exportJobID = nil
        cancelRegionEditing()
        resetDraftReviewState()
        if isEditingFocusRegion { cancelFocusRegionEditing() }
        endTitleTyping()
        selectedAnnotationID = nil
        annotationDragBaselineProject = nil
        pause()
        lastExportURL = nil
        lastExportDelivery = nil
        lastCompletedExportJobID = nil
        exportError = nil
        retryLastExport = nil
        notice = nil
        passageMarkStart = nil
        videoTimingMismatchWarning = nil
        lessonThemeSheet = nil
        exportProgress = 0
        planError = nil
        suggestedRoleSourceIDs = []
        audioSyncOutcomes = [:]
        suggestedScenes = []
        activeEditorReturnContext = nil
        pendingFixInEditorRequest = nil
        history.clear()
        recordedSteps.removeAll()
        undoneSteps.removeAll()
        undoLabelStack.removeAll()
        redoLabelStack.removeAll()
        lastJoinedEdit = nil
        editingChapterMarkID = nil
        syncHistoryFlags()
    }

    /// The failure is now shown beside Export, so the status bar no longer needs to.
    func exportFailureShown() { onFailureShown?("export the video") }

    /// Dismisses the finished or failed Composite export status row from the unified export queue (`HCI-B12`).
    func dismissLastExportStatus() {
        if exportError != nil { onSuccess?("export the video") }
        lastExportURL = nil
        lastExportDelivery = nil
        lastCompletedExportJobID = nil
        exportError = nil
        retryLastExport = nil
    }

    func dismissRegionDetectionError() { regionDetectionError = nil }

    func dismissNotice() {
        notice = nil
    }

    func setNotice(_ message: String?) {
        notice = message
    }

    /// The export under way, for the header on both Compose and Export.
    var headerRunning: PrimaryActionHeader.Running? {
        guard isExporting else { return nil }
        let left = exportTime.remaining(at: ProcessInfo.processInfo.systemUptime)
        return .init(
            title: "Exporting \(exportFileName)",
            fraction: exportProgress > 0 ? exportProgress : nil,
            detail: exportProgress > 0 ? left.map(ExportTimeEstimate.text) : "Getting ready",
            cancelTitle: "Cancel Export",
            cancelDetail: "Stops this export. Your project stays as it is.",
            cancel: { [weak self] in self?.cancelExport() }
        )
    }

    private func repairSelection() {
        if let sid = selectedSceneID, !project.scenes.contains(where: { $0.id == sid }) {
            selectedSceneID = project.scene(at: currentTime)?.id ?? project.scenes.first?.id
        } else if selectedSceneID == nil {
            selectedSceneID = project.scenes.first?.id
        }
        if let srcID = selectedSourceID, !project.sources.contains(where: { $0.id == srcID }) {
            selectedSourceID = project.sources.first?.id
        } else if selectedSourceID == nil {
            selectedSourceID = project.sources.first?.id
        }
        if let annID = selectedAnnotationID, !project.annotations.contains(where: { $0.id == annID }) {
            selectedAnnotationID = nil
        }
    }

    // MARK: - Capture Sync & Handover

    /// Keeps Capture's layout choice in sync when Composite still has a fresh/empty project.
    func syncLayoutFromCapture(_ layoutID: String) {
        guard CompositeLayout.builtIn(id: layoutID) != nil else { return }
        guard project.sources.isEmpty, project.scenes.count == 1,
              project.scenes[0].layoutID != layoutID else { return }
        var updated = project
        updated.scenes[0].layoutID = layoutID
        updated.scenes[0].customLayout = nil
        if layoutID == "title-card" && updated.scenes[0].titleCard == nil {
            updated.scenes[0].titleCard = CompositeTitleCard(title: updated.name)
        } else if layoutID != "title-card" {
            updated.scenes[0].titleCard = nil
        }
        project = updated
        replan(notifyPersistence: false)
    }

    /// Keeps Capture Layout Studio edits synchronized into an empty Composite project.
    func syncStudioLayoutFromCapture(_ layout: CompositeLayout) {
        guard project.sources.isEmpty, project.scenes.count == 1 else { return }
        var updated = project
        updated.scenes[0].layoutID = layout.id
        updated.scenes[0].customLayout = layout
        if layout.id == "title-card" || layout.slots.contains(where: { $0.role == .card }) {
            if updated.scenes[0].titleCard == nil {
                updated.scenes[0].titleCard = CompositeTitleCard(title: updated.name)
            }
        } else {
            updated.scenes[0].titleCard = nil
        }
        if let idx = updated.customLayouts.firstIndex(where: { $0.id == layout.id }) {
            updated.customLayouts[idx] = layout
        } else if CompositeLayout.builtIn(id: layout.id) == nil {
            updated.customLayouts.append(layout)
        }
        project = updated
        replan(notifyPersistence: false)
    }

    /// Emits a Composite Automation step from Capture Layout Studio so both subtabs share one Automation pipeline.
    func recordStudioAutomationStep(_ title: String, change: AutomationCompositeStep.Change) {
        emitAutomationStep(title, change: change)
    }

    // MARK: - Interactive Layout Studio Editing

    /// Updates the selected scene's `customLayout` live during drag/resize/slider edits without pushing an Undo step per tick.
    func previewStudioLayout(_ layout: CompositeLayout) {
        guard let targetID = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == targetID }) else { return }
        setCompareOriginal(false)
        if studioDragBaselineProject == nil {
            studioDragBaselineProject = project
        }
        var updated = project
        updated.scenes[idx].customLayout = layout
        project = updated
        replan(notifyPersistence: false)
    }

    /// Commits the live previewed `activeEditableLayout` once after a drag, resize, slider, or text field edit ends.
    func commitPreviewedStudioLayout(label: String) {
        commitStudioLayout(activeEditableLayout, label: label)
    }

    /// Commits a Layout Studio edit to Undo/Redo history, persists, and records `.layoutStudio` Automation.
    func commitStudioLayout(_ layout: CompositeLayout, label: String) {
        guard let targetID = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == targetID }) else {
            studioDragBaselineProject = nil
            return
        }
        let baseline = studioDragBaselineProject ?? project
        studioDragBaselineProject = nil

        var next = project
        next.scenes[idx].customLayout = layout
        if let existingIdx = next.customLayouts.firstIndex(where: { $0.id == layout.id }) {
            next.customLayouts[existingIdx] = layout
        } else if CompositeLayout.builtIn(id: layout.id) == nil {
            next.customLayouts.append(layout)
        }
        guard next != baseline else { return }
        setCompareOriginal(false)

        recordHistorySnapshot(
            HistorySnapshot(
                project: baseline,
                selectedSceneID: selectedSceneID,
                selectedSourceID: selectedSourceID
            ),
            title: label
        )
        project = next
        repairSelection()
        syncHistoryFlags()
        replan(notifyPersistence: true)
        emitAutomationStep(label, change: .layoutStudio(layout, sceneID: targetID))
    }

    /// Applies a saved named user layout to the selected scene, registering it in `project.customLayouts`.
    func selectNamedUserLayout(_ layout: CompositeLayout) {
        guard let targetID = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == targetID }) else { return }
        let before = project
        commit("Use Layout \(layout.name)") { proj in
            if let existingIdx = proj.customLayouts.firstIndex(where: { $0.id == layout.id }) {
                proj.customLayouts[existingIdx] = layout
            } else if CompositeLayout.builtIn(id: layout.id) == nil {
                proj.customLayouts.append(layout)
            }
            proj.scenes[idx].layoutID = layout.id
            proj.scenes[idx].customLayout = layout
            if layout.id == "title-card" || layout.slots.contains(where: { $0.role == .card }) {
                if proj.scenes[idx].titleCard == nil {
                    proj.scenes[idx].titleCard = CompositeTitleCard(title: proj.name)
                }
            } else {
                proj.scenes[idx].titleCard = nil
            }
        }
        if project != before {
            emitAutomationStep("Use Layout \(layout.name)", change: .layoutStudio(layout, sceneID: targetID))
        }
        selectedStudioPartID = nil
    }

    /// Applies the active editable layout across every scene in the project as one undoable step.
    func applyActiveLayoutToAllScenes() {
        let layout = activeEditableLayout
        guard !project.scenes.isEmpty else { return }
        let before = project
        let targetSceneIDs = project.scenes.map(\.id)
        commit("Apply \(layout.name) to All Scenes") { proj in
            if let existingIdx = proj.customLayouts.firstIndex(where: { $0.id == layout.id }) {
                proj.customLayouts[existingIdx] = layout
            } else if CompositeLayout.builtIn(id: layout.id) == nil {
                proj.customLayouts.append(layout)
            }
            for idx in proj.scenes.indices {
                proj.scenes[idx].layoutID = layout.id
                proj.scenes[idx].customLayout = layout
                if layout.id == "title-card" || layout.slots.contains(where: { $0.role == .card }) {
                    if proj.scenes[idx].titleCard == nil {
                        proj.scenes[idx].titleCard = CompositeTitleCard(title: proj.name)
                    }
                } else {
                    proj.scenes[idx].titleCard = nil
                }
            }
        }
        if project != before {
            for sid in targetSceneIDs {
                emitAutomationStep("Apply \(layout.name) to Scene", change: .layoutStudio(layout, sceneID: sid))
            }
            notice = "Applied \(layout.name) to all \(targetSceneIDs.count) \(targetSceneIDs.count == 1 ? "scene" : "scenes")."
        }
    }

    /// Resolves the actual pixel dimensions of the media backing `partID` in the selected scene (for Match Source Aspect).
    func sourceSize(for partID: String) -> CGSize? {
        let aspect = CompositeAspectClass.classify(
            width: Double(project.output.width),
            height: Double(project.output.height)
        )
        let layout = activeEditableLayout
        if let part = layout.customPart(id: partID) {
            if case let .image(path, _) = part.content,
               let img = RecordStudioAssetCache.overlayImage(path: path, baseDirectory: baseDirectory),
               img.size.width > 0, img.size.height > 0 {
                return img.size
            }
            return nil
        }
        guard let slot = layout.slot(id: partID, aspectClass: aspect) else { return nil }
        let mappedSourceID: String?
        switch slot.role {
        case .camera:
            mappedSourceID = project.sources.first(where: { $0.role == .camera })?.id
        case .background:
            mappedSourceID = project.sources.first(where: { $0.role == .background })?.id
        case .focus:
            mappedSourceID = selectedScene?.focusSourceID
                ?? project.sources.first(where: { $0.role == .screen || $0.role == .content })?.id
                ?? project.sources.first(where: { $0.role == .camera })?.id
        case .secondary:
            let focusID = selectedScene?.focusSourceID
            mappedSourceID = selectedScene?.secondarySourceID
                ?? project.sources.first(where: { ($0.role == .content || $0.role == .screen) && $0.id != focusID })?.id
        case .card:
            return CGSize(width: project.output.width, height: project.output.height)
        }
        if let mappedSourceID, let size = sourceSizes[mappedSourceID], size.width > 0, size.height > 0 {
            return size
        }
        return nil
    }

    /// Applies a reusable `RecordPartStyle` to `partID` in the selected scene's layout, recording `.partStyle` Automation.
    func applyStudioStyle(_ style: RecordPartStyle, to partID: String) {
        guard let targetID = selectedScene?.id else { return }
        let aspect = CompositeAspectClass.classify(
            width: Double(project.output.width),
            height: Double(project.output.height)
        )
        let styled = activeEditableLayout.applyingStyle(style, to: partID, aspectClass: aspect)
        let before = project
        commit("Apply Style \(style.name)") { proj in
            guard let idx = proj.scenes.firstIndex(where: { $0.id == targetID }) else { return }
            proj.scenes[idx].customLayout = styled
        }
        if project != before {
            emitAutomationStep("Apply Style \(style.name)", change: .partStyle(targetID: partID, style: style, sceneID: targetID))
        }
    }

    func addStudioTextPart(text: String = "Speaker Name") {
        let current = activeEditableLayout
        let existingIDs = Set(current.slots.map(\.id) + (current.customParts ?? []).map(\.id))
        var n = 1
        while existingIDs.contains("text-\(n)") { n += 1 }
        let newID = "text-\(n)"
        let maxZ = max(current.slots.map(\.zOrder).max() ?? 0, current.customParts?.map(\.zOrder).max() ?? 0)
        let part = CompositeOverlayPart(
            id: newID,
            name: "Text Label",
            content: .text(CompositeOverlayTextSpec(
                text: text,
                fontName: "HelveticaNeue-Bold",
                fontScale: 0.34,
                textColorHex: "#FFFFFF",
                alignment: .center,
                backgroundHex: "#111318CC",
                backgroundCornerFraction: 0.24,
                paddingFraction: 0.14
            )),
            frame: CompositeRect(x: 0.30, y: 0.80, width: 0.40, height: 0.11),
            shape: .pill,
            zOrder: maxZ + 1,
            opacity: 1.0,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#FFFFFF2E"),
            shadow: CompositeSlotShadow(opacity: 0.32, blurFraction: 0.016, offsetYFraction: 0.008),
            backdropStyle: .darkCard
        )
        commitStudioLayout(current.addingCustomPart(part), label: "Add Text Overlay")
        selectedStudioPartID = newID
    }

    func addStudioImagePart(from url: URL, at normalizedCenter: CGPoint? = nil) {
        guard let importedPath = try? RecordLayoutAssetStore.importBorderImage(from: url) else { return }
        let current = activeEditableLayout
        let existingIDs = Set(current.slots.map(\.id) + (current.customParts ?? []).map(\.id))
        var n = 1
        while existingIDs.contains("image-\(n)") { n += 1 }
        let newID = "image-\(n)"
        let maxZ = max(current.slots.map(\.zOrder).max() ?? 0, current.customParts?.map(\.zOrder).max() ?? 0)
        let width = 0.24
        let height = 0.24
        let centerX = normalizedCenter.map { Double($0.x) } ?? 0.82
        let centerY = normalizedCenter.map { Double($0.y) } ?? 0.18
        let frame = CompositeLayoutGeometry.clamped(CompositeRect(
            x: centerX - width * 0.5,
            y: centerY - height * 0.5,
            width: width,
            height: height
        ))
        let label = url.deletingPathExtension().lastPathComponent
        let part = CompositeOverlayPart(
            id: newID,
            name: label.isEmpty ? "Image Overlay" : label,
            content: .image(path: importedPath, fit: .fit),
            frame: frame,
            shape: .rectangle,
            zOrder: maxZ + 1
        )
        commitStudioLayout(current.addingCustomPart(part), label: "Add Image Overlay")
        selectedStudioPartID = newID
    }

    func importStudioVisualBorder(from url: URL, for partID: String) {
        guard let importedPath = try? RecordLayoutAssetStore.importBorderImage(from: url) else { return }
        let aspect = CompositeAspectClass.classify(
            width: Double(project.output.width),
            height: Double(project.output.height)
        )
        let current = activeEditableLayout
        let updated: CompositeLayout
        if current.slot(id: partID, aspectClass: aspect) != nil {
            updated = current.updatingSlot(id: partID, aspectClass: aspect) { slot in
                var spec = slot.visualBorder ?? VisualBorderSpec()
                spec.assetID = nil
                spec.relativePath = importedPath
                slot.visualBorder = spec
                slot.styleID = nil
            }
        } else if current.customPart(id: partID) != nil {
            updated = current.updatingCustomPart(id: partID) { part in
                var spec = part.visualBorder ?? VisualBorderSpec()
                spec.assetID = nil
                spec.relativePath = importedPath
                part.visualBorder = spec
                part.styleID = nil
            }
        } else {
            return
        }
        commitStudioLayout(updated, label: "Import Visual Border")
    }

    func importStudioFont(from url: URL, for partID: String) {
        guard let imported = try? RecordLayoutAssetStore.importFont(from: url) else { return }
        let updated = activeEditableLayout.updatingCustomPart(id: partID) { part in
            guard case var .text(spec) = part.content else { return }
            spec.fontAssetPath = imported.relativePath
            if let psName = imported.postScriptName, !psName.isEmpty {
                spec.fontName = psName
            }
            part.content = .text(spec)
        }
        commitStudioLayout(updated, label: "Import Custom Font")
    }

    var hasCustomizedActiveLayout: Bool {
        guard let custom = selectedScene?.customLayout else { return false }
        guard let template = project.layout(forID: selectedScene?.layoutID ?? activeLayoutID) else { return true }
        return custom != template
    }

    func hasCustomizedStudioPart(_ partID: String) -> Bool {
        let aspect = CompositeAspectClass.classify(
            width: Double(project.output.width),
            height: Double(project.output.height)
        )
        guard let template = project.layout(forID: selectedScene?.layoutID ?? activeLayoutID),
              let originalSlot = template.slot(id: partID, aspectClass: aspect),
              let currentSlot = activeEditableLayout.slot(id: partID, aspectClass: aspect) else {
            return false
        }
        return currentSlot != originalSlot
    }

    func resetStudioPartToTemplate(_ partID: String) {
        let aspect = CompositeAspectClass.classify(
            width: Double(project.output.width),
            height: Double(project.output.height)
        )
        guard let template = project.layout(forID: selectedScene?.layoutID ?? activeLayoutID),
              let originalSlot = template.slot(id: partID, aspectClass: aspect) else { return }
        let updated = activeEditableLayout.updatingSlot(id: partID, aspectClass: aspect) { slot in
            slot = originalSlot
        }
        commitStudioLayout(updated, label: "Reset Part to Template")
    }

    func resetStudioLayoutToTemplate() {
        guard let targetID = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == targetID }) else { return }
        commitScenes("Reset Layout to Template") { proj in
            proj.scenes[idx].customLayout = nil
        }
        selectedStudioPartID = nil
    }

    /// Loads a finished Capture take from disk via `CompositeProject.fromSession(at:)` into Composite,
    /// optionally applying a customized Layout Studio `preferredLayout` carried over from Capture.
    func openFromSession(
        at takeDirectory: URL,
        preferredLayout: CompositeLayout? = nil,
        autoPlayAndImproveDraft: Bool = false
    ) async {
        cancelRegionEditing()
        resetDraftReviewState()
        pause()
        notice = nil
        exportError = nil
        do {
            var loaded = try await CompositeProject.fromSession(at: takeDirectory, preservingMarksFrom: project)
            if let preferredLayout, !loaded.scenes.isEmpty {
                var matchedAny = false
                for idx in loaded.scenes.indices where loaded.scenes[idx].layoutID == preferredLayout.id {
                    loaded.scenes[idx].customLayout = preferredLayout
                    matchedAny = true
                }
                if !matchedAny {
                    loaded.scenes[0].layoutID = preferredLayout.id
                    loaded.scenes[0].customLayout = preferredLayout
                }
                if let idx = loaded.customLayouts.firstIndex(where: { $0.id == preferredLayout.id }) {
                    loaded.customLayouts[idx] = preferredLayout
                } else if CompositeLayout.builtIn(id: preferredLayout.id) == nil {
                    loaded.customLayouts.append(preferredLayout)
                }
            }
            loadedProjectDirectory = nil
            commit("Open Take in Composite") { $0 = loaded }
            passageMarkStart = nil
            selectedSceneID = loaded.scenes.first?.id
            selectedSourceID = loaded.sources.first?.id
            seek(to: 0)
            probeAllSources()
            if !loaded.marks.isEmpty,
               let camera = loaded.sources.first(where: { $0.role == .camera }),
               let moments = try? loaded.cameraClipMoments(),
               !moments.moments.isEmpty {
                let cameraURL = camera.resolvedURL(relativeTo: takeDirectory.standardizedFileURL)
                onCameraMomentsExtracted?(cameraURL, moments)
            }
            if let firstLayout = loaded.scenes.first?.layoutID {
                onLayoutSynced?(firstLayout)
            }
            onSuccess?("open the take in Composite")
            notice = "Loaded \(loaded.name) (\(loaded.sources.count) sources, \(loaded.scenes.count) \(loaded.scenes.count == 1 ? "scene" : "scenes"))."
            if autoPlayAndImproveDraft {
                startImmediateDraftPlaybackAndImprovement()
            }
        } catch {
            planError = FailureText.plainReason(for: error)
            onFailure?(FailureText(doing: "open the take in Composite", unaffected: "The take is unchanged.", error: error), false)
        }
    }

    /// Restores a saved `CompositeProject` from `LibrarySnapshot` without recording an undo step.
    func loadSavedProject(_ saved: CompositeProject) {
        guard (try? saved.validate()) != nil else { return }
        cancelRegionEditing()
        resetDraftReviewState()
        annotationDragBaselineProject = nil
        editingChapterMarkID = nil
        lastJoinedEdit = nil
        pause()
        passageMarkStart = nil
        loadedProjectDirectory = nil
        history.clear()
        recordedSteps.removeAll()
        undoneSteps.removeAll()
        undoLabelStack.removeAll()
        redoLabelStack.removeAll()
        syncHistoryFlags()
        project = saved
        repairSelection()
        replan(notifyPersistence: false)
        probeAllSources()
    }

    /// Files have been relinked, so the project and every step to undo use the new ones. That is no step of its own.
    func relink(_ moves: ProjectPathRemap) {
        let folder = baseDirectory
        func moved(_ project: CompositeProject) -> CompositeProject {
            (try? moves.updated(project, relativeTo: folder)) ?? project
        }
        func movedSnapshot(_ snapshot: HistorySnapshot) -> HistorySnapshot {
            HistorySnapshot(project: moved(snapshot.project), selectedSceneID: snapshot.selectedSceneID,
                            selectedSourceID: snapshot.selectedSourceID,
                            selectedAnnotationID: snapshot.selectedAnnotationID)
        }
        annotationDragBaselineProject = annotationDragBaselineProject.map(moved)
        history.updateSnapshots(movedSnapshot)
        titleTypingStart?.history.updateSnapshots(movedSnapshot)
        offsetDragBaselineProject = offsetDragBaselineProject.map(moved)
        studioDragBaselineProject = studioDragBaselineProject.map(moved)
        let relinked = moved(project)
        guard relinked != project else { return }
        project = relinked
        replan(notifyPersistence: true)
        probeAllSources()
    }

    // MARK: - Vision-Mixer & Scene Mutations

    /// Switches layout by number (`1`–`9`), used by keyboard keys `1`–`9`.
    func switchLayout(number: Int) {
        guard let layout = project.layout(forNumber: number) else { return }
        switchLayout(id: layout.id)
    }

    /// Switches layout by ID. While playing (or when playhead is strictly inside a scene), cuts a new scene
    /// at the playhead like a vision mixer (Plan 80 line 49). When paused at a scene's start, updates that scene.
    func switchLayout(id layoutID: String) {
        guard let layout = project.layout(forID: layoutID) else { return }
        let atTime = currentTime
        let active = activeSceneAtPlayhead
        let shouldCutAtPlayhead = isPlaying
            || (active != nil && duration > 0 && atTime > (active!.startSeconds + 0.05))

        if shouldCutAtPlayhead {
            let before = project
            commit("Switch to \(layout.name)") { proj in
                proj = proj.switchingLayout(at: atTime, layoutID: layout.id)
                if layout.id == "title-card",
                   let idx = proj.scenes.firstIndex(where: { abs($0.startSeconds - atTime) < 0.01 }),
                   proj.scenes[idx].titleCard == nil {
                    proj.scenes[idx].titleCard = CompositeTitleCard(title: proj.name)
                }
            }
            if project != before {
                emitAutomationStep("Switch to \(layout.name)", change: .layout(layoutID: layout.id, atSeconds: atTime))
            }
            selectedSceneID = project.scene(at: atTime)?.id ?? project.scenes.last?.id
        } else if let targetID = selectedScene?.id,
                  let idx = project.scenes.firstIndex(where: { $0.id == targetID }) {
            let before = project
            let sceneStart = project.scenes[idx].startSeconds
            commit("Change Layout to \(layout.name)") { proj in
                proj.scenes[idx].layoutID = layout.id
                proj.scenes[idx].customLayout = nil
                if layout.id == "title-card" {
                    if proj.scenes[idx].titleCard == nil {
                        proj.scenes[idx].titleCard = CompositeTitleCard(title: proj.name)
                    }
                } else {
                    proj.scenes[idx].titleCard = nil
                }
            }
            if project != before {
                emitAutomationStep(
                    "Change Layout to \(layout.name)",
                    change: .layout(layoutID: layout.id, atSeconds: sceneStart > 0 ? sceneStart : nil)
                )
            }
        } else {
            let before = project
            commit("Set Layout to \(layout.name)") { proj in
                proj = proj.switchingLayout(at: 0, layoutID: layout.id)
                if layout.id == "title-card",
                   !proj.scenes.isEmpty,
                   proj.scenes[0].titleCard == nil {
                    proj.scenes[0].titleCard = CompositeTitleCard(title: proj.name)
                }
            }
            if project != before {
                emitAutomationStep("Set Layout to \(layout.name)", change: .layout(layoutID: layout.id, atSeconds: nil))
            }
            selectedSceneID = project.scenes.first?.id
        }
        onLayoutSynced?(layout.id)
    }

    /// Cycles the focus source (`Tab` while playing, or `n` anytime).
    func cycleFocus() {
        let atTime = currentTime
        let active = activeSceneAtPlayhead
        let shouldCutAtPlayhead = isPlaying
            || (active != nil && duration > 0 && atTime > (active!.startSeconds + 0.05))

        if shouldCutAtPlayhead {
            commitScenes("Cycle Focus") { proj in
                proj = proj.cyclingFocus(at: atTime)
            }
            selectedSceneID = project.scene(at: atTime)?.id ?? project.scenes.last?.id
        } else {
            let cutStart = selectedScene?.startSeconds ?? 0
            commitScenes("Cycle Focus") { proj in
                proj = proj.cyclingFocus(at: cutStart)
            }
        }
    }

    /// Splits / cuts a new scene at the current playhead (`b` key), inheriting the active layout and focus.
    func cutSceneAtPlayhead() {
        let atTime = currentTime
        let active = activeSceneAtPlayhead
        let layoutID = active?.layoutID ?? "presenter"
        commitScenes("Cut Scene") { proj in
            proj = proj.switchingLayout(at: atTime, layoutID: layoutID, transitionIn: .cut)
            if layoutID == "title-card",
               let idx = proj.scenes.firstIndex(where: { abs($0.startSeconds - atTime) < 0.01 }),
               proj.scenes[idx].titleCard == nil {
                proj.scenes[idx].titleCard = CompositeTitleCard(title: proj.name)
            }
        }
        selectedSceneID = project.scene(at: atTime)?.id ?? project.scenes.last?.id
    }

    func selectScene(_ sceneID: String, seekToStart: Bool = false) {
        selectedSceneID = sceneID
        if seekToStart, let scene = project.scenes.first(where: { $0.id == sceneID }) {
            seek(to: scene.startSeconds)
        }
    }

    func updateSelectedScene(_ label: String, joining key: String? = nil, _ mutate: (inout CompositeScene) -> Void) {
        guard let targetID = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == targetID }) else { return }
        commitScenes(label, joining: key.map { "\($0).\(targetID)" }) { proj in
            guard proj.scenes.indices.contains(idx) else { return }
            mutate(&proj.scenes[idx])
        }
    }

    func deleteScene(id sceneID: String) {
        guard project.scenes.count > 1,
              let idx = project.scenes.firstIndex(where: { $0.id == sceneID }) else { return }
        commitScenes("Delete Scene") { proj in
            proj.scenes.remove(at: idx)
            if idx == 0, !proj.scenes.isEmpty {
                proj.scenes[0].startSeconds = 0
            }
        }
    }

    // MARK: - Title Cards

    func insertTitleCard(
        _ card: CompositeTitleCard,
        atStart: Bool,
        durationSeconds: Double,
        shiftTimeline: Bool
    ) {
        let time = atStart ? 0 : currentTime
        let clampedDuration = min(30, max(0.5, durationSeconds))
        let before = project
        commit("Insert Title Card") { proj in
            proj = proj.insertingTitleCard(
                card,
                at: time,
                durationSeconds: clampedDuration,
                transitionIn: .cut,
                shiftTimeline: shiftTimeline
            )
        }
        if project != before {
            emitAutomationStep(
                "Insert Title Card",
                change: .titleCard(
                    card,
                    atSeconds: time,
                    durationSeconds: clampedDuration,
                    shiftTimeline: shiftTimeline
                )
            )
        }
        selectedSceneID = project.scene(at: time)?.id ?? project.scenes.first?.id
        seek(to: time)
    }

    private static let titleCardEditKey = "titleCard"

    func updateSelectedTitleCard(_ mutate: (inout CompositeTitleCard) -> Void) {
        guard let scene = selectedScene, scene.layoutID == "title-card" || scene.titleCard != nil else { return }
        updateSelectedScene("Edit Title Card", joining: Self.titleCardEditKey) { scene in
            var card = scene.titleCard ?? CompositeTitleCard(title: self.project.name)
            mutate(&card)
            scene.titleCard = card
            if scene.name == nil || scene.name == "Title Card" || scene.name != card.title {
                scene.name = card.title.isEmpty ? "Title Card" : card.title
            }
        }
    }

    /// Typing one field of a title card on the picture.
    struct TitleTyping: Equatable, Identifiable {
        let id = UUID()
        let sceneID: String
        let slotID: String
        let field: CompositeTitleCardField
        /// Where the caret goes, in the project's pixels from the bottom left.
        let point: CGPoint
    }

    /// Where the selected title card's words are drawn, and the slot they are in, in the project's pixels from the
    /// bottom left. Nil when the picture isn't showing that card, or shows it mirrored.
    func titleCardOnPicture(slotID: String) -> (layout: CompositeTitleCardLayout, slot: CGRect)? {
        let canvas = project.output.canvasSize
        guard !isPlaying, let scene = selectedScene, let card = scene.titleCard, scene.id == activeSceneAtPlayhead?.id,
              let slot = activeEditableLayout.slots(for: Double(canvas.width), canvasHeight: Double(canvas.height))
                  .first(where: { $0.id == slotID }),
              slot.role == .card, !slot.isHidden, !slot.isMirrored else { return nil }
        let rect = CompositeLayout.resolveRect(
            slot.frame, shape: slot.shape, canvasWidth: Double(canvas.width), canvasHeight: Double(canvas.height),
            origin: .bottomLeft, snapToPixels: true)
        guard rect.width > 0, rect.height > 0 else { return nil }
        return (CompositeTitleCardLayout(card, size: rect.size, tokenContext: tokenContext), rect)
    }

    /// Starts typing the words drawn at `point`, or the title of a card with no words. False when there are none there.
    func typeOnTitleCard(slotID: String, at point: CGPoint) -> Bool {
        guard titleTyping == nil, let sceneID = selectedScene?.id,
              let (layout, slot) = titleCardOnPicture(slotID: slotID) else { return false }
        let isBlank = layout.lines.allSatisfy { $0.overlay.content.isEmpty }
        guard let field = layout.field(at: CGPoint(x: point.x - slot.minX, y: point.y - slot.minY))
            ?? (isBlank ? .title : nil) else { return false }
        lastJoinedEdit = nil
        titleTypingStart = selectedScene.flatMap(TitleCardTypingUndo.init).map { ($0, history, undoLabelStack, redoLabelStack) }
        titleTyping = TitleTyping(sceneID: sceneID, slotID: slotID, field: field, point: point)
        return true
    }

    /// Stores `content` in the field being typed, and draws `shown` in its place until the typing ends.
    func typeTitleWords(_ content: String, shown: String) {
        guard let titleTyping, selectedScene?.id == titleTyping.sceneID, let card = selectedScene?.titleCard else { return }
        typedTitleWords = shown
        if card[titleTyping.field] == content {
            replan()
        } else {
            updateSelectedTitleCard { $0[titleTyping.field] = content }
        }
    }

    func endTitleTyping() {
        guard let typing = titleTyping else { return }
        let start = titleTypingStart
        let typedLast = lastJoinedEdit?.key == Self.titleCardEditKey + ".\(typing.sceneID)"
        titleTyping = nil
        titleTypingStart = nil
        lastJoinedEdit = nil
        guard typedTitleWords != nil else { return }
        typedTitleWords = nil
        var changed = false
        if typedLast, let start, let untouched = start.undo.restored(in: project) {
            changed = untouched != project
            project = untouched
            history = start.history
            undoLabelStack = start.undoLabels
            redoLabelStack = start.redoLabels
            takeBackAutomationSteps()
            undoneSteps.removeAll()
            syncHistoryFlags()
        }
        replan(notifyPersistence: changed)
    }

    /// How long the selected title card shows, or nil when the selected scene isn't one.
    var selectedTitleCardSeconds: Double? {
        guard let scene = selectedScene, scene.titleCard != nil else { return nil }
        return project.shownSeconds(ofScene: scene.id) ?? max(0.5, duration - scene.startSeconds)
    }

    func setSelectedTitleCardSeconds(_ seconds: Double) {
        guard let scene = selectedScene, scene.titleCard != nil else { return }
        let before = project
        commit("Change Title Card Length", joining: "titleCardLength.\(scene.id)") { proj in
            proj = proj.settingTitleCardSeconds(seconds, sceneID: scene.id)
        }
        guard project != before else { return }
        emitAutomationStep("Change Title Card Length",
                           change: .titleCardLength(seconds: seconds, atSeconds: scene.startSeconds), id: recordedEditID)
    }

    // MARK: - Redo Marker Cut-Back

    func cutBackToRedoMarker(_ markerID: String? = nil) {
        guard !project.redoMarkers.isEmpty else { return }
        commit("Cut Back to Redo Marker") { proj in
            proj = proj.cuttingBackToRedoMarker(markerID)
        }
        passageMarkStart = nil
        seek(to: 0)
        notice = "Cut composition back to the redo marker."
    }

    // MARK: - Remove Passage

    var hasCuttableRecordings: Bool { project.hasCuttableRecordings }

    func markPassageStartDisabledReason() -> String? {
        guard hasCuttableRecordings, duration > 0 else { return "Add a recording first." }
        if isEditingRegions { return "Finish the regions first." }
        if isEditingFocusRegion { return "Finish the focus region first." }
        if isExporting { return "Wait until the export is finished." }
        return nil
    }

    func removePassageDisabledReason(at time: Double? = nil) -> String? {
        if let reason = markPassageStartDisabledReason() { return reason }
        guard let mark = passageMarkStart else { return "Mark the start of the passage first." }
        let playhead = time ?? currentTime
        guard abs(playhead - mark) >= 0.01 else { return "Move the playhead to the end of the passage." }
        return nil
    }

    func markPassageStart() {
        guard markPassageStartDisabledReason() == nil else { return }
        let clamped = min(max(0, currentTime), duration)
        passageMarkStart = clamped
        let message = "Marked passage start at \(LuttyTimeFormat.tenths(clamped)). Move the playhead and choose Remove Passage."
        onStatusNotice?(message)
        luttyAnnounce(message, group: "composite.passage")
    }

    func clearPassageMark() {
        guard passageMarkStart != nil else { return }
        passageMarkStart = nil
        let message = "Cleared the passage mark."
        onStatusNotice?(message)
        luttyAnnounce(message, group: "composite.passage")
    }

    func removeMarkedPassage() {
        guard removePassageDisabledReason() == nil, let mark = passageMarkStart else { return }
        pause()
        let start = min(mark, currentTime)
        let end = min(duration, max(mark, currentTime))
        guard end - start >= 0.01 else { return }
        let edits = sourceEditsProvider?(project.sources) ?? [:]
        do {
            let updated = try CompositePlanner.removing(
                [start..<end],
                from: project,
                sourceDurations: sourceDurations,
                sourceEdits: edits
            )
            commit("Remove Passage") { $0 = updated }
            emitAutomationStep(
                "Remove Passage",
                change: .removePassage(startSeconds: start, endSeconds: end),
                id: recordedEditID
            )
            passageMarkStart = nil
            seek(to: start)
            let removed = Self.removedDurationText(end - start)
            let message = "Removed \(removed) from every recording. ⌘Z brings it back."
            notice = message
            onStatusNotice?(message)
            luttyAnnounce(message, group: "composite.passage")
        } catch {
            let reason = FailureText.plainReason(for: error)
            notice = reason
            noticeSeverity = .warning
            onStatusNotice?(reason)
            luttyAnnounce(reason, urgent: true, group: "composite.passage")
        }
    }

    private static func removedDurationText(_ seconds: Double) -> String {
        String(format: "%.1f s", max(0.1, (seconds * 10).rounded() / 10))
    }

    // MARK: - Sources Management

    func presentAddSourcesPanel() {
        guard let urls = FileDialogService.chooseFiles(
            allowedContentTypes: [.movie, .image, .audio],
            allowsMultipleSelection: true,
            message: "Choose video, image, or audio files to add to Composite"
        ), !urls.isEmpty else { return }
        addSourceFiles(urls)
    }

    func addSourceFiles(_ urls: [URL], preferredRole: CompositeSourceRole? = nil) {
        let validURLs = urls.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        guard !validURLs.isEmpty else { return }

        var newSources: [CompositeSource] = []
        var existingIDs = Set(project.sources.map(\.id))
        var existingRoles = Set(project.sources.map(\.role))

        for url in validURLs {
            let standardized = url.standardizedFileURL
            let isStill = MediaFormats.isStill(standardized)
            let isVideo = MediaFormats.isVideo(standardized)
            let isAudioOnly = !isStill && !isVideo

            let role: CompositeSourceRole
            if let preferredRole {
                role = preferredRole
            } else if isStill {
                role = .background
            } else if isAudioOnly {
                role = existingRoles.contains(.voice) ? .music : .voice
            } else if !existingRoles.contains(.screen) {
                role = .screen
            } else if !existingRoles.contains(.camera) {
                role = .camera
            } else {
                role = .content
            }
            existingRoles.insert(role)

            let id = CompositeProject.uniqueSourceID(for: role, existing: existingIDs)
            existingIDs.insert(id)
            let label = standardized.deletingPathExtension().lastPathComponent
            newSources.append(CompositeSource(
                id: id,
                path: standardized.path,
                role: role,
                label: label,
                offsetSeconds: 0,
                durationSeconds: nil,
                isStillImage: isStill,
                hasAudio: isAudioOnly || isVideo
            ))
        }

        commit(newSources.count == 1 ? "Add Source" : "Add \(newSources.count) Sources") { proj in
            for src in newSources {
                proj = proj.addingSource(src)
            }
            if proj.scenes.isEmpty {
                proj.scenes = [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter")]
            }
        }
        selectedSourceID = newSources.last?.id
        probeAllSources()
    }

    /// Adds one media URL to Composite using `CompositeProject.inferSourceRole` when `preferredRole == nil`,
    /// optionally assigning it to a specific layout slot on the active scene in ONE undoable commit.
    @discardableResult
    func addSourceURL(
        _ url: URL,
        preferredRole: CompositeSourceRole? = nil,
        assignToSlotRole: CompositeSlotRole? = nil
    ) -> CompositeSource? {
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL, FileManager.default.fileExists(atPath: standardized.path) else {
            return nil
        }
        let isStill = MediaFormats.isStill(standardized)
        let isVideo = MediaFormats.isVideo(standardized)
        let isAudioOnly = !isStill && !isVideo

        let targetRole: CompositeSourceRole
        if let preferredRole {
            targetRole = preferredRole
        } else if let slotRole = assignToSlotRole {
            switch slotRole {
            case .camera:
                targetRole = .camera
            case .background:
                targetRole = .background
            case .focus, .secondary:
                targetRole = isStill ? .content : .screen
            case .card:
                targetRole = CompositeProject.inferSourceRole(for: standardized, existingSources: project.sources)
            }
        } else {
            targetRole = CompositeProject.inferSourceRole(for: standardized, existingSources: project.sources)
        }

        let targetSceneID = selectedScene?.id ?? project.scenes.first?.id
        var resultSource: CompositeSource?

        let commitLabel = assignToSlotRole != nil ? "Assign Source to Slot" : "Add Source"
        commit(commitLabel) { proj in
            let assignedSource: CompositeSource
            if (preferredRole != nil || assignToSlotRole != nil),
               let existingIdx = proj.sources.firstIndex(where: {
                   $0.region == nil && $0.resolvedURL(relativeTo: self.baseDirectory).standardizedFileURL == standardized
               }) {
                proj.sources[existingIdx].role = targetRole
                assignedSource = proj.sources[existingIdx]
            } else {
                let existingIDs = Set(proj.sources.map(\.id))
                let id = CompositeProject.uniqueSourceID(for: targetRole, existing: existingIDs)
                let label = standardized.deletingPathExtension().lastPathComponent
                let created = CompositeSource(
                    id: id,
                    path: standardized.path,
                    role: targetRole,
                    label: label,
                    offsetSeconds: 0,
                    durationSeconds: nil,
                    isStillImage: isStill,
                    hasAudio: isAudioOnly || isVideo
                )
                proj = proj.addingSource(created)
                assignedSource = created
            }
            if targetRole == .background {
                Self.promoteBackgroundSource(id: assignedSource.id, in: &proj)
            }
            resultSource = assignedSource

            if proj.scenes.isEmpty {
                proj.scenes = [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter")]
            }
            if let slotRole = assignToSlotRole {
                let sceneIdx = targetSceneID.flatMap { sid in proj.scenes.firstIndex(where: { $0.id == sid }) } ?? 0
                if proj.scenes.indices.contains(sceneIdx) {
                    switch slotRole {
                    case .camera:
                        proj.scenes[sceneIdx].cameraSourceID = assignedSource.id
                    case .focus:
                        proj.scenes[sceneIdx].focusSourceID = assignedSource.id
                    case .secondary:
                        proj.scenes[sceneIdx].secondarySourceID = assignedSource.id
                    case .background, .card:
                        break
                    }
                }
            }
        }

        if let resultSource {
            selectedSourceID = resultSource.id
            probeAllSources()
        }
        return resultSource
    }

    /// Adds one or more dropped media URLs in ONE undoable commit, assigning the first file to `assignFirstToSlotRole`
    /// when provided and inferring smart roles for any additional dropped files.
    func addSourceURLs(_ urls: [URL], assignFirstToSlotRole: CompositeSlotRole?) {
        let validURLs: [URL] = urls.compactMap { raw in
            let standardized = raw.standardizedFileURL
            var isDir: ObjCBool = false
            guard standardized.isFileURL,
                  FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDir),
                  !isDir.boolValue else { return nil }
            return standardized
        }
        guard !validURLs.isEmpty else { return }
        if validURLs.count == 1, let only = validURLs.first {
            addSourceURL(only, assignToSlotRole: assignFirstToSlotRole)
            return
        }

        let targetSceneID = selectedScene?.id ?? project.scenes.first?.id
        var lastSourceID: String?
        let label = assignFirstToSlotRole != nil ? "Assign Sources to Slot" : "Add \(validURLs.count) Sources"
        commit(label) { proj in
            for (index, standardized) in validURLs.enumerated() {
                let isStill = MediaFormats.isStill(standardized)
                let isVideo = MediaFormats.isVideo(standardized)
                let isAudioOnly = !isStill && !isVideo
                let slotRole = index == 0 ? assignFirstToSlotRole : nil

                let targetRole: CompositeSourceRole
                if let slotRole {
                    switch slotRole {
                    case .camera: targetRole = .camera
                    case .background: targetRole = .background
                    case .focus, .secondary: targetRole = isStill ? .content : .screen
                    case .card: targetRole = CompositeProject.inferSourceRole(for: standardized, existingSources: proj.sources)
                    }
                } else {
                    targetRole = CompositeProject.inferSourceRole(for: standardized, existingSources: proj.sources)
                }

                let assignedSource: CompositeSource
                if let existingIdx = proj.sources.firstIndex(where: {
                    $0.region == nil && $0.resolvedURL(relativeTo: self.baseDirectory).standardizedFileURL == standardized
                }) {
                    if slotRole != nil {
                        proj.sources[existingIdx].role = targetRole
                    }
                    assignedSource = proj.sources[existingIdx]
                } else {
                    let existingIDs = Set(proj.sources.map(\.id))
                    let id = CompositeProject.uniqueSourceID(for: targetRole, existing: existingIDs)
                    let name = standardized.deletingPathExtension().lastPathComponent
                    let created = CompositeSource(
                        id: id,
                        path: standardized.path,
                        role: targetRole,
                        label: name,
                        offsetSeconds: 0,
                        durationSeconds: nil,
                        isStillImage: isStill,
                        hasAudio: isAudioOnly || isVideo
                    )
                    proj = proj.addingSource(created)
                    assignedSource = created
                }

                if targetRole == .background {
                    Self.promoteBackgroundSource(id: assignedSource.id, in: &proj)
                }
                lastSourceID = assignedSource.id

                if proj.scenes.isEmpty {
                    proj.scenes = [CompositeScene(id: "scene-1", startSeconds: 0, layoutID: "presenter")]
                }
                if let slotRole {
                    let sceneIdx = targetSceneID.flatMap { sid in proj.scenes.firstIndex(where: { $0.id == sid }) } ?? 0
                    if proj.scenes.indices.contains(sceneIdx) {
                        switch slotRole {
                        case .camera: proj.scenes[sceneIdx].cameraSourceID = assignedSource.id
                        case .focus: proj.scenes[sceneIdx].focusSourceID = assignedSource.id
                        case .secondary: proj.scenes[sceneIdx].secondarySourceID = assignedSource.id
                        case .background, .card: break
                        }
                    }
                }
            }
        }
        if let lastSourceID {
            selectedSourceID = lastSourceID
            probeAllSources()
        }
    }

    /// Places `sourceID` ahead of any earlier `.background` source so `CompositePlanner` renders it immediately.
    private static func promoteBackgroundSource(id sourceID: String, in project: inout CompositeProject) {
        guard let currentIdx = project.sources.firstIndex(where: { $0.id == sourceID }),
              let firstBgIdx = project.sources.firstIndex(where: { $0.role == .background }),
              currentIdx > firstBgIdx else {
            return
        }
        let moved = project.sources.remove(at: currentIdx)
        project.sources.insert(moved, at: firstBgIdx)
    }

    /// Adds non-duplicate media URLs in ONE undoable commit using `CompositeProject.inferSourceRole`,
    /// optionally fitting the active scene to `CompositeProject.recommendedStarterLayoutID`.
    func addSourceFilesWithSmartRoles(_ urls: [URL], fitStarterLayout: Bool) {
        let validURLs = urls
            .map(\.standardizedFileURL)
            .filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        guard !validURLs.isEmpty else { return }

        let baseDir = baseDirectory
        let targetSceneID = selectedScene?.id ?? project.scenes.first?.id
        let preview = project.addingSmartSources(
            validURLs,
            baseDirectory: baseDir,
            fitStarterLayout: fitStarterLayout,
            targetSceneID: targetSceneID
        )
        guard !preview.addedSources.isEmpty else {
            if let first = validURLs.first, let existing = sources(matching: first).first {
                selectedSourceID = existing.id
            }
            return
        }

        let createdSources = preview.addedSources
        commit(createdSources.count == 1 ? "Add Source" : "Add \(createdSources.count) Sources") { proj in
            proj = proj.addingSmartSources(
                validURLs,
                baseDirectory: baseDir,
                fitStarterLayout: fitStarterLayout,
                targetSceneID: targetSceneID
            ).project
        }
        selectedSourceID = createdSources.last?.id
        for src in createdSources {
            suggestedRoleSourceIDs.insert(src.id)
        }
        probeAllSources()
    }

    func resolvedURL(for source: CompositeSource) -> URL {
        source.resolvedURL(relativeTo: baseDirectory).standardizedFileURL
    }

    func sources(matching url: URL) -> [CompositeSource] {
        let targetPath = url.standardizedFileURL.path
        return project.sources.filter { resolvedURL(for: $0).path == targetPath }
    }

    /// Full-word glossary role badge for `MediaSelector` tiles (`UX-246`):
    /// `Camera`, `Screen`, `Content`, `Background`, `Voice`, `Music`, or `Region`.
    func primaryRoleBadge(for url: URL) -> String? {
        guard let first = sources(matching: url).first else { return nil }
        if first.region != nil { return "Region" }
        return Self.roleTitle(first.role)
    }

    /// True if any source matching `url` currently has an unaccepted suggested role (`UX-248`).
    func hasSuggestedRole(for url: URL) -> Bool {
        sources(matching: url).contains { suggestedRoleSourceIDs.contains($0.id) }
    }

    /// Inferred role for an unadded media tile (`UX-246` Batch 2 hook for `MediaSelector` anchored role menu).
    func suggestedRoleForNewURL(_ url: URL) -> CompositeSourceRole {
        CompositeProject.inferSourceRole(for: url.standardizedFileURL, existingSources: project.sources)
    }

    /// Role choices ordered with the inferred role first and tagged `isSuggested = true` (`UX-246` Batch 2 hook).
    func orderedRolesForMenu(for url: URL) -> [(role: CompositeSourceRole, title: String, isSuggested: Bool)] {
        let inferred = suggestedRoleForNewURL(url)
        let ordered = [inferred] + CompositeSourceRole.allCases.filter { $0 != inferred }
        return ordered.map { ($0, Self.roleTitle($0), $0 == inferred) }
    }

    func removeSources(matching url: URL) {
        let matchingIDs = sources(matching: url).map(\.id)
        guard !matchingIDs.isEmpty else { return }
        let baseDir = baseDirectory
        commit(matchingIDs.count == 1 ? "Remove Source" : "Remove Sources") { proj in
            for id in matchingIDs {
                proj = proj.removingSourceRebalancingSingleRecordingAudio(id: id, baseDirectory: baseDir)
            }
        }
        for id in matchingIDs {
            suggestedRoleSourceIDs.remove(id)
            audioSyncOutcomes.removeValue(forKey: id)
            sourceWaveforms.removeValue(forKey: id)
        }
    }

    var focusedSourceURL: URL? {
        selectedSource.map { resolvedURL(for: $0) }
    }

    /// Re-fetches per-file Lutty edit overrides and invalidates Composite preview caches so grades or trims
    /// applied in Styles/Picture/Audio render live immediately upon returning to `Record › Composite`.
    func refreshSourceEditsAndInvalidateIfNeeded() {
        guard !project.sources.isEmpty else { return }
        replan(notifyPersistence: false)
        playback.invalidateSourceCaches()
    }

    // MARK: - Fix in Editor Round-Trip (UX-247)

    func requestFixSourceInEditor(source: CompositeSource, targetPage: Page = .looks) {
        let url = resolvedURL(for: source)
        activeEditorReturnContext = CompositeEditorReturnContext(
            sourceURL: url,
            sourceRoleTitle: source.region != nil ? "Region" : Self.roleTitle(source.role),
            projectName: project.name
        )
        pendingFixInEditorRequest = CompositeFixInEditorRequest(sourceURL: url, targetPage: targetPage)
    }

    func requestFixSlotSourceInEditor(slotRole: CompositeSlotRole, targetPage: Page = .looks) {
        let scene = selectedScene
        let source: CompositeSource? = {
            switch slotRole {
            case .camera:
                if let id = scene?.cameraSourceID, let found = project.source(forID: id) { return found }
                return project.sources.first(where: { $0.role == .camera })
            case .focus:
                if let id = scene?.focusSourceID, let found = project.source(forID: id) { return found }
                return project.sources.first(where: { $0.role == .screen }) ?? project.sources.first(where: { $0.role == .content })
            case .secondary:
                if let id = scene?.secondarySourceID, let found = project.source(forID: id) { return found }
                return project.sources.first(where: { $0.role == .content })
            case .background:
                return project.sources.first(where: { $0.role == .background })
            case .card:
                return nil
            }
        }()
        guard let source else { return }
        requestFixSourceInEditor(source: source, targetPage: targetPage)
    }

    func clearEditorReturnContext() {
        activeEditorReturnContext = nil
        pendingFixInEditorRequest = nil
    }

    // MARK: - Reviewed-Before-Committed Suggestions (UX-248)

    func isRoleSuggested(for sourceID: String) -> Bool {
        suggestedRoleSourceIDs.contains(sourceID)
    }

    func acceptSuggestedRole(for sourceID: String) {
        guard suggestedRoleSourceIDs.contains(sourceID),
              let source = project.source(forID: sourceID) else { return }
        suggestedRoleSourceIDs.remove(sourceID)
        let roleName = Self.roleTitle(source.role)
        commit("Accept Role · \(roleName)") { _ in }
    }

    func acceptAllSuggestedRoles() {
        let count = suggestedRoleSourceIDs.count
        guard count > 0 else { return }
        suggestedRoleSourceIDs.removeAll()
        commit(count == 1 ? "Accept 1 Suggested Role" : "Accept \(count) Suggested Roles") { _ in }
    }

    /// Updates a source's `offsetSeconds` live while dragging its waveform in `CompositeTimeline` without
    /// pushing an undo step per frame (`UX-248`).
    func previewSourceOffset(id sourceID: String, offsetSeconds: Double) {
        guard offsetSeconds.isFinite,
              let idx = project.sources.firstIndex(where: { $0.id == sourceID }) else { return }
        setCompareOriginal(false)
        if offsetDragBaselineProject == nil {
            offsetDragBaselineProject = project
        }
        let rounded = (offsetSeconds * 1000.0).rounded() / 1000.0
        guard abs(project.sources[idx].offsetSeconds - rounded) > 0.0004 else { return }
        project.sources[idx].offsetSeconds = rounded
        replan(notifyPersistence: false)
    }

    /// Escape during a waveform drag: the recording goes back to where it was.
    func cancelPreviewedSourceOffset() {
        guard let baseline = offsetDragBaselineProject else { return }
        offsetDragBaselineProject = nil
        project = baseline
        replan(notifyPersistence: false)
    }

    /// Commits a live waveform drag as ONE undoable step in `HistoryDocument.composite` (`UX-248`).
    func commitPreviewedSourceOffset(id sourceID: String) {
        guard let baseline = offsetDragBaselineProject else { return }
        offsetDragBaselineProject = nil
        guard project != baseline else { return }
        let current = project
        project = baseline
        commit("Nudge Source Offset") { proj in
            proj = current
        }
    }

    /// Runs cross-correlation audio sync against the primary audio source.
    /// Reports factual outcomes per source; never guesses or moves a source when no shared sound is found (`UX-248`).
    func runAudioSync() {
        audioSyncTask?.cancel()
        let audioSources = project.sources.filter { ($0.hasAudio || $0.role.isAudioOnly) && !$0.isStillImage && $0.region == nil }
        guard audioSources.count >= 2 else {
            notice = "Add at least two sources with audio to sync by sound."
            return
        }
        let refSource = audioSources.first(where: { $0.id == project.audio.primaryVoiceSourceID })
            ?? audioSources.first(where: { $0.role == .voice })
            ?? audioSources.first(where: { $0.role == .camera })
            ?? audioSources[0]
        let refURL = resolvedURL(for: refSource)
        let targets = audioSources.filter { $0.id != refSource.id }.map { (id: $0.id, url: resolvedURL(for: $0)) }
        isSyncingAudio = true

        audioSyncTask = Task { [weak self] in
            let computed: [String: CompositeAudioSyncOutcome] = await Task.detached(priority: .userInitiated) {
                let binsPerSecond = 20.0
                guard let refEnv = await Self.extractEnvelope(url: refURL, binsPerSecond: binsPerSecond),
                      refEnv.count >= 10 else {
                    var failed: [String: CompositeAudioSyncOutcome] = [:]
                    for target in targets { failed[target.id] = .noSharedSound }
                    return failed
                }
                var results: [String: CompositeAudioSyncOutcome] = [:]
                for target in targets {
                    guard let targetEnv = await Self.extractEnvelope(url: target.url, binsPerSecond: binsPerSecond),
                          targetEnv.count >= 10 else {
                        results[target.id] = .noSharedSound
                        continue
                    }
                    if let lagSeconds = Self.bestEnvelopeLagSeconds(
                        reference: refEnv,
                        candidate: targetEnv,
                        binsPerSecond: binsPerSecond,
                        maxLagSeconds: 15.0
                    ) {
                        results[target.id] = .synced(offsetSeconds: lagSeconds)
                    } else {
                        results[target.id] = .noSharedSound
                    }
                }
                return results
            }.value

            guard !Task.isCancelled, let self else { return }
            self.isSyncingAudio = false
            self.audioSyncOutcomes = computed

            let syncedOffsets: [(String, Double)] = computed.compactMap { id, outcome in
                if case let .synced(offset) = outcome { return (id, offset) }
                return nil
            }
            if !syncedOffsets.isEmpty {
                self.commit("Sync Sources by Sound") { proj in
                    for (id, offset) in syncedOffsets {
                        if let idx = proj.sources.firstIndex(where: { $0.id == id }) {
                            proj.sources[idx].offsetSeconds = (offset * 1000.0).rounded() / 1000.0
                        }
                    }
                }
                self.notice = "Synced \(syncedOffsets.count) \(syncedOffsets.count == 1 ? "source" : "sources") by sound."
            } else {
                self.notice = "Couldn’t sync — no shared sound found."
            }
        }
    }

    private nonisolated static func extractEnvelope(url: URL, binsPerSecond: Double) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let dur = try? await asset.load(.duration), dur.isNumeric, dur.seconds.isFinite, dur.seconds > 0.25 else {
            return nil
        }
        let bins = min(2400, max(20, Int((dur.seconds * binsPerSecond).rounded())))
        guard let wf = try? await AudioEditing.waveform(for: asset, bins: bins), !wf.left.isEmpty else {
            return nil
        }
        return wf.left
    }

    private nonisolated static func bestEnvelopeLagSeconds(
        reference: [Float],
        candidate: [Float],
        binsPerSecond: Double,
        maxLagSeconds: Double
    ) -> Double? {
        let maxLag = min(Int((maxLagSeconds * binsPerSecond).rounded()), min(reference.count, candidate.count) - 5)
        guard maxLag >= 0 else { return nil }
        let refMean = reference.reduce(0, +) / Float(reference.count)
        let candMean = candidate.reduce(0, +) / Float(candidate.count)
        let refCentered = reference.map { $0 - refMean }
        let candCentered = candidate.map { $0 - candMean }
        let refEnergy = refCentered.reduce(Float(0)) { $0 + $1 * $1 }
        let candEnergy = candCentered.reduce(Float(0)) { $0 + $1 * $1 }
        guard refEnergy > 1e-6, candEnergy > 1e-6 else { return nil }

        var bestScore: Float = -1
        var bestLag = 0
        for lag in (-maxLag)...maxLag {
            var dot: Float = 0
            var rSq: Float = 0
            var cSq: Float = 0
            var overlap = 0
            for i in 0..<candCentered.count {
                let rIdx = i + lag
                guard rIdx >= 0 && rIdx < refCentered.count else { continue }
                let rv = refCentered[rIdx]
                let cv = candCentered[i]
                dot += rv * cv
                rSq += rv * rv
                cSq += cv * cv
                overlap += 1
            }
            guard overlap >= 10, rSq > 1e-6, cSq > 1e-6 else { continue }
            let corr = dot / sqrt(rSq * cSq)
            if corr > bestScore {
                bestScore = corr
                bestLag = lag
            }
        }
        guard bestScore >= 0.30 else { return nil }
        return Double(bestLag) / binsPerSecond
    }

    /// Generates ephemeral suggested scene blocks without pushing an undo step (`UX-248`).
    func runSuggestScenes() {
        let total = max(duration, project.sources.compactMap(\.durationSeconds).max() ?? 0)
        guard total > 1.0 else {
            suggestedScenes = []
            notice = "Add video or audio sources before suggesting scenes."
            return
        }
        let hasCam = project.sources.contains { $0.role == .camera }
        let hasScreen = project.sources.contains { $0.role == .screen || $0.role == .content }

        var boundaries: [Double] = [0]
        for mark in project.marks where mark.timeSeconds > 0.5 && mark.timeSeconds < total - 0.5 {
            boundaries.append(mark.timeSeconds)
        }
        if boundaries.count < 2 {
            let segmentCount = min(7, max(2, Int((total / 8.0).rounded(.up))))
            let step = total / Double(segmentCount)
            for idx in 1..<segmentCount {
                boundaries.append(step * Double(idx))
            }
        }
        boundaries.sort()
        var deduped: [Double] = []
        for t in boundaries {
            if deduped.last == nil || (t - deduped.last!) >= 1.0 {
                deduped.append(t)
            }
        }

        let cycle: [(id: String, name: String, reason: String)] = {
            if hasCam && hasScreen {
                return [
                    ("presenter", "Presenter", "Camera + screen"),
                    ("screen", "Screen", "Focus on screen"),
                    ("side-by-side", "Side by Side", "Balanced view"),
                    ("camera", "Camera", "Speaker emphasis"),
                ]
            } else if hasScreen {
                return [("screen", "Screen", "Screen focus")]
            } else {
                return [("camera", "Camera", "Camera focus")]
            }
        }()

        var proposals: [CompositeSuggestedScene] = []
        for (idx, start) in deduped.enumerated() {
            let end = (idx + 1 < deduped.count) ? deduped[idx + 1] : total
            let chosen = cycle[idx % cycle.count]
            proposals.append(CompositeSuggestedScene(
                id: "suggested-scene-\(idx + 1)",
                startSeconds: start,
                endSeconds: end,
                layoutID: chosen.id,
                layoutName: chosen.name,
                reason: chosen.reason
            ))
        }
        suggestedScenes = proposals
    }

    func acceptSuggestedScene(id: String) {
        guard let item = suggestedScenes.first(where: { $0.id == id }) else { return }
        suggestedScenes.removeAll { $0.id == id }
        commitScenes("Accept Scene") { proj in
            let newScene = CompositeScene(
                id: "scene-\(UUID().uuidString.prefix(8))",
                name: item.layoutName,
                startSeconds: item.startSeconds,
                layoutID: item.layoutID
            )
            proj.scenes.removeAll { abs($0.startSeconds - item.startSeconds) < 0.2 }
            proj.scenes.append(newScene)
            proj.scenes.sort { $0.startSeconds < $1.startSeconds }
        }
    }

    func removeSuggestedScene(id: String) {
        suggestedScenes.removeAll { $0.id == id }
    }

    /// Commits all suggested scenes in ONE named undo step (`"Accept N Scenes"`; `UX-248`).
    func acceptAllSuggestedScenes() {
        let items = suggestedScenes
        guard !items.isEmpty else { return }
        suggestedScenes = []
        let label = items.count == 1 ? "Accept 1 Scene" : "Accept \(items.count) Scenes"
        commitScenes(label) { proj in
            proj.scenes = items.enumerated().map { idx, item in
                CompositeScene(
                    id: "scene-\(idx + 1)",
                    name: item.layoutName,
                    startSeconds: item.startSeconds,
                    layoutID: item.layoutID
                )
            }
        }
        selectedSceneID = project.scenes.first?.id
    }

    /// Clears all ephemeral suggested scenes without touching edit history (`UX-248`).
    func clearSuggestedScenes() {
        suggestedScenes = []
    }

    // MARK: - Direct Focus Region Drawing Mode (UX-249)

    var selectedSceneIndexNumber: Int {
        guard let id = selectedScene?.id,
              let idx = project.scenes.firstIndex(where: { $0.id == id }) else {
            return 1
        }
        return idx + 1
    }

    var focusRegionEnlargementFactor: Double {
        let w = max(0.05, focusRegionDraft.width)
        let h = max(0.05, focusRegionDraft.height)
        return max(1.0, max(1.0 / w, 1.0 / h))
    }

    var focusRegionIsSoft: Bool {
        focusRegionEnlargementFactor > 1.5
    }

    var focusRegionEnlargementReadout: String {
        let factor = focusRegionEnlargementFactor
        if factor > 1.5 {
            return String(format: "Enlarges %.1f× — may look soft", factor)
        }
        return String(format: "%.1f×", factor)
    }

    /// Normalized (`0...1`) frame of the Focus/Screen slot in the active scene's layout, or full canvas fallback.
    var focusSlotNormalizedFrame: CompositeRect {
        let slots = activeEditableLayout.slots(
            for: Double(max(2, project.output.width)),
            canvasHeight: Double(max(2, project.output.height))
        )
        if let focusSlot = slots.first(where: { $0.role == .focus && !$0.isHidden }) {
            return focusSlot.frame
        }
        return CompositeRect(x: 0, y: 0, width: 1, height: 1)
    }

    func enterFocusRegionEditing() {
        guard selectedScene != nil else { return }
        setCompareOriginal(false)
        pause()
        focusRegionOriginal = selectedScene?.focusRegion
        focusRegionDraft = selectedScene?.focusRegion ?? CompositeRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
        isEditingFocusRegion = true
        replan(notifyPersistence: false)
    }

    func applyFocusRegionPresetToDraft(_ preset: CompositeFocusRegionPreset) {
        focusRegionDraft = preset.rect ?? CompositeRect(x: 0, y: 0, width: 1, height: 1)
    }

    func applyFocusRegionDraft() {
        guard isEditingFocusRegion else { return }
        let draft = focusRegionDraft
        let isWhole = draft.x <= 0.005 && draft.y <= 0.005 && draft.width >= 0.99 && draft.height >= 0.99
        let finalRect: CompositeRect? = isWhole ? nil : draft
        let previousProject = project
        isEditingFocusRegion = false
        focusRegionOriginal = nil
        updateSelectedScene("Set Focus Region") { scene in
            scene.focusRegion = finalRect
        }
        // When `finalRect` matched the scene's existing focus region, `commit` returned early without
        // replanning; re-apply the scene's focus zoom to the Metal preview now that editing ended.
        if project == previousProject {
            replan(notifyPersistence: false)
        }
    }

    func cancelFocusRegionEditing() {
        guard isEditingFocusRegion else { return }
        isEditingFocusRegion = false
        focusRegionOriginal = nil
        replan(notifyPersistence: false)
    }

    private func loadSourceWaveformsIfNeeded() {
        let audioSources = project.sources.filter { ($0.hasAudio || $0.role.isAudioOnly) && !$0.isStillImage }
        let missing = audioSources.filter { sourceWaveforms[$0.id] == nil }
        guard !missing.isEmpty else { return }
        let pairs = missing.map { ($0.id, resolvedURL(for: $0)) }
        waveformLoadTask?.cancel()
        waveformLoadTask = Task { [weak self] in
            var loaded: [String: [Float]] = [:]
            for (id, url) in pairs {
                if Task.isCancelled { return }
                let asset = AVURLAsset(url: url)
                if let wf = try? await AudioEditing.waveform(for: asset, bins: 140), !wf.left.isEmpty {
                    loaded[id] = wf.left
                }
            }
            guard !Task.isCancelled, let self, !loaded.isEmpty else { return }
            for (id, samples) in loaded {
                self.sourceWaveforms[id] = samples
            }
        }
    }

    func removeSource(id sourceID: String) {
        let baseDir = baseDirectory
        commit("Remove Source") { proj in
            proj = proj.removingSourceRebalancingSingleRecordingAudio(id: sourceID, baseDirectory: baseDir)
        }
        suggestedRoleSourceIDs.remove(sourceID)
        audioSyncOutcomes.removeValue(forKey: sourceID)
        sourceWaveforms.removeValue(forKey: sourceID)
    }

    /// Uses `file` wherever the project uses `source`'s own file, which can't be found.
    /// Replacing a file resets all saved privacy checks, presenter confirmations and checked ranges for it.
    func replaceMissingFile(of source: CompositeSource, with file: URL) {
        let missing = resolvedURL(for: source).standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        let baseDir = baseDirectory
        commit("Find File") { proj in
            for index in proj.sources.indices
            where CompositeRegions.canonicalFilePath(proj.sources[index].path, relativeTo: baseDir) == missing {
                proj.sources[index].path = filePath
            }
            for index in proj.ignoreRegions.indices
            where CompositeRegions.canonicalFilePath(proj.ignoreRegions[index].sourcePath, relativeTo: baseDir) == missing {
                proj.ignoreRegions[index].sourcePath = filePath
            }
            for index in proj.regionStretches.indices
            where CompositeRegions.canonicalFilePath(proj.regionStretches[index].sourcePath, relativeTo: baseDir) == missing {
                proj.regionStretches[index].sourcePath = filePath
            }
            proj = CompositeRegions.resettingPrivacyChecks(
                in: proj,
                forSourcePaths: [missing, filePath],
                baseDirectory: baseDir
            )
        }
        sourceWaveforms = sourceWaveforms.filter { id, _ in
            project.sources.first { $0.id == id }.map { resolvedURL(for: $0).standardizedFileURL.path != filePath } ?? true
        }
        probeAllSources()
    }

    func setSourceRole(id sourceID: String, role: CompositeSourceRole) {
        guard let idx = project.sources.firstIndex(where: { $0.id == sourceID }) else { return }
        suggestedRoleSourceIDs.remove(sourceID)
        guard project.sources[idx].role != role else { return }
        let baseDir = baseDirectory
        commit("Change Source Role") { proj in
            guard let liveIdx = proj.sources.firstIndex(where: { $0.id == sourceID }) else { return }
            let src = proj.sources[liveIdx]
            if let region = src.region {
                if role == .screen || role == .camera || role == .content,
                   let converted = proj.convertingRegionRole(
                       sourceID: sourceID,
                       to: CompositeProject.regionRole(for: role),
                       baseDirectory: baseDir
                   ) {
                    proj = converted.project
                } else {
                    proj.sources[liveIdx].role = role
                    proj.sources[liveIdx].region?.confidence = 0
                    proj = proj.invalidatingStretchStates(
                        forSourcePath: src.path,
                        startSeconds: region.startSeconds,
                        endSeconds: region.endSeconds,
                        baseDirectory: baseDir
                    )
                    if role == .background {
                        Self.promoteBackgroundSource(id: sourceID, in: &proj)
                    }
                }
            } else {
                proj.sources[liveIdx].role = role
                if role == .background {
                    Self.promoteBackgroundSource(id: sourceID, in: &proj)
                }
            }
        }
    }

    func nudgeSourceOffset(id sourceID: String, deltaSeconds: Double) {
        guard let idx = project.sources.firstIndex(where: { $0.id == sourceID }),
              deltaSeconds.isFinite else { return }
        commit("Nudge Source Offset") { proj in
            let next = (proj.sources[idx].offsetSeconds + deltaSeconds)
            proj.sources[idx].offsetSeconds = (next * 1000.0).rounded() / 1000.0
        }
    }

    func resetSourceOffset(id sourceID: String) {
        guard let idx = project.sources.firstIndex(where: { $0.id == sourceID }),
              project.sources[idx].offsetSeconds != 0 else { return }
        commit("Reset Source Offset") { proj in
            proj.sources[idx].offsetSeconds = 0
        }
    }

    func setSourceInputProfile(id sourceID: String, profile: InputProfile?) {
        guard let idx = project.sources.firstIndex(where: { $0.id == sourceID }),
              project.sources[idx].inputProfile != profile else { return }
        commit("Change Input Profile") { proj in
            proj.sources[idx].inputProfile = profile
        }
    }

    // MARK: - Audio Settings

    func setPrimaryVoice(sourceID: String?) {
        guard project.audio.primaryVoiceSourceID != sourceID else { return }
        let before = project.audio
        commit("Set Primary Voice") { proj in
            proj.audio.primaryVoiceSourceID = sourceID
            if let sourceID {
                proj.audio.sourceMuted[sourceID] = false
            }
        }
        if project.audio != before { emitAutomationStep("Set Primary Voice", change: .audio(project.audio)) }
    }

    func setSourceAudioEnabled(id sourceID: String, enabled: Bool) {
        let label = enabled ? "Enable Source Audio" : "Mute Source Audio"
        let before = project.audio
        commit(label) { proj in
            proj.audio.sourceMuted[sourceID] = !enabled
            if let idx = proj.sources.firstIndex(where: { $0.id == sourceID }) {
                proj.sources[idx].audioMuted = !enabled
            }
            if enabled && (proj.audio.sourceLevels[sourceID] ?? 1.0) <= 0 {
                proj.audio.sourceLevels[sourceID] = 1.0
            }
        }
        if project.audio != before { emitAutomationStep(label, change: .audio(project.audio)) }
    }

    func setSourceAudioLevel(id sourceID: String, level: Double) {
        let clamped = min(2.0, max(0.0, level))
        let before = project.audio
        commit("Adjust Audio Level") { proj in
            proj.audio.sourceLevels[sourceID] = clamped
            if clamped > 0 {
                proj.audio.sourceMuted[sourceID] = false
            }
        }
        if project.audio != before { emitAutomationStep("Adjust Audio Level", change: .audio(project.audio)) }
    }

    func setMusicDuckDB(_ db: Double) {
        let clamped = min(0.0, max(-36.0, db))
        let before = project.audio
        commit("Adjust Music Ducking") { proj in
            proj.audio.musicDuckDB = clamped
        }
        if project.audio != before { emitAutomationStep("Adjust Music Ducking", change: .audio(project.audio)) }
    }

    func setFadeInSeconds(_ seconds: Double) {
        let clamped = min(10.0, max(0.0, seconds))
        let before = project.audio
        commit("Adjust Fade In") { proj in
            proj.audio.fadeInSeconds = clamped
        }
        if project.audio != before { emitAutomationStep("Adjust Fade In", change: .audio(project.audio)) }
    }

    func setFadeOutSeconds(_ seconds: Double) {
        let clamped = min(10.0, max(0.0, seconds))
        let before = project.audio
        commit("Adjust Fade Out") { proj in
            proj.audio.fadeOutSeconds = clamped
        }
        if project.audio != before { emitAutomationStep("Adjust Fade Out", change: .audio(project.audio)) }
    }

    func resetAudioSettings() {
        let defaults = CompositeAudioSettings()
        guard project.audio != defaults else { return }
        let before = project.audio
        commit("Reset Composite Audio") { proj in
            proj.audio = defaults
            for idx in proj.sources.indices {
                proj.sources[idx].audioMuted = false
            }
        }
        if project.audio != before { emitAutomationStep("Reset Composite Audio", change: .audio(project.audio)) }
    }

    func resetOutputSettings() {
        guard !isExporting else { return }
        let defaults = CompositeOutputSettings()
        guard project.output != defaults else { return }
        let before = project.output
        commit("Reset Composite Output") { proj in
            proj.output = defaults
        }
        if project.output != before { emitAutomationStep("Reset Composite Output", change: .output(project.output)) }
    }

    // MARK: - Output Settings

    func setCanvasPreset(_ preset: CompositeCanvasPreset) {
        let size = preset.size
        setCustomCanvasSize(width: size.width, height: size.height)
    }

    func setCustomCanvasSize(width: Int, height: Int) {
        guard width >= 2, height >= 2, width.isMultiple(of: 2), height.isMultiple(of: 2) else { return }
        guard project.output.width != width || project.output.height != height else { return }
        let before = project.output
        commit("Change Canvas Size") { proj in
            proj.output.width = width
            proj.output.height = height
        }
        if project.output != before { emitAutomationStep("Change Canvas Size", change: .output(project.output)) }
    }

    func setFrameRate(_ rate: FrameRate) {
        guard project.output.frameRate != rate else { return }
        let before = project.output
        commit("Change Frame Rate") { proj in
            proj.output.frameRate = rate
        }
        if project.output != before { emitAutomationStep("Change Frame Rate", change: .output(project.output)) }
    }

    /// Quietly synchronizes canvas dimensions and frame rate from `StreamWorkspace` without
    /// pushing undo history or emitting Automation steps.
    func syncOutputFromStream(width: Int, height: Int, frameRate: FrameRate) {
        guard width >= 2, height >= 2, width.isMultiple(of: 2), height.isMultiple(of: 2) else { return }
        let target = NotifiedOutputDimensions(width: width, height: height, frameRate: frameRate)
        lastNotifiedDimensionsAndRate = target
        guard project.output.width != width
            || project.output.height != height
            || project.output.frameRate != frameRate else {
            return
        }
        project.output.width = width
        project.output.height = height
        project.output.frameRate = frameRate
        replan(notifyPersistence: false)
    }

    func setFormatPreset(_ preset: CompositeFormatPreset) {
        let delivery = preset.delivery
        let before = project.output
        commit("Change Output Format") { proj in
            proj.output.container = delivery.container
            proj.output.codec = delivery.codec
            let isTenBit = delivery.codec == .hevc10 || delivery.codec == .proRes || delivery.codec == .proResHQ
            if !isTenBit && proj.output.dynamicRange == .hlg {
                proj.output.dynamicRange = .sdr
            }
            if delivery.container != .mov && proj.output.audioCodec == .pcm24 {
                proj.output.audioCodec = .aac
            }
        }
        if project.output != before { emitAutomationStep("Change Output Format", change: .output(project.output)) }
    }

    func setDynamicRange(_ range: DynamicRange) {
        guard project.output.dynamicRange != range else { return }
        let before = project.output
        commit("Change Dynamic Range") { proj in
            proj.output.dynamicRange = range
            let isTenBit = proj.output.codec == .hevc10 || proj.output.codec == .proRes || proj.output.codec == .proResHQ
            if range == .hlg && !isTenBit {
                proj.output.codec = .hevc10
                proj.output.container = .mp4
            }
        }
        if project.output != before { emitAutomationStep("Change Dynamic Range", change: .output(project.output)) }
    }

    func setEndPolicy(_ policy: SourceEndPolicy) {
        guard project.output.endPolicy != policy else { return }
        let before = project.output
        commit("Change End-of-Source Policy") { proj in
            proj.output.endPolicy = policy
        }
        if project.output != before { emitAutomationStep("Change End-of-Source Policy", change: .output(project.output)) }
    }

    func setHalfScalePreview(_ enabled: Bool) {
        guard project.output.halfScalePreview != enabled else { return }
        let before = project.output
        commit("Toggle Half-Scale Preview") { proj in
            proj.output.halfScalePreview = enabled
        }
        if project.output != before { emitAutomationStep("Toggle Half-Scale Preview", change: .output(project.output)) }
    }

    /// Replays a resolved Composite project from an Automation workflow as one undoable step without re-recording.
    func replay(_ updatedProject: CompositeProject, label: String) {
        isReplayingAutomation = true
        defer { isReplayingAutomation = false }
        commit(label) { $0 = updatedProject }
        passageMarkStart = nil
        if let firstLayout = project.scenes.first?.layoutID {
            onLayoutSynced?(firstLayout)
        }
        probeAllSources()
        notice = "Applied \(label)."
    }

    func emitAutomationStep(_ title: String, change: AutomationCompositeStep.Change, id: UUID = UUID()) {
        guard !isReplayingAutomation else { return }
        let step = AutomationCompositeStep(id: id, title: title, change: change)
        recordedSteps.removeAll { $0.step.id == id }
        recordedSteps.append((undoLabelStack.count, step))
        onAutomationStep?(step)
    }

    func setProjectName(_ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != project.name else { return }
        commit("Rename Composite") { proj in
            proj.name = trimmed
        }
    }

    // MARK: - Project JSON Import / Export

    func presentSaveProjectJSON() {
        guard let url = FileDialogService.chooseSaveURL(
            message: "Save this Composite project as JSON (compatible with lutty-cli composite).",
            defaultFileName: Self.sanitizedFileName(project.name) + ".composite.json",
            allowedContentTypes: [.json]
        ) else { return }
        do {
            try project.save(to: url)
            onSuccess?("save the project file")
            notice = "Saved project to \(url.lastPathComponent)."
        } catch {
            onFailure?(FailureText(doing: "save the project file", unaffected: "The project is still open.", error: error), false)
        }
    }

    func presentLoadProjectJSON() {
        guard let url = FileDialogService.chooseFile(
            allowedContentTypes: [.json],
            message: "Open a saved Composite project JSON file."
        ) else { return }
        do {
            let loaded = try CompositeProject.load(from: url)
            cancelRegionEditing()
            resetDraftReviewState()
            pause()
            annotationDragBaselineProject = nil
            loadedProjectDirectory = url.deletingLastPathComponent().standardizedFileURL
            commit("Open Composite Project") { $0 = loaded }
            passageMarkStart = nil
            selectedSceneID = loaded.scenes.first?.id
            selectedSourceID = loaded.sources.first?.id
            seek(to: 0)
            probeAllSources()
            onSuccess?("open the project file")
            notice = "Opened \(url.lastPathComponent)."
        } catch {
            onFailure?(FailureText(doing: "open the project file", unaffected: "This project is unchanged.", error: error), false)
        }
    }

    // MARK: - Offline Export (BackgroundJobs .composite)

    func presentExportVideoPanel() {
        guard !isExporting, let plan, plan.duration > .zero else { return }
        if let blocker = exportPrivacyBlocker {
            exportError = blocker.message
            return
        }
        let ext = project.output.container == .mov ? "mov" : "mp4"
        guard let url = FileDialogService.chooseSaveURL(
            message: "Export composed video using Lutty’s exact Composite renderer.",
            defaultFileName: Self.sanitizedFileName(project.name) + "." + ext,
            allowedContentTypes: project.output.container == .mov ? [.quickTimeMovie] : [.mpeg4Movie]
        ) else { return }
        exportVideo(to: url)
    }

    /// Runs offline export via `CompositeRender.export(...)` tracked in `BackgroundJobs` as `.composite`.
    func exportVideo(
        to destination: URL,
        planOverride: CompositePlan? = nil,
        titleOverride: String? = nil,
        baseDirectoryOverride: URL? = nil,
        includeChapters: Bool? = nil
    ) {
        guard !isExporting else { return }
        setCompareOriginal(false)
        guard let targetPlan = planOverride ?? plan, targetPlan.duration > .zero else {
            exportError = "Add a source or title card before exporting."
            return
        }
        let effectiveBase = baseDirectoryOverride ?? baseDirectory
        if let blocker = CompositeRegions.exportPrivacyBlocker(
            for: targetPlan,
            sourceDurations: effectiveSourceDurationSeconds,
            baseDirectory: effectiveBase
        ) {
            exportError = blocker.message
            return
        }

        let jobTitle = titleOverride ?? "Export \(targetPlan.project.name)"
        let edits = sourceEditsProvider?(targetPlan.project.sources) ?? [:]
        let context = tokenContext
        let writesChapters = includeChapters ?? includeChaptersProvider?() ?? true

        exportGeneration &+= 1
        let generation = exportGeneration
        isExporting = true
        exportProgress = 0
        exportError = nil
        retryLastExport = nil
        exportTime = ExportTimeEstimate()
        exportFileName = destination.lastPathComponent

        let jobID = jobs.start(jobTitle, kind: .composite, detail: "Preparing…")
        exportJobID = jobID

        let work = Task.detached(priority: .userInitiated) { [weak self, jobs] () -> Result<CompositionExportResult, Error> in
            do {
                let result = try await CompositeRender.export(
                    plan: targetPlan,
                    to: destination,
                    baseDirectory: effectiveBase,
                    sourceEdits: edits,
                    tokenContext: context,
                    includeChapters: writesChapters,
                    progress: { [weak self] fraction in
                        await MainActor.run {
                            jobs.updateFraction(
                                jobID,
                                fraction: fraction,
                                detail: "\(Int((fraction * 100).rounded()))%"
                            )
                            if let self, self.exportGeneration == generation,
                               abs(fraction - self.exportProgress) >= 0.005 || fraction >= 1.0 {
                                self.exportTime.record(fraction, at: ProcessInfo.processInfo.systemUptime)
                                self.exportProgress = fraction
                            }
                        }
                    }
                )
                return .success(result)
            } catch {
                return .failure(error)
            }
        }

        jobs.setCancellation(jobID) {
            work.cancel()
        }

        exportTask = Task { @MainActor [weak self] in
            let outcome = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, self.exportGeneration == generation else { return }
            self.isExporting = false
            self.exportTask = nil
            self.exportJobID = nil

            switch outcome {
            case .success(let result):
                let outputURL = result.destination.standardizedFileURL
                let byteSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                let canSave = PhotosWorkspace.canSave(outputURL)
                let attachment = ActivityAttachment(
                    byteSize: byteSize,
                    resultCount: 1,
                    canSaveToPhotos: canSave
                )
                let actions = ActivityRowActions(
                    onReveal: {
                        if FileManager.default.fileExists(atPath: outputURL.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                        }
                    },
                    onShare: {
                        let shareable = ShareButton.shareableOutputs(finished: true, outputs: [outputURL])
                        guard !shareable.isEmpty else { return }
                        ShareButton.present(urls: shareable)
                    },
                    onSaveToPhotos: canSave ? { [weak self] in
                        guard let self else { return }
                        self.photosSaver.save(
                            outputURL,
                            exportID: jobID,
                            albumName: LuttySettings.shared.photosDestinationAlbum,
                            jobs: self.jobs
                        )
                    } : nil,
                    onCopyPath: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(outputURL.path, forType: .string)
                    },
                    onDismiss: { [weak self] in
                        guard let self else { return }
                        if self.lastExportURL?.standardizedFileURL == outputURL {
                            self.dismissLastExportStatus()
                        }
                    }
                )
                let delivered = DeliveredFile(url: outputURL, record: result.delivery)
                self.exportProgress = 1.0
                self.lastExportDelivery = delivered
                self.lastCompletedExportJobID = jobID
                self.lastExportURL = outputURL
                self.onSuccess?("export the video")
                self.notice = nil
                self.jobs.finish(
                    jobID,
                    state: .completed,
                    detail: outputURL.lastPathComponent,
                    outputURL: outputURL,
                    attachment: attachment,
                    actions: actions,
                    deliveries: [delivered]
                )
            case .failure(let error):
                if error is CancellationError {
                    self.notice = nil
                    self.jobs.finish(
                        jobID,
                        state: .cancelled,
                        detail: "Cancelled",
                        attachment: ActivityAttachment(),
                        actions: ActivityRowActions(onDismiss: { [weak self] in self?.dismissLastExportStatus() })
                    )
                } else {
                    let failure = FailureText(doing: "export the video", unaffected: "Your project is unchanged.", error: error)
                    self.exportError = FailureText.plainReason(for: error)
                    let retryDestination = destination
                    let retryPlan = planOverride
                    let retryTitle = titleOverride
                    let retryBase = baseDirectoryOverride
                    let retryChapters = writesChapters
                    let retry: () -> Void = { [weak self] in
                        self?.exportVideo(
                            to: retryDestination,
                            planOverride: retryPlan,
                            titleOverride: retryTitle,
                            baseDirectoryOverride: retryBase,
                            includeChapters: retryChapters
                        )
                    }
                    self.retryLastExport = retry
                    self.jobs.fail(
                        jobID,
                        with: failure,
                        attachment: ActivityAttachment(canRetry: true),
                        actions: ActivityRowActions(
                            onRetry: retry,
                            onDismiss: { [weak self] in self?.dismissLastExportStatus() }
                        ),
                        namesReason: false
                    )
                    if self.showsExportResult?() != true { self.onFailure?(failure, true) }
                }
            }
        }
    }

    func cancelExport() {
        if let exportJobID {
            jobs.cancel(exportJobID)
        }
        exportTask?.cancel()
    }

    func revealLastExport() {
        guard let url = lastExportURL, FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Planning & Probing

    func replan(notifyPersistence: Bool = false) {
        let edits = sourceEditsProvider?(project.sources) ?? [:]
        var planProject = project
        videoTimingMismatchWarning = CompositePlanner.videoTimingMismatchWarning(
            for: planProject,
            sourceDurations: sourceDurations,
            sourceEdits: edits
        )
        // While Focus Region drawing mode is active, display the whole source in the slot so the user
        // can draw/resize the focus rectangle directly over the full frame (UX-249).
        if isEditingFocusRegion, let selectedID = selectedScene?.id,
           let idx = planProject.scenes.firstIndex(where: { $0.id == selectedID }) {
            planProject.scenes[idx].focusRegion = nil
        }
        // A half-typed token stays as typed until the typing ends.
        if let titleTyping, let typedTitleWords,
           let idx = planProject.scenes.firstIndex(where: { $0.id == titleTyping.sceneID }) {
            planProject.scenes[idx].titleCard?[titleTyping.field] = typedTitleWords
        }
        let speechKey = desiredSpeechAnalysisKey(for: planProject, edits: edits)
        if speechKey != primaryVoiceSpeechKey {
            speechActivityTask?.cancel()
            primaryVoiceSpeechKey = speechKey
            primaryVoiceSpeechRanges = [:]
            playback.isMeasuringSpeech = speechKey != nil
            if let speechKey {
                let projectSnapshot = planProject
                let durationsSnapshot = sourceDurations
                let editsSnapshot = edits
                let baseSnapshot = baseDirectory
                speechActivityTask = Task { [weak self] in
                    let result: CompositeAnalysis.PrimaryVoiceSpeechResult
                    do {
                        result = try await CompositeAnalysis.measurePrimaryVoiceSpeech(
                            for: projectSnapshot,
                            sourceDurations: durationsSnapshot,
                            sourceEdits: editsSnapshot,
                            baseDirectory: baseSnapshot
                        )
                    } catch is CancellationError {
                        return
                    } catch {
                        result = .failed
                    }
                    guard !Task.isCancelled, let self, self.primaryVoiceSpeechKey == speechKey else { return }
                    self.playback.isMeasuringSpeech = false
                    switch result {
                    case .measured(let measured):
                        guard !measured.isEmpty else { return }
                        self.primaryVoiceSpeechRanges = measured
                        self.replan(notifyPersistence: false)
                    case .failed:
                        // Clear the key and stale ranges so a later change tries again,
                        // without calling replan() here (which would retry in a loop).
                        self.primaryVoiceSpeechKey = nil
                        self.primaryVoiceSpeechRanges = [:]
                    }
                }
            }
        }
        do {
            let compiled = try CompositePlanner.plan(
                planProject,
                sourceDurations: sourceDurations,
                sourceEdits: edits,
                speechRanges: primaryVoiceSpeechRanges
            )
            // A mark placed before the video changed length may not be where the person put it.
            if passageMarkStart != nil, compiled.duration != plan?.duration { passageMarkStart = nil }
            plan = compiled
            planError = nil
            let playbackPlan = effectivePlaybackPlan(
                for: compiled, sourceEdits: edits, speechRanges: primaryVoiceSpeechRanges
            )
            playback.update(
                plan: playbackPlan,
                sourceEdits: edits,
                baseDirectory: baseDirectory,
                tokenContext: tokenContext
            )
        } catch {
            plan = nil
            planError = FailureText.plainReason(for: error)
            playback.update(plan: nil)
        }
        let currentDimensionsAndRate = NotifiedOutputDimensions(
            width: project.output.width,
            height: project.output.height,
            frameRate: project.output.frameRate
        )
        if lastNotifiedDimensionsAndRate != currentDimensionsAndRate {
            lastNotifiedDimensionsAndRate = currentDimensionsAndRate
            onOutputChanged?(project.output)
        }
        refreshPrivacyState()
        if notifyPersistence {
            onProjectChanged?(project)
        }
    }

    private func refreshPrivacyState() {
        let durations = effectiveSourceDurationSeconds
        let base = baseDirectory
        let issues = CompositeRegions.privacyIssues(
            in: project,
            sourceDurations: durations,
            baseDirectory: base
        )
        let blocker = CompositeRegions.exportPrivacyBlocker(
            for: project,
            sourceDurations: durations,
            baseDirectory: base,
            precomputedIssues: issues
        )
        if privacyIssues != issues {
            privacyIssues = issues
        }
        if exportPrivacyBlocker != blocker {
            exportPrivacyBlocker = blocker
        }
    }

    private func desiredSpeechAnalysisKey(
        for project: CompositeProject,
        edits: [String: CompositeSourceEditOverrides]
    ) -> SpeechAnalysisKey? {
        guard CompositePlanner.hasDuckableMusic(in: project),
              let primaryVoiceID = CompositePlanner.resolvePrimaryVoiceID(in: project),
              let source = project.source(forID: primaryVoiceID),
              !source.isStillImage else {
            return nil
        }
        let url = resolvedURL(for: source)
        let durationSeconds = sourceDurations[primaryVoiceID]?.seconds ?? source.durationSeconds
        return SpeechAnalysisKey(
            primaryVoiceID: primaryVoiceID,
            urlPath: url.path,
            fingerprint: SourceFingerprint(url),
            trimStartSeconds: source.trimStartSeconds,
            trimEndSeconds: source.trimEndSeconds,
            removedRanges: source.removedRanges,
            durationSeconds: durationSeconds,
            timeMap: edits[primaryVoiceID]?.timeMap
        )
    }

    func probeAllSources() {
        probeTask?.cancel()
        let snapshot = project
        let base = baseDirectory
        guard !snapshot.sources.isEmpty else {
            sourceDurations = [:]
            replan(notifyPersistence: false)
            return
        }
        isProbingSources = true
        probeTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                await CompositeRender.probeSourceMetadataResilient(for: snapshot, baseDirectory: base)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.isProbingSources = false
            let probed = result.probes
            var durations = self.sourceDurations
            var sizes = self.sourceSizes
            var projectChanged = false
            var updated = self.project
            for idx in updated.sources.indices {
                let id = updated.sources[idx].id
                guard let info = probed[id] else { continue }
                if let naturalSize = info.naturalSize, naturalSize.width > 0, naturalSize.height > 0 {
                    sizes[id] = naturalSize
                }
                if let dur = info.duration, dur.isNumeric, dur > .zero {
                    durations[id] = dur
                    if updated.sources[idx].durationSeconds == nil {
                        updated.sources[idx].durationSeconds = dur.seconds
                        projectChanged = true
                    }
                }
                if updated.sources[idx].isStillImage != info.isStillImage {
                    updated.sources[idx].isStillImage = info.isStillImage
                    projectChanged = true
                }
                if updated.sources[idx].hasAudio != info.hasAudio {
                    updated.sources[idx].hasAudio = info.hasAudio
                    projectChanged = true
                }
            }
            if result.failures.isEmpty {
                self.onSuccess?("read some sources")
            } else {
                let names = result.failures.map(\.sourceID).joined(separator: ", ")
                self.onFailure?(FailureText(doing: "read some sources", unaffected: "The other sources still play.",
                                            reason: "Check these files: \(names)."), false)
            }
            self.sourceDurations = durations
            self.sourceSizes = sizes
            if projectChanged {
                self.project = updated
            }
            self.replan(notifyPersistence: false)
            if projectChanged { self.onSourceFactsRead?(self.project) }
            self.loadSourceWaveformsIfNeeded()
        }
    }

    // MARK: - Single-Recording Regions (Plan 81)

    var activeDraftStretch: CompositeRegionStretch? {
        guard regionDraftStretches.indices.contains(selectedStretchIndex) else {
            return regionDraftStretches.first
        }
        return regionDraftStretches[selectedStretchIndex]
    }

    var hasSingleRecordingRegions: Bool {
        project.sources.contains(where: { $0.region != nil }) || !project.ignoreRegions.isEmpty
    }

    var primarySingleRecordingURL: URL? {
        if let regionDraftRecordingURL {
            return regionDraftRecordingURL
        }
        if let regional = project.sources.first(where: { $0.region != nil }) {
            return regional.resolvedURL(relativeTo: baseDirectory)
        }
        if let video = project.sources.first(where: { $0.role.isVisual && !$0.isStillImage }) {
            return video.resolvedURL(relativeTo: baseDirectory)
        }
        return nil
    }

    /// Natural sizes dictionary combining probed `sourceSizes` and the active draft recording size.
    private var effectiveNaturalSizes: [String: CGSize] {
        var sizes = sourceSizes
        for source in project.sources {
            if let s = sourceSizes[source.id], s.width > 0, s.height > 0 {
                sizes[source.path] = s
                sizes[source.resolvedURL(relativeTo: baseDirectory).path] = s
            }
        }
        if let draftURL = regionDraftRecordingURL,
           regionDraftNaturalSize.width > 0, regionDraftNaturalSize.height > 0 {
            sizes[draftURL.path] = regionDraftNaturalSize
            for source in project.sources where source.resolvedURL(relativeTo: baseDirectory) == draftURL {
                if sizes[source.id] == nil {
                    sizes[source.id] = regionDraftNaturalSize
                }
            }
        }
        return sizes
    }

    var resolutionWarnings: [CompositeRegionResolutionWarning] {
        guard let plan else { return [] }
        return CompositeRegions.resolutionWarnings(
            for: plan,
            sourceNaturalSizes: effectiveNaturalSizes
        )
    }

    func resolutionWarning(for sourceID: String) -> CompositeRegionResolutionWarning? {
        resolutionWarnings
            .filter { $0.sourceID == sourceID }
            .max(by: { $0.scaleFactor < $1.scaleFactor })
    }

    func pixelSize(for source: CompositeSource) -> CompositePixelSize? {
        guard let region = source.region else { return nil }
        let sizes = effectiveNaturalSizes
        guard let natural = sizes[source.id]
            ?? sizes[source.path]
            ?? sizes[source.resolvedURL(relativeTo: baseDirectory).path],
              natural.width > 0, natural.height > 0 else {
            return nil
        }
        return CompositePixelSize(
            width: max(1, Int((region.rect.width * Double(natural.width)).rounded())),
            height: max(1, Int((region.rect.height * Double(natural.height)).rounded()))
        )
    }

    /// Estimates worst-case enlargement factor for a draft region if displayed full-frame on the current output canvas.
    func draftResolutionScale(for region: CompositeDetectedRegion) -> Double? {
        guard region.role != .ignore else { return nil }
        let pxW = region.pixelSize.width > 0
            ? Double(region.pixelSize.width)
            : max(1.0, region.rect.width * Double(regionDraftNaturalSize.width))
        let pxH = region.pixelSize.height > 0
            ? Double(region.pixelSize.height)
            : max(1.0, region.rect.height * Double(regionDraftNaturalSize.height))
        guard pxW > 0, pxH > 0 else { return nil }
        let targetW = Double(max(2, project.output.width))
        let targetH = Double(max(2, project.output.height))
        // Screen/content fit into the main panel; camera typically fills a 28% circle/panel unless full-frame.
        if region.role == .camera {
            let panelW = targetW * 0.28
            let panelH = targetH * 0.28
            let scale = max(panelW / pxW, panelH / pxH)
            return scale > 1.5 ? scale : nil
        }
        let scale = min(targetW / pxW, targetH / pxH)
        return scale > 1.5 ? scale : nil
    }

    var effectiveSourceDurationSeconds: [String: Double] {
        var durations = CompositeRegions.durationSecondsMap(
            from: sourceDurations,
            project: project,
            baseDirectory: baseDirectory
        )
        if let draftURL = regionDraftRecordingURL, regionDraftDuration > 0 {
            durations[draftURL.path] = max(durations[draftURL.path] ?? 0, regionDraftDuration)
        }
        return durations
    }

    /// Reference source for mapping between source-native seconds and master-timeline seconds.
    private func referenceSourceForRecording(sourcePath: String? = nil) -> CompositeSource? {
        let base = baseDirectory
        if let sourcePath {
            let canon = CompositeRegions.canonicalFilePath(sourcePath, relativeTo: base)
            if let match = project.sources.first(where: {
                CompositeRegions.canonicalFilePath($0.path, relativeTo: base) == canon
            }) {
                return match
            }
        }
        if let primary = primarySingleRecordingURL?.standardizedFileURL.path,
           let match = project.sources.first(where: {
               CompositeRegions.canonicalFilePath($0.path, relativeTo: base) == primary
           }) {
            return match
        }
        return project.sources.first(where: { $0.region != nil })
            ?? project.sources.first(where: { $0.role.isVisual && !$0.isStillImage })
    }

    /// Converts a master-timeline playhead position to native recording seconds for single-recording actions.
    func nativeSecondsForSingleRecording(atMasterSeconds masterSeconds: Double, sourcePath: String? = nil) -> Double {
        guard let ref = referenceSourceForRecording(sourcePath: sourcePath) else {
            return max(0, masterSeconds)
        }
        return max(0, CompositeProject.nativeTime(for: ref, atMasterSeconds: masterSeconds))
    }

    /// Converts a native recording timestamp to master-timeline seconds for seeking.
    func masterSecondsForSingleRecording(atNativeSeconds nativeSeconds: Double, sourcePath: String? = nil) -> Double {
        guard let ref = referenceSourceForRecording(sourcePath: sourcePath) else {
            return max(0, nativeSeconds)
        }
        return max(0, CompositeProject.masterTime(for: ref, atNativeSeconds: nativeSeconds))
    }

    /// Marks one privacy check item as reviewed (`keepCovered` or `showScreen`) in one Undo step + Automation step.
    func reviewPrivacyIssue(_ issue: CompositePrivacyIssue, action: CompositePrivacyReviewAction) {
        let baseDir = baseDirectory
        let durations = effectiveSourceDurationSeconds
        let title: String
        let answer: CompositePrivacyRowAnswer
        switch action {
        case .keepCovered:
            title = "Keep Section Covered"
            answer = .keepCovered
        case .showScreen:
            title = "Show Screen in Section"
            answer = .showScreen
        case .keepAllCovered:
            title = "Keep All Covered"
            answer = .keepAllCovered
        }
        let before = project
        commit(title) { proj in
            proj = proj.answeringPrivacyIssue(
                issue,
                with: answer,
                sourceDurations: durations,
                baseDirectory: baseDir
            )
        }
        if project != before {
            let recURL = issue.sourcePath.map { CompositeSource.resolveFilePath($0, relativeTo: baseDir) }
            emitCommittedRegionsAutomationStep(title, recordingURL: recURL)
        }
    }

    /// Confirms a camera in a privacy check row as "This Is Me" and keeps any flanking gap stretches inside the
    /// row's time range covered, all in one Undo step + Automation step.
    /// `showingScreen` also shows the screen found in the row.
    func confirmPrivacyIssueCamera(sourceID: String, issue: CompositePrivacyIssue, showingScreen: Bool = false) {
        let title = showingScreen ? "Show Screen and Me" : "Confirm This Is Me"
        let baseDir = baseDirectory
        let durations = effectiveSourceDurationSeconds
        let before = project
        commit(title) { proj in
            proj = proj.answeringPrivacyIssue(
                issue,
                with: showingScreen ? .showScreenAndCamera(sourceID: sourceID) : .confirmCamera(sourceID: sourceID),
                sourceDurations: durations,
                baseDirectory: baseDir
            )
        }
        if project != before {
            let recURL = issue.sourcePath.map { CompositeSource.resolveFilePath($0, relativeTo: baseDir) }
            emitCommittedRegionsAutomationStep(title, recordingURL: recURL)
        }
    }

    /// Marks every unchecked stretch and unchecked time range as kept covered in one Undo step + Automation step.
    /// Never shows anything new.
    func keepAllPrivacyIssuesCovered() {
        let baseDir = baseDirectory
        let durations = effectiveSourceDurationSeconds
        let before = project
        commit("Keep All Covered") { proj in
            proj = CompositeRegions.applyingPrivacyReview(
                .keepAllCovered,
                to: proj,
                sourceDurations: durations,
                baseDirectory: baseDir
            )
        }
        if project != before {
            emitCommittedRegionsAutomationStep("Keep All Covered")
        }
    }

    /// Re-runs region detection for an unchecked or unanalysed recording listed in the privacy check.
    func lookAgainForPrivacyIssue(_ issue: CompositePrivacyIssue) {
        let baseDir = baseDirectory
        if let path = issue.sourcePath {
            let url = CompositeSource.resolveFilePath(path, relativeTo: baseDir).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                if primarySingleRecordingURL?.standardizedFileURL.path == url.path {
                    redetectRegions()
                } else {
                    newFromSingleRecording(url: url)
                }
                return
            }
        }
        redetectRegions()
    }

    var regionsSectionBadgeCount: Int {
        resolutionWarnings.count + privacyIssues.count
    }

    func goToPrivacyIssue(_ issue: CompositePrivacyIssue) {
        let nativeTarget = max(0, issue.startSeconds)
        let masterTarget = masterSecondsForSingleRecording(atNativeSeconds: nativeTarget, sourcePath: issue.sourcePath)
        seek(to: masterTarget)
        if isEditingRegions {
            if let idx = regionDraftStretches.firstIndex(where: { nativeTarget >= $0.startSeconds - 1e-4 && nativeTarget < $0.endSeconds + 1e-4 }) {
                selectedStretchIndex = idx
                selectedRegionID = regionDraftStretches[idx].regions.first?.id
            }
            if let url = regionDraftRecordingURL {
                loadDraftFramePreview(for: url, at: nativeTarget)
            }
        }
    }

    func presentNewFromSingleRecordingPanel() {
        guard let url = FileDialogService.chooseFile(
            allowedContentTypes: [.movie],
            message: "Choose a pre-composited recording (e.g. Zoom, Teams, Meet, or screen+webcam video)"
        ) else { return }
        newFromSingleRecording(url: url)
    }

    /// Opens a single pre-composited recording, enters the interactive Regions editor, and runs
    /// `CompositeAnalysis.detectRegions` with live progress updates.
    func newFromSingleRecording(url: URL) {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            regionDetectionError = "Recording file not found: \(standardized.lastPathComponent)"
            return
        }
        pause()
        regionDetectionTask?.cancel()
        regionFrameTask?.cancel()

        regionDraftRecordingURL = standardized
        regionDraftStretches = []
        selectedStretchIndex = 0
        selectedRegionID = nil
        regionDraftFrameImage = nil
        regionDraftSilenceTrim = nil
        regionDraftCheckedRanges = []
        regionDetectionError = nil
        regionDetectionProgress = 0
        isEditingRegions = true

        LuttySectionRegistry.open("record.composite.regions")
        loadDraftFramePreview(for: standardized, at: 0.5)
        runRegionDetection(for: standardized)
    }

    /// Re-opens the interactive Regions canvas editor populated from the current project's committed regions.
    func beginEditingExistingRegions() {
        guard let url = primarySingleRecordingURL else {
            presentNewFromSingleRecordingPanel()
            return
        }
        pause()
        cancelRegionDetection()
        regionFrameGeneration &+= 1
        regionFrameTask?.cancel()
        regionFrameTask = nil

        let reconstructed = reconstructStretchesFromProject(for: url)
        regionDraftRecordingURL = url
        regionDraftNaturalSize = effectiveNaturalSizes[url.path] ?? CGSize(width: 1920, height: 1080)
        regionDraftDuration = reconstructed.duration
        regionDraftHasAudio = reconstructed.hasAudio
        regionDraftStretches = reconstructed.stretches
        let canonical = url.standardizedFileURL.path
        regionDraftCheckedRanges = project.checkedRanges?.first(where: {
            $0.sourcePath == url.path
                || CompositeRegions.canonicalFilePath($0.sourcePath, relativeTo: baseDirectory) == canonical
        })?.ranges
        selectedStretchIndex = 0
        selectedRegionID = reconstructed.stretches.first?.regions.first?.id
        regionDetectionError = nil
        isEditingRegions = true

        LuttySectionRegistry.open("record.composite.regions")
        let midpoint = activeStretchMidpointSeconds()
        loadDraftFramePreview(for: url, at: midpoint)
    }

    func redetectRegions() {
        guard let url = primarySingleRecordingURL else {
            presentNewFromSingleRecordingPanel()
            return
        }
        pause()
        regionDraftRecordingURL = url
        regionDraftCheckedRanges = []
        isEditingRegions = true
        regionDetectionError = nil
        LuttySectionRegistry.open("record.composite.regions")
        runRegionDetection(for: url)
    }

    func cancelRegionDetection() {
        regionDetectionGeneration &+= 1
        regionDetectionTask?.cancel()
        regionDetectionTask = nil
        isDetectingRegions = false
        regionDetectionProgress = 0
    }

    func cancelRegionEditing() {
        regionDetectionGeneration &+= 1
        regionFrameGeneration &+= 1
        regionDetectionTask?.cancel()
        regionDetectionTask = nil
        regionFrameTask?.cancel()
        regionFrameTask = nil
        isDetectingRegions = false
        regionDetectionProgress = 0
        regionDetectionError = nil
        isEditingRegions = false
    }

    func selectRegionStretch(index: Int) {
        guard regionDraftStretches.indices.contains(index) else { return }
        selectedStretchIndex = index
        let regions = regionDraftStretches[index].regions
        if let selectedRegionID, regions.contains(where: { $0.id == selectedRegionID }) {
            // Keep matching selection across stretches.
        } else {
            selectedRegionID = regions.first?.id
        }
        if let url = regionDraftRecordingURL {
            loadDraftFramePreview(for: url, at: activeStretchMidpointSeconds())
        }
    }

    func addDraftRegion(
        rect: CompositeRect,
        role: CompositeRegionRole = .camera,
        label: String? = nil
    ) {
        let clamped = Self.clampedDraftRect(rect)
        ensureAtLeastOneDraftStretch()

        let existingIDs = Set(regionDraftStretches.flatMap { $0.regions.map(\.id) })
        let basePrefix = role.rawValue
        var counter = 1
        while existingIDs.contains("\(basePrefix)-\(counter)") {
            counter += 1
        }
        let newID = "\(basePrefix)-\(counter)"

        let resolvedLabel: String = {
            if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                return label
            }
            switch role {
            case .screen: return counter == 1 ? "Screen" : "Screen \(counter)"
            case .camera: return "Camera \(counter)"
            case .content: return counter == 1 ? "Content" : "Content \(counter)"
            case .ignore: return "Ignore \(counter)"
            }
        }()

        let pxSize = Self.pixelSize(for: clamped, frameSize: regionDraftNaturalSize)
        let targetIndices: [Int] = regionApplyScope == .wholeRecording
            ? Array(regionDraftStretches.indices)
            : [min(max(0, selectedStretchIndex), regionDraftStretches.count - 1)]

        for idx in targetIndices {
            let region = CompositeDetectedRegion(
                id: newID,
                role: role,
                rect: clamped,
                pixelSize: pxSize,
                confidence: 1.0,
                label: resolvedLabel,
                isPresenter: false
            )
            if regionDraftStretches[idx].isUnsure && role != .ignore {
                regionDraftStretches[idx].isUnsure = false
            }
            regionDraftStretches[idx].review = .notChecked
            regionDraftStretches[idx].confirmedCameraID = nil
            regionDraftStretches[idx].shownScreenID = nil
            regionDraftStretches[idx].regions.append(region)
        }
        selectedRegionID = newID
    }

    /// Strips a leading stretch prefix (`s<digits>-`, e.g. `s1-camera-1` -> `camera-1`).
    static func unprefixedRegionID(_ id: String) -> String {
        guard id.hasPrefix("s") else { return id }
        let rest = id.dropFirst()
        guard let dashIdx = rest.firstIndex(of: "-"), dashIdx > rest.startIndex else { return id }
        let digits = rest[rest.startIndex..<dashIdx]
        guard digits.allSatisfy(\.isNumber) else { return id }
        let suffix = rest[rest.index(after: dashIdx)...]
        return suffix.isEmpty ? id : String(suffix)
    }

    private func matchingRegionIndex(
        in stretch: CompositeRegionStretch,
        for targetID: String,
        referenceRegion: CompositeDetectedRegion?
    ) -> Int? {
        if let exact = stretch.regions.firstIndex(where: { $0.id == targetID }) {
            return exact
        }
        let baseID = Self.unprefixedRegionID(targetID)
        if let byBase = stretch.regions.firstIndex(where: { Self.unprefixedRegionID($0.id) == baseID }) {
            return byBase
        }
        guard let ref = referenceRegion else { return nil }
        var best: (idx: Int, score: Double)?
        for (idx, candidate) in stretch.regions.enumerated() where candidate.role == ref.role {
            let score = CompositeRegions.iou(ref.rect, candidate.rect)
            if score >= 0.30, (best == nil || score > best!.score) {
                best = (idx, score)
            }
        }
        return best?.idx
    }

    func updateDraftRegion(
        id: String,
        rect: CompositeRect? = nil,
        role: CompositeRegionRole? = nil,
        label: String? = nil
    ) {
        guard !regionDraftStretches.isEmpty else { return }
        let activeIdx = min(max(0, selectedStretchIndex), regionDraftStretches.count - 1)
        let referenceRegion = regionDraftStretches[activeIdx].regions.first(where: { $0.id == id })
        let targetIndices: [Int] = regionApplyScope == .wholeRecording
            ? Array(regionDraftStretches.indices)
            : [activeIdx]

        for sIdx in targetIndices {
            let rIdx: Int?
            if sIdx == activeIdx {
                rIdx = regionDraftStretches[sIdx].regions.firstIndex(where: { $0.id == id })
            } else {
                rIdx = matchingRegionIndex(in: regionDraftStretches[sIdx], for: id, referenceRegion: referenceRegion)
            }
            guard let rIdx else { continue }
            if let rect {
                let clamped = Self.clampedDraftRect(rect)
                regionDraftStretches[sIdx].regions[rIdx].rect = clamped
                regionDraftStretches[sIdx].regions[rIdx].pixelSize = Self.pixelSize(
                    for: clamped,
                    frameSize: regionDraftNaturalSize
                )
                regionDraftStretches[sIdx].review = .notChecked
                regionDraftStretches[sIdx].confirmedCameraID = nil
                regionDraftStretches[sIdx].shownScreenID = nil
            }
            if let role {
                let previousRole = regionDraftStretches[sIdx].regions[rIdx].role
                regionDraftStretches[sIdx].review = .notChecked
                regionDraftStretches[sIdx].confirmedCameraID = nil
                regionDraftStretches[sIdx].shownScreenID = nil
                regionDraftStretches[sIdx].regions[rIdx].role = role
                if previousRole != .screen && role == .screen {
                    regionDraftStretches[sIdx].regions[rIdx].confidence = 0
                }
                if role != .camera {
                    regionDraftStretches[sIdx].regions[rIdx].isPresenter = false
                }
                if role == .screen && CompositeRegions.isConfidentScreen(
                    rect: regionDraftStretches[sIdx].regions[rIdx].rect,
                    confidence: regionDraftStretches[sIdx].regions[rIdx].confidence,
                    isUnsure: false
                ) {
                    regionDraftStretches[sIdx].isUnsure = false
                }
            }
            if let label {
                let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                regionDraftStretches[sIdx].regions[rIdx].label = trimmed.isEmpty ? nil : trimmed
            }
        }
    }

    func removeDraftRegion(id: String) {
        guard !regionDraftStretches.isEmpty else { return }
        let activeIdx = min(max(0, selectedStretchIndex), regionDraftStretches.count - 1)
        let referenceRegion = regionDraftStretches[activeIdx].regions.first(where: { $0.id == id })
        let targetIndices: [Int] = regionApplyScope == .wholeRecording
            ? Array(regionDraftStretches.indices)
            : [activeIdx]

        for sIdx in targetIndices {
            let rIdx: Int?
            if sIdx == activeIdx {
                rIdx = regionDraftStretches[sIdx].regions.firstIndex(where: { $0.id == id })
            } else {
                rIdx = matchingRegionIndex(in: regionDraftStretches[sIdx], for: id, referenceRegion: referenceRegion)
            }
            guard let rIdx else { continue }
            regionDraftStretches[sIdx].regions.remove(at: rIdx)
            regionDraftStretches[sIdx].review = .notChecked
            regionDraftStretches[sIdx].confirmedCameraID = nil
            regionDraftStretches[sIdx].shownScreenID = nil
        }
        if selectedRegionID == id {
            selectedRegionID = activeDraftStretch?.regions.first?.id
        }
    }

    /// Marks `id` as "This Is Me" in the active draft stretch only. The other parts are asked about on their own.
    func setPresenterRegion(id: String) {
        guard !regionDraftStretches.isEmpty else { return }
        let activeIdx = min(max(0, selectedStretchIndex), regionDraftStretches.count - 1)
        guard let activeRegionIdx = regionDraftStretches[activeIdx].regions.firstIndex(where: { $0.id == id && $0.role == .camera }) else {
            return
        }
        for idx in regionDraftStretches[activeIdx].regions.indices where regionDraftStretches[activeIdx].regions[idx].role == .camera {
            regionDraftStretches[activeIdx].regions[idx].isPresenter = (idx == activeRegionIdx)
        }
        // A clearly found screen shows beside the person, unless they answered for this part before and left it covered.
        let stretch = regionDraftStretches[activeIdx]
        if stretch.review != .shownAsFound {
            regionDraftStretches[activeIdx].shownScreenID = stretch.regions.first {
                $0.role == .screen && CompositeRegions.isConfidentScreen(
                    rect: $0.rect, confidence: $0.confidence, isUnsure: stretch.isUnsure)
            }?.id
        }
        regionDraftStretches[activeIdx].confirmedCameraID = id
        regionDraftStretches[activeIdx].review = .shownAsFound
        selectedRegionID = id
    }

    /// Adds a missed section `[startSeconds, endSeconds]` starting fully covered until its regions are set.
    /// In committed mode, performs one Undoable edit and records one Automation `.applyRegions` step.
    func addMissedRegionSection(startSeconds: Double, endSeconds: Double, label: String = "Added section") {
        guard startSeconds.isFinite, endSeconds.isFinite, startSeconds >= 0, endSeconds > startSeconds + 0.05 else {
            return
        }
        if isEditingRegions {
            ensureAtLeastOneDraftStretch()
            let inserted = CompositeRegions.insertingUnsureSection(
                into: regionDraftStretches,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                label: label
            )
            regionDraftStretches = inserted.stretches
            selectedStretchIndex = inserted.insertedIndex
            selectedRegionID = regionDraftStretches[inserted.insertedIndex].regions.first?.id
            if let url = regionDraftRecordingURL {
                loadDraftFramePreview(for: url, at: (startSeconds + endSeconds) * 0.5)
            }
            return
        }

        guard let url = primarySingleRecordingURL else { return }
        let before = project
        let result = CompositeRegions.addingMissedSection(
            to: project,
            recordingPath: url.path,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            label: label,
            baseDirectory: baseDirectory,
            naturalSizes: effectiveNaturalSizes,
            sourceDurations: sourceDurations,
            fallbackDuration: duration
        )
        commit("Add Region Section") { $0 = result.project }
        if project != before {
            emitAutomationStep(
                "Add Region Section",
                change: .applyRegions(
                    recordingPath: url.path,
                    stretches: result.stretches,
                    hideIgnoredRegions: project.hideIgnoredRegions,
                    fileRevision: checkedFileRevision(of: url)
                )
            )
            seek(to: masterSecondsForSingleRecording(atNativeSeconds: startSeconds, sourcePath: url.path))
            notice = "Added covered section (\(Self.shortTime(startSeconds))–\(Self.shortTime(endSeconds)))."
        }
    }

    /// Commits the draft stretches ("Use These Regions") into virtual `CompositeSource`s, `ignoreRegions`,
    /// stretch states, and stretch scenes as one Undoable step + Automation `.applyRegions` step.
    /// Shares `CompositeRegions.mergingSingleRecordingStretches` with `addingMissedSection`.
    func commitRegionEdits() {
        guard let recordingURL = regionDraftRecordingURL else {
            cancelRegionEditing()
            return
        }
        cancelRegionDetection()

        let sanitizedStretches: [CompositeRegionStretch] = regionDraftStretches.enumerated().map { idx, stretch in
            let safeStart = stretch.startSeconds.isFinite && stretch.startSeconds >= 0 ? stretch.startSeconds : 0
            let safeEnd = (stretch.endSeconds.isFinite && stretch.endSeconds > safeStart)
                ? stretch.endSeconds
                : max(safeStart + 0.1, regionDraftDuration)
            let safeRegions = stretch.regions.map { reg -> CompositeDetectedRegion in
                var copy = reg
                copy.rect = Self.clampedDraftRect(reg.rect)
                copy.pixelSize = Self.pixelSize(for: copy.rect, frameSize: regionDraftNaturalSize)
                copy.confidence = reg.confidence.isFinite ? min(1.0, max(0.0, reg.confidence)) : 1.0
                return copy
            }
            return CompositeRegionStretch(
                id: stretch.id.isEmpty ? "stretch-\(idx + 1)" : stretch.id,
                startSeconds: safeStart,
                endSeconds: safeEnd,
                regions: safeRegions,
                isUnsure: stretch.isUnsure,
                review: stretch.review,
                confirmedCameraID: stretch.confirmedCameraID,
                shownScreenID: stretch.shownScreenID,
                note: stretch.note,
                sectionID: stretch.sectionID
            )
        }

        let keepCustomName = !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && project.name != "Untitled Composite"
        let hideIgnored = project.hideIgnoredRegions
        let canonicalPath = recordingURL.standardizedFileURL.path

        let hasExistingContent = !project.sources.isEmpty
            || !project.ignoreRegions.isEmpty
            || project.scenes.contains { $0.layoutID == "title-card" || $0.titleCard != nil }

        var rebuilt: CompositeProject
        if hasExistingContent {
            rebuilt = CompositeRegions.mergingSingleRecordingStretches(
                into: project,
                recordingPath: recordingURL.path,
                stretches: sanitizedStretches,
                durationSeconds: regionDraftDuration > 0 ? regionDraftDuration : nil,
                naturalSize: regionDraftNaturalSize,
                hasAudio: regionDraftHasAudio,
                hideIgnoredRegions: hideIgnored,
                checkedRanges: regionDraftCheckedRanges,
                baseDirectory: baseDirectory
            )
            if !keepCustomName {
                let stem = recordingURL.deletingPathExtension().lastPathComponent
                if !stem.isEmpty { rebuilt.name = stem }
            }
        } else {
            rebuilt = CompositeProject.fromSingleRecording(
                name: keepCustomName ? project.name : nil,
                recordingPath: recordingURL.path,
                stretches: sanitizedStretches,
                durationSeconds: regionDraftDuration > 0 ? regionDraftDuration : nil,
                naturalSize: regionDraftNaturalSize,
                hasAudio: regionDraftHasAudio,
                preset: nil,
                silenceTrim: regionDraftSilenceTrim,
                hideIgnoredRegions: hideIgnored,
                output: project.output,
                checkedRanges: regionDraftCheckedRanges
            )
            rebuilt.id = project.id
            rebuilt.customLayouts = project.customLayouts
            rebuilt.marks = project.marks
            rebuilt.redoMarkers = project.redoMarkers
            rebuilt.sourceSessionDirectory = project.sourceSessionDirectory
            if regionDraftCheckedRanges == nil {
                rebuilt.checkedRanges = project.checkedRanges
            }
            rebuilt = rebuilt.takingAnnotations(project.annotations)
        }

        // Seed known natural size immediately so resolution warnings are accurate before async probing completes.
        if regionDraftNaturalSize.width > 0 && regionDraftNaturalSize.height > 0 {
            var nextSizes = sourceSizes
            nextSizes[recordingURL.path] = regionDraftNaturalSize
            for src in rebuilt.sources where src.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path == canonicalPath {
                nextSizes[src.id] = regionDraftNaturalSize
            }
            sourceSizes = nextSizes
        }
        if regionDraftDuration > 0 {
            let durCM = TimelineEdits.roundedTime(regionDraftDuration)
            var nextDurs = sourceDurations
            for src in rebuilt.sources where src.resolvedURL(relativeTo: baseDirectory).standardizedFileURL.path == canonicalPath {
                nextDurs[src.id] = durCM
            }
            sourceDurations = nextDurs
        }

        let before = project
        resetDraftReviewState()
        commit("Use Recording Regions") { $0 = rebuilt }
        if project != before {
            emitAutomationStep(
                "Use Recording Regions",
                change: .applyRegions(
                    recordingPath: recordingURL.path,
                    stretches: sanitizedStretches,
                    hideIgnoredRegions: hideIgnored,
                    fileRevision: checkedFileRevision(of: recordingURL)
                )
            )
        }

        isEditingRegions = false
        selectedSceneID = project.scenes.first?.id
        selectedSourceID = project.sources.first?.id
        seek(to: 0)
        probeAllSources()

        let regionCount = project.sources.filter { $0.region != nil }.count
        let stretchCount = sanitizedStretches.count
        notice = "Using \(regionCount) \(regionCount == 1 ? "region" : "regions") across \(stretchCount) \(stretchCount == 1 ? "stretch" : "stretches")."
        let removedCallouts = before.annotations.count - project.annotations.count
        if removedCallouts > 0 {
            notice = (notice ?? "") + " \(removedCallouts) \(removedCallouts == 1 ? "callout" : "callouts") on the old picture \(removedCallouts == 1 ? "was" : "were") removed."
        }
    }

    /// Applies one of the four Plan 81 single-recording clean-up presets as one Undoable + Automation step.
    func applyCleanupPreset(_ preset: CompositeCleanupPreset) {
        if isEditingRegions && regionDraftRecordingURL != nil {
            commitRegionEdits()
        }
        guard !project.sources.isEmpty else { return }

        let silenceTrim = regionDraftSilenceTrim
        let before = project
        commit("Apply \(preset.displayName) Preset") { proj in
            proj = CompositeRegions.applyCleanupPreset(
                preset,
                to: proj,
                silenceTrim: silenceTrim
            )
        }
        if project != before {
            emitAutomationStep(
                "Apply \(preset.displayName) Preset",
                change: .cleanupPreset(
                    preset,
                    silenceTrimStart: preset == .tidy ? silenceTrim?.start : nil,
                    silenceTrimEnd: preset == .tidy ? silenceTrim?.end : nil
                )
            )
            if let firstLayout = project.scenes.first?.layoutID {
                onLayoutSynced?(firstLayout)
            }
        }
        let warnings = resolutionWarnings
        if let firstWarning = warnings.first {
            notice = "Applied \(preset.displayName) — \(firstWarning.message)"
        } else {
            notice = "Applied \(preset.displayName) clean-up preset."
        }
    }

    /// Toggles Hide Participants as an Undoable project edit + Automation step.
    func setHideIgnoredRegions(_ enabled: Bool) {
        let label = enabled ? "Turn On Hide Participants" : "Turn Off Hide Participants"
        let before = project
        commit(label) { proj in
            proj.hideIgnoredRegions = enabled
        }
        if project != before {
            emitCommittedRegionsAutomationStep(label)
        }
    }

    /// Marks one committed virtual `.camera` source as the presenter across its stretch and active scenes.
    func setCommittedPresenter(sourceID: String) {
        guard let target = project.source(forID: sourceID), target.role == .camera else { return }
        let baseDir = baseDirectory
        let recordingURL = target.resolvedURL(relativeTo: baseDir)
        let before = project
        commit("Set Presenter") { proj in
            proj = proj.settingPresenter(sourceID: sourceID, baseDirectory: baseDir)
        }
        if project != before {
            emitCommittedRegionsAutomationStep("Set Presenter", recordingURL: recordingURL)
        }
    }

    /// Changes the role of a committed virtual region source (including converting to `.ignore`).
    func setCommittedRegionRole(sourceID: String, role: CompositeRegionRole) {
        guard let source = project.source(forID: sourceID) else { return }
        let recordingURL = source.resolvedURL(relativeTo: baseDirectory)
        let baseDir = baseDirectory
        let before = project
        if role == .ignore {
            guard source.region != nil else { return }
            commit("Mark Region as Ignore") { proj in
                if let converted = proj.convertingRegionRole(
                    sourceID: sourceID,
                    to: .ignore,
                    baseDirectory: baseDir,
                    preserveIDIfAvailable: false
                ) {
                    proj = converted.project
                }
            }
            if project != before {
                emitCommittedRegionsAutomationStep("Mark Region as Ignore", recordingURL: recordingURL)
            }
        } else if role.sourceRole != nil {
            commit("Change Region Role") { proj in
                if let converted = proj.convertingRegionRole(
                    sourceID: sourceID,
                    to: role,
                    baseDirectory: baseDir
                ) {
                    proj = converted.project
                }
            }
            if project != before {
                emitCommittedRegionsAutomationStep("Change Region Role", recordingURL: recordingURL)
            }
        }
    }

    func removeCommittedIgnoreRegion(id: String) {
        guard let ignore = project.ignoreRegions.first(where: { $0.id == id }) else { return }
        let baseDir = baseDirectory
        let recordingURL = CompositeSource.resolveFilePath(ignore.sourcePath, relativeTo: baseDir)
        let before = project
        commit("Remove Ignored Region") { proj in
            proj.ignoreRegions.removeAll { $0.id == id }
            proj = proj.invalidatingStretchStates(
                forSourcePath: ignore.sourcePath,
                startSeconds: ignore.startSeconds,
                endSeconds: ignore.endSeconds,
                baseDirectory: baseDir
            )
        }
        if project != before {
            emitCommittedRegionsAutomationStep("Remove Ignored Region", recordingURL: recordingURL)
        }
    }

    private func emitCommittedRegionsAutomationStep(_ title: String, recordingURL: URL? = nil) {
        guard let url = recordingURL ?? primarySingleRecordingURL else { return }
        let reconstructed = reconstructStretchesFromProject(for: url)
        guard !reconstructed.stretches.isEmpty else { return }
        emitAutomationStep(
            title,
            change: .applyRegions(
                recordingPath: url.path,
                stretches: reconstructed.stretches,
                hideIgnoredRegions: project.hideIgnoredRegions,
                fileRevision: checkedFileRevision(of: url)
            )
        )
    }

    private func checkedFileRevision(of url: URL) -> String? {
        CompositeRegions.checkedFileRevision(in: project, sourcePath: url.path, baseDirectory: baseDirectory)
    }

    // MARK: - Private Region Detection & Preview Helpers

    private func runRegionDetection(for url: URL) {
        regionDetectionGeneration &+= 1
        let generation = regionDetectionGeneration
        regionDetectionTask?.cancel()
        isDetectingRegions = true
        regionDetectionProgress = 0.05
        regionDetectionError = nil

        let onProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            guard let owner = self else { return }
            Task { @MainActor in
                guard owner.regionDetectionGeneration == generation else { return }
                owner.regionDetectionProgress = fraction
            }
        }
        let work = Task.detached(priority: .userInitiated) { () async throws -> CompositeRegionDetectionResult in
            try await CompositeAnalysis.detectRegions(at: url, sampleCount: 8, progress: onProgress)
        }

        regionDetectionTask = Task { @MainActor [weak self] in
            let outcome: Result<CompositeRegionDetectionResult, Error> = await withTaskCancellationHandler(
                operation: {
                    do {
                        return .success(try await work.value)
                    } catch {
                        return .failure(error)
                    }
                },
                onCancel: { work.cancel() }
            )
            guard !Task.isCancelled, let self, self.regionDetectionGeneration == generation else { return }
            self.isDetectingRegions = false
            self.regionDetectionTask = nil

            switch outcome {
            case let .success(result):
                self.regionDetectionProgress = 1.0
                if result.frameWidth > 0 && result.frameHeight > 0 {
                    self.regionDraftNaturalSize = result.naturalSize
                }
                self.regionDraftDuration = result.durationSeconds
                self.regionDraftHasAudio = result.hasAudio
                self.regionDraftCheckedRanges = result.checkedRanges
                if result.silenceTrimStart != nil || result.silenceTrimEnd != nil {
                    self.regionDraftSilenceTrim = (result.silenceTrimStart, result.silenceTrimEnd)
                } else {
                    self.regionDraftSilenceTrim = nil
                }

                if result.stretches.isEmpty {
                    let fallbackEnd = max(1.0, result.durationSeconds)
                    let px = CompositePixelSize(
                        width: max(1, result.frameWidth),
                        height: max(1, result.frameHeight)
                    )
                    self.regionDraftStretches = [
                        CompositeRegionStretch(
                            id: "stretch-1",
                            startSeconds: 0,
                            endSeconds: fallbackEnd,
                            regions: [
                                CompositeDetectedRegion(
                                    id: "screen-1",
                                    role: .screen,
                                    rect: .full,
                                    pixelSize: px,
                                    confidence: 0.5,
                                    label: "Screen"
                                ),
                            ]
                        ),
                    ]
                    self.regionDetectionError = "No distinct panels detected — draw or resize regions manually."
                } else {
                    self.regionDraftStretches = result.stretches
                }
                self.selectedStretchIndex = 0
                self.selectedRegionID = self.regionDraftStretches.first?.regions.first?.id
                self.loadDraftFramePreview(for: url, at: self.activeStretchMidpointSeconds())

            case let .failure(error):
                if error is CancellationError { return }
                self.regionDetectionError = FailureText(doing: "find the regions", unaffected: "You can draw them yourself.", error: error).text
                self.ensureAtLeastOneDraftStretch()
            }
        }
    }

    private func loadDraftFramePreview(for url: URL, at seconds: Double) {
        regionFrameGeneration &+= 1
        let generation = regionFrameGeneration
        regionFrameTask?.cancel()
        regionFrameTask = Task { @MainActor [weak self] in
            let loaded = await CompositePlaybackEngine.loadPreviewFrameWithNaturalSize(from: url, at: seconds)
            guard !Task.isCancelled, let self, self.regionFrameGeneration == generation else { return }
            if let loaded {
                self.regionDraftFrameImage = loaded.image
                if loaded.naturalSize.width > 0 && loaded.naturalSize.height > 0 {
                    self.regionDraftNaturalSize = loaded.naturalSize
                }
            }
        }
    }

    private func activeStretchMidpointSeconds() -> Double {
        let nativeCurrent = nativeSecondsForSingleRecording(atMasterSeconds: currentTime)
        guard let stretch = activeDraftStretch else {
            return min(max(0, nativeCurrent), max(0, regionDraftDuration))
        }
        let s = max(0, stretch.startSeconds)
        let e = max(s, stretch.endSeconds)
        if nativeCurrent >= s && nativeCurrent <= e && nativeCurrent > 0 {
            return nativeCurrent
        }
        return (s + e) * 0.5
    }

    private func ensureAtLeastOneDraftStretch() {
        guard regionDraftStretches.isEmpty else { return }
        let end = max(1.0, regionDraftDuration)
        regionDraftStretches = [
            CompositeRegionStretch(id: "stretch-1", startSeconds: 0, endSeconds: end, regions: []),
        ]
        selectedStretchIndex = 0
    }

    private func reconstructStretchesFromProject(
        for url: URL
    ) -> (stretches: [CompositeRegionStretch], duration: Double, hasAudio: Bool) {
        let reconstructed = project.reconstructingStretches(
            for: url.standardizedFileURL.path,
            baseDirectory: baseDirectory,
            naturalSizes: effectiveNaturalSizes,
            sourceDurations: sourceDurations,
            fallbackDuration: duration,
            fallbackFrameSize: CGSize(width: 1920, height: 1080),
            defaultFullScreenIfEmpty: true
        )
        return (reconstructed.stretches, reconstructed.duration, reconstructed.hasAudio)
    }

    static func clampedDraftRect(_ rect: CompositeRect, minDimension: Double = 0.02) -> CompositeRect {
        let minDim = max(0.01, min(0.5, minDimension))
        let w = rect.width.isFinite ? min(1.0, max(minDim, rect.width)) : minDim
        let h = rect.height.isFinite ? min(1.0, max(minDim, rect.height)) : minDim
        let x = rect.x.isFinite ? min(1.0 - w, max(0.0, rect.x)) : 0.0
        let y = rect.y.isFinite ? min(1.0 - h, max(0.0, rect.y)) : 0.0
        return CompositeRect(x: x, y: y, width: w, height: h)
    }

    static func pixelSize(for rect: CompositeRect, frameSize: CGSize) -> CompositePixelSize {
        let w = max(1, Int((rect.width * max(1.0, Double(frameSize.width))).rounded()))
        let h = max(1, Int((rect.height * max(1.0, Double(frameSize.height))).rounded()))
        return CompositePixelSize(width: w, height: h)
    }

    static func regionRoleTitle(_ role: CompositeRegionRole) -> String {
        switch role {
        case .screen: "Screen"
        case .camera: "Camera"
        case .content: "Content"
        case .ignore: "Ignore"
        }
    }

    static func shortTime(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let clamped = max(0, Int(seconds.rounded()))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%d:%02d", mins, secs)
    }

    // MARK: - Formatting & Helpers

    static func displayLabel(for source: CompositeSource) -> String {
        if let label = source.label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return label
        }
        return URL(fileURLWithPath: source.path).deletingPathExtension().lastPathComponent
    }

    static func roleTitle(_ role: CompositeSourceRole) -> String {
        switch role {
        case .camera: "Camera"
        case .screen: "Screen"
        case .content: "Content"
        case .background: "Background"
        case .voice: "Voice"
        case .music: "Music"
        }
    }

    static func roleSymbol(_ role: CompositeSourceRole) -> String {
        switch role {
        case .camera: "video.circle"
        case .screen: "display"
        case .content: "rectangle.stack"
        case .background: "photo"
        case .voice: "mic"
        case .music: "music.note"
        }
    }

    static func timecode(_ seconds: Double) -> String {
        LuttyTimeFormat.tenths(seconds)
    }

    static func offsetText(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0.00s" }
        if abs(seconds) < 0.0005 { return "0.00s" }
        return String(format: "%+.2fs", seconds)
    }

    private static func sanitizedFileName(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|")
        let cleaned = raw.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Composite" : cleaned
    }
}
