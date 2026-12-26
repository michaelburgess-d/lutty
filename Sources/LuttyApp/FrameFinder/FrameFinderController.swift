import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttySemantic
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Domain Enums & Support Types

enum FrameLocateMode: String, CaseIterable, Identifiable, Sendable {
    case subtitles = "Subtitles"
    case time = "Time"
    case moments = "Moments"

    var id: Self { self }
    var title: String { rawValue }

    var symbol: String {
        switch self {
        case .subtitles: "captions.bubble"
        case .time: "clock"
        case .moments: "bookmark"
        }
    }
}

enum FrameCueAnchor: String, CaseIterable, Identifiable, Sendable {
    case start = "Start"
    case middle = "Middle"
    case end = "End"

    var id: Self { self }
    var title: String { rawValue }
    var cliValue: String { rawValue.lowercased() }
}

enum FrameWindowKind: String, CaseIterable, Identifiable, Sendable {
    case exact = "Exact"
    case sequence = "Sequence"
    case around = "Around"
    case duringCue = "During Cue"
    case range = "Range"
    case wholeFilm = "Whole Film"

    var id: Self { self }
    var title: String {
        switch self {
        case .exact: "Exact"
        case .sequence: "In a Row"
        case .around: "Around It"
        case .duringCue: "During Line"
        case .range: "Range"
        case .wholeFilm: "Whole Video"
        }
    }
}

enum FrameDistributionKind: String, CaseIterable, Identifiable, Sendable {
    case uniform = "uniform"
    case normal = "normal"

    var id: Self { self }

    var title: String {
        switch self {
        case .uniform: "Even"
        case .normal: "Mostly Middle"
        }
    }
}

enum FrameSmartPickMode: String, CaseIterable, Identifiable, Sendable {
    case sample = "sample"
    case best = "best"
    case diverse = "diverse"
    case perShot = "per-shot"
    case portrait = "portrait"
    case cinematic = "cinematic"
    case reaction = "reaction"
    case storyboard = "storyboard"
    case visual = "visual"
    case personal = "personal"

    var id: Self { self }

    var title: String {
        switch self {
        case .sample: "By Time"
        case .best: "Best"
        case .diverse: "Varied"
        case .perShot: "From Each Shot"
        case .portrait: "Portrait"
        case .cinematic: "Cinematic"
        case .reaction: "Reaction"
        case .storyboard: "Storyboard"
        case .visual: "Looks Like"
        case .personal: "Like My Favourites"
        }
    }

    var summary: String {
        switch self {
        case .sample: "Takes frames at regular times, whatever they show."
        case .best: "Finds the sharpest, best-exposed frames."
        case .diverse: "Finds frames that look different from each other."
        case .perShot: "Finds a good frame in every shot."
        case .portrait: "Finds clear faces with open eyes and good expressions."
        case .cinematic: "Finds strong composition and balanced light."
        case .reaction: "Finds expressive faces just after a line is spoken."
        case .storyboard: "Finds frames that tell the story in order."
        case .visual: "Finds frames that match your words or a picture."
        case .personal: "Finds frames like the pictures you choose."
        }
    }

    var isSmart: Bool { self != .sample }
}

enum FrameRenderClockMode: String, CaseIterable, Identifiable, Sendable {
    case source = "source"
    case edited = "edited"

    var id: Self { self }

    var title: String {
        switch self {
        case .source: "Original"
        case .edited: "Edited"
        }
    }
}

enum FrameMomentsScope: String, CaseIterable, Identifiable, Sendable {
    case point = "Point"
    case wholeRange = "Whole Range"

    var id: Self { self }
    var title: String { rawValue }
}

enum FrameOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case png = "png"
    case jpeg = "jpeg"

    var id: Self { self }

    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        }
    }
}

enum FrameCandidateTrayMode: String, CaseIterable, Identifiable, Sendable {
    case strip = "Strip"
    case contactSheet = "Contact Sheet"

    var id: Self { self }
    var title: String { rawValue }
}

enum FrameSubtitleSourceOption: Hashable, Identifiable, Sendable {
    case none
    case embeddedTrack(id: Int, language: String, codec: String)
    case externalFile(URL)

    var id: String {
        switch self {
        case .none:
            return "none"
        case .embeddedTrack(let id, _, _):
            return "track:\(id)"
        case .externalFile(let url):
            return "file:\(url.standardizedFileURL.path)"
        }
    }

    var displayTitle: String {
        switch self {
        case .none:
            return "None"
        case .embeddedTrack(let id, let language, let codec):
            let lang = language.isEmpty ? "und" : language
            return codec.isEmpty ? "Track \(id) · \(lang)" : "Track \(id) · \(lang) (\(codec))"
        case .externalFile(let url):
            return url.lastPathComponent
        }
    }
}

/// Stable wrapper around a subtitle search result for UI selection and expansion.
struct FrameSubtitleMatchRow: Identifiable, Sendable {
    let id: String
    let cueIDs: [Int]
    let primaryCueID: Int
    let number: Int?
    let start: Double
    let end: Double
    let text: String
    let precedingCue: FrameCue?
    let followingCue: FrameCue?

    var anchorStart: Double { start }
    var anchorMiddle: Double { (start + end) * 0.5 }
    var anchorEnd: Double { end }

    func anchorTime(for anchor: FrameCueAnchor) -> Double {
        switch anchor {
        case .start: anchorStart
        case .middle: anchorMiddle
        case .end: anchorEnd
        }
    }
}

/// User-entered exact time point in Time mode.
struct FrameTimePointItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let label: String
    let seconds: Double
    let savedTarget: FrameTarget?
    let savedTrack: String?

    init(id: UUID = UUID(), label: String, seconds: Double,
         savedTarget: FrameTarget? = nil, savedTrack: String? = nil) {
        self.id = id
        self.label = label
        self.seconds = seconds
        self.savedTarget = savedTarget
        self.savedTrack = savedTrack
    }
}

/// One candidate frame in the review strip / contact sheet.
struct FrameReviewItem: Identifiable, Sendable {
    let id: Int
    var pick: FramePick
    var included: Bool
    var pinned: Bool
    var manuallyReplaced: Bool
    let targetSignature: String
}

/// Cached reviewed state for one target row so switching search queries or regenerating preserves reviewed picks.
struct FrameReviewedRowSnapshot: Sendable {
    let signature: String
    var items: [FrameReviewItem]
    var hasManualChanges: Bool
}

/// Grouped row for the expanded contact sheet (one row per target/cue).
struct FrameCandidateRowGroup: Identifiable, Sendable {
    let id: String
    let groupIndex: Int
    let title: String
    let timeSummary: String
    let items: [FrameReviewItem]
}

struct FrameExportCompletion: Equatable, Sendable {
    let stillCount: Int
    let directory: URL?
    let sheetURL: URL?
    let savedPlanURL: URL?
    let revealURLs: [URL]
}

struct FrameRegeneratePrompt: Identifiable, Equatable, Sendable {
    let id = UUID()
    let reviewedCount: Int
    let pinnedCount: Int
}

// MARK: - FrameFinderController

@MainActor
final class FrameFinderController: ObservableObject {
    weak var workspace: Workspace?

    // MARK: Presentation & Restoration

    @Published private(set) var isOpen = false
    @Published private(set) var activeSourceURL: URL? = nil
    @Published var trayMode: FrameCandidateTrayMode = .strip {
        didSet {
            guard oldValue != trayMode else { return }
            workspace?.frameFinderContactSheet = (trayMode == .contactSheet)
        }
    }
    private var previousInspectorShown = true

    // MARK: Locate State

    @Published var locateMode: FrameLocateMode = .subtitles {
        didSet {
            guard oldValue != locateMode else { return }
            normalizeWindowKindForLocateMode()
            scheduleAutoPlan()
        }
    }

    // Subtitles
    @Published private(set) var embeddedTracks: [FrameTrack] = []
    @Published private(set) var sidecarFiles: [URL] = []
    @Published private(set) var selectedSubtitleSource: FrameSubtitleSourceOption = .none
    @Published private(set) var loadedSubtitles: FrameSubtitles = FrameSubtitles()
    @Published private(set) var loadingSubtitles = false
    @Published var subtitleWarningsDismissed = false
    @Published var subtitleQuery = "" {
        didSet {
            guard oldValue != subtitleQuery else { return }
            refreshSubtitleMatches()
        }
    }
    @Published var subtitleRegex = false {
        didSet {
            guard oldValue != subtitleRegex else { return }
            refreshSubtitleMatches()
        }
    }
    @Published var subtitleAdjacent = false {
        didSet {
            guard oldValue != subtitleAdjacent else { return }
            refreshSubtitleMatches()
        }
    }
    @Published var cueAnchor: FrameCueAnchor = .middle {
        didSet {
            guard oldValue != cueAnchor else { return }
            scheduleAutoPlan()
        }
    }
    @Published private(set) var subtitleMatches: [FrameSubtitleMatchRow] = []
    @Published private(set) var subtitleSearchError: String? = nil
    @Published var selectedSubtitleMatchIDs: Set<String> = []
    @Published var focusedSubtitleMatchID: String? = nil
    @Published var expandedSubtitleMatchIDs: Set<String> = []
    private var subtitleSelectionAnchorID: String? = nil

    // Time
    @Published var timeInputText = "00:00.000"
    @Published var rangeStartText = "00:00.000"
    @Published var rangeEndText = "00:05.000"
    @Published var timePoints: [FrameTimePointItem] = []
    @Published private(set) var timeParseError: String? = nil

    // Moments
    @Published var momentsScope: FrameMomentsScope = .point {
        didSet {
            guard oldValue != momentsScope else { return }
            if momentsScope == .wholeRange {
                windowKind = .range
            } else if windowKind == .range {
                windowKind = .exact
            }
            scheduleAutoPlan()
        }
    }
    @Published var momentsKeptOnly = true {
        didSet {
            guard oldValue != momentsKeptOnly else { return }
            syncMomentSelection()
            scheduleAutoPlan()
        }
    }
    @Published var selectedMomentIDs: Set<UUID> = []
    private var momentSelectionAnchorID: UUID? = nil

    // MARK: Window, Sampling & Smart Pick State

    @Published var windowKind: FrameWindowKind = .around {
        didSet {
            guard oldValue != windowKind else { return }
            scheduleAutoPlan()
        }
    }
    @Published var symmetricWindow = true {
        didSet {
            guard oldValue != symmetricWindow else { return }
            if symmetricWindow {
                afterSeconds = beforeSeconds
            }
            scheduleAutoPlan()
        }
    }
    @Published var beforeSeconds: Double = 2.5 {
        didSet {
            if symmetricWindow && afterSeconds != beforeSeconds {
                afterSeconds = beforeSeconds
            }
            scheduleAutoPlan()
        }
    }
    @Published var afterSeconds: Double = 2.5 {
        didSet {
            scheduleAutoPlan()
        }
    }
    @Published var pickCount: Int = 5 {
        didSet {
            guard oldValue != pickCount else { return }
            scheduleAutoPlan()
        }
    }
    @Published var sequenceStep = 1 {
        didSet {
            guard oldValue != sequenceStep else { return }
            scheduleAutoPlan()
        }
    }
    var samplesInterval: Bool {
        pickMode == .sample && windowKind != .sequence && windowKind != .exact
    }
    @Published var uncappedPerShot = false {
        didSet {
            guard oldValue != uncappedPerShot else { return }
            scheduleAutoPlan()
        }
    }
    @Published var distribution: FrameDistributionKind = .uniform {
        didSet {
            guard oldValue != distribution else { return }
            scheduleAutoPlan()
        }
    }
    @Published var pickMode: FrameSmartPickMode = .sample {
        didSet {
            guard oldValue != pickMode else { return }
            if pickMode.isSmart && (windowKind == .exact || windowKind == .sequence) { windowKind = .around }
            if !pickMode.isSmart && windowKind == .wholeFilm {
                normalizeWindowKindForLocateMode()
            }
            scheduleAutoPlan()
        }
    }
    @Published var visualPrompt = ""
    @Published var referenceImageURL: URL? = nil
    @Published var favouriteImageURLs: [URL] = []
    @Published var candidateLimit: Int = 600
    @Published var weightQuality: Double = 1.0
    @Published var weightRelevance: Double = 1.0
    @Published var weightDiversity: Double = 1.0
    @Published var weightProximity: Double = 1.0

    // Advanced Timing
    @Published var sigmaText = ""
    @Published var useRandomSampling = false {
        didSet {
            guard oldValue != useRandomSampling else { return }
            if useRandomSampling && seedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                seedText = String(UInt64.random(in: 1...999_999))
            }
            scheduleAutoPlan()
        }
    }
    @Published var seedText = ""
    @Published var subtitleOffsetSeconds: Double = 0.0 {
        didSet {
            guard oldValue != subtitleOffsetSeconds else { return }
            if credit.hasSubtitles {
                credit.subtitleOffset = subtitleOffsetSeconds
                if locateMode != .subtitles || replayedPlanURL != nil || windowKind == .wholeFilm { return }
            }
            scheduleAutoPlan()
        }
    }
    @Published var targetOffsetSeconds: Double = 0.0 {
        didSet {
            guard oldValue != targetOffsetSeconds else { return }
            scheduleAutoPlan()
        }
    }

    // Render Clock & Fidelity
    @Published var renderMode: FrameRenderClockMode = .source {
        didSet {
            guard oldValue != renderMode else { return }
            if renderMode == .source {
                includeFrameFX = false
            } else if windowKind == .sequence {
                windowKind = .exact
                noticeMessage = "In a Row works only with the Original look, so Lutty now finds the one frame at each moment."
            }
            scheduleAutoPlan()
        }
    }
    @Published var includeFrameFX = false {
        didSet {
            guard oldValue != includeFrameFX else { return }
            scheduleAutoPlan()
        }
    }

    // MARK: Plan, Review & Preview State

    @Published private(set) var currentPlan: FramePlan? = nil
    @Published private(set) var planRevision: Int = 0
    @Published private(set) var reviewItems: [FrameReviewItem] = []
    @Published var inspectedPickID: Int? = nil
    @Published private(set) var planning = false
    @Published private(set) var planError: String? = nil
    @Published var planWarningsDismissed = false
    @Published var regeneratePrompt: FrameRegeneratePrompt? = nil
    @Published private(set) var previewImages: [Int: NSImage] = [:]
    @Published private(set) var loadingPreviewIDs: Set<Int> = []
    private var reviewedRowsBySignature: [String: FrameReviewedRowSnapshot] = [:]
    private var hasAnyManualReviewEdits = false
    private var lastSavedPlanURL: URL? = nil
    private var replayedPlanURL: URL? = nil

    // MARK: Delivery State

    @Published var outputFormat: FrameOutputFormat = .png
    @Published var destinationDirectory: URL? = nil
    @Published var includeContactSheet = false
    @Published var sheetOnly = false
    @Published var customSheetURL: URL? = nil
    /// The sheet the person agreed to replace in a save panel. Only the next export may replace it.
    private var sheetToReplace: URL?
    @Published var includeTextInManifest = false
    @Published var treatment = FrameStillTreatment() {
        didSet {
            guard oldValue != treatment else { return }
            thumbnailCache.removeAll()
            guard var plan = currentPlan else { return }
            // Delivery is independent of timing. Never rerank or discard reviewed picks here.
            treatment.apply(to: &plan.options)
            currentPlan = plan
            refreshPreviews(for: plan, debounce: true)
        }
    }
    @Published var credit = FrameCredit() {
        didSet {
            guard oldValue != credit else { return }
            thumbnailCache.removeAll()
            guard var plan = currentPlan, plan.options.credit != activeCredit else { return }
            // Delivery changes must preserve exclusions, pins and exact replayed picks.
            plan.options.credit = activeCredit
            currentPlan = plan
            refreshPreviews(for: plan, debounce: true)
        }
    }
    @Published private(set) var exporting = false
    @Published private(set) var exportedCount = 0
    @Published private(set) var exportTotal = 0
    @Published private(set) var exportError: String? = nil
    @Published private(set) var lastExportCompletion: FrameExportCompletion? = nil
    @Published var noticeMessage: String? = nil

    // MARK: Tasks & Cache

    private var trackDiscoveryTask: Task<Void, Never>?
    private var subtitleLoadTask: Task<Void, Never>?
    private var planDebounceTask: Task<Void, Never>?
    private var planTask: Task<Void, Never>?
    private var previewTasks: [Int: Task<Void, Never>] = [:]
    private var exportTask: Task<Void, Never>?
    private var thumbnailCache: [String: NSImage] = [:]
    private let maxCachedThumbnails = 160

    init(workspace: Workspace? = nil) {
        self.workspace = workspace
    }

    // MARK: - Lifecycle

    func open(initialMode: FrameLocateMode? = nil, initialTime: Double? = nil) {
        guard let workspace, let source = workspace.selection, workspace.isVideo, workspace.duration > 0 else {
            workspace?.reportWorkflowStatus("Select a video clip first to find frames.")
            return
        }
        if !isOpen {
            previousInspectorShown = workspace.layout.inspector
            if !workspace.layout.inspector {
                workspace.showLayoutRegion(.inspector)
            }
            isOpen = true
            workspace.frameFinderOpen = true
            workspace.frameFinderContactSheet = (trayMode == .contactSheet)
        }

        let switchedSource = (activeSourceURL?.standardizedFileURL != source.standardizedFileURL)
        if switchedSource {
            resetForSource(source, workspace: workspace)
        } else if destinationDirectory == nil {
            destinationDirectory = workspace.mainExportDestination ?? workspace.defaultExportDirectory(for: source, batch: false)
        }

        if let initialTime {
            timePoints = []
            let formatted = FrameSearch.timecode(max(0, initialTime))
            timeInputText = formatted
            rangeStartText = formatted
            rangeEndText = FrameSearch.timecode(min(activeDuration, max(0, initialTime) + 5.0))
        } else if switchedSource {
            let current = currentClockTime(workspace: workspace)
            timeInputText = FrameSearch.timecode(current)
            rangeStartText = FrameSearch.timecode(current)
            rangeEndText = FrameSearch.timecode(min(activeDuration, current + 5.0))
        }

        if let initialMode {
            locateMode = initialMode
        }
        normalizeWindowKindForLocateMode()
        scheduleAutoPlan(immediate: true)
    }

    func clearPlanError() {
        planError = nil
    }

    func clearExportError() {
        exportError = nil
    }

    func clearLastExportCompletion() {
        lastExportCompletion = nil
    }

    func close() {
        guard isOpen else { return }
        cancelTransientTasks()
        isOpen = false
        workspace?.frameFinderOpen = false
        workspace?.frameFinderContactSheet = false
        if let workspace, !previousInspectorShown, workspace.layout.inspector {
            workspace.changeLayout { $0.setShown(false, .inspector) }
        }
    }

    func handleSelectionChanged(to nextURL: URL?) {
        guard isOpen else { return }
        guard let workspace, let nextURL, GradeEngine.isVideo(nextURL) else {
            close()
            return
        }
        if activeSourceURL?.standardizedFileURL != nextURL.standardizedFileURL {
            resetForSource(nextURL, workspace: workspace)
            scheduleAutoPlan(immediate: true)
        }
    }

    func cancelAllTasksForTeardown() {
        cancelTransientTasks()
        exportTask?.cancel()
        exportTask = nil
        exporting = false
    }

    private func cancelTransientTasks() {
        trackDiscoveryTask?.cancel()
        trackDiscoveryTask = nil
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        planDebounceTask?.cancel()
        planDebounceTask = nil
        planTask?.cancel()
        planTask = nil
        cancelPreviewTasks()
    }

    private func cancelPreviewTasks() {
        for task in previewTasks.values {
            task.cancel()
        }
        previewTasks.removeAll()
        loadingPreviewIDs.removeAll()
    }

    private func resetForSource(_ source: URL, workspace: Workspace) {
        cancelTransientTasks()
        activeSourceURL = source.standardizedFileURL
        embeddedTracks = []
        sidecarFiles = discoverSidecarSubtitles(for: source)
        selectedSubtitleSource = .none
        loadedSubtitles = FrameSubtitles()
        subtitleWarningsDismissed = false
        subtitleQuery = ""
        subtitleMatches = []
        subtitleSearchError = nil
        selectedSubtitleMatchIDs = []
        focusedSubtitleMatchID = nil
        expandedSubtitleMatchIDs = []
        subtitleSelectionAnchorID = nil
        timePoints = []
        timeParseError = nil
        selectedMomentIDs = []
        momentSelectionAnchorID = nil
        currentPlan = nil
        treatment = FrameStillTreatment()
        credit = FrameCredit()
        reviewItems = []
        inspectedPickID = nil
        planError = nil
        planWarningsDismissed = false
        regeneratePrompt = nil
        previewImages = [:]
        thumbnailCache = [:]
        reviewedRowsBySignature = [:]
        hasAnyManualReviewEdits = false
        lastSavedPlanURL = nil
        replayedPlanURL = nil
        exportError = nil
        lastExportCompletion = nil
        noticeMessage = nil
        destinationDirectory = workspace.mainExportDestination ?? workspace.defaultExportDirectory(for: source, batch: false)
        renderMode = workspace.isEdited(source) ? .edited : .source
        includeFrameFX = false

        let current = currentClockTime(workspace: workspace)
        timeInputText = FrameSearch.timecode(current)
        rangeStartText = FrameSearch.timecode(current)
        rangeEndText = FrameSearch.timecode(min(activeDuration, current + 5.0))

        syncMomentSelection()
        discoverSubtitleSources(for: source)
    }

    // MARK: - Duration & Clock Helpers

    var activeDuration: Double {
        guard let workspace else { return 0 }
        switch renderMode {
        case .source:
            return workspace.sourceDuration > 0 ? workspace.sourceDuration : workspace.duration
        case .edited:
            return workspace.duration
        }
    }

    var hasTimelineEdits: Bool {
        workspace?.grade.timeline.hasEdits ?? false
    }

    func currentClockTime(workspace: Workspace) -> Double {
        switch renderMode {
        case .edited:
            return max(0, workspace.playhead)
        case .source:
            if workspace.grade.timeline.hasEdits,
               let mapped = workspace.grade.timeline.sourceTime(at: workspace.playhead, sourceDuration: workspace.sourceDuration) {
                return max(0, mapped)
            }
            return max(0, workspace.playhead)
        }
    }

    /// Maps a source-clock time to the viewer's edited playhead, returning `nil` if cut away in the edited timeline.
    func viewerEditedTime(forSourceTime sourceSeconds: Double) -> Double? {
        guard let workspace else { return nil }
        guard workspace.grade.timeline.hasEdits else { return sourceSeconds }
        return workspace.grade.timeline.editedTime(forSourceTime: sourceSeconds, sourceDuration: workspace.sourceDuration)
    }

    func seekViewer(toSourceTime sourceSeconds: Double) {
        guard let workspace else { return }
        if let edited = viewerEditedTime(forSourceTime: sourceSeconds) {
            workspace.stopTransport()
            workspace.scrub(to: edited, precise: true)
            noticeMessage = nil
        } else {
            noticeMessage = "The original time \(FrameSearch.timecode(sourceSeconds)) is cut from your edited video."
        }
    }

    func seekViewer(toPick pick: FramePick) {
        guard let workspace else { return }
        workspace.stopTransport()
        if renderMode == .edited {
            workspace.scrub(to: pick.time, precise: true)
            noticeMessage = nil
        } else {
            seekViewer(toSourceTime: pick.source)
        }
    }

    // MARK: - Subtitle Discovery & Loading

    var availableSubtitleSources: [FrameSubtitleSourceOption] {
        var options: [FrameSubtitleSourceOption] = [.none]
        for track in embeddedTracks {
            options.append(.embeddedTrack(id: track.id, language: track.language, codec: track.codec))
        }
        for url in sidecarFiles {
            options.append(.externalFile(url))
        }
        if case .externalFile(let current) = selectedSubtitleSource,
           !sidecarFiles.contains(where: { $0.standardizedFileURL == current.standardizedFileURL }) {
            options.append(.externalFile(current))
        }
        return options
    }

    private func discoverSidecarSubtitles(for videoURL: URL) -> [URL] {
        let folder = videoURL.deletingLastPathComponent()
        let stem = videoURL.deletingPathExtension().lastPathComponent.lowercased()
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let supported = Set(["srt", "vtt"])
        return items.filter { url in
            let ext = url.pathExtension.lowercased()
            guard supported.contains(ext) else { return false }
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            return name == stem || name.hasPrefix(stem + ".") || name.hasPrefix(stem + "_") || name.hasPrefix(stem + "-")
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func discoverSubtitleSources(for videoURL: URL) {
        trackDiscoveryTask?.cancel()
        let standardized = videoURL.standardizedFileURL
        trackDiscoveryTask = Task { [weak self] in
            let tracks = (try? await FrameSearch.tracks(standardized)) ?? []
            guard let self, !Task.isCancelled, self.activeSourceURL == standardized else { return }
            self.embeddedTracks = tracks
            if self.selectedSubtitleSource == .none {
                if let firstSidecar = self.sidecarFiles.first {
                    self.selectSubtitleSource(.externalFile(firstSidecar))
                } else if let firstTrack = tracks.first {
                    self.selectSubtitleSource(.embeddedTrack(id: firstTrack.id, language: firstTrack.language, codec: firstTrack.codec))
                }
            }
        }
    }

    func selectSubtitleSource(_ option: FrameSubtitleSourceOption) {
        guard selectedSubtitleSource != option else { return }
        selectedSubtitleSource = option
        subtitleLoadTask?.cancel()
        subtitleLoadTask = nil
        subtitleWarningsDismissed = false
        subtitleSearchError = nil
        selectedSubtitleMatchIDs = []
        focusedSubtitleMatchID = nil
        expandedSubtitleMatchIDs = []
        subtitleSelectionAnchorID = nil

        switch option {
        case .none:
            loadedSubtitles = FrameSubtitles()
            subtitleMatches = []
            loadingSubtitles = false
            scheduleAutoPlan()
        case .embeddedTrack(let trackID, _, _):
            guard let videoURL = activeSourceURL else { return }
            loadSubtitles(from: videoURL, track: trackID)
        case .externalFile(let fileURL):
            if !sidecarFiles.contains(where: { $0.standardizedFileURL == fileURL.standardizedFileURL }) {
                sidecarFiles.append(fileURL.standardizedFileURL)
            }
            loadSubtitles(from: fileURL, track: nil)
        }
    }

    func loadExternalSubtitleFile(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ext == "srt" || ext == "vtt" else {
            subtitleSearchError = "Drop an .srt or .vtt subtitle file."
            return
        }
        let standardized = url.standardizedFileURL
        locateMode = .subtitles
        selectedSubtitleSource = .externalFile(standardized)
        if !sidecarFiles.contains(where: { $0.standardizedFileURL == standardized }) {
            sidecarFiles.append(standardized)
        }
        loadSubtitles(from: standardized, track: nil)
    }

    func chooseSubtitleFilePanel(forCredit: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = forCredit ? "Choose subtitles to show at the bottom of each still." : "Choose an SRT or WebVTT subtitle file to search."
        var types: [UTType] = [.plainText]
        if let srt = UTType(filenameExtension: "srt") { types.insert(srt, at: 0) }
        if let vtt = UTType(filenameExtension: "vtt") { types.insert(vtt, at: 0) }
        panel.allowedContentTypes = types
        panel.directoryURL = activeSourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if forCredit {
            selectCreditSource(.externalFile(url.standardizedFileURL))
        } else {
            loadExternalSubtitleFile(url)
        }
    }

    private func loadSubtitles(from url: URL, track: Int?) {
        subtitleLoadTask?.cancel()
        loadingSubtitles = true
        subtitleSearchError = nil
        let targetSource = selectedSubtitleSource
        subtitleLoadTask = Task { [weak self] in
            do {
                let loaded = try await FrameSearch.load(url, track: track)
                guard let self, !Task.isCancelled, self.selectedSubtitleSource == targetSource else { return }
                self.loadedSubtitles = loaded
                self.loadingSubtitles = false
                self.refreshSubtitleMatches()
            } catch {
                guard let self, !Task.isCancelled, self.selectedSubtitleSource == targetSource else { return }
                self.loadedSubtitles = FrameSubtitles()
                self.subtitleMatches = []
                self.loadingSubtitles = false
                self.subtitleSearchError = FailureText.plainReason(for: error)
            }
        }
    }

    func refreshSubtitleMatches() {
        let cues = loadedSubtitles.cues
        guard !cues.isEmpty else {
            subtitleMatches = []
            subtitleSearchError = nil
            selectedSubtitleMatchIDs = []
            focusedSubtitleMatchID = nil
            return
        }
        let byID = Dictionary(uniqueKeysWithValues: cues.enumerated().map { ($0.element.id, $0.offset) })
        do {
            let targets = try FrameSearch.matches(
                cues,
                text: subtitleQuery,
                regex: subtitleRegex,
                adjacent: subtitleAdjacent
            )
            subtitleSearchError = nil
            let rows: [FrameSubtitleMatchRow] = targets.enumerated().map { index, target in
                let cueIDs = target.cueIDs
                let firstCueID = cueIDs.first ?? (index + 1)
                let lastCueID = cueIDs.last ?? firstCueID
                let firstIdx = byID[firstCueID]
                let lastIdx = byID[lastCueID]
                let primaryCue = firstIdx.map { cues[$0] }
                let preceding = firstIdx.flatMap { $0 > 0 ? cues[$0 - 1] : nil }
                let following = lastIdx.flatMap { ($0 + 1) < cues.count ? cues[$0 + 1] : nil }
                let start = target.start ?? target.time
                let end = target.end ?? target.time
                let rowID = cueIDs.isEmpty ? "hit:\(index)" : cueIDs.map(String.init).joined(separator: "+")
                return FrameSubtitleMatchRow(
                    id: rowID,
                    cueIDs: cueIDs,
                    primaryCueID: firstCueID,
                    number: primaryCue?.number,
                    start: start,
                    end: end,
                    text: target.label ?? primaryCue?.text ?? "",
                    precedingCue: preceding,
                    followingCue: following
                )
            }
            subtitleMatches = rows
            let validIDs = Set(rows.map(\.id))
            selectedSubtitleMatchIDs = selectedSubtitleMatchIDs.intersection(validIDs)
            if selectedSubtitleMatchIDs.isEmpty, let first = rows.first {
                selectedSubtitleMatchIDs = [first.id]
                focusedSubtitleMatchID = first.id
                subtitleSelectionAnchorID = first.id
            } else if let focused = focusedSubtitleMatchID, !validIDs.contains(focused) {
                focusedSubtitleMatchID = rows.first(where: { selectedSubtitleMatchIDs.contains($0.id) })?.id ?? rows.first?.id
            }
            scheduleAutoPlan()
        } catch {
            subtitleSearchError = FailureText.plainReason(for: error)
            subtitleMatches = []
        }
    }

    func selectSubtitleMatch(_ row: FrameSubtitleMatchRow, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift),
           let anchorID = subtitleSelectionAnchorID,
           let anchorIndex = subtitleMatches.firstIndex(where: { $0.id == anchorID }),
           let targetIndex = subtitleMatches.firstIndex(where: { $0.id == row.id }) {
            let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            selectedSubtitleMatchIDs = Set(subtitleMatches[range].map(\.id))
        } else if modifiers.contains(.command) {
            if selectedSubtitleMatchIDs.contains(row.id) {
                if selectedSubtitleMatchIDs.count > 1 {
                    selectedSubtitleMatchIDs.remove(row.id)
                }
            } else {
                selectedSubtitleMatchIDs.insert(row.id)
            }
            subtitleSelectionAnchorID = row.id
        } else {
            selectedSubtitleMatchIDs = [row.id]
            subtitleSelectionAnchorID = row.id
        }
        focusedSubtitleMatchID = row.id
        previewSubtitleMatch(row)
        scheduleAutoPlan()
    }

    func selectAllSubtitleMatches() {
        selectedSubtitleMatchIDs = Set(subtitleMatches.map(\.id))
        if let first = subtitleMatches.first {
            focusedSubtitleMatchID = first.id
            subtitleSelectionAnchorID = first.id
            previewSubtitleMatch(first)
        }
        if subtitleMatches.count > 1 {
            trayMode = .contactSheet
        }
        scheduleAutoPlan(immediate: true)
    }

    func moveSubtitleSelection(by delta: Int) {
        guard !subtitleMatches.isEmpty else { return }
        let currentIndex = focusedSubtitleMatchID.flatMap { id in
            subtitleMatches.firstIndex(where: { $0.id == id })
        } ?? 0
        let nextIndex = min(subtitleMatches.count - 1, max(0, currentIndex + delta))
        let row = subtitleMatches[nextIndex]
        selectedSubtitleMatchIDs = [row.id]
        focusedSubtitleMatchID = row.id
        subtitleSelectionAnchorID = row.id
        previewSubtitleMatch(row)
        scheduleAutoPlan()
    }

    func commitFocusedSubtitleMatch() {
        guard let row = focusedSubtitleMatchRow else { return }
        previewSubtitleMatch(row)
        scheduleAutoPlan(immediate: true)
    }

    var focusedSubtitleMatchRow: FrameSubtitleMatchRow? {
        if let id = focusedSubtitleMatchID, let found = subtitleMatches.first(where: { $0.id == id }) {
            return found
        }
        return subtitleMatches.first(where: { selectedSubtitleMatchIDs.contains($0.id) }) ?? subtitleMatches.first
    }

    func toggleExpandedSubtitleContext(_ rowID: String) {
        if expandedSubtitleMatchIDs.contains(rowID) {
            expandedSubtitleMatchIDs.remove(rowID)
        } else {
            expandedSubtitleMatchIDs.insert(rowID)
        }
    }

    private func previewSubtitleMatch(_ row: FrameSubtitleMatchRow) {
        let adjustedAnchor = max(0, row.anchorTime(for: cueAnchor) + subtitleOffsetSeconds + targetOffsetSeconds)
        seekViewer(toSourceTime: adjustedAnchor)
    }

    // MARK: - Time Mode

    func usePlayheadForTime() {
        guard let workspace else { return }
        let t = currentClockTime(workspace: workspace)
        timeInputText = FrameSearch.timecode(t)
        timeParseError = nil
        scheduleAutoPlan(immediate: true)
    }

    func setRangeStartToPlayhead() {
        guard let workspace else { return }
        let t = currentClockTime(workspace: workspace)
        rangeStartText = FrameSearch.timecode(t)
        timeParseError = nil
        scheduleAutoPlan(immediate: true)
    }

    func setRangeEndToPlayhead() {
        guard let workspace else { return }
        let t = currentClockTime(workspace: workspace)
        rangeEndText = FrameSearch.timecode(t)
        timeParseError = nil
        scheduleAutoPlan(immediate: true)
    }

    func seekToTimeInput() {
        guard let workspace else { return }
        let parts = timeInputText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = parts.first, !first.isEmpty else {
            timeParseError = "Enter a time such as 12.5, 05:40.375, or 00:12:34.500."
            return
        }
        do {
            let seconds = try FrameSearch.seconds(first)
            timeParseError = nil
            if renderMode == .edited {
                workspace.stopTransport()
                workspace.scrub(to: seconds, precise: true)
            } else {
                seekViewer(toSourceTime: seconds)
            }
            scheduleAutoPlan(immediate: true)
        } catch {
            timeParseError = FailureText.plainReason(for: error)
        }
    }

    func addTimePointFromInput() {
        let tokens = timeInputText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            timeParseError = "Enter one or more comma-separated times."
            return
        }
        do {
            var added = false
            for token in tokens {
                let sec = try FrameSearch.seconds(token)
                let clamped = max(0, sec)
                if !timePoints.contains(where: { abs($0.seconds - clamped) < 0.0005 }) {
                    timePoints.append(FrameTimePointItem(label: FrameSearch.timecode(clamped), seconds: clamped))
                    added = true
                }
            }
            timePoints.sort { $0.seconds < $1.seconds }
            timeParseError = nil
            if added {
                scheduleAutoPlan(immediate: true)
            }
        } catch {
            timeParseError = FailureText.plainReason(for: error)
        }
    }

    func addPlayheadAsTimePoint() {
        guard let workspace else { return }
        let sec = currentClockTime(workspace: workspace)
        if !timePoints.contains(where: { abs($0.seconds - sec) < 0.0005 }) {
            timePoints.append(FrameTimePointItem(label: FrameSearch.timecode(sec), seconds: sec))
            timePoints.sort { $0.seconds < $1.seconds }
            scheduleAutoPlan(immediate: true)
        }
    }

    func removeTimePoint(_ id: UUID) {
        timePoints.removeAll { $0.id == id }
        scheduleAutoPlan(immediate: true)
    }

    func clearTimePoints() {
        timePoints.removeAll()
        scheduleAutoPlan(immediate: true)
    }

    // MARK: - Moments Mode

    var availableMoments: [Moment] {
        guard let workspace, let file = activeSourceURL else { return [] }
        let resolved = workspace.resolvedMoments(for: file).filter { $0.state != .dismissed }
        if momentsKeptOnly {
            return resolved.filter { $0.state == .kept }
        }
        return resolved
    }

    func syncMomentSelection() {
        let current = availableMoments
        let validIDs = Set(current.map(\.id))
        selectedMomentIDs = selectedMomentIDs.intersection(validIDs)
        if selectedMomentIDs.isEmpty, let first = current.first {
            selectedMomentIDs = [first.id]
            momentSelectionAnchorID = first.id
        }
    }

    func selectMomentRow(_ moment: Moment, modifiers: NSEvent.ModifierFlags) {
        let all = availableMoments
        if modifiers.contains(.shift),
           let anchorID = momentSelectionAnchorID,
           let aIdx = all.firstIndex(where: { $0.id == anchorID }),
           let bIdx = all.firstIndex(where: { $0.id == moment.id }) {
            let range = min(aIdx, bIdx)...max(aIdx, bIdx)
            selectedMomentIDs = Set(all[range].map(\.id))
        } else if modifiers.contains(.command) {
            if selectedMomentIDs.contains(moment.id) {
                if selectedMomentIDs.count > 1 {
                    selectedMomentIDs.remove(moment.id)
                }
            } else {
                selectedMomentIDs.insert(moment.id)
            }
            momentSelectionAnchorID = moment.id
        } else {
            selectedMomentIDs = [moment.id]
            momentSelectionAnchorID = moment.id
        }
        workspace?.selectMoment(moment.id)
        seekViewer(toSourceTime: moment.sourceTime.seconds)
        scheduleAutoPlan()
    }

    func selectAllMoments() {
        let all = availableMoments
        selectedMomentIDs = Set(all.map(\.id))
        if let first = all.first {
            momentSelectionAnchorID = first.id
            seekViewer(toSourceTime: first.sourceTime.seconds)
        }
        if all.count > 1 {
            trayMode = .contactSheet
        }
        scheduleAutoPlan(immediate: true)
    }

    func addMomentAtPlayhead() {
        guard let workspace else { return }
        workspace.addMoment(at: workspace.playhead)
        syncMomentSelection()
        if let addedID = workspace.selectedMomentID {
            selectedMomentIDs.insert(addedID)
        }
        scheduleAutoPlan(immediate: true)
    }

    func momentProjection(for moment: Moment) -> Moment.Projection? {
        guard let workspace, workspace.isSourceDurationReady else { return nil }
        let segments = workspace.grade.timeline.segments(sourceDuration: workspace.sourceDurationTime)
        return moment.projection(segments: segments)
    }

    // MARK: - Window Mode Availability & Normalization

    var availableWindowKinds: [FrameWindowKind] {
        var kinds: [FrameWindowKind]
        switch locateMode {
        case .subtitles:
            kinds = [.exact, .around, .duringCue]
        case .time:
            kinds = [.exact, .around, .range]
        case .moments:
            kinds = momentsScope == .wholeRange ? [.range] : [.exact, .around]
        }
        if pickMode.isSmart {
            kinds.removeAll { $0 == .exact }
            kinds.append(.wholeFilm)
        } else if renderMode == .source, kinds.first == .exact {
            kinds.insert(.sequence, at: 1)
        }
        return kinds
    }

    private func normalizeWindowKindForLocateMode() {
        let allowed = availableWindowKinds
        if !allowed.contains(windowKind) {
            switch locateMode {
            case .subtitles:
                windowKind = .around
            case .time:
                windowKind = .around
            case .moments:
                windowKind = momentsScope == .wholeRange ? .range : (pickMode.isSmart ? .around : .exact)
            }
        }
    }

    // MARK: - Smart Pick Media Pickers & Weights

    func chooseReferenceImagePanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a reference image to match visually."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        referenceImageURL = url.standardizedFileURL
        scheduleAutoPlan(immediate: true)
    }

    func addFavouriteImagesPanel(directories: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directories
        panel.canChooseDirectories = directories
        panel.allowsMultipleSelection = true
        if !directories {
            panel.allowedContentTypes = [.image]
        }
        panel.message = directories
            ? "Choose a folder of favourite reference stills."
            : "Choose favourite reference stills to guide Personal picks."
        guard panel.runModal() == .OK else { return }
        var existing = Set(favouriteImageURLs.map(\.standardizedFileURL))
        var updated = favouriteImageURLs
        let imageExts = Set(["png", "jpg", "jpeg", "heic", "tif", "tiff", "webp"])
        for url in panel.urls {
            let std = url.standardizedFileURL
            if directories {
                if let children = try? FileManager.default.contentsOfDirectory(
                    at: std,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        if imageExts.contains(child.pathExtension.lowercased()),
                           existing.insert(child.standardizedFileURL).inserted {
                            updated.append(child.standardizedFileURL)
                        }
                    }
                }
            } else if existing.insert(std).inserted {
                updated.append(std)
            }
        }
        favouriteImageURLs = updated
        scheduleAutoPlan(immediate: true)
    }

    func removeFavouriteURL(_ url: URL) {
        favouriteImageURLs.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        scheduleAutoPlan(immediate: true)
    }

    func clearFavouriteURLs() {
        favouriteImageURLs.removeAll()
        scheduleAutoPlan(immediate: true)
    }

    func resetSmartWeights() {
        weightQuality = 1.0
        weightRelevance = 1.0
        weightDiversity = 1.0
        weightProximity = 1.0
        candidateLimit = 600
        scheduleAutoPlan(immediate: true)
    }

    var hasNonDefaultWeights: Bool {
        abs(weightQuality - 1.0) > 0.01
            || abs(weightRelevance - 1.0) > 0.01
            || abs(weightDiversity - 1.0) > 0.01
            || abs(weightProximity - 1.0) > 0.01
            || candidateLimit != 600
    }

    func rollRandomSeed() {
        useRandomSampling = true
        seedText = String(UInt64.random(in: 1...999_999_999))
        scheduleAutoPlan(immediate: true)
    }

    // MARK: - Building Targets & Options for FrameFinder API

    func buildFrameOptions() -> FrameOptions {
        var options = FrameOptions()
        if windowKind == .exact {
            options.count = 1
        } else if pickMode == .perShot && uncappedPerShot {
            options.count = 0
        } else {
            options.count = max(1, pickCount)
        }
        if windowKind == .sequence { options.stepFrames = sequenceStep }
        options.distribution = windowKind == .sequence ? "uniform" : distribution.rawValue
        let trimmedSigma = sigmaText.trimmingCharacters(in: .whitespacesAndNewlines)
        if samplesInterval, distribution == .normal, let sigma = Double(trimmedSigma), sigma.isFinite, sigma > 0 {
            options.sigma = sigma
        } else {
            options.sigma = nil
        }
        if useRandomSampling && samplesInterval {
            let trimmedSeed = seedText.trimmingCharacters(in: .whitespacesAndNewlines)
            options.seed = UInt64(trimmedSeed) ?? 42
        } else {
            options.seed = nil
        }
        options.pick = pickMode.rawValue
        let trimmedVisual = visualPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        options.visual = pickMode == .visual && !trimmedVisual.isEmpty ? trimmedVisual : nil
        options.reference = pickMode == .visual ? referenceImageURL : nil
        options.favourites = pickMode == .personal ? favouriteImageURLs : []
        options.edited = (renderMode == .edited)
        options.includeFrameFX = (renderMode == .edited) && includeFrameFX
        options.format = outputFormat.rawValue
        options.includeText = includeTextInManifest
        options.limit = max(20, min(1200, candidateLimit))
        if pickMode.isSmart {
            guard let defaults = try? FrameRankPickMode.parse(options.pick).defaultWeights else { return options }
            var weights: [String: Double] = [:]
            if abs(weightQuality - 1.0) > 0.01 { weights["quality"] = weightQuality * defaults.quality }
            if abs(weightRelevance - 1.0) > 0.01 { weights["relevance"] = weightRelevance * defaults.relevance }
            if abs(weightDiversity - 1.0) > 0.01 { weights["diversity"] = weightDiversity * defaults.diversity }
            if abs(weightProximity - 1.0) > 0.01 { weights["proximity"] = weightProximity * defaults.proximity }
            if weights.values.contains(where: { $0 > 1 }) {
                let scale = weights.values.max() ?? 1
                weights = ["quality": (weights["quality"] ?? defaults.quality) / scale,
                           "relevance": (weights["relevance"] ?? defaults.relevance) / scale,
                           "diversity": (weights["diversity"] ?? defaults.diversity) / scale,
                           "proximity": (weights["proximity"] ?? defaults.proximity) / scale]
            }
            options.weights = weights
        }
        return options
    }

    func buildTargets() throws -> [FrameTarget] {
        if windowKind == .around && beforeSeconds + (symmetricWindow ? beforeSeconds : afterSeconds) <= 0 {
            throw LuttyError.message("Choose a positive window or Exact.")
        }
        if windowKind == .wholeFilm && pickMode.isSmart {
            return []
        }

        let before = max(0, beforeSeconds)
        let after = max(0, symmetricWindow ? beforeSeconds : afterSeconds)

        switch locateMode {
        case .subtitles:
            let chosen = subtitleMatches.filter { selectedSubtitleMatchIDs.contains($0.id) }
            guard !chosen.isEmpty else { return [] }
            return chosen.map { row in
                let shiftedStart = row.start + subtitleOffsetSeconds
                let shiftedEnd = row.end + subtitleOffsetSeconds
                let baseAnchor: Double = switch cueAnchor {
                case .start: shiftedStart
                case .middle: (shiftedStart + shiftedEnd) * 0.5
                case .end: shiftedEnd
                }
                let anchor = baseAnchor + targetOffsetSeconds
                var target = FrameTarget(time: anchor)
                target.cueIDs = row.cueIDs
                target.label = row.text
                target.sourceTime = true
                switch windowKind {
                case .exact, .sequence:
                    target.start = nil
                    target.end = nil
                case .around:
                    let lo = anchor - before
                    let hi = max(lo + 0.001, anchor + after)
                    target.start = lo
                    target.end = hi
                case .duringCue:
                    let lo = shiftedStart + targetOffsetSeconds
                    let hi = max(lo + 0.001, shiftedEnd + targetOffsetSeconds)
                    target.start = lo
                    target.end = hi
                case .range, .wholeFilm:
                    target.start = shiftedStart
                    target.end = max(shiftedStart + 0.001, shiftedEnd)
                }
                return target
            }

        case .time:
            let useSourceClock = (renderMode == .source)
            if windowKind == .range {
                let startSec = try FrameSearch.seconds(rangeStartText)
                let endSec = try FrameSearch.seconds(rangeEndText)
                guard endSec > startSec else {
                    throw LuttyError.message("Range end time must be after start time.")
                }
                let mid = (startSec + endSec) * 0.5 + targetOffsetSeconds
                var target = FrameTarget(time: mid)
                target.start = startSec + targetOffsetSeconds
                target.end = endSec + targetOffsetSeconds
                target.label = "\(FrameSearch.timecode(startSec))–\(FrameSearch.timecode(endSec))"
                target.sourceTime = useSourceClock
                return [target]
            }

            let points: [Double]
            if !timePoints.isEmpty {
                points = timePoints.map(\.seconds)
            } else {
                let tokens = timeInputText
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !tokens.isEmpty else {
                    throw LuttyError.message("Enter a time or range.")
                }
                points = try tokens.map { try FrameSearch.seconds($0) }
            }

            return points.enumerated().map { index, rawPoint in
                let point = rawPoint + targetOffsetSeconds
                var target = FrameTarget(time: point)
                if windowKind == .sequence, timePoints.indices.contains(index),
                   let saved = timePoints[index].savedTarget {
                    // Keep cue IDs and labels so Regenerate can match the original pinned row.
                    target.cueIDs = saved.cueIDs
                    target.label = saved.label
                } else {
                    target.label = FrameSearch.timecode(point)
                }
                target.sourceTime = useSourceClock
                if windowKind == .around && (before > 0 || after > 0) {
                    let lo = point - before
                    let hi = max(lo + 0.001, point + after)
                    target.start = lo
                    target.end = hi
                } else {
                    target.start = nil
                    target.end = nil
                }
                return target
            }

        case .moments:
            let chosen = availableMoments.filter { selectedMomentIDs.contains($0.id) }
            guard !chosen.isEmpty else { return [] }
            return chosen.map { moment in
                let point = moment.sourceTime.seconds + targetOffsetSeconds
                var target = FrameTarget(time: point)
                target.label = moment.label?.isEmpty == false
                    ? moment.label
                    : "Moment \(FrameSearch.timecode(moment.sourceTime.seconds))"
                target.sourceTime = true
                if momentsScope == .wholeRange || windowKind == .range {
                    let lo = moment.sourceStart.seconds + targetOffsetSeconds
                    let hi = max(lo + 0.001, moment.sourceEnd.seconds + targetOffsetSeconds)
                    target.start = lo
                    target.end = hi
                } else if windowKind == .around && (before > 0 || after > 0) {
                    let lo = point - before
                    let hi = max(lo + 0.001, point + after)
                    target.start = lo
                    target.end = hi
                } else {
                    target.start = nil
                    target.end = nil
                }
                return target
            }
        }
    }

    // MARK: - Planning & Reviewed Row Preservation

    func scheduleAutoPlan(immediate: Bool = false) {
        guard isOpen else { return }
        planDebounceTask?.cancel()
        if immediate {
            runPlan(preservePinned: true, askIfReviewed: false)
            return
        }
        planDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled else { return }
            self.runPlan(preservePinned: true, askIfReviewed: false)
        }
    }

    func requestRegeneratePlan() {
        let pinnedCount = reviewItems.count(where: \.pinned)
        let manualCount = reviewItems.count(where: { $0.manuallyReplaced || !$0.included || $0.pinned })
        if manualCount > 0 {
            regeneratePrompt = FrameRegeneratePrompt(reviewedCount: manualCount, pinnedCount: pinnedCount)
        } else {
            runPlan(preservePinned: false, askIfReviewed: false)
        }
    }

    func confirmRegenerate(keepPinned: Bool) {
        regeneratePrompt = nil
        if !keepPinned {
            for signature in currentTargetSignatures {
                reviewedRowsBySignature.removeValue(forKey: signature)
            }
            hasAnyManualReviewEdits = false
        }
        runPlan(preservePinned: keepPinned, askIfReviewed: false, forceRecompute: true)
    }

    func cancelRegeneratePrompt() {
        regeneratePrompt = nil
    }

    private var currentTargetSignatures: [String] {
        guard let plan = currentPlan else { return [] }
        return plan.targets.enumerated().map { Self.targetSignature($0.element, index: $0.offset) }
    }

    private static func targetSignature(_ target: FrameTarget, index: Int) -> String {
        if !target.cueIDs.isEmpty {
            return "cues:\(target.cueIDs.map(String.init).joined(separator: ","))"
        }
        if let label = target.label, !label.isEmpty {
            return "label:\(label):\(target.time.bitPattern)"
        }
        return "target:\(index):\(target.time.bitPattern)"
    }

    private func snapshotCurrentReviewedRows() {
        guard currentPlan != nil, !reviewItems.isEmpty else { return }
        let grouped = Dictionary(grouping: reviewItems, by: \.targetSignature)
        for (sig, items) in grouped {
            let modified = items.contains { $0.pinned || $0.manuallyReplaced || !$0.included }
            if modified {
                reviewedRowsBySignature[sig] = FrameReviewedRowSnapshot(
                    signature: sig,
                    items: items,
                    hasManualChanges: true
                )
            } else {
                reviewedRowsBySignature.removeValue(forKey: sig)
            }
        }
    }

    func runPlan(preservePinned: Bool = true, askIfReviewed: Bool = false, forceRecompute: Bool = false) {
        guard isOpen, let workspace, let source = activeSourceURL else { return }
        if askIfReviewed {
            let modified = reviewItems.count(where: { $0.pinned || $0.manuallyReplaced || !$0.included })
            if modified > 0 {
                regeneratePrompt = FrameRegeneratePrompt(
                    reviewedCount: modified,
                    pinnedCount: reviewItems.count(where: \.pinned)
                )
                return
            }
        }

        if preservePinned { snapshotCurrentReviewedRows() }
        replayedPlanURL = nil
        planTask?.cancel()
        planning = false

        let targets: [FrameTarget]
        do {
            targets = try buildTargets()
            timeParseError = nil
        } catch {
            timeParseError = FailureText.plainReason(for: error)
            planError = FailureText.plainReason(for: error)
            return
        }

        if targets.isEmpty && !(windowKind == .wholeFilm && pickMode.isSmart) {
            planTask?.cancel()
            planning = false
            planError = nil
            currentPlan = nil
            reviewItems = []
            inspectedPickID = nil
            return
        }

        var options = buildFrameOptions()
        // Keep dialogue available for review. The delivery step strips it unless requested.
        options.includeText = true
        let renderGrade = preparedGrade(for: source, workspace: workspace)

        planTask?.cancel()
        planning = true
        planError = nil
        planWarningsDismissed = false

        planTask = Task { [weak self] in
            do {
                var plan = try await FrameFinder.plan(
                    source: source,
                    grade: renderGrade,
                    targets: targets,
                    options: options
                )
                guard let self, !Task.isCancelled, self.activeSourceURL == source else { return }
                // Use the latest delivery settings if they changed during ranking.
                self.treatment.apply(to: &plan.options)
                plan.options.credit = self.activeCredit
                if self.locateMode == .subtitles && self.windowKind != .wholeFilm {
                    switch self.selectedSubtitleSource {
                    case .externalFile(let file): plan.track = file.path
                    case .embeddedTrack(let id, _, _): plan.track = "stream \(id)"
                    case .none: break
                    }
                }
                if self.locateMode == .time && self.windowKind == .sequence {
                    plan.track = self.timePoints.first(where: { $0.savedTrack != nil })?.savedTrack
                }
                self.applyPlannedResult(plan, preserveReviewed: preservePinned, forceRecompute: forceRecompute)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.planning = false
                self.planError = FailureText(doing: "find frames", error: error).text
            }
        }
    }

    private func applyPlannedResult(_ plan: FramePlan, preserveReviewed: Bool, forceRecompute: Bool) {
        planning = false
        planError = nil
        if currentPlan?.identity != plan.identity || currentPlan?.options.edited != plan.options.edited || currentPlan?.track != plan.track {
            reviewedRowsBySignature.removeAll()
        }
        currentPlan = plan
        planRevision += 1

        var nextItems: [FrameReviewItem] = []
        var nextID = (plan.picks.map(\.id).max() ?? 0) + 1

        let signaturesByGroup: [Int: String] = Dictionary(
            uniqueKeysWithValues: plan.targets.enumerated().map { ($0.offset, Self.targetSignature($0.element, index: $0.offset)) }
        )

        var usedSignatures = Set<String>()
        for pick in plan.picks {
            let groupIndex = pick.groups.first ?? 0
            let signature = signaturesByGroup[groupIndex] ?? "whole:\(groupIndex)"
            if preserveReviewed, !forceRecompute, let saved = reviewedRowsBySignature[signature], saved.hasManualChanges {
                if usedSignatures.insert(signature).inserted {
                    for item in saved.items {
                        var copy = item.pick
                        copy.id = nextID
                        copy.groups = [groupIndex]
                        nextID += 1
                        nextItems.append(FrameReviewItem(id: copy.id, pick: copy, included: item.included,
                            pinned: item.pinned, manuallyReplaced: item.manuallyReplaced, targetSignature: signature))
                    }
                }
                continue
            }
            nextItems.append(
                FrameReviewItem(
                    id: pick.id,
                    pick: pick,
                    included: true,
                    pinned: false,
                    manuallyReplaced: false,
                    targetSignature: signature
                )
            )
        }

        // If forceRecompute with keepPinned, merge pinned picks back into their matching row signatures.
        if preserveReviewed && forceRecompute {
            for (groupIndex, signature) in signaturesByGroup {
                guard let saved = reviewedRowsBySignature[signature] else { continue }
                let pinned = saved.items.filter(\.pinned)
                for pinnedItem in pinned {
                    let existing = nextItems.firstIndex {
                        $0.targetSignature == signature
                            && abs($0.pick.time - pinnedItem.pick.time) < 0.002
                    }
                    if let existing {
                        nextItems[existing].pinned = true
                        nextItems[existing].included = pinnedItem.included
                    } else {
                        var copy = pinnedItem.pick
                        copy.id = nextID
                        copy.groups = [groupIndex]
                        nextID += 1
                        nextItems.append(
                            FrameReviewItem(
                                id: copy.id,
                                pick: copy,
                                included: pinnedItem.included,
                                pinned: true,
                                manuallyReplaced: pinnedItem.manuallyReplaced,
                                targetSignature: signature
                            )
                        )
                    }
                }
            }
            nextItems.sort {
                let g0 = $0.pick.groups.first ?? 0
                let g1 = $1.pick.groups.first ?? 0
                if g0 != g1 { return g0 < g1 }
                return $0.pick.time < $1.pick.time
            }
        }

        reviewItems = nextItems
        if let inspected = inspectedPickID, !reviewItems.contains(where: { $0.id == inspected }) {
            inspectedPickID = reviewItems.first?.id
        } else if inspectedPickID == nil {
            inspectedPickID = reviewItems.first?.id
        }

        // Automatically switch to Contact Sheet when planning multiple targets for clarity.
        if plan.targets.count > 1 && trayMode == .strip {
            trayMode = .contactSheet
        }

        refreshPreviews(for: plan)
    }

    // MARK: - Preview Thumbnail Loader

    private func cacheKey(planIdentity: String, pick: FramePick) -> String {
        "\(planIdentity)|\(pick.value)/\(pick.timescale)|\(renderMode.rawValue)|\(includeFrameFX)"
    }

    private func refreshPreviews(for plan: FramePlan, debounce: Bool = false) {
        cancelPreviewTasks()
        guard let workspace, let source = activeSourceURL else { return }
        let renderGrade = preparedGrade(for: source, workspace: workspace)
        let itemsToLoad = reviewItems

        var immediateImages: [Int: NSImage] = [:]
        var pending: [FrameReviewItem] = []
        for item in itemsToLoad {
            let key = cacheKey(planIdentity: plan.identity, pick: item.pick)
            if let cached = thumbnailCache[key] {
                immediateImages[item.id] = cached
            } else {
                pending.append(item)
            }
        }
        previewImages = immediateImages
        loadingPreviewIDs = Set(pending.map(\.id))

        let revision = planRevision
        // Keep the prepared grade and sequential decoder for this review pass.
        let batchTask = Task { [weak self] in
            guard !pending.isEmpty else { return }
            if debounce {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            let session: FrameSession
            do {
                session = try await FrameSession(source, grade: renderGrade, plan: plan)
            } catch {
                guard let self, !Task.isCancelled, self.planRevision == revision else { return }
                if plan.options.credit != nil || plan.options.filmLook != nil || plan.options.bookLook != nil {
                    self.exportError = FailureText.plainReason(for: error)
                } else { self.planError = FailureText(doing: "show these frames", error: error).text }
                self.loadingPreviewIDs = []
                return
            }
            for item in pending {
                guard let self, !Task.isCancelled, self.planRevision == revision else { return }
                let pick = item.pick
                do {
                    let cgImage = try await session.preview(pick, longEdge: 320)
                    guard !Task.isCancelled, self.planRevision == revision else { return }
                    let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    let key = self.cacheKey(planIdentity: plan.identity, pick: pick)
                    if self.thumbnailCache.count >= self.maxCachedThumbnails {
                        self.thumbnailCache.removeAll(keepingCapacity: true)
                    }
                    self.thumbnailCache[key] = nsImage
                    self.previewImages[item.id] = nsImage
                    self.loadingPreviewIDs.remove(item.id)
                } catch {
                    guard !Task.isCancelled, self.planRevision == revision else { return }
                    self.loadingPreviewIDs.remove(item.id)
                }
            }
        }
        previewTasks[-1] = batchTask
    }

    private func reloadSinglePreview(for item: FrameReviewItem) {
        guard let workspace, let source = activeSourceURL, let plan = currentPlan else { return }
        previewTasks[item.id]?.cancel()
        loadingPreviewIDs.insert(item.id)
        let renderGrade = preparedGrade(for: source, workspace: workspace)
        let pick = item.pick
        let revision = planRevision

        previewTasks[item.id] = Task { [weak self] in
            do {
                let cgImage = try await FrameFinder.preview(
                    source: source,
                    grade: renderGrade,
                    plan: plan,
                    pick: pick,
                    longEdge: 320
                )
                guard let self, !Task.isCancelled, self.planRevision == revision else { return }
                let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                let key = self.cacheKey(planIdentity: plan.identity, pick: pick)
                self.thumbnailCache[key] = nsImage
                self.previewImages[item.id] = nsImage
                self.loadingPreviewIDs.remove(item.id)
                self.previewTasks.removeValue(forKey: item.id)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.loadingPreviewIDs.remove(item.id)
                self.previewTasks.removeValue(forKey: item.id)
            }
        }
    }

    // MARK: - Review Interactions

    var includedItems: [FrameReviewItem] {
        reviewItems.filter(\.included)
    }

    /// Unique export count accounting for identical resolved frame timestamps.
    var uniqueIncludedCount: Int {
        Set(includedItems.map(\.pick.time)).count
    }

    var inspectedItem: FrameReviewItem? {
        guard let id = inspectedPickID else { return reviewItems.first }
        return reviewItems.first(where: { $0.id == id }) ?? reviewItems.first
    }

    var candidateRowGroups: [FrameCandidateRowGroup] {
        let targets = currentPlan?.targets ?? []
        if targets.isEmpty {
            return reviewItems.isEmpty ? [] : [
                FrameCandidateRowGroup(
                    id: "whole",
                    groupIndex: 0,
                    title: pickMode == .sample ? "Frames" : "Whole Film · \(pickMode.title)",
                    timeSummary: "\(reviewItems.count) candidates",
                    items: reviewItems
                ),
            ]
        }
        return targets.enumerated().compactMap { index, target in
            let rowItems = reviewItems.filter { $0.pick.groups.contains(index) || ($0.pick.groups.isEmpty && index == 0) }
            guard !rowItems.isEmpty else { return nil }
            let label = target.label?.isEmpty == false ? target.label! : "Target \(index + 1)"
            let timeSummary: String
            if let s = target.start, let e = target.end {
                timeSummary = "\(FrameSearch.timecode(s)) – \(FrameSearch.timecode(e))"
            } else {
                timeSummary = FrameSearch.timecode(target.time)
            }
            return FrameCandidateRowGroup(
                id: "group:\(index):\(Self.targetSignature(target, index: index))",
                groupIndex: index,
                title: label,
                timeSummary: timeSummary,
                items: rowItems
            )
        }
    }

    func inspectCandidate(_ id: Int) {
        inspectedPickID = id
        if let item = reviewItems.first(where: { $0.id == id }) {
            seekViewer(toPick: item.pick)
        }
    }

    func toggleInclude(_ id: Int) {
        guard let idx = reviewItems.firstIndex(where: { $0.id == id }) else { return }
        reviewItems[idx].included.toggle()
        hasAnyManualReviewEdits = true
        snapshotCurrentReviewedRows()
    }

    func togglePin(_ id: Int) {
        guard let idx = reviewItems.firstIndex(where: { $0.id == id }) else { return }
        reviewItems[idx].pinned.toggle()
        if reviewItems[idx].pinned {
            reviewItems[idx].included = true
        }
        hasAnyManualReviewEdits = true
        snapshotCurrentReviewedRows()
    }

    func selectAllCandidates() {
        for idx in reviewItems.indices {
            reviewItems[idx].included = true
        }
        snapshotCurrentReviewedRows()
    }

    func selectNoCandidates() {
        for idx in reviewItems.indices {
            reviewItems[idx].included = false
        }
        hasAnyManualReviewEdits = true
        snapshotCurrentReviewedRows()
    }

    /// Keeps one best/pinned/inspected/middle pick per target row and unchecks the rest.
    func keepOnePerRow() {
        let groups = candidateRowGroups
        guard !groups.isEmpty else { return }
        var keptIDs = Set<Int>()
        for group in groups {
            if let pinned = group.items.first(where: \.pinned) {
                keptIDs.insert(pinned.id)
            } else if let inspectedID = inspectedPickID,
                      let inspected = group.items.first(where: { $0.id == inspectedID }) {
                keptIDs.insert(inspected.id)
            } else if let topScored = group.items.max(by: { ($0.pick.score ?? -1) < ($1.pick.score ?? -1) }),
                      topScored.pick.score != nil {
                keptIDs.insert(topScored.id)
            } else if !group.items.isEmpty {
                let middle = group.items[group.items.count / 2]
                keptIDs.insert(middle.id)
            }
        }
        for idx in reviewItems.indices {
            reviewItems[idx].included = keptIDs.contains(reviewItems[idx].id)
        }
        hasAnyManualReviewEdits = true
        snapshotCurrentReviewedRows()
        noticeMessage = "Kept \(keptIDs.count) \(keptIDs.count == 1 ? "frame" : "frames"), one per row."
    }

    func stepInspectedFrame(by delta: Int) {
        workspace?.step(delta)
    }

    /// Replaces the inspected candidate tile with the current playhead's exact displayed frame.
    func replaceInspectedWithPlayhead() {
        guard let workspace, let id = inspectedPickID,
              let idx = reviewItems.firstIndex(where: { $0.id == id }) else { return }
        let displayedCMTime = workspace.currentDisplayedFrameCMTime
            ?? TimelineEdits.roundedTime(workspace.playhead, scale: 60_000)
        let editedSeconds = max(0, displayedCMTime.seconds)
        let sourceSeconds: Double
        if workspace.grade.timeline.hasEdits {
            sourceSeconds = workspace.grade.timeline.sourceTime(
                at: editedSeconds,
                sourceDuration: workspace.sourceDuration
            ) ?? editedSeconds
        } else {
            sourceSeconds = editedSeconds
        }
        let targetClockSeconds = (renderMode == .edited) ? editedSeconds : sourceSeconds
        guard let source = activeSourceURL, !planning else { return }
        let revision = planRevision
        let grade = preparedGrade(for: source, workspace: workspace)
        let options = FrameOptions(count: 1, edited: renderMode == .edited, includeFrameFX: includeFrameFX)
        planTask?.cancel()
        planning = true
        planTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.planning = false } }
            do {
                let exact = try await FrameFinder.plan(source: source, grade: grade,
                    targets: [FrameTarget(time: targetClockSeconds)], options: options)
                guard !Task.isCancelled, self.planRevision == revision, self.activeSourceURL == source,
                      self.reviewItems.indices.contains(idx), self.reviewItems[idx].id == id,
                      var pick = exact.picks.first else { return }
                pick.id = id
                pick.groups = self.reviewItems[idx].pick.groups
                pick.reasons = ["manual"]
                self.reviewItems[idx].pick = pick
                self.reviewItems[idx].included = true
                self.reviewItems[idx].pinned = true
                self.reviewItems[idx].manuallyReplaced = true
                self.hasAnyManualReviewEdits = true
                self.snapshotCurrentReviewedRows()
                self.reloadSinglePreview(for: self.reviewItems[idx])
                self.noticeMessage = "Replaced frame with playhead at \(FrameSearch.timecode(pick.time))."
            } catch {
                if !Task.isCancelled { self.planError = FailureText(doing: "replace the frame", error: error).text }
            }
        }
    }

    // MARK: - Ruler Helpers

    struct RulerSummary: Sendable {
        let spanStart: Double
        let spanEnd: Double
        let cueStart: Double?
        let cueEnd: Double?
        let windowStart: Double
        let windowEnd: Double
        let anchorTime: Double
        let isDraggable: Bool
    }

    var activeRulerSummary: RulerSummary? {
        let dur = max(0.001, activeDuration)
        let before = max(0, beforeSeconds)
        let after = max(0, symmetricWindow ? beforeSeconds : afterSeconds)

        var cueRange: (Double, Double)? = nil
        var anchor: Double = 0
        var winStart: Double = 0
        var winEnd: Double = 0
        var draggable = false

        switch locateMode {
        case .subtitles:
            guard let row = focusedSubtitleMatchRow else { return nil }
            let cs = max(0, row.start + subtitleOffsetSeconds)
            let ce = max(cs, row.end + subtitleOffsetSeconds)
            cueRange = (cs, ce)
            let baseAnchor: Double = switch cueAnchor {
            case .start: cs
            case .middle: (cs + ce) * 0.5
            case .end: ce
            }
            anchor = max(0, baseAnchor + targetOffsetSeconds)
            switch windowKind {
            case .exact, .sequence:
                winStart = anchor
                winEnd = anchor
            case .around:
                winStart = max(0, anchor - before)
                winEnd = min(dur, anchor + after)
                draggable = true
            case .duringCue:
                winStart = max(0, cs + targetOffsetSeconds)
                winEnd = min(dur, ce + targetOffsetSeconds)
            case .range, .wholeFilm:
                winStart = 0
                winEnd = dur
            }
        case .time:
            if windowKind == .range {
                let s = (try? FrameSearch.seconds(rangeStartText)) ?? 0
                let e = (try? FrameSearch.seconds(rangeEndText)) ?? min(dur, s + 5)
                winStart = max(0, min(dur, s))
                winEnd = max(winStart, min(dur, e))
                anchor = (winStart + winEnd) * 0.5
                draggable = true
            } else if windowKind == .wholeFilm {
                winStart = 0
                winEnd = dur
                anchor = dur * 0.5
            } else {
                let firstToken = timeInputText.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let parsed = timePoints.first?.seconds ?? (try? FrameSearch.seconds(firstToken)) ?? 0
                anchor = max(0, min(dur, parsed + targetOffsetSeconds))
                if windowKind == .around {
                    winStart = max(0, anchor - before)
                    winEnd = min(dur, anchor + after)
                    draggable = true
                } else {
                    winStart = anchor
                    winEnd = anchor
                }
            }
        case .moments:
            guard let moment = availableMoments.first(where: { selectedMomentIDs.contains($0.id) }) ?? availableMoments.first else {
                return nil
            }
            let ms = max(0, moment.sourceStart.seconds + targetOffsetSeconds)
            let me = min(dur, max(ms, moment.sourceEnd.seconds + targetOffsetSeconds))
            cueRange = (ms, me)
            anchor = max(0, min(dur, moment.sourceTime.seconds + targetOffsetSeconds))
            if momentsScope == .wholeRange || windowKind == .range {
                winStart = ms
                winEnd = me
            } else if windowKind == .around {
                winStart = max(0, anchor - before)
                winEnd = min(dur, anchor + after)
                draggable = true
            } else if windowKind == .wholeFilm {
                winStart = 0
                winEnd = dur
            } else {
                winStart = anchor
                winEnd = anchor
            }
        }

        // A stride spans a variable duration. Draw only the actual presentation times.
        if windowKind == .sequence, let plan = currentPlan, plan.options.stepFrames != nil,
           let group = plan.targets.firstIndex(where: { abs($0.time - anchor) < 0.000001 }) {
            let times = reviewItems.compactMap { $0.pick.groups.contains(group) ? $0.pick.time : nil }
            winStart = times.min() ?? anchor
            winEnd = times.max() ?? anchor
        }
        let coreLo = min(winStart, cueRange?.0 ?? winStart, anchor)
        let coreHi = max(winEnd, cueRange?.1 ?? winEnd, anchor)
        let coreWidth = max(2.0, coreHi - coreLo)
        let pad = min(dur * 0.25, max(1.0, coreWidth * 0.25))
        let spanStart = max(0, coreLo - pad)
        let spanEnd = min(dur, max(spanStart + 0.5, coreHi + pad))
        return RulerSummary(
            spanStart: spanStart,
            spanEnd: spanEnd,
            cueStart: cueRange?.0,
            cueEnd: cueRange?.1,
            windowStart: winStart,
            windowEnd: winEnd,
            anchorTime: anchor,
            isDraggable: draggable
        )
    }

    func applyRulerEndpointDrag(leading: Bool, toSeconds seconds: Double) {
        guard let summary = activeRulerSummary else { return }
        let clamped = max(0, min(activeDuration, seconds))
        if locateMode == .time && windowKind == .range {
            if leading {
                let bounded = min(clamped, max(0, summary.windowEnd - 0.1))
                rangeStartText = FrameSearch.timecode(bounded)
            } else {
                let bounded = max(clamped, summary.windowStart + 0.1)
                rangeEndText = FrameSearch.timecode(bounded)
            }
            scheduleAutoPlan()
        } else if windowKind == .around {
            symmetricWindow = false
            if leading {
                beforeSeconds = max(0, (summary.anchorTime - clamped).roundedToHundredths)
            } else {
                afterSeconds = max(0, (clamped - summary.anchorTime).roundedToHundredths)
            }
        }
    }

    // MARK: - Delivery, Export, Save/Load Plan & Copy CLI

    func treatmentComparison() -> FrameTreatmentComparison? {
        guard let workspace, let source = activeSourceURL, let plan = currentPlan,
              let item = inspectedItem, !planning else { return nil }
        return FrameTreatmentComparison(source: source, plan: plan, pick: item.pick,
                                        grade: preparedGrade(for: source, workspace: workspace))
    }

    var activeCredit: FrameCredit? {
        var result = credit
        result.title = credit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.title.isEmpty { result.creditFont = nil }
        if !result.hasSubtitles { result.subtitleFont = nil }
        return result.hasSubtitles || !result.title.isEmpty ? result : nil
    }

    var creditSource: FrameSubtitleSourceOption {
        if let url = credit.sidecar { return .externalFile(url) }
        if let id = credit.track {
            let track = embeddedTracks.first { $0.id == id }
            return .embeddedTrack(id: id, language: track?.language ?? "", codec: track?.codec ?? "")
        }
        return .none
    }

    var availableCreditSources: [FrameSubtitleSourceOption] {
        var options = availableSubtitleSources
        if !options.contains(creditSource) { options.append(creditSource) }
        return options
    }

    func selectCreditSource(_ source: FrameSubtitleSourceOption) {
        let file: URL?
        let track: Int?
        switch source {
        case .externalFile(let url): (file, track) = (url, nil)
        case .embeddedTrack(let id, _, _): (file, track) = (nil, id)
        case .none: (file, track) = (nil, nil)
        }
        credit = FrameCredit(title: credit.title, scale: credit.scale,
                             subtitleOffset: source == .none ? 0 : subtitleOffsetSeconds, sidecar: file, track: track,
                             creditFont: credit.creditFont, subtitleFont: credit.subtitleFont)
    }

    func chooseDestinationDirectoryPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder for the frames you export."
        panel.directoryURL = destinationDirectory ?? activeSourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destinationDirectory = url.standardizedFileURL
    }

    func chooseCustomSheetPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg, .png]
        let stem = activeSourceURL?.deletingPathExtension().lastPathComponent ?? "frames"
        panel.nameFieldStringValue = "\(stem)-sheet.jpg"
        panel.directoryURL = destinationDirectory ?? activeSourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        useSheet(url)
    }

    private func useSheet(_ url: URL) {
        let sheet = url.standardizedFileURL
        customSheetURL = sheet
        sheetToReplace = FileManager.default.fileExists(atPath: sheet.path) ? sheet : nil
    }

    private func buildExportablePlan() -> FramePlan? {
        guard var plan = currentPlan else { return nil }
        plan.options.format = outputFormat.rawValue
        plan.options.includeText = includeTextInManifest
        var rows = [Double: Int]()
        plan.picks = []
        for item in includedItems {
            let pick = item.pick
            if let row = rows[pick.time] {
                plan.picks[row].groups = Array(Set(plan.picks[row].groups + pick.groups)).sorted()
            } else {
                rows[pick.time] = plan.picks.count
                plan.picks.append(pick)
            }
        }
        plan.picks.sort { $0.time < $1.time }
        return plan
    }

    var primaryExportTitle: String {
        let count = uniqueIncludedCount
        if sheetOnly {
            // Asks where to save, unless a place was already chosen.
            return customSheetURL == nil ? "Export Contact Sheet…" : "Export Contact Sheet"
        }
        return switch count {
        case 0: "Export Frames"
        case 1: "Export 1 Frame"
        default: "Export \(count) Frames"
        }
    }

    /// What Export will save and where: "PNG · full size · Pictures/Lutty Frames".
    var exportConsequence: String {
        if sheetOnly {
            let frames = uniqueIncludedCount == 1 ? "1 frame" : "\(uniqueIncludedCount) frames"
            return "\(frames) on one sheet" + (customSheetURL.map { " · \(Self.shortPath($0))" } ?? "")
        }
        var parts = [outputFormat.title, "full size"]
        if includeContactSheet { parts.append("contact sheet") }
        if let destinationDirectory { parts.append(Self.shortPath(destinationDirectory)) }
        return parts.joined(separator: " · ")
    }

    /// The last two parts of a path, which is enough to recognise a folder.
    private static func shortPath(_ url: URL) -> String {
        url.standardizedFileURL.pathComponents.filter { $0 != "/" }.suffix(2).joined(separator: "/")
    }

    /// Warnings worth a yellow banner. How frames were matched is only a note.
    var planProblems: [String] {
        currentPlan?.warnings.filter { $0 != FramePlan.subjectMatchingNote } ?? []
    }

    var planNote: String? {
        currentPlan?.warnings.first { $0 == FramePlan.subjectMatchingNote }
    }

    var canExport: Bool {
        !exporting && !planning && planError == nil && activeSourceURL != nil && currentPlan != nil && uniqueIncludedCount > 0
    }

    func startExport() {
        guard let workspace, let source = activeSourceURL, let exportPlan = buildExportablePlan() else { return }
        if let reason = workspace.rawPictureUnavailableReason(for: source) {
            exportError = reason
            return
        }
        guard !exportPlan.picks.isEmpty else {
            exportError = "Choose at least one frame to export."
            return
        }

        let targetDir: URL?
        let targetSheet: URL?

        if sheetOnly {
            if let custom = customSheetURL {
                targetSheet = custom
            } else {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.jpeg, .png]
                panel.nameFieldStringValue = "\(source.deletingPathExtension().lastPathComponent)-contact-sheet.jpg"
                panel.directoryURL = destinationDirectory ?? source.deletingLastPathComponent()
                guard panel.runModal() == .OK, let chosen = panel.url else { return }
                useSheet(chosen)
                targetSheet = customSheetURL
            }
            targetDir = nil
        } else {
            let folder: URL
            if let existing = destinationDirectory {
                folder = existing
            } else {
                let fallback = workspace.mainExportDestination ?? workspace.defaultExportDirectory(for: source, batch: false)
                destinationDirectory = fallback
                folder = fallback
            }
            targetDir = folder
            if includeContactSheet {
                targetSheet = customSheetURL ?? folder.appending(path: "\(source.deletingPathExtension().lastPathComponent)-contact-sheet.jpg")
            } else {
                targetSheet = nil
            }
        }

        let replacing = targetSheet == sheetToReplace ? sheetToReplace : nil
        let uniqueCount = uniqueIncludedCount
        let renderGrade = preparedGrade(for: source, workspace: workspace)
        exportError = nil
        lastExportCompletion = nil
        exportedCount = 0
        exportTotal = uniqueCount
        exporting = true

        let jobTitle = sheetOnly ? "Export Contact Sheet" : "Export \(uniqueCount) \(uniqueCount == 1 ? "Frame" : "Frames")"
        let detail = targetSheet?.lastPathComponent ?? targetDir?.lastPathComponent ?? source.lastPathComponent

        let jobID = workspace.jobs.start(
            jobTitle,
            kind: .export,
            detail: detail,
            outputURL: targetSheet ?? targetDir,
            scope: source.lastPathComponent,
            sourceDestination: .exportQueue,
            cancellation: { [weak self] in
                self?.exportTask?.cancel()
            }
        )

        let task = Task { [weak self] in
            do {
                if let targetDir {
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                }
                let resultPlan = try await FrameFinder.export(
                    source: source,
                    grade: renderGrade,
                    plan: exportPlan,
                    directory: targetDir,
                    sheet: targetSheet,
                    numbersSheet: true,
                    savePlan: nil,
                    replacing: replacing,
                    dryRun: false,
                    progress: { [weak self] done, total in
                        await self?.noteExported(done, of: total, job: jobID)
                    }
                )
                guard let self else { return }
                let writtenFiles: [URL] = if let targetDir {
                    resultPlan.picks.compactMap { pick in
                        pick.filename.isEmpty ? nil : targetDir.appending(path: pick.filename)
                    }
                } else {
                    []
                }
                let writtenSheet = targetSheet.map {
                    replacing == nil ? FrameFinder.numbered($0, resultPlan.setNumber) : $0
                }
                var revealTargets = writtenFiles
                if let writtenSheet { revealTargets.insert(writtenSheet, at: 0) }
                if revealTargets.isEmpty, let targetDir { revealTargets = [targetDir] }

                self.exporting = false
                self.exportTask = nil
                if self.sheetToReplace == replacing { self.sheetToReplace = nil }
                let completion = FrameExportCompletion(
                    stillCount: self.sheetOnly ? 0 : resultPlan.picks.count,
                    directory: targetDir,
                    sheetURL: writtenSheet,
                    savedPlanURL: nil,
                    revealURLs: revealTargets
                )
                self.lastExportCompletion = completion
                let summary = self.sheetOnly
                    ? "Saved contact sheet (\(resultPlan.picks.count) frames)"
                        + (resultPlan.setNumber.flatMap { _ in writtenSheet.map { " as \($0.lastPathComponent), beside the earlier one" } } ?? "") + "."
                    : "Exported \(resultPlan.picks.count) \(resultPlan.picks.count == 1 ? "frame" : "frames")."
                        + (resultPlan.setNumber.map { " Names end in -\($0), beside the earlier set." } ?? "")
                workspace.jobs.finish(
                    jobID,
                    state: .completed,
                    detail: summary,
                    outputURL: revealTargets.first,
                    attachment: ActivityAttachment(resultCount: resultPlan.picks.count),
                    actions: ActivityRowActions(onReveal: {
                        NSWorkspace.shared.activateFileViewerSelecting(revealTargets)
                    })
                )
                workspace.succeeded(doing: "export the frames")
                workspace.reportWorkflowStatus(summary)
            } catch is CancellationError {
                guard let self else { return }
                self.exporting = false
                self.exportTask = nil
                workspace.jobs.finish(jobID, state: .cancelled, detail: "Cancelled")
            } catch {
                guard let self else { return }
                self.exporting = false
                self.exportTask = nil
                let failure = FailureText(doing: "export the frames", error: error)
                self.exportError = failure.message
                workspace.jobs.fail(jobID, with: failure)
            }
        }
        exportTask = task
    }

    private func noteExported(_ done: Int, of total: Int, job: UUID) {
        guard exporting else { return }
        exportedCount = done
        exportTotal = total
        workspace?.jobs.updateFraction(job, fraction: total > 0 ? Double(done) / Double(total) : 0,
                                       detail: "Saving \(done) of \(total)")
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    func revealLastExportInFinder() {
        guard let completion = lastExportCompletion, !completion.revealURLs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(completion.revealURLs)
    }

    func savePlanToFile() {
        guard let workspace, let source = activeSourceURL, let exportPlan = buildExportablePlan() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(source.deletingPathExtension().lastPathComponent)-picks.json"
        panel.directoryURL = destinationDirectory ?? source.deletingLastPathComponent()
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let renderGrade = preparedGrade(for: source, workspace: workspace)
        Task { [weak self] in
            do {
                _ = try await FrameFinder.export(
                    source: source,
                    grade: renderGrade,
                    plan: exportPlan,
                    directory: nil,
                    sheet: nil,
                    savePlan: destination,
                    // The save panel has asked about a file already there.
                    replacing: destination,
                    dryRun: false
                )
                guard let self else { return }
                workspace.succeeded(doing: "save the frame plan")
                self.lastSavedPlanURL = destination.standardizedFileURL
                self.noticeMessage = "Saved frame plan to \(destination.lastPathComponent)."
            } catch {
                workspace.report(error, doing: "save the frame plan", unaffected: "The frames you chose are still here.")
            }
        }
    }

    func loadPlanFromFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.message = "Load a saved Find Frames plan (picks.json)."
        panel.directoryURL = destinationDirectory ?? activeSourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode(FramePlan.self, from: data)
            guard let source = activeSourceURL else { return }
            try FrameFinder.validatePlan(decoded, source: source)
            planTask?.cancel()
            planning = false
            reviewedRowsBySignature.removeAll()
            currentPlan = nil
            replayedPlanURL = url.standardizedFileURL
            lastSavedPlanURL = url.standardizedFileURL
            outputFormat = FrameOutputFormat(rawValue: decoded.options.format) ?? .png
            renderMode = decoded.options.edited ? .edited : .source
            includeFrameFX = decoded.options.includeFrameFX
            includeTextInManifest = decoded.options.includeText
            if let step = decoded.options.stepFrames {
                // Targets already contain the resolved source anchors, including subtitle sync.
                // Reopen them as time points so regeneration needs no original search file.
                locateMode = .time
                pickMode = .sample
                windowKind = .sequence
                sequenceStep = step
                pickCount = decoded.options.count
                targetOffsetSeconds = 0
                timePoints = decoded.targets.map {
                    FrameTimePointItem(label: FrameSearch.timecode($0.time), seconds: $0.time,
                                       savedTarget: $0, savedTrack: decoded.track)
                }
                timeInputText = timePoints.first?.label ?? ""
            } else if windowKind == .sequence {
                windowKind = .exact
            }
            treatment = FrameStillTreatment(options: decoded.options)
            credit = decoded.options.credit ?? FrameCredit()
            if credit.hasSubtitles { subtitleOffsetSeconds = credit.subtitleOffset }
            planDebounceTask?.cancel()
            currentPlan = decoded
            planRevision += 1
            let targets = decoded.targets
            reviewItems = decoded.picks.map { pick in
                let groupIdx = pick.groups.first ?? 0
                let sig = targets.indices.contains(groupIdx)
                    ? Self.targetSignature(targets[groupIdx], index: groupIdx)
                    : "plan:\(groupIdx)"
                return FrameReviewItem(
                    id: pick.id,
                    pick: pick,
                    included: true,
                    pinned: true,
                    manuallyReplaced: true,
                    targetSignature: sig
                )
            }
            inspectedPickID = reviewItems.first?.id
            hasAnyManualReviewEdits = true
            planError = nil
            noticeMessage = "Loaded \(reviewItems.count) \(reviewItems.count == 1 ? "frame" : "frames") from \(url.lastPathComponent)."
            refreshPreviews(for: decoded)
        } catch {
            planError = FailureText(doing: "open the frame plan", error: error).text
        }
    }

    // MARK: - Copy CLI Command

    func buildCLICommand() -> String {
        guard let source = activeSourceURL else { return "lutty-cli help frames" }
        var args: [String] = ["lutty-cli"]

        if renderMode == .edited, let projectURL = workspace?.activeProject?.packageURL {
            args.append("--project")
            args.append(Self.shellQuote(projectURL.path))
        }

        args.append(contentsOf: ["frames", "extract"])
        if !args.contains("--project") { args.append(Self.shellQuote(source.path)) }

        let outDir = destinationDirectory ?? source.deletingLastPathComponent().appending(path: "stills")
        if !sheetOnly {
            args.append(Self.shellQuote(outDir.path))
        }

        guard let selected = buildExportablePlan(), !selected.picks.isEmpty else { return "lutty-cli help frames" }
        let savedURL = lastSavedPlanURL ?? replayedPlanURL
        let saved = savedURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(FramePlan.self, from: $0) }
        let matches = saved.map { plan in
            plan.identity == selected.identity && plan.options == selected.options &&
            plan.picks.map(\.time) == selected.picks.map(\.time) &&
            plan.picks.map(\.groups) == selected.picks.map(\.groups)
        } ?? false
        if let savedURL, matches {
            args.append(contentsOf: ["--plan", Self.shellQuote(savedURL.path)])
        } else {
            let allHits = selectedSubtitleMatchIDs.count == subtitleMatches.count
            let singleCue = selected.targets.count == 1 && selected.targets.first?.cueIDs.count == 1
            let representable = windowKind == .wholeFilm || locateMode == .time ||
                (locateMode == .subtitles && (singleCue || allHits))
            if !hasAnyManualReviewEdits && representable && pickMode != .personal {
                appendRecipeCLIArguments(into: &args)
            } else if !hasAnyManualReviewEdits, let step = selected.options.stepFrames,
                      selected.targets.allSatisfy({ $0.time >= 0 }) {
                // Selected Moments or a subset of cues can be reproduced from their resolved anchors.
                args += ["--at", selected.targets.map { String($0.time) }.joined(separator: ","),
                         "--count", String(selected.options.count), "--step-frames", String(step)]
            } else {
                args.append(contentsOf: ["--at", selected.picks.map { String($0.time) }.joined(separator: ",")])
            }
            args.append(contentsOf: ["--render", renderMode.rawValue])
            if renderMode == .edited && includeFrameFX { args.append("--include-frame-fx") }
            args += ["--still-colour", selected.options.stillColour ?? "srgb"]
            for (prefix, layer) in [("--", selected.options.filmLook), ("--book-", selected.options.bookLook)] {
                guard let layer else { continue }
                if let lut = layer.lut {
                    args += [prefix + "lut", Self.shellQuote(lut.path)]
                } else {
                    args += [prefix + "style", layer.style]
                }
                args += [prefix + "strength", String(layer.strength)]
            }
            if let credit = selected.options.credit {
                if !credit.title.isEmpty {
                    args += ["--credit-title", Self.shellQuote(credit.title)]
                    if let font = credit.creditFont { args += ["--credit-font", Self.shellQuote(font)] }
                }
                if credit.hasSubtitles {
                    if let font = credit.subtitleFont { args += ["--subtitle-font", Self.shellQuote(font)] }
                    if (args.contains("--srt") || args.contains("--track")) && creditSource == selectedSubtitleSource {
                        args.append("--credit-subtitle")
                    } else if let file = credit.sidecar {
                        args += ["--credit-srt", Self.shellQuote(file.path)]
                    } else if let track = credit.track {
                        args += ["--credit-track", String(track)]
                    }
                    if credit.subtitleOffset != 0 && !args.contains("--subtitle-offset") {
                        args += ["--subtitle-offset", String(credit.subtitleOffset)]
                    }
                }
                if credit.scale != 1 { args += ["--credit-scale", String(credit.scale)] }
            }
        }
        args.append(contentsOf: ["--format", outputFormat.rawValue])
        if sheetOnly {
            let sheetPath = (customSheetURL ?? outDir.appending(path: "\(source.deletingPathExtension().lastPathComponent)-contact-sheet.jpg")).path
            args.append(contentsOf: ["--sheet-only", Self.shellQuote(sheetPath)])
        } else if includeContactSheet {
            if let customSheetURL {
                args.append(contentsOf: ["--sheet", Self.shellQuote(customSheetURL.path)])
            } else { args.append("--contact-sheet") }
        }
        if includeTextInManifest && !args.contains("--plan") {
            args.append("--include-text")
        }

        return args.joined(separator: " ")
    }

    private func appendRecipeCLIArguments(into args: inout [String]) {
        if windowKind != .wholeFilm {
            switch locateMode {
            case .subtitles:
                switch selectedSubtitleSource {
                case .externalFile(let url):
                    args.append(contentsOf: ["--srt", Self.shellQuote(url.path)])
                case .embeddedTrack(let id, _, _):
                    args.append(contentsOf: ["--track", String(id)])
                case .none:
                    break
                }
                if abs(subtitleOffsetSeconds) > 0.0005 {
                    args.append(contentsOf: ["--subtitle-offset", String(subtitleOffsetSeconds)])
                }
                let selectedRows = subtitleMatches.filter { selectedSubtitleMatchIDs.contains($0.id) }
                if selectedRows.count == 1, let only = selectedRows.first, only.cueIDs.count == 1 {
                    args.append(contentsOf: ["--cue-id", String(only.primaryCueID)])
                } else {
                    if !subtitleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        args.append(contentsOf: ["--text", Self.shellQuote(subtitleQuery)])
                        if subtitleRegex { args.append("--regex") }
                        if subtitleAdjacent { args.append("--adjacent") }
                    }
                    args.append("--all-matches")
                }
                if cueAnchor != .middle {
                    args.append(contentsOf: ["--anchor", cueAnchor.cliValue])
                }
            case .time:
                if windowKind == .range {
                    args.append(contentsOf: ["--from", Self.shellQuote(rangeStartText), "--to", Self.shellQuote(rangeEndText)])
                } else if !timePoints.isEmpty {
                    let joined = timePoints.map { String($0.seconds) }.joined(separator: ",")
                    args.append(contentsOf: ["--at", joined])
                } else {
                    args.append(contentsOf: ["--at", Self.shellQuote(timeInputText)])
                }
            case .moments:
                args.append(contentsOf: ["--moments", "kept"])
                if momentsScope == .wholeRange {
                    args.append("--moment-ranges")
                }
            }

            if abs(targetOffsetSeconds) > 0.0005 {
                args.append(contentsOf: ["--offset", String(targetOffsetSeconds)])
            }

            switch windowKind {
            case .exact, .sequence:
                break
            case .around:
                if symmetricWindow {
                    args.append(contentsOf: ["--around", Self.trimNumeric(beforeSeconds)])
                } else {
                    args.append(contentsOf: ["--before", Self.trimNumeric(beforeSeconds), "--after", Self.trimNumeric(afterSeconds)])
                }
            case .duringCue:
                args.append("--during-cue")
            case .range, .wholeFilm:
                break
            }

        }
        let options = buildFrameOptions()
        if windowKind != .exact && options.count > 0 {
            args.append(contentsOf: ["--count", String(options.count)])
        }
        if let step = options.stepFrames {
            args.append(contentsOf: ["--step-frames", String(step)])
        } else if pickMode == .sample {
            args.append(contentsOf: ["--distribution", distribution.rawValue])
            if let sigma = options.sigma {
                args.append(contentsOf: ["--sigma", Self.trimNumeric(sigma)])
            }
            if let seed = options.seed {
                args.append(contentsOf: ["--random", "--seed", String(seed)])
            }
        } else {
            args.append(contentsOf: ["--pick", pickMode.rawValue])
            if let visual = options.visual {
                args.append(contentsOf: ["--visual", Self.shellQuote(visual)])
            }
            if let reference = options.reference {
                args.append(contentsOf: ["--reference", Self.shellQuote(reference.path)])
            }
            if let firstFav = options.favourites.first {
                args.append(contentsOf: ["--favourites", Self.shellQuote(firstFav.deletingLastPathComponent().path)])
            }
            for name in options.weights.keys.sorted() {
                if let value = options.weights[name] { args += ["--" + name, String(value)] }
            }
            if options.limit != 600 {
                args.append(contentsOf: ["--limit", String(options.limit)])
            }
        }
    }

    func copyCLICommand() {
        guard renderMode != .edited || workspace?.activeProject?.packageURL != nil else {
            noticeMessage = "Save a project before copying an edited command."
            return
        }
        let command = buildCLICommand()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        noticeMessage = "Copied the command. Paste it into Terminal."
        workspace?.reportWorkflowStatus("Copied Find Frames CLI command.")
    }

    private static func shellQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@+,="))
        if value.unicodeScalars.allSatisfy(safe.contains) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func trimNumeric(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.3f", value).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
    }

    func exportablePlanForCollection() -> FramePlan? {
        buildExportablePlan()
    }

    func preparedGradeForCollection() -> Grade? {
        guard let workspace, let source = activeSourceURL else { return nil }
        return preparedGrade(for: source, workspace: workspace)
    }

    private func preparedGrade(for source: URL, workspace: Workspace) -> Grade? {
        guard renderMode == .edited else { return nil }
        var decision = workspace.grade
        let needsTokens = decision.textOverlays.contains { TextTokens.containsTokens($0.content) }
        if needsTokens, let cached = workspace.cachedTextTokenMetadata(for: source) {
            decision.textTokenContext = TextTokenContext(
                source: source,
                metadata: cached,
                savedPlaces: workspace.placeNames.savedNames,
                index: workspace.textTokenIndex(for: source)
            )
        }
        return decision
    }
}

private extension Double {
    var roundedToHundredths: Double {
        (self * 100.0).rounded() / 100.0
    }
}
